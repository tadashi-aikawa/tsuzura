import AppKit
import TsuzuraCore

@MainActor
final class PaneOperations {
    static let shared = PaneOperations()
    var history = FileUndoHistory()
    var editorHistory = RecentPaths()
    var gitViewHistory = RecentPaths()
    var gitRepositoryParents: [URL] = []
    var openGitViews: [GitViewReader] {
        panes.allObjects.compactMap { $0.gitView?.reader }.sorted { $0.root.path < $1.root.path }
    }

    private var repositoryScan: (parents: [URL], task: Task<GitRepositories, Never>)?
    var loadRepositories: ([String], VisitedFolders, [URL]) async throws -> GitRepositories = {
        try await GitRepositories.load(history: $0, folders: $1, parents: $2)
    }

    func scanRepositories(in folders: VisitedFolders) async -> GitRepositories {
        // 遅いボリュームで読取中のまま gz を開き直しても、FileIO の処理を増やさない。
        // 設定の親フォルダが替わっていたら、前の探索の結果は使わない。
        let parents = gitRepositoryParents
        if let repositoryScan, repositoryScan.parents == parents { return await repositoryScan.task.value }
        let task = Task { [history = gitViewHistory.paths, loadRepositories] in
            (try? await loadRepositories(history, folders, parents)) ?? GitRepositories()
        }
        repositoryScan = (parents, task)
        defer { if repositoryScan?.task == task { repositoryScan = nil } }
        return await task.value
    }
    private let panes = NSHashTable<PaneController>.weakObjects()
    private var activeRepositories: [String: [GitView]] = [:] {
        didSet { for pane in panes.allObjects { pane.gitView?.refreshTreeControls() } }
    }
    func isReserved(_ repo: String) -> Bool { activeRepositories[repo] != nil }
    func canSync(_ repo: String) -> Bool { !isReserved(repo) && autoFetchTasks[repo] == nil }
    private(set) var autoFetchFolders: [URL]?
    private var autoFetchTasks: [String: Task<Void, Never>] = [:]
    private var lastFetchAttempt: [String: ContinuousClock.Instant] = [:]
    private var pendingGraphReload: Set<String> = []
    var fetchClock: () -> ContinuousClock.Instant = { .now }
    var executeAutoFetch: (GitSync) async throws -> GitSync.Outcome = { try await $0.execute() }
    var isAutoFetching: Bool { !autoFetchTasks.isEmpty }
    var blocksHistory: Bool {
        pulling != nil || panes.allObjects.contains { $0.isOperating && $0.gitView == nil }
    }
    /// pull・変更の取り消し・ブランチの切り替えで、作業ツリーのファイルを替えている間のルート。
    private(set) var pulling: URL?
    /// 直前に作業ツリーを替えた操作の名前。断るときの文言に使うので、終わっても残す。
    private(set) var treeOperation = "pull"
    /// 候補の確定中に読んだ本文が、pullをまたいでいないかを確かめる。
    private(set) var pullGeneration: UInt64 = 0

    func reserve(_ repo: String, action: GitSync.Action? = nil, source: GitView? = nil, showActivity: Bool = true) -> Bool {
        // 自動fetch中もローカルのステージ・コミットは受け付ける。通信だけを重ねない。
        guard action == nil ? !isReserved(repo) : canSync(repo) else { return false }
        // ステージ操作も排他するが、同期ボタンの濃さや直前の同期結果は変えない。
        if !showActivity {
            activeRepositories[repo] = []
            return true
        }
        let views = panes.allObjects.compactMap(\.gitView).filter { $0.graph?.syncRepository == repo }
        activeRepositories[repo] = views
        if autoFetchTasks[repo] != nil { return true }
        // 同じリポジトリの別のworktreeに、そのブランチをpullしたような表示を出さない。
        for view in views { view.showSync(view === source ? action?.rawValue : "locked") }
        return true
    }

    func beginPull(_ root: URL, operation: String = "pull") throws {
        try checkTree(root, operation: operation)
        pulling = root
        treeOperation = operation
        pullGeneration += 1
        // 読み込み開始後にpullをまたいだ古い本文をエディターに渡さない。
        for pane in panes.allObjects {
            pane.cancelFileJump()
            if pane.fileEditor == nil { pane.cancelFileRead() }
        }
    }

