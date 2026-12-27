import AppKit
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test @MainActor func fileDropCopiesFinderFilesWithoutOverwritingOrConsumingTheClipboard() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let clipboard = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: clipboard) { browser, window, _ in
        let pane = browser.activePane
        try #require(pane.table.registeredDraggedTypes.contains(.fileURL))
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let files = ["0.txt", "two words.txt"].map { folder.appending(component: $0) }
        for file in files { try Data("source".utf8).write(to: file) }
        try send("x", code: 7, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let change = clipboard.changeCount
        try #require(board.writeObjects(files as [NSURL]))
        #expect(FileDrop.accepts(board))
        #expect(!pane.acceptDrop(board, from: nil, mask: .move))
        #expect(!pane.acceptDrop(board, from: pane.table, mask: .copy))
        try #require(pane.acceptDrop(board, from: nil, mask: [.copy, .move]))
        #expect(!pane.acceptDrop(board, from: nil, mask: .copy))
        board.clearContents()
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let copies = ["0_2.txt", "two words.txt"].map { root.appending(component: $0) }
        for file in files + copies { #expect(try Data(contentsOf: file) == Data("source".utf8)) }
        #expect(try Data(contentsOf: root.appending(component: "0.txt")) == Data("text".utf8))
        #expect(clipboard.changeCount == change && FilePasteboard(board: clipboard).cutFiles()?.count == 1)
        try send("u", code: 32, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        for file in copies { #expect(!FileManager.default.fileExists(atPath: file.path)) }
        for file in files { #expect(try Data(contentsOf: file) == Data("source".utf8)) }
    }
}

@MainActor
private final class PaneDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    var draggingSourceOperationMask: NSDragOperation
    let draggingDestinationWindow: NSWindow?
    var draggingLocation: NSPoint
    let draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage? { nil }
    private static var lastSequenceNumber = 0
    let draggingSequenceNumber = {
        lastSequenceNumber += 1
        return lastSequenceNumber
    }()
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop: Int
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(from source: NSTableView, to pane: PaneController, board: NSPasteboard, keys: NSEvent.ModifierFlags = []) {
        draggingSource = source
        draggingPasteboard = board
        draggingSourceOperationMask = []
        draggingDestinationWindow = pane.table.window
        draggingLocation = pane.table.convert(NSPoint(x: 50, y: pane.table.visibleRect.midY), to: nil)
        numberOfValidItemsForDrop = board.pasteboardItems?.count ?? 0
        super.init()
        press(keys, over: pane)
    }

    /// 一覧からのドラッグ中に修飾キーを替える。送り側が修飾キーを無視しなければ、AppKitと同じく操作を絞る。
    func press(_ keys: NSEvent.ModifierFlags, over pane: PaneController) {
        guard let source = draggingSource as? NSTableView else { return }
        let session = NSDraggingSession()
        draggingSourceOperationMask = source.draggingSession(session, sourceOperationMaskFor: .withinApplication)
        if !source.ignoreModifierKeys(for: session) {
            if keys.contains(.command) { draggingSourceOperationMask.formIntersection(.generic) }
            if keys.contains(.option) { draggingSourceOperationMask.formIntersection(.copy) }
        }
        pane.dropModifiers = { keys }
    }

    /// Finderからのドラッグ。⌘を押している間は、AppKitが送り側の操作を .generic だけに絞る。
    init(fromFinderTo pane: PaneController, board: NSPasteboard, command: Bool) {
        draggingSource = nil
        draggingPasteboard = board
        draggingSourceOperationMask = command ? .generic : [.copy, .link, .generic, .move]
        draggingDestinationWindow = pane.table.window
        draggingLocation = .zero
        numberOfValidItemsForDrop = board.pasteboardItems?.count ?? 0
        pane.dropModifiers = { command ? .command : [] }
    }

    func hover(_ row: Int, of table: NSTableView, edge: CGFloat = 0.5) {
        let rect = table.rect(ofRow: row)
        draggingLocation = table.convert(NSPoint(x: 50, y: rect.minY + rect.height * edge), to: nil)
    }

    /// 行の下の空いた所。
    func hoverBlank(of table: NSTableView) {
        draggingLocation = table.convert(NSPoint(x: 50, y: table.visibleRect.maxY - 2), to: nil)
    }

    func drop(on table: NSTableView) -> Bool {
        defer { table.concludeDragOperation(self) }
        return table.prepareForDragOperation(self) && table.performDragOperation(self)
    }

    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

// 実際のドラッグを開始せず、AppKit に渡る画像数とボードを両方の経路で記録する。
@MainActor private final class DragWindow: BrowserWindow {
    var dragCount = 0
    var board: NSPasteboard?
    var sender: NSTableView?

    func dragRow(_ row: Int, in table: NSTableView, board: NSPasteboard) throws {
        contentView?.layoutSubtreeIfNeeded()
        let rect = table.rect(ofRow: row)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDragged, location: table.convert(rect.origin, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        drag(NSImage(size: rect.size), at: event.locationInWindow, offset: .zero, event: event,
             pasteboard: board, source: table, slideBack: true)
    }

    override func sendAppKitDrag(_ image: NSImage, at point: NSPoint, offset: NSSize, event: NSEvent,
                                 pasteboard: NSPasteboard, source: Any, slideBack: Bool) {
        dragCount = 1
        board = pasteboard
        sender = source as? NSTableView
    }

    override func beginDraggingSession(items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        let board = NSPasteboard.withUniqueName()
        #expect(board.writeObjects(items.compactMap { $0.item as? NSPasteboardWriting }))
        dragCount = items.filter { $0.imageComponents?.isEmpty == false }.count
        self.board = board
        sender = source as? NSTableView
        return NSDraggingSession()
    }
}

@Test(arguments: [1, 2, 3], [false, true]) @MainActor
func dropFromAnotherPaneMovesAndCommandCopies(count: Int, command: Bool) async throws {
    let window = DragWindow()
    try await withTrashBrowser(window: window) { browser, _, _ in
        let destination = browser.activePane
        let root = URL(filePath: destination.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try TsuzuraTests.command("v", code: 9, in: window)
        let source = browser.activePane
        try #require(source !== destination)
        destination.open(path: folder.path)
        try await waitFor { !source.isLoading && !destination.isLoading && destination.directoryPath == folder.path }
        try #require(source.previewEntry?.name == "0.txt")
        if count > 1 {
            try send("v", code: 9, to: window)
            for _ in 1..<count { try send("j", code: 38, to: window) }
        }
        let row = try #require(source.cursorIndex)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(source.tableView(source.table, writeRowsWith: IndexSet(integer: row), to: board))
        try window.dragRow(row, in: source.table, board: board)
        let offered = try #require(window.board)
        defer { if offered !== board { offered.releaseGlobally() } }
        #expect((offered === board) == (count == 1))
        let sender = try #require(window.sender)
        try #require(sender === source.table)
        let references = offered.pasteboardItems?.compactMap { FilePasteboard(board: offered).reference(in: $0) }
        try #require(references?.count == count)
        let table = destination.table
        let info = PaneDrag(from: sender, to: destination, board: offered, keys: command ? .command : [])
        try #require(info.numberOfValidItemsForDrop == count)
        try #require(window.dragCount == info.numberOfValidItemsForDrop)
        let operation: NSDragOperation = command ? .copy : .generic
        try #require(table.draggingEntered(info) == operation)
        try #require(table.draggingUpdated(info) == operation)
        try #require(info.drop(on: table))
        try await waitFor { !destination.isOperating && !source.isLoading && destination.table.numberOfRows == count }
        #expect(browser.activePane === source)
        #expect(try status(destination) == "\(count)件を\(command ? "コピー" : "移動")しました")
        for index in 0..<count {
            let arrived = try #require(table.rowView(atRow: index, makeIfNecessary: true) as? FileRowView)
            let original = try #require(source.table.rowView(atRow: index, makeIfNecessary: true) as? FileRowView)
            #expect(arrived.showsPasteMark && !original.showsPasteMark)
        }
        let dragged = Array(["0.txt", "1.txt", "2.txt"].prefix(count))
        @MainActor func expectFiles(arrived: Bool) throws {
            #expect(try names(in: folder) == (arrived ? dragged : []))
            for name in dragged {
                let original = root.appending(component: name)
                #expect(FileManager.default.fileExists(atPath: original.path) == (command || !arrived))
                #expect(try Data(contentsOf: arrived ? folder.appending(component: name) : original) == Data("text".utf8))
            }
        }
        try expectFiles(arrived: true)

        for (key, arrived) in [(KeyStroke("u"), false), (KeyStroke("r", modifiers: .control), true)] {
            try #require(destination.handle(key: key))
            try await waitFor {
                !destination.operations.isReplayingHistory && !destination.isLoading && !source.isLoading
                    && destination.table.numberOfRows == (arrived ? count : 0)
            }
            try expectFiles(arrived: arrived)
        }
    }
}

@Test @MainActor func dropOperationFollowsTheSourceAndTheKeysWhileTheMouseStaysStill() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, _, row) = try await prepareDrop([], in: pane, board: board)
        let rowView = try #require(pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)
        try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row + 1), to: board))
        let file = try #require(board.pasteboardItems?.first?.string(forType: .fileURL).flatMap(URL.init(string:)))

        let info = PaneDrag(from: pane.table, to: pane, board: board)
        info.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(info) == .generic)
        // Optionは、ほかのmacOSアプリと同じくコピーのままにする。
        for (keys, operation) in [(.command, .copy), ([], .generic), (.option, .copy), ([], .generic)]
            as [(NSEvent.ModifierFlags, NSDragOperation)] {
            info.press(keys, over: pane)
            #expect(pane.table.draggingUpdated(info) == operation)
            #expect(rowView.isTargetForDropOperation)
        }
        // 重ね直す前にキーが替わったら、示した操作と違うので止める。
        for keys in [.command, []] as [NSEvent.ModifierFlags] {
            info.press(keys, over: pane)
            #expect(!info.drop(on: pane.table))
            #expect(try status(pane) == "コピーと移動が切り替わったため、ドロップを取り消しました")
            _ = pane.table.draggingEntered(info)
        }
        #expect(!pane.isOperating)
        #expect(try names(in: docs).isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appending(component: file.lastPathComponent).path))

        // 同じ参照の付いたペーストボードでも、一覧から始めたドラッグでなければ、既定でコピーし、⌘で移動する。
        for command in [false, true] {
            let outside = PaneDrag(fromFinderTo: pane, board: board, command: command)
            outside.hover(row, of: pane.table)
            #expect(pane.table.draggingEntered(outside) == (command ? .generic : .copy))
        }
    }
}

