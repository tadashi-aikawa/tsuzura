import AppKit
import Quartz
import Testing
@testable import Tsuzura
import TsuzuraCore

private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var flags: [String: Bool] = [:]
    private let dataLock = NSLock()
    private var values: [String: Data] = [:]
    override func bool(forKey key: String) -> Bool { flags[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { flags[key] = value }
    override func data(forKey key: String) -> Data? { dataLock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { dataLock.withLock { values[key] = value as? Data } }
}

@MainActor
private final class RecentFileSearchFixture: RecentFileSearching {
    private var pending: CheckedContinuation<[RecentFile], Never>?
    private(set) var requests: [(home: URL, cutoff: Date)] = []
    private(set) var cancellations = 0

    func search(in home: URL, since cutoff: Date) async -> [RecentFile] {
        requests.append((home, cutoff))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { pending = $0 }
        } onCancel: {
            Task { @MainActor in
                self.cancellations += 1
                self.deliver([])
            }
        }
    }

    func deliver(_ files: [RecentFile]) {
        let completion = pending
        pending = nil
        completion?.resume(returning: files)
    }
}

@MainActor
private func withBrowser(preview: PreviewController = PreviewController(),
                         pasteboard board: NSPasteboard = .withUniqueName(),
                         visitedFolders: VisitedFolderStore = VisitedFolderStore(),
                         keyWindowCheck: ((NSWindow) -> Bool)? = nil,
                         recentFileSearch: any RecentFileSearching = RecentFileSearchFixture(),
                         _ test: @MainActor (BrowserWindowController, NSWindow) async throws -> Void) async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    for number in 0..<35 { try Data("text".utf8).write(to: root.appending(component: "\(number).txt")) }
    let fs = LocalFileSystem(trashDirectory: { _ in throw CocoaError(.featureUnsupported) },
                             recycle: { _ in throw CocoaError(.featureUnsupported) })
    defer { board.releaseGlobally() }
    let pane = PaneController(state: PaneState(directory: root, fileSystem: fs), pasteboard: board,
                              operations: PaneOperations(), home: root, visitedFolders: visitedFolders,
                              recentFileSearch: recentFileSearch)
    let browser = BrowserWindowController(pane: pane, defaults: MemoryDefaults(), preview: preview,
                                          keyWindowCheck: keyWindowCheck)
    let window = try #require(browser.window)
    try await waitFor { pane.table.numberOfRows == 35 }
    try await test(browser, window)
    #expect(!window.isVisible)
}

@Test(arguments: [false, true]) @MainActor
func cutPasteMovesOnceAndFocusesFirstSuccessfulItem(allConflicting: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board) { browser, _ in
        let source = browser.activePane
        let root = URL(filePath: source.directoryPath)
        let destination = root.appending(component: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data([7]).write(to: destination.appending(component: "0.txt"))
        if allConflicting { try Data([8]).write(to: destination.appending(component: "1.txt")) }
        let fs = LocalFileSystem(trashDirectory: { _ in throw CocoaError(.featureUnsupported) },
                                 recycle: { _ in throw CocoaError(.featureUnsupported) })
        let receiver = PaneController(state: PaneState(directory: destination, fileSystem: fs), pasteboard: board,
                                      operations: source.operations)
        _ = receiver.view
        try await waitFor { receiver.table.numberOfRows == (allConflicting ? 2 : 1) }
        _ = source.handle(key: KeyStroke("v"))
        _ = source.handle(key: KeyStroke("j"))
        _ = source.handle(key: KeyStroke("x"))
        try await waitFor { !source.isOperating }
        let clipboard = FilePasteboard(board: board)
        #expect(clipboard.cutFiles()?.map(\.url.lastPathComponent) == ["0.txt", "1.txt"])
        #expect(board.pasteboardItems?.allSatisfy { $0.string(forType: .fileURL) != nil } == true)
        let footer = try #require(receiver.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        var reloaded = false
        receiver.cursorDidChange = { reloaded = true }
        _ = receiver.handle(key: KeyStroke("p"))
        #expect(receiver.isOperating && status.stringValue == "移動中…")
        #expect(clipboard.cutFiles() == nil)
        try await waitFor { reloaded }
        #expect(receiver.previewEntry?.name == (allConflicting ? "0.txt" : "1.txt"))
        #expect(status.stringValue.contains(allConflicting ? "2件失敗" : "1件を移動しました"))
        #expect(status.stringValue.contains("「0.txt」同じ名前の項目があります。"))
        #expect(FileManager.default.fileExists(atPath: root.appending(component: "1.txt").path) == allConflicting)
        _ = receiver.handle(key: KeyStroke("p"))
        try await waitFor { status.stringValue == "クリップボードにファイルがありません" }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() == ["0.txt", "1.txt"])
        #expect(try Data(contentsOf: destination.appending(component: "0.txt")) == Data([7]))
        #expect(try Data(contentsOf: root.appending(component: "0.txt")) == Data("text".utf8))
        if !allConflicting {
            _ = source.handle(key: KeyStroke("u"))
            #expect(source.isOperating && !browser.canClose)
            _ = receiver.handle(key: KeyStroke("u"))
            #expect(!receiver.isOperating)
            try await waitFor {
                browser.canClose && source.previewEntry?.name == "1.txt" && receiver.table.numberOfRows == 1
            }
            #expect(try Data(contentsOf: root.appending(component: "1.txt")) == Data("text".utf8))
            _ = receiver.handle(key: KeyStroke("u"))
            #expect(status.stringValue == "取り消せる操作がありません")
        }
    }
}

