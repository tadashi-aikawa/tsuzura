import AppKit
import TsuzuraCore

@MainActor
final class PaneOperations {
    static let shared = PaneOperations()
    var history = FileUndoHistory()
    private let panes = NSHashTable<PaneController>.weakObjects()
    private(set) var isUndoing = false
    var isOperating: Bool { panes.allObjects.contains(where: \.isOperating) }

    func register(_ pane: PaneController) { panes.add(pane) }

    func unregister(_ pane: PaneController) { panes.remove(pane) }

    func refreshCutRows() {
        for pane in panes.allObjects { pane.refreshCutRows() }
    }

    func reloadPeers(of initiator: PaneController, in folders: [URL]) {
        let paths = Set(folders.map { Data($0.path.utf8) })
        for pane in panes.allObjects where pane !== initiator && paths.contains(Data(pane.directoryPath.utf8)) {
            pane.reloadAfterOperation(focus: nil, removed: [])
        }
    }

    func beginUndo() -> [FileUndoItem]? {
        guard !isOperating, let items = history.takeLast() else { return nil }
        isUndoing = true
        return items
    }

    func finishUndo(startedIn initiator: PaneController, result: FileUndoResult) -> URL? {
        isUndoing = false
        let changed = result.restored + result.removed.map(\.url)
        reloadPeers(of: initiator, in: changed.map { $0.deletingLastPathComponent() })
        return result.restored.first { $0.deletingLastPathComponent().path.utf8.elementsEqual(initiator.directoryPath.utf8) }
    }
}
