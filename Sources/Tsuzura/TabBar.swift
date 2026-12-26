import AppKit

final class TabBar: NSView {
    private final class TabButton: NSButton {
        private let showsHoverBackground: Bool
        var normalColor: NSColor = .labelColor { didSet { updateTint() } }
        private var hovered = false {
            didSet { if hovered != oldValue { updateTint() } }
        }

        init(symbol: String, pointSize: CGFloat, showsHoverBackground: Bool) {
            self.showsHoverBackground = showsHoverBackground
            super.init(frame: .zero)
            isBordered = false
            imagePosition = .imageOnly
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow,
                .inVisibleRect], owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
        override func mouseExited(with event: NSEvent) { hovered = false }

        func updateHover(at windowPoint: NSPoint?) {
            guard let windowPoint, window?.isKeyWindow == true, !isHiddenOrHasHiddenAncestor else {
                hovered = false
                return
            }
            hovered = bounds.contains(convert(windowPoint, from: nil))
        }

        override func viewDidHide() {
            super.viewDidHide()
            hovered = false
        }

        override func accessibilityPerformPress() -> Bool {
            guard !isHiddenOrHasHiddenAncestor, let action else { return false }
            return sendAction(action, to: target)
        }

        private func updateTint() {
            contentTintColor = hovered ? .labelColor : normalColor
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            if hovered && showsHoverBackground {
                PaneStyle.tabCloseHover.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            }
            super.draw(dirtyRect)
        }
    }

    private final class Tab: NSView {
        let label = NSTextField(labelWithString: "")
        let folderLabel = NSTextField(labelWithString: "")
        let unpushedLabel = NSTextField(labelWithString: "")
        let unsavedMark = NSTextField(labelWithString: "●")
        let repositoryIcon = NSImageView()
        var iconWidth: CGFloat { repositoryIcon.isHidden ? 0 : 18 }
        let button = TabButton(symbol: "xmark", pointSize: 10, showsHoverBackground: true)
        // 名前の全文が入るラベルの幅。選択で太字に変わってもタブの幅が動かないよう、常に太字で測る。
        var nameWidth: CGFloat { Self.width(of: label.stringValue, font: .boldSystemFont(ofSize: 13)) }
        /// 今の太さで描いた名前の幅。
        private var shownNameWidth: CGFloat { Self.width(of: label.stringValue, font: label.font ?? .systemFont(ofSize: 13)) }
        /// 親フォルダ名と、その左の間隔。
        var folderWidth: CGFloat {
            folderLabel.stringValue.isEmpty ? 0 : Self.textGap + Self.width(of: folderLabel.stringValue, font: Self.folderFont)
        }
        /// 未pushの件数と、その左の間隔。
        var unpushedWidth: CGFloat {
            unpushedLabel.stringValue.isEmpty ? 0
                : Self.textGap + Self.width(of: unpushedLabel.stringValue, font: Self.unpushedFont)
        }
        /// エディターのあるタブでは、編集と保存のたびにタブの幅が動かないよう、印が無い間も場所を空けておく。
        private(set) var markWidth: CGFloat = 0
        private static let folderFont = NSFont.systemFont(ofSize: 11)
        private static let unpushedFont = PaneFont.monospaced(ofSize: 11, weight: .semibold, digitsOnly: true)
        private static let textGap: CGFloat = 4
        /// 名前の先頭の1文字と省略記号が入る幅。名前がそれより短ければ全文の幅。
        private var readableNameWidth: CGFloat {
            min(shownNameWidth, Self.width(of: label.stringValue.prefix(1) + "…", font: label.font ?? .systemFont(ofSize: 13)))
        }
        private static let unsavedMarkWidth = width(of: "●", font: .systemFont(ofSize: 13))
        private var selected = false