/// 移動を断るときに、コピーへ切り替えない。
@Test @MainActor func movingDropFromAnotherPaneIsRefusedInTheSameFolderAndInsideTheFolderItself() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (root, docs, _, row) = try await prepareDrop([], in: pane, board: board)
        let inner = docs.appending(component: "inner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
        try TsuzuraTests.command("v", code: 9, in: window)
        let peer = browser.activePane
        try #require(peer !== pane)
        try await waitFor { !peer.isLoading && !pane.isLoading && peer.table.numberOfRows == 37 }
        let before = try names(in: root)

        for (opened, message) in [(root, "「docs」同じフォルダです。"), (inner, "1件失敗　「docs」フォルダをその中に移動できません。")] {
            peer.open(path: opened.path)
            try await waitFor { !peer.isLoading && peer.directoryPath == opened.path }
            try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row), to: board))
            let info = PaneDrag(from: pane.table, to: peer, board: board)
            // 開いているフォルダへ入れる位置。同じフォルダの一覧では、先頭のフォルダの行を避ける。
            if opened == root { info.hover(row + 1, of: peer.table) } else { info.hoverBlank(of: peer.table) }
            #expect(peer.table.draggingEntered(info) == .generic)
            try #require(info.drop(on: peer.table))
            try await waitFor { !peer.isOperating && !peer.isLoading && !pane.isLoading }
            #expect(try status(peer) == message)
            #expect(try names(in: root) == before)
            #expect(try names(in: docs) == ["inner"] && names(in: inner).isEmpty)
        }
    }
}

@Test @MainActor func fileDropCancelsAndReloadsIfTheDragLostItsReferences() async throws {
    let window = DragWindow()
    try await withBrowser(fixtureExtension: "txt", window: window) { browser, _ in
        let pane = browser.activePane
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let files = ["0.txt", "1.txt"].map { root.appending(component: $0) }
        try #require(board.writeObjects(files as [NSURL]))
        try window.dragRow(0, in: pane.table, board: board)
        #expect(window.board == nil)
        #expect(pane.isLoading)
        try await waitFor { !pane.isLoading }
        #expect(try status(pane) == "ファイルURLを準備できませんでした")
    }
}

@Test @MainActor func fileDropRejectsLinksAndChecksWebImagesBeforeCopying() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "web", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let image = folder.appending(component: "photo.png")
        let pixel = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg=="))
        let link = "https://example.invalid/photo.png"
        @MainActor func offer(_ file: String?) throws {
            let item = NSPasteboardItem()
            try #require(item.setString(link, forType: .URL))
            if let file { try #require(item.setString(file, forType: .fileURL)) }
            board.clearContents()
            try #require(board.writeObjects([item]))
        }
        for value in [nil, link, folder.appending(component: "page.html").absoluteString] {
            try offer(value)
            #expect(!FileDrop.accepts(board))
            #expect(!pane.acceptDrop(board, from: nil, mask: .copy))
            #expect(try status(pane) == "ドロップできるファイルがありません")
        }
        try offer(image.absoluteString)
        #expect(FileDrop.accepts(board))
        let copy = root.appending(component: "photo.png")
        try Data("HTML".utf8).write(to: image)
        try #require(pane.acceptDrop(board, from: nil, mask: .copy))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        try pixel.write(to: image)
        try #require(pane.acceptDrop(board, from: nil, mask: .copy))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try Data(contentsOf: copy) == pixel)
        #expect(try Data(contentsOf: image) == pixel)
    }
}

