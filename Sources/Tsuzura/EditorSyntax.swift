import AppKit
import JavaScriptCore
import TsuzuraCore

// JSContextと文法はエディター間で共有する。文法状態と色は本文ごとに持つ。
@globalActor actor SyntaxActor {
    static let shared = SyntaxActor()
    private let queue = DispatchSerialQueue(label: "Tsuzura.editor-syntax", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

@SyntaxActor final class EditorSyntax {
    nonisolated static let byteLimit = EditorFile.limit
    private static let sharedFactory: JSValue? = {
        guard let source = try? WebPreview.resource("shiki.min.js"), let context = JSContext() else { return nil }
        context.evaluateScript(source)
        return context.objectForKeyedSubscript("previewSyntax")?.forProperty("editorSession")
    }()

    private var session: JSValue?
    private let factory: @SyntaxActor () -> JSValue?
    private let tokenizeTimeLimit: Int?
    private var grammar: String?
    private var theme: String?
    // 各行でUTF-16の色の終了位置とRGBを対にする。Swiftへ渡すのは再解析した行だけ。
    private var rows = [[Int]]()

    nonisolated init(tokenizeTimeLimit: Int? = nil, factory: @escaping @SyntaxActor () -> JSValue? = { EditorSyntax.sharedFactory }) {
        self.tokenizeTimeLimit = tokenizeTimeLimit
        self.factory = factory
    }

    // JSValueの解放もVMのロックを取るため、エディターを閉じたスレッドへ持ち出さない。
    isolated deinit {}

    func colors(for text: String, url: URL, dark: Bool,
                progress: (@Sendable (Int, [[Int]]) -> Void)? = nil) -> [[Int]] {
        guard !Task.isCancelled else { return [] }
        guard text.utf8.count <= Self.byteLimit,
              let language = (PreviewLanguage.file(url) ?? PreviewLanguage.shebang(in: text))?.grammar else {
            reset()
            return []
        }
        let name = dark ? "github-dark" : "github-light"
        if session == nil || grammar != language || name != theme {
            reset()
            let samples = WebPreview.frequentSources.compactMap { $0.0 == language ? $0.1 : nil }
            var arguments: [Any] = [language, name, samples]
            if let tokenizeTimeLimit { arguments.append(tokenizeTimeLimit) }
            session = factory()?.call(withArguments: arguments)
            grammar = language
            theme = name
        }
        let cancelled: @convention(block) () -> Bool = { Task.isCancelled }
        // 呼び直し中に別の行が未確定になった場合も、同じ本文で再解析する。
        let maxRetries = 4
        for pass in 0...maxRetries {
            guard !Task.isCancelled else { return [] }
            // JSが途中でキャンセルされると文法状態は更新されない。色のキャッシュも最後にまとめて更新する。
            var changed = [[Int]]()
            // JSContextがコールバックを回収するまで配列を保持しない。
            defer { changed = [] }
            var arguments: [Any] = [text, cancelled]
            if pass == 0, let progress {
                let receive: @convention(block) (Int32, JSValue) -> Void = { first, value in
                    guard let batch = value.toArray() as? [[Int]] else { return }
                    changed.append(contentsOf: batch)
                    progress(Int(first), batch)
                }
                arguments.append(receive)
            }
            let result = session?.call(withArguments: arguments)
            if result?.isNull == true { return [] }
            guard let patch = result, !patch.isUndefined,
                  let remaining = patch.forProperty("rows")?.toArray() as? [[Int]],
                  let first = patch.forProperty("first")?.toInt32(), let kept = patch.forProperty("kept")?.toInt32(),
                  first >= 0, kept >= 0, Int(first + kept) <= rows.count else {
                reset()
                return []
            }
            changed.append(contentsOf: remaining)
            let replaced = Int(first)..<(rows.count - Int(kept))
            if !replaced.isEmpty || !changed.isEmpty { rows.replaceSubrange(replaced, with: changed) }
            if patch.forProperty("unsettled")?.toBool() != true { break }
        }
        return rows
    }

    private func reset() {
        session = nil
        rows = []
    }
}

@MainActor final class EditorSyntaxDrawing: NSObject, @MainActor NSLayoutManagerDelegate {
    weak var editor: FileEditorView?
    private(set) var rows = [[Int]]()
    private var displayedText = ""
    private var palette = [Int: NSColor]()
    private let syntax = EditorSyntax()
    private(set) var pending: Task<Void, Never>?
    private var revision = 0

    func refresh() {
        pending?.cancel()
        pending = nil
        revision += 1
        guard let editor else { return }
        guard let length = editor.textView.textStorage?.length, length > 0, length <= EditorSyntax.byteLimit else {
            display([])
            return
        }
        let url = editor.file.url
        let language = PreviewLanguage.file(url)
        guard language == nil || language?.grammar != nil else {
            display([])
            return
        }
        let source = editor.model.text
        guard source.utf8.count <= EditorSyntax.byteLimit else {
            display([])
            return
        }
        if !rows.isEmpty { alignRows(to: source, model: editor.model) }
        displayedText = source
        pending = Task { [weak self, weak editor, syntax, revision] in
            guard !Task.isCancelled else { return }
            let dark = editor?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let colors = await syntax.colors(for: source, url: url, dark: dark) { [weak self] first, batch in
                Task { @MainActor [weak self] in
                    self?.display(batch, at: first, revision: revision)
                }
            }
            guard !Task.isCancelled else { return }
            self?.display(colors, for: source)
            self?.pending = nil
        }
    }

    deinit { pending?.cancel() }

    private func display(_ batch: [[Int]], at first: Int, revision: Int) {
        // 新しい編集や最終結果より後にMainActorへ届いた途中経過は捨てる。
        guard self.revision == revision, pending != nil, let editor else { return }
        if rows.isEmpty {
            rows = Array(repeating: [], count: editor.model.lineCount)
            editor.textView.layoutManager?.delegate = self
        }
        rows.replaceSubrange(first..<(first + batch.count), with: batch)
        editor.textView.needsDisplay = true
    }

    // 同じ行数ならその桁の色を保つ。改行が増減した場合だけ、共通の末尾の色を新しい行番号へ移す。
    private func alignRows(to source: String, model: VimEditor) {
        let delta = model.lineCount - rows.count
        guard delta != 0 else { return }
        let prefix = (displayedText as NSString).commonPrefix(with: source, options: .literal).utf16.count
        let first = model.line(at: prefix)
        let firstStart = model.start(of: first)
        let old = displayedText.utf16, new = source.utf16
        var oldStart = old.endIndex, newStart = new.endIndex
        let oldLimit = old.index(old.startIndex, offsetBy: firstStart)
        let newLimit = new.index(new.startIndex, offsetBy: firstStart)
        while oldStart > oldLimit && newStart > newLimit {
            let beforeOld = old.index(before: oldStart), beforeNew = new.index(before: newStart)
            guard old[beforeOld] == new[beforeNew] else { break }
            oldStart = beforeOld
            newStart = beforeNew
        }
        let suffixOffset = new.distance(from: new.startIndex, to: newStart)
        var suffixRow = model.line(at: suffixOffset)
        // 一致が行の途中から始まる場合、その次の完全な行から引き継ぐ。
        if suffixOffset != model.start(of: suffixRow) || (oldStart != old.startIndex && old[old.index(before: oldStart)] != 10) {
            suffixRow += 1
        }
        let oldSuffixRow = suffixRow - delta
        if delta > 0 {
            rows.insert(contentsOf: repeatElement([], count: delta), at: oldSuffixRow)
        } else {
            rows.removeSubrange(suffixRow..<oldSuffixRow)
        }
    }

    private func display(_ colors: [[Int]], for source: String = "") {
        guard !rows.isEmpty || !colors.isEmpty else { return }
        rows = colors
        displayedText = colors.isEmpty ? "" : source
        editor?.textView.layoutManager?.delegate = colors.isEmpty ? nil : self
        editor?.textView.needsDisplay = true
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                       forDrawingToScreen screen: Bool, atCharacterIndex index: Int,
                       effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
        guard let editor, let range, attrs[.foregroundColor] == nil else { return attrs }
        let row = editor.model.line(at: index)
        guard rows.indices.contains(row) else { return attrs }
        let start = editor.model.start(of: row)
        let lineEnd = row + 1 < editor.model.lineCount ? editor.model.start(of: row + 1) : layoutManager.textStorage?.length ?? index
        var end = min(NSMaxRange(range.pointee), lineEnd)
        guard end > index else { return attrs }
        // 選択範囲とIMEの未確定範囲はAppKitが描画する。その直前でも色の範囲を分ける。
        for excluded in [editor.textView.selectedRange(), editor.textView.markedRange()] where excluded.length > 0 && excluded.location != NSNotFound {
            if NSLocationInRange(index, excluded) {
                range.pointee = NSRange(location: index, length: min(end, NSMaxRange(excluded)) - index)
                return attrs
            }
            if index < excluded.location { end = min(end, excluded.location) }
        }
        let runs = rows[row]
        let column = index - start
        var lower = 0, upper = runs.count / 2
        while lower < upper {
            let middle = (lower + upper) / 2
            if runs[2 * middle] <= column { lower = middle + 1 } else { upper = middle }
        }
        guard lower < runs.count / 2 else {
            range.pointee = NSRange(location: index, length: end - index)
            return attrs
        }
        range.pointee = NSRange(location: index, length: min(end, start + runs[2 * lower]) - index)
        let rgb = runs[2 * lower + 1]
        guard rgb >= 0 else { return attrs }
        if palette[rgb] == nil {
            palette[rgb] = NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                                   blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        var result = attrs
        result[.foregroundColor] = palette[rgb]
        return result
    }
}