@Test(arguments: [false, true]) @MainActor
func clipboardChangeRestoresCutRowOpacity(onReload: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board) { browser, _ in
        let pane = browser.activePane
        _ = pane.handle(key: KeyStroke("x"))
        try await waitFor { !pane.isOperating }
        @MainActor func opacity() -> CGFloat? { pane.table.rowView(atRow: 0, makeIfNecessary: true)?.alphaValue }
        #expect((opacity() ?? 1) < 1)
        board.clearContents()
        board.setString("置き換え", forType: .string)
        if onReload { pane.reload() } else { _ = pane.handle(key: KeyStroke("j")) }
        #expect(opacity() == 1)
    }
}

@Test @MainActor func undoMoveDisplaysDestinationFolderInStatus() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let fixture = root.appending(component: "fixture", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        let file = fixture.appending(component: "a.txt")
        try Data([1]).write(to: file)
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        _ = pane.handle(key: KeyStroke("g"))
        _ = pane.handle(key: KeyStroke("g"))
        try #require(pane.previewEntry?.path == fixture.path && pane.previewEntry?.isDirectory == true)
        try await runFileCommand("l", in: pane)
        try await runFileCommand("x", in: pane)
        try await runFileCommand("h", in: pane)
        try await runFileCommand("p", in: pane)
        try #require(!FileManager.default.fileExists(atPath: file.path))
        try await runFileCommand("u", in: pane)
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        #expect(pane.directoryPath == root.path)
        #expect(status.stringValue == "1件を「fixture」へ戻しました")
        #expect(try Data(contentsOf: file) == Data([1]))
    }
}

@MainActor
private func waitFor(_ ready: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while !ready(), clock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
    try #require(ready())
}

@MainActor
private func runFileCommand(_ keys: String, in pane: PaneController) async throws {
    let previous = pane.cursorDidChange
    var reloaded = false
    pane.cursorDidChange = {
        previous?()
        reloaded = true
    }
    defer { pane.cursorDidChange = previous }
    for key in keys { _ = pane.handle(key: KeyStroke(String(key))) }
    reloaded = false
    try await waitFor { reloaded && !pane.isOperating }
}

@Test(arguments: [false, true]) @MainActor
func overwrittenOrRestoredCutPastesAsCopy(restoreHistory: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        try await runFileCommand("x", in: pane)
        let count = board.changeCount
        if restoreHistory {
            let item = try #require(board.pasteboardItems?.first)
            let restored = NSPasteboardItem()
            for type in item.types {
                let data = try #require(item.data(forType: type))
                try #require(restored.setData(data, forType: type))
            }
            board.clearContents()
            try #require(board.writeObjects([restored]))
            _ = pane.handle(key: KeyStroke("j"))
        } else {
            try await runFileCommand("yy", in: pane)
        }
        #expect(board.changeCount != count)
        #expect(FilePasteboard(board: board).cutFiles() == nil)
        let row = try #require(pane.table.rowView(atRow: 0, makeIfNecessary: true))
        #expect(row.alphaValue == 1)
        try await runFileCommand("p", in: pane)
        #expect(try Data(contentsOf: root.appending(component: "0 2.txt")) == Data("text".utf8))
        #expect(try Data(contentsOf: root.appending(component: "0.txt")) == Data("text".utf8))
    }
}

@Test(arguments: ["yy", "x"], [false, true]) @MainActor
func emptyOrUnverifiableTransferClearsPreviousCut(keys: String, replaceTarget: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appending(component: "target.txt")
        if replaceTarget { try Data([1]).write(to: target) }
        try await runFileCommand("x", in: pane)
        try #require(FilePasteboard(board: board).cutFiles()?.first?.url.lastPathComponent == "0.txt")
        _ = pane.handle(key: KeyStroke("g"))
        _ = pane.handle(key: KeyStroke("g"))
        try #require(pane.previewEntry?.url.path == folder.path && pane.previewEntry?.isDirectory == true)
        try await runFileCommand("l", in: pane)
        if replaceTarget { try Data([2]).write(to: target, options: .atomic) }
        try await runFileCommand(keys, in: pane)
        #expect(board.pasteboardItems?.isEmpty != false)
        try await runFileCommand("p", in: pane)
        #expect(try Data(contentsOf: root.appending(component: "0.txt")) == Data("text".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == (replaceTarget ? ["target.txt"] : []))
    }
}