/// 開いているフォルダに docs/ を、一覧の外に渡すファイルを作り、docs/ の行を返す。
@MainActor
private func prepareDrop(_ names: [String], in pane: PaneController, board: NSPasteboard) async throws
    -> (root: URL, docs: URL, files: [URL], row: Int) {
    let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
    let docs = root.appending(component: "docs", directoryHint: .isDirectory)
    let outside = root.appending(component: ".outside", directoryHint: .isDirectory)
    for folder in [docs, outside] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    let files = names.map { outside.appending(component: $0) }
    for file in files { try Data("source".utf8).write(to: file) }
    board.clearContents()
    try #require(board.writeObjects(files as [NSURL]))
    pane.reload()
    try await waitFor { !pane.isLoading && pane.table.numberOfRows == 37 }
    pane.view.layoutSubtreeIfNeeded()
    let row = try #require((0..<37).first { row in
        (pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: row, makeIfNecessary: true) as? NSTextField)?
            .stringValue == "docs"
    })
    return (root, docs, files, row)
}

private func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

/// 外のアプリからのドラッグを重ねる。移動は、ファイルの参照を記録し終えたあとの問い合わせから受ける。
@MainActor private func enter(_ info: PaneDrag, _ pane: PaneController) async -> NSDragOperation {
    let operation = pane.table.draggingEntered(info)
    guard pane.dropModifiers().contains(.command) else { return operation }
    await pane.finishDropCapture()
    return pane.table.draggingUpdated(info)
}

@Test(arguments: [false, true]) @MainActor func dropOnAFolderRowPutsFilesInsideAndCommandMovesThem(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        // 入れた先を表示しているほかのペインも読み直す。
        try TsuzuraTests.command("v", code: 9, in: window)
        let peer = browser.activePane
        try #require(peer !== pane)
        peer.open(path: docs.path)
        try await waitFor { !peer.isLoading && !pane.isLoading && peer.directoryPath == docs.path }
        let before = try names(in: root)

        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        let operation: NSDragOperation = command ? .generic : .copy
        let rowView = try #require(pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == operation)
        #expect(rowView.isTargetForDropOperation)
        // 行の端でも、間へ入れる提案に流されずその行を指す。
        for edge in [0.03, 0.97] {
            info.hover(row, of: pane.table, edge: edge)
            #expect(pane.table.draggingUpdated(info) == operation)
            #expect(rowView.isTargetForDropOperation, "行の端 \(edge)")
        }
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading && peer.table.numberOfRows == 2 }
        #expect(try status(pane) == "2件を「docs」へ\(command ? "移動" : "コピー")しました")
        #expect(try names(in: root) == before)
        #expect(try names(in: docs) == ["a.txt", "b.txt"])
        for file in files { #expect(FileManager.default.fileExists(atPath: file.path) == !command) }

        try send("u", code: 32, to: window)
        try await waitFor { !peer.isOperating && !peer.isLoading && !pane.isLoading && peer.table.numberOfRows == 0 }
        #expect(try names(in: docs).isEmpty)
        for file in files { #expect(try Data(contentsOf: file) == Data("source".utf8)) }
    }
}

@Test(arguments: [false, true]) @MainActor func dropOutsideFolderRowsUsesTheOpenFolder(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        let operation: NSDragOperation = command ? .generic : .copy
        let folderRow = try #require(pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == operation)
        #expect(folderRow.isTargetForDropOperation)
        info.hover(row + 1, of: pane.table)
        #expect(pane.table.draggingUpdated(info) == operation)
        #expect(!folderRow.isTargetForDropOperation)
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try status(pane) == "1件を\(command ? "移動" : "コピー")しました")
        #expect(try Data(contentsOf: root.appending(component: "a.txt")) == Data("source".utf8))
        #expect(try names(in: docs).isEmpty)
        #expect(FileManager.default.fileExists(atPath: files[0].path) == !command)

        // 行の無い所。
        pane.open(path: docs.path)
        try await waitFor { !pane.isLoading && pane.directoryPath == docs.path }
        let next = root.appending(component: "1.txt")
        board.clearContents()
        try #require(board.writeObjects([next as NSURL]))
        let blank = PaneDrag(fromFinderTo: pane, board: board, command: command)
        blank.hoverBlank(of: pane.table)
        #expect(await enter(blank, pane) == operation)
        try #require(blank.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try names(in: docs) == ["1.txt"])
        #expect(FileManager.default.fileExists(atPath: next.path) == !command)
    }
}

@Test(arguments: [false, true]) @MainActor func dropFromTheSameListReportsTheFolderItselfAndKeepsIt(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (root, docs, _, row) = try await prepareDrop([], in: pane, board: board)
        try sendEditorKeys("gg", in: window)
        while pane.cursorIndex != row { try send("j", code: 38, to: window) }
        // docs/ とその次の行をまとめて、docs/ へ重ねる。
        try sendEditorKeys("vj", in: window)
        try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row), to: board))
        try #require(board.pasteboardItems?.count == 2)
        let file = try #require(board.pasteboardItems?.last?.string(forType: .fileURL).flatMap(URL.init(string:)))

        let info = PaneDrag(from: pane.table, to: pane, board: board, keys: command ? .command : [])
        #expect(info.draggingSourceOperationMask == [.copy, .generic])
        #expect(pane.table.draggingSession(NSDraggingSession(), sourceOperationMaskFor: .outsideApplication) == .copy)
        // 同じ一覧のフォルダでない行では、今までどおり受けない。
        info.hover(row + 1, of: pane.table)
        #expect(pane.table.draggingEntered(info) == [])
        info.hover(row, of: pane.table)
        #expect(pane.table.draggingUpdated(info) == (command ? .copy : .generic))
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let message = try status(pane)
        #expect(message.contains("1件を「docs」へ\(command ? "コピー" : "移動")しました"))
        #expect(message.contains("1件失敗　「docs」フォルダをその中に\(command ? "コピー" : "移動")できません。"))
        #expect(try names(in: docs) == [file.lastPathComponent])
        #expect(try names(in: root).contains(file.lastPathComponent) == command)
    }
}

