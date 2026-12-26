import AppKit

/// Vimのキーと修飾キーなしのEnterは表示だけ。ほかのショートカットはAppKitの標準の列に任せる。
@MainActor final class ShortcutMenu: NSMenu, NSMenuDelegate {
    // AppKitはattributedTitleの文字列をtitleにも写す。読み上げと再描画には項目名だけを返す。
    private final class Item: NSMenuItem {
        override var title: String {
            get { String(super.title.prefix { $0 != "\t" }) }
            set { super.title = newValue }
        }
    }

    private struct Command {
        let vim: String
        let showsReturn: Bool
        let enabledWhen: (@MainActor () -> Bool)?
        let perform: @MainActor () -> Void
    }

    private var commands: [NSMenuItem: Command] = [:]
    var populateOnFirstOpen: (@MainActor (ShortcutMenu) -> Void)?
    private var titleWidth: CGFloat = 0
    private var keyWidth: CGFloat = 0
    private weak var highlighted: NSMenuItem?
    private let labelFont = NSFont.menuFont(ofSize: 0)
    private static let vimFont = PaneFont.monospaced(ofSize: 13, weight: .medium)

    override init(title: String) {
        super.init(title: title)
        autoenablesItems = false
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @discardableResult
    func addCommand(_ title: String, vim: String = "", keyEquivalent: String = "",
                    modifiers: NSEvent.ModifierFlags = .command, enabled: Bool = true,
                    enabledWhen: (@MainActor () -> Bool)? = nil,
                    perform: @escaping @MainActor () -> Void) -> NSMenuItem {
        // メニューで選んだ項目の確定に使うEnterを「開く」が奪わないようにする。
        let showsReturn = keyEquivalent == "\r" && modifiers.isEmpty
        let item = Item(title: title, action: #selector(runCommand(_:)), keyEquivalent: showsReturn ? "" : keyEquivalent)
        item.target = self
        item.isEnabled = enabledWhen?() ?? enabled
        item.keyEquivalentModifierMask = modifiers
        item.setAccessibilityLabel(title)
        let hint = vim == "Enter" ? "↩" : vim
        commands[item] = Command(vim: hint, showsReturn: showsReturn, enabledWhen: enabledWhen, perform: perform)
        addItem(item)
        titleWidth = max(titleWidth, (title as NSString).size(withAttributes: [.font: labelFont]).width)
        keyWidth = max(keyWidth, (hint as NSString).size(withAttributes: [.font: keyFont(hint)]).width)
        for entry in items { format(entry, selected: false) }
        return item
    }

    private func keyFont(_ key: String) -> NSFont {
        key.contains(where: { !$0.isASCII }) ? labelFont : Self.vimFont
    }

    private func format(_ item: NSMenuItem, selected: Bool) {
        guard let command = commands[item], !command.vim.isEmpty || command.showsReturn else { return }
        let key = command.vim
        let style = NSMutableParagraphStyle()
        let vimEnd = ceil(titleWidth + 24 + keyWidth)
        style.tabStops = [NSTextTab(textAlignment: .right, location: vimEnd)]
        let title = NSMutableAttributedString(string: item.title + "\t", attributes: [.font: labelFont])
        let color: NSColor = !item.isEnabled ? .disabledControlTextColor : selected ? .selectedMenuItemTextColor : .secondaryLabelColor
        title.append(NSAttributedString(string: key, attributes: [.font: keyFont(key), .foregroundColor: color]))
        if command.showsReturn {
            style.addTabStop(NSTextTab(textAlignment: .right, location: vimEnd + 28))
            title.append(NSAttributedString(string: "\t↩", attributes: [.font: labelFont, .foregroundColor: color]))
        }
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))
        item.attributedTitle = title
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let populate = populateOnFirstOpen {
            populateOnFirstOpen = nil
            populate(self)
        }
        for item in items {
            if let enabledWhen = commands[item]?.enabledWhen { item.isEnabled = enabledWhen() }
            format(item, selected: item === highlighted)
        }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard highlighted !== item else { return }
        if let highlighted { format(highlighted, selected: false) }
        highlighted = item
        if let item { format(item, selected: true) }
    }

    func menuDidClose(_ menu: NSMenu) { self.menu(menu, willHighlight: nil) }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard item.isEnabled, let command = commands[item], command.enabledWhen?() != false else { return }
        command.perform()
    }
}