    /// 作業ツリーのファイルを替えられるか。確認パネルを出す前にも照らす。
    func checkTree(_ root: URL, operation: String) throws {
        guard !blocksHistory, !isReplayingHistory, !panes.allObjects.contains(where: \.savingEditor) else {
            throw GitViewError.failed("ファイル操作中は\(operation)を実行できません")
        }
        for pane in panes.allObjects {
            if let file = pane.fileEditor?.file, FileUndoHistory.overlaps(file.url, tree: root) ||
                FileUndoHistory.overlaps(file.target, tree: root) {
                throw GitViewError.failed("\(operation)の前に、対象の作業ツリーのエディターを閉じてください")
            }
        }
    }

    func finishSync(_ repo: String, pullStarted: Bool, checkout: Bool, refresh: Bool,
                    feedback: String = "", refreshMarks: Bool = false, committedTree: URL? = nil,
                    updatedView: GitView? = nil) {
        let marked = activeRepositories.removeValue(forKey: repo) ?? []
        let fetched = pendingGraphReload.remove(repo) != nil
        if autoFetchTasks[repo] == nil {
            for view in marked { view.showSync(nil, feedback: feedback) }
        }
        if pullStarted, let tree = pulling {
            pulling = nil
            if checkout { history.discardOperations(in: tree) }
        }
        for pane in panes.allObjects {
            if let committedTree, let editor = pane.fileEditor,
               FileUndoHistory.overlaps(editor.file.url, tree: committedTree) ||
               FileUndoHistory.overlaps(editor.file.target, tree: committedTree) {
                editor.reloadGitBase()
            }
            if let view = pane.gitView {
                // 最初のグラフを読んでいる途中か、worktreeの一覧を取れなかったタブは、どのリポジトリかが分からない。
                // 古いrefを読んでいることがあるので読み直す。
                if view.graph?.syncRepository == nil || view.graph?.syncRepository == repo || marked.contains(view) {
                    if fetched || (refresh && view !== updatedView) {
                        pane.reload()
                    } else if view.drewGraph, view.graph?.syncRepository == repo {
                        autoFetchIfNeeded(in: view)
                    }
                }
            } else if checkout {
                pane.reloadAfterOperation(focus: nil, removed: [])
            } else if refreshMarks {
                pane.refreshGitMarks()
            }
        }
    }
    /// ドラッグ中のファイル。`validateDrop` は繰り返し届くので、ペーストボードは最初に一覧へ重ねたときに1回だけ読む。
    @MainActor final class DraggedFiles {
        struct Key: Equatable {
            let session: Int
            let changeCount: Int

            @MainActor init(_ info: NSDraggingInfo) {
                session = info.draggingSequenceNumber
                changeCount = info.draggingPasteboard.changeCount
            }
        }
        let key: Key
        /// TSUZURAの一覧から始めたドラッグか。ペーストボードの参照だけでは決めない。
        let isFromList: Bool
        /// 一覧から始めたドラッグの間に、ペーストボードの内容が替わったか。つかんでいない項目なので、ドラッグが終わるまで受けない。
        fileprivate(set) var isReplaced = false
        let isAccepted: Bool
        let isMovable: Bool
        /// 最初に重ねたときの参照。離すまでに同じパスの別のファイルへ替わっても移さない。
        /// 記録し終えるまではnil。その間に替わったファイルは見分けられないので、移動を受けない。
        private(set) var references: [FileReference]?
        private(set) var capture: Task<Void, Never>?

        init(_ info: NSDraggingInfo, actions: FileActions) {
            key = Key(info)
            isFromList = info.draggingSource is PaneFileTableView
            let files = FileDrop.movableFiles(info.draggingPasteboard)
            isMovable = files != nil
            isAccepted = isMovable || FileDrop.accepts(info.draggingPasteboard)
            guard let files else { return }
            // TSUZURAの一覧からのドラッグは、始めたときに照合した参照を持っている。
            let listed = files.compactMap { if case .listed(let file) = $0 { file } else { nil } }
            if listed.count == files.count {
                references = listed
                return
            }
            capture = Task.detached(priority: .userInitiated) { [weak self] in
                await self?.finish(actions.references(of: files))
            }
        }

