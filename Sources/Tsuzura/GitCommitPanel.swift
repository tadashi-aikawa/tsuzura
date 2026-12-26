import AppKit
import TsuzuraCore

/// ファイル用の入力・変換・描画を共用する。保存した下書きはパネルを閉じるまでメモリに置く。
final class GitCommitPanel: NSView {
    let editor: FileEditorView
    let title = NSTextField(labelWithString: "コミットメッセージ")
    let target = NSTextField(labelWithString: "")
    /// 修正する直前のコミットのhashと件名。新しいコミットでは nil。
    let amended: NSTextField?
    /// 修正で足すステージ済みの変更。HEADの行から始めると一覧に出ていないので、ここで確かめる。
    private var rows: [(mark: NSTextField, path: NSTextField)] = []
    private let more = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    let cancel = GitPanelButton(title: "キャンセル", hoverColor: PaneStyle.buttonHover)
    let commit = GitPanelButton(title: "コミット", hoverColor: PaneStyle.cursor, hoverTextColor: .white)
    private(set) var discardMessage: GitDiscardPanel?
    private let initialMessage: String
    private var panel = NSRect.zero
    private var saved = false
    private var busy = false
    var acceptsEditorMenu: Bool { !busy && discardMessage == nil }
    private var notice = ""
    var finish: ((String?) -> Void)?

