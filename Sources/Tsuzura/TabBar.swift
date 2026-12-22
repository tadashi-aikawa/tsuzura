import AppKit

final class TabBar: NSView {
    private final class CloseButton: NSButton {
        static let size: CGFloat = 16
        var normalColor: NSColor = .labelColor { didSet { updateTint() } }
        private var hovered = false {
            didSet { if hovered != oldValue { updateTint() } }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            isBordered = false
            imagePosition = .imageOnly
            image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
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
            if hovered {
                PaneStyle.tabCloseHover.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            }
            super.draw(dirtyRect)
        }
    }

    private final class Tab: NSView {
        let label = NSTextField(labelWithString: "")
        let repositoryIcon = NSImageView()
        var iconWidth: CGFloat { repositoryIcon.isHidden ? 0 : 18 }
        let button = CloseButton(frame: .zero)
        // 名前の全文が入るラベルの幅。選択で太字に変わってもタブの幅が動かないよう、常に太字で測る。
        // NSTextField は文字の左右に2 ptずつ余白を取るが、intrinsicContentSize には含まれない。
        var nameWidth: CGFloat {
            ceil((label.stringValue as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13)]).width) + 4
        }
        private var selected = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            label.lineBreakMode = .byTruncatingTail
            label.usesSingleLineMode = true
            label.setAccessibilityElement(false)
            repositoryIcon.image = GitIcons.repository
            repositoryIcon.setAccessibilityElement(false)
            addSubview(label)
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

        func update(title: String, selected: Bool, git: Bool) {
            self.selected = selected
            let color: NSColor = selected ? .labelColor : .secondaryLabelColor
            label.stringValue = title
            label.font = selected ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 13)
            label.textColor = color
            repositoryIcon.isHidden = !git
            repositoryIcon.contentTintColor = color
            button.normalColor = color
            button.setAccessibilityLabel("\(title)を閉じる")
            setAccessibilityLabel(git ? "Gitビュー　\(title)" : title)
            setAccessibilitySelected(selected)
            needsDisplay = true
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

    static let height: CGFloat = 26
    private let padding: CGFloat = 14
    private let gap: CGFloat = 6
    private var tabs: [Tab] = []
    private var selectedIndex = 0
    var select: ((Int) -> Void)?
    var close: ((Int) -> Void)?
    var moveSelected: ((Int) -> Void)?

    private enum Press {
        case close(Int)
        case pending(index: Int, startX: CGFloat, offset: CGFloat)
        case dragging(original: Int, offset: CGFloat, x: CGFloat)
    }
    private var press: Press?
    var isTrackingPress: Bool { press != nil }

    func updateCloseButtonHover() {
        // マウスが静止したままタブが詰まると、同じ位置のボタンには mouseEntered が届かない。
        let point = window?.mouseLocationOutsideOfEventStream
        for tab in tabs { tab.button.updateHover(at: point) }
    }

    func update(titles: [String], selectedIndex: Int, gitTabs: IndexSet = []) {
        if tabs.count != titles.count { press = nil }
        isHidden = titles.count < 2
        setAccessibilityElement(!isHidden)
        setAccessibilityRole(.tabGroup)
        self.selectedIndex = selectedIndex
        while tabs.count > titles.count { tabs.removeLast().removeFromSuperview() }
        for (index, title) in titles.enumerated() {
            if tabs.count == index {
                let tab = Tab(frame: .zero)
                addSubview(tab)
                tabs.append(tab)
            }
            tabs[index].update(title: title, selected: index == selectedIndex, git: gitTabs.contains(index))
        }
        setAccessibilityTabs(tabs)
        setAccessibilityValue(tabs[selectedIndex])
        updateCloseButtonHover()
        needsLayout = true
        needsDisplay = true
    }

    /// 名前の全文が入る幅を行内に収める。余裕があれば短いタブを132 ptまで広げ、
    /// 足りなければ長いタブだけを同じ幅まで縮める。
    private func fittedWidths(_ natural: [CGFloat]) -> [CGFloat] {
        let tight = natural.reduce(0, +) > bounds.width
        var rest = bounds.width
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
        let size = CloseButton.size
        let widths = fittedWidths(tabs.map { $0.nameWidth + $0.iconWidth + 2 * padding + gap + size })
        var x: CGFloat = 0
        for (tab, width) in zip(tabs, widths) {
            let left = x.rounded()
            x += width
            tab.frame = NSRect(x: left, y: 0, width: x.rounded() - left, height: bounds.height)
            if case .dragging(_, _, let origin) = press, tab === tabs[selectedIndex] {
                tab.frame.origin.x = max(0, min(origin, bounds.width - tab.frame.width))
            }
            let buttonX = max(0, tab.bounds.width - padding - size)
            tab.button.frame = NSRect(x: buttonX, y: (bounds.height - size) / 2, width: size, height: size)
            tab.button.isHidden = tab.bounds.width < size
            let label = tab.label
            let height = label.intrinsicContentSize.height
            let leftInset = padding + tab.iconWidth
            tab.repositoryIcon.frame = NSRect(x: padding, y: floor((bounds.height - 13) / 2),
                                              width: min(13, max(0, buttonX - gap - padding)), height: 13)
            label.frame = NSRect(x: leftInset, y: floor((bounds.height - height) / 2),
                                 width: max(0, buttonX - gap - leftInset), height: height)
        }
        updateCloseButtonHover()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.tabBar.setFill()
        bounds.fill()
    }

    override func mouseDown(with event: NSEvent) {
        layoutSubtreeIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        guard let index = tabs.firstIndex(where: { $0.frame.contains(point) }) else { return }
        let tab = tabs[index]
        if !tab.button.isHidden, tab.button.frame.contains(tab.convert(point, from: self)) {
            press = .close(index)
        } else {
            press = .pending(index: index, startX: point.x, offset: point.x - tab.frame.minX)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        updateDrag(at: convert(event.locationInWindow, from: nil).x)
    }

    private func updateDrag(at x: CGFloat) {
        let original: Int
        let offset: CGFloat
        switch press {
        case .pending(let index, let start, let grabOffset):
            guard abs(x - start) >= 4 else { return }
            select?(index)
            layoutSubtreeIfNeeded()
            subviews = tabs.filter { $0 !== tabs[index] } + [tabs[index]]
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
        updateDrag(at: convert(event.locationInWindow, from: nil).x)
        let ended = press
        press = nil
        switch ended {
        case .close(let index):
            let tab = tabs[index]
            let button = tab.button
            if !button.isHidden, button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
                tab.closeTab()
            }
        case .pending(let index, _, _): select?(index)
        case .dragging:
            subviews = tabs
            needsLayout = true
        case nil: break
        }
    }

    func cancelPress() {
        defer { press = nil }
        guard case .dragging(let original, _, _) = press else { return }
        if original != selectedIndex { move(to: original) }
        subviews = tabs
        needsLayout = true
    }
}