        // NSTextField は文字の左右に2 ptずつ余白を取るが、intrinsicContentSize には含まれない。
        private static func width(of text: String, font: NSFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            label.lineBreakMode = .byTruncatingTail
            label.usesSingleLineMode = true
            label.setAccessibilityElement(false)
            folderLabel.font = Self.folderFont
            folderLabel.textColor = .secondaryLabelColor
            // 見分ける手がかりは先頭のフォルダ名なので、末尾を省略する。
            folderLabel.lineBreakMode = .byTruncatingTail
            folderLabel.usesSingleLineMode = true
            folderLabel.setAccessibilityElement(false)
            unpushedLabel.font = Self.unpushedFont
            unpushedLabel.textColor = PaneStyle.gitAhead
            unpushedLabel.setAccessibilityElement(false)
            unsavedMark.font = .systemFont(ofSize: 13)
            unsavedMark.textColor = PaneStyle.gitModified
            unsavedMark.setAccessibilityElement(false)
            repositoryIcon.image = GitIcons.repository
            repositoryIcon.setAccessibilityElement(false)
            addSubview(label)
            addSubview(folderLabel)
            addSubview(unpushedLabel)
            addSubview(unsavedMark)
            addSubview(repositoryIcon)
            button.target = self
            button.action = #selector(closeTab)
            addSubview(button)
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilitySubrole(.tabButtonSubrole)
            setAccessibilityChildren([button])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func update(_ item: Item, selected: Bool) {
            self.selected = selected
            let title = item.title
            let color: NSColor = selected ? .labelColor : .secondaryLabelColor
            label.stringValue = title
            label.font = selected ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
            label.textColor = color
            folderLabel.stringValue = item.folder ?? ""
            unpushedLabel.stringValue = item.unpushedCount > 0 ? "↑\(item.unpushedCount)" : ""
            unsavedMark.isHidden = !item.isUnsaved
            markWidth = item.hasEditor ? Self.unsavedMarkWidth : 0
            repositoryIcon.isHidden = !item.isGitView
            repositoryIcon.contentTintColor = color
            button.normalColor = color
            let name = [title, item.folder].compactMap { $0 }.joined(separator: "　")
            button.setAccessibilityLabel("\(name)を閉じる")
            setAccessibilityLabel([item.isGitView ? "Gitビュー" : nil, name,
                                   item.unpushedCount > 0 ? "未pushのコミット\(item.unpushedCount)件" : nil,
                                   item.isUnsaved ? "未保存の変更あり" : nil]
                .compactMap { $0 }.joined(separator: "　"))
            setAccessibilitySelected(selected)
            needsDisplay = true
        }

        /// 名前・親フォルダ名・未pushの件数・未保存の印を左から詰めて置く。足りなければ、親フォルダ名、名前の順に縮める。
        func layoutText(from left: CGFloat, to right: CGFloat) {
            func place(_ field: NSTextField, x: CGFloat, width: CGFloat) {
                let height = field.intrinsicContentSize.height
                field.frame = NSRect(x: x, y: floor((bounds.height - height) / 2), width: max(0, width), height: height)
            }
            // どのリポジトリかが分からない件数は役に立たないので、名前が読めなくなる幅では件数を出さない。
            let hidesUnpushed = right - markWidth - unpushedWidth - left < readableNameWidth
            let unpushed = hidesUnpushed ? 0 : unpushedWidth
            let end = max(left, right - markWidth - unpushed)
            let isPlain = folderWidth == 0 && markWidth == 0 && unpushed == 0
            place(label, x: left, width: isPlain ? end - left : min(shownNameWidth, end - left))
            var x = label.frame.maxX
            let folder = min(folderWidth, end - x)
            // 1文字も読めない幅なら出さない。
            folderLabel.isHidden = folder < Self.textGap + 20 && folder < folderWidth || folderWidth == 0
            if !folderLabel.isHidden {
                place(folderLabel, x: x + Self.textGap, width: folder - Self.textGap)
                x = folderLabel.frame.maxX
            }
            unpushedLabel.isHidden = unpushed == 0
            if !unpushedLabel.isHidden {
                place(unpushedLabel, x: x + Self.textGap, width: unpushed - Self.textGap)
                x = unpushedLabel.frame.maxX
            }
            if right - x < markWidth, !unsavedMark.isHidden {
                // 印も入らない幅では、閉じるボタンの場所に印を出す。未保存のタブはどのみち閉じられない。
                button.isHidden = true
                place(unsavedMark, x: max(0, button.frame.midX - markWidth / 2), width: markWidth)
            } else {
                place(unsavedMark, x: x, width: min(markWidth, right - x))
            }
        }

        @objc func closeTab() {
            guard let bar = superview as? TabBar, !bar.isHidden,
                  let index = bar.tabs.firstIndex(of: self) else { return }
            bar.close?(index)
        }

        override func draw(_ dirtyRect: NSRect) {
            if selected {
                PaneStyle.list.setFill()
                bounds.fill()
            }
            PaneStyle.tabDivider.setFill()
            NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        }

        override func accessibilityValue() -> Any? { selected }

        override func accessibilityPerformPress() -> Bool {
            guard let bar = superview as? TabBar, !bar.isHidden,
                  let index = bar.tabs.firstIndex(of: self), let select = bar.select else { return false }
            select(index)
            return true
        }
    }