        private func finish(_ references: [FileReference]) { self.references = references }
    }
    private var lastDraggedFiles: DraggedFiles?

    /// 別のペインや行へ重ね直しても、同じドラッグの間は取り直さない。
    /// 取り直すのは、ほかのアプリからのドラッグで、ペーストボードの内容が替わったときだけ。
    func draggedFiles(for info: NSDraggingInfo, actions: FileActions) -> DraggedFiles {
        let key = DraggedFiles.Key(info)
        if let lastDraggedFiles, lastDraggedFiles.key == key { return lastDraggedFiles }
        if let lastDraggedFiles, lastDraggedFiles.isFromList, lastDraggedFiles.key.session == key.session {
            lastDraggedFiles.isReplaced = true
            return lastDraggedFiles
        }
        let files = DraggedFiles(info, actions: actions)
        lastDraggedFiles = files
        return files
    }

    /// ドラッグ中に示した入れ先の、最初の記録。
    @MainActor final class DropTarget {
        /// 強調した行。開いているフォルダへ入れるときはnil。
        let folder: FileEntry?
        let url: URL
        /// 同じドラッグで先に示した入れ先。
        private let earlier: [DropTarget]
        private let actions: FileActions
        /// 示したときのフォルダの実体。遅いボリュームで一覧を止めないよう、バックグラウンドで読む。
        private let read: Task<MoveDestination, any Error>
        private var recorded: Result<MoveDestination, any Error>?
        private(set) var capture: Task<Void, Never>?

        init(folder: FileEntry?, url: URL, earlier: [DropTarget], actions: FileActions) {
            self.folder = folder
            self.url = url
            self.earlier = earlier
            self.actions = actions
            let read = Task.detached(priority: .userInitiated) {
                try await actions.moveDestination(at: url, listed: folder?.reference)
            }
            self.read = read
            capture = Task { recorded = await read.result }
        }

        /// 離したあとに、移動する先を返す。先に示した入れ先が別の実体に替わったものなら、エラーを投げる。
        func confirmedDestination() async throws -> MoveDestination {
            let destination = try await read.value
            for first in earlier {
                // 行と開いているフォルダは、同じパスでも別に記録するので、先の記録を待って照らす。
                // 別のパスで示したものは、遅いボリュームで待たされないよう、記録が終わっているものだけを照らす。
                let isSamePath = first.url.path.utf8.elementsEqual(url.path.utf8)
                guard let recorded = await isSamePath ? first.read.result : first.recorded else { continue }
                try await actions.checkUnreplaced(destination, shownBeforeAt: first.url, as: try? recorded.get())
            }
            return destination
        }
    }
    private var dropTargets: (session: Int, shown: [DropTarget]) = (0, [])

    /// 入れ先の、同じドラッグでの最初の記録。別のペインへ移っても、一覧を読み直しても取り直さない。
    func dropTarget(for folder: FileEntry?, in directory: URL, session: Int, actions: FileActions) -> DropTarget {
        if dropTargets.session != session { dropTargets = (session, []) }
        let url = folder?.url ?? directory
        if let target = dropTargets.shown.first(where: {
            ($0.folder == nil) == (folder == nil) && $0.url.path.utf8.elementsEqual(url.path.utf8)
        }) { return target }
        let target = DropTarget(folder: folder, url: url, earlier: dropTargets.shown, actions: actions)
        dropTargets.shown.append(target)
        return target
    }

    /// 重ねたときに始めた記録が終わるまで待つ。テストで使う。
    func finishDragCapture() async { await lastDraggedFiles?.capture?.value }
    // クリップボードを共有する別のペインでのコピーも、先に始めたGitルートの探索より優先する。
    var pathCopyTask: Task<Void, Never>?
    private(set) var copyGeneration: UInt64 = 0
    private(set) var isCopyPending = false
    private weak var reloadingCopySource: PaneController?
    private(set) weak var pasteDestination: PaneController?
    private var pasteDirectory = ""