@Test(arguments: ["yy", "x", "p"]) @MainActor
func emptyFolderCommandPreservesExternalClipboardText(keys: String) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board) { browser, _ in
        let pane = browser.activePane
        let folder = URL(filePath: pane.directoryPath).appending(component: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await runFileCommand("x", in: pane)
        try #require(FilePasteboard(board: board).cutFiles()?.first?.url.lastPathComponent == "0.txt")
        board.clearContents()
        let text = "別のアプリでコピーした文字列"
        try #require(board.setString(text, forType: .string))
        let count = board.changeCount
        _ = pane.handle(key: KeyStroke("g"))
        _ = pane.handle(key: KeyStroke("g"))
        try #require(pane.previewEntry?.url.path == folder.path && pane.previewEntry?.isDirectory == true)
        try await runFileCommand("l", in: pane)
        try #require(pane.directoryPath == folder.path && pane.table.numberOfRows == 0)
        try await runFileCommand(keys, in: pane)
        #expect(board.string(forType: .string) == text)
        #expect(board.changeCount == count)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

@Test @MainActor func columnsFitClipAfterWindowDividerAndPreviewChanges() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let table = pane.table
        let scroll = try #require(table.enclosingScrollView)
        let split = try #require(window.contentView as? NSSplitView)
        @MainActor func checkColumns() {
            split.layoutSubtreeIfNeeded()
            let width = scroll.contentView.bounds.width
            #expect(table.tableColumns.reduce(0) { $0 + $1.width } <= width)
            #expect(abs(table.rect(ofColumn: 3).maxX - width) <= 1)
            #expect(table.tableColumns.allSatisfy { $0.width > 0 })
            #expect(!scroll.hasHorizontalScroller)
        }
        checkColumns()
        window.setContentSize(NSSize(width: 900, height: 380))
        checkColumns()
        split.setPosition(250, ofDividerAt: 0)
        checkColumns()
        for _ in 0..<2 {
            _ = pane.handle(key: KeyStroke("p", modifiers: .shift))
            checkColumns()
        }
        scroll.scrollerStyle = .legacy
        checkColumns()
    }
}

private final class RecordingPreviewView: QLPreviewView {
    private(set) var refreshCount = 0

    override func refreshPreviewItem() {
        refreshCount += 1
        super.refreshPreviewItem()
    }
}

@MainActor
private func checkPreviewWithMissingFileID(_ controller: PreviewController, view: RecordingPreviewView,
                                           known: FileEntry) async throws {
    try #require(known.isSameItem(as: known))
    let file = known.url
    func entryWithoutID() throws -> FileEntry {
        let values = try URL(filePath: file.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        try #require(values.fileIdentifier == nil)
        return FileEntry(url: file, isDirectory: false, values: values)
    }
    let original = try #require(view.previewItem)
    let count = view.refreshCount
    let unknown = try entryWithoutID()
    for entry in [unknown, unknown, known] {
        controller.update(entry)
        try await Task.sleep(for: .milliseconds(200))
        #expect(view.refreshCount == count)
        #expect(view.previewItem === original)
    }

    let stamp = Date(timeIntervalSince1970: 120)
    try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
    controller.update(try entryWithoutID())
    try await waitFor { view.refreshCount == count + 1 }
    try Data(repeating: 7, count: try #require(known.itemSize) + 1).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
    controller.update(try entryWithoutID())
    try await waitFor { view.refreshCount == count + 2 }
}

@Test @MainActor func reloadRefreshesChangedPreviewAndClickAllowsNavigation() async throws {
    let controller = PreviewController { RecordingPreviewView(frame: .zero, style: .compact) }
    try await withBrowser(preview: controller) { browser, window in
        let pane = browser.activePane
        let preview = browser.preview.view
        @MainActor func quickLook() -> RecordingPreviewView? { preview.subviews.compactMap { $0 as? RecordingPreviewView }.first }
        try await waitFor { quickLook()?.previewItem != nil }
        let quick = try #require(quickLook())
        let original = try #require(quick.previewItem)
        let count = quick.refreshCount
        let newFile = URL(filePath: pane.directoryPath).appending(component: "new.txt")
        try Data().write(to: newFile)
        pane.reload()
        #expect(quick.previewItem === original)
        try await waitFor { pane.table.numberOfRows == 36 }
        try await Task.sleep(for: .milliseconds(180))
        #expect(quick.previewItem === original)
        #expect(quick.refreshCount == count)

        let file = try #require(original.previewItemURL as URL?)
        let stamp = Date(timeIntervalSince1970: 60)
        let manager = FileManager.default
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        pane.reload()
        try await waitFor { quick.refreshCount == count + 1 }
        #expect(quick.previewItem === original)

        let writer = try FileHandle(forWritingTo: file)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data("追加".utf8))
        try writer.close()
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        pane.reload()
        try await waitFor { quick.refreshCount == count + 2 }
        #expect(quick.previewItem === original)
        let size = try Data(contentsOf: file).count
        try Data(repeating: 7, count: size).write(to: file, options: .atomic)
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        pane.reload()
        try await waitFor { quick.refreshCount == count + 3 }
        let known = try #require(pane.previewEntry)
        try await checkPreviewWithMissingFileID(controller, view: quick, known: known)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = NSPoint(x: quick.bounds.midX, y: quick.bounds.midY)
        let target = try #require(preview.hitTest(quick.convert(point, to: preview.superview)))
        #expect(target.isDescendant(of: quick))
        #expect(!window.makeFirstResponder(target))
        let location = quick.convert(point, to: nil)
        @MainActor func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
        target.mouseDown(with: try mouse(.leftMouseDown))
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "j",
                                                 charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38))
        window.sendEvent(down)
        #expect(pane.table.selectedRow == 1)
    }
}

