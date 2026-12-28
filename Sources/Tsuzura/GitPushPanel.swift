import AppKit
import TsuzuraCore

/// 標準の枠はホバーで見た目が変わらず、`bezelColor` もウィンドウの状態で描かれないことがあるので、背景を自前で描く。
final class GitPanelButton: NSButton {
    var singleClickOnly = false
    var keyboardFocus = false { didSet { updateColors() } }
    var selectedFill: NSColor? { didSet { needsDisplay = true } }
    private let focusColor: NSColor?

    override func mouseDown(with event: NSEvent) {
        if singleClickOnly && event.clickCount > 1 { return }
        super.mouseDown(with: event)
    }
    private let fillColor: NSColor
    private let textColor: NSColor
    private let hoverColor: NSColor
    private let hoverTextColor: NSColor
    private(set) var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            updateColors()
        }
    }

    // Enterで決まるボタンの強調は、マウスがほかのボタンにあっても変えない。
    private func updateColors() {
        contentTintColor = keyboardFocus ? (focusColor == nil ? PaneStyle.preview : .white)
            : hovered ? hoverTextColor : textColor
        needsDisplay = true
    }

    var background: NSColor {
        if keyboardFocus { return focusColor ?? .labelColor }
        return selectedFill ?? (hovered ? hoverColor : fillColor)
    }
    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6) }

    init(title: String, hoverColor: NSColor, hoverTextColor: NSColor = .labelColor,
         fillColor: NSColor = PaneStyle.button, textColor: NSColor = .labelColor, focusColor: NSColor? = nil) {
        self.focusColor = focusColor
        self.fillColor = fillColor
        self.textColor = textColor
        self.hoverColor = hoverColor
        self.hoverTextColor = hoverTextColor
        super.init(frame: .zero)
        self.title = title
        setButtonType(.momentaryChange)
        isBordered = false
        contentTintColor = textColor
        sizeToFit()
        setFrameSize(NSSize(width: ceil(frame.width) + 24, height: 24))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow,
            .inVisibleRect], owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { hovered = false }

    /// マウスが静止したままパネルが出たときやキーウィンドウが替わったときは、mouseEnteredとmouseExitedが届かない。
    func updateHover() { updateHover(at: window?.mouseLocationOutsideOfEventStream) }
    @objc private func windowKeyDidChange(_ notification: Notification) { updateHover() }

    private func updateHover(at point: NSPoint?) {
        guard let point, window?.isKeyWindow == true, !isHiddenOrHasHiddenAncestor else {
            hovered = false
            return
        }
        hovered = bounds.contains(convert(point, from: nil))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let newWindow { center.addObserver(self, selector: #selector(windowKeyDidChange(_:)), name: name, object: newWindow) }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
    }

    /// ブランチ一覧のpushやfetchのボタンとカーソルをそろえる。
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        shape.fill()
        if isHighlighted {
            NSColor.black.withAlphaComponent(0.18).setFill()
            shape.fill()
        }
        if effectiveAppearance.hasHighContrast {
            NSColor.labelColor.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5).stroke()
        }
        super.draw(dirtyRect)
    }
}

/// 確認、送信中、成功を同じタブの同じ位置に表示する。
final class GitPushPanel: NSView {
    enum Phase { case confirming, sending, success }
    private(set) var phase = Phase.confirming
    private let preview: GitSync.PushPreview
    private var answer: CheckedContinuation<Bool, Never>?
    private var beginSending: (() -> Bool)?
    private var sawPrefix = false
    private var dismissal: Task<Void, Never>?
    /// 成功を表示してから閉じるまでの時間。テストでは短くする。
    var successDuration: Duration = .milliseconds(2400)
    var onDismiss: (() -> Void)?
    private(set) var panel = NSRect.zero
    let scroll = NSScrollView()
    let content = NSTextView()
    let cancel = GitPanelButton(title: "キャンセル", hoverColor: PaneStyle.buttonHover)
    let send: GitPanelButton
    let art = GitPushArtwork()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private weak var previousResponder: GitView?