    struct Item {
        var title: String
        /// 同じ名前のファイルを見分けるための親フォルダ名。
        var folder: String?
        var isGitView = false
        /// 今のブランチのまだpushしていないコミットの数。0なら出さない。
        var unpushedCount = 0
        /// 操作中でないペインも含めて、エディターがあるか。
        var hasEditor = false
        var isUnsaved = false
    }

    static let height: CGFloat = 26
    private let addButton = TabButton(symbol: "plus", pointSize: 12, showsHoverBackground: false)
    private let addWidth: CGFloat = 30
    private let padding: CGFloat = 14
    private let gap: CGFloat = 6
    private var tabs: [Tab] = []
    private var selectedIndex = 0
    var select: ((Int) -> Void)?
    var newTab: (() -> Void)?
    var close: ((Int) -> Void)?
    var moveSelected: ((Int) -> Void)?

    private enum Press {
        case add
        case middle(Int)
        case close(Int)
        case pending(index: Int, startX: CGFloat, offset: CGFloat)
        case dragging(original: Int, offset: CGFloat, x: CGFloat)
    }
    private var press: Press?
    var isTrackingPress: Bool { press != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addButton.normalColor = .secondaryLabelColor
        addButton.toolTip = "新しいタブ (⌘T)"
        addButton.setAccessibilityLabel("新しいタブ")
        addButton.target = self
        addButton.action = #selector(openTab)
        addSubview(addButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @objc private func openTab() { newTab?() }

    func updateButtonHover() {
        // マウスが静止したままタブが詰まると、同じ位置のボタンには mouseEntered が届かない。
        let point = window?.mouseLocationOutsideOfEventStream
        addButton.updateHover(at: point)
        for tab in tabs { tab.button.updateHover(at: point) }
    }

    func update(_ items: [Item], selectedIndex: Int) {
        if tabs.count != items.count { press = nil }
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        self.selectedIndex = selectedIndex
        while tabs.count > items.count { tabs.removeLast().removeFromSuperview() }
        for (index, item) in items.enumerated() {
            if tabs.count == index {
                let tab = Tab(frame: .zero)
                addSubview(tab, positioned: .below, relativeTo: addButton)
                tabs.append(tab)
            }
            tabs[index].update(item, selected: index == selectedIndex)
        }
        setAccessibilityTabs(tabs)
        setAccessibilityChildren(tabs + [addButton])
        setAccessibilityValue(tabs[selectedIndex])
        updateButtonHover()
        needsLayout = true
        needsDisplay = true
    }

    /// 名前の全文が入る幅を行内に収める。余裕があれば短いタブを132 ptまで広げ、
    /// 足りなければ長いタブだけを同じ幅まで縮める。
    private func fittedWidths(_ natural: [CGFloat]) -> [CGFloat] {
        var rest = max(0, bounds.width - addWidth)
        let tight = natural.reduce(0, +) > rest
        var level: CGFloat = 0
        for (index, width) in natural.sorted(by: tight ? { $0 < $1 } : { $0 > $1 }).enumerated() {
            level = rest / CGFloat(natural.count - index)
            if tight ? width >= level : width <= level { break }
            rest -= width
        }
        return natural.map { tight ? min($0, level) : max($0, min(132, level)) }
    }

    override func layout() {
        super.layout()
        let size: CGFloat = 16
        let widths = fittedWidths(tabs.map {
            $0.nameWidth + $0.folderWidth + $0.unpushedWidth + $0.markWidth + $0.iconWidth + 2 * padding + gap + size
        })
        let end = widths.reduce(0, +).rounded()
        addButton.frame = NSRect(x: end, y: 0, width: addWidth, height: bounds.height)
        var x: CGFloat = 0
        for (tab, width) in zip(tabs, widths) {
            let left = x.rounded()
            x += width
            tab.frame = NSRect(x: left, y: 0, width: x.rounded() - left, height: bounds.height)
            if case .dragging(_, _, let origin) = press, tab === tabs[selectedIndex] {
                tab.frame.origin.x = max(0, min(origin, end - tab.frame.width))
            }
            let buttonX = max(0, tab.bounds.width - padding - size)
            tab.button.frame = NSRect(x: buttonX, y: (bounds.height - size) / 2, width: size, height: size)
            tab.button.isHidden = tab.bounds.width < size
            tab.repositoryIcon.frame = NSRect(x: padding, y: floor((bounds.height - 13) / 2),
                                              width: min(13, max(0, buttonX - gap - padding)), height: 13)
            tab.layoutText(from: padding + tab.iconWidth, to: buttonX - gap)
        }
        updateButtonHover()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.tabBar.setFill()
        bounds.fill()
    }

    func tabIndex(at point: NSPoint) -> Int? {
        layoutSubtreeIfNeeded()
        return tabs.firstIndex { $0.frame.contains(point) }
    }

    override func mouseDown(with event: NSEvent) {
        layoutSubtreeIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        if addButton.frame.contains(point) {
            press = .add
            return
        }
        guard let index = tabIndex(at: point) else { return }
        let tab = tabs[index]
        if !tab.button.isHidden, tab.button.frame.contains(tab.convert(point, from: self)) {
            press = .close(index)
        } else {
            press = .pending(index: index, startX: point.x, offset: point.x - tab.frame.minX)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, press == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let index = tabIndex(at: point) {
            press = .middle(index)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, case .middle(let index) = press else { return }
        press = nil
        layoutSubtreeIfNeeded()
        let tab = tabs[index]
        if tab.frame.contains(convert(event.locationInWindow, from: nil)) { tab.closeTab() }
    }

    override func mouseDragged(with event: NSEvent) {
        updateDrag(at: convert(event.locationInWindow, from: nil).x)
    }

    private func updateDrag(at x: CGFloat) {
        let original: Int
        let offset: CGFloat
        switch press {
        case .pending(let index, let start, let grabOffset):
            guard tabs.count > 1, abs(x - start) >= 4 else { return }
            select?(index)
            layoutSubtreeIfNeeded()
            subviews = tabs.filter { $0 !== tabs[index] } + [tabs[index], addButton]
            (original, offset) = (index, grabOffset)
        case .dragging(let index, let grabOffset, _):
            (original, offset) = (index, grabOffset)
        default: return
        }
        let origin = x - offset
        press = .dragging(original: original, offset: offset, x: origin)
        // 幅の広いタブでも端の短いタブを越えられるよう、描画位置だけを行内に制限する。
        let center = origin + tabs[selectedIndex].frame.width / 2
        var target = selectedIndex
        while target + 1 < tabs.count && center > tabs[target + 1].frame.midX { target += 1 }
        if target == selectedIndex {
            while target > 0 && center < tabs[target - 1].frame.midX { target -= 1 }
        }
        // ウィンドウがディスプレイの端に接していると、マウスカーソルは行の外へ出られず、
        // 幅の広いタブの中心が短いタブの中心に届かない。行の端に着いたら先頭か末尾へ移す。
        if x < 1 { target = 0 } else if x >= bounds.width - 1 { target = tabs.count - 1 }
        if target != selectedIndex { move(to: target) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func move(to index: Int) {
        let tab = tabs.remove(at: selectedIndex)
        tabs.insert(tab, at: index)
        moveSelected?(index)
    }

    override func mouseUp(with event: NSEvent) {
        if case .middle = press { return }
        updateDrag(at: convert(event.locationInWindow, from: nil).x)
        let ended = press
        press = nil
        switch ended {
        case .add:
            layoutSubtreeIfNeeded()
            if addButton.frame.contains(convert(event.locationInWindow, from: nil)) { openTab() }
        case .close(let index):
            let tab = tabs[index]
            let button = tab.button
            if !button.isHidden, button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
                tab.closeTab()
            }
        case .pending(let index, _, _): select?(index)
        case .dragging:
            subviews = tabs + [addButton]
            needsLayout = true
        case .middle, nil: break
        }
    }

    func cancelPress() {
        defer { press = nil }
        guard case .dragging(let original, _, _) = press else { return }
        if original != selectedIndex { move(to: original) }
        subviews = tabs + [addButton]
        needsLayout = true
    }
}