    func beginCopy() {
        isCopyPending = true
        reloadingCopySource = nil
    }

    func waitsForCopy(in pane: PaneController) -> Bool {
        isCopyPending && (reloadingCopySource == nil || reloadingCopySource === pane)
    }

    func reservePaste(in pane: PaneController) {
        if pasteDestination !== pane { cancelPaste() }
        pasteDestination = pane
        pasteDirectory = pane.directoryPath
        pane.showPasteNotice("コピーを待っています…")
    }

    @discardableResult
    func cancelPaste(in pane: PaneController? = nil) -> Bool {
        guard let destination = pasteDestination, pane == nil || destination === pane else { return false }
        pasteDestination = nil
        destination.showPasteNotice("貼り付けを取りやめました")
        return true
    }

    // 書き込み後、別ペインならコピー元の一覧が届く前に貼り付けられる。
    func beginCopyReload(_ generation: UInt64, in source: PaneController) {
        guard generation == copyGeneration else { return }
        reloadingCopySource = source
        if let destination = pasteDestination, destination !== source {
            finishCopy(generation, written: true)
        }
    }

    func finishCopy(_ generation: UInt64, written: Bool) {
        guard generation == copyGeneration else { return }
        isCopyPending = false
        reloadingCopySource = nil
        guard let destination = pasteDestination else { return }
        guard written, destination.canPasteAfterCopy(in: pasteDirectory) else {
            cancelPaste()
            return
        }
        pasteDestination = nil
        _ = destination.handle(key: KeyStroke("v", modifiers: .command))
    }

    private(set) var isReplayingHistory = false {
        didSet { for pane in panes.allObjects { pane.updateNavigationButtons() } }
    }
    var isOperating: Bool { panes.allObjects.contains(where: \.isOperating) }
    var hasOpenEditor: Bool { panes.allObjects.contains { $0.fileEditor != nil } }

    func cancelPathCopy() {
        cancelPaste()
        // WebKitへの選択範囲の問い合わせはキャンセルできないため、古い応答を識別する。
        copyGeneration &+= 1
        isCopyPending = false
        reloadingCopySource = nil
        pathCopyTask?.cancel()
        pathCopyTask = nil
    }

    func register(_ pane: PaneController) { panes.add(pane) }

    func unregister(_ pane: PaneController) { panes.remove(pane) }

    func configureAutoFetch(_ folders: [URL]) {
        autoFetchFolders = folders
        // 起動時の設定はウィンドウの表示より遅い。先に描けたタブでも初回を取りこぼさない。
        for view in panes.allObjects.compactMap(\.gitView) where view.drewGraph {
            autoFetchIfNeeded(in: view)
        }
    }

    func recordFetchAttempt(_ repo: String) {
        let now = fetchClock()
        lastFetchAttempt = lastFetchAttempt.filter { now - $0.value < .seconds(300) }
        lastFetchAttempt[repo] = now
    }

    func setAutoFetchFailure(_ failed: Bool, repo: String) {
        for view in panes.allObjects.compactMap(\.gitView) where view.graph?.syncRepository == repo {
            view.autoFetchFailed = failed
        }
    }