@Test @MainActor func hiddenStatusSurvivesNextKeyUntilFilesAreShown() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        try Data().write(to: URL(filePath: pane.directoryPath).appending(component: ".hidden"))
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        _ = pane.handle(key: KeyStroke("."))
        try await waitFor { pane.table.numberOfRows == 35 }
        _ = pane.handle(key: KeyStroke("v"))
        #expect(status.stringValue.contains("隠しファイルを非表示") && status.stringValue.contains("選択モード"))
        _ = pane.handle(key: KeyStroke("."))
        try await waitFor { pane.table.numberOfRows == 36 }
        #expect(!status.stringValue.contains("隠しファイル"))
    }
}

@Test @MainActor func commandOReachesPaneAndReturnsToPreviousFolder() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        _ = pane.handle(key: KeyStroke("g"))
        _ = pane.handle(key: KeyStroke("g"))
        try #require(pane.previewEntry?.path == child.path)
        _ = pane.handle(key: KeyStroke("l"))
        try await waitFor { pane.directoryPath == child.path && pane.table.numberOfRows == 0 }
        let back = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "o", charactersIgnoringModifiers: "o", isARepeat: false,
                                                keyCode: 31))
        #expect(KeyStroke(event: back) == KeyStroke("o", modifiers: .command))
        window.sendEvent(back)
        try await waitFor { pane.directoryPath == root.path && pane.table.numberOfRows == 36 }
        #expect(pane.previewEntry?.path == child.path)

        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        window.sendEvent(back)
        #expect(pane.directoryPath == root.path)
        #expect(status.stringValue == "戻る先のフォルダがありません")
    }
}

@MainActor
private func pathEntryKey(in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                  characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
}

@MainActor
private func beginVisitedInput(in window: NSWindow) throws -> NSTextView {
    let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
    window.sendEvent(key)
    return try #require(window.firstResponder as? NSTextView)
}

@MainActor
private func beginRecentFileInput(in window: NSWindow) throws -> NSTextView {
    for (character, keyCode) in [("g", UInt16(5)), ("r", UInt16(15))] {
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: character, charactersIgnoringModifiers: character,
                                               isARepeat: false, keyCode: keyCode))
        window.sendEvent(key)
    }
    return try #require(window.firstResponder as? NSTextView)
}

@MainActor
private func statusField(of pane: PaneController) throws -> NSTextField {
    let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
    return try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
}

@Test @MainActor func recentFileInputFiltersByPathAndNavigatesToTheFileWithBackHistory() async throws {
    let search = RecentFileSearchFixture()
    try await withBrowser(recentFileSearch: search) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let note = folder.appending(component: "notes.txt")
        let guide = folder.appending(component: "guide.txt")
        for file in [note, guide] { try Data().write(to: file) }

        let editor = try beginRecentFileInput(in: window)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == "最近のファイルを絞り込む")
        #expect(editor.string.isEmpty)
        let status = try statusField(of: pane)
        #expect(status.stringValue == "検索中…")
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.isOperating)
        try await waitFor { search.requests.count == 1 }
        #expect(search.requests.first?.home.path == root.path)

        let now = Date()
        search.deliver([
            RecentFile(path: note.path, modificationDate: now.addingTimeInterval(-5), kind: .file),
            RecentFile(path: guide.path, modificationDate: now, kind: .file),
        ])
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        try await waitFor { table.numberOfRows == 2 }
        #expect(list.selectedRow == 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let first = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)
        let modified = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(first.stringValue == "~/Work/guide.txt")
        #expect(modified.stringValue == now.formatted(date: .numeric, time: .shortened))
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.selectedRow == 1)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(list.selectedRow == 1 && editor.string.isEmpty)
        for (key, character, keyCode, row) in [("p", "\u{10}", 35, 0), ("n", "\u{e}", 45, 1)] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: character, charactersIgnoringModifiers: key,
                                                       isARepeat: false, keyCode: UInt16(keyCode)))
            if !window.performKeyEquivalent(with: event) { editor.keyDown(with: event) }
            #expect(list.selectedRow == row)
        }

        editor.insertText("work notes", replacementRange: editor.selectedRange())
        #expect(table.numberOfRows == 1)
        #expect(list.selectedRow == 0)
        #expect(search.requests.count == 1)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.path == note.path }
        #expect(window.firstResponder === pane.table)

        let back = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "o", charactersIgnoringModifiers: "o",
                                                isARepeat: false, keyCode: 31))
        window.sendEvent(back)
        try await waitFor { pane.directoryPath == root.path }
    }
}