@Test @MainActor func movingDropNeverOverwritesAndReportsEachFile() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (_, docs, files, row) = try await prepareDrop(["a.txt", "b.txt", "c.txt"], in: pane, board: board)
        try Data("existing".utf8).write(to: docs.appending(component: "a.txt"))
        try FileManager.default.removeItem(at: files[1])
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let message = try status(pane)
        #expect(message.contains("1件を「docs」へ移動しました"))
        #expect(message.contains("2件失敗　「a.txt」同じ名前の項目があります。"))
        #expect(message.contains("「b.txt」"))
        #expect(try names(in: docs) == ["a.txt", "c.txt"])
        #expect(try Data(contentsOf: docs.appending(component: "a.txt")) == Data("existing".utf8))
        #expect(try Data(contentsOf: files[0]) == Data("source".utf8))

        // コピーでは今までどおり連番を付ける。
        board.clearContents()
        try #require(board.writeObjects([files[0] as NSURL]))
        let copy = PaneDrag(fromFinderTo: pane, board: board, command: false)
        copy.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(copy) == .copy)
        try #require(copy.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try names(in: docs) == ["a.txt", "a_2.txt", "c.txt"])
    }
}

@Test @MainActor func dropIsCancelledIfTheHighlightedFolderChangedAndCommandNeverCopies() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        // 重ねている間に、同じ行へ別のフォルダが来る。
        let other = root.appending(component: "a-other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 38 }
        #expect(!info.drop(on: pane.table))
        #expect(!pane.isOperating)
        #expect(try status(pane) == "ドロップ先が変わったため、ドロップを取り消しました")
        #expect(try names(in: docs).isEmpty && names(in: other).isEmpty)
        #expect(FileManager.default.fileExists(atPath: files[0].path))

        // ブラウザの画像は元の項目がないので、⌘では受けない。
        let image = NSPasteboardItem()
        try #require(image.setString("https://example.invalid/photo.png", forType: .URL))
        try #require(image.setString(root.appending(component: "photo.png").absoluteString, forType: .fileURL))
        board.clearContents()
        try #require(board.writeObjects([image]))
        #expect(FileDrop.accepts(board) && FileDrop.movableFiles(board) == nil)
        #expect(pane.table.draggingEntered(info) == [])
    }
}

/// 重ねたときに始めた、フォルダとファイルの記録が終わるまで待つ。
@MainActor private func waitForDropCapture(in pane: PaneController) async throws {
    await pane.finishDropCapture()
}

/// 開いているフォルダに `name` という名前のリンクを足し、その行を返す。
@MainActor private func addLink(_ name: String, to target: URL, in pane: PaneController) async throws -> (url: URL, row: Int) {
    let link = URL(filePath: pane.directoryPath).appending(component: name, directoryHint: .notDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let column = pane.table.indexOfColumn("name")
    pane.reload()
    var row: Int?
    try await waitFor {
        guard !pane.isLoading else { return false }
        pane.view.layoutSubtreeIfNeeded()
        row = (0..<pane.table.numberOfRows).first {
            (pane.table.view(atColumn: column, row: $0, makeIfNecessary: true) as? NSTextField)?.stringValue == name
        }
        return row != nil
    }
    return (link, try #require(row))
}

@Test(arguments: [false, true]) @MainActor
func dropStopsIfTheFolderWasReplacedAndListedAgainDuringTheDrag(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        let operation: NSDragOperation = command ? .generic : .copy
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == operation)
        try await waitForDropCapture(in: pane)
        let old = root.appending(component: ".old", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: docs, to: old)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        pane.reload()
        // 読み込み中は受けず、一覧が届いたあとに、同じ名前の行へもう一度重なる。
        info.hover(row, of: pane.table, edge: 0.97)
        #expect(pane.table.draggingUpdated(info) == [])
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 38 }
        // 最初に示したフォルダではないので、マウスを動かしても強調しない。
        for edge in [0.4, 0.6] {
            info.hover(row + 1, of: pane.table, edge: edge)
            #expect(pane.table.draggingUpdated(info) == [])
            #expect((pane.table.rowView(atRow: row + 1, makeIfNecessary: true) as? FileRowView)?.isTargetForDropOperation == false)
        }
        #expect(!info.drop(on: pane.table))
        #expect(!pane.isOperating)
        #expect(try names(in: docs).isEmpty && names(in: old).isEmpty)
        for file in files { #expect(FileManager.default.fileExists(atPath: file.path)) }

        // 中身が変わっただけの同じフォルダには、そのまま入れられる。
        let next = PaneDrag(fromFinderTo: pane, board: board, command: command)
        next.hover(row + 1, of: pane.table)
        #expect(await enter(next, pane) == operation)
        try Data().write(to: docs.appending(component: "new.txt"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: docs.path)
        pane.reload()
        try await waitFor { !pane.isLoading }
        // 一覧が替わると、マウスが動かなくてもAppKitが問い直す。
        #expect(pane.table.draggingUpdated(next) == operation)
        try #require(next.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try names(in: docs) == ["a.txt", "b.txt", "new.txt"])
    }
}

@Test(arguments: [false, true]) @MainActor
func droppingCommandClickedRowsOnAFolderUpdatesBackgroundTabs(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (_, docs, _, row) = try await prepareDrop([], in: pane, board: board)
        // 裏のタブで、移動元のフォルダと入れる先のフォルダを開いておく。
        try sendEditorKeys("t", in: window)
        let source = browser.activePane
        try await waitFor { !source.isLoading && source.table.numberOfRows == 37 }
        try sendEditorKeys("t", in: window)
        let receiver = browser.activePane
        receiver.open(path: docs.path)
        try await waitFor { !receiver.isLoading && receiver.directoryPath == docs.path }
        window.sendEvent(try editorKeyEvent("1", .command, "1", in: window))
        try #require(browser.activePane === pane)
        window.contentView?.layoutSubtreeIfNeeded()

        for clicked in [row + 1, row + 3] {
            let rect = pane.table.rect(ofRow: clicked)
            pane.table.mouseDown(with: try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: pane.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil),
                modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try #require(try status(pane).contains("選択モード　2件"))
        try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row + 1), to: board))
        let dragged = try #require(board.pasteboardItems).compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
        try #require(dragged.count == 2)

        let info = PaneDrag(from: pane.table, to: pane, board: board, keys: command ? .command : [])
        info.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(info) == (command ? .copy : .generic))
        try #require(info.drop(on: pane.table))
        let rows = command ? 37 : 35
        try await waitFor {
            !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == rows
                && source.table.numberOfRows == rows && receiver.table.numberOfRows == 2
        }
        #expect(try names(in: docs) == dragged.map(\.lastPathComponent).sorted())
        for file in dragged { #expect(FileManager.default.fileExists(atPath: file.path) == command) }
    }
}

@Test @MainActor func dropIsRefusedWhileMediaCoversTheList() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        try Data([0, 1]).write(to: root.appending(component: "x.wav"))
        pane.reload()
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 38 }
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView != nil }
        for command in [false, true] {
            let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
            info.hover(row, of: pane.table)
            #expect(pane.table.draggingEntered(info) == [])
        }
        #expect(try names(in: docs).isEmpty)
        #expect(FileManager.default.fileExists(atPath: files[0].path))
    }
}

