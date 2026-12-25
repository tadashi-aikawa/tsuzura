import AppKit
import TsuzuraCore

/// ブランチを切り替える前の確認。今のブランチと移る先を上下に並べ、長い名前も1行ずつ見せる。
final class GitSwitchPanel: NSView, GitConfirmPanel {
    let title = NSTextField(labelWithString: "ブランチを切り替えますか？")
    private let root: NSTextField
    private let captions = ["今のブランチ", "移る先"].map { NSTextField(labelWithString: $0) }
    let source: NSTextField
    let destination: NSTextField
    private(set) var notes: [NSTextField] = []
    let cancel: GitPanelButton
    let approve: GitPanelButton
    private(set) var panel = NSRect.zero
    var finish: ((Bool) -> Void)?

    /// `changed` は、一度確認した後に内容が替わって出し直すとき。
    init(_ plan: GitSwitch, changed: Bool = false) {
        root = NSTextField(labelWithString: displayPath(plan.root.path, home: NSHomeDirectory()))
        source = NSTextField(labelWithString: plan.source)
        destination = NSTextField(labelWithString: plan.destination)
        cancel = GitPanelButton(title: "キャンセル  Esc", hoverColor: PaneStyle.buttonHover)
        approve = GitPanelButton(title: "切り替える  Enter", hoverColor: PaneStyle.mode, hoverTextColor: PaneStyle.preview,
                                 fillColor: PaneStyle.cursor, textColor: .white)
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        root.toolTip = plan.root.path
        for label in captions + [root] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
        }
        for label in [source, destination] {
            label.font = PaneFont.monospaced(ofSize: 13, weight: .medium)
            label.toolTip = label.stringValue
        }
        for label in [root, source, destination] { label.lineBreakMode = .byTruncatingMiddle }
        if changed { addNote("確認している間に状態が変わったため、まだ切り替えていません。") }
        if let tracking = plan.tracking { addNote("\(tracking) を追跡するローカルのブランチを作ります。") }
        if plan.dirtyCount > 0 {
            addNote("未コミットの変更\(plan.dirtyCount)件は、移る先へ持ち越します。")
            addNote("移る先のファイルと重なる変更があれば、切り替えません。")
        }
        if plan.leavesCommitBehind { addNote("今のコミットは、どのブランチとタグにも含まれていません。") }
        for label in [title, root, source, destination] + captions + notes { addSubview(label) }
        for button in [cancel, approve] {
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(title.stringValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func addNote(_ text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = text
        notes.append(label)
    }

    override var acceptsFirstResponder: Bool { true }

    @objc private func choose(_ sender: NSButton) { finish?(sender === approve) }

    override func mouseDown(with event: NSEvent) {
        if !panel.contains(convert(event.locationInWindow, from: nil)) { finish?(false) }
    }

    override func layout() {
        super.layout()
        let width = min(460, max(0, bounds.width - 24))
        let full = 151 + 17 * CGFloat(notes.count) + (notes.isEmpty ? 0 : 10)
        // 高さが足りないときは、作業ツリーのパスと余白を省く。ブランチ名・注意・ボタンは残す。
        let compact = full > bounds.height - 8
        let height = compact ? 88 + 16 * CGFloat(notes.count) : full
        let inset: CGFloat = compact ? 5 : 14
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2), width: width, height: height)
        var row = NSRect(x: panel.minX + 16, y: panel.maxY - inset - 20, width: max(0, width - 32), height: 20)
        title.frame = row
        row.size.height = 17
        root.isHidden = compact
        if !compact {
            row.origin.y -= 19
            root.frame = row
            row.origin.y -= 6
        }
        let caption = ceil(captions.map(\.intrinsicContentSize.width).max() ?? 0) + 12
        for (label, name) in zip(captions, [source, destination]) {
            row.origin.y -= compact ? 17 : 20
            label.frame = NSRect(x: row.minX, y: row.minY, width: caption, height: 17)
            name.frame = NSRect(x: row.minX + caption, y: row.minY, width: max(0, row.width - caption), height: 18)
        }
        if !compact { row.origin.y -= 10 }
        for note in notes {
            row.origin.y -= compact ? 16 : 17
            note.frame = row
        }
        approve.frame.origin = NSPoint(x: panel.maxX - 16 - approve.frame.width, y: panel.minY + inset)
        cancel.frame.origin = NSPoint(x: approve.frame.minX - 10 - cancel.frame.width, y: approve.frame.minY)
        for button in [cancel, approve] { button.updateHover() }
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