    init(_ plan: GitStaging.Plan, board: NSPasteboard) {
        let changes = plan.snapshot
        editor = FileEditorView(file: .commitMessage(plan.amending?.message ?? ""), board: board, tracksGit: false)
        initialMessage = editor.model.text
        amended = plan.amending.map { NSTextField(labelWithString: "\($0.hash.prefix(7))  \($0.subject)") }
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .boldSystemFont(ofSize: 13)
        target.stringValue = "\(changes.branch)　ステージ済み \(changes.count)件"
        if let amended {
            title.stringValue = "直前のコミットを修正"
            if changes.count == 0 { target.stringValue = "\(changes.branch)　メッセージだけ" }
            amended.font = .systemFont(ofSize: 12)
            amended.textColor = .secondaryLabelColor
            amended.lineBreakMode = .byTruncatingTail
            amended.toolTip = plan.amending?.hash
            addSubview(amended)
            let files = changes.stagedFiles
            rows = files.prefix(3).map { $0.panelRow() }
            for row in rows { for label in [row.mark, row.path] { addSubview(label) } }
            if files.count > rows.count {
                more.stringValue = "ほか\(files.count - rows.count)件"
                more.toolTip = files.dropFirst(rows.count).prefix(50).map(\.path).joined(separator: "\n")
                more.font = .systemFont(ofSize: 12)
                more.textColor = .secondaryLabelColor
                addSubview(more)
            }
        }
        target.toolTip = changes.root.path
        target.alignment = .right
        target.lineBreakMode = .byTruncatingMiddle
        position.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        for label in [status, position] { label.font = PaneFont.monospaced(ofSize: 12, weight: .regular) }
        for view in [editor, title, target, status, position] as [NSView] { addSubview(view) }
        if amended == nil {
            cancel.toolTip = "キャンセル (ZQ)"
            commit.toolTip = "コミット (ZZ)"
            for button in [cancel, commit] {
                button.target = self
                button.action = #selector(choose(_:))
                addSubview(button)
            }
        }
        editor.statusChanged = { [weak self] in self?.updateStatus() }
        // 修正は既にある文を直すので、ファイルと同じくノーマルモードで始める。
        // ステージした変更を足すだけなら、文を変えずに ZZ で確定できる。
        if amended == nil { _ = editor.key("i") } else { editor.model.savesUnchanged = true }
        updateStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        let width = max(0, min(510, bounds.width - 28))
        let line: CGFloat = amended == nil ? 0 : 20
        // 高さが足りないときはファイルの行を省く。件数と本文は残す。
        let labels = rows.map(\.path) + (more.stringValue.isEmpty ? [] : [more])
        let full = labels.isEmpty ? 0 : 18 * CGFloat(labels.count) + 6
        let list = 210 + line + full <= bounds.height - 24 ? full : 0
        let buttons: CGFloat = amended == nil ? 34 : 0
        let height = max(0, min(210 + line + list + buttons, bounds.height - 24))
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2),
                       width: width, height: height)
        title.frame = NSRect(x: panel.minX + 12, y: panel.maxY - 25, width: 142, height: 19)
        target.frame = NSRect(x: title.frame.maxX, y: title.frame.minY, width: max(0, width - 166), height: 19)
        amended?.frame = NSRect(x: panel.minX + 12, y: panel.maxY - 45, width: max(0, width - 24), height: 17)
        commit.setFrameOrigin(NSPoint(x: panel.maxX - 12 - commit.frame.width, y: panel.minY + 8))
        cancel.setFrameOrigin(NSPoint(x: panel.minX + 12, y: panel.minY + 8))
        editor.frame = NSRect(x: panel.minX + 1, y: panel.minY + 27 + buttons, width: max(0, width - 2),
                              height: max(0, height - 58 - line - list - buttons))
        for (index, label) in labels.enumerated() {
            label.isHidden = list == 0
            label.frame = NSRect(x: panel.minX + 32, y: panel.maxY - 49 - 18 * CGFloat(index + 1),
                                 width: max(0, width - 44), height: 17)
            guard index < rows.count else { continue }
            rows[index].mark.isHidden = label.isHidden
            rows[index].mark.frame = NSRect(x: panel.minX + 12, y: label.frame.minY, width: 16, height: 16)
        }
        status.frame = NSRect(x: panel.minX + 12, y: panel.minY + 4 + buttons, width: max(0, width - 100), height: 18)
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
        cancel.isEnabled = !busy
        commit.isEnabled = !busy && !editor.textView.hasMarkedText()
            && !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        commit.alphaValue = commit.isEnabled ? 1 : 0.4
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
        if busy || discardMessage != nil { return true }
        let key = KeyStroke(event: event, editor: true)
        if key?.editorHalfPageCharacter != nil { return handle(event) }
        return key == KeyStroke("w", modifiers: .command) || key == KeyStroke("t", modifiers: .command)
    }

    func handle(_ event: NSEvent) -> Bool {
        if let discardMessage {
            discardMessage.handle(event)
            return true
        }
        guard !busy else { return true }
        let key = KeyStroke(event: event, editor: true)
        let model = editor.model
        if editor.textView.hasMarkedText() { return false }
        if model.mode == .insert, key?.editorCharacter != "\u{1b}" { return false }
        if event.modifierFlags.contains(.command), key?.editorHalfPageCharacter == nil { return false }
        // Z の長押しを、確定する ZZ の1打目にも2打目にも数えない。
        if event.isARepeat, key?.editorCharacter == "Z", !model.isEnteringText { return true }
        guard let character = key?.editorHalfPageCharacter ?? key?.editorCharacter else { return true }
        return handleEditorCharacter(character)
    }

    @discardableResult func handleEditorCharacter(_ character: Character) -> Bool {
        let model = editor.model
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
        submit()
        return true
    }

    @objc private func choose(_ button: NSButton) {
        guard !busy, discardMessage == nil else { return }
        if button === cancel {
            // :w で下書きを保存しても、欄を閉じると消える。dirty ではなく開いたときの文と比べる。
            let text = editor.model.text
            if !editor.textView.hasMarkedText(), text.isEmpty || text == initialMessage {
                finish?(nil)
                return
            }
            let confirmation = GitDiscardPanel(discardingMessage: target.stringValue)
            confirmation.frame = bounds
            confirmation.finish = { [weak self, weak confirmation] approved in
                guard let self, let confirmation, discardMessage === confirmation else { return }
                confirmation.removeFromSuperview()
                discardMessage = nil
                if approved { finish?(nil) }
                else { window?.makeFirstResponder(editor.textView) }
            }
            discardMessage = confirmation
            addSubview(confirmation)
            window?.makeFirstResponder(confirmation)
            return
        }
        guard commit.isEnabled, !editor.textView.hasMarkedText() else { return }
        submit()
    }

    private func submit() {
        busy = true
        notice = amended == nil ? "コミット中…" : "修正中…"
        updateStatus()
        finish?(editor.model.text)
    }
}