@Test @MainActor func recentFileInputReportsMissingFileAndUnmatchedFilterWithoutClosing() async throws {
    let search = RecentFileSearchFixture()
    try await withBrowser(recentFileSearch: search) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let removed = root.appending(component: "removed.txt")
        let editor = try beginRecentFileInput(in: window)
        try await waitFor { search.requests.count == 1 }
        search.deliver([RecentFile(path: removed.path, modificationDate: Date(), kind: .file)])
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { list.selectedRow == 0 }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let status = try statusField(of: pane)
        try await waitFor { status.stringValue == "ファイルが見つかりません" }
        #expect(window.firstResponder === editor)
        #expect(pane.directoryPath == root.path)

        editor.insertText("unmatched", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(status.stringValue == "一致するファイルがありません")
        #expect(window.firstResponder === editor)
    }
}

@Test(arguments: [false, true]) @MainActor
func leavingRecentFileInputStopsSearchAndReopeningStartsFresh(switchToPath: Bool) async throws {
    let search = RecentFileSearchFixture()
    try await withBrowser(keyWindowCheck: { _ in true }, recentFileSearch: search) { browser, window in
        let pane = browser.activePane
        let editor = try beginRecentFileInput(in: window)
        try await waitFor { search.requests.count == 1 }
        if switchToPath {
            let commandL = try pathEntryKey(in: window)
            #expect(window.performKeyEquivalent(with: commandL))
            try await waitFor { search.cancellations == 1 }
            #expect(window.firstResponder === editor)
            #expect(editor.string == pane.directoryPath + "/")
            #expect(editor.selectedRange().length == editor.string.utf16.count)
        }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await waitFor { search.cancellations == 1 }
        #expect(window.firstResponder === pane.table)

        _ = try beginRecentFileInput(in: window)
        try await waitFor { search.requests.count == 2 }
        search.deliver([])
        let status = try statusField(of: pane)
        try await waitFor { status.stringValue == "最近のファイルが見つかりません" }
    }
}

@MainActor
private func visitFixtureFolder(_ folder: URL, from pane: PaneController) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data().write(to: folder.appending(component: "marker.txt"))
    pane.reload()
    try await waitFor { pane.table.numberOfRows == 36 }
    _ = pane.handle(key: KeyStroke("g"))
    _ = pane.handle(key: KeyStroke("g"))
    try #require(pane.previewEntry?.url.path == folder.path)
    _ = pane.handle(key: KeyStroke("l"))
    try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.name == "marker.txt" }
}

@Test @MainActor func visitedInputFiltersRecordedFoldersAndNavigatesWithBackHistory() async throws {
    let visits = VisitedFolderStore()
    try await withBrowser(visitedFolders: visits) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Alpha", directoryHint: .isDirectory)
        try await visitFixtureFolder(folder, from: pane)
        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == root.path }
        let other = root.appending(component: "Beta", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        visits.record(other.path)

        let editor = try beginVisitedInput(in: window)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == "以前に開いたフォルダを絞り込む")
        #expect(editor.string.isEmpty)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let candidates = try #require(list.documentView as? NSTableView)
        #expect(candidates.numberOfRows == 2)
        #expect(list.selectedRow == 0)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.selectedRow == 1)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(list.selectedRow == 1 && editor.string.isEmpty)
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.isOperating)

        editor.insertText("alp", replacementRange: editor.selectedRange())
        #expect(candidates.numberOfRows == 1)
        #expect(list.selectedRow == 0)
        let label = try #require(candidates.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(label.stringValue == "~/Alpha")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && window.firstResponder === pane.table }
        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == root.path }
        let reopened = try beginVisitedInput(in: window)
        reopened.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
        #expect(pane.directoryPath == root.path)
    }
}

