import Foundation

package enum GitViewSelection: Equatable, Sendable {
    case commit(String)
    case range(GitCommitRange)
    /// このGitビューの作業ツリーの未コミット変更
    case uncommitted
    /// ほかのworktreeの未コミット変更。値は `GitCommitGraph.Worktree.root`
    case worktree(String)

    /// 未コミット変更の行か。範囲の端にできず、絞り込み中は隠す。
    package var isWorkingTree: Bool {
        switch self {
        case .uncommitted, .worktree: true
        case .commit, .range: false
        }
    }
}

/// グラフで固定したブランチかコミット。関わる行と線を濃く残し、ほかを薄くする。parliamentの `GraphFocus`。
/// 薄くする行はページが `commit-graph-focus.ts` で決める。ここは何を固定しているかだけを持つ。
package enum GitGraphPin: Equatable, Sendable {
    /// ブランチかタグ。`refs/heads/main` のような完全な名前。
    case branch(String)
    case commit(String)
}

package enum GitSidebarMove: String, Sendable {
    case first, previous, next, last
}

package struct GitViewState {
    package private(set) var rows: [GitViewSelection] = []
    package private(set) var selection: GitViewSelection?
    // 範囲を選んでいる間の起点のコミット。v か Shift+クリックで置き、v・Esc・Shiftなしのクリックで外す。
    // 置いている間は J・K とShift+クリックが範囲のもう片方の端を動かす。
    // 端が起点と同じ行か未コミット変更の行のときは、起点を残したまま1件の選択になる(parliamentと同じ)。
    package private(set) var rangeAnchor: String?
    // 範囲の比べ方と反転する行は、取得したグラフの中でたどって決める。
    private var commits: [GitCommitGraph.Commit] = []
    /// 固定しているブランチかコミット。ラベル・丸・一覧の行のクリックで付け、同じものをもう一度押すかEscで外す。
    /// Escは範囲の起点を先に外す。保存しない。
    package private(set) var pin: GitGraphPin?
    // 固定できるブランチとタグの先端。読み込んだコミットの外を指すものは含めない。
    private var pinTips: [String: String] = [:]
    /// グラフで今いる行。範囲では動かす端。
    package var current: GitViewSelection? {
        if case .range(let range) = selection { return .commit(range.edge) }
        return selection
    }
    /// 絞り込みの語。`F` の欄で打ち、Escか空欄で外す。グラフを取り直しても残す。
    package private(set) var filterQuery = ""
    /// 絞り込みで当たったコミット。語が無ければ nil。
    package private(set) var filterHits: Set<String>?
    /// グラフに見えている行。絞り込み中は当たったコミットだけで、未コミット変更の行は隠す。
    package var visibleRows: [GitViewSelection] {
        guard let filterHits else { return rows }
        return rows.filter { if case .commit(let hash) = $0 { filterHits.contains(hash) } else { false } }
    }
    /// 範囲の差分に含まれる行。範囲を選んでいなければ空。
    package var rangeRows: Set<String> {
        if case .range(let range) = selection { return range.rows(in: commits) }
        return []
    }
    package private(set) var files: [GitDiffFile] = []
    // フォルダの開閉では右の差分を残す。ツリーでの操作対象だけを切り替える。
    package struct Folder: Sendable {
        package let firstFile: Int
        package let depth: Int
        let prefix: Data  // 同名のファイルを含めないよう末尾の / まで持つ。
        package var path: String? { String(bytes: prefix.dropLast(), encoding: .utf8) }
    }
    package private(set) var selectedFolder: Folder?
    // 見出しの間もツリーの選択は残すが、開く・コピーの対象は本文のファイル。
    package var activeFolder: Folder? { outline == .shown ? nil : selectedFolder }
    package var selectedPath: String? {
        if let activeFolder { return activeFolder.path }
        return file?.worktreePath
    }
    package private(set) var fileIndex: Int?
    package var file: GitDiffFile? { fileIndex.map { files[$0] } }
    package private(set) var content: GitDiffContent? {
        // 開いた区間のキーは本文の上の位置なので、本文が替わったら捨てる(parliamentも差分を移ると捨てる)。
        didSet {
            if content != oldValue {
                expandedFolds = []
                document += 1
            }
            // 本文を捨てたら、別に調べたSVGの並置の新旧も捨てる。
            if content == nil { svgFaces = nil }
        }
    }
    // 描画差分で開いた、変更の無い区間のキー。キーの形はWebの markdown/fold-code.ts が決め、Coreは中を見ない。
    // t でソース差分へ切り替えても保つ。parliamentも描画とソースのタブの切り替えでは捨てない。
    // 1つの文書の中では増えるだけなので、その数が文書の中での開き方の版になる。
    package private(set) var expandedFolds: [String] = []
    package private(set) var visibleFiles: [Int]?
    private struct TreeRow: Equatable {
        let index: Int
        let depth: Int  // ファイルは0、フォルダは先頭ファイルのパスの何階層目か。
    }
    private var workingTreeRows: [TreeRow]?
    // 同じ行へ戻った場合や R で読み直した場合も、古い要求の応答を受け取らない。
    package private(set) var revision = 0 {
        didSet { document += 1 }
    }
    // 表示する文書の番号。新旧の本文・選んだ行とファイル・描画かソースかのどれかが替わるたびに進む。
    // 開いた区間が空のままでも、本文が替われば進む。描画差分の画像の数と大きさの勘定、読み込みの取り消し、
    // 畳んだ区間を開く要求、Webへの画像と開いた区間の知らせは、どれもこの番号で今の文書かを照らす。
    // 自動更新で一覧が同じでも、本文が替われば進むので、`revision` だけでは足りない。
    package private(set) var document = 0 {
        didSet {
            headings = []
            outline = .unavailable
        }
    }
    // 見出しの有無は描画後にしか分からない。Tab直後の j・k を別のファイルへ送らないよう、
    // 切り替えとキーの振り分けはWebからの描画完了を待たず、同じ状態で決める。
    package enum Outline { case unavailable, hidden, shown }
    package private(set) var outline: Outline = .unavailable

    private var headings: [String] = []

    package mutating func setHeadings(_ headings: [String], document: Int) {
        guard document == self.document, fileIsMarkdown, prefersRendered, content != nil else { return }
        self.headings = headings
        if headings.isEmpty { outline = .unavailable }
        else if outline == .unavailable { outline = .hidden }
    }

    package mutating func showOutline(_ show: Bool) -> Bool {
        guard outline != .unavailable, show != (outline == .shown) else { return false }
        outline = show ? .shown : .hidden
        return true
    }

    private var preferredPath: Data?
    private var preferredFolder: Folder?
    private var openedPaths = Set<Data>()
    package var explicitlyOpened: Bool { file.map { openedPaths.contains($0.rawPath) } ?? false }
    // MarkdownとSVGを描いた姿で見るか。Markdownは描画差分、SVGは画像の並置で、false ならどちらもソース差分。
    // 行やファイルを移っても保ち、Gitビューを閉じると捨てる。
    // ソース差分で読み進めている途中に、次のファイルで描画差分へ戻されないようにするため。
    package private(set) var prefersRendered = true
    // プレビューとエディターと同じく、拡張子 md と markdown を大文字小文字を区別せずに判定する。
    package var fileIsMarkdown: Bool {
        file.map { FileTextPreview.isMarkdown(URL(fileURLWithPath: $0.path)) } ?? false
    }
    /// 新旧を画像として並べて表示するか。SVGはソース差分へ切り替えている間は並べない。
    /// ただし、大きすぎる・バイナリ・読めないなどでソース差分を出せないSVGは並べる(parliamentと同じ)。
    package var fileShowsImage: Bool {
        guard let file, file.isImage else { return false }
        return !file.isSVG || prefersRendered || svgIsSourceless
    }

    /// 並べている画像の新旧。並べていないときと、本文が届く前は nil。
    package var imagePair: GitImagePair? {
        guard fileShowsImage else { return nil }
        if case .image(let old, let new) = content { return GitImagePair(old: old, new: new) }
        return file?.isSVG == true ? svgFaces : nil
    }

    /// ソース差分を出せないSVGか。本文の代わりに一言だけを出す本文で、「表示する」で計算できる本文は含めない。
    package var svgIsSourceless: Bool {
        guard file?.isSVG == true, let content else { return false }
        switch content {
        case .text, .deferred: return false
        case .image, .binary, .tooLarge, .unreadable: return true
        }
    }

    /// SVGの並置の新旧。本文(`content`)と別に調べるので、本文が同じでも替われば文書を進め、画像を読み直させる。
    /// SVG以外の画像は本文(`GitDiffContent.image`)が持つ。
    package private(set) var svgFaces: GitImagePair? {
        didSet { if svgFaces != oldValue { document += 1 } }
    }

    package init() {}

    // MarkdownとSVGでないファイルでは切り替えず、false を返す。
    package mutating func toggleRendered() -> Bool {
        // ソース差分を出せないSVGは並置だけなので、見た目の変わらない切り替えで共有の値を変えない。
        // 本文が届く前は出せるかが分からないので、SVGでは受けない。
        guard fileIsMarkdown || file?.isSVG == true && content != nil && !svgIsSourceless else { return false }
        prefersRendered.toggle()
        document += 1
        return true
    }

    /// 直前の読み直しで、選んでいたworktreeの行が消えて選択を移した理由。無ければ nil。
    package private(set) var selectionNotice: String?

    package mutating func reload(_ graph: GitCommitGraph, keepingFiles: Bool = false) {
        selectionNotice = nil
        rows = graph.rows
        commits = graph.commits
        filterHits = GitCommitFilter.hits(in: commits, query: filterQuery)
        let loaded = Set(commits.map(\.hash))
        pinTips = Dictionary((graph.refs + graph.tags).filter { loaded.contains($0.hash) }.map { ($0.ref, $0.hash) }) { first, _ in first }
        // 固定したものが消えたか、読み込んだ範囲の外へ出たら外す。何も薄くならないまま、Escを1回むだにさせない。
        if let pin, !canPin(pin) { self.pin = nil }
        var previous = selection
        // 範囲は新しいグラフで比べ方を決め直す。祖先かどうかはグラフの取り直しで替わりうる。
        if case .range(let range) = previous {
            previous = GitCommitRange(anchor: range.anchor, edge: range.edge, commits: commits).map(GitViewSelection.range)
        }
        if let anchor = rangeAnchor, !rows.contains(.commit(anchor)) { rangeAnchor = nil }
        if let previous, contains(previous) {
            let changed = previous != selection
            selection = previous
            // 自動更新で行が残ったときは、一覧の取得後に差し替えの要否を決める。
            if keepingFiles, !changed { return }
            preferredPath = file?.rawPath ?? preferredPath
            preferredFolder = selectedFolder ?? preferredFolder
        } else {
            // ほかのworktreeの変更が無くなったら、そのworktreeのHEADへ移る。worktreeが消えたら、このGitビューのHEADへ移る。
            // HEADが取得範囲の外なら、最初に選ぶ行へ戻る。移した理由をステータス行に出させる(parliamentと同じ)。
            if case .worktree(let root) = previous {
                let tree = graph.worktrees.first { $0.root == root }
                selectionNotice = tree == nil ? "選んでいたworktreeが見つからなくなりました"
                    : "選んでいたworktreeの未コミット変更が0件になりました"
                if let head = tree == nil ? graph.head : tree?.head, rows.contains(.commit(head)) {
                    selection = .commit(head)
                } else {
                    selection = graph.initialSelection
                }
            } else {
                selection = graph.initialSelection
            }
            rangeAnchor = nil
            preferredPath = nil
            preferredFolder = nil
            openedPaths.removeAll()
        }
        files = []
        selectedFolder = nil
        visibleFiles = nil
        workingTreeRows = nil
        fileIndex = nil
        content = nil
        revision += 1
    }

    private func contains(_ selection: GitViewSelection) -> Bool {
        if case .range(let range) = selection {
            return rows.contains(.commit(range.anchor)) && rows.contains(.commit(range.edge))
        }
        return rows.contains(selection)
    }

    /// Shiftなしのクリック。範囲の起点を外して1件を選ぶ。
    package mutating func select(_ row: GitViewSelection) {
        guard rows.contains(row) else { return }
        rangeAnchor = nil
        apply(row)
    }

    /// Shift+クリック。起点が無ければ今いるコミットを起点にし、クリックした行を範囲のもう片方の端にする。
    /// 未コミット変更の行からは範囲を作らず、クリックした行の1件の選択にする。
    package mutating func extend(to row: GitViewSelection) {
        guard rows.contains(row) else { return }
        if rangeAnchor == nil, case .commit(let hash)? = current, rows.contains(.commit(hash)) { rangeAnchor = hash }
        moveEdge(to: row)
    }

    /// v。今いるコミットを範囲の起点にする。起点があれば外して、今いる行の1件の選択にする。
    /// 未コミット変更の行と、取得上限の外のHEADでは起点を置かず false を返す。
    package mutating func toggleRange() -> Bool {
        if rangeAnchor != nil { cancelRange(); return true }
        guard case .commit(let hash)? = current, rows.contains(.commit(hash)) else { return false }
        rangeAnchor = hash
        return true
    }

    /// Esc。範囲の起点を外し、今いる行の1件の選択にする。起点が無ければ何もせず false を返す。
    @discardableResult
    package mutating func cancelRange() -> Bool {
        guard rangeAnchor != nil else { return false }
        rangeAnchor = nil
        if let current { apply(current) }
        return true
    }

    /// ラベル・丸・一覧の行のクリックと、一覧の絞り込み欄のEnter。同じものを固定していれば外し、ほかなら付け替える。
    /// 読み込んだコミットの外を指すものは固定せず false を返す。
    @discardableResult
    package mutating func togglePin(_ next: GitGraphPin) -> Bool {
        guard canPin(next) else { return false }
        pin = pin == next ? nil : next
        return true
    }

    /// Esc。範囲の起点が無いときに固定を外す。固定していなければ false。
    @discardableResult
    package mutating func releasePin() -> Bool {
        guard pin != nil else { return false }
        pin = nil
        return true
    }

    private func canPin(_ pin: GitGraphPin) -> Bool {
        switch pin {
        case .branch(let ref): pinTips[ref] != nil
        case .commit(let hash): rows.contains(.commit(hash))
        }
    }

    private mutating func moveEdge(to row: GitViewSelection) {
        guard let anchor = rangeAnchor, case .commit(let edge) = row,
              let range = GitCommitRange(anchor: anchor, edge: edge, commits: commits) else { return apply(row) }
        apply(.range(range))
    }

    private mutating func apply(_ next: GitViewSelection) {
        guard next != selection else { return }
        selection = next
        openedPaths.removeAll()
        preferredPath = nil
        preferredFolder = nil
        selectedFolder = nil
        files = []
        visibleFiles = nil
        workingTreeRows = nil
        fileIndex = nil
        content = nil
        revision += 1
    }

    /// J・K。見えている行だけを巡る。絞り込みで今の行が隠れていれば、元のグラフでの位置から近い当たりへ移る。
    package mutating func moveRow(by offset: Int) {
        guard let current else { return }
        let visible = visibleRows
        guard let i = rows.firstIndex(of: current) else {
            // HEAD が取得上限の外でも、K で表示中の最も古いコミットへ戻れるようにする。
            if offset < 0, let last = visible.last { rangeAnchor == nil ? apply(last) : moveEdge(to: last) }
            return
        }
        let target: GitViewSelection?
        if let v = visible.firstIndex(of: current) {
            target = visible.indices.contains(v + offset) ? visible[v + offset] : nil
        } else {
            // 隠れた行から J は下の当たりを、K は上の当たりを1つ目に数える。
            let side = offset > 0 ? Array(rows[(i + 1)...]) : rows[..<i].reversed()
            let hits = side.filter { row in if case .commit(let hash) = row { filterHits?.contains(hash) == true } else { false } }
            target = hits.indices.contains(abs(offset) - 1) ? hits[abs(offset) - 1] : nil
        }
        guard let target else { return }
        rangeAnchor == nil ? apply(target) : moveEdge(to: target)
    }

    /// 絞り込みの語を替える。選んでいた行が当たらなくても、差分はそのまま。
    package mutating func setFilter(_ query: String) {
        filterQuery = query
        filterHits = GitCommitFilter.hits(in: commits, query: query)
    }

    package enum FilterSubmit: Equatable {
        /// 当たった先頭の行かhashの行を選んだ。
        case selected
        /// 語が無いか、当たりが無い。
        case none
        /// hashの形の語が、読み込んだコミットに無い。
        case missingHash(String)
        /// hashの形の語が、読み込んだ複数のコミットに当たる。
        case ambiguousHash(String)
    }

    /// 欄のEnter。語がhashの形なら、語を消して、読み込んだコミットからそのhashの行を選ぶ。
    /// そうでなければ、当たった先頭の行を選ぶ。どちらも範囲の起点を外す(Shiftなしのクリックと同じ)。
    /// TSUZURAのグラフは取得した行しか選べないので、parliamentと違い、読み込んだ範囲の外のhashは開かない。
    package mutating func submitFilter() -> FilterSubmit {
        if let hash = GitCommitFilter.hash(filterQuery) {
            let matches = commits.filter { $0.hash.hasPrefix(hash) }
            guard matches.count == 1, let match = matches.first, rows.contains(.commit(match.hash)) else {
                return matches.isEmpty ? .missingHash(hash) : .ambiguousHash(hash)
            }
            setFilter("")
            select(.commit(match.hash))
            return .selected
        }
        guard filterHits != nil, let first = visibleRows.first else { return .none }
        select(first)
        return .selected
    }

    /// パスも並びも変わっていない。フォルダの開閉、選択、検索、文書の位置を引き継ぐ。
    package mutating func updateStages(_ changes: GitStaging, plan: GitStaging.Plan) -> [Int] {
        let paths = Set(plan.paths)
        var indexes: [Int] = []
        for i in files.indices where paths.contains(files[i].rawPath) {
            guard let file = changes.entry(for: files[i].rawPath) else { continue }
            files[i] = file
            indexes.append(i)
        }
        return indexes
    }

    package mutating func setFiles(_ listing: [GitDiffFile], for request: Int) {
        guard request == revision, selection != nil else { return }
        let path = preferredPath ?? file?.rawPath
        let folder = preferredFolder ?? selectedFolder
        files = listing
        selectedFolder = folder.flatMap(resolveFolder)
        preferredFolder = nil
        visibleFiles = nil
        workingTreeRows = nil
        fileIndex = path.flatMap { path in files.firstIndex { $0.rawPath == path } }
            ?? files.indices.first
        content = nil
        preferredPath = nil
        revision += 1
    }

    private func resolveFolder(_ folder: Folder) -> Folder? {
        files.firstIndex { $0.rawPath.starts(with: folder.prefix) }.map {
            Folder(firstFile: $0, depth: folder.depth, prefix: folder.prefix)
        }
    }

    /// 検索中に一覧が入れ替わっても、入力前に選んでいたパスから探し直す。
    package struct SearchOrigin {
        fileprivate let path: Data
        package let file: Int
        package let folder: Folder?
    }

    package func searchOrigin(restoring origin: SearchOrigin? = nil) -> SearchOrigin? {
        guard let fileIndex else { return nil }
        guard let origin else {
            return SearchOrigin(path: files[fileIndex].rawPath, file: fileIndex, folder: selectedFolder)
        }
        let index = files.firstIndex { $0.rawPath == origin.path } ?? fileIndex
        return SearchOrigin(path: files[index].rawPath, file: index, folder: origin.folder.flatMap(resolveFolder))
    }

    package mutating func selectFolder(firstFile: Int, depth: Int) {
        if let folder = folder(firstFile: firstFile, depth: depth) { selectedFolder = folder }
    }

    package func folder(firstFile: Int, depth: Int) -> Folder? {
        guard files.indices.contains(firstFile), depth > 0 else { return nil }
        // Webから受け取るのは位置だけ。a/b/c と1行に畳んだときは c までを元のバイト列から切り出す。
        let raw = files[firstFile].rawPath
        let slashes = raw.indices.filter { raw[$0] == 47 }
        guard depth <= slashes.count else { return nil }
        return Folder(firstFile: firstFile, depth: depth, prefix: Data(raw[...slashes[depth - 1]]))
    }

    package mutating func selectFile(at index: Int) {
        guard files.indices.contains(index) else { return }
        selectedFolder = nil
        guard fileIndex != index else { return }
        fileIndex = index
        content = nil
        revision += 1
    }

    package mutating func setContent(_ value: GitDiffContent?, svgFaces faces: GitImagePair? = nil, for request: Int) {
        guard request == revision, fileIndex != nil else { return }
        content = value
        svgFaces = faces
    }

    // 描画差分の畳んだ区間を開く。替わる前の文書へのクリックと、描画差分を出していないときは断る。
    // 開いて上限を超えるかはWebが数えてから送るので、ここでは数えない。数えた時点の開いた区間の数
    // (`expanded`)が今と違えば、別の区間が先に開いているので断る。
    package mutating func expandFold(_ key: String, document: Int, expanded: Int) -> Bool {
        guard document == self.document, expanded == expandedFolds.count, content != nil, fileIsMarkdown,
              prefersRendered, !key.isEmpty, !expandedFolds.contains(key) else { return false }
        expandedFolds.append(key)
        return true
    }

    package mutating func requestDeferredContent() {
        guard content == .deferred, let file else { return }
        openedPaths.insert(file.rawPath)
        content = nil
        revision += 1
    }

    mutating func setVisibleFiles(_ indices: [Int]) {
        guard indices.allSatisfy(files.indices.contains) else { return }
        visibleFiles = indices
    }

    package mutating func setVisibleTreeRows(_ positions: [[Int]]) {
        var rows: [TreeRow] = []
        for pair in positions {
            guard pair.count == 2, files.indices.contains(pair[0]), pair[1] >= 0 else { return }
            rows.append(TreeRow(index: pair[0], depth: pair[1]))
        }
        // 検索とコミットの差分の移動はファイルだけを対象にする。
        setVisibleFiles(rows.compactMap { $0.depth == 0 ? $0.index : nil })
        workingTreeRows = selection?.isWorkingTree == true ? rows : nil
    }

    /// Webの文字列と同じUTF-16で、相対パス内の一致の開始・終了位置を交互に渡す。
    package func treeMatches(_ query: String) -> [String: [Int]] {
        matches(query, indices: visibleFiles ?? Array(files.indices)) { files[$0].path }
    }

    package func headingMatches(_ query: String) -> [String: [Int]] {
        matches(query, indices: headings.indices) { headings[$0] }
    }

    private func matches(_ query: String, indices: some Sequence<Int>, name: (Int) -> String) -> [String: [Int]] {
        guard !query.isEmpty else { return [:] }
        var matches: [String: [Int]] = [:]
        for index in indices {
            var offsets: [Int] = []
            name(index).forEachNameMatch(query) { range in
                offsets.append(range.location)
                offsets.append(NSMaxRange(range))
            }
            if !offsets.isEmpty { matches[String(index)] = offsets }
        }
        return matches
    }

    /// 検索中に選択が動いても、入力を始めた位置から探し直す。フォルダはその先頭ファイルの直前。
    package func matchingFile(_ query: String, direction: SearchDirection, from start: Int, inFolder: Bool) -> Int? {
        guard !query.isEmpty else { return nil }
        let rows = visibleFiles ?? Array(files.indices)
        guard !rows.isEmpty else { return nil }
        let next = rows.firstIndex { inFolder ? $0 >= start : $0 > start } ?? rows.count
        let previous = rows.lastIndex { $0 < start } ?? -1
        let first = direction == .forward ? next : previous
        for offset in rows.indices {
            let index = rows[(first + direction.step * offset + rows.count) % rows.count]
            if files[index].path.nameMatch(query) != nil { return index }
        }
        return nil
    }

    // ツリーの開閉で隠れたファイルを飛ばす。添字は Core の一覧に対するもの。
    package mutating func moveFile(_ move: GitSidebarMove) {
        guard let index = fileIndex else { return }
        if let rows = workingTreeRows {
            let position: Int
            switch move {
            case .first: position = 0
            case .last: position = rows.count - 1
            case .next, .previous:
                let current = TreeRow(index: selectedFolder?.firstFile ?? index, depth: selectedFolder?.depth ?? 0)
                guard let i = rows.firstIndex(of: current) else { return }
                position = i + (move == .next ? 1 : -1)
            }
            guard rows.indices.contains(position) else { return }
            let row = rows[position]
            if row.depth == 0 { selectFile(at: row.index) }
            else { selectFolder(firstFile: row.index, depth: row.depth) }
            return
        }
        let offset: Int
        switch move {
        case .first, .last:
            // 通知前は全件が対象。全フォルダを閉じたあとの空配列では移動しない。
            let target: Int?
            if let visibleFiles {
                target = move == .first ? visibleFiles.first : visibleFiles.last
            } else {
                target = move == .first ? files.indices.first : files.indices.last
            }
            if let target { selectFile(at: target) }
            return
        case .next: offset = 1
        case .previous: offset = -1
        }
        if let folder = selectedFolder {
            let first = folder.firstFile
            if let indices = visibleFiles {
                let next = offset > 0 ? indices.first { $0 >= first } : indices.last { $0 < first }
                if let next { selectFile(at: next) }
            } else {
                selectFile(at: offset > 0 ? first : first - 1)
            }
            return
        }
        guard let visible = visibleFiles else { return selectFile(at: index + offset) }
        if let i = visible.firstIndex(of: index) {
            if visible.indices.contains(i + offset) { selectFile(at: visible[i + offset]) }
        } else if let next = offset > 0 ? visible.first(where: { $0 > index }) : visible.last(where: { $0 < index }) {
            selectFile(at: next)
        }
    }
}

