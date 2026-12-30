import AppKit
import TsuzuraCore
import WebKit

extension GitViewError {
    var status: String {
        switch self {
        case .noWorktree: "Gitの作業ツリーが見つかりません"
        case .unavailable: "Gitを実行できません"
        case .failed(let message): message.isEmpty ? "Gitの実行に失敗しました" : message
        case .timedOut: "Gitの読み込みを時間上限で打ち切りました"
        case .outputLimit: "Gitの読み込みを出力上限で打ち切りました"
        case .cancelled: ""
        case .invalidOutput: "Gitの出力を読み取れません"
        }
    }
}

@MainActor
final class GitView: NSView {
    let reader: GitViewReader
    let web = WebPreview(content: .gitGraph)
    let diff = WebPreview(content: .gitDiff)
    private(set) var diffLoading: Task<Void, Never>?
    private(set) var fileDrawing: Task<Void, Error>?
    private(set) var treeRevision: Int?
    private var staging: GitStaging?
    weak var pane: PaneController?

    var acceptsMenu: Bool {
        guard let pane, pane.gitView === self, pane.isActivePane, pane.fileEditor == nil, pane.acceptsGitMenu,
              let window, !isHiddenOrHasHiddenAncestor, window.attachedSheet == nil,
              (window as? BrowserWindow)?.keymap == nil else { return false }
        return true
    }

    var acceptsClick: Bool { acceptsMenu && pane?.acceptsGitClicks == true }

    func performClick(_ command: GitViewKeys.Command) {
        guard acceptsMenu, let pane, pane.allowsGitCommand(command) else { return }
        keys = GitViewKeys()
        pane.lastKeyWasRepeat = false
        _ = pane.handle(key: nil, gitCommand: command)
        pane.holdsLastKey = false
    }