private enum FolderReplacement: CaseIterable { case link, directory, retargetedLink }

@Test(arguments: FolderReplacement.allCases) @MainActor
private func movingDropStopsIfTheHighlightedFolderWasReplacedOnDisk(_ replacement: FolderReplacement) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        var (root, docs, files, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        let other = root.appending(component: ".other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        var shown = docs
        if replacement == .retargetedLink { (shown, row) = try await addLink("link", to: docs, in: pane) }
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try await waitForDropCapture(in: pane)
        // 一覧を読み直す前に、ほかのプロセスが同じ名前で別のフォルダへ替える。
        let old = root.appending(component: ".old", directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: shown, to: old)
        switch replacement {
        case .link, .retargetedLink: try FileManager.default.createSymbolicLink(at: shown, withDestinationURL: other)
        case .directory: try FileManager.default.createDirectory(at: shown, withIntermediateDirectories: false)
        }
        _ = info.drop(on: pane.table)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try status(pane).contains("変わっています"))
        for folder in [shown, other, old] { #expect(try names(in: folder).isEmpty) }
        for file in files { #expect(FileManager.default.fileExists(atPath: file.path)) }
    }
}

@Test(arguments: [false, true]) @MainActor
func dropStopsIfTheOperationDiffersFromTheOneLastShown(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (_, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let finder: NSDragOperation = [.copy, .link, .generic, .move]
        // 送り側の許可は、AppKitがまだ絞り直していない場合と、絞り直した場合の両方がある。
        for mask in [finder, command ? .generic : [.copy, .generic]] {
            let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
            info.hover(row, of: pane.table)
            #expect(await enter(info, pane) == (command ? .generic : .copy))
            if !command { await pane.finishDropCapture() }
            pane.dropModifiers = { command ? [] : .command }
            info.draggingSourceOperationMask = mask
            #expect(!info.drop(on: pane.table))
            #expect(!pane.isOperating)
            #expect(try status(pane) == "コピーと移動が切り替わったため、ドロップを取り消しました")
        }
        if command {
            // ⌘を押したままでも、送り側が移動を許さなくなったら移動しない。
            let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
            info.hover(row, of: pane.table)
            #expect(await enter(info, pane) == .generic)
            info.draggingSourceOperationMask = .copy
            #expect(!info.drop(on: pane.table))
        }
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try names(in: docs).isEmpty)
        #expect(try Data(contentsOf: files[0]) == Data("source".utf8))
    }
}

@Test @MainActor func movingDropStopsIfTheDraggedFileWasReplacedDuringTheDrag() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (_, docs, files, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row + 1, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try await waitForDropCapture(in: pane)
        let old = files[0].deletingLastPathComponent().appending(component: "old.txt")
        try FileManager.default.moveItem(at: files[0], to: old)
        try Data("other".utf8).write(to: files[0])
        // 別の行へ重ね直しても、ファイルの記録は取り直さない。
        info.hover(row, of: pane.table)
        #expect(pane.table.draggingUpdated(info) == .generic)
        try await waitForDropCapture(in: pane)
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let message = try status(pane)
        #expect(message.contains("1件を「docs」へ移動しました") && message.contains("1件失敗　「a.txt」"))
        #expect(try names(in: docs) == ["b.txt"])
        #expect(try Data(contentsOf: files[0]) == Data("other".utf8))
        #expect(try Data(contentsOf: old) == Data("source".utf8))
    }
}

@Test @MainActor func movingAFolderLinkOntoItselfIsRefusedAndOthersCanBeUndone() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (_, docs, files, _) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let (link, row) = try await addLink("link", to: docs, in: pane)
        board.clearContents()
        try #require(board.writeObjects([files[0], link] as [NSURL]))
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let message = try status(pane)
        #expect(message.contains("1件を「link」へ移動しました"))
        #expect(message.contains("1件失敗　「link」フォルダをその中に移動できません。"))
        #expect(try names(in: docs) == ["a.txt"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        // 履歴はリンクを解いたパスを持つので、リンクが無くなっても取り消せる。
        try? FileManager.default.removeItem(at: link)
        try send("u", code: 32, to: window)
        try await waitFor { !pane.operations.isReplayingHistory && !pane.isLoading }
        #expect(try names(in: docs).isEmpty)
        #expect(try Data(contentsOf: files[0]) == Data("source".utf8))
    }
}

@Test(arguments: [false, true]) @MainActor
func dropOnAFolderLinkAndItsUndoReloadThePanesShowingTheLinkAndItsTarget(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (_, docs, _, _) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let (link, row) = try await addLink("link", to: docs, in: pane)
        // 一時フォルダのパス自体にもリンクがあるので、リンクの先は解いたパスで開く。
        var peers: [PaneController] = []
        for path in [link.path, docs.resolvingSymlinksInPath().path] {
            try TsuzuraTests.command("v", code: 9, in: window)
            let peer = browser.activePane
            peer.open(path: path)
            try await waitFor { !peer.isLoading && !pane.isLoading && peer.directoryPath == path }
            peers.append(peer)
        }
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == (command ? .generic : .copy))
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading && peers.allSatisfy { $0.table.numberOfRows == 1 } }
        #expect(try names(in: docs) == ["a.txt"])
        // 取り消しとやり直しでも、両方のペインを読み直す。
        for (key, count) in [(KeyStroke("u"), 0), (KeyStroke("r", modifiers: .control), 1)] {
            try #require(pane.handle(key: key))
            try await waitFor { !pane.isOperating && !pane.isLoading && peers.allSatisfy { $0.table.numberOfRows == count } }
            #expect(try names(in: docs).count == count)
        }
    }
}

@Test @MainActor func undoingAMoveIntoAListOpenedThroughALinkFollowsTheRows() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, trash in
        let pane = browser.activePane
        let (_, docs, _, _) = try await prepareDrop(["a.txt"], in: pane, board: board)
        try Data().write(to: docs.appending(component: "b.txt"))
        let (link, _) = try await addLink("link", to: docs, in: pane)
        pane.open(path: link.path)
        try await waitFor { !pane.isLoading && pane.directoryPath == link.path && pane.table.numberOfRows == 1 }
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hoverBlank(of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 2 }
        #expect(pane.previewEntry?.name == "a.txt")
        #expect((pane.table.rowView(atRow: 0, makeIfNecessary: true) as? FileRowView)?.showsPasteMark == true)

        try send("u", code: 32, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 1 }
        try #require(pane.handle(key: KeyStroke("r", modifiers: .control)))
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 2 }
        // 履歴のパスはリンクを解いてあるが、開いているフォルダへ戻ったものとして扱う。
        #expect(try status(pane) == "1件をやり直しました")
        #expect(pane.previewEntry?.name == "a.txt")
        try send("u", code: 32, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 1 }
        // 自分の操作で消えた行なので、選び直さずに隣の行を操作できる。
        try sendEditorKeys("dd", in: window)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 0 }
        #expect(try names(in: trash) == ["b.txt"])
    }
}

