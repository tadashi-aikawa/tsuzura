import AppKit
import TsuzuraCore

/// 方式とボタンは別に選ぶ。hard の追加確認に進んだときも、戻ったときもキャンセルから始める。
final class GitResetPanel: NSView, GitConfirmPanel {
    let plan: GitReset
    private(set) var mode = GitReset.Mode.mixed
    private(set) var confirmation: GitDiscardPanel?
    var finish: ((Bool) -> Void)?
    let cancel = GitPanelButton(title: "キャンセル  Esc", hoverColor: PaneStyle.buttonHover)
    let approve = GitPanelButton(title: "確認へ進む", hoverColor: PaneStyle.mode, hoverTextColor: PaneStyle.preview,
                                 fillColor: PaneStyle.mode, textColor: PaneStyle.preview)
    private var panel = NSRect.zero
    private let title = NSTextField(labelWithString: "選んだコミットへリセット")
    private let summary: [NSTextField]
    private let commits: [NSTextField]
    private let choices: [GitPanelButton]
    private let notice = NSTextField(labelWithString: "")
    private let changed: Bool
    private var approveSelected = false {
        didSet {
            (confirmation?.cancel ?? cancel).keyboardFocus = !approveSelected
            (confirmation?.restore ?? approve).keyboardFocus = approveSelected
        }
    }

    init(_ plan: GitReset, changed: Bool) {
        self.plan = plan
        self.changed = changed
        summary = [plan.movement, plan.target.subject, plan.root.path, plan.counts].map(NSTextField.init(labelWithString:))
        let more = plan.outgoing - plan.preview.count
        commits = (plan.preview + (more > 0 ? ["ほか\(more)件"] : [])).map(NSTextField.init(labelWithString:))
        choices = ["mixed　ステージを解除し、作業ツリーを残す",
                   "soft　　ステージと作業ツリーを残す",
                   "hard　 ステージと作業ツリーを移動先に合わせる"].map { title in
            let color: NSColor = title.hasPrefix("hard") ? PaneStyle.discardAllAccent : .labelColor
            return GitPanelButton(title: title, hoverColor: PaneStyle.buttonHover, hoverTextColor: color,
                                  fillColor: .clear, textColor: color)
        }
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        for label in summary + commits + [notice] {
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = label.stringValue
        }
        summary[0].font = .systemFont(ofSize: 13, weight: .medium)
        summary[2].textColor = .secondaryLabelColor
        for label in commits { label.textColor = .secondaryLabelColor }
        for label in [title] + summary + commits + [notice] { addSubview(label) }
        for button in choices + [cancel, approve] {
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        for button in choices { button.alignment = .left }
        updateChoices()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    private func updateChoices() {
        for (button, value) in zip(choices, GitReset.Mode.allCases) {
            button.title = (value == mode ? "  ◉   " : "  ○   ") + button.title.drop(while: { " ◉○".contains($0) })
        }
        approve.title = mode == .hard ? "確認へ進む" : "リセット"
        approve.isEnabled = mode != .mixed || plan.unsafeMixed.isEmpty
        approve.alphaValue = approve.isEnabled ? 1 : 0.4
        notice.textColor = .secondaryLabelColor
        if !approve.isEnabled {
            notice.stringValue = "ステージと作業ツリーが異なるため mixed は使えません　" + plan.unsafeMixed.joined(separator: "、")
            notice.textColor = PaneStyle.discardAllAccent
        } else if changed {
            notice.stringValue = "確認中に変更がありました。もう一度選んでください"
        } else {
            notice.stringValue = "j / k  方式を選択　　 Tab  ボタンを切り替え　　 Enter  決定"
        }
        notice.toolTip = notice.stringValue
        approveSelected = false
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
            approveSelected = false
            needsDisplay = true
        }
    }

    func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch KeyStroke(event: event) {
        case KeyStroke("\u{1b}"): decide(false)
        case KeyStroke("\r"): decide(approveSelected)
        case KeyStroke("\t"):
            if approve.isEnabled { approveSelected.toggle() }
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
        let compact = bounds.height < 266
        let showCommits = bounds.height >= 266 + CGFloat(commits.count) * 17
        let height: CGFloat = compact ? 198 : 258 + (showCommits ? CGFloat(commits.count) * 17 : 0)
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2), width: width, height: height)
        var y = panel.maxY - (compact ? 4 : 14)
        func place(_ view: NSView, _ size: CGFloat, indent: CGFloat = 0) {
            y -= size
            view.frame = NSRect(x: panel.minX + 16 + indent, y: y, width: max(0, width - 32 - indent), height: size)
        }
        place(title, 21)
        for (index, label) in summary.enumerated() {
            label.isHidden = compact && (index == 1 || index == 2)
            if !label.isHidden { place(label, 18) }
        }
        for label in commits {
            label.isHidden = !showCommits
            if showCommits { place(label, 17, indent: 12) }
        }
        y -= compact ? 2 : 7
        for button in choices { place(button, 26) }
        place(notice, 19)
        approve.frame.origin = NSPoint(x: panel.maxX - 16 - approve.frame.width, y: panel.minY + (compact ? 6 : 12))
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
