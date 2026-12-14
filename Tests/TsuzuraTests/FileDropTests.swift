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
    let draggingSourceOperationMask: NSDragOperation
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop: Int
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(from source: NSTableView, to destination: NSTableView, board: NSPasteboard) {
        draggingSource = source
        draggingPasteboard = board
        draggingSourceOperationMask = source.draggingSession(NSDraggingSession(), sourceOperationMaskFor: .withinApplication)
        draggingDestinationWindow = destination.window
        draggingLocation = destination.convert(NSPoint(x: 50, y: destination.visibleRect.midY), to: nil)
        numberOfValidItemsForDrop = board.pasteboardItems?.count ?? 0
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

@Test(arguments: [1, 2, 3]) @MainActor func fileDropUsesTheReceivingPaneAndKeepsTheSourceFiles(count: Int) async throws {
    let window = DragWindow()
    try await withBrowser(fixtureExtension: "txt", window: window) { browser, _ in
        let destination = browser.activePane
        let root = URL(filePath: destination.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try command("v", code: 9, in: window)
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
        let info = PaneDrag(from: sender, to: table, board: offered)
        try #require(info.numberOfValidItemsForDrop == count)
        try #require(window.dragCount == info.numberOfValidItemsForDrop)
        try #require(table.draggingEntered(info) == .copy)
        try #require(table.draggingUpdated(info) == .copy)
        try #require(table.prepareForDragOperation(info))
        try #require(table.performDragOperation(info))
        table.concludeDragOperation(info)
        try await waitFor { !destination.isOperating && destination.table.numberOfRows == count }
        #expect(browser.activePane === source)
        for index in 0..<count {
            let copy = try #require(table.rowView(atRow: index, makeIfNecessary: true) as? FileRowView)
            let original = try #require(source.table.rowView(atRow: index, makeIfNecessary: true) as? FileRowView)
            #expect(copy.showsPasteMark && !original.showsPasteMark)
        }
        for name in ["0.txt", "1.txt", "2.txt"].prefix(count) {
            #expect(try Data(contentsOf: root.appending(component: name)) == Data("text".utf8))
            #expect(try Data(contentsOf: folder.appending(component: name)) == Data("text".utf8))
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