@Test(arguments: [false, true]) @MainActor
func dropIsRefusedUntilTheMouseMovesIfAnotherItemComesUnderIt(command: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        let operation: NSDragOperation = command ? .generic : .copy
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == operation)
        // 同じ行の中の移動ではNSTableViewは問い直さない。そのときの位置も、止まった位置として覚える。
        info.hover(row, of: pane.table, edge: 0.55)
        #expect(pane.table.draggingUpdated(info) == operation)
        // 止まったマウスの下へ、別の名前のフォルダが来る。
        let other = root.appending(component: "a-other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 38 }
        for _ in 0..<2 { #expect(pane.table.draggingUpdated(info) == []) }
        #expect((pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)?.isTargetForDropOperation == false)
        #expect(!info.drop(on: pane.table))
        #expect(!pane.isOperating)
        #expect(try names(in: docs).isEmpty && names(in: other).isEmpty)
        for file in files { #expect(FileManager.default.fileExists(atPath: file.path)) }

        // マウスを動かして重ねたら受ける。同じ行の中で少し動かすだけでもよい。
        info.hover(row, of: pane.table, edge: 0.6)
        #expect(pane.table.draggingUpdated(info) == operation)

        // フォルダの行がファイルの行に替わったときも、開いているフォルダへは入れない。
        info.hover(row + 1, of: pane.table)
        #expect(pane.table.draggingUpdated(info) == operation)
        try FileManager.default.removeItem(at: docs)
        pane.reload()
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 37 }
        #expect(pane.table.draggingUpdated(info) == [])

        info.hover(row, of: pane.table)
        #expect(pane.table.draggingUpdated(info) == operation)
        try #require(info.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try names(in: other) == ["a.txt", "b.txt"])
        for file in files { #expect(FileManager.default.fileExists(atPath: file.path) == !command) }
    }
}

enum ScrollThen: CaseIterable, Sendable {
    /// 問い直しより先に離す。/ 問い直しのあとに離す。/ 離さずにマウスを動かす。
    case release, askAndRelease, move
}

@Test(arguments: [false, true], ScrollThen.allCases) @MainActor
func dropIsRefusedIfScrollingBringsAnotherItemUnderTheMouse(command: Bool, next: ScrollThen) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let operation: NSDragOperation = command ? .generic : .copy
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == operation)
        // マウスを止めたまま1行スクロールすると、下の行がファイルに替わる。
        let table = pane.table
        table.scroll(NSPoint(x: table.visibleRect.minX, y: table.visibleRect.minY + table.rect(ofRow: row).height + table.intercellSpacing.height))
        try #require(table.row(at: table.convert(info.draggingLocation, from: nil)) == row + 1)
        if next != .release {
            #expect(table.draggingUpdated(info) == [])
            #expect((table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)?.isTargetForDropOperation == false)
        }
        guard next == .move else {
            #expect(!info.drop(on: table))
            #expect(!pane.isOperating)
            if next == .release { #expect(try status(pane) == "ドロップ先が変わったため、ドロップを取り消しました") }
            #expect(try names(in: docs).isEmpty)
            #expect(FileManager.default.fileExists(atPath: files[0].path))
            return
        }

        // マウスを動かせば、今の位置の入れ先で受ける。ファイルの行なので、開いているフォルダへ入れる。
        info.hover(row + 1, of: table, edge: 0.6)
        #expect(table.draggingUpdated(info) == operation)
        try #require(info.drop(on: table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(FileManager.default.fileExists(atPath: root.appending(component: "a.txt").path))
        #expect(try names(in: docs).isEmpty)
    }
}

@Test(arguments: [false, true], [false, true]) @MainActor
func dropTakesOnlyTheFilesItWasAskedAbout(command: Bool, asksAgain: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (_, docs, files, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        let system = LocalFileSystem(recycle: { _ in throw CocoaError(.featureUnsupported) })
        // TSUZURAの参照が付いた項目は、記録を待たずに移動できる。
        @MainActor func offer(_ file: URL) throws {
            let report = FilePasteboard(board: board).write(FileActions(fileSystem: system).transferable([try system.reference(at: file)]))
            try #require(report.destinations.count == 1)
        }
        let operation: NSDragOperation = command ? .generic : .copy
        try offer(files[0])
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        info.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(info) == operation)
        for _ in 0..<3 { #expect(pane.table.draggingUpdated(info) == operation) }
        // 同じドラッグの間に、ペーストボードの内容だけが替わる。
        try offer(files[1])
        if asksAgain {
            #expect(pane.table.draggingUpdated(info) == operation)
            try #require(info.drop(on: pane.table))
            try await waitFor { !pane.isOperating && !pane.isLoading }
            #expect(try names(in: docs) == ["b.txt"])
        } else {
            #expect(!info.drop(on: pane.table))
            #expect(!pane.isOperating)
            #expect(try status(pane) == "ドラッグしている項目が変わったため、ドロップを取り消しました")
            #expect(try names(in: docs).isEmpty)
            #expect(FileManager.default.fileExists(atPath: files[1].path))
        }
        #expect(FileManager.default.fileExists(atPath: files[0].path))
    }
}

/// 一覧から始めたドラッグでは、つかんでいない項目を受けない。問い直しても、隣のペインへ移っても断る。
@Test(arguments: [false, true], [false, true]) @MainActor
func dropFromAListIsRefusedOnceThePasteboardIsReplaced(command: Bool, asksAgain: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (root, docs, _, row) = try await prepareDrop([], in: pane, board: board)
        try TsuzuraTests.command("v", code: 9, in: window)
        let peer = browser.activePane
        try #require(peer !== pane)
        try await waitFor { !peer.isLoading && !pane.isLoading && peer.table.numberOfRows == 37 }
        peer.table.scrollRowToVisible(0)
        let before = try names(in: root)
        let keys: NSEvent.ModifierFlags = command ? .command : []
        let operation: NSDragOperation = command ? .copy : .generic

        try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row + 1), to: board))
        let info = PaneDrag(from: pane.table, to: pane, board: board, keys: keys)
        info.press(keys, over: peer)
        info.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(info) == operation)
        // 同じドラッグの間に、ペーストボードの内容が、参照の付いた別の項目へ替わる。
        try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row + 2), to: board))
        if asksAgain {
            for _ in 0..<2 { #expect(pane.table.draggingUpdated(info) == []) }
            info.hover(row, of: pane.table, edge: 0.6)
            #expect(pane.table.draggingUpdated(info) == [])
            #expect((pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)?.isTargetForDropOperation == false)
        }
        #expect(!info.drop(on: pane.table))
        if !asksAgain { #expect(try status(pane) == "ドラッグしている項目が変わったため、ドロップを取り消しました") }
        pane.table.draggingExited(info)
        info.hover(row, of: peer.table)
        #expect(peer.table.draggingEntered(info) == [])
        #expect(peer.table.draggingUpdated(info) == [])
        #expect(!info.drop(on: peer.table))
        #expect(!pane.isOperating && !peer.isOperating)
        #expect(try names(in: docs).isEmpty && names(in: root) == before)

        // ドラッグをやり直せば受ける。
        let next = PaneDrag(from: pane.table, to: peer, board: board, keys: keys)
        next.hover(row, of: peer.table)
        #expect(peer.table.draggingEntered(next) == operation)
        try #require(next.drop(on: peer.table))
        try await waitFor { !peer.isOperating && !peer.isLoading && !pane.isLoading }
        #expect(try names(in: docs).count == 1)
    }
}

