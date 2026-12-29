import AppKit
import TsuzuraCore

/// Enterで方式を確定する。hard の追加確認だけはキャンセルから始める。
final class GitResetPanel: NSView, GitConfirmPanel {
    let plan: GitReset
    private(set) var mode: GitReset.Mode
    private(set) var confirmation: GitDiscardPanel?
    var finish: ((Bool) -> Void)?
    let cancel = GitPanelButton(title: "キャンセル", hoverColor: PaneStyle.buttonHover)
    let approve = GitPanelButton(title: "確認へ進む", hoverColor: PaneStyle.buttonHover, focusColor: PaneStyle.cursor)
    private var panel = NSRect.zero
    private let title: NSTextField
    let subject: NSTextField
    let counts: NSTextField
    let choices: [GitPanelButton]
    private let notices: [NSTextField]

    init(_ plan: GitReset, reselecting previousMode: GitReset.Mode?) {
        self.plan = plan
        mode = previousMode ?? .mixed
        title = NSTextField(labelWithString: "\(plan.branch) を \(plan.target.hash.prefix(7)) へリセット")
        subject = NSTextField(labelWithString: plan.target.subject)
        let leaving = plan.outgoing > 0 ? "外れるコミット \(plan.outgoing)件" : nil
        let joining = plan.incoming > 0 ? "入るコミット \(plan.incoming)件" : nil
        counts = NSTextField(labelWithString: [leaving, joining].compactMap { $0 }.joined(separator: "　"))
        choices = GitReset.Mode.allCases.map { _ in
            GitPanelButton(title: "", hoverColor: PaneStyle.button, fillColor: .clear)
        }
        var notes: [NSTextField] = []
        if previousMode != nil {
            notes.append(NSTextField(labelWithString: "確認中に変更がありました。もう一度選んでください"))
        }
        if !plan.unsafeMixed.isEmpty {
            let paths = plan.unsafeMixed.joined(separator: "、")
            let note = NSTextField(labelWithString: "ステージと作業ツリーが異なるため mixed は使えません　" + paths)
            note.textColor = PaneStyle.discardAllAccent
            notes.append(note)
        }
        notices = notes
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        counts.textColor = .secondaryLabelColor
        counts.alignment = .right
        for label in [title, subject, counts] + notices {
            if label !== title {
                label.font = .systemFont(ofSize: label === subject ? 13 : 12)
                label.lineBreakMode = .byTruncatingTail
            }
            label.toolTip = label.stringValue
            addSubview(label)
        }
        for button in choices + [cancel, approve] {
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        for button in choices {
            button.alignment = .left
            button.setAccessibilityRole(.radioButton)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(title.stringValue)
        updateChoices()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    private func updateChoices() {
        // チェック、方式名、説明の開始位置を、文字幅や選択状態によらず揃える。
        let style = NSMutableParagraphStyle()
        style.tabStops = [10, 31, 104].map { NSTextTab(textAlignment: .left, location: $0) }
        style.lineBreakMode = .byTruncatingTail
        for (button, value) in zip(choices, GitReset.Mode.allCases) {
            let selected = value == mode
            let detail = switch value {
            case .mixed: "変更を残し、ステージを解除"
            case .soft: "変更もステージも残す"
            case .hard: "ステージと作業ツリーの変更を破棄"
            }
            let text = NSMutableAttributedString(string: selected ? "\t✓\t" : "\t\t",
                                                 attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold)])
            text.append(NSAttributedString(string: value.rawValue + "\t",
                                           attributes: [.font: PaneFont.monospaced(ofSize: 13, weight: .semibold)]))
            let color: NSColor = value == .hard ? PaneStyle.discardAllAccent : .labelColor
            text.append(NSAttributedString(string: detail, attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                                        .foregroundColor: color]))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            button.attributedTitle = text
            button.selectedFill = selected ? PaneStyle.fileSelection : nil
            button.setAccessibilityLabel(value.rawValue + "　" + detail)
            button.setAccessibilitySelected(selected)
            button.setAccessibilityValue(selected)
        }
        approve.title = mode == .hard ? "確認へ進む" : "リセット"
        approve.isEnabled = mode != .mixed || plan.unsafeMixed.isEmpty
        approve.alphaValue = approve.isEnabled ? 1 : 0.4
        approve.keyboardFocus = approve.isEnabled
    }

