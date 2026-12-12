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
        let copies = ["0 2.txt", "two words.txt"].map { root.appending(component: $0) }
        for file in files + copies { #expect(try Data(contentsOf: file) == Data("source".utf8)) }
        #expect(try Data(contentsOf: root.appending(component: "0.txt")) == Data("text".utf8))
        #expect(clipboard.changeCount == change && FilePasteboard(board: clipboard).cutFiles()?.count == 1)
        try send("u", code: 32, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        for file in copies { #expect(!FileManager.default.fileExists(atPath: file.path)) }
        for file in files { #expect(try Data(contentsOf: file) == Data("source".utf8)) }
    }
}

@Test @MainActor func fileDropUsesTheReceivingPaneAndKeepsTheSourceFiles() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(fixtureExtension: "txt") { browser, window in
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
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        let row = try #require(source.cursorIndex)
        try #require(source.tableView(source.table, writeRowsWith: IndexSet(integer: row), to: board))
        try #require(destination.acceptDrop(board, from: source.table, mask: .copy))
        try await waitFor { !destination.isOperating && destination.table.numberOfRows == 2 }
        #expect(browser.activePane === source)
        for name in ["0.txt", "1.txt"] {
            #expect(try Data(contentsOf: root.appending(component: name)) == Data("text".utf8))
            #expect(try Data(contentsOf: folder.appending(component: name)) == Data("text".utf8))
        }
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
