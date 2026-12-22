import AppKit
import TsuzuraCore

final class GitDiscardPanel: NSView {
    private let title = NSTextField(labelWithString: "未ステージの変更を戻しますか？")
    private let root: NSTextField
    let target: NSTextField
    private let notes: [NSTextField]
    let cancel = GitPanelButton(title: "キャンセル  Esc", hoverColor: PaneStyle.buttonHover)
    let restore = GitPanelButton(title: "変更を戻す  Enter", hoverColor: .systemRed, hoverTextColor: .white)
    private(set) var panel = NSRect.zero
    var finish: ((Bool) -> Void)?

    init(_ plan: GitStaging.Plan) {
        root = NSTextField(labelWithString: plan.snapshot.root.path)
        let count = "\(plan.count)件のファイル"
        let folder = plan.folder?.path.map { "\($0)/　\(count)" }
        target = NSTextField(labelWithString: folder ?? plan.singlePath ?? count)
        var lines = [String]()
        let trash = plan.trashCount
        if plan.count > trash { lines.append("追跡中のファイルで破棄した編集は復元できません。") }
        if trash > 0 { lines.append("新規ファイル\(trash)件はゴミ箱へ移します。") }
        if plan.skipped > 0 { lines.append("サブモジュール\(plan.skipped)件は変更しません。") }
        notes = lines.map { NSTextField(labelWithString: $0) }
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        root.font = .systemFont(ofSize: 12)
        root.textColor = .secondaryLabelColor
        target.font = .systemFont(ofSize: 13, weight: .medium)
        for label in [root, target] {
            label.toolTip = label.stringValue
            label.lineBreakMode = .byTruncatingMiddle
        }
        for note in notes { note.font = .systemFont(ofSize: 12) }
        for label in [title, root, target] + notes { addSubview(label) }
        for button in [cancel, restore] {
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(title.stringValue)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    @objc private func choose(_ sender: NSButton) { finish?(sender === restore) }

    func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch KeyStroke(event: event) {
        case KeyStroke("\r"): finish?(true)
        case KeyStroke("\u{1b}"): finish?(false)
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) {
        if !panel.contains(convert(event.locationInWindow, from: nil)) { finish?(false) }
    }

    override func layout() {
        super.layout()
        let width = min(460, max(0, bounds.width - 24))
        let height = min(132 + 17 * CGFloat(notes.count), max(0, bounds.height - 8))
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2),
                       width: width, height: height)
        let inset: CGFloat = height < 132 + 17 * CGFloat(notes.count) ? 6 : 14
        let row = NSRect(x: panel.minX + 16, y: panel.maxY - inset - 20, width: width - 32, height: 20)
        title.frame = row
        root.frame = row.offsetBy(dx: 0, dy: -22)
        target.frame = row.offsetBy(dx: 0, dy: -40)
        for (index, note) in notes.enumerated() {
            note.frame = row.offsetBy(dx: 0, dy: -62 - CGFloat(index) * 17)
        }
        restore.frame.origin = NSPoint(x: panel.maxX - 16 - restore.frame.width, y: panel.minY + inset)
        cancel.frame.origin = NSPoint(x: restore.frame.minX - 10 - cancel.frame.width, y: restore.frame.minY)
        for button in [cancel, restore] { button.updateHover() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()
        let shape = NSBezierPath(roundedRect: panel, xRadius: 9, yRadius: 9)
        PaneStyle.preview.setFill()
        shape.fill()
        PaneStyle.tabDivider.setStroke()
        shape.stroke()
    }
}