@Test @MainActor func dropIsRefusedIfTheMouseLeavesTheShownRowJustBeforeRelease() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (root, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        info.hover(row + 1, of: pane.table)
        #expect(!info.drop(on: pane.table))
        #expect(try names(in: docs).isEmpty)

        // 前のドラッグで示した入れ先は、次のドラッグでは使わない。
        // 記録を待たずに受けるコピーで確かめる。
        let copy = PaneDrag(fromFinderTo: pane, board: board, command: false)
        copy.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(copy) == .copy)
        let next = PaneDrag(fromFinderTo: pane, board: board, command: false)
        next.hover(row, of: pane.table)
        #expect(!pane.tableView(pane.table, acceptDrop: next, row: row, dropOperation: .on))
        #expect(!pane.isOperating)
        #expect(try names(in: docs).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(component: "a.txt").path))
        #expect(FileManager.default.fileExists(atPath: files[0].path))
    }
}

/// 左のペインの docs/ に重ねたあと、隣のペインへ移って離す。入れ替えるときは、隣のペインへ重ねる前に替える。
@Test(arguments: [false, true], [false, true]) @MainActor
func dropInAnotherPaneIsAcceptedOnlyIfTheFolderIsTheOneShownFirst(command: Bool, replaced: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (_, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        try TsuzuraTests.command("v", code: 9, in: window)
        let peer = browser.activePane
        try #require(peer !== pane)
        try await waitFor { !peer.isLoading && !pane.isLoading && peer.table.numberOfRows == 37 }
        let operation: NSDragOperation = command ? .generic : .copy
        let info = PaneDrag(fromFinderTo: pane, board: board, command: command)
        peer.dropModifiers = pane.dropModifiers
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == operation)
        try await waitForDropCapture(in: pane)
        pane.table.draggingExited(info)
        guard replaced else {
            peer.table.scrollRowToVisible(0)
            info.hover(row, of: peer.table)
            #expect(peer.table.draggingEntered(info) == operation)
            try #require(info.drop(on: peer.table))
            try await waitFor { !peer.isOperating && !peer.isLoading }
            #expect(try names(in: docs) == ["a.txt"])
            return
        }

        // 同じ名前の別のフォルダに替わった行は、隣のペインで初めて重ねても受けない。
        try FileManager.default.moveItem(at: docs, to: files[0].deletingLastPathComponent().appending(component: "old"))
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        peer.reload()
        try await waitFor { !peer.isLoading }
        peer.table.scrollRowToVisible(0)
        let rowView = try #require(peer.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)
        info.hover(row, of: peer.table, edge: 0.4)
        #expect(peer.table.draggingEntered(info) == [])
        info.hover(row, of: peer.table, edge: 0.6)
        #expect(peer.table.draggingUpdated(info) == [])
        #expect(!rowView.isTargetForDropOperation)
        #expect(!info.drop(on: peer.table))
        #expect(!peer.isOperating && !pane.isOperating)
        #expect(try names(in: docs).isEmpty)
        #expect(FileManager.default.fileExists(atPath: files[0].path))

        // ドラッグをやり直せば受ける。
        let next = PaneDrag(fromFinderTo: peer, board: board, command: command)
        next.hover(row, of: peer.table)
        #expect(await enter(next, peer) == operation)
        try #require(next.drop(on: peer.table))
        try await waitFor { !peer.isOperating && !peer.isLoading }
        #expect(try names(in: docs) == ["a.txt"])
    }
}

/// 行で示したフォルダを、隣のペインで直接開くか、リンクのパスで開いて入れる。
@Test(arguments: [false, true]) @MainActor
func movingDropStopsIfAFolderShownAsARowWasReplacedAndOpenedInAnotherPane(throughLink: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (_, docs, files, _) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let (link, linkRow) = try await addLink("link", to: docs, in: pane)
        try TsuzuraTests.command("v", code: 9, in: window)
        let peer = browser.activePane
        try await waitFor { !peer.isLoading && !pane.isLoading }
        pane.view.layoutSubtreeIfNeeded()
        let row = try #require((0..<linkRow).last { index in
            (pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: index, makeIfNecessary: true) as? NSTextField)?
                .stringValue == "docs"
        })
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        peer.dropModifiers = pane.dropModifiers
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try await waitForDropCapture(in: pane)
        pane.table.draggingExited(info)

        try FileManager.default.moveItem(at: docs, to: files[0].deletingLastPathComponent().appending(component: "old"))
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        let opened = throughLink ? link.path : docs.path
        peer.open(path: opened)
        try await waitFor { !peer.isLoading && peer.directoryPath == opened }
        info.hoverBlank(of: peer.table)
        #expect(peer.table.draggingEntered(info) == .generic)
        try #require(info.drop(on: peer.table))
        try await waitFor { !peer.isOperating && !peer.isLoading }
        #expect(try status(peer) == "移動先のフォルダが、重ねたときから変わっています。")
        #expect(try names(in: docs).isEmpty)
        #expect(FileManager.default.fileExists(atPath: files[0].path))
    }
}

