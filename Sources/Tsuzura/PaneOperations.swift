import AppKit
import TsuzuraCore

@MainActor
final class PaneOperations {
    static let shared = PaneOperations()
    var history = FileUndoHistory()
    private let panes = NSHashTable<PaneController>.weakObjects()
    // クリップボードを共有する別のペインでのコピーも、先に始めたGitルートの探索より優先する。
    var pathCopyTask: Task<Void, Never>?
    private(set) var isReplayingHistory = false
    var isOperating: Bool { panes.allObjects.contains(where: \.isOperating) }
    var hasOpenEditor: Bool { panes.allObjects.contains { $0.fileEditor != nil } }

    func cancelPathCopy() {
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
        guard !isOperating, let items = history.takeLast(direction) else { return nil }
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