    init(_ preview: GitSync.PushPreview, returningTo gitView: GitView) {
        self.preview = preview
        previousResponder = gitView
        send = GitPanelButton(title: "↑ \(preview.commits.count)件をpush", hoverColor: PaneStyle.cursor,
                             hoverTextColor: .white)
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        content.isEditable = false
        content.isSelectable = true
        content.drawsBackground = false
        content.isVerticallyResizable = true
        content.autoresizingMask = [.width]
        content.textContainer?.widthTracksTextView = true
        content.textContainerInset = NSSize(width: 4, height: 4)
        scroll.documentView = content
        let text = NSMutableAttributedString()
        func append(_ line: String, font: NSFont, color: NSColor = .labelColor, spacing: CGFloat = 4) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacing
            text.append(NSAttributedString(string: line + "\n", attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: style
            ]))
        }
        append(preview.route, font: .systemFont(ofSize: 16, weight: .semibold))
        append(preview.url, font: PaneFont.defaultPreview, color: .secondaryLabelColor, spacing: 16)
        for commit in preview.commits {
            append(commit, font: PaneFont.defaultEditor, spacing: 8)
        }
        content.textStorage?.setAttributedString(text)
        for button in [cancel, send] {
            button.target = self
            button.action = #selector(choose(_:))
        }
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        detail.font = PaneFont.defaultPreview
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
        }
        for item in [scroll, cancel, send, art, title, detail] as [NSView] { addSubview(item) }
        art.isHidden = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("pushの送信内容")
    }

    required init?(coder: NSCoder) { fatalError() }

    func confirm(activation: MenuActivation? = nil, beginSending: @escaping () -> Bool) async -> Bool {
        self.beginSending = beginSending
        return await withCheckedContinuation { continuation in
            answer = continuation
            window?.makeFirstResponder(cancel)
            activation?.activateIfNeeded()
        }
    }

    @objc private func choose(_ sender: NSButton) {
        guard let answer else { return }
        self.answer = nil
        defer { beginSending = nil }
        if sender === send, window != nil, beginSending?() == true {
            phase = .sending
            for item in [cancel, send, scroll] as [NSView] { item.isHidden = true }
            art.start()
            title.stringValue = "\(preview.commits.count)件をpush中"
            detail.stringValue = preview.route
            window?.makeFirstResponder(previousResponder)
            setAccessibilityLabel(title.stringValue)
            needsDisplay = true
            answer.resume(returning: true)
        } else {
            dismiss()
            answer.resume(returning: false)
        }
    }

    func dismiss() {
        guard superview != nil else { return }
        beginSending = nil
        dismissal?.cancel()
        dismissal = nil
        if let answer {
            self.answer = nil
            answer.resume(returning: false)
        }
        // 送信中に開いた候補の入力を、成功や失敗でパネルが閉じるときに取り消さない。
        if let window, (window.firstResponder as? NSTextView)?.isFieldEditor != true {
            window.makeFirstResponder(previousResponder)
        }
        removeFromSuperview()
        onDismiss?()
    }

    func complete() {
        phase = .success
        title.stringValue = "\(preview.commits.count)件をpushしました"
        detail.stringValue = preview.range
        setAccessibilityLabel(title.stringValue)
        art.complete()
        scheduleDismissal(after: successDuration)
    }

    override func viewDidMoveToWindow() {
        sawPrefix = false
    }

    private func scheduleDismissal(after delay: Duration) {
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            if !RowFeedbackStyle.reducesMotion {
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.3
                    animator().alphaValue = 0
                }
            }
            if !Task.isCancelled { dismiss() }
        }
    }

    /// 送信内容の確認中のキー。送信を始めたあとはペインが受け取る。
    func handle(_ event: NSEvent, tab: (TabCommand) -> Void) {
        let key = KeyStroke(event: event, editor: true)
        let prefix = sawPrefix
        sawPrefix = key == KeyStroke("g")
        if prefix && key == KeyStroke("t") { tab(.next); return }
        if prefix && key == KeyStroke("T") { tab(.previous); return }
        switch key {
        case KeyStroke("\u{1b}"), KeyStroke("q"): choose(cancel)
        case KeyStroke("\t"), KeyStroke("\u{19}"):
            if !event.isARepeat { window?.makeFirstResponder(window?.firstResponder === send ? cancel : send) }
        case KeyStroke("\r"), KeyStroke(" "):
            if !event.isARepeat { choose(window?.firstResponder === send ? send : cancel) }
        case KeyStroke("j"), KeyStroke("\u{f701}"): scroll.contentView.scroll(NSPoint(x: 0, y: scroll.contentView.bounds.minY + 40))
        case KeyStroke("k"), KeyStroke("\u{f700}"): scroll.contentView.scroll(NSPoint(x: 0, y: scroll.contentView.bounds.minY - 40))
        default: break
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return phase == .confirming ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        if phase == .success { dismiss() }
        else if phase == .confirming && !panel.contains(convert(event.locationInWindow, from: nil)) { choose(cancel) }
    }

    override func layout() {
        super.layout()
        let width = min(720, max(0, bounds.width - 24))
        let height = min(320, max(0, bounds.height - 16))
        panel = NSRect(x: floor((bounds.width - width) / 2), y: floor((bounds.height - height) / 2),
                       width: width, height: height)
        let inset: CGFloat = height < 220 ? 6 : 16
        send.frame.origin = NSPoint(x: panel.maxX - 16 - send.frame.width, y: panel.minY + inset)
        cancel.frame.origin = NSPoint(x: send.frame.minX - 10 - cancel.frame.width, y: send.frame.minY)
        let bottom = send.frame.maxY + inset
        scroll.frame = NSRect(x: panel.minX + 12, y: bottom, width: max(0, width - 24),
                              height: max(0, panel.maxY - inset - bottom))
        let pictureHeight = min(220, max(0, height - 60 - inset * 2))
        art.frame = NSRect(x: panel.midX - 55, y: panel.maxY - inset - pictureHeight,
                           width: 110, height: pictureHeight)
        title.frame = NSRect(x: panel.minX + 10, y: art.frame.minY - 32, width: max(0, width - 20), height: 22)
        detail.frame = title.frame.offsetBy(dx: 0, dy: -21)
        for button in [cancel, send] { button.updateHover() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor.black.withAlphaComponent(dark ? 0.46 : 0.28).setFill()
        bounds.fill()
        let shape = NSBezierPath(roundedRect: panel, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.shadowBlurRadius = 22
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.set()
        PaneStyle.candidates.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        PaneStyle.tabDivider.setStroke()
        shape.stroke()
    }
}
