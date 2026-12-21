import AppKit
import TsuzuraCore

/// ファイル用の入力・変換・描画を共用する。保存した下書きはパネルを閉じるまでメモリに置く。
final class GitCommitPanel: NSView {
    let editor: FileEditorView
    private let title = NSTextField(labelWithString: "コミットメッセージ")
    private let target = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private var panel = NSRect.zero
    private var saved = false
    private var busy = false
    private var notice = ""
    var finish: ((String?) -> Void)?

    init(_ changes: GitStaging, board: NSPasteboard) {
        editor = FileEditorView(file: .commitMessage, board: board, tracksGit: false)
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .boldSystemFont(ofSize: 13)
        target.stringValue = "\(changes.branch)　ステージ済み \(changes.count)件"
        target.toolTip = changes.root.path
        target.alignment = .right
        target.lineBreakMode = .byTruncatingMiddle
        position.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        for label in [status, position] { label.font = PaneFont.monospaced(ofSize: 12, weight: .regular) }
        for view in [editor, title, target, status, position] as [NSView] { addSubview(view) }
        editor.statusChanged = { [weak self] in self?.updateStatus() }
        _ = editor.key("i")
        updateStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        let width = max(0, min(510, bounds.width - 28))
        let height = max(0, min(210, bounds.height - 24))
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2),
                       width: width, height: height)
        title.frame = NSRect(x: panel.minX + 12, y: panel.maxY - 25, width: 142, height: 19)
        target.frame = NSRect(x: title.frame.maxX, y: title.frame.minY, width: max(0, width - 166), height: 19)
        editor.frame = NSRect(x: panel.minX + 1, y: panel.minY + 27, width: max(0, width - 2), height: max(0, height - 58))
        status.frame = NSRect(x: panel.minX + 12, y: panel.minY + 4, width: max(0, width - 100), height: 18)
        position.frame = NSRect(x: panel.maxX - 88, y: status.frame.minY, width: 76, height: 18)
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

    private func updateStatus() {
        let model = editor.model
        status.stringValue = [model.mode.rawValue, model.dirty ? "[+]" : "", model.pending, model.message, notice]
            .filter { !$0.isEmpty }.joined(separator: "　")
        status.toolTip = status.stringValue
        position.stringValue = "\(model.row + 1), \(model.column + 1)"
    }

    func failed(_ message: String) {
        busy = false
        notice = message
        updateStatus()
        window?.makeFirstResponder(editor.textView)
    }

    func handleEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        if busy { return true }
        let key = KeyStroke(event: event, editor: true)
        if key?.editorHalfPageCharacter != nil { return handle(event) }
        return key == KeyStroke("w", modifiers: .command) || key == KeyStroke("t", modifiers: .command)
    }

    func handle(_ event: NSEvent) -> Bool {
        guard !busy else { return true }
        let key = KeyStroke(event: event, editor: true)
        let model = editor.model
        if editor.textView.hasMarkedText() { return false }
        if model.mode == .insert, key?.editorCharacter != "\u{1b}" { return false }
        if event.modifierFlags.contains(.command), key?.editorHalfPageCharacter == nil { return false }
        guard let character = key?.editorHalfPageCharacter ?? key?.editorCharacter else { return true }
        notice = ""
        defer { updateStatus() }
        switch editor.key(character) {
        case .save(_, let close):
            editor.model.saveDraft()
            saved = true
            if !close { notice = "下書きを保存しました"; return true }
        case .close(let force):
            if force { finish?(nil); return true }
            guard !model.dirty else { notice = "未保存の変更があります。破棄するには :q!"; return true }
        default: return true
        }
        guard saved, !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            finish?(nil)
            return true
        }
        busy = true
        notice = "コミット中…"
        finish?(model.text)
        return true
    }
}
