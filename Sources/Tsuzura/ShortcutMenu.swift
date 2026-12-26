import AppKit

/// Vimのキーと修飾キーなしのEnterは表示だけ。ほかのショートカットはAppKitの標準の列に任せる。
@MainActor final class ShortcutMenu: NSMenu, NSMenuDelegate, NSMenuItemValidation {
    // AppKitはattributedTitleのキーをtitleに写し、undo: とredo: の検証時にも項目名を書き換える。
    // 読み上げと再描画には作成時の項目名だけを使う。
    private final class Item: NSMenuItem {
        private var commandTitle: String?

        convenience init(commandTitle: String, action: Selector, keyEquivalent: String) {
            self.init(title: commandTitle, action: action, keyEquivalent: keyEquivalent)
            self.commandTitle = commandTitle
        }

        override var title: String {
            get { commandTitle ?? super.title }
            set { if commandTitle == nil { super.title = newValue } }
        }
    }

    private struct Command {
        var vim: String
        var showsReturn: Bool
        let enabledWhen: (@MainActor () -> Bool)?
        let perform: @MainActor () -> Void
    }

    private var commands: [NSMenuItem: Command] = [:]
    private var updates: [NSMenuItem: @MainActor (NSMenuItem) -> Void] = [:]
    var populateOnFirstOpen: (@MainActor (ShortcutMenu) -> Void)?
    var beforeUpdate: (@MainActor (ShortcutMenu) -> Void)?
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

    /// メニューバーの項目は入れ替えず、表示するキーと標準アクションの送り先を開くたびに決める。
    func addDynamicCommand(_ title: String, current: @escaping @MainActor () -> MenuAction) {
        // AppKitの再検証では対象を更新せず、実際に選ばれたときだけ変更を知らせる。
        var target: PaneController.MenuTarget?
        func checkedAction(report: Bool) -> MenuAction? {
            let command = current()
            guard command.target == target else {
                if report { (command.target ?? target)?.pane?.reportStaleMenu(from: .menuBar) }
                return nil
            }
            return command.enabled ? command : nil
        }
        let item = addCommand(title, enabledWhen: { checkedAction(report: false) != nil }) {
            checkedAction(report: true)?.run()
        }
        updates[item] = { [unowned self] item in
            let command = current()
            target = command.target
            let keys = command.keys
            let showsReturn = keys.key == "\r" && keys.modifiers.isEmpty
            commands[item]?.vim = keys.vim
            commands[item]?.showsReturn = showsReturn
            item.keyEquivalent = showsReturn ? "" : keys.key
            item.keyEquivalentModifierMask = keys.modifiers
            item.state = command.checked ? .on : .off
            item.isEnabled = command.enabled
            let selector = command.selector
            let action = selector ?? #selector(runCommand(_:))
            if item.action != action {
                item.action = action
                item.target = selector == nil ? self : nil
            }
            item.image = nil
        }
        updates[item]?(item)
    }

    // 標準アクションやmacOSが追加する項目はAppKitが検証する。
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        commands[menuItem]?.enabledWhen?() ?? true
    }

    @discardableResult
    func addCommand(_ title: String, vim: String = "", keyEquivalent: String = "",
                    modifiers: NSEvent.ModifierFlags = .command, enabled: Bool = true,
                    enabledWhen: (@MainActor () -> Bool)? = nil,
                    perform: @escaping @MainActor () -> Void) -> NSMenuItem {
        // メニューで選んだ項目の確定に使うEnterを「開く」が奪わないようにする。
        let showsReturn = keyEquivalent == "\r" && modifiers.isEmpty
        let item = Item(commandTitle: title, action: #selector(runCommand(_:)), keyEquivalent: showsReturn ? "" : keyEquivalent)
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
        guard let command = commands[item] else { return }
        guard !command.vim.isEmpty || command.showsReturn else {
            if item.attributedTitle != nil { item.attributedTitle = nil }
            return
        }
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
        beforeUpdate?(self)
        if let populate = populateOnFirstOpen {
            populateOnFirstOpen = nil
            populate(self)
        }
        if !updates.isEmpty {
            keyWidth = 0
            for (item, update) in updates {
                update(item)
                let hint = commands[item]?.vim ?? ""
                keyWidth = max(keyWidth, (hint as NSString).size(withAttributes: [.font: keyFont(hint)]).width)
            }
        }
        for item in items {
            if updates[item] == nil, let enabledWhen = commands[item]?.enabledWhen { item.isEnabled = enabledWhen() }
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
        guard item.isEnabled, let command = commands[item] else { return }
        // 動的な項目は実行する操作を取り出すときに対象と有効条件を一緒に確かめる。
        if updates[item] == nil, command.enabledWhen?() == false { return }
        command.perform()
    }
}