/// link → docs の docs を、別のフォルダへのリンクに替える。link 自身と、その中を開いている隣のペインは変わらない。
@Test(arguments: ["link", "docs"], [false, true]) @MainActor
func movingDropStopsIfOnlyTheFolderBehindALinkWasReplaced(shown: String, replaced: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        let (_, docs, files, _) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let outside = files[0].deletingLastPathComponent()
        let other = outside.appending(component: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let (link, _) = try await addLink("link", to: docs, in: pane)
        try TsuzuraTests.command("v", code: 9, in: window)
        let peer = browser.activePane
        peer.open(path: link.path)
        try await waitFor { !peer.isLoading && !pane.isLoading && peer.directoryPath == link.path }
        pane.view.layoutSubtreeIfNeeded()
        let column = pane.table.indexOfColumn("name")
        let row = try #require((0..<pane.table.numberOfRows).first {
            (pane.table.view(atColumn: column, row: $0, makeIfNecessary: true) as? NSTextField)?.stringValue == shown
        })
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        peer.dropModifiers = pane.dropModifiers
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == .generic)
        try await waitForDropCapture(in: pane)
        pane.table.draggingExited(info)

        if replaced {
            try FileManager.default.moveItem(at: docs, to: outside.appending(component: "old"))
            try FileManager.default.createSymbolicLink(at: URL(filePath: docs.path, directoryHint: .notDirectory),
                                                       withDestinationURL: other)
        }
        info.hoverBlank(of: peer.table)
        #expect(peer.table.draggingEntered(info) == .generic)
        try #require(info.drop(on: peer.table))
        try await waitFor { !peer.isOperating && !peer.isLoading }
        if replaced { #expect(try status(peer) == "移動先のフォルダが、重ねたときから変わっています。") }
        #expect(try names(in: other).isEmpty)
        #expect(try names(in: docs.resolvingSymlinksInPath()) == (replaced ? [] : ["a.txt"]))
        #expect(FileManager.default.fileExists(atPath: files[0].path) == replaced)
    }
}

@Test @MainActor func movingDropIsRefusedUntilTheDraggedFilesAreRecorded() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (_, docs, files, row) = try await prepareDrop(["a.txt"], in: pane, board: board)
        let rowView = try #require(pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)
        // 記録の完了はメインスレッドへ届くので、ここで待つまでは記録中のまま。
        let info = PaneDrag(fromFinderTo: pane, board: board, command: true)
        info.hover(row, of: pane.table)
        for mask: NSDragOperation in [.generic, [.copy, .link, .generic, .move]] {
            info.draggingSourceOperationMask = mask
            #expect(pane.table.draggingUpdated(info) == [])
            #expect(!rowView.isTargetForDropOperation)
            #expect(!info.drop(on: pane.table))
        }
        #expect(!pane.isOperating)
        // コピーは記録を待たない。
        let copy = PaneDrag(fromFinderTo: pane, board: board, command: false)
        copy.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(copy) == .copy)
        await pane.finishDropCapture()

        // ⌘を押したまま、マウスも動かさずに待っていても、記録し終えたら移動できる。
        let next = PaneDrag(fromFinderTo: pane, board: board, command: true)
        next.hover(row, of: pane.table)
        #expect(pane.table.draggingEntered(next) == [])
        for _ in 0..<3 { #expect(pane.table.draggingUpdated(next) == []) }
        await pane.finishDropCapture()
        #expect(pane.table.draggingUpdated(next) == .generic)
        #expect(rowView.isTargetForDropOperation)
        try #require(next.drop(on: pane.table))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try names(in: docs) == ["a.txt"])
        #expect(!FileManager.default.fileExists(atPath: files[0].path))
    }
}

@Test @MainActor func draggedFileReferenceURLsAreNotResolvedBeforeTheyAreRecorded() throws {
    let file = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let url = try #require((file as NSURL).perform(#selector(NSURL.fileReferenceURL))?.takeUnretainedValue() as? NSURL)
    try #require(board.writeObjects([url]))
    guard case .url(let string)? = FileDrop.movableFiles(board)?.first else { Issue.record("URLの文字列がない"); return }
    #expect(string == url.absoluteString && string.contains("/.file/id="))
}

private final class CountingPasteboard: NSPasteboard {
    nonisolated(unsafe) static var reads = 0

    override var pasteboardItems: [NSPasteboardItem]? {
        Self.reads += 1
        return super.pasteboardItems
    }
}

@Test(arguments: [false, true]) @MainActor func dragReadsThePasteboardOnlyOnce(movable: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        let (_, _, _, row) = try await prepareDrop(["a.txt", "b.txt"], in: pane, board: board)
        if !movable {
            // 受けられないドラッグでも、読み直さない。
            board.clearContents()
            try #require(board.setString("https://example.invalid/", forType: .URL))
        }
        object_setClass(board, CountingPasteboard.self)
        let info = PaneDrag(fromFinderTo: pane, board: board, command: movable)
        info.hover(row, of: pane.table)
        #expect(await enter(info, pane) == (movable ? .generic : []))
        let reads = CountingPasteboard.reads
        try #require(reads > 0)
        for offset in 0..<20 {
            info.hover(row + offset % 3, of: pane.table)
            pane.dropModifiers = { offset % 2 == 0 && movable ? .command : [] }
            info.draggingSourceOperationMask = offset % 2 == 0 ? .generic : .copy
            let operation: NSDragOperation = offset % 2 == 0 ? .generic : .copy
            #expect(pane.table.draggingUpdated(info) == (movable ? operation : []))
        }
        #expect(CountingPasteboard.reads == reads)
    }
}

private final class TestPromise: NSFilePromiseReceiver {
    override var fileTypes: [String] { ["public.png"] }
    override var fileNames: [String] { ["pixel.png"] }
    var deliver: ((URL, (URL, Error?) -> Void) -> Void)?

    override func receivePromisedFiles(atDestination destination: URL, options: [AnyHashable: Any],
                                       operationQueue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        deliver?(destination, reader)
    }
}

@Test @MainActor func fileDropCleansUpImagePromisesAndTimesOutWhenNothingArrives() async throws {
    let receiver = TestPromise()
    let pixel = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg=="))
    var staging: URL?
    receiver.deliver = { directory, reader in
        staging = directory
        let image = directory.appending(component: "pixel.png")
        do {
            try pixel.write(to: image)
            reader(image, nil)
            reader(image, nil)
        } catch { reader(image, error) }
    }
    try await withBrowser { browser, _ in
        let folder = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        let drop = try FileDrop.promised(PromisedImages([receiver]))
        let actions = FileActions(fileSystem: LocalFileSystem(recycle: { _ in throw CocoaError(.featureUnsupported) }))
        let report = try await drop.copy(using: actions, into: folder)
        #expect(report.destinations.map(\.lastPathComponent) == ["pixel.png"])
        #expect(try Data(contentsOf: folder.appending(component: "pixel.png")) == pixel)
        let temporary = try #require(staging)
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
    }
    receiver.deliver = { directory, reader in reader(directory, CocoaError(.fileReadUnknown)) }
    let failed = try PromisedImages([receiver])
    defer { failed.finish() }
    do {
        _ = try await failed.receive()
        Issue.record("送信元のエラーを受け取る")
    } catch {
        #expect((error as? CocoaError)?.code == .fileReadUnknown)
    }
    receiver.deliver = nil
    let receipt = try PromisedImages([receiver])
    defer { receipt.finish() }
    do {
        _ = try await receipt.receive(timeout: .milliseconds(10))
        Issue.record("画像が届かなければタイムアウトする")
    } catch {
        #expect(error.localizedDescription.contains("タイムアウト"))
    }
}
