import AppKit
import TsuzuraCore

/// 表示中のMarkdownだけを追う。プレビュー側のスクロールはエディターに戻さない。
@MainActor
final class MarkdownScroll: NSObject {
    weak var editor: FileEditorView?
    private weak var preview: PreviewController?
    private var lastBounds: NSRect?
    private var lastLine: CGFloat?
    private var cached: (text: String, changes: EditorGitDiff)?
    private var pending = false
    private(set) var running = false
    private var redrawn = false

    init(editor: FileEditorView, preview: PreviewController) {
        self.editor = editor
        self.preview = preview
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(schedule), name: NSView.boundsDidChangeNotification,
                           object: editor.scrollView.contentView)
        center.addObserver(self, selector: #selector(schedule), name: NSTextView.didChangeSelectionNotification,
                           object: editor.textView)
        schedule()
    }

    func didRender(keepingScroll: Bool, draft: Bool) {
        cached = nil
        if !keepingScroll { lastBounds = nil }
        // 書き足した行が表示範囲の外に出ることがあるので、カーソルが動いていなくても行を送る。
        if draft {
            redrawn = true
            lastLine = nil
        }
        schedule()
    }

    // 1打の途中で選択と表示範囲が何度も変わる。WebKitの応答待ちにも最後の位置だけを拾う。
    @objc private func schedule() {
        pending = true
        guard !running else { return }
        running = true
        Task { [weak self] in await self?.send() }
    }

    private func send() async {
        defer { running = false }
        while pending, let editor, editor.active, editor.window != nil,
              preview?.markdownScroll === self, let page = preview?.markdownPage {
            pending = false
            guard let position = position(in: editor) else { continue }
            var line = position.line
            if let source = preview?.markdownSource {
                let text = editor.model.dirty ? editor.model.text : editor.file.text
                if cached?.text != text {
                    // 編集中に外部で更新された場合も、表示している版に合わせる。
                    let changes = await EditorGitDiff.changes(from: source, to: text)
                    guard preview?.markdownScroll === self else { return }
                    guard preview?.markdownPage === page, preview?.markdownSource == source else { continue }
                    cached = (text, changes)
                    if pending { continue }
                }
                let row = Int(line)
                if let cached { line += CGFloat(cached.changes.originalRow(for: row) - row) }
            }
            // 差分の計算中にページが替わったときは、未送信の位置を次の描画で拾い直す。
            lastBounds = editor.scrollView.contentView.bounds
            lastLine = position.line
            let redrawn = redrawn
            self.redrawn = false
            try? await page.runScript("scrollMarkdown(line, fraction, moved, redrawn)",
                                      arguments: ["line": line, "fraction": position.fraction, "moved": position.moved,
                                                  "redrawn": redrawn])
        }
    }

    private func position(in editor: FileEditorView) -> (line: CGFloat, fraction: CGFloat, moved: Bool)? {
        let bounds = editor.scrollView.contentView.bounds
        guard bounds.height > 0 else { return nil }
        let text = editor.textView, model = editor.model
        // カーソルが見えないところまでホイールで動かしたときは表示範囲の中央を追う。
        let y: CGFloat, row: Int
        if let cursor = text.lineFragment(at: model.cursor), (bounds.minY...bounds.maxY).contains(cursor.midY) {
            y = cursor.midY
            row = model.row
        } else {
            y = bounds.midY
            guard let index = text.characterIndex(atY: y) else { return nil }
            row = model.line(at: index)
        }
        guard let rect = text.lineBounds(for: row, in: model), rect.height > 0 else { return nil }
        // 折り返した長い行の中も、表示行の位置に応じて進める。
        let line = CGFloat(row) + min(1, max(0, (y - rect.minY) / rect.height))
        let moved = lastBounds != bounds
        guard moved || lastLine != line else { return nil }
        // 開いた直後のレイアウトや保存では、利用者がプレビューだけを動かした位置を保つ。
        let staysAtTop = row == 0 && bounds.minY == 0 && (lastBounds?.minY ?? 0) == 0 && (lastLine ?? 0) < 1
        if staysAtTop {
            lastBounds = bounds
            lastLine = line
            return nil
        }
        let top = row == 0 && bounds.minY == 0
        return (top ? 0 : line, (y - bounds.minY) / bounds.height, moved)
    }
}
