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

    func beginUndo() -> [FileUndoItem]? {
        guard !isOperating, let items = history.takeLast() else { return nil }
        isUndoing = true
        return items
    }

    func finishUndo(startedIn initiator: PaneController, result: FileUndoResult) -> URL? {
        isUndoing = false
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        let selected = (window?.windowController as? BrowserWindowController)?.activePane
        let active = selected.flatMap { $0.operations === self ? $0 : nil } ?? initiator
        let focus = result.restored.first { $0.deletingLastPathComponent().path.utf8.elementsEqual(active.directoryPath.utf8) }
        for pane in panes.allObjects where pane !== initiator {
            pane.reloadAfterOperation(focus: pane === active ? focus : nil, removed: result.removed)
        }
        return initiator === active ? focus : nil
    }
}