@Test @MainActor func visitedInputDropsMissingFolderAndKeepsTheEditorOpen() async throws {
    let visits = VisitedFolderStore()
    try await withBrowser(visitedFolders: visits) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let missing = root.appending(component: "missing", directoryHint: .isDirectory)
        visits.record(missing.path)
        let editor = try beginVisitedInput(in: window)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        try await waitFor { status.stringValue == "フォルダが見つかりません" }
        #expect(window.firstResponder === editor)
        #expect(pane.directoryPath == root.path)
        #expect(visits.candidates(matching: "", excluding: root.path, home: root.path).isEmpty)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(status.stringValue == "一致するフォルダがありません")
        #expect(window.makeFirstResponder(pane.table))
        let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        try await waitFor { !field.isEditable }
        #expect(pane.directoryPath == root.path)
    }
}

@Test @MainActor func visitedFoldersAreRestoredFromTheInjectedDefaults() async throws {
    let defaults = MemoryDefaults()
    let visits = await VisitedFolderStore.load(defaults: defaults)
    try await withBrowser(visitedFolders: visits) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Saved", directoryHint: .isDirectory)
        try await visitFixtureFolder(folder, from: pane)
        await visits.flush()

        let restored = await VisitedFolderStore.load(defaults: defaults)
        try await withBrowser(visitedFolders: restored) { reopened, window in
            let editor = try beginVisitedInput(in: window)
            editor.insertText("sav", replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { reopened.activePane.directoryPath == folder.path }
        }
    }
}

@Test @MainActor func visitedFolderStorageSkipsUnreadableEntriesAndKeepsTheOthersOnSave() async {
    let defaults = MemoryDefaults()
    let data = Data("""
        {"entries":[
          {"path":"/saved/First","count":2,"lastOpened":100},
          {"path":"/saved/Broken","count":"two","lastOpened":100},
          null,
          {"path":"/saved/Second","count":1,"lastOpened":101}
        ]}
        """.utf8)
    defaults.set(data, forKey: "visitedFolders")
    let visits = await VisitedFolderStore.load(defaults: defaults)
    let candidates = visits.candidates(matching: "", excluding: "/", home: "/saved")
    #expect(candidates.map(\.displayPath) == ["~/First", "~/Second"])
    visits.record("/saved/Third")
    await visits.flush()
    let reopened = await VisitedFolderStore.load(defaults: defaults)
    let saved = reopened.candidates(matching: "", excluding: "/", home: "/saved")
    #expect(saved.map(\.displayPath) == ["~/Third", "~/First", "~/Second"])
}

@Test @MainActor func visitedFolderStorageStartsEmptyWhenTheWholeValueIsUnreadable() async {
    let defaults = MemoryDefaults()
    defaults.set(Data(#"{"entries":"broken"}"#.utf8), forKey: "visitedFolders")
    let visits = await VisitedFolderStore.load(defaults: defaults)
    #expect(visits.candidates(matching: "", excluding: "/", home: "/saved").isEmpty)
}

@Test @MainActor func commandLSwitchesVisitedInputAndRestoresPathCompletionAppearance() async throws {
    let visits = VisitedFolderStore()
    try await withBrowser(visitedFolders: visits) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let parentName = String(repeating: "long-parent-", count: 16)
        let folder = root.appending(path: parentName + "/EndFolder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        visits.record(folder.path)
        let editor = try beginVisitedInput(in: window)
        editor.insertText("End", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        let visited = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(visited.stringValue.hasSuffix("/EndFolder"))
        #expect(visited.lineBreakMode == .byTruncatingHead)

        window.sendEvent(try pathEntryKey(in: window))
        #expect(window.firstResponder === editor)
        #expect(editor.string == root.path + "/")
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == nil)
        try await waitFor { !list.isHidden }
        let completion = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(completion.stringValue == parentName)
        #expect(completion.lineBreakMode == .byTruncatingTail)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func commandLKeyEquivalentKeepsTheEditorWhenSwitchingModesAndSelectingAll() async throws {
    var isKeyWindow = false
    try await withBrowser(keyWindowCheck: { _ in isKeyWindow }) { browser, window in
        let pane = browser.activePane
        let directoryPath = pane.directoryPath
        let editor = try beginVisitedInput(in: window)
        let commandL = try pathEntryKey(in: window)
        #expect(!window.performKeyEquivalent(with: commandL))
        #expect(editor.string.isEmpty)

        isKeyWindow = true
        #expect(window.performKeyEquivalent(with: commandL))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        try #require(window.firstResponder === editor)
        #expect(editor.string == directoryPath + "/")
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))

        editor.insertText("alp", replacementRange: editor.selectedRange())
        try #require(editor.selectedRange().length == 0)
        #expect(window.performKeyEquivalent(with: commandL))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(window.firstResponder === editor)
        #expect(editor.string == "alp")
        #expect(editor.selectedRange() == NSRange(location: 0, length: 3))
        #expect(pane.directoryPath == directoryPath)
    }
}

@Test @MainActor func commandLSelectsCurrentPathAndEnterNavigatesAndRecordsHistory() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "別 フォルダ", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        _ = pane.handle(key: KeyStroke("j"))
        _ = pane.handle(key: KeyStroke("v"))
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.string == root.path + "/")
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))

        editor.insertText("~/別 フォルダ/", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == child.path && window.firstResponder === pane.table }
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        #expect(status.stringValue.isEmpty)
        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == root.path && pane.previewEntry?.name == "1.txt" }
    }
}