    func autoFetchIfNeeded(in view: GitView) {
        guard let folders = autoFetchFolders, let trigger = view.fetchTrigger, let graph = view.graph else { return }
        view.fetchTrigger = nil
        guard graph.allowsAutoFetch(reader: view.reader, folders: folders), let repo = graph.syncRepository else { return }
        if autoFetchTasks[repo] != nil {
            view.showSync("locked")
            return
        }
        // push確認中は排他をいったん解放する。ここで通信すると確認後の送信が失敗する。
        guard !panes.allObjects.contains(where: {
            $0.pushPanel?.phase == .confirming && $0.gitView?.graph?.syncRepository == repo
        }) else { return }
        if trigger == .activation, let last = lastFetchAttempt[repo], fetchClock() - last < .seconds(300) { return }
        if activeRepositories[repo] != nil {
            // 別タブの操作が終わったときに、再描画の有無によらず拾い直す。
            view.fetchTrigger = trigger
            return
        }
        recordFetchAttempt(repo)
        for other in panes.allObjects.compactMap(\.gitView) where other.graph?.syncRepository == repo {
            other.showSync(other === view ? "fetch" : "locked")
        }
        // タブが閉じても同じリポジトリの残りのタブへ結果を反映する。ビューは保持しない。
        autoFetchTasks[repo] = Task { [reader = view.reader] in
            var feedback = ""
            var refresh = false
            do {
                let plan = try await GitSync.prepare(.fetch, reader: reader, graph: graph, autoFetchFolders: folders)
                try Task.checkCancellation()
                refresh = true // 複数リモートの一部だけが成功したときも読み直す。
                let outcome = try await executeAutoFetch(plan)
                refresh = outcome.fetchedChanges
                feedback = outcome.feedback
                setAutoFetchFailure(false, repo: repo)
            } catch {
                if !Task.isCancelled { setAutoFetchFailure(true, repo: repo) }
            }
            autoFetchTasks[repo] = nil
            guard !Task.isCancelled else { return }
            // ステージの連続入力中にツリーを置き換えると、残りの入力が破棄される。
            if refresh, activeRepositories[repo] != nil {
                pendingGraphReload.insert(repo)
                refresh = false
            }
            for pane in panes.allObjects {
                guard let git = pane.gitView else { continue }
                let current = git.graph?.syncRepository
                if current == repo {
                    let locked = activeRepositories[repo]?.contains(git) == true
                    git.showSync(locked ? "locked" : nil, feedback: locked ? "" : feedback)
                }
                if refresh && (current == nil || current == repo) { pane.reload() }
            }
        }
    }

    func stopAutoFetch() async {
        autoFetchFolders = []
        let tasks = Array(autoFetchTasks.values)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    func refreshCutRows() {
        for pane in panes.allObjects { pane.refreshCutRows() }
    }

    func reloadPeers(of initiator: PaneController, in folders: [URL]) {
        let paths = Set(folders.map { Data($0.path.utf8) })
        var others: [PaneController] = []
        for pane in panes.allObjects where pane !== initiator {
            // グラフは下位フォルダの変更も含む。別名のパスからの操作もあるため、全タブで読み直す。
            if pane.gitView != nil {
                pane.reload()
            } else if !reload(pane, ifShowing: paths) {
                others.append(pane)
            }
        }
        guard !others.isEmpty else { return }
        // リンクとその先は、どちらのパスで操作しても両方を読み直す。遅いボリュームで止まらないよう、バックグラウンドで照らす。
        let shown = others.flatMap { [$0.directoryPath] + [$0.previewEntry].compactMap { $0?.isDirectory == true ? $0?.path : nil } }
        Task {
            let aliases = await FileIO.run {
                func resolved(_ path: String) -> Data { Data(URL(filePath: path).resolvingSymlinksInPath().path.utf8) }
                let changed = Set(folders.map { resolved($0.path) })
                return Set(shown.filter { changed.contains(resolved($0)) }.map { Data($0.utf8) })
            }
            for pane in others where panes.contains(pane) && pane.gitView == nil { reload(pane, ifShowing: aliases) }
        }
    }

    @discardableResult
    private func reload(_ pane: PaneController, ifShowing paths: Set<Data>) -> Bool {
        if paths.contains(Data(pane.directoryPath.utf8)) {
            pane.reloadAfterOperation(focus: nil, removed: [])
        } else if let entry = pane.previewEntry, entry.isDirectory, paths.contains(Data(entry.path.utf8)) {
            pane.refreshFolderPreview()
        } else {
            return false
        }
        return true
    }

    func beginHistory(_ direction: FileHistoryDirection) -> [FileUndoItem]? {
        guard !blocksHistory, let items = history.takeLast(direction) else { return nil }
        isReplayingHistory = true
        return items
    }

    func finishHistory(_ direction: FileHistoryDirection, startedIn initiator: PaneController, result: FileUndoResult) {
        history.recordInverse(of: direction, result)
        isReplayingHistory = false
        reloadPeers(of: initiator, in: result.changedFolders)
    }
}