package struct GitViewKeys {
    package enum Command: Equatable {
        case openFolder, quickSwitch(QuickSwitch), copyPath(PathCopyFormat), copySelection
        case moveRow(Int), moveSidebar(GitSidebarMove), moveHunk(Int), halfPage(Int), reload, open, close
        case toggleSidebar
        case toggleRendered, toggleDiffLayout, toggleRange, cancelRange, filter, tab(TabCommand), layout(LayoutCommand)
        case cycleImageMode, flipImage, toggleRefs, switchBranch, reset, push, keymap
        case staging(GitStaging.Action), toggleStageSide
        case search(SearchDirection), repeatSearch(reverse: Bool)
        case consumed

        /// 今のGitビューを変えずに、別のタブを開くか移る操作。pushの送信中も受け付ける。
        /// Enterもフォルダなら別のタブを開くが、送信に使ったEnterの打ち過ぎと区別できないので含めない。
        package var leavesGitView: Bool {
            switch self {
            case .openFolder, .quickSwitch, .tab(.new), .tab(.next), .tab(.previous), .tab(.number): true
            default: false
            }
        }
    }

    private var prefix = PanePrefixKeys()
    private enum Pending { case g, y, z, commandJ, controlJ }
    private var pending: Pending?
    private var choosing: Bool { pending == .commandJ || pending == .controlJ }
    // 確認パネルを出せなかったとき、続けて入力した Tab や Enter を一覧に渡さない。
    package enum RejectedConfirmation { case enter, tabThenEnter }
    package var rejectedConfirmation: RejectedConfirmation?
    package var commandLine: String? {
        if choosing { return pending == .commandJ ? "⌘J" : "Ctrl+J" }
        return prefix.commandLine
    }
    package var awaitingPrefixKey: Bool { prefix.isPending || choosing }
    package var isPending: Bool { pending != nil || prefix.isPending }
    package init() {}

    /// pushの送信中に、別のタブを開く操作にならない入力の途中を破棄する。
    /// 残すと、送信が終わったあとの1打と合わせて ZZ などが成立する。「:」の途中はステータス行に見えているので残す。
    package mutating func keepLeavingPrefix() {
        if pending != .g && !choosing { pending = nil }
        if prefix.commandLine == nil { prefix = PanePrefixKeys() }
    }

    // 未割り当てのキーもここで消費する。一覧のファイル操作へは渡さない。
    package mutating func interpret(_ key: KeyStroke?, isRepeat: Bool = false) -> Command {
        if isRepeat {
            // 長押しで2打目を実行せず、指を離した後の1打にも持ち越さない。
            if key == KeyStroke("g") || key == KeyStroke("y") { pending = nil }
            guard !isPending else { return .consumed }
            return Self.movement(key) ?? .consumed
        }
        let previous = pending
        if choosing {
            pending = nil
            return QuickSwitch(key).map(Command.quickSwitch) ?? .consumed
        }
        pending = nil
        switch prefix.interpret(key, mode: .navigation) {
        case .consumed: return .consumed
        case .command(let layout): return .layout(layout)
        case .paneCommand(.closeOrHide): return .close
        case .paneCommand(.tab(let command)): return .tab(command)
        case .paneCommand: return .consumed
        case .pass: break
        }
        if previous == .y {
            if case .command(.copyPath(let format)) = PaneKeys.interpret(key, after: [KeyStroke("y")], mode: .navigation) {
                return .copyPath(format)
            }
            return .consumed
        }
        if previous == .z {
            return key == KeyStroke("z", modifiers: .shift) || key == KeyStroke("q", modifiers: .shift) ? .close : .consumed
        }
        if previous == .g {
            switch key {
            case KeyStroke("g"): return .moveSidebar(.first)
            case KeyStroke("z"): return .quickSwitch(.gitRepositories)
            case KeyStroke("?"): return .keymap
            case KeyStroke("t"): return .tab(.next)
            case KeyStroke("t", modifiers: .shift): return .tab(.previous)
            default: return .consumed
            }
        }
        if let movement = Self.movement(key) { return movement }
        switch key {
        case KeyStroke("j", modifiers: .control): pending = .controlJ; return .consumed
        case KeyStroke("j", modifiers: .command): pending = .commandJ; return .consumed
        case KeyStroke("r"): return .reset
        case KeyStroke("g"): pending = .g; return .consumed
        case KeyStroke("y"): pending = .y; return .consumed
        case KeyStroke("z", modifiers: .shift): pending = .z; return .consumed
        case KeyStroke("o"): return .openFolder
        case KeyStroke("g", modifiers: .shift): return .moveSidebar(.last)
        case KeyStroke("r", modifiers: .shift): return .reload
        // 長押しでは切り替えない。キーリピートは上の movement だけを通す。
        case KeyStroke("t"): return .toggleRendered
        case KeyStroke("\t"): return .toggleSidebar
        case KeyStroke("s"): return .toggleDiffLayout
        // 画像の新旧は履歴と未コミット変更で同じキーにする。
        case KeyStroke("i"): return .cycleImageMode
        case KeyStroke("x"): return .flipImage
        case KeyStroke(" "): return .staging(.toggle)
        case KeyStroke("a"): return .staging(.toggleAll)
        case KeyStroke("m"): return .toggleStageSide
        case KeyStroke("d"): return .staging(.discard)
        case KeyStroke("d", modifiers: .shift): return .staging(.discardAll)
        case KeyStroke("c"): return .staging(.commit)
        case KeyStroke("c", modifiers: .command): return .copySelection
        case KeyStroke("c", modifiers: .shift): return .staging(.amend)
        // 一覧の v と同じく、今いる行を起点にして J・K で範囲を広げる。
        case KeyStroke("v"): return .toggleRange
        case KeyStroke("\u{1b}"): return .cancelRange
        case KeyStroke("/"): return .search(.forward)
        case KeyStroke("?"): return .search(.backward)
        case KeyStroke("f", modifiers: .shift): return .filter
        case KeyStroke("p", modifiers: .shift): return .push
        case KeyStroke("b"): return .toggleRefs
        case KeyStroke("b", modifiers: .shift): return .switchBranch
        case KeyStroke("\r"): return .open
        case KeyStroke("q"): return .close
        default: return .consumed
        }
    }

    private static func movement(_ key: KeyStroke?) -> Command? {
        switch key {
        case KeyStroke("j", modifiers: .shift), KeyStroke("\u{f701}", modifiers: .shift): .moveRow(1)
        case KeyStroke("k", modifiers: .shift), KeyStroke("\u{f700}", modifiers: .shift): .moveRow(-1)
        case KeyStroke("n"): .repeatSearch(reverse: false)
        case KeyStroke("n", modifiers: .shift): .repeatSearch(reverse: true)
        case KeyStroke("j"), KeyStroke("\u{f701}"): .moveSidebar(.next)
        case KeyStroke("k"), KeyStroke("\u{f700}"): .moveSidebar(.previous)
        case KeyStroke("\u{f72d}"): .halfPage(2)
        case KeyStroke("\u{f72c}"): .halfPage(-2)
        case KeyStroke("]"): .moveHunk(1)
        case KeyStroke("["): .moveHunk(-1)
        case KeyStroke("d", modifiers: .control), KeyStroke("d", modifiers: .command): .halfPage(1)
        case KeyStroke("u", modifiers: .control), KeyStroke("u", modifiers: .command): .halfPage(-1)
        default: nil
        }
    }
}