@Test @MainActor func pathEntryTurnsOnHiddenFilesAndKeepsFocusAfterReload() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["0.txt", ".ガイド.txt", ".another.txt"] {
            try Data().write(to: folder.appending(component: name))
        }
        _ = pane.handle(key: KeyStroke("."))
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(folder.path + "/.ガイド.txt".decomposedStringWithCanonicalMapping, replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.name == ".ガイド.txt" }
        #expect(pane.table.numberOfRows == 3)
        #expect(window.firstResponder === pane.table)
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        #expect(status.stringValue.isEmpty)
        try Data().write(to: folder.appending(component: ".later"))
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 4 }
        #expect(pane.previewEntry?.name == ".ガイド.txt")
    }
}

@Test @MainActor func pathEntryMissingPathStaysOpenAndEscapeOrFocusLossCancels() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = pane.directoryPath
        let file = URL(filePath: root).appending(component: "0.txt")
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.isOperating)
        #expect(FileManager.default.fileExists(atPath: file.path))
        editor.insertText("存在しない", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        try await waitFor { status.stringValue == "フォルダが見つかりません" }
        #expect(pane.directoryPath == root)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange().length == 0)
        window.sendEvent(try pathEntryKey(in: window))
        #expect(editor.string == "存在しない")
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
        #expect(pane.directoryPath == root)

        let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 1, clickCount: 1, pressure: 1))
        field.mouseDown(with: click)
        #expect(field.isEditable && field.currentEditor() === window.firstResponder)
        #expect(window.makeFirstResponder(pane.table))
        try await waitFor { !field.isEditable }
        #expect(pane.directoryPath == root)
    }
}

