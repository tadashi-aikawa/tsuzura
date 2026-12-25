import Foundation

extension KeyStroke {
    package var editorHalfPageCharacter: Character? {
        guard modifiers == .command || modifiers == .control else { return nil }
        switch key {
        case "d": return "\u{04}"
        case "u": return "\u{15}"
        default: return nil
        }
    }
}

package final class VimEditor {
    package static let tabWidth = 8
    package static let indentWidth = 4
    package static let scrollContext = 5
    package enum Mode: String { case normal = "NORMAL", insert = "INSERT", visual = "VISUAL", visualLine = "VISUAL LINE" }
    package enum Action: Equatable {
        case save(force: Bool, close: Bool), close(force: Bool), tab(TabCommand)
        case showGitDiff, moveGitDiff(forward: Bool), revertGitHunk
        case jump(op: String?, count: Int)
        case openFolder, keymap
        case openLink(EditorLink, externally: Bool)
        /// ファイル内のジャンプリストだけでは `count` 回移れない。
        case travelFile(count: Int, forward: Bool)
    }
    /// ファイルを離れたときのカーソルとジャンプリスト。
    package struct Place {
        fileprivate let position: EditorJumpList.Position
        fileprivate let jumps: EditorJumpList

        func steps(forward: Bool) -> Int { jumps.steps(from: position, forward: forward) }

        /// 指定の方向へ移れるだけ移った位置。
        func exhausted(forward: Bool) -> Self {
            let count = steps(forward: forward)
            var jumps = jumps
            guard count > 0, let end = jumps.travel(from: position, by: count, forward: forward) else { return self }
            return Self(position: end, jumps: jumps)
        }

        /// 外で短くなった本文に残っている行へ収めた位置。
        func fitted(to lineCount: Int) -> Self {
            var position = position, jumps = jumps
            position.row = min(position.row, lineCount - 1)
            jumps.keepRows(through: lineCount - 1)
            return Self(position: position, jumps: jumps)
        }
    }
    package enum ScrollRequest: Equatable { case top, center, bottom, halfPage(topRow: Int?) }
    package struct Register: Equatable {
        package let text: String
        package let linewise: Bool
        package init(_ text: String, linewise: Bool) { self.text = text; self.linewise = linewise }
    }
    package enum YankedRange: Equatable {
        case characters(NSRange)
        case lines(ClosedRange<Int>)
    }
    private struct Snapshot {
        let buffer: EditorBuffer
        var cursor: Int
        var lineEdits: [EditorJumpList.LineEdit] = []
        var peerCursors: [UUID: Int] = [:]
    }
    private struct InsertEdit { let offset: Int; let removed: Int; let text: String }
    private struct Change {
        var keys: String
        let visualLength: Int?
        let linewise: Bool
        var visualEnd: (rows: Int, column: Int)?
        var edits: [InsertEdit] = []
    }

    // 同じ本文への変更は、どのペインから取り消しても入力順に戻す。
    // カーソル、選択、入力途中のキー、検索とジャンプリストはペインごとに持つ。
    private final class Document {
        var buffer: EditorBuffer
        var saved: NSString
        var savedEndings: [EditorLineEnding]?
        var savedFinalEnding: EditorLineEnding?
        var dirty = false
        var past: [Snapshot] = []
        var future: [Snapshot] = []
        var revision = 0
        let editors = NSHashTable<VimEditor>.weakObjects()

        init(_ buffer: EditorBuffer) {
            self.buffer = buffer
            saved = buffer.string
            savedEndings = buffer.mixedEndings
            savedFinalEnding = buffer.finalEnding
        }
    }
    private let document: Document
    private let id = UUID()
    package var viewportAnchor: Int?
    var buffer: EditorBuffer { document.buffer }
    package var revision: Int { document.revision }
    package var dirty: Bool { document.dirty }
    package var canUndo: Bool { !document.past.isEmpty }
    package var canRedo: Bool { !document.future.isEmpty }
    package private(set) var cursor = 0
    package private(set) var mode = Mode.normal
    package private(set) var pending = ""
    package private(set) var message = ""
    package var register = Register("", linewise: false)
    package var didWriteRegister: ((Register) -> Void)?
    package var didYank: ((YankedRange) -> Void)?
    package var readRegister: (() -> Register)?
    package var viewportRows = 24 {
        didSet { if oldValue != viewportRows { scrollRows = nil } }
    }
    package private(set) var scrollRequest: ScrollRequest?
    private var scrollRows: Int?
    package var text: String { buffer.string as String }
    package var hasFinalNewline: Bool { buffer.finalEnding != nil }
    package var row: Int { buffer.line(cursor) }
    package var column: Int { buffer.slice(buffer.starts[row]..<cursor).count }
    package var lineCount: Int { buffer.starts.count }
    package func line(at offset: Int) -> Int { buffer.line(offset) }
    package func start(of line: Int) -> Int { buffer.starts[line] }
    package var selection: NSRange { NSRange(visualRange ?? cursor..<cursor) }
    private var jumps = EditorJumpList()
    private var lineEdits: [EditorJumpList.LineEdit] = []
    private var beforeInsert: Snapshot?
    private var currentChange: Change?
    private var lastChange: Change?
    private var replayingChange = false
    private var insertCount = 1
    // 数付き挿入の最初の1回が置き換えた範囲。IME の途中経過は回数分再生しない。
    private struct CountedInsert {
        let base: EditorBuffer
        let anchor: Int
        var range: Range<Int>

        mutating func record(_ old: NSRange, inserted: Int) {
            let lower = min(range.lowerBound, old.location)
            let upper = max(range.upperBound, NSMaxRange(old)) + inserted - old.length
            range = lower..<upper
        }
    }
    private var countedInsert: CountedInsert?
    private static let repeatSizeMessage = "繰り返すと本文が1 MiBを超えます"
    private let comment: EditorComment?
    private static let jumpMotions = "GnN*#{}%"
    private static let arrowMotions: [Character: Character] = [
        "\u{f700}": "k", "\u{f701}": "j", "\u{f702}": "h", "\u{f703}": "l"
    ]
    private var automaticIndent: Range<Int>?
    private var openIndent = ""
    private var anchor = 0
    private var desiredColumn: Int?
    private var highlightedPattern: EditorSearchPattern?
    private let searchHistory: EditorSearchHistory
    package private(set) var searchWrapped = false
    private var searchCache: (pattern: EditorSearchPattern, matches: EditorSearchMatches)?
    private var previousHighlights: EditorSearchHighlights?
    private var pendingScan: EditorSearchScan?

    private var displayedPattern: EditorSearchPattern? {
        if searchInput != nil, let prompt {
            return prompt.argument.isEmpty ? nil : prompt.pattern
        }
        return highlightedPattern
    }

    package var searchScan: EditorSearchScan? {
        guard let pattern = displayedPattern, searchCache?.pattern != pattern else { return nil }
        if buffer.end < 16 * 1024 { _ = matches(for: pattern); return nil }
        if pendingScan?.pattern != pattern { pendingScan = EditorSearchScan(pattern: pattern, text: text) }
        return pendingScan
    }

    package func apply(_ result: EditorSearchMatches, from scan: EditorSearchScan) -> Bool {
        guard scan === pendingScan, displayedPattern == scan.pattern else { return false }
        searchCache = (scan.pattern, result)
        previousHighlights = nil
        pendingScan = nil
        return true
    }

    private var displayedMatches: EditorSearchMatches? {
        guard let searchCache, displayedPattern == searchCache.pattern else { return nil }
        return searchCache.matches
    }

    package func searchHighlights(in visible: NSRange) -> ArraySlice<NSRange> {
        displayedHighlights?.intersecting(visible) ?? []
    }

    private var displayedHighlights: EditorSearchHighlights? {
        guard displayedPattern != nil else { return nil }
        return searchCache.map { EditorSearchHighlights($0.matches) } ?? previousHighlights
    }

    package var hasSearchHighlights: Bool { (displayedHighlights?.count ?? 0) > 0 }

    package var searchStatus: String {
        guard let highlights = displayedHighlights else { return "" }
        let total = highlights.count
        guard total > 0 else { return "一致する文字列がありません" }
        let mark = searchWrapped ? "W " : ""
        return "\(mark)[\(highlights.ordinal(at: cursor))/\(total)]"
    }

    private func matches(for pattern: EditorSearchPattern) -> EditorSearchMatches {
        if let searchCache, searchCache.pattern == pattern { return searchCache.matches }
        let matches = EditorSearchMatches(pattern, in: buffer.string)
        searchCache = (pattern, matches)
        previousHighlights = nil
        pendingScan = nil
        return matches
    }
    private var lastFind: (Character, Character)?
    private struct Prompt {
        let keys: String
        let prefix: Character
        let op: String?
        let count: Int
        let origin: Int
        var originalMatches: EditorSearchMatches?
        var argument = ""
        var history: EditorSearchHistory.Browse?
        var pattern: EditorSearchPattern { .parse(argument) }
    }
    private var prompt: Prompt?
    package var isEnteringText: Bool { mode == .insert || prompt != nil }
    package var enteringCommand: Bool { prompt?.prefix == ":" }
    package var searchInput: SearchDirection? {
        guard let prompt, prompt.prefix != ":" else { return nil }
        return prompt.prefix == "/" ? .forward : .backward
    }

    package func setSearchInput(_ text: String, deferringScan: Bool = false) {
        guard searchInput != nil, var prompt else { return }
        if prompt.argument != text { prompt.history = nil }
        prompt.argument = text
        self.prompt = prompt
        pending = prompt.keys + text
        if deferringScan, searchScan != nil { return }
        if let pattern = displayedPattern { _ = matches(for: pattern) }
        updateSearchCursor()
    }

    package func recallSearch(older: Bool, deferringScan: Bool = false) -> String? {
        guard searchInput != nil, var prompt else { return nil }
        if prompt.history == nil { prompt.history = searchHistory.browsing(prefix: prompt.argument) }
        guard let entry = prompt.history?.move(older: older) else { return nil }
        prompt.argument = entry
        self.prompt = prompt
        setSearchInput(entry, deferringScan: deferringScan)
        return entry
    }

    package func wordCompletion(for input: String) -> EditorWordCompletion? {
        guard let prompt, let direction = searchInput else { return nil }
        return EditorWordCompletion(input: input, source: text, origin: prompt.origin, forward: direction == .forward)
    }

    package func updateSearchCursor() {
        guard let direction = searchInput, let prompt else { return }
        let match = displayedMatches?.destination(from: prompt.origin, forward: direction == .forward, count: prompt.count)
        cursor = match.map { buffer.normal($0.range.location) } ?? prompt.origin
    }

    package init(_ text: String, searchHistory: EditorSearchHistory = .init()) {
        self.searchHistory = searchHistory
        comment = PreviewLanguage.shebang(in: text).flatMap(EditorComment.init)
        document = Document(EditorBuffer(text))
        document.editors.add(self)
    }

    package init(file: EditorFile, searchHistory: EditorSearchHistory = .init()) {
        self.searchHistory = searchHistory
        comment = (PreviewLanguage.file(file.url) ?? PreviewLanguage.shebang(in: file.text)).flatMap(EditorComment.init)
        var buffer = EditorBuffer(file.text, starts: file.starts, mixedEndings: file.mixedEndings, defaultEnding: file.defaultEnding)
        buffer.finalEnding = file.finalEnding
        document = Document(buffer)
        document.editors.add(self)
    }

    package init(sharing editor: VimEditor) {
        searchHistory = editor.searchHistory
        comment = editor.comment
        document = editor.document
        document.editors.add(self)
    }

    package func copyJumpList(from previous: VimEditor) {
        jumps = previous.jumps
        jumps.keepRows(through: lineCount - 1)
    }

    package var place: Place { Place(position: jumpPosition, jumps: jumps) }

    /// 別のファイルを開いて離れるときの位置。戻ってから進むと、記録した位置を通って次のファイルへ続く。
    package var departure: Place {
        var jumps = jumps
        jumps.record(jumpPosition)
        return Place(position: jumpPosition, jumps: jumps)
    }

    package func jumpSteps(forward: Bool) -> Int { place.steps(forward: forward) }

    /// 離れたときの位置へ戻し、続けて `count` 回移る。外で短くなったファイルでは残っている行に収める。
    package func restore(_ place: Place, travelling count: Int, forward: Bool) {
        jumps = place.jumps
        jumps.keepRows(through: lineCount - 1)
        move(to: place.position)
        if count > 0 { _ = travelJumpList(count: count, forward: forward) }
    }

    package func copySearch(from previous: VimEditor) {
        highlightedPattern = previous.highlightedPattern
    }

    package func markSaved(_ file: EditorFile) {
        document.saved = file.text as NSString
        document.savedEndings = file.mixedEndings
        document.savedFinalEnding = file.finalEnding
        updateDirty()
    }

    package func saveDraft() {
        document.saved = buffer.string
        document.savedEndings = buffer.mixedEndings
        document.savedFinalEnding = buffer.finalEnding
        updateDirty()
    }
    private func updateDirty() {
        document.dirty = !buffer.string.isEqual(to: document.saved as String) || buffer.mixedEndings != document.savedEndings
            || buffer.finalEnding != document.savedFinalEnding
    }
    private var snapshot: Snapshot {
        var item = Snapshot(buffer: buffer, cursor: cursor)
        if document.editors.count > 1 {
            for peer in document.editors.allObjects where peer !== self { item.peerCursors[peer.id] = peer.cursor }
        }
        return item
    }
    package var visual: Bool { mode == .visual || mode == .visualLine }

    /// 範囲選択では、選択した文字列を使う。`readsWiki` はカーソル位置だけで働く。
    package func link(readsLine: Bool = false, underCursorOnly: Bool = false, readsWiki: Bool = false) -> EditorLink {
        guard var range = visualRange else {
            let line = buffer.starts[row]..<buffer.lineEnd(row)
            return EditorLink(text: buffer.string, row: line, cursor: cursor, readsLine: readsLine,
                              underCursorOnly: underCursorOnly, readsWiki: readsWiki)
        }
        if readsLine {
            // 選択の直後の `:12` も読む。
            let rest = NSRange(range.upperBound..<max(range.upperBound, buffer.lineEnd(buffer.line(max(anchor, cursor)))))
            let suffix = buffer.string.range(of: "^:[0-9]+", options: .regularExpression, range: rest)
            if suffix.location != NSNotFound { range = range.lowerBound..<NSMaxRange(suffix) }
        }
        return EditorLink(selection: buffer.slice(range), readsLine: readsLine)
    }

    private var visualRange: Range<Int>? {
        guard visual else { return nil }
        let first = min(anchor, cursor), last = max(anchor, cursor)
        if mode == .visualLine { return lineRange(buffer.line(first), buffer.line(last)) }
        return first..<buffer.next(last)
    }
    private func lineRange(_ first: Int, _ last: Int) -> Range<Int> {
        buffer.starts[first]..<min(buffer.end, buffer.lineEnd(last) + 1)
    }

    package func placeCursor(_ offset: Int, moving: Bool = true) {
        if moving { searchWrapped = false }
        let position = mode == .insert ? min(max(0, offset), buffer.end) : buffer.normal(offset)
        // 挿入中にカーソルを移した場合、Neovim は残りの回数を取り消す。
        if moving, position != cursor { cancelCountedInsert() }
        cursor = position
        desiredColumn = nil
    }

    private func cancelCountedInsert() {
        guard countedInsert != nil, var keys = currentChange?.keys[...] else { return }
        countedInsert = nil
        _ = Self.count(&keys)
        currentChange?.keys = String(keys)
    }

    /// 残りの回数の挿入と自動インデントの取り消しをやめ、続くEscで本文が変わらないようにする。
    package func keepInsertAsTyped() {
        cancelCountedInsert()
        automaticIndent = nil
    }

    // IME が書き換えた範囲も同じ挿入セッションに含める。確定前の文字には Vim のキー解釈を掛けない。
    package func insert(_ text: String, replacing range: NSRange) {
        guard mode == .insert, range.location >= 0, NSMaxRange(range) <= buffer.end else { return }
        // 入力メソッドが離れた位置を指定した場合も、間にある未編集の本文を再生対象にしない。
        if let span = countedInsert?.range, range.location > span.upperBound || NSMaxRange(range) < span.lowerBound {
            cancelCountedInsert()
        }
        automaticIndent = nil
        // ドットで別の行へ再生するときにも、元の文字と幅が違う絵文字や結合文字を丸ごと扱う。
        let distance = buffer.slice(min(range.location, cursor)..<max(range.location, cursor)).count
        let edit = InsertEdit(offset: range.location < cursor ? -distance : distance,
                              removed: buffer.slice(range.location..<NSMaxRange(range)).count, text: text)
        // IME が直前の挿入の末尾を変換したら、確定後の文字だけで同じ変更を再生できる。
        if edit.removed > 0, edit.offset == -edit.removed, let last = currentChange?.edits.last,
           last.offset == 0, last.removed == 0, edit.removed <= last.text.count {
            currentChange?.edits.removeLast()
            currentChange?.edits.append(InsertEdit(offset: 0, removed: 0,
                                                   text: String(last.text.dropLast(edit.removed)) + text))
        } else {
            currentChange?.edits.append(edit)
        }
        countedInsert?.record(range, inserted: text.utf16.count)
        replace(range.location..<NSMaxRange(range), with: text)
        cursor = range.location + text.utf16.count
        updateDirty()
    }

    private func remember(_ previous: Snapshot, change: Change?) {
        defer { lineEdits.removeAll(keepingCapacity: true) }
        guard !previous.buffer.string.isEqual(to: text) || previous.buffer.mixedEndings != buffer.mixedEndings
            || previous.buffer.finalEnding != buffer.finalEnding else { return }
        var entry = previous
        entry.lineEdits = lineEdits
        document.past.append(entry)
        // 長いファイルを反復編集しても、履歴だけで際限なくメモリを使わない。
        var units = 0
        let kept = document.past.reversed().prefix { item in
            units += item.buffer.end + item.buffer.starts.count * 4 + item.lineEdits.count * 12
            return units <= 8 * 1024 * 1024
        }.count
        document.past.removeFirst(max(document.past.count - max(1, min(128, kept)), 0))
        document.future.removeAll()
        if let change { lastChange = change }
        updateDirty()
    }

    private func restore(_ item: Snapshot) {
        // 取り消し・やり直しではスナップショットを丸ごと戻す。両端の共通部分は引き続き描く。
        var changed = 0..<0, inserted = 0
        if displayedHighlights != nil || document.editors.count > 1 {
            let old = buffer.string, new = item.buffer.string
            var start = 0, oldEnd = old.length, newEnd = new.length
            while start < min(oldEnd, newEnd), old.character(at: start) == new.character(at: start) { start += 1 }
            while oldEnd > start, newEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
                oldEnd -= 1
                newEnd -= 1
            }
            changed = start..<oldEnd
            inserted = newEnd - start
            adjustSearchHighlights(replacing: changed, inserted: inserted)
        }
        let previous = buffer
        document.buffer = item.buffer
        // 空行の上下どちらに行を戻しても、復元する文字列が改行で終わることがある。
        let above = item.lineEdits.contains { $0.start <= previous.line(changed.lowerBound) }
        didReplace(changed, inserted: inserted, previous: previous, insertingAbove: above)
        // 全削除で全員の位置が0になったときだけ、置換範囲からは復元できない位置を履歴から戻す。
        if previous.end == 0, !item.peerCursors.isEmpty {
            for peer in document.editors.allObjects where peer !== self {
                if let offset = item.peerCursors[peer.id] { peer.cursor = buffer.normal(offset) }
            }
        }
        cursor = buffer.normal(item.cursor)
        updateDirty()
    }

    private var jumpPosition: EditorJumpList.Position { .init(row: row, column: cursor - buffer.starts[row]) }

    package func jump(to offset: Int, op: String?) {
        guard !isEnteringText, offset >= 0, offset < buffer.end else { return }
        jumps.record(jumpPosition)
        // flash.nvim のオペレーターは、一致の先頭を含む文字単位の選択と同じ範囲に効く。
        // ドットでもラベルを打ち直さず、確定した選択の長さを使う。
        if let op {
            anchor = buffer.normal(offset)
            mode = .visual
            applyKeys(op[...])
        } else {
            placeCursor(offset)
        }
    }

    package typealias DisplayLineTarget = (_ step: Int, _ operating: Bool) -> Int?

    private func applyKeys(_ keys: Substring, displayLineTarget: DisplayLineTarget = { _, _ in nil }) {
        // 「_」はオペレーターとしてだけ使い、ビジュアルモードのキー割り当ては増やさない。
        var command = keys
        _ = Self.count(&command)
        if command == "_", let range = visualRange {
            let previous = snapshot
            let change = Change(keys: "_", visualLength: buffer.slice(range).count, linewise: false)
            operate("_", change, range: range)
            mode = .normal
            cursor = buffer.normal(cursor)
            remember(previous, change: change)
            return
        }
        for key in keys { self.key(key, displayLineTarget: displayLineTarget) }
    }

    /// 行番号を指定して開いたときの移動。1から数え、本文より後ろの行は最後の行にする。
    /// 本文は変えない。入力途中のキーと選択を終え、挿入中ならクリックと同じくカーソルだけを移す。
    package func go(toLine line: Int, recordingJump: Bool) {
        cancelPending()
        if visual { mode = .normal; cursor = buffer.normal(cursor) }
        if recordingJump { jumps.record(jumpPosition) }
        // 移る先が今の位置と同じでも、数付き挿入の残りの回数を繰り返さない。
        cancelCountedInsert()
        placeCursor(buffer.starts[min(max(line, 1), lineCount) - 1])
    }

    package func moveGitDiff(_ diff: EditorGitDiff, forward: Bool) {
        guard let target = diff.jumpTarget(from: row, forward: forward, lineCount: lineCount) else { return }
        jumps.record(jumpPosition)
        placeCursor(buffer.starts[target])
    }

    package func revertGitHunk(_ diff: EditorGitDiff, base: EditorGitBase) {
        guard mode == .normal, let hunk = diff.hunk(at: row, lineCount: lineCount, includingAdditions: true) else { return }
        guard base.existsInHead else {
            message = "HEADにこのファイルがないため差分を戻せません"
            return
        }
        let previous = snapshot
        let first = hunk.new.lowerBound
        let last = hunk.new.upperBound
        var start = first < lineCount ? buffer.starts[first] : buffer.end
        let end = last < lineCount ? buffer.starts[last] : buffer.end
        var replacement = base.original(hunk)
        // Gitは改行を直前の行に含める。本文末尾に空の編集行だけが残る場合も
        // 最終改行を別に持つバッファの形式に戻す。
        let reachesEnd = last == lineCount || (!hasFinalNewline && end == buffer.end)
        let terminated = replacement.hasSuffix("\n") || (hunk.old.isEmpty && first > 0)
        if reachesEnd {
            if replacement.hasSuffix("\n") { replacement.removeLast() }
            if first == lineCount { replacement = "\n" + replacement }
            if hunk.old.isEmpty && first > 0 { start -= 1 }
        }
        guard text.utf8.count - buffer.slice(start..<end).utf8.count + replacement.utf8.count <= EditorFile.limit else {
            message = "差分を戻すと本文が1 MiBを超えます"
            return
        }
        let originalRow = row
        replace(start..<end, with: replacement, linewiseStart: first + min(hunk.old.count, hunk.new.count))
        if reachesEnd { document.buffer.restoreTailEndings(from: previous.buffer, terminated: terminated) }
        if hunk.new.isEmpty {
            // 最終行の上下に削除があるとき、続けて下側も戻せるよう元の行に残す。
            let shift = first <= originalRow ? replacement.utf16.count : 0
            placeCursor(previous.cursor + shift)
        } else {
            placeCursor(buffer.starts[min(first, lineCount - 1)])
        }
        remember(previous, change: nil)
    }

    private func travelJumpList(count: Int, forward: Bool) -> Bool {
        guard let position = jumps.travel(from: jumpPosition, by: count, forward: forward) else { return false }
        if position.row < lineCount { move(to: position) }
        return true
    }

    private func move(to position: EditorJumpList.Position) {
        desiredColumn = nil
        let target = min(position.row, lineCount - 1)
        let start = buffer.starts[target]
        cursor = buffer.normal(start + min(position.column, buffer.lineEnd(target) - start))
    }

    private func replace(_ range: Range<Int>, with text: String, startsOnNewLine: Bool = false,
                         linewiseStart: Int? = nil, removingAllLines: Bool = false) {
        let oldCount = lineCount
        let first = buffer.line(range.lowerBound)
        let last = buffer.line(range.upperBound)
        adjustSearchHighlights(replacing: range, inserted: text.utf16.count)
        let previous = document.editors.count > 1 ? buffer : nil
        document.buffer.replace(range, with: text, removingAllLines: removingAllLines)
        let above = linewiseStart.map { $0 <= first } ?? startsOnNewLine
        didReplace(range, inserted: text.utf16.count, previous: previous, insertingAbove: above)
        let delta = lineCount - oldCount
        guard delta != 0 else { return }
        let edit: EditorJumpList.LineEdit
        if removingAllLines {
            // 空のバッファの1行も置換に含め、取り消しでその位置が末尾へずれないようにする。
            edit = .init(start: 0, removed: oldCount, inserted: lineCount)
        } else {
            let start = linewiseStart ?? (startsOnNewLine ? first : first + 1)
            let removed = linewiseStart == nil ? last - first : max(0, -delta)
            edit = .init(start: start, removed: removed, inserted: removed + delta)
        }
        adjustJumps(edit)
        lineEdits.append(edit)
    }

    private func adjustJumps(_ edit: EditorJumpList.LineEdit) {
        for editor in document.editors.allObjects { editor.jumps.adjust(edit) }
    }

    private func didReplace(_ range: Range<Int>, inserted: Int, previous: EditorBuffer?, insertingAbove: Bool) {
        document.revision &+= 1
        searchCache = nil
        pendingScan = nil
        guard let previous, document.editors.count > 1 else { return }
        func shifted(_ offset: Int) -> Int {
            if offset < range.lowerBound { return buffer.normal(offset) }
            // 行単位のインデントや大小変換では、置換された範囲内でも元の行と桁を残す。
            if offset < range.upperBound {
                let oldRow = previous.line(offset)
                let column = offset - previous.starts[oldRow]
                let last = range.lowerBound + inserted
                let row = min(oldRow, buffer.line(last))
                return buffer.normal(min(last, buffer.lineEnd(row), buffer.starts[row] + column))
            }
            // 空行の先頭と末尾は同じ位置。O や行単位の貼り付けは元の空行を下げ、o は下げない。
            if !insertingAbove, offset == range.lowerBound, range.isEmpty, previous.lineEnd(previous.line(offset)) == offset {
                return buffer.normal(offset)
            }
            return buffer.normal(offset + inserted - range.count)
        }
        for peer in document.editors.allObjects where peer !== self {
            peer.cursor = shifted(peer.cursor)
            if peer.visual { peer.anchor = shifted(peer.anchor) }
            peer.viewportAnchor = peer.viewportAnchor.map(shifted)
            peer.desiredColumn = nil
            peer.previousHighlights = nil
            peer.searchCache = nil
            peer.pendingScan = nil
        }
    }

    private func adjustSearchHighlights(replacing range: Range<Int>, inserted: Int) {
        previousHighlights = displayedHighlights
        previousHighlights?.adjust(replacing: range, inserted: inserted)
    }

    private func restoreHistory(_ item: Snapshot, undo: Bool) {
        jumps.record(jumpPosition)
        if undo {
            for edit in item.lineEdits.reversed() { adjustJumps(edit.inverse) }
        } else {
            for edit in item.lineEdits { adjustJumps(edit) }
        }
        restore(item)
    }

    private func replayInsert(_ edits: [InsertEdit]) {
        for edit in edits {
            var start = cursor
            if edit.offset < 0 {
                for _ in 0..<(-edit.offset) { start = buffer.previous(start) }
            } else { start = advanced(start, by: edit.offset, limit: buffer.end) }
            let end = advanced(start, by: edit.removed, limit: buffer.end)
            insert(edit.text, replacing: NSRange(start..<end))
        }
    }

    package func cancelPending() {
        if searchInput != nil, let prompt {
            cursor = prompt.origin
            if let original = prompt.originalMatches, let highlightedPattern { searchCache = (highlightedPattern, original) }
        }
        pending = ""; prompt = nil; desiredColumn = nil
    }

    private func finishInsert() {
        if let indent = automaticIndent {
            // カーソルがほかの行へ移っていれば、その位置に残す。
            let moved = cursor >= indent.upperBound ? cursor - indent.count : min(cursor, indent.lowerBound)
            replace(indent, with: "")
            cursor = moved
            automaticIndent = nil
            openIndent = ""
            if currentChange?.edits.isEmpty == true, countedInsert != nil {
                countedInsert = CountedInsert(base: buffer, anchor: cursor, range: cursor..<cursor)
            } else {
                countedInsert?.record(NSRange(indent), inserted: 0)
            }
        }
        if let countedInsert { repeatInsertion(countedInsert, times: insertCount - 1) }
        mode = .normal
        if cursor > buffer.starts[row] { cursor = buffer.previous(cursor) }
        cursor = buffer.normal(cursor)
        if let beforeInsert {
            if replayingChange && (message == Self.repeatSizeMessage || (text.utf8.count > EditorFile.limit
                && text.utf8.count > (beforeInsert.buffer.string as String).utf8.count)) {
                for edit in lineEdits.reversed() { adjustJumps(edit.inverse) }
                lineEdits.removeAll(keepingCapacity: true)
                restore(beforeInsert)
                message = Self.repeatSizeMessage
            } else { remember(beforeInsert, change: currentChange) }
        }
        countedInsert = nil
        beforeInsert = nil
        currentChange = nil
        openIndent = ""
    }

    // カーソルの両側で、前回の挿入のうち次回の削除を免れる部分だけを回数分つなぐ。
    // Backspace や範囲置換も、元の本文の削除範囲と最終文字列を求めて1回で適用する。
    private func repeatInsertion(_ change: CountedInsert, times: Int) {
        let lower = min(change.range.lowerBound, cursor), upper = max(change.range.upperBound, cursor)
        let originalEnd = change.base.end - (buffer.end - upper)
        let leftDelete = change.base.slice(lower..<change.anchor).count
        let rightDelete = change.base.slice(change.anchor..<originalEnd).count
        let newLine = currentChange?.keys.last == "o" || currentChange?.keys.last == "O"
        let prefix = newLine ? "\n" + openIndent : ""
        let left = String(prefix.dropLast(min(leftDelete, prefix.count))) + buffer.slice(lower..<cursor)
        let right = buffer.slice(cursor..<upper)
        let eraseLeft = max(0, leftDelete - prefix.count)
        let leftKept = String(left.dropLast(min(eraseLeft, left.count)))
        let rightKept = String(right.dropFirst(min(rightDelete, right.count)))
        // 最初の削除を越えた分だけ、続く各回がさらに元の本文を削る。
        func totalErase(_ first: Int, inserted: Int) -> Int {
            let extra = Self.product(times - 1, max(0, first - inserted))
            return first + min(Int.max - first, extra)
        }
        var start = cursor
        for _ in 0..<totalErase(eraseLeft, inserted: left.count) {
            if start == 0 { break }
            start = buffer.previous(start)
        }
        let end = advanced(cursor, by: totalErase(rightDelete, inserted: right.count), limit: buffer.end)
        let bytes = text.utf8.count
        let fixed = bytes - buffer.slice(start..<end).utf8.count + left.utf8.count + right.utf8.count
        let unit = leftKept.utf8.count + rightKept.utf8.count
        let limit = max(EditorFile.limit, bytes)
        guard fixed <= limit, unit == 0 || times - 1 <= (limit - fixed) / unit else {
            message = Self.repeatSizeMessage
            return
        }
        let before = (leftKept.isEmpty ? "" : String(repeating: leftKept, count: times - 1)) + left
        let after = right + (rightKept.isEmpty ? "" : String(repeating: rightKept, count: times - 1))
        replace(start..<end, with: before + after)
        cursor = start + before.utf16.count
    }

    package func newline(at offset: Int) -> String {
        let row = buffer.line(offset)
        return "\n" + buffer.slice(buffer.starts[row]..<min(offset, buffer.firstNonblank(row)))
    }

    package func didAutoindent(_ replacement: String) {
        let length = replacement.utf16.count - 1
        if length > 0, cursor >= length { automaticIndent = (cursor - length)..<cursor }
    }

    @discardableResult package func key(_ key: Character, viewportTop: Int? = nil,
                                        displayLineTarget: DisplayLineTarget = { _, _ in nil },
                                        wrappedPageTarget: (Int) -> Int? = { _ in nil }) -> Action? {
        searchWrapped = false
        message = ""
        scrollRequest = nil
        if mode == .insert {
            if key == "\u{1b}" {
                finishInsert()
            } else {
                let start = key == "\u{7f}" ? buffer.previous(cursor) : cursor
                let newline = key == "\r" || key == "\n"
                let value = key == "\u{7f}" ? "" : newline ? self.newline(at: cursor) : String(key)
                insert(value, replacing: NSRange(start..<cursor))
                if newline { didAutoindent(value) }
            }
            return nil
        }
        if key == "\u{1b}" {
            if mode == .normal, prompt == nil { highlightedPattern = nil }
            mode = .normal
            cursor = buffer.normal(cursor)
            cancelPending()
            return nil
        }
        if (key == "\u{0f}" || key == "\t") && (visual || prompt != nil) { return nil }
        if var prompt {
            if prompt.prefix == ":", Self.arrowMotions[key] != nil { return nil }
            if key == "\r" || key == "\n" {
                self.pending = ""
                self.prompt = nil
                return command(prompt)
            }
            if key == "\u{7f}" {
                guard !prompt.argument.isEmpty else { cancelPending(); return nil }
                prompt.argument.removeLast()
            } else { prompt.argument.append(key) }
            if prompt.prefix == ":" {
                self.prompt = prompt
                pending = prompt.keys + prompt.argument
            } else { setSearchInput(prompt.argument) }
            return nil
        }
        pending.append(key == "\u{7f}" || key == "\u{08}" ? "h" : Self.arrowMotions[key] ?? key)
        var input = pending[...]
        if mode == .normal && pending == " " { return nil }
        let firstCount = Self.count(&input)
        guard let first = input.first else { return nil }
        let op = visual ? nil : Self.takeOperator(&input)
        let secondCount = op != nil ? Self.count(&input) : nil
        guard let motion = input.popFirst() else { return nil }
        let needsArgument = "ftFTrgZz".contains(motion) || ((op != nil || visual) && "ia".contains(motion))
        let argument = input.popFirst()
        if needsArgument && argument == nil { return nil }
        let count = Self.product(firstCount ?? 1, secondCount ?? 1)
        if "/?".contains(motion) || (op == nil && motion == ":") {
            prompt = Prompt(keys: pending, prefix: motion, op: op, count: count, origin: cursor,
                            originalMatches: displayedMatches)
            return nil
        }
        let keys = pending
        pending = ""
        if motion == "s" { return .jump(op: op, count: count) }
        let recordsJump = Self.jumpMotions.contains(motion) || (motion == "g" && argument == "g")
        // r や f の引数に制御文字を使わない。範囲選択中の g は連番に使う。
        let numberKey = key == "\u{01}" || key == "\u{18}"
        let progressive = visual && first == "g" && numberKey
        if numberKey && first != key && !progressive { return nil }
        let movePastPut = op == nil && motion == "g" && (argument == "p" || argument == "P")
        let commandKey = movePastPut || progressive ? key : motion
        if mode == .normal {
            if keys == "g?" { return .keymap }
            if keys == "gt" { return .tab(.next) }
            if keys == "gT" { return .tab(.previous) }
            if keys == " o" || keys == " O" { return .openFolder }
            if keys == " d" { return .showGitDiff }
            if keys == " u" || keys == " U" { return .revertGitHunk }
            if keys == " j" || keys == " J" { return .moveGitDiff(forward: true) }
            if keys == " k" || keys == " K" { return .moveGitDiff(forward: false) }
        }
        if keys == "gf" || keys == "gF" || keys == "gx" {
            let target = link(readsLine: keys == "gF", readsWiki: keys != "gx")
            if visual {
                mode = .normal
                cursor = buffer.normal(cursor)
            }
            return .openLink(target, externally: keys == "gx")
        }
        // 選択中に使える編集は選択範囲に適用する。通常モード専用の変更で起点を無効にしない。
        if visual && "IArJ.\u{12}DCZ".contains(motion) { return nil }
        if visual && (motion == "o" || motion == "O") {
            let old = anchor
            anchor = cursor
            cursor = old
            return nil
        }
        var previous = snapshot
        let visualComment = visual && motion == "g" && argument == "c"
        let visualCase = visual ? CaseChange(rawValue: "g" + String(motion == "g" ? key : motion)) : nil
        let linewise = mode == .visualLine || visualComment || (visual && (motion == ">" || motion == "<"))
        let length = visualRange.map { linewise ? abs(buffer.line(anchor) - row) + 1 : buffer.slice($0).count }
        var change = Change(keys: keys, visualLength: length, linewise: linewise)
        if visualCase != nil, replayingChange, let lastChange {
            // 短い行や最終行で選択が切り詰められても、次のドットでは元の範囲を使う。
            change = lastChange
        } else if mode == .visual && (numberKey || visualCase != nil) {
            // . は1行なら選択幅、複数行なら行数と最終行の桁を再現する。
            let start = min(anchor, cursor), end = max(anchor, cursor)
            let rows = buffer.line(end) - buffer.line(start)
            let offset = rows == 0 ? buffer.displayColumn(at: start) : 0
            let column = desiredColumn == Int.max ? Int.max : buffer.displayColumn(at: end) - offset
            change.visualEnd = (rows, column)
        }
        var modified = true
        if let visualCase, let range = visualRange {
            previous.cursor = buffer.normal(range.lowerBound)
            let target = linewise && row < buffer.line(anchor) ? cursor : range.lowerBound
            changeCase(visualCase, change, in: range, target: target)
        } else if visualComment {
            let other = buffer.line(anchor)
            toggleComment(change, in: min(row, other)...max(row, other))
        } else if let op, op.last == motion || (motion == "g" && argument == op.last && CaseChange(rawValue: op) != nil) {
            let last = row + min(lineCount - 1 - row, count - 1)
            if let conversion = CaseChange(rawValue: op) {
                let target = last == row ? min(cursor, buffer.firstNonblank(row)) : cursor
                changeCase(conversion, change, in: lineRange(row, last), target: target)
            } else {
                operate(op, change, range: lineRange(row, last), lastLine: last)
            }
        } else if motion == "g", argument == "n" || argument == "N" {
            let forward = argument == "n"
            guard let range = searchObject(forward: forward, count: count) else { return nil }
            desiredColumn = nil
            if let op {
                // ドットで一致を探し直せるように、選択幅を記録せずオペレーターのキー列を残す。
                cursor = range.lowerBound
                operate(op, change, range: range)
            } else {
                let end = buffer.previous(range.upperBound)
                if !visual { anchor = forward ? range.lowerBound : end }
                // 後ろ向きの選択と、折り返して起点より前に来た一致は先頭まで選ぶ。
                let selectToEnd = forward && (!visual || (cursor >= anchor && end >= anchor))
                cursor = selectToEnd ? end : range.lowerBound
                mode = .visual
                return nil
            }
        } else if (op != nil || visual), "ia".contains(motion), let argument {
            if argument == "p" {
                selectParagraph(around: motion == "a", count: count, op: op, change: change, before: &previous)
                if op == nil { return nil }
            } else if let range = argument == "W"
                ? buffer.bigWordObject(around: motion == "a", at: cursor, count: count, anchor: visual ? anchor : nil)
                : buffer.object(argument, around: motion == "a", at: cursor, count: count, anchor: visual ? anchor : nil) {
                if let op {
                    let first = buffer.line(range.lowerBound), end = buffer.line(range.upperBound)
                    let innerBracketLines = motion == "i" && "([{".contains(argument) && first < end
                        && range.lowerBound == buffer.starts[first] && range.upperBound == buffer.starts[end]
                    let deleteWordLines = op == "d" && motion == "a" && "wW".contains(argument) && first < end
                        && buffer.isInIndent(range.lowerBound)
                        && (range.upperBound == buffer.starts[end]
                            || buffer.hasOnlyIndent(in: range.upperBound..<buffer.lineEnd(end)))
                    if deleteWordLines {
                        operate(op, change, range: lineRange(first, end), lastLine: end)
                    } else {
                        operate(op, change, range: range, lastLine: innerBracketLines ? end - 1 : nil)
                    }
                    if innerBracketLines && (op == "d" || op == "y") {
                        cursor = op == "d" ? buffer.firstNonblank(first) : buffer.starts[first]
                    }
                }
                else {
                    let end = max(range.lowerBound, buffer.previous(range.upperBound))
                    let backward = (argument == "W" || motion == "a" && argument == "w") && cursor < anchor
                    anchor = backward ? end : range.lowerBound
                    cursor = backward ? range.lowerBound : end
                    mode = .visual
                }
            }
        } else if let op, let movement = movement(motion, argument, count,
                                                 counted: firstCount != nil || secondCount != nil,
                                                 op: op, displayLineTarget: displayLineTarget) {
            if recordsJump { jumps.record(jumpPosition) }
            if motion == "{" || motion == "}" || (motion == "g" && (argument == "j" || argument == "k")) {
                if op == "d", movement.end == cursor, !movement.inclusive { lastChange = change }
                operateWithLineStartAdjustment(op, change, end: movement.end, inclusive: movement.inclusive, before: &previous)
            } else if "bB".contains(motion), cursor == buffer.starts[row], buffer.line(movement.end) < row {
                // 行頭で終わる排他的な範囲は、前の行の末尾までを使う。
                let start = movement.end
                let first = buffer.line(start), last = row - 1
                if !buffer.isInIndent(start) {
                    operate(op, change, range: start..<buffer.lineEnd(last))
                } else if op == "_", first == last, start > buffer.starts[first] {
                    // ReplaceWithRegister は終了マークが行頭に戻るため、ここでは置換範囲が空になる。
                    operate(op, change, range: start..<start)
                } else {
                    if op == "d" { previous.cursor = start }
                    operate(op, change, range: lineRange(first, last), lastLine: last, caseCursor: start)
                    if op == "y" { cursor = start }
                }
            } else {
                let lo = min(cursor, movement.end), hi = max(cursor, movement.end)
                let range = movement.lines ? lineRange(buffer.line(lo), buffer.line(hi))
                    : lo..<(movement.inclusive ? buffer.next(hi) : hi)
                if op == "d" && movement.lines { previous.cursor = lo }
                operate(op, change, range: range, lastLine: movement.lines ? buffer.line(hi) : nil, caseCursor: lo)
            }
        } else if op == nil {
            switch commandKey {
            case "~":
                let end = advanced(cursor, by: count, limit: buffer.lineEnd(row))
                guard end > cursor else { return nil }
                changeCase(.toggle, change, in: cursor..<end, target: end)
            case "\u{01}", "\u{18}":
                let delta = commandKey == "\u{01}" ? count : -count
                let selection = visualRange
                let edit = if let selection {
                    buffer.adjustedNumbers(in: selection, by: delta, progressive: progressive)
                } else {
                    buffer.adjustedNumber(at: cursor, by: delta)
                }
                if let edit, edit.text.utf16.count > edit.range.count {
                    // 数値以外の文字と改行は変わらないので、増えた桁数だけバイト数も増える。
                    if text.utf8.count + edit.text.utf16.count - edit.range.count > EditorFile.limit {
                        if replayingChange, visual {
                            // . が一時的に作った選択は、中止したときも残さない。
                            cursor = anchor
                            mode = .normal
                            desiredColumn = nil
                        }
                        message = "数値を変更すると本文が1 MiBを超えます"
                        return nil
                    }
                }
                if let selection {
                    previous.cursor = buffer.normal(selection.lowerBound)
                    cursor = previous.cursor
                    mode = .normal
                    // 数値が見つからない選択も、別の位置で . で繰り返せる。
                    lastChange = change
                } else if let edit {
                    cursor = edit.range.lowerBound + edit.text.utf16.count - 1
                }
                if let edit { replace(edit.range, with: edit.text) }
            case "z":
                switch argument {
                case "t": scrollRequest = .top
                case "z": scrollRequest = .center
                case "b": scrollRequest = .bottom
                default: break
                }
                return nil
            case "\u{04}", "\u{15}":
                if let firstCount { scrollRows = min(firstCount, max(1, viewportRows)) }
                let step = scrollRows ?? max(1, viewportRows / 2)
                let down = motion == "\u{04}"
                // 折り返しで本文の行数と移動量が異なるときだけ、表示側が移動先を決める。
                if let offset = wrappedPageTarget(down ? step : -step) {
                    placeCursor(offset)
                    scrollRequest = .halfPage(topRow: nil)
                    return nil
                }
                var target = down ? row + min(lineCount - 1 - row, step) : max(0, row - step)
                guard target != row else { return nil }
                let top = viewportTop.map { oldTop in
                    let lastTop = max(oldTop, lineCount - viewportRows)
                    return down ? oldTop + min(step, lastTop - oldTop) : max(0, oldTop - step)
                }
                if let top {
                    let bottom = min(lineCount - 1, top + viewportRows - 1)
                    let above = top == 0 ? 0 : min(Self.scrollContext, (viewportRows - 1) / 2)
                    let below = bottom == lineCount - 1 ? 0 : min(Self.scrollContext, viewportRows / 2)
                    target = min(bottom - below, max(top + above, target))
                }
                desiredColumn = verticalColumn
                cursor = buffer.position(in: target, column: verticalColumn)
                scrollRequest = .halfPage(topRow: top)
                return nil
            case "Z":
                if argument == "Z" { return closeSavingChanges }
                if argument == "Q" { return .close(force: true) }
            case "i", "a", "I", "A", "o", "O":
                switch motion {
                case "a": cursor = min(buffer.next(cursor), buffer.lineEnd(row))
                case "I": cursor = buffer.firstNonblank(row)
                case "A": cursor = buffer.lineEnd(row)
                case "o", "O":
                    openIndent = buffer.slice(buffer.starts[row]..<buffer.firstNonblank(row))
                    cursor = motion == "O" ? buffer.starts[row] : buffer.lineEnd(row)
                    replace(cursor..<cursor, with: motion == "O" ? openIndent + "\n" : "\n" + openIndent,
                            startsOnNewLine: motion == "O")
                    if motion == "o" { cursor += 1 }
                    cursor += openIndent.utf16.count
                    didAutoindent("\n" + openIndent)
                default: break
                }
                mode = .insert
            case ">", "<":
                let other = buffer.line(anchor)
                shiftIndent(motion, change, rows: min(row, other)...max(row, other), count: count)
            case "x", "D", "C", "d", "c", "y":
                if let range = visualRange {
                    if motion == "d", range.isEmpty { lastChange = change }
                    if mode == .visualLine && (motion == "d" || motion == "x") {
                        previous.cursor = row < buffer.line(anchor) ? cursor : range.lowerBound
                    }
                    operate(motion == "x" ? "d" : String(motion), change, range: range,
                            lastLine: mode == .visualLine ? max(row, buffer.line(anchor)) : nil, yankEmpty: true)
                } else if motion == "x" {
                    let end = advanced(cursor, by: count, limit: buffer.lineEnd(row))
                    operate("d", change, range: cursor..<end)
                } else if motion == "D" || motion == "C" {
                    let end = buffer.lineEnd(row + min(lineCount - 1 - row, count - 1))
                    operate(motion == "C" ? "c" : "d", change, range: cursor..<end)
                }
            case "p", "P":
                if let range = visualRange {
                    let lastLine = mode == .visualLine ? max(row, buffer.line(anchor)) : nil
                    putReplacing(range, lastLine: lastLine, count: count, visualKey: commandKey, movePast: movePastPut)
                } else {
                    paste(after: commandKey == "p", count: count, movePast: movePastPut)
                }
            case "r":
                if let argument {
                    let end = advanced(cursor, by: count, limit: buffer.lineEnd(row))
                    if buffer.slice(cursor..<end).count == count {
                        if count > 1 || replayingChange, argument != "\r" {
                            let original = buffer.slice(cursor..<end).utf8.count, bytes = text.utf8.count
                            let available = max(bytes, EditorFile.limit) - bytes + original
                            guard String(argument).utf8.count <= available / count else {
                                message = Self.repeatSizeMessage
                                return nil
                            }
                        }
                        let replacement = argument == "\r" ? "\n" : String(repeating: String(argument), count: count)
                        replace(cursor..<end, with: replacement)
                        cursor = argument == "\r" ? cursor + 1 : buffer.previous(cursor + replacement.utf16.count)
                    }
                }
            case "J":
                joinLines(count)
            case "v", "V":
                let newMode: Mode = motion == "v" ? .visual : .visualLine
                if !visual { anchor = cursor }
                mode = mode == newMode ? .normal : newMode
                if count > 1, mode == .visualLine { cursor = buffer.starts[row + min(count - 1, lineCount - 1 - row)] }
                if count > 1, mode == .visual { cursor = buffer.normal(advanced(cursor, by: count - 1, limit: buffer.end)) }
            case "u", "\u{12}":
                for _ in 0..<count {
                    let undo = motion == "u"
                    guard let item = undo ? document.past.popLast() : document.future.popLast() else { break }
                    var current = snapshot
                    current.lineEdits = item.lineEdits
                    if undo { document.future.append(current) } else { document.past.append(current) }
                    restoreHistory(item, undo: undo)
                }
                modified = false
            case "\u{0f}", "\t":
                let forward = motion == "\t"
                if !travelJumpList(count: count, forward: forward) { return .travelFile(count: count, forward: forward) }
                modified = false
            case ".":
                if let lastChange {
                    replayingChange = true
                    defer { replayingChange = false }
                    var keys = lastChange.keys[...]
                    let repeatSelection = lastChange.visualLength != nil
                        && (keys.last == "\u{01}" || keys.last == "\u{18}")
                    if let firstCount, !repeatSelection {
                        _ = Self.count(&keys)
                        var prefix = String(firstCount)
                        if lastChange.visualLength == nil, let op = Self.takeOperator(&keys) {
                            prefix += op
                            _ = Self.count(&keys)
                        }
                        keys = Substring(prefix + keys)
                    }
                    if let length = lastChange.visualLength {
                        anchor = cursor
                        mode = lastChange.linewise ? .visualLine : .visual
                        if let end = lastChange.visualEnd {
                            let offset = end.rows == 0 && end.column != Int.max ? buffer.displayColumn(at: cursor) : 0
                            cursor = buffer.position(in: min(lineCount - 1, row + end.rows), column: offset + end.column)
                            desiredColumn = end.column == Int.max ? Int.max : nil
                        } else {
                            cursor = lastChange.linewise ? buffer.starts[min(lineCount - 1, row + length - 1)]
                                : advanced(cursor, by: max(0, length - 1), limit: buffer.end)
                        }
                    }
                    applyKeys(keys, displayLineTarget: displayLineTarget)
                    if mode == .insert { replayInsert(lastChange.edits); finishInsert() }
                }
                modified = false
            default:
                if let move = movement(motion, argument, count, counted: firstCount != nil,
                                       op: nil, displayLineTarget: displayLineTarget) {
                    if recordsJump { jumps.record(jumpPosition) }
                    cursor = mode == .visual && motion == "$" ? move.end : buffer.normal(move.end)
                }
                modified = false
            }
        }
        if op != nil || visualComment || visualCase != nil || !"jk$gG\u{0f}\t".contains(commandKey) { desiredColumn = nil }
        if mode == .insert {
            beforeInsert = previous; currentChange = change
            insertCount = op == nil && "iaIAoO".contains(motion) ? count : 1
            if insertCount > 1 { countedInsert = CountedInsert(base: buffer, anchor: cursor, range: cursor..<cursor) }
            updateDirty()
        } else {
            if mode != .visual { cursor = buffer.normal(cursor) }
            if modified { remember(previous, change: change) }
        }
        return nil
    }

    private static func takeOperator(_ input: inout Substring) -> String? {
        if input.first == "g" {
            let op = String(input.prefix(2))
            guard op == "gc" || CaseChange(rawValue: op) != nil else { return nil }
            input.removeFirst(2)
            return op
        }
        guard let key = input.first, "dcy_><".contains(key) else { return nil }
        return String(input.removeFirst())
    }

    private static func count(_ input: inout Substring) -> Int? {
        guard let first = input.first, first.isASCII, let digit = first.wholeNumberValue, digit > 0 else { return nil }
        var n = 0
        while let c = input.first, c.isASCII, let digit = c.wholeNumberValue {
            n = n <= (Int.max - digit) / 10 ? n * 10 + digit : Int.max
            input.removeFirst()
        }
        return n
    }

    private static func product(_ a: Int, _ b: Int) -> Int {
        let (value, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? Int.max : value
    }

    private func joinLines(_ count: Int) {
        let first = row, last = first + min(lineCount - 1 - first, max(2, count) - 1)
        guard last > first else { return }
        let start = buffer.lineEnd(first)
        let editors = document.editors.allObjects
        func join(_ line: Int, offset: Int) {
            for editor in editors { editor.jumps.join(row: line, into: first, columnOffset: offset) }
        }
        var endsInWord = start > buffer.starts[first] && buffer.wordKind(buffer.previous(start)) != .space
        var joined = "", offset = start
        for line in (first + 1)...last {
            let begin = buffer.firstNonblank(line), end = buffer.lineEnd(line)
            cursor = offset
            guard begin < end else {
                join(line, offset: offset - buffer.starts[first])
                continue
            }
            if endsInWord && buffer.character(begin) != ")" { joined.append(" "); offset += 1 }
            join(line, offset: offset - buffer.starts[first] - (begin - buffer.starts[line]))
            joined += buffer.slice(begin..<end)
            offset += end - begin
            endsInWord = buffer.wordKind(buffer.previous(end)) != .space
        }
        replace(start..<buffer.lineEnd(last), with: joined)
    }

    func advanced(_ start: Int, by count: Int, limit: Int) -> Int {
        var p = start
        for _ in 0..<count {
            if p >= limit { break }
            p = buffer.next(p)
        }
        return min(p, limit)
    }

    private func shiftIndent(_ op: Character, _ change: Change, rows: ClosedRange<Int>, count: Int) {
        mode = .normal
        let width = Self.product(Self.indentWidth, count)
        guard let edit = buffer.shiftedIndent(in: rows, by: op == ">" ? width : -width) else {
            message = "インデントを変更すると本文が1 MiBを超えます"
            return
        }
        if !edit.range.isEmpty || !edit.text.isEmpty { replace(edit.range, with: edit.text) }
        cursor = buffer.firstNonblank(rows.lowerBound)
        // 既に左端でも、次の行でドットを打てば同じ操作を繰り返せる。
        lastChange = change
    }

    private func toggleComment(_ change: Change, in rows: ClosedRange<Int>) {
        if replayingChange && visual { cursor = anchor }
        mode = .normal
        guard let comment else {
            message = "このファイル形式ではコメントを切り替えられません"
            return
        }
        do {
            if let edit = try comment.toggle(in: buffer, rows: rows) {
                replace(edit.range, with: edit.text)
            }
            // 空白行だけでも、次の行でドットを打てばコメントを切り替える。
            lastChange = change
            cursor = buffer.firstNonblank(rows.lowerBound)
        } catch {
            message = error.message
        }
    }

    private enum CaseChange: String {
        case lower = "gu", upper = "gU", toggle = "g~"

        func convert(_ original: String) -> String {
            var result = ""
            result.reserveCapacity(original.utf8.count)
            for scalar in original.unicodeScalars {
                result.unicodeScalars.append(convert(scalar))
            }
            return result
        }

        private func convert(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            // Vimは複数文字に展開しない。ギリシャ文字のᾳなどはタイトルケースに1文字の対応先がある。
            func single(_ mapping: String) -> Unicode.Scalar? {
                mapping.unicodeScalars.count == 1 ? mapping.unicodeScalars.first : nil
            }
            if self != .lower {
                if scalar == "ß" { return "ẞ" }
                let upper = single(scalar.properties.uppercaseMapping) ?? single(scalar.properties.titlecaseMapping)
                if let upper, upper != scalar { return upper }
                if self == .upper { return scalar }
            }
            if scalar == "İ" { return "i" }
            return single(scalar.properties.lowercaseMapping) ?? scalar
        }
    }

    private func changeCase(_ conversion: CaseChange, _ change: Change, in range: Range<Int>, target: Int) {
        if replayingChange && visual { cursor = anchor }
        mode = .normal
        let original = buffer.slice(range)
        let converted = conversion.convert(original)
        let growth = converted.utf8.count - original.utf8.count
        if growth > 0 && text.utf8.count + growth > EditorFile.limit {
            message = "大文字・小文字を変換すると本文が1 MiBを超えます"
            return
        }
        if !original.utf8.elementsEqual(converted.utf8) { replace(range, with: converted) }
        cursor = target == range.upperBound ? range.lowerBound + converted.utf16.count : target
        // 数字など変換前後で同じ文字も、次の位置でドットを打てば変換する。
        lastChange = change
    }

    private func operate(_ op: String, _ change: Change, range: Range<Int>, lastLine: Int? = nil,
                         yankEmpty: Bool = false, caseCursor: Int? = nil) {
        if let conversion = CaseChange(rawValue: op) {
            changeCase(conversion, change, in: range, target: caseCursor ?? range.lowerBound)
            return
        }
        if op == ">" || op == "<" || op == "gc" {
            let first = buffer.line(range.lowerBound)
            let last = lastLine ?? buffer.line(max(range.lowerBound, range.upperBound - 1))
            if op == "gc" {
                toggleComment(change, in: first...last)
            } else {
                shiftIndent(Character(op), change, rows: first...last, count: 1)
            }
            return
        }
        if op == "_" {
            putReplacing(range, lastLine: lastLine)
            return
        }
        let linewise = lastLine != nil
        let endsAtLastLine = lastLine == lineCount - 1
        // 最終行を削除した直後にドットを打っても、レジスターに空行を書き込まない。
        if op == "d" && linewise && replayingChange && buffer.removedAllLines {
            mode = .normal
            return
        }
        if !range.isEmpty || linewise || yankEmpty && op == "y" {
            writeRegister(range, lastLine: lastLine)
            if op == "y" {
                if let lastLine { didYank?(.lines(buffer.line(range.lowerBound)...lastLine)) }
                else if !range.isEmpty { didYank?(.characters(NSRange(range))) }
            }
        }
        let original = cursor
        let column = linewise && op != "c" ? verticalColumn : 0
        cursor = range.lowerBound
        if op != "y" {
            var deletion = range
            if linewise, op == "d", endsAtLastLine, deletion.lowerBound > 0 {
                deletion = buffer.previous(deletion.lowerBound)..<deletion.upperBound
            }
            let indent = linewise && op == "c" ? buffer.slice(deletion.lowerBound..<buffer.firstNonblank(row)) : ""
            let placeholder = indent + (linewise && op == "c" && !endsAtLastLine ? "\n" : "")
            replace(deletion, with: placeholder, linewiseStart: linewise ? row : nil,
                    removingAllLines: op == "d" && endsAtLastLine && range.lowerBound == 0)
            cursor = min(deletion.lowerBound + indent.utf16.count, buffer.end)
            if !indent.isEmpty { didAutoindent("\n" + indent) }
            if linewise && op == "d" {
                let target = min(buffer.line(range.lowerBound), lineCount - 1)
                cursor = buffer.position(in: target, column: column)
            }
        } else if !visual {
            cursor = linewise ? buffer.position(in: row, column: column) : min(original, cursor)
        }
        mode = op == "c" ? .insert : .normal
    }

    private func writeRegister(_ range: Range<Int>, lastLine: Int?) {
        var value = buffer.slice(range)
        if lastLine == lineCount - 1 { value += "\n" }
        register = Register(value, linewise: lastLine != nil)
        didWriteRegister?(register)
    }

    private func putReplacing(_ range: Range<Int>, lastLine: Int?, count: Int = 1,
                              visualKey: Character? = nil, movePast: Bool = false) {
        let source = readRegister?() ?? register
        guard visualKey != nil || !source.text.isEmpty else { return }
        var unit = EditorFile.normalizedNewlines(source.text)
        if source.linewise && unit.hasSuffix("\n") { unit.removeLast() }
        // V で選んだ行への gp・gP は Vim に合わせて文字単位の内容も行ごとに繰り返す。
        // 既存の p・P は文字単位の内容を改行なしで繰り返す挙動を保つ。
        let insertsWholeLines = visualKey != nil && (source.linewise || (movePast && lastLine != nil && !unit.isEmpty))
        if insertsWholeLines { unit += "\n" }
        let splitsLine = insertsWholeLines && lastLine == nil
        let prefix = splitsLine ? "\n" : ""
        let suffix = !insertsWholeLines && lastLine.map { $0 < lineCount - 1 } == true ? "\n" : ""
        let trimLastNewline = insertsWholeLines && lastLine == lineCount - 1
        let available = EditorFile.limit - text.utf8.count + buffer.slice(range).utf8.count
            - prefix.utf8.count - suffix.utf8.count + (trimLastNewline ? 1 : 0)
        guard available >= 0, unit.utf8.count <= available / count else {
            message = Self.repeatSizeMessage
            return
        }
        var payload = unit.isEmpty ? "" : String(repeating: unit, count: count)
        if trimLastNewline { payload.removeLast() }
        // Vim の範囲選択でレジスタを保持するのは P だけ。gP は gp と同じ。
        if visualKey == "p" || movePast { writeRegister(range, lastLine: lastLine) }
        let start = range.lowerBound
        let value = prefix + payload + suffix
        replace(range, with: value, linewiseStart: lastLine == nil ? nil : buffer.line(start))
        if movePast {
            cursor = positionAfterPut(end: start + value.utf16.count, linewise: lastLine != nil || splitsLine)
        } else if lastLine != nil || splitsLine {
            cursor = buffer.firstNonblank(buffer.line(start + prefix.utf16.count))
        } else {
            cursor = payload.contains("\n") || payload.isEmpty ? start : buffer.previous(start + payload.utf16.count)
        }
        mode = .normal
    }

    private func selectParagraph(around: Bool, count: Int, op: String?, change: Change, before: inout Snapshot) {
        let anchorRow = buffer.line(anchor)
        if visual && row != anchorRow {
            let target = buffer.extendParagraphSelection(from: row, toward: row < anchorRow ? -1 : 1,
                                                         around: around, count: count)
            cursor = buffer.starts[target]
            desiredColumn = 0
        } else if let lines = buffer.paragraphObject(from: row, around: around, count: count) {
            let first = lines.lowerBound, last = lines.upperBound
            if let op {
                if op == "d", buffer.end == 0 { lastChange = change }
                if op == "d" { before.cursor = buffer.starts[first] }
                operate(op, change, range: lineRange(first, last), lastLine: last)
                if op == "y" { cursor = buffer.starts[first] }
            } else if mode == .visualLine && first == row {
                let target = buffer.extendParagraphSelection(from: row, toward: 1, around: around, count: count)
                cursor = buffer.starts[target]
                desiredColumn = 0
            } else {
                if anchorRow != first { anchor = buffer.starts[first] }
                cursor = buffer.starts[last]
                mode = .visualLine
                desiredColumn = 0
            }
        }
    }

    private func operateWithLineStartAdjustment(_ op: String, _ change: Change, end: Int, inclusive: Bool, before: inout Snapshot) {
        let first = min(cursor, end), last = max(cursor, end)
        let firstRow = buffer.line(first), lastRow = buffer.line(last)
        let selectionEnd = inclusive ? buffer.next(last) : last
        let endsAtLineStart = !inclusive && last == buffer.starts[lastRow] && firstRow < lastRow
        // 排他的な移動の終端が行頭ならその行を含めない。インデント内からなら行単位にする。
        let adjustedEnd = endsAtLineStart ? lastRow - 1 : lastRow
        let upper = endsAtLineStart ? buffer.lineEnd(adjustedEnd) : selectionEnd
        // 複数行の削除で空白しか残らない場合も、Neovimは行ごと削除する。
        let deletesWholeLines = op == "d" && adjustedEnd > firstRow && buffer.hasOnlyIndent(in: upper..<buffer.lineEnd(adjustedEnd))
        if buffer.isInIndent(first), endsAtLineStart || deletesWholeLines {
            let original = cursor
            if op == "d" { before.cursor = first }
            operate(op, change, range: lineRange(firstRow, adjustedEnd), lastLine: adjustedEnd, caseCursor: first)
            if op == "y" { cursor = original == first ? original : buffer.starts[firstRow] }
            if op == "d" && endsAtLineStart { cursor = buffer.firstNonblank(row) }
        } else {
            operate(op, change, range: first..<upper, yankEmpty: true)
        }
    }

    private func positionAfterPut(end: Int, linewise: Bool) -> Int {
        // 行単位では次の行頭へ。末尾に貼って次の行がないときは最終行の行頭になる。
        linewise ? buffer.starts[buffer.line(end)] : end
    }

    private func paste(after: Bool, count: Int, movePast: Bool) {
        if let readRegister { register = readRegister() }
        guard !register.text.isEmpty else { return }
        let payload = EditorFile.normalizedNewlines(register.text)
        let appendingLine = register.linewise && after && row == lineCount - 1
        let extraNewline = appendingLine && !payload.hasSuffix("\n") ? 1 : 0
        let available = EditorFile.limit - text.utf8.count - extraNewline
        guard available >= 0, payload.utf8.count <= available / count else {
            message = Self.repeatSizeMessage
            return
        }
        var value = String(repeating: payload, count: count)
        let offset: Int
        if register.linewise {
            offset = after ? min(buffer.end, buffer.lineEnd(row) + 1) : buffer.starts[row]
            if appendingLine {
                if value.hasSuffix("\n") { value.removeLast() }
                value = "\n" + value
            }
            replace(offset..<offset, with: value, startsOnNewLine: !appendingLine)
        } else {
            offset = after ? min(buffer.lineEnd(row), buffer.next(cursor)) : cursor
            replace(offset..<offset, with: value)
        }
        let end = offset + value.utf16.count
        if movePast {
            cursor = positionAfterPut(end: end, linewise: register.linewise)
        } else if register.linewise {
            cursor = buffer.firstNonblank(buffer.line(appendingLine ? offset + 1 : offset))
        } else {
            cursor = value.contains("\n") ? offset : buffer.previous(end)
        }
    }

    /// ZZ と :x を、本文を変えていなくても保存として返す。直前のコミットの修正の欄が、中止と区別するために使う。
    package var savesUnchanged = false
    private var closeSavingChanges: Action { dirty || savesUnchanged ? .save(force: false, close: true) : .close(force: false) }

    private func command(_ prompt: Prompt) -> Action? {
        let value = prompt.argument
        if prompt.prefix != ":" {
            cursor = prompt.origin
            desiredColumn = nil
            guard let pattern = value.isEmpty ? searchHistory.last?.pattern : prompt.pattern else {
                message = "検索語がありません"
                return nil
            }
            let forward = prompt.prefix == "/"
            searchHistory.record(pattern, forward: forward)
            guard let p = match(pattern, from: cursor, forward: forward, count: prompt.count) else { return nil }
            jumps.record(jumpPosition)
            if let op = prompt.op {
                let previous = snapshot
                let change = Change(keys: prompt.keys + value + "\r", visualLength: nil, linewise: false)
                operate(op, change, range: min(p, cursor)..<max(p, cursor))
                if mode == .insert {
                    beforeInsert = previous; currentChange = change; insertCount = 1; updateDirty()
                } else {
                    cursor = buffer.normal(cursor)
                    remember(previous, change: change)
                }
            } else { cursor = buffer.normal(p) }
            return nil
        }
        switch value {
        case "w", "w!", "wq": return .save(force: value == "w!", close: value == "wq")
        case "x": return closeSavingChanges
        case "q", "q!": return .close(force: value == "q!")
        case "tabnew": return .tab(.new)
        case "tabc": return .tab(.close)
        default:
            if let number = Int(value), number >= 0 {
                desiredColumn = verticalColumn
                cursor = buffer.position(in: min(max(1, number), lineCount) - 1, column: verticalColumn)
            } else { message = "使えないコマンドです" }
            return nil
        }
    }

    private func match(_ pattern: EditorSearchPattern, from p: Int, forward: Bool, count: Int) -> Int? {
        highlightedPattern = pattern
        let match = matches(for: pattern).destination(from: p, forward: forward, count: count)
        searchWrapped = match?.wrapped == true
        return match?.range.location
    }

    private func searchObject(forward: Bool, count: Int) -> Range<Int>? {
        guard let pattern = searchHistory.last?.pattern else { return nil }
        highlightedPattern = pattern
        // 選択中はカーソルの隣から探す。後ろ向きの選択では一致の先頭を既に選んでいる。
        let start = visual && forward ? buffer.next(cursor) : cursor
        let includingCurrent = !visual || (forward && cursor >= anchor)
        guard let match = matches(for: pattern).destination(from: start, forward: forward, count: count,
                                                           includingCurrent: includingCurrent) else { return nil }
        searchWrapped = match.wrapped
        return match.range.location..<NSMaxRange(match.range)
    }

    private var verticalColumn: Int { desiredColumn ?? buffer.displayColumn(at: cursor) }

    private func movement(_ key: Character, _ arg: Character?, _ count: Int, counted: Bool,
                          op: String?, displayLineTarget: DisplayLineTarget) -> (end: Int, inclusive: Bool, lines: Bool)? {
        var p = cursor
        var inclusive = false, lines = false
        switch key {
        case "h":
            for _ in 0..<count { if p == buffer.starts[row] { break }; p = buffer.previous(p) }
        case "l": p = advanced(p, by: count, limit: buffer.lineEnd(row))
        case "0": p = buffer.starts[row]
        case "^": p = buffer.firstNonblank(row)
        case "\r", "\n":
            p = buffer.firstNonblank(row + min(lineCount - 1 - row, count)); lines = true
        case "$":
            let end = buffer.lineEnd(row + min(lineCount - 1 - row, count - 1))
            p = mode == .visual ? end : buffer.normal(end)
            inclusive = p < end
            desiredColumn = Int.max
        case "g" where arg == "j" || arg == "k":
            guard let offset = displayLineTarget(arg == "j" ? count : -count, op != nil) else { return nil }
            p = buffer.normal(offset)
            guard p != cursor else { return nil }
            desiredColumn = nil
        case "g", "G":
            guard key == "G" || arg == "g" else { return nil }
            let target = counted ? min(lineCount, count) - 1 : key == "g" ? 0 : lineCount - 1
            desiredColumn = verticalColumn
            p = buffer.position(in: target, column: verticalColumn); lines = true
        case "j", "k":
            let target = key == "j" ? row + min(lineCount - 1 - row, count) : max(0, row - count)
            guard row != target else { return nil }
            desiredColumn = verticalColumn
            p = buffer.position(in: target, column: verticalColumn); lines = true
        case "w", "b", "e", "W", "B", "E":
            if cursor == 0, key == "b" || key == "B", let op,
               op == ">" || op == "<" || op == "gc" || CaseChange(rawValue: op) != nil { return nil }
            let forward = key == "w" || key == "W"
            let bigWord = key.isUppercase
            let changeWord = forward && op == "c" && buffer.wordKind(cursor, bigWord: bigWord) != .space
            for step in 0..<count {
                if changeWord && step + 1 == count {
                    let kind = buffer.wordKind(p, bigWord: bigWord)
                    while buffer.next(p) < buffer.end, buffer.wordKind(buffer.next(p), bigWord: bigWord) == kind {
                        p = buffer.next(p)
                    }
                } else {
                    let next = buffer.word(key, from: p)
                    if next == p { break }
                    if op != nil && forward && step + 1 == count && buffer.line(next) > buffer.line(p)
                        && p < buffer.lineEnd(buffer.line(p)) { p = buffer.lineEnd(buffer.line(p)) }
                    else { p = next }
                }
            }
            inclusive = key == "e" || key == "E" || changeWord
        case "f", "t", "F", "T", ";", ",":
            var direction = key
            var target = arg
            let repeated = key == ";" || key == ","
            if repeated {
                guard let lastFind else { return nil }
                direction = lastFind.0; target = lastFind.1
                if key == "," { direction = Character(direction.isUppercase ? direction.lowercased() : direction.uppercased()) }
            }
            guard let target else { return nil }
            if !repeated { lastFind = (direction, target) }
            let forward = direction.isLowercase
            for occurrence in 0..<count {
                repeat {
                    if forward ? p >= buffer.lineEnd(row) : p <= buffer.starts[row] { return nil }
                    p = forward ? buffer.next(p) : buffer.previous(p)
                } while buffer.character(p) != String(target) || (repeated && occurrence == 0 &&
                    ((direction == "t" && buffer.previous(p) == cursor) || (direction == "T" && buffer.next(p) == cursor)))
            }
            if direction == "t" { p = buffer.previous(p) }
            if direction == "T" { p = buffer.next(p) }
            inclusive = forward
        case "*", "#":
            guard let word = buffer.searchWord(at: p) else {
                message = "カーソル位置に検索する語がありません"
                return nil
            }
            let pattern = EditorSearchPattern(text: buffer.slice(word.range),
                                              requiresWordStart: word.wholeWord, requiresWordEnd: word.wholeWord)
            let forward = key == "*"
            searchHistory.record(pattern, forward: forward)
            guard let next = match(pattern, from: word.range.lowerBound, forward: forward, count: count) else { return nil }
            p = next
        case "n", "N":
            guard let last = searchHistory.last,
                  let next = match(last.pattern, from: p, forward: key == "n" ? last.forward : !last.forward,
                                   count: count) else { return nil }
            p = next
        case "%":
            if counted {
                guard count <= 100 else { return nil }
                let target = (count * lineCount + 99) / 100 - 1
                p = buffer.position(in: target, column: verticalColumn)
                lines = true
            } else {
                guard let match = buffer.matchingBracket(from: p) else { return nil }
                p = match
                inclusive = true
            }
        case "{", "}":
            guard let motion = buffer.paragraphMotion(from: row, forward: key == "}", count: count) else { return nil }
            p = motion.end
            inclusive = motion.inclusive
        default: return nil
        }
        return (p, inclusive, lines)
    }
}