    @objc private func choose(_ sender: NSButton) {
        if let index = choices.firstIndex(where: { $0 === sender }) {
            mode = GitReset.Mode.allCases[index]
            updateChoices()
        } else {
            decide(sender === approve)
        }
    }

    private func decide(_ approved: Bool) {
        if let confirmation {
            if approved { finish?(true); return }
            confirmation.removeFromSuperview()
            self.confirmation = nil
            for view in subviews { view.isHidden = false }
            updateChoices()
            needsLayout = true
            needsDisplay = true
        } else if !approved || mode != .hard {
            if !approved || approve.isEnabled { finish?(approved) }
        } else {
            let warning = GitDiscardPanel(reset: plan)
            warning.frame = bounds
            warning.finish = { [weak self] in self?.decide($0) }
            for view in subviews { view.isHidden = true }
            addSubview(warning)
            confirmation = warning
            warning.cancel.keyboardFocus = true
            needsDisplay = true
        }
    }

    func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch KeyStroke(event: event) {
        case KeyStroke("\u{1b}"): decide(false)
        case KeyStroke("\r"): decide(confirmation?.restore.keyboardFocus ?? true)
        case KeyStroke("\t"):
            guard let confirmation else { return }
            confirmation.restore.keyboardFocus.toggle()
            confirmation.cancel.keyboardFocus = !confirmation.restore.keyboardFocus
        case KeyStroke("j"), KeyStroke("\u{f701}"): move(1)
        case KeyStroke("k"), KeyStroke("\u{f700}"): move(-1)
        default: break
        }
    }

    private func move(_ step: Int) {
        let modes = GitReset.Mode.allCases
        guard confirmation == nil, let index = modes.firstIndex(of: mode), modes.indices.contains(index + step) else { return }
        mode = modes[index + step]
        updateChoices()
    }

    override func mouseDown(with event: NSEvent) {
        if !panel.contains(convert(event.locationInWindow, from: nil)) { decide(false) }
    }

    override func layout() {
        super.layout()
        guard confirmation == nil else { return }
        let width = min(520, max(0, bounds.width - 24))
        let extra = CGFloat(notices.count) * 18
        let compact = bounds.height < 220 + extra
        let height = (compact ? CGFloat(156) : 212) + extra
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2), width: width, height: height)
        let inset: CGFloat = compact ? 10 : 18
        let left = panel.minX + inset
        let available = max(0, width - 2 * inset)
        var y = panel.maxY - (compact ? 5 : 16)
        func place(_ view: NSView, _ size: CGFloat) {
            y -= size
            view.frame = NSRect(x: left, y: y, width: available, height: size)
        }
        place(title, 20)
        if !compact { y -= 4 }
        place(subject, 18)
        let countWidth = counts.stringValue.isEmpty ? 0 : min(available, ceil(counts.intrinsicContentSize.width) + 8)
        counts.frame = NSRect(x: left + available - countWidth, y: y, width: countWidth, height: 18)
        subject.frame.size.width = countWidth == 0 ? available : max(0, available - countWidth - 10)
        for note in notices { place(note, 18) }
        y -= compact ? 4 : 12
        for button in choices { place(button, compact ? 24 : 30) }
        approve.frame.origin = NSPoint(x: panel.maxX - inset - approve.frame.width, y: panel.minY + (compact ? 6 : 14))
        cancel.frame.origin = NSPoint(x: approve.frame.minX - 10 - cancel.frame.width, y: approve.frame.minY)
        for button in choices + [cancel, approve] { button.updateHover() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard confirmation == nil else { return }
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()
        let shape = NSBezierPath(roundedRect: panel, xRadius: 9, yRadius: 9)
        PaneStyle.preview.setFill()
        shape.fill()
        PaneStyle.tabDivider.setStroke()
        shape.stroke()
    }
}