@Test @MainActor func pathEntryCompletesAndSelectsCandidatesWithTabArrowsAndControlKeys() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        for name in ["Project 10", "Project 2"] {
            try FileManager.default.createDirectory(at: root.appending(component: name), withIntermediateDirectories: false)
        }
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("pro", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        try await waitFor { editor.string == "Project " && !list.isHidden }
        let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(list.frame.width == field.frame.width)
        #expect(list.frame.maxY == field.frame.minY)

        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(editor.string == "Project 2")
        #expect(list.selectedRow == 0)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(editor.string == "Project 10")
        #expect(list.selectedRow == 1)
        for (key, character, keyCode, expected) in [("p", "\u{10}", 35, "Project 2"), ("n", "\u{e}", 45, "Project 10")] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: character, charactersIgnoringModifiers: key,
                                                       isARepeat: false, keyCode: UInt16(keyCode)))
            editor.keyDown(with: event)
            #expect(editor.string == expected)
        }
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(editor.string == "Project 10/")
        #expect(list.isHidden)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func pathEntryQueuesArrowAndReusesParentListingUntilItCloses() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let stage = root.appending(component: "Stage", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: stage.appending(component: "Path Alpha"), withIntermediateDirectories: true)
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("Stage/p", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try await waitFor { editor.string == "Stage/Path Alpha" }

        try manager.createDirectory(at: stage.appending(component: "Path Beta"), withIntermediateDirectories: false)
        editor.insertText("Stage/pa", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(editor.string == "Stage/Path Alpha/")
        editor.insertText("Stage/p", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(editor.string == "Stage/Path Alpha/")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        window.sendEvent(try pathEntryKey(in: window))
        let reopened = try #require(window.firstResponder as? NSTextView)
        reopened.insertText("Stage/p", replacementRange: reopened.selectedRange())
        reopened.doCommand(by: #selector(NSResponder.insertTab(_:)))
        try await waitFor { reopened.string == "Stage/Path " }
        reopened.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func appActivationRefreshesCurrentAndPreviouslyListedPathCompletions() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let stage = root.appending(component: "Stage", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: stage.appending(component: "Path Alpha"), withIntermediateDirectories: true)
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let candidates = try #require(list.documentView as? NSTableView)
        editor.insertText("Sta", replacementRange: editor.selectedRange())
        try await waitFor { candidates.numberOfRows == 1 }
        editor.insertText("Stage/Pa", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await waitFor { candidates.numberOfRows == 1 }

        try manager.createDirectory(at: stage.appending(component: "Path Beta"), withIntermediateDirectories: false)
        try manager.createDirectory(at: root.appending(component: "Stage 2"), withIntermediateDirectories: false)
        pane.applicationDidBecomeActive()
        try await waitFor { candidates.numberOfRows == 2 }
        #expect(window.firstResponder === editor)
        #expect(editor.string == "Stage/Pa")
        editor.insertText("Sta", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await waitFor { candidates.numberOfRows == 2 }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func appActivationCompletesThePathCurrentlyInTheEditor() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        for name in ["Project 2", "Project 10"] {
            try FileManager.default.createDirectory(at: root.appending(component: name), withIntermediateDirectories: false)
        }
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        editor.insertText("pro", replacementRange: editor.selectedRange())
        try await waitFor { !list.isHidden }
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try #require(editor.string == "Project 10")

        pane.applicationDidBecomeActive()
        try await waitFor { !list.isHidden }
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(editor.string == "Project 10/")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func enteringFilePathClearsRangeSelectionWithinSameFolder() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        _ = pane.handle(key: KeyStroke("v"))
        _ = pane.handle(key: KeyStroke("j"))
        let row = try #require(pane.table.rowView(atRow: 0, makeIfNecessary: true))
        #expect(row.backgroundColor != .clear)
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("1.txt", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { window.firstResponder === pane.table && pane.previewEntry?.name == "1.txt" }
        for index in 0...1 {
            let row = try #require(pane.table.rowView(atRow: index, makeIfNecessary: true))
            #expect(row.backgroundColor == .clear)
        }
    }
}

@Test @MainActor func longPathDisplayStaysOnOneLineAndEditorGetsEntirePath() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: String(repeating: "long-name-", count: 14) + "end", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(folder.path, replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path }
        let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        #expect(field.usesSingleLineMode)
        #expect(field.lineBreakMode == .byTruncatingHead)
        #expect(field.stringValue == folder.path)
        window.sendEvent(try pathEntryKey(in: window))
        let reopened = try #require(window.firstResponder as? NSTextView)
        #expect(reopened.string == folder.path + "/")
        #expect(reopened.selectedRange().length == reopened.string.utf16.count)
        reopened.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func pathEntryLeavesCommandsToIMEWhileTextIsMarked() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        editor.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
                        #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveUp(_:)),
                        #selector(NSResponder.moveDown(_:))] {
            #expect(!pane.control(field, textView: editor, doCommandBy: command))
        }
        #expect(window.firstResponder === editor)
        editor.unmarkText()
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
    }
}

@Test @MainActor func pathEntryOpensUnreadableFolderAndDisplaysReadError() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let denied = URL(filePath: pane.directoryPath).appending(component: "denied", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: denied, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o300])
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("denied", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor {
            pane.view.subviews.compactMap { $0 as? NSTextField }
                .contains { !$0.isHidden && $0.stringValue.hasPrefix("このフォルダは読めません。") }
        }
        #expect(pane.directoryPath == denied.path)
    }
}

@Test @MainActor func searchEmphasizesCursorAndDarkRangeTextIsLegible() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        window.appearance = NSAppearance(named: .darkAqua)
        _ = pane.handle(key: KeyStroke("v"))
        _ = pane.handle(key: KeyStroke("j"))
        let row = try #require(pane.table.rowView(atRow: 0, makeIfNecessary: true))
        let label = try #require(pane.table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        let textColor = try #require(label.textColor)
        #expect(!row.isSelected)
        var colors: [NSColor] = []
        row.effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = [pane.table.backgroundColor, row.backgroundColor, textColor].compactMap { $0.usingColorSpace(.sRGB) }
        }
        try #require(colors.count == 3)
        func rgb(_ color: NSColor) -> [CGFloat] { [color.redComponent, color.greenComponent, color.blueComponent] }
        func over(_ color: NSColor, _ background: [CGFloat]) -> [CGFloat] {
            zip(rgb(color), background).map { $0 * color.alphaComponent + $1 * (1 - color.alphaComponent) }
        }
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let background = over(colors[1], rgb(colors[0]))
        let contrast = (luminance(over(colors[2], background)) + 0.05) / (luminance(background) + 0.05)
        print("ダークの範囲選択行の文字コントラスト", String(format: "%.2f:1", contrast))
        #expect(contrast >= 4.5)
        _ = pane.handle(key: KeyStroke("/"))
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.accessibilityLabel() == "名前を検索")
        let cursor = try #require(pane.table.rowView(atRow: pane.table.selectedRow, makeIfNecessary: true))
        #expect(cursor.isEmphasized)
        editor.insertText("20.txt", replacementRange: editor.selectedRange())
        let match = try #require(pane.table.rowView(atRow: pane.table.selectedRow, makeIfNecessary: true))
        #expect(match.isEmphasized)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
    }
}
