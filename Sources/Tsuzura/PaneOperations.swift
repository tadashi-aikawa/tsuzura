import AppKit
import TsuzuraCore

@MainActor
final class PaneOperations {
    static let shared = PaneOperations()
    var history = FileUndoHistory()
    var editorHistory = EditorFileHistory()
    private let panes = NSHashTable<PaneController>.weakObjects()
    private var activeRepositories: [String: [GitView]] = [:]
    var blocksHistory: Bool {
        pulling != nil || panes.allObjects.contains { $0.isOperating && $0.gitView == nil }
    }
    private(set) var pulling: URL?
    /// 候補の確定中に読んだ本文が、pullをまたいでいないかを確かめる。
    private(set) var pullGeneration: UInt64 = 0

    func reserve(_ repo: String, action: GitSync.Action? = nil, source: GitView? = nil, showActivity: Bool = true) -> Bool {
        guard activeRepositories[repo] == nil else { return false }
        // ステージ操作も排他するが、同期ボタンの濃さや直前の同期結果は変えない。
        if !showActivity {
            activeRepositories[repo] = []
            return true
        }
        let views = panes.allObjects.compactMap(\.gitView).filter { $0.graph?.syncRepository == repo }
        activeRepositories[repo] = views
        // 同じリポジトリの別のworktreeに、そのブランチをpullしたような表示を出さない。
        for view in views { view.showSync(view === source ? action?.rawValue : "locked") }
        return true
    }

    func beginPull(_ root: URL, operation: String = "pull") throws {
        guard !blocksHistory, !isReplayingHistory, !panes.allObjects.contains(where: \.savingEditor) else {
            throw GitViewError.failed("ファイル操作中は\(operation)を実行できません")
        }
        for pane in panes.allObjects {
            if let file = pane.fileEditor?.file, FileUndoHistory.overlaps(file.url, tree: root) ||
                FileUndoHistory.overlaps(file.target, tree: root) {
                throw GitViewError.failed("\(operation)の前に、対象の作業ツリーのエディターを閉じてください")
            }
        }
        pulling = root
        pullGeneration += 1
        // 読み込み開始後にpullをまたいだ古い本文をエディターに渡さない。
        for pane in panes.allObjects {
            pane.cancelFileJump()
            if pane.fileEditor == nil { pane.fileRead?.cancel() }
        }
    }

    func finishSync(_ repo: String, pullStarted: Bool, checkout: Bool, refresh: Bool,
                    feedback: String = "", refreshMarks: Bool = false, committedTree: URL? = nil,
                    updatedView: GitView? = nil) {
        let marked = activeRepositories.removeValue(forKey: repo) ?? []
        for view in marked { view.showSync(nil, feedback: feedback) }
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
                    if refresh && view !== updatedView { pane.reload() }
                }
            } else if checkout {
                pane.reloadAfterOperation(focus: nil, removed: [])
            } else if refreshMarks {
                pane.refreshGitMarks()
            }
        }
    }
    // クリップボードを共有する別のペインでのコピーも、先に始めたGitルートの探索より優先する。
    var pathCopyTask: Task<Void, Never>?
    private(set) var copyGeneration: UInt64 = 0
    private(set) var isReplayingHistory = false
    var isOperating: Bool { panes.allObjects.contains(where: \.isOperating) }
    var hasOpenEditor: Bool { panes.allObjects.contains { $0.fileEditor != nil } }

    func cancelPathCopy() {
        // WebKitへの選択範囲の問い合わせはキャンセルできないため、古い応答を識別する。
        copyGeneration &+= 1
        pathCopyTask?.cancel()
        pathCopyTask = nil
    }

    func register(_ pane: PaneController) { panes.add(pane) }

    func unregister(_ pane: PaneController) { panes.remove(pane) }

    func refreshCutRows() {
        for pane in panes.allObjects { pane.refreshCutRows() }
    }

    func reloadPeers(of initiator: PaneController, in folders: [URL]) {
        let paths = Set(folders.map { Data($0.path.utf8) })
        for pane in panes.allObjects where pane !== initiator {
            // グラフは下位フォルダの変更も含む。別名のパスからの操作もあるため、全タブで読み直す。
            if pane.gitView != nil {
                pane.reload()
            } else if paths.contains(Data(pane.directoryPath.utf8)) {
                pane.reloadAfterOperation(focus: nil, removed: [])
            } else if let entry = pane.previewEntry, entry.isDirectory, paths.contains(Data(entry.path.utf8)) {
                pane.refreshFolderPreview()
            }
        }
    }

    func beginHistory(_ direction: FileHistoryDirection) -> [FileUndoItem]? {
        guard !blocksHistory, let items = history.takeLast(direction) else { return nil }
        isReplayingHistory = true
        return items
    }

    func finishHistory(_ direction: FileHistoryDirection, startedIn initiator: PaneController, result: FileUndoResult) -> URL? {
        history.recordInverse(of: direction, result)
        isReplayingHistory = false
        reloadPeers(of: initiator, in: result.changedFolders)
        return result.restored.first { $0.deletingLastPathComponent().path.utf8.elementsEqual(initiator.directoryPath.utf8) }
    }
}