    // 一覧の読み直しとリポジトリの排他は別々に切り替わる。状態が変わったときだけページへ送る。
    private var treeControls: [String: Bool]?
    func refreshTreeControls() {
        // 読み直し中は前の一覧の濃さを保つ。クリックは受け取ったときに断る。
        guard !isReadingFileList, treeRevision != nil, state.selection?.isWorkingTree == true, let pane else { return }
        let enabled = pane.canStageFromTree(.toggle) && (try? plan(.toggle)) != nil
        let controls = ["toggleAll": enabled, "commit": enabled && (staging?.count ?? 0) > 0,
                        "discard": enabled && pane.canStageFromTree(.discard) && (try? plan(.discard)) != nil]
        guard controls != treeControls else { return }
        treeControls = controls
        diff.callAsyncJavaScript("gitDiff.controls(value)", arguments: ["value": controls],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    func toggleStageSide() {
        guard !isReadingFileList, state.outline != .shown, state.activeFolder == nil,
              let staged = state.file?.stagedSide else { return }
        readFiles(stagedSide: !staged)
    }

    func plan(_ action: GitStaging.Action, at index: Int? = nil, folder: GitViewState.Folder? = nil) throws -> GitStaging.Plan? {
        guard state.selection?.isWorkingTree == true, state.filterHits == nil,
              state.outline != .shown, treeRevision != nil, !isReadingFileList,
              let staging, diffReader?.sameWorktree(as: staging.reader) == true,
              staging.repository == graph?.syncRepository else { return nil }
        return try staging.plan(action, file: index.map { state.files[$0] } ?? state.file,
                                folder: index == nil ? state.activeFolder : folder)
    }

    /// グラフを読み直さずに、選んだ行の件数だけを替える。Swiftのグラフも替え、次の自動更新で描き直さない。
    private func updateDirtyCount(_ count: Int) {
        guard let selection = state.selection, let generation = submittedRevision,
              let root = graph?.updateDirtyCount(count, for: selection) else { return }
        web.callAsyncJavaScript("return gitGraph.dirtyCount(generation, root, count)", arguments: [
            "generation": generation, "root": root, "count": count,
        ], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, submittedRevision == generation, (try? result.get()) as? Bool != true else { return }
            displayedRevision = nil
            reload(automatically: true)
        }
    }

    /// 同じworktreeの同じ一覧だけに適用する。別の行の本文を読んでいるときは待たせない。
    func applyStages(_ changes: GitStaging, dirtyCount: Int?, plan: GitStaging.Plan) -> Bool {
        guard let staging, let treeRevision, !isReadingFileList, state.selection?.isWorkingTree == true,
              diffReader?.sameWorktree(as: changes.reader) == true, plan.matches(staging) else { return false }
        self.staging = changes
        let wasPartial = state.file?.stage == .partial
        let indexes = state.updateStages(changes, plan: plan)
        refreshTreeControls()
        guard indexes.count == plan.count else { return false }
        guard let json = try? JSONEncoder().encode(indexes.map { state.files[$0] }) else { return false }
        diff.callAsyncJavaScript("return gitDiff.stages(generation, indexes, json, count)", arguments: [
            "generation": treeRevision, "indexes": indexes, "json": String(decoding: json, as: UTF8.self), "count": changes.count,
        ], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.treeRevision == treeRevision else { return }
            if (try? result.get()) as? Bool != true { readFiles() }
        }
        if let dirtyCount { updateDirtyCount(dirtyCount) }
        guard let index = state.fileIndex, let file = state.file else { return true }
        let selected = indexes.contains(index)
        // Markdownの本文が同じでも、埋め込み画像を読む側やインデックスの画像が替わる。
        let refreshImages = selected && (file.isImage || state.fileIsMarkdown)
            || state.fileIsMarkdown && state.prefersRendered && indexes.contains { state.files[$0].isImage }
        guard selected || refreshImages else { return true }
        listingBase = changes.base(for: file)
        if refreshImages {
            // 古い画像の要求を取り消したまま本文の確認を待たず、続けて新しいURLを渡す。
            resetImageSources()
            if !wasPartial { updateShownImages(file, request: state.revision) }
        }
        // フィルター・改行変換などでステージの本文だけが変わる場合がある。
        // チェックの描画と次の操作を止めずに確かめ、同じ本文ならスクロール位置も保つ。
        guard let content = state.content else {
            updateFile()
            return true
        }
        diffLoading?.cancel()
        diffLoading = Task { [weak self, request = state.revision] in
            do {
                guard let self else { return }
                // 一部ステージの解消時は差分の切り替えボタンも更新する。
                let drew = try await readContent(file, request: request, previous: wasPartial ? nil : content)
                if !drew && refreshImages { updateShownImages(file, request: request) }
            } catch {
                if !Task.isCancelled { self?.diffFailed() }
            }
        }
        return true
    }

    private(set) var state = GitViewState() {
        // 文書(本文・行とファイル・描画かソースか)が替わったら、画像の読み込みを取り消して数え直す。
        // 画像の無い文書やソース差分へ移ったときも、待っている読み込みを残さない。
        didSet {
            if state.document != images.document { beginImageDocument() }
            if let doc = treeSearch?.headingDocument, doc != state.document {
                treeSearch = nil
                headingSearchInvalidated?()
            }
        }
    }
    private(set) var graph: GitCommitGraph?
    private(set) var loading: Task<Void, Never>?
    private(set) var drawing: Task<Void, Never>?
    // エディターが必要とするのは選択中のパスだけ。本文の取得と両方の WebKit の描画は待たない。
    private var readingGraph = false { didSet { resumeFileListWaiters(); refreshTreeControls() } }
    private var readingFiles = false { didSet { resumeFileListWaiters(); refreshTreeControls() } }
    private var fileListWaiters: [CheckedContinuation<Void, Never>] = []
    var isReadingFileList: Bool { readingGraph || readingFiles }
    // 取得中に選択を移しても新しいグラフは受け取る。行とファイルの revision とは分ける。
    private(set) var revision = 0
    private var displayedRevision: Int?
    // Webへ描き終えた絞り込みの語。分からなければ nil で、次の描画で当たりを送り直す。
    private var drawnFilter: String?
    // 応答待ちを打ち切っても、同じ世代のグラフが遅れて描けたらクリックを受け取る。
    private var submittedRevision: Int?
    // 応答を待っているグラフの読み込みの世代。待つ間は選択と当たりを送らない。
    // 応答が届くか打ち切られたら外す。描けたかが分からなくても、以後の描画は止めない。
    private var pendingGraphLoad: Int?
    // 描画差分の画像。一覧を取得した時点の比較元から読み、本文と画像を同じ版にそろえる。
    // 文書と側ごとの世代は読み込み役が持つ(`GitImageLoader`)。
    private let images = GitImageLoader()
    private var listingBase: GitDiffBase?
    // 今の文書の画像を読む比較元。文書が替わると最新の一覧の比較元にし、同じ文書のまま比較元が替わったら
    // 世代を進めてからそろえる。自動更新が途中で取り消されても、次の自動更新で食い違いに気づける。
    private var imageBase: GitDiffBase?
    // 未コミット変更で作業ツリーから読んだ画像の、読む前のファイルの状態(無ければ nil)。キーはパスのバイト列。
    // 自動更新で本文と一覧が同じでも、画像だけが替わったかを確かめる。今の文書と新しい側の世代の分だけを持つ。
    private var servedStamps: [Data: GitWorkStamp?] = [:]
    // 名前で引く索引(`GitImageNames`)。画像の数だけGitを起こさないよう、版ごとに1回だけ取る。
    // コミットとツリーはhashごとに直近の数件を文書をまたいで使い回す。作業ツリーは文書と新しい側の世代ごとに取り直す。
    private var treeNames: [(tree: String, names: Task<GitImageNames?, Never>)] = []
    private var workNames: (document: Int, generation: Int, names: Task<GitImageNames?, Never>)?
    private static let treeNamesKept = 4
    // Webへ反映した画像の基準のURL。自動更新が途中で取り消されても、次の自動更新で食い違いに気づいて送り直す。
    private var shownImages: [String: String]?
    private static let loadingMessage = "コミットを取得中…"
    /// 一覧の行の先端が、読み込んだコミットの外にある。
    static let outsideMessage = "読み込んだコミットの外にあるため選べません"
    var keys = GitViewKeys()
    // 自動更新の完了時に、外から渡されたパスを開けなかった理由を消さない。
    private(set) var statusMessage = "" {
        didSet { statusChanged?() }
    }
    var statusChanged: (() -> Void)?
    /// 取得したグラフをCoreへ反映した。当たりが替わりうるので、絞り込みの断りを消させる。
    var graphReloaded: (() -> Void)?
    enum FetchTrigger { case open, activation }
    var fetchTrigger: FetchTrigger? = .open
    var graphDisplayed: (() -> Void)?
    var autoFetchFailed = false { didSet { statusChanged?() } }
    var treeSearchResumed: ((Bool) -> Void)?
    var headingSearchInvalidated: (() -> Void)?
    var rowClicked: (() -> Void)?
    var syncRequested: ((GitSync.Action, GitCommitGraph, MenuActivation?) -> Void)?
    var switchRequested: ((String, GitCommitGraph, MenuActivation?) -> Void)?

    func showSync(_ value: String?, feedback: String = "") {
        web.callAsyncJavaScript("gitGraph.running(action, feedback)",
            arguments: ["action": value ?? "", "feedback": feedback], in: nil, in: .defaultClient, completionHandler: nil)
    }
    /// ブランチとタグの一覧のタブを替えた。待っている絞り込み欄のEnterの答えを捨てさせる。
    var refsTabChanged: (() -> Void)?
    var index: Int? { state.current.flatMap { state.rows.firstIndex(of: $0) } }

    /// グラフへ渡す範囲の印。反転する行・終点・下の行の添字と、下の行の変更を含むか。範囲でなければ nil。
    private var rangeMarks: [String: Any]? {
        guard case .range(let range) = state.selection else { return nil }
        var position: [String: Int] = [:]
        for (i, row) in state.rows.enumerated() { if case .commit(let hash) = row { position[hash] = i } }
        guard let to = position[range.to], let start = position[range.start] else { return nil }
        return ["rows": state.rangeRows.compactMap { position[$0] }, "to": to, "start": start,
                "inclusive": range.inclusive]
    }

    /// Webへ送る絞り込みの当たり。絞り込んでいなければ NSNull。
    private var filterArguments: [String: Any] {
        ["hits": state.filterHits.map { Array($0) } ?? NSNull()]
    }

    /// ほかのworktreeの読み手。グラフの読み込みのたびに、未コミット変更の行を出すworktreeの分を用意する。
    private var worktreeReaders: [String: GitViewReader] = [:]

    /// その行の差分を読む読み手。ほかのworktreeを開けていなければ nil。
    func reader(for selection: GitViewSelection) -> GitViewReader? {
        if case .worktree(let root) = selection { return worktreeReaders[root] }
        return reader
    }

    /// 今の行の本文と画像を読む読み手。コミットの中身はどのworktreeからでも同じに読める。
    /// 開けなかったworktreeでは nil。このGitビューの作業ツリーで代わりに読まない。
    var diffReader: GitViewReader? {
        guard let selection = state.selection else { return reader }
        return reader(for: selection)
    }

    var worktreeSource: GitCommitGraph.WorktreeSource? {
        guard let selection = state.selection else { return nil }
        return graph?.worktreeSource(for: selection, pin: state.pin)
    }

    // キー入力時、またはメニューを開いた時点の項目をコピーする。選択の照合はハイライトにだけ使う。
    struct PathCopyTarget {
        let path: String
        let reader: GitViewReader
        let source: GitCommitGraph.WorktreeSource?
        let revision: Int
        let isFolder: Bool
    }

    var pathCopyTarget: PathCopyTarget? {
        guard let path = state.selectedPath, let reader = diffReader else { return nil }
        return PathCopyTarget(path: path, reader: reader, source: worktreeSource,
                              revision: state.revision, isFolder: state.activeFolder != nil)
    }

    func stillShows(_ target: PathCopyTarget) -> Bool {
        state.revision == target.revision && state.selectedPath?.utf8.elementsEqual(target.path.utf8) == true
            && (state.activeFolder != nil) == target.isFolder && worktreeSource == target.source
            && diffReader?.sameWorktree(as: target.reader) == true
    }

    // ブランチとタグの一覧の名前の絞り込みの語と、`b` で隠したか。固定は `state.pin`。描くのはページで、値はここが持つ。
    // 送るたびに番号を進め、ページは古い番号の知らせを捨てる。
    let refsField = NSTextField()
    private(set) var refsQuery = ""
    private(set) var refsHidden = false
    private(set) var viewSequence = 0
    private var viewArguments: [String: Any] {
        let pin: Any = switch state.pin {
        case .branch(let ref)?: ["kind": "branch", "ref": ref]
        case .commit(let hash)?: ["kind": "commit", "hash": hash]
        case nil: NSNull()
        }
        return ["query": refsQuery, "hidden": refsHidden, "pin": pin, "sequence": viewSequence]
    }
    /// 一覧を出せる幅か。parliamentと同じくページの幅で決める。値は `graph.js` の `REFS_MIN_PAGE` と同じ。
    var refsAvailable: Bool { web.bounds.width >= 1080 }

    /// 初回の読み込み中に出す雀。グラフを一度描くか、読み込みに失敗したら消す。
    let loadingArt = GitLoadingView()
    /// グラフを一度でも描き終えたか。`graph` は描く前に入るので、描くのに失敗したあとの `R` で雀を出せるよう分ける。
    private(set) var drewGraph = false

    override var acceptsFirstResponder: Bool { true }

    /// 作者の画像。全タブのGitビューで共有する。
    private let authors: GitAuthorImages

    init(reader: GitViewReader, authors: GitAuthorImages = .shared) {
        self.reader = reader
        self.authors = authors
        super.init(frame: .zero)
        authors.register(self)
        web.loadAuthorImage = { [weak authors] url in authors?.data(for: url) }
        addSubview(web)
        addSubview(diff)
        refsField.placeholderString = "ブランチ・タグを名前で絞り込む"
        refsField.setAccessibilityLabel("ブランチとタグの一覧を名前で絞り込む")
        refsField.usesSingleLineMode = true
        refsField.font = .systemFont(ofSize: 12)
        refsField.isHidden = true
        addSubview(refsField)
        addSubview(loadingArt)
        diff.configuration.userContentController.add(SelectionHandler(self), contentWorld: .defaultClient,
                                                     name: "diffAction")
        // 描画差分の画像は、今の文書と画像の世代から読む。文書が替わったあとに届いた古い要求には返さない。
        diff.loadGitImage = { [weak self] request in
            await self?.loadImage(request)
        }
        diff.processTerminated = { [weak self] in
            self?.stopDiff()
            self?.statusMessage = "差分の表示が終了しました。rで読み直せます"
        }
        web.configuration.userContentController.add(SelectionHandler(self), contentWorld: .defaultClient,
                                                    name: "selectCommit")
        web.processTerminated = { [weak self] in
            self?.stop()
            self?.web.isHidden = true
            self?.layoutRefsField()
            self?.loadingArt.dismiss()
            self?.statusMessage = "コミットグラフの表示が終了しました。rで読み直せます"
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func beginImageDocument() {
        images.begin(state.document)
        imageBase = listingBase
        servedStamps = [:]
        resetWorkNames()
        shownImages = nil
    }

    private func resetWorkNames() {
        workNames?.names.cancel()
        workNames = nil
    }

    /// 要求の版の名前の索引。同じ版の間は1回だけ取る。
    private func imageNames(_ request: GitImageRequest, base: GitDiffBase) async -> GitImageNames? {
        guard images.isCurrent(request), let source = diffReader else { return nil }
        if request.side == .new, base.new == nil {
            if let work = workNames, work.document == request.document, work.generation == request.generation {
                return await work.names.value
            }
            workNames?.names.cancel()
            let names = Task { try? await source.imageNames(side: .new, base: base) }
            workNames = (request.document, request.generation, names)
            return await names.value
        }
        guard let tree = request.side == .old ? base.old : base.new else { return nil }
        if tree == GitDiffBase.index { return try? await source.imageNames(side: request.side, base: base) }
        if let index = treeNames.firstIndex(where: { $0.tree == tree }) { return await treeNames[index].names.value }
        let names = Task { try? await source.imageNames(side: request.side, base: base) }
        treeNames.append((tree, names))
        if treeNames.count > Self.treeNamesKept { treeNames.removeFirst() }
        return await names.value
    }

    /// その版でのMarkdownのルートからのパス。名前で引く候補を、そのフォルダからの近さで並べる。
    /// 画像の並置では、その版の画像のパス。
    private func markdownPath(_ side: GitImageSide) -> String? {
        guard let file = state.file else { return nil }
        return side == .old ? (file.oldPath ?? file.path) : file.path
    }

    /// 画像を読む文書か。描画差分でMarkdownの本文を表示している間と、画像の新旧を並べている間だけ読む。
    private var readsImages: Bool {
        state.content != nil && (state.fileIsMarkdown && state.prefersRendered || state.fileShowsImage)
    }

    // 一覧を取得した時点の比較元から読む。待ちから戻ったときと読み終えたときも、今の文書と世代の要求かを照らす。
    private func loadImage(_ request: GitImageRequest) async -> Data? {
        // ほかのworktreeを開けていなければ、このGitビューの作業ツリーで代わりに読まない。
        guard images.isCurrent(request), readsImages, let base = imageBase,
              let markdown = markdownPath(request.side), let source = diffReader else { return nil }
        // 画像の並置は、その側のファイルそのものだけを読む。名前では引かず、上限は並置の大きさ。
        var pairLimit: Int?
        if state.fileShowsImage {
            // 置換文字を含むパスは、元の名前と別のファイルを指しうるので読まない(`GitDiffFile.worktreePath` と同じ考え)。
            guard request.name == nil, request.candidateBytes == [Data(markdown.utf8)],
                  !markdown.unicodeScalars.contains("\u{FFFD}") else { return nil }
            pairLimit = reader.imageBytes
        }
        let worktree = request.side == .new && base.new == nil
        let data = await images.load(request, locate: { [weak self] in
            let lookup = if let pairLimit {
                try? await source.locateImage(request.candidates, side: request.side, base: base, limit: pairLimit)
            } else {
                try? await source.locateImage(request, markdown: markdown, base: base, names: { [weak self] in
                    await self?.imageNames(request, base: base)
                })
            }
            // 作業ツリーの画像は、読む前の状態を控える。読んだあとに替わっても、次の自動更新で気づける。
            if worktree, let self, let lookup, images.isCurrent(request) {
                for (path, stamp) in lookup.examined { servedStamps[path] = stamp }
            }
            return lookup?.location
        }, read: { location in
            try? await source.readImage(location)
        })
        return images.isCurrent(request) ? data : nil
    }

    // 本文や見出しを残して、操作前の画像の読み込みだけを取り消す。
    private func resetImageSources() {
        imageBase = listingBase
        images.advance(.old)
        images.advance(.new)
        servedStamps = [:]
        resetWorkNames()
    }

    private func updateShownImages(_ file: GitDiffFile, request: Int) {
        guard !Task.isCancelled, state.revision == request, readsImages else { return }
        let document = state.document
        let bases = imageBases(for: file)
        // showの応答待ちでもページは同じ文書を描き始めている。文書番号はページ側でも照合する。
        guard bases != shownImages else { return }
        diff.callAsyncJavaScript("return gitDiff.images(bases, document)",
                                 arguments: ["bases": bases, "document": document],
                                 in: nil, in: .defaultClient) { [weak self] result in
            guard let self, case .success(let applied) = result, applied as? Bool == true, state.document == document else { return }
            shownImages = bases
        }
    }

    // 自動更新で一覧と本文が同じだったとき、画像だけを読み直すかを決めて世代を進める。
    // 比較元が替わった(一覧のあとに HEAD が動いた)ときは両側を、未コミット変更で作業ツリーの画像が
    // 替わったときは新しい側だけを進める。進めない側の数と大きさは引き継ぐ。
    private func advanceImageGenerations(request: Int) async {
        if imageBase != listingBase {
            resetImageSources()
            return
        }
        // 名前で引いた画像は、試した候補と見つけたファイルの状態を控えてある。同じ名前のファイルが増えたか減ったかは
        // 確かめなくてよい。追跡と未追跡のファイルの出入りは一覧(未追跡と削除を含む)に出て、一覧が替われば文書が進む。
        guard !servedStamps.isEmpty, let source = diffReader else { return }
        let document = state.document
        let generation = images.generation(.new)
        let paths = Array(servedStamps.keys)
        let now = await source.workStamps(paths)
        guard state.revision == request, state.document == document, images.generation(.new) == generation,
              paths.contains(where: { now[$0] != servedStamps[$0] ?? nil }) else { return }
        images.advance(.new)
        servedStamps = [:]
        resetWorkNames()
    }

    private func imageBases(for file: GitDiffFile) -> [String: String] {
        var bases: [String: String] = [:]
        bases["old"] = GitImageRequest.base(document: state.document, generation: images.generation(.old), side: .old,
                                            markdown: file.oldPath ?? file.path)
        bases["new"] = GitImageRequest.base(document: state.document, generation: images.generation(.new), side: .new,
                                            markdown: file.path)
        return bases
    }

    // 境目で決めた大きさは、全Gitビューで共有するウィンドウの値を読む。ウィンドウの外では既定の大きさを使う。
    private var browser: BrowserWindowController? { window?.windowController as? BrowserWindowController }
    private var split: GitViewSplit {
        var split = browser?.gitViewSplit ?? GitViewSplit()
        if let draggedGraphHeight { split.graphHeight = draggedGraphHeight }
        return split
    }
    // 上段とコミットグラフの間の帯を掴んだ位置と、そのときのグラフの高さ。掴んだ瞬間に高さが飛ばないよう差分で動かす。
    private var graphDrag: (y: CGFloat, height: CGFloat)?
    // ドラッグ中の高さ。離すまで共有の値へ書かない。
    private var draggedGraphHeight: CGFloat?
    private var graphGap: NSRect {
        NSRect(x: 0, y: web.frame.maxY, width: bounds.width, height: GitViewSplit.gap)
    }

    // HistoryRefs.vue のタブの高さ30 ptと、tsuzura.css の幅320 pt・入力欄の余白30 ptに合わせる。
    private func layoutRefsField() {
        let hidden = !refsAvailable || refsHidden || !drewGraph || web.isHidden
        if hidden, refsField.currentEditor() != nil { window?.makeFirstResponder(self) }
        refsField.isHidden = hidden
        refsField.frame = NSRect(x: web.frame.maxX - 312, y: web.frame.maxY - 56, width: 304, height: 22)
    }

    override func layout() {
        super.layout()
        let height = split.graph(in: bounds.height)
        let gap = GitViewSplit.gap
        web.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        layoutRefsField()
        diff.frame = NSRect(x: 0, y: height + gap, width: bounds.width, height: max(0, bounds.height - height - gap))
        let art = GitLoadingView.size
        loadingArt.frame = NSRect(x: ((bounds.width - art.width) / 2).rounded(), y: ((bounds.height - art.height) / 2).rounded(),
                                  width: art.width, height: art.height)
        // 帯は自分で塗り、カーソルも帯の位置に合わせる。
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// 2つの境目のドラッグを、決めた大きさを書かずに取り消す。マウスボタンを離す知らせが来ない場面で呼ぶ。
    /// 裏のタブへ移る・エディターへ移る・ウィンドウがキーでなくなるとき。
    func cancelSplitDrag() {
        if graphDrag != nil || draggedGraphHeight != nil {
            graphDrag = nil
            draggedGraphHeight = nil
            needsLayout = true
        }
        diff.callAsyncJavaScript("gitDiff.cancelDrag()", arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
    }

    private var resignKeyObserver: NSObjectProtocol?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow !== window else { return }
        if window != nil { cancelSplitDrag() }
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = newWindow.map {
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: $0, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelSplitDrag() }
            }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelSplitDrag()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // 裏のタブにいる間に、ほかのGitビューで境目が動いていれば合わせる。
        // ページをまだ読み込んでいなければ効かず、読み込んだあとの readFiles が渡す。
        needsLayout = true
        applyTreeWidth()
        applyDiffLayout()
        applyImageMode()
    }

    override func resetCursorRects() {
        addCursorRect(graphGap, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // 前のドラッグがマウスボタンを離す知らせなしに残っていても、新しいクリックで捨てる。
        graphDrag = nil
        if draggedGraphHeight != nil {
            draggedGraphHeight = nil
            needsLayout = true
        }
        guard graphGap.contains(point) else { return super.mouseDown(with: event) }
        // ダブルクリックで既定の高さへ戻す。狭めすぎて戻せない、を起こさないため。
        if event.clickCount == 2 {
            graphDrag = nil
            draggedGraphHeight = nil
            browser?.gitViewSplit.graphHeight = nil
            needsLayout = true
            return
        }
        graphDrag = (point.y, web.frame.height)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let graphDrag else { return super.mouseDragged(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        // グラフは下にあるので、上へ動かすと高くなる。最小の大きさに収めた値を持ち、範囲の外へ動かした分を溜めない。
        draggedGraphHeight = GitViewSplit(graphHeight: graphDrag.height + point.y - graphDrag.y).graph(in: bounds.height)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func mouseUp(with event: NSEvent) {
        guard let graphDrag else { return super.mouseUp(with: event) }
        self.graphDrag = nil
        // 高さが変わらずに離したときは、保存した大きさを書き換えない。
        // 狭いウィンドウで最小に収めて表示している高さを、広げたときの値として残さないため。
        if let draggedGraphHeight, draggedGraphHeight != graphDrag.height {
            browser?.gitViewSplit.graphHeight = draggedGraphHeight
        }
        draggedGraphHeight = nil
        needsLayout = true
    }

    // ファイルツリーの幅は差分のページが持ち、ドラッグを離したときに知らせてくる(`treeWidth`)。
    private func applyTreeWidth() {
        diff.callAsyncJavaScript("gitDiff.treeWidth(width)",
                                 arguments: ["width": split.treeWidth.map { Double($0) } ?? NSNull()],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    // 差分の並べ方も全Gitビューで共有する。ツリーの幅と同じく、ウィンドウに載るときとページを読み込んだあとに渡す。
    private func applyDiffLayout() {
        diff.callAsyncJavaScript("gitDiff.layout(value)",
                                 arguments: ["value": (browser?.gitDiffLayout ?? .split).rawValue],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    /// 1列と左右を切り替える。裏のタブのGitビューはウィンドウに戻ったときに合わせる。
    func toggleDiffLayout() {
        guard let browser else { return }
        // 画像を差分か切り替えの1枚で見せている間は、並べ方が効かない。見えない共有の値を変えない。
        if canChooseImageMode, browser.gitImageMode != .pair { return }
        browser.gitDiffLayout = browser.gitDiffLayout.toggled
        applyDiffLayout()
    }

    // 画像の見せ方も並べ方と同じく全Gitビューで共有し、同じ時点で渡す。
    private func applyImageMode() {
        diff.callAsyncJavaScript("gitDiff.imageMode(value)",
                                 arguments: ["value": (browser?.gitImageMode ?? .pair).rawValue],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    /// 今のファイルで画像の見せ方を選べるか。新旧が両方とも在り、表示の上限の内にある画像のときだけ。
    var canChooseImageMode: Bool {
        treeRevision != nil && !diff.isHidden && state.imagePair?.comparable(limit: reader.imageBytes) == true
    }

    /// 画像の見せ方を変える。`mode` が無ければ次の見せ方へ巡る。選べないファイルでは何もせず false を返す。
    @discardableResult
    func setImageMode(_ mode: GitImageMode? = nil) -> Bool {
        guard let browser, canChooseImageMode else { return false }
        let value = mode ?? browser.gitImageMode.next
        if browser.gitImageMode != value { browser.gitImageMode = value }
        applyImageMode()
        return true
    }

    /// 交互に切り替えで、変更前と変更後を入れ替える。どちらを見せているかは差分のページが持つ。
    func flipImage() {
        guard canChooseImageMode, browser?.gitImageMode == .flip else { return }
        diff.callAsyncJavaScript("gitDiff.flip()", arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
    }

    /// 次・前の変更のかたまりへ移る。どこに居るかは差分のページが持つ。
    func moveHunk(by step: Int) {
        guard treeRevision != nil, !diff.isHidden else { return }
        diff.callAsyncJavaScript("gitDiff.hunk(step)", arguments: ["step": step], in: nil,
                                 in: .defaultClient, completionHandler: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.preview.setFill()
        // macOSではdirtyRectがビューの外まで届くことがある。隣のステータス行に重ねない。
        dirtyRect.intersection(bounds).fill()
        PaneStyle.list.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: graphGap.maxY).fill()
        PaneStyle.tabDivider.setFill()
        for y in [graphGap.minY, graphGap.maxY - 1] {
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
        }
    }

    func stop() {
        loadingArt.dismiss()
        stopDiff()
        readingGraph = false
        submittedRevision = nil
        displayedRevision = nil
        pendingGraphLoad = nil
        loading?.cancel()
        drawing?.cancel()
        loading = nil
        drawing = nil
    }

    func waitForFileList() async {
        guard isReadingFileList else { return }
        await withCheckedContinuation { fileListWaiters.append($0) }
    }

    private func resumeFileListWaiters() {
        guard !isReadingFileList, !fileListWaiters.isEmpty else { return }
        for waiter in fileListWaiters { waiter.resume() }
        fileListWaiters.removeAll()
    }

    var resetTarget: String? {
        guard state.rangeAnchor == nil, case .commit(let hash) = state.selection,
              state.filterHits?.contains(hash) != false else { return nil }
        return hash
    }

    var afterReset: (head: String, preferChanges: Bool)?

    func reload(automatically: Bool = false) {
        loading?.cancel()
        readingGraph = true
        revision += 1
        if !automatically { statusMessage = Self.loadingMessage }
        // 一度も描いていない間の、利用者の読み込みでだけ雀を出す。描いたあとの読み直しでは前のグラフを残す。
        // 自動更新では新しく出さない(初回に失敗したあとアプリへ戻っただけで出さない)。出している雀はそのまま残す。
        if !drewGraph, !automatically { loadingArt.show() }
        authors.start()
        loading = Task { [weak self, reader, web, authors, request = revision] in
            defer {
                if !Task.isCancelled {
                    self?.readingGraph = false
                    self?.loading = nil
                }
            }
            do {
                var read = try await reader.graph(limit: 2_000)
                guard !Task.isCancelled, self?.revision == request else { return }
                // 作者の画像の番号は設定から付ける。画像が読めたかはページへ別に知らせ、グラフには入れない。
                read.assignFaces(authors.faces)
                let graph = read
                // ほかのworktreeの読み手を、行を出す前に用意する。開けなかったworktreeの差分は理由を出す。
                // 読み込みのたびに開き直し、同じパスが別のリポジトリに替わっていないかを照合し直す。
                var readers: [String: GitViewReader] = [:]
                for tree in graph.worktrees where !tree.current && tree.dirtyCount != 0 {
                    readers[tree.root] = await reader.opening(worktree: tree.root, expected: tree.identity)
                }
                guard !Task.isCancelled, let self, revision == request else { return }
                // 直前の描画が完了していれば、同じ履歴の再送とスクロール位置の変更を避ける。
                if automatically, afterReset == nil, displayedRevision != nil, self.graph == graph {
                    // 行は同じなので、読み手だけを替えてから読み直す。
                    worktreeReaders = readers
                    // 同じ件数でも作業ツリーのパスと本文は変わりうる。
                    if state.selection?.isWorkingTree == true || diffLoading == nil { readFiles(refresh: true) }
                    if !statusMessage.isEmpty { statusMessage = "" }
                    graphDisplayed?()
                    return
                }
                let data = try await FileIO.run { Result { try JSONEncoder().encode(graph) } }.get()
                try Task.checkCancellation()
                try await web.prepareIfNeeded()
                guard !Task.isCancelled, request == revision else { return }
                // 旧グラフの行番号を新しいグラフへ送らない。
                drawing?.cancel()
                displayedRevision = nil
                let previous = state.revision
                let pin = state.pin
                // 読み手は選択と同時に替える。間に await を挟むと、古い選択を新しい読み手で読みうる。
                worktreeReaders = readers
                state.reload(graph, keepingFiles: automatically && treeRevision != nil)
                if let reset = afterReset {
                    afterReset = nil
                    if reset.head == graph.head {
                        let row: GitViewSelection = reset.preferChanges && state.rows.contains(.uncommitted)
                            ? .uncommitted : .commit(reset.head)
                        if !state.visibleRows.contains(row) { state.setFilter("") }
                        state.select(row)
                    }
                }
                // 固定を外したら番号を進める。前の番号の固定つきの知らせが後から届いても、ページは戻さない。
                if state.pin != pin { viewSequence += 1 }
                let notice = state.selectionNotice
                self.graph = graph
                readFiles(refresh: state.revision == previous)
                readingGraph = false
                submittedRevision = request
                graphReloaded?()
                let query = state.filterQuery
                let selected = state.revision
                drawnFilter = nil
                pendingGraphLoad = request
                do {
                    try await web.runScript("return gitGraph.load(json, name, generation, index, range, hits, view, faces)",
                                            arguments: [
                        "json": String(decoding: data, as: UTF8.self), "name": reader.root.lastPathComponent,
                        "generation": request, "index": index ?? -1, "range": rangeMarks ?? NSNull(),
                        "view": viewArguments, "faces": faceArguments,
                    ].merging(filterArguments) { $1 })
                } catch {
                    // 応答が失敗しても、Webは描けているかもしれない。以後の選択は送り、当たりも送り直させる。
                    // 待つ間に替わった選択と語は、成功したときと同じくここで送る。
                    if pendingGraphLoad == request { pendingGraphLoad = nil }
                    drawnFilter = nil
                    if !Task.isCancelled, request == revision, query != state.filterQuery || selected != state.revision {
                        drawGraph()
                    }
                    throw error
                }
                if pendingGraphLoad == request { pendingGraphLoad = nil }
                guard !Task.isCancelled else { return }
                displayedRevision = request
                drawnFilter = query
                web.isHidden = false
                drewGraph = true
                layoutRefsField()
                loadingArt.dismiss()
                // 選んでいたworktreeの行が消えて選択を移したときは、その理由を残す(parliamentと同じ)。
                statusMessage = notice ?? ""
                graphDisplayed?()
                // 描いている間は選択と語を送らずに待たせている。どちらかが替わっていたら、今の値で描き直す。
                if query != state.filterQuery || selected != state.revision { drawGraph() }
            } catch {
                guard !Task.isCancelled else { return }
                self?.fetchTrigger = nil
                self?.loadingArt.dismiss()
                self?.statusMessage = (error as? GitViewError)?.status ?? "コミットグラフを表示できません"
            }
        }
    }

    func clearError() {
        if loading == nil, !statusMessage.isEmpty { statusMessage = "" }
    }

    func move(by offset: Int, repeating: Bool = false) {
        let previous = state.revision
        state.moveRow(by: offset)
        if previous != state.revision { drawSelection(repeating: repeating) }
    }

    /// v。範囲の起点を置くか外す。未コミット変更の行と取得上限の外のHEADでは置かず false を返す。
    func toggleRange() -> Bool {
        let previous = state.revision
        guard state.toggleRange() else { return false }
        if previous != state.revision { drawSelection() }
        return true
    }

    /// `F` の欄の語が替わった。照合はCoreで行い、当たりをWebへ送って描き直させる。選んだ行と差分はそのまま。
    func setFilter(_ query: String) {
        guard query != state.filterQuery else { return }
        state.setFilter(query)
        refreshTreeControls()
        statusChanged?()
        drawGraph()
    }

    /// 欄のEnter。当たった先頭の行か、hashの形の語ならそのコミットを選ぶ。
    func submitFilter() -> GitViewState.FilterSubmit {
        // 最初のグラフが届く前は照らすコミットが無い。hashを「ありません」と断らない。
        guard graph != nil else { return .none }
        let previous = state.revision
        let query = state.filterQuery
        let result = state.submitFilter()
        refreshTreeControls()
        // hashで開くと語を消す。選んだ行を、絞り込みを解いたグラフの中に出す(drawGraph が語の変化も送る)。
        // 既に選んでいた行でも、スクロールで外れていれば見える位置へ出す(parliamentの reveal)。
        if previous != state.revision {
            drawSelection()
        } else if state.filterQuery != query || result == .selected {
            drawGraph()
        }
        return result
    }

    /// b。ブランチとタグの一覧を出し入れする。幅が足りず一覧を出せないときは何もせず false を返す。
    func toggleRefs() -> Bool {
        guard refsAvailable else { return false }
        refsHidden.toggle()
        layoutRefsField()
        sendView()
        return true
    }

    /// P。一覧を隠していても、幅が足りず出せないときも使える。
    /// 一覧のボタンが出ない状態のうち、グラフで分かるものはダイアログを出さずに断る。
    func requestPush() {
        // 取得を終えても、描き終えるまでは前のグラフが見えている。
        guard let graph, loading == nil else {
            statusMessage = "グラフの更新後にもう一度pushしてください"
            return
        }
        func ref(_ name: String?) -> GitCommitGraph.Ref? {
            name.flatMap { name in graph.refs.first { $0.ref.utf8.elementsEqual(name.utf8) } }
        }
        let branch = ref(graph.branch)
        // 追跡先の設定が残っていても、追跡ブランチは消えていることがある。
        if ref(branch?.upstream) == nil {
            statusMessage = "今のブランチに追跡先がないためpushできません"
        } else if branch?.ahead == 0 {
            statusMessage = "pushするコミットがありません"
        } else {
            syncRequested?(.push, graph, nil)
        }
    }

    /// B。一覧かグラフのラベルで固定したブランチへ切り替える。一覧を隠していても使える。
    func requestSwitch() {
        keys.rejectedConfirmation = .enter
        guard let graph, loading == nil else {
            statusMessage = "グラフの更新後にもう一度Shift+Bを入力してください"
            return
        }
        guard case .branch(let ref) = state.pin, !ref.hasPrefix("refs/tags/") else {
            statusMessage = "切り替えるブランチを、一覧かグラフのラベルのクリックで選んでください"
            return
        }
        switchRequested?(ref, graph, nil)
    }

    /// C。直前のコミットを修正する作業ツリーと、グラフで見えている直前のコミット。
    /// 変更の無い作業ツリーには未コミット変更の行が無いので、このGitビューのHEADの行からも始められる。
    /// `shown` は一覧に出しているステージ。読み直したものと照らし、見ていない変更を取り込まない。
    /// HEADの行では一覧に出していないので nil。欄に並べるファイルで確かめる。
    func amendTarget() throws -> (reader: GitViewReader, head: String?, shown: GitStaging?) {
        guard let graph, loading == nil else {
            throw GitViewError.failed("グラフの更新後にもう一度Shift+Cを入力してください")
        }
        guard let row = state.selection, state.visibleRows.contains(row) else {
            throw GitViewError.failed("直前のコミットの行を選んでください")
        }
        switch row {
        case .uncommitted, .worktree:
            guard let reader = reader(for: row) else { throw GitViewError.noWorktree }
            guard treeRevision != nil, !isReadingFileList, let staging, reader.sameWorktree(as: staging.reader),
                  staging.repository == graph.syncRepository else {
                throw GitViewError.failed("一覧の更新後にもう一度Shift+Cを入力してください")
            }
            return (reader, graph.worktrees.first { $0.selection == row }?.head, staging)
        case .commit(let hash) where hash == graph.head: return (reader, hash, nil)
        case .commit, .range: throw GitViewError.failed("修正できるのは直前のコミットだけです")
        }
    }

    /// 一覧の絞り込み欄の語が替わった。照合はページが行う(parliamentの `filterGraphRefs`)。
    func setRefsFilter(_ query: String) {
        guard query != refsQuery else { return }
        refsQuery = query
        sendView()
    }

    // 最初のグラフを送る前は、ページにまだ描く先が無い。次の読み込みが今の値を一緒に送る。
    private func sendView() {
        viewSequence += 1
        guard submittedRevision != nil else { return }
        // 呼び出しは送った順にページへ届く。番号は、送り直しの順が入れ替わったときの備え。
        Task { [web, arguments = viewArguments] in
            try? await web.runScript("return gitGraph.view(view)", arguments: ["view": arguments])
        }
    }

    enum RefsFirst: Equatable { case row(hash: String, ref: String), none, failed }

    /// 一覧の絞り込み欄のEnter。一覧の今のタブの先頭の行のコミットとrefを聞く。parliamentの「先頭の行を押す」と同じ行。
    /// 選ぶのは呼び手で、待つ間に欄を閉じていないかを確かめてから `selectCommit` を呼ぶ。
    /// 待つ間にグラフを読み直したり語を替えたりしたら nil で、何もしない。ページに描いた世代と語の番号とも照らす。
    func firstRef() async -> RefsFirst? {
        let query = refsQuery
        // 読み込みの途中は、ページの一覧が取得中のグラフとそろっていない。読み込みを待ってから聞く。
        // 待つ間に次の読み込みへ替わったら、それも待つ。待つ間に語を替えていたら聞かない。
        // 読み込みが固定を外すと番号は進むので、番号ではなく語で比べ、ページへ聞く番号は待ったあとに取る。
        while let task = loading {
            await task.value
            guard refsQuery == query else { return nil }
        }
        let sequence = viewSequence
        // 最初のグラフを描けていなければ、見えていない一覧から選ばせない。
        guard let generation = submittedRevision, pendingGraphLoad == nil, !web.isHidden else { return .failed }
        let answer: String?
        do {
            answer = try await web.runScriptString("return gitGraph.firstRef(generation, sequence)",
                                                   arguments: ["generation": generation, "sequence": sequence])
        } catch {
            guard submittedRevision == generation, viewSequence == sequence else { return nil }
            return .failed
        }
        guard submittedRevision == generation, viewSequence == sequence, let answer else { return nil }
        if answer.isEmpty { return RefsFirst.none }
        // 「hash ref」。refに空白は入らない(Gitの名前の規則)。
        let parts = answer.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return .failed }
        return .row(hash: parts[0], ref: parts[1])
    }

    /// 一覧の行・ラベル・丸のクリックと絞り込み欄のEnter。そのコミットの行を選んで見える位置へ出す。
    /// `pin` があれば、同じものを固定していれば外し、ほかなら付け替える(parliamentと同じ)。
    /// 範囲の起点は外す。読み込んだコミットに無ければ何もせず false。
    func selectCommit(_ hash: String, pin: GitGraphPin? = nil) -> Bool {
        guard state.rows.contains(.commit(hash)) else { return false }
        // 前に断った「読み込んだコミットの外」を、選べた行で消す。選択が同じときは drawSelection を通らない。
        if statusMessage == Self.outsideMessage { statusMessage = "" }
        if let pin, state.togglePin(pin) { sendView() }
        let previous = state.revision
        state.select(.commit(hash))
        if previous != state.revision {
            drawSelection()
        } else {
            drawGraph()
        }
        return true
    }

    /// Esc。範囲の起点があれば外し、動かした端の1件の選択にする。無ければ固定を外す。
    func cancelRange() {
        if state.outline == .shown {
            diff.callAsyncJavaScript("gitDiff.clearHeadingMatches(doc)", arguments: ["doc": state.document],
                                     in: nil, in: .defaultClient, completionHandler: nil)
        } else {
            highlightTree("")
        }
        let previous = state.revision
        if state.cancelRange() {
            if previous != state.revision { drawSelection() }
        } else if state.releasePin() {
            sendView()
        }
    }

    /// ページへ渡す作者の画像。設定に作者が1件も無ければ列を出さない。読めた画像の番号とURLだけを載せる。
    private var faceArguments: [String: Any] {
        ["enabled": !authors.faces.isEmpty, "urls": authors.urls]
    }

    /// 作者の設定が替わった。各コミットの画像の番号を付け直すため、描いたことのあるグラフを読み直す。
    /// 列を出すかは番号と別に先に送る。当たる作者がいないと番号が前と同じで、自動更新はグラフを送り直さない。
    func authorFacesConfigured() {
        guard graph != nil || loading != nil else { return }
        authorImagesChanged()
        reload(automatically: true)
    }

    /// 作者の画像が読めたか、読み直して替わった。行は描き直さず、作者の列だけを差し替える。
    /// 送るのは描いたページだけ。まだ描いていなければ、次の `gitGraph.load` が今の画像を持っていく。
    /// 送り損ねても、ページは頭文字を出したままで、次の読み込みでそろう。
    func authorImagesChanged() {
        guard displayedRevision != nil || pendingGraphLoad != nil else { return }
        web.callAsyncJavaScript("gitGraph.faces(value)", arguments: ["value": faceArguments],
                                in: nil, in: .defaultClient, completionHandler: nil)
    }

    private func drawSelection(repeating: Bool = false) {
        guard index != nil else { return }
        readFiles(repeating: repeating)
        clearError()
        statusChanged?()
        drawGraph()
    }

    // グラフの選択を描く。絞り込みの語がWebへ描いたものと違えば、当たりも一緒に送る。
    // 長押しのたびに履歴や当たりを送り直さない。描画待ちの間もCoreは次の打鍵を受け取る。
    // 取り消した描画は送れたか分からないので、語は描き終えたときだけ控え、次の描画で送り直す。
    // グラフの読み込みの応答を待つ間は送らない。読み込みより後に届いた古い当たりが残るため。読み込みの完了が今の値で描き直す。
    // 最初のグラフを送る前は、ページにまだ描く先が無い。
    private func drawGraph() {
        drawing?.cancel()
        guard submittedRevision != nil, pendingGraphLoad == nil else { return }
        let query = state.filterQuery
        let filter = drawnFilter == query ? nil : filterArguments
        // 取り消しでは送ったスクリプトを止められない。送る前に控えを捨て、描き終えたときだけ語を控える。
        // 途中で語を元に戻しても、次の描画が今の語の当たりを送り直す。
        if filter != nil { drawnFilter = nil }
        drawing = Task { [weak self, web, index, range = rangeMarks] in
            guard !Task.isCancelled else { return }
            var arguments: [String: Any] = ["index": index ?? -1, "range": range ?? NSNull()]
            do {
                if let filter {
                    arguments.merge(filter) { $1 }
                    try await web.runScript("return gitGraph.filter(hits, index, range)", arguments: arguments)
                    guard !Task.isCancelled else { return }
                    self?.drawnFilter = query
                } else {
                    try await web.runScript("return gitGraph.select(index, range)", arguments: arguments)
                }
            } catch {
                if !Task.isCancelled { self?.statusMessage = "コミットの選択を表示できません" }
            }
        }
    }

    private func stopDiff() {
        diffLoading?.cancel()
        diffLoading = nil
        // 画像の読み込みも取り消す。WebKitが要求を取り消しても、読み込み役が始めた読み込みと待ちは残るため。
        // 世代が進むので、表示し直すときは画像の基準を送り直す。
        images.stop()
        shownImages = nil
        readingFiles = false
        fileDrawing?.cancel()
        treeRevision = nil
        diff.isHidden = true
    }

    private func invalidateTree() {
        fileDrawing?.cancel()
        // 長押しの間、最初の1回だけ旧ツリーを操作不能にする。グラフは応答を待たない。
        guard treeRevision != nil else { return }
        treeRevision = nil
        diff.alphaValue = 0.5
        diff.callAsyncJavaScript("gitDiff.pending(revision)", arguments: ["revision": state.revision],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    private func readFiles(repeating: Bool = false, refresh: Bool = false, stagedSide: Bool? = nil) {
        let preferred = (stagedSide ?? state.file?.stagedSide) == true ? state.file : nil
        diffLoading?.cancel()
        readingFiles = true
        if !refresh { invalidateTree() }
        let request = state.revision
        // ほかのworktreeは、そのworktreeの読み手で読む。開けなかったworktreeを、このGitビューの作業ツリーで読まない。
        let reader = state.selection.map(reader(for:)) ?? reader
        diffLoading = Task { [weak self, reader, diff, selection = state.selection] in
            do {
                let files: [GitDiffFile]
                var base: GitDiffBase?
                var snapshot: GitStaging?
                var message = "変更のあるファイルはありません"
                do {
                    if let selection {
                        guard let reader else { throw GitViewError.noWorktree }
                        if selection.isWorkingTree {
                            let changes = try await reader.staging(repeating: repeating)
                            files = await FileIO.run { changes.files(preferStaged: preferred) }
                            snapshot = changes
                            base = files.first.map(changes.base(for:))
                        } else {
                            let listing = try await reader.listing(for: selection, repeating: repeating)
                            files = listing.files
                            base = listing.base
                        }
                    } else {
                        files = []
                    }
                } catch {
                    try Task.checkCancellation()
                    files = []
                    message = (error as? GitViewError)?.status ?? "ファイルの一覧を取得できません"
                }
                guard let self, !Task.isCancelled, state.revision == request else { return }
                staging = snapshot
                if refresh, treeRevision != nil, state.files == files, let file = state.file, let base {
                    readingFiles = false
                    // 本文が同じときは WebKit を呼ばず、展開した行とスクロール位置も残す。
                    // 本文が替われば文書が進み、画像はこの一覧の比較元から、新しい文書の番号で読み直される。
                    listingBase = snapshot?.base(for: file) ?? base
                    let drew = try await readContent(file, request: request, previous: state.content)
                    guard !drew, !Task.isCancelled, state.revision == request else { return }
                    // 一覧と本文が同じでも、比較元か作業ツリーの画像が替わっていれば画像だけを読み直す。
                    await advanceImageGenerations(request: request)
                    // Webへ反映済みの基準と比べて送る。前の自動更新が世代を進めたあとで取り消されていても、ここで追いつく。
                    updateShownImages(file, request: request)
                    return
                }
                listingBase = base
                state.setFiles(files, for: request)
                invalidateTree()
                readingFiles = false
                let current = state.revision
                let json = try await FileIO.run { Result { try JSONEncoder().encode(files) } }.get()
                try Task.checkCancellation()
                try await diff.prepareIfNeeded()
                // 読み込み直したページへも、共有のツリーの幅と並べ方を渡す。WebKitは順に実行するので、ツリーより先に効く。
                applyTreeWidth()
                applyDiffLayout()
                applyImageMode()
                guard !Task.isCancelled, state.revision == current else { return }
                let tree = String(decoding: json, as: UTF8.self)
                if let file = state.file {
                    try await readContent(file, request: current, tree: tree)
                } else {
                    try await show(["message": message], request: current, tree: tree)
                }
            } catch {
                if !Task.isCancelled { self?.diffFailed() }
            }
        }
    }

    private func diffFailed() {
        stopDiff()
        statusMessage = "差分を表示できません。rで読み直せます"
    }

    private struct TreeSearch {
        var origin: GitViewState.SearchOrigin?
        var headingDocument: Int?
        var query = ""
        var direction: SearchDirection = .forward
        var finished = false
    }
    private var treeSearch: TreeSearch?
    private typealias Search = (query: String, direction: SearchDirection)
    private var lastFileSearch: Search?
    private var lastHeadingSearch: Search?
    private var lastSearch: Search? { state.outline == .shown ? lastHeadingSearch : lastFileSearch }
    var noSearchMatch: String { state.outline == .shown ? "一致する見出しがありません" : "一致するファイルがありません" }
    private var highlightedQuery = ""

    private func highlightTree(_ query: String, refreshing: Bool = false) {
        guard query != highlightedQuery || refreshing else { return }
        highlightedQuery = query
        guard let treeRevision else { return }
        diff.callAsyncJavaScript("gitDiff.highlightTree(generation, matches)", arguments: [
            "generation": treeRevision, "matches": state.treeMatches(query),
        ], in: nil, in: .defaultClient, completionHandler: nil)
    }

    func beginTreeSearch() {
        if state.outline == .shown {
            treeSearch = TreeSearch(headingDocument: state.document)
            diff.callAsyncJavaScript("gitDiff.beginHeadingSearch(doc)", arguments: ["doc": state.document],
                                     in: nil, in: .defaultClient, completionHandler: nil)
        } else {
            treeSearch = TreeSearch(origin: treeRevision == nil ? nil : state.searchOrigin())
        }
    }

    func searchTree(_ query: String, direction: SearchDirection, commit: Bool) -> Bool {
        guard let search = treeSearch else { return true }
        let previous = search.headingDocument == nil ? lastFileSearch : lastHeadingSearch
        let term = commit && query.isEmpty ? previous?.query ?? "" : query
        if commit, !term.isEmpty {
            if treeSearch?.headingDocument != nil { lastHeadingSearch = (term, direction) }
            else { lastFileSearch = (term, direction) }
        }
        treeSearch?.query = term
        treeSearch?.direction = direction
        treeSearch?.finished = commit
        return applyTreeSearch()
    }

    func cancelTreeSearch() {
        guard treeSearch?.finished == false else { return }
        treeSearch?.query = ""
        treeSearch?.finished = true
        _ = applyTreeSearch()
    }

    // 確定後、一覧を待つ間に次の操作があれば、遅れて届く結果で選択を動かさない。
    func discardPendingSearch() {
        if treeSearch?.finished == true { treeSearch = nil }
    }

    func repeatTreeSearch(reverse: Bool, repeating: Bool) -> Bool {
        guard let lastSearch else { return true }
        let forward = (lastSearch.direction == .forward) != reverse
        beginTreeSearch()
        treeSearch?.direction = forward ? .forward : .backward
        treeSearch?.query = lastSearch.query
        treeSearch?.finished = true
        return applyTreeSearch(repeating: repeating)
    }

    // 読み込み中は一致の有無を決めず、新しいツリーを描いた時点で最後の入力を適用する。
    private func applyTreeSearch(repeating: Bool = false) -> Bool {
        guard let search = treeSearch else { return true }
        if let document = search.headingDocument {
            defer { discardPendingSearch() }
            guard document == state.document, state.outline == .shown else { return true }
            let matches = state.headingMatches(search.query)
            diff.callAsyncJavaScript("gitDiff.searchHeadings(doc, matches, step, finished)", arguments: [
                "doc": document, "matches": matches, "step": search.direction == .forward ? 1 : -1,
                "finished": search.finished,
            ], in: nil, in: .defaultClient, completionHandler: nil)
            return !matches.isEmpty || search.query.isEmpty
        }
        highlightTree(search.query)
        guard treeRevision != nil else { return true }
        defer { discardPendingSearch() }
        guard let origin = search.origin else { return search.query.isEmpty }
        let index = state.matchingFile(search.query, direction: search.direction,
                                       from: origin.folder?.firstFile ?? origin.file, inFolder: origin.folder != nil)
        selectSearchResult(index ?? origin.file, folder: index == nil ? origin.folder : nil, repeating: repeating)
        return index != nil || search.query.isEmpty
    }

    private func selectSearchResult(_ index: Int, folder: GitViewState.Folder? = nil, repeating: Bool = false) {
        let previous = state.revision
        state.selectFile(at: index)
        if let folder { state.selectFolder(firstFile: folder.firstFile, depth: folder.depth) }
        if state.revision != previous { updateFile(repeating: repeating) }
        else { drawFolderSelection() }
    }

    func showOutline(_ show: Bool) {
        guard treeRevision != nil, state.showOutline(show) else { return }
        refreshTreeControls()
        diff.callAsyncJavaScript("gitDiff.showOutline(show, doc)", arguments: ["show": show, "doc": state.document],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    func moveSidebar(_ move: GitSidebarMove, repeating: Bool) {
        guard treeRevision != nil else { return }
        // 初回の select が戻ってビューを表示するより先に、見出しの通知が届くことがある。
        // Tab と同じく今の文書の通知を基準にし、直後の移動もページへ渡す。
        if state.outline == .shown {
            diff.callAsyncJavaScript("gitDiff.heading(move, doc)", arguments: ["move": move.rawValue, "doc": state.document],
                                     in: nil, in: .defaultClient, completionHandler: nil)
            return
        }
        let previous = state.revision
        let fromFolder = state.selectedFolder != nil
        state.moveFile(move)
        if previous != state.revision { updateFile(repeating: repeating) }
        else if fromFolder || state.selectedFolder != nil || move == .first || move == .last { drawFolderSelection() }
    }

    private var folderSelection: Any {
        guard let folder = state.selectedFolder else { return NSNull() }
        return ["first": folder.firstFile, "depth": folder.depth]
    }

    // コピー後の最初の入力だけ、Web側で表示中か描画待ちのハイライトを取り消す。
    private var copyMayBeVisible = false

    func clearCopyHighlight() {
        guard copyMayBeVisible else { return }
        copyMayBeVisible = false
        diff.callAsyncJavaScript("gitDiff.clearCopyHighlight()", arguments: [:],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    func highlightCopy(scale: Double) {
        copyMayBeVisible = true
        diff.callAsyncJavaScript("gitDiff.highlightCopy(revision, folder, milliseconds)", arguments: [
            "revision": state.revision, "folder": folderSelection,
            "milliseconds": CopiedTextHighlight.milliseconds * scale,
        ], in: nil, in: .defaultClient, completionHandler: nil)
    }

    private func drawFolderSelection() {
        guard let treeRevision else { return }
        refreshTreeControls()
        diff.callAsyncJavaScript("gitDiff.selectFolder(generation, folder)", arguments: [
            "generation": treeRevision, "folder": folderSelection,
        ], in: nil, in: .defaultClient, completionHandler: nil)
    }

    private func updateFile(repeating: Bool = false) {
        guard let file = state.file, treeRevision != nil else { return }
        diffLoading?.cancel()
        readingFiles = false
        fileDrawing?.cancel()
        let request = state.revision
        let draw = Task { [weak self] in
            try Task.checkCancellation()
            guard let self, state.revision == request else { return }
            try await drawFile()
        }
        fileDrawing = draw
        diffLoading = Task { [weak self] in
            do {
                try await draw.value
                guard let self, !Task.isCancelled, state.revision == request else { return }
                diff.isHidden = false
                try await readContent(file, request: request, repeating: repeating)
            } catch {
                if !Task.isCancelled { self?.diffFailed() }
            }
        }
    }

    private func drawFile() async throws {
        guard let treeRevision else { return }
        try await diff.runScript("return gitDiff.select(null, generation, index, revision, {}, undefined, folder)", arguments: [
            "generation": treeRevision, "folder": folderSelection,
            "index": state.fileIndex ?? -1, "revision": state.revision,
        ])
    }

    // 差分を描き直したら true。本文が前と同じで描き直さなかったときと、古い要求のときは false。
    @discardableResult
    private func readContent(_ file: GitDiffFile, request: Int, repeating: Bool = false,
                             previous: GitDiffContent? = nil, tree: String? = nil) async throws -> Bool {
        if let staging { listingBase = staging.base(for: file) }
        var content: GitDiffContent
        // 要求の時点の読み手で、本文もSVGの新旧も読む。
        let source = diffReader
        do {
            guard let source else { throw GitViewError.noWorktree }
            content = try await source.content(of: file, explicit: state.explicitlyOpened, repeating: repeating)
        } catch {
            guard !Task.isCancelled, state.revision == request else { return false }
            // 次の自動更新で同じ本文を取得できたときも、エラーのままにしない。
            state.setContent(nil, for: request)
            try await show(["message": (error as? GitViewError)?.status ?? "ファイルを読み取れません"],
                           request: request, tree: tree)
            return true
        }
        guard !Task.isCancelled, state.revision == request else { return false }
        // SVGは本文をソース差分に使い、並置の新旧は別に調べる。失敗したら並べず、ソース差分だけを出す。
        // 本文が同じでも新旧の在るかと大きさが替われば描き直す(大きすぎた画像が上限の内へ縮んだときなど)。
        // 自動更新のたびに調べ直すので、失敗しても次の自動更新で並べ直せる。
        guard let source else { return false }
        let svgFaces = file.isSVG ? try? await source.imageFaces(of: file) : nil
        content = source.svgContent(content, faces: svgFaces)
        guard !Task.isCancelled, state.revision == request,
              content != previous || svgFaces != state.svgFaces else { return false }
        state.setContent(content, svgFaces: svgFaces, for: request)
        var faces = svgFaces
        if case .image(let old, let new) = content { faces = GitImagePair(old: old, new: new) }
        var data: [String: Any]
        var sentImages: [String: String]?
        switch content {
        case .image: data = [:]
        case .binary: data = ["message": "バイナリファイルです"]
        case .tooLarge: data = ["message": "ファイルが大きすぎるため差分を表示できません"]
        case .unreadable: data = ["message": "ファイルを読み取れません"]
        case .deferred:
            let message = file.additions.map {
                "変更が \(($0 + file.deletions).formatted()) 行あるので、本文はまだ表示していません"
            } ?? "変更が5,000行を超えるため、本文はまだ表示していません"
            data = ["message": message, "deferred": true]
        case .text(let old, let new):
            // 改名だけと空ファイルの追加・削除は、その版に無い側と空の本文を同じ中身とみなす(parliamentと同じ)。
            let unchanged = (old ?? "").utf8.elementsEqual((new ?? "").utf8)
                ? file.oldPath == nil ? "中身は変わっていません" : "名前だけが変わりました" : nil
            if let unchanged, !state.fileIsMarkdown {
                data = ["message": unchanged]
            } else {
                // 描画差分は、その版に無い側を空の本文と区別する。空にすると存在しない1行目を描くため。
                // 中身が同じMarkdownでも本文を渡す。描画差分は一言に続けて本文を描き、ソース差分は一言だけにする。
                var text: [String: Any] = [
                    "oldText": old ?? "", "newText": new ?? "", "markdown": state.fileIsMarkdown,
                    "oldMissing": old == nil, "newMissing": new == nil, "slow": content.isSlow(for: file),
                ]
                if let unchanged { text["unchanged"] = unchanged }
                // 開いた区間は本文が替わると空になる。同じ本文を描き直すときに開いたまま描かせる。
                text["expanded"] = state.expandedFolds
                // 開く要求と画像の知らせは、この番号の文書にだけ効かせる。
                text["document"] = state.document
                // 長すぎる行や行数のMarkdownは、描画差分を計算させずに理由だけを出させる。
                if state.fileIsMarkdown, let block = content.markdownRenderBlock { text["renderBlock"] = block.rawValue }
                // 画像の書かれたパスは、それぞれの版のMarkdownのフォルダを基準に解決させる。
                // `/` で始まるパスは、作業ツリーのルートとホームで読み方を見分けさせる(写した元と同じ)。
                if state.fileIsMarkdown {
                    let bases = imageBases(for: file)
                    text["imageBase"] = bases
                    text["repoRoot"] = (diffReader ?? reader).root.path
                    text["homeDir"] = FileManager.default.homeDirectoryForCurrentUser.path
                    sentImages = bases
                }
                data = text
            }
        }
        // 画像は新旧を並べる。中身はページが今の文書の番号と画像の世代のURLで読む。SVGは t でソース差分と切り替える。
        if let faces {
            let bases = imageBases(for: file)
            data["image"] = ["old": imageFace(faces.old), "new": imageFace(faces.new)]
            data["svg"] = file.isSVG
            // ソース差分を出せないSVGは、ソース差分へ切り替えている間も並べる(Coreの fileShowsImage と同じ)。
            data["sourceless"] = state.svgIsSourceless
            data["imageBase"] = bases
            data["document"] = state.document
            sentImages = bases
        }
        let document = state.document
        let applied = try await show(data, request: request, tree: tree)
        if applied, let sentImages, state.document == document, imageBases(for: file) == sentImages {
            shownImages = sentImages
        }
        return true
    }

    // 並置の片側の表示。読まずに分かる断りの理由は、ここで文言にする。
    private func imageFace(_ face: GitImageFace) -> [String: Any] {
        switch face {
        case .absent: ["state": "absent"]
        case .notImage: ["state": "error", "message": "画像ではありません"]
        case .unreadable: ["state": "error", "message": "画像として読めません"]
        case .bytes(let bytes) where bytes > reader.imageBytes:
            ["state": "error", "message": "\(reader.imageBytes >> 20) MB を超えるため表示しません"]
        case .bytes(let bytes): ["state": "ready", "bytes": bytes]
        }
    }

    // Webが本文を受け取ったら true。古い要求として断られたら false。
    @discardableResult
    private func show(_ data: [String: Any], request: Int, tree: String?) async throws -> Bool {
        var data = data
        if let staged = state.file?.stagedSide { data["stagedSide"] = staged }
        let render = state.prefersRendered
        guard let tree else {
            return try await diff.runScriptApplied("return gitDiff.show(revision, data, render)",
                                                   arguments: ["revision": request, "data": data, "render": render])
        }
        // ツリーだけ先に差し替えると本文の取得中に空白が見える。両方を同じ描画で更新する。
        treeRevision = request
        treeControls = nil
        refreshTreeControls()
        if let search = treeSearch {
            treeSearch?.origin = state.searchOrigin(restoring: search.origin)
        }
        let applied = try await diff.runScriptApplied(
            "return gitDiff.select(json, revision, index, revision, data, render, folder, matches)", arguments: [
                "matches": state.treeMatches(highlightedQuery),
                "folder": folderSelection,
                "json": tree, "revision": request, "index": state.fileIndex ?? -1, "data": data, "render": render,
            ])
        // 同じツリー内のファイル移動で取得タスクだけが取り消されても、薄い表示を解除する。
        guard treeRevision == request else { return applied }
        diff.alphaValue = 1
        diff.isHidden = false
        if treeSearch != nil, state.revision == request {
            let matched = applyTreeSearch()
            treeSearchResumed?(matched)
        }
        return applied
    }

    // 本文は取り直さず、表示中の本文の描き方だけを替える。描き方が替わると文書の番号が進み、
    // ソース差分へ移ると画像の読み込みを取り消す。描画差分へ戻ると、新しい番号の基準で画像を読み直させる。
    // 薄い表示の間や本文の取得中は、Web側が要求番号で断り、次の select・show が Core の状態で描く。
    func toggleRendered() {
        guard state.toggleRendered() else { return }
        var arguments: [String: Any] = [
            "render": state.prefersRendered, "revision": state.revision, "document": state.document,
        ]
        let bases = state.file.map(imageBases(for:))
        arguments["bases"] = bases ?? NSNull()
        let document = state.document
        diff.callAsyncJavaScript("return gitDiff.view(render, revision, document, bases)", arguments: arguments,
                                 in: nil, in: .defaultClient) { [weak self] result in
            guard let self, case .success(let applied) = result, applied as? Bool == true, state.document == document else { return }
            shownImages = bases
        }
    }

    func readSelection(_ receive: @escaping @MainActor (String) -> Void) -> Bool {
        guard treeRevision != nil, !diff.isHiddenOrHasHiddenAncestor else { return false }
        diff.callAsyncJavaScript("return gitDiff.selection(doc)", arguments: ["doc": state.document],
                                 in: nil, in: .defaultClient) { result in
            if case .success(let value) = result, let text = value as? String, !text.isEmpty { receive(text) }
        }
        return true
    }

    func scrollDiff(_ pages: Int) {
        guard treeRevision != nil, !diff.isHidden else { return }
        diff.callAsyncJavaScript("gitDiff.scroll(pages)", arguments: ["pages": pages], in: nil,
                                 in: .defaultClient, completionHandler: nil)
    }

    static let retryClickMessage = "一覧の更新後にもう一度クリックしてください"

    private struct TreeClick: Equatable {
        let button: String
        let index: Int?
        let first: Int?
        let depth: Int?
    }
    private var rejectedClick: TreeClick?

    func handleDiffAction(_ value: Any) {
        // ツリーの幅はページの描画の世代によらず受け取る。null はダブルクリックで既定へ戻したとき。
        if let action = value as? [String: Any], let width = action["treeWidth"] {
            let value = GitViewSplit.validated(width as? Double)
            guard value != nil || width is NSNull else { return }
            browser?.gitViewSplit.treeWidth = value
            return
        }
        guard let action = value as? [String: Any] else { return }
        if let button = action["treeAction"] as? String {
            let click = TreeClick(button: button, index: action["index"] as? Int,
                                  first: action["first"] as? Int, depth: action["depth"] as? Int)
            let previous = rejectedClick
            rejectedClick = nil
            // 受け付けた印を2度切り替えると、一部ステージ済みの内容が失われる。
            let detail = action["detail"] as? Int ?? 1
            guard detail <= 1 || (detail == 2 && previous == click) else { return }
            if button != "open", isReadingFileList || treeRevision == nil {
                if detail == 1 { rejectedClick = click }
                pane?.setStatus(Self.retryClickMessage)
                return
            }
        }
        guard let treeRevision, action["version"] as? Int == treeRevision else { return }
        if let button = action["treeAction"] as? String {
            guard acceptsClick, state.outline != .shown, let pane else { return }
            rowClicked?()
            keys = GitViewKeys()
            window?.makeFirstResponder(self)
            switch button {
            case "toggle":
                guard pane.canStageFromTree(.toggle), let index = action["index"] as? Int,
                      state.files.indices.contains(index) else { return }
                clearError()
                defer { statusChanged?() }
                var folder: GitViewState.Folder?
                if let depth = action["depth"] as? Int {
                    guard let target = state.folder(firstFile: index, depth: depth) else { return }
                    folder = target
                }
                pane.startStaging(.toggle, in: self, at: index, folder: folder)
            case "toggleAll", "commit", "discard":
                let operation: GitStaging.Action = button == "toggleAll" ? .toggleAll : button == "commit" ? .commit : .discard
                guard pane.canStageFromTree(operation), treeControls?[button] == true else { return }
                if operation == .discard {
                    guard action["index"] as? Int == state.fileIndex,
                          action["first"] as? Int == state.activeFolder?.firstFile,
                          action["depth"] as? Int == state.activeFolder?.depth else { return }
                }
                performClick(.staging(operation))
            case "open":
                guard let index = action["index"] as? Int, state.files.indices.contains(index) else { return }
                selectTreeFile(index)
                performClick(.open)
            default: break
            }
            return
        }
        // 検索で畳んだ区間を開く要求は、クリックとして扱うと入力欄を閉じてしまう。
        if let document = action["headingClick"] as? Int, document != state.document { return }
        if action["heading"] as? Bool != true {
            rowClicked?()
            keys = GitViewKeys()
            clearError()
            statusChanged?()
        }
        if let side = action["stagedSide"] as? Bool, action["revision"] as? Int == state.revision,
           let current = state.file?.stagedSide, current != side {
            toggleStageSide()
        } else if let show = action["showOutline"] as? Bool, action["document"] as? Int == state.document {
            showOutline(show)
        } else if let first = action["first"] as? Int, let depth = action["depth"] as? Int {
            state.selectFolder(firstFile: first, depth: depth)
            drawFolderSelection()
        } else if let index = action["index"] as? Int, state.files.indices.contains(index) {
            selectTreeFile(index)
        } else if action["explicit"] as? Int == state.revision, state.content == .deferred {
            state.requestDeferredContent()
            updateFile()
        } else if let value = (action["layout"] as? String).flatMap(GitDiffLayout.init(rawValue:)) {
            // バーの「左右・1列」のクリック。今と同じ側のクリックでは何もしない。s と同じ切り替えを使う。
            if browser?.gitDiffLayout != value { toggleDiffLayout() }
        } else if let value = (action["imageMode"] as? String).flatMap(GitImageMode.init(rawValue:)) {
            // バーの「並べる・差分・切り替え」のクリック。i と同じく、選べるファイルでだけ変える。
            setImageMode(value)
        } else if let render = action["render"] as? Bool {
            // バーの「描画・ソース」のクリック。t と同じ切り替えを使う。
            if state.prefersRendered != render { toggleRendered() }
        } else if let key = action["expand"] as? String, let document = action["document"] as? Int {
            // 替わる前の文書へのクリックと、上限を数えた時点より後に別の区間が開いていれば断る。
            // 断ったときも今の開いた区間を返し、Webはそれで描き直すだけにする(次のクリックで数え直させる)。
            _ = state.expandFold(key, document: document, expanded: action["expanded"] as? Int ?? -1)
            guard document == state.document else { return }
            // 要求の番号はWebが目次から飛んだ見出しの保留を、その要求への応答と照らすために返す。
            diff.callAsyncJavaScript("gitDiff.expand(keys, document, request, heading)",
                                     arguments: ["keys": state.expandedFolds, "document": state.document,
                                                 "heading": action["heading"] as? Bool ?? false,
                                                 "request": action["request"] as? Int ?? -1],
                                     in: nil, in: .defaultClient, completionHandler: nil)
        } else if action["refuse"] as? Int == state.document {
            // 描く要素の数の上限(markdown/drawn-elements.ts)。全文はソース差分で読める。
            // 本文が同じ(改名だけなど)ときは、ソース差分も一言だけなので案内しない。
            var unchanged = false
            if case .text(let old, let new) = state.content { unchanged = (old ?? "").utf8.elementsEqual((new ?? "").utf8) }
            statusMessage = unchanged ? "開くと本文が長すぎるため、この区間は開きません"
                : "開くと本文が長すぎるため、この区間は開きません。t でソース差分を表示できます"
        }
    }

    func contextMenu(for hit: [String: Any], in page: WebPreview) -> NSMenu? {
        guard let version = hit["version"] as? Int else { return nil }
        if page === diff {
            guard version == treeRevision, !isReadingFileList else {
                pane?.setStatus("一覧の更新後にもう一度右クリックしてください")
                return nil
            }
            if let document = hit["document"] as? Int {
                guard document == state.document else { return nil }
                rowClicked?()
                keys = GitViewKeys()
                statusChanged?()
                return diffMenu(document: document, selected: hit["selected"] as? Bool == true)
            }
            guard state.outline != .shown, let index = hit["index"] as? Int, state.files.indices.contains(index),
                  let depth = hit["depth"] as? Int else { return nil }
            rowClicked?()
            keys = GitViewKeys()
            if depth == 0 {
                selectTreeFile(index)
            } else {
                guard state.folder(firstFile: index, depth: depth) != nil else { return nil }
                state.selectFolder(firstFile: index, depth: depth)
                drawFolderSelection()
            }
            statusChanged?()
            return treeMenu()
        }
        guard page === web else { return nil }
        guard !readingGraph, version == displayedRevision, version == submittedRevision, let graph else {
            pane?.setStatus("グラフの更新後にもう一度右クリックしてください")
            return nil
        }
        if let ref = hit["ref"] as? String {
            guard let target = (graph.refs + graph.tags).first(where: { $0.ref.utf8.elementsEqual(ref.utf8) }) else { return nil }
            rowClicked?()
            keys = GitViewKeys()
            statusChanged?()
            return refMenu(target, graph: graph)
        }
        guard let index = hit["index"] as? Int, state.rows.indices.contains(index) else { return nil }
        rowClicked?()
        keys = GitViewKeys()
        selectGraphRow(state.rows[index], extend: false)
        return commitMenu()
    }

    private func selectGraphRow(_ row: GitViewSelection, extend: Bool) {
        if statusMessage == Self.outsideMessage { statusMessage = "" }
        let previous = state.revision
        if extend { state.extend(to: row) } else { state.select(row) }
        guard state.revision != previous else { statusChanged?(); return }
        drawSelection()
    }

    private func selectTreeFile(_ index: Int) {
        let previous = state.revision
        state.selectFile(at: index)
        if state.revision != previous { updateFile() }
        else { drawFolderSelection() }
    }

    // WKUserContentControllerはハンドラーを保持する。閉じたタブを残さないよう弱参照で渡す。
    private final class SelectionHandler: NSObject, WKScriptMessageHandler {
        weak var view: GitView?
        init(_ view: GitView) { self.view = view }

        private static func pin(_ value: Any?) -> GitGraphPin? {
            guard let value = value as? [String: Any] else { return nil }
            switch value["kind"] as? String {
            case "branch": return (value["ref"] as? String).map(GitGraphPin.branch)
            case "commit": return (value["hash"] as? String).map(GitGraphPin.commit)
            default: return nil
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let view, message.frameInfo.isMainFrame else { return }
            // エディターや裏のタブでも差分は描き終わる。クリックと区別し、今の文書とツリーの通知だけを受け取る。
            if message.name == "diffAction", let action = message.body as? [String: Any] {
                if let headings = action["headings"] as? [String], let document = action["document"] as? Int {
                    view.state.setHeadings(headings, document: document)
                    return
                }
                if let rows = action["rows"] as? [[Int]] {
                    guard let tree = view.treeRevision, action["version"] as? Int == tree else { return }
                    view.state.setVisibleTreeRows(rows)
                    if !view.highlightedQuery.isEmpty { view.highlightTree(view.highlightedQuery, refreshing: true) }
                    return
                }
            }
            guard view.window != nil, !view.isHidden else { return }
            if message.name == "diffAction" {
                view.handleDiffAction(message.body)
                return
            }
            guard let body = message.body as? [String: Any] else { return }
            // 一覧のタブを替えた。待っている絞り込み欄のEnterの答えは前のタブの先頭なので捨てさせる。
            // 選び直しはしないので、読み直しの最中でグラフの世代が合わなくても受ける。
            if body["refsTab"] as? Bool == true {
                view.refsTabChanged?()
                return
            }
            guard let version = view.submittedRevision, body["version"] as? Int == version else { return }
            if let raw = body["sync"] as? String {
                guard message.webView === view.web, message.name == "selectCommit",
                      version == view.displayedRevision, view.refsAvailable,
                      let action = GitSync.Action(rawValue: raw), let graph = view.graph else { return }
                view.rowClicked?()
                guard !view.readingGraph else {
                    view.statusMessage = "グラフの更新後にもう一度\(raw)してください"
                    return
                }
                view.syncRequested?(action, graph, nil)
                return
            }
            if let ref = body["switchTo"] as? String {
                guard message.webView === view.web, message.name == "selectCommit",
                      version == view.displayedRevision, view.refsAvailable, let graph = view.graph,
                      graph.refs.contains(where: { $0.ref.utf8.elementsEqual(ref.utf8) }) else { return }
                view.rowClicked?()
                guard !view.readingGraph else {
                    view.statusMessage = "グラフの更新後にもう一度切り替えてください"
                    return
                }
                view.switchRequested?(ref, graph, nil)
                return
            }
            // 押したラベル・丸・一覧の行が指すもの。選ぶのと一緒に固定を付け外しする。
            // Shift+クリックは範囲の選択なので、ページは固定の対象を送らない。
            let pin = Self.pin(body["pin"])
            let extend = body["extend"] as? Bool == true
            let row: GitViewSelection
            if let hash = body["hash"] as? String {
                // ブランチとタグの一覧の行。そのコミットの行を選ぶ。読み込んだコミットに無ければ知らせる。
                view.rowClicked?()
                view.keys = GitViewKeys()
                guard view.state.rows.contains(.commit(hash)) else {
                    view.statusMessage = GitView.outsideMessage
                    view.statusChanged?()
                    return
                }
                row = .commit(hash)
            } else {
                guard let index = body["index"] as? Int, view.state.rows.indices.contains(index) else { return }
                view.rowClicked?()
                view.keys = GitViewKeys()
                row = view.state.rows[index]
            }
            if !extend, case .commit(let hash) = row, pin != nil || body["hash"] != nil {
                _ = view.selectCommit(hash, pin: pin)
                view.statusChanged?()
                return
            }
            // Shift+クリックは範囲の端を動かし、Shiftなしは範囲の起点を外して1件を選ぶ。
            view.selectGraphRow(row, extend: extend)
        }
    }
}
