import AppKit
import Quartz
import Testing
@testable import Tsuzura
@testable import TsuzuraCore
import UniformTypeIdentifiers

final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    var doubleClickAction: String?
    override func string(forKey key: String) -> String? {
        key == "AppleActionOnDoubleClick" ? doubleClickAction : dataLock.withLock { values[key] as? String }
    }
    private var flags: [String: Bool] = [:]
    private let dataLock = NSLock()
    private var values: [String: Any] = [:]
    override func bool(forKey key: String) -> Bool { flags[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { flags[key] = value }
    func storedFlag(forKey key: String) -> Bool? { flags[key] }
    override func object(forKey key: String) -> Any? { dataLock.withLock { values[key] } }
    override func set(_ value: Double, forKey key: String) { dataLock.withLock { values[key] = value } }
    override func data(forKey key: String) -> Data? { dataLock.withLock { values[key] as? Data } }
    override func set(_ value: Any?, forKey key: String) { dataLock.withLock { values[key] = value } }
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

@Test(.enabled(if: GitWorktree.executable() != nil), arguments: ["Ctrl+J", "⌘J", "Git"], ["e", "z", "f", "r"])
@MainActor func quickSwitchFromEditorOrGit(sourceKey: String, key: String) async throws {
    let git = sourceKey == "Git"
    let visits = VisitedFolderStore()
    let search = RecentFileSearchFixture()
    try await withBrowser(fixtureExtension: "txt", visitedFolders: visits, keyWindowCheck: { _ in true },
                          recentFileSearch: search) { browser, window in
        let root = try repository(browser.activePane)
        let folder = root.appending(component: "訪問先", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appending(component: "target.txt")
        try Data("target".utf8).write(to: target)
        visits.record(folder.path)
        browser.activePane.operations.editorHistory.record(target.path)
        if git {
            _ = try await openGraph(browser, window)
        } else {
            try sendEditorKeys("l", in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
            try sendEditorKeys("x", in: window)
        }
        let source = browser.activePane
        let count = browser.panes.count
        let selected = source.gitView?.state.selection
        for confirm in [false, true] {
            if !git {
                if sourceKey == "⌘J" {
                    let event = try editorKeyEvent("j", .command, "j", in: window)
                    try #require(window.performKeyEquivalent(with: event))
                } else {
                    window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
                }
                #expect(try status(source).contains(sourceKey))
            }
            try sendEditorKeys(key, in: window)
            let input = try #require(window.firstResponder as? NSTextView)
            try #require(input.isFieldEditor && source.isChoosingLocation)
            window.sendEvent(try editorKeyEvent(key, [], key, isARepeat: true, in: window))
            #expect(input.string.isEmpty)
            if key == "e" {
                try await waitFor { search.requests.count == (confirm ? 2 : 1) }
                search.deliver([RecentFile(path: target.path, modificationDate: Date(), kind: .file)])
            }
            input.insertText(key == "z" ? "訪問" : "target", replacementRange: input.selectedRange())
            try await waitFor { source.selectedLocationPreview?.entry.path == (key == "z" ? folder.path : target.path) }
            #expect(browser.preview.view.window === window && browser.panes.count == count)
            if !confirm {
                try sendEditorKeys("\u{1b}", in: window)
                #expect(!source.isChoosingLocation && window.firstResponder === source.preferredResponder)
                #expect(browser.panes.count == count && browser.preview.view.window == nil)
            }
        }
        if !git {
            // 入力中に別ペインでファイルが増えた場合、元のタブの一覧にも反映する。
            try Data().write(to: root.appending(component: "created.txt"))
            source.reloadAfterOperation(focus: nil, removed: [])
        }
        try sendEditorKeys("\r", in: window)
        try await waitFor { browser.activePane.directoryPath == folder.path && !browser.activePane.isLoading }
        #expect(browser.panes.count == count + 1 && browser.activePane.gitView == nil)
        #expect(browser.activePane.fileEditor?.file.url.path == (key == "z" ? nil : target.path))
        if key != "z" { #expect(browser.activePane.previewEntry?.path == target.path) }
        try sendEditorKeys("gT", in: window)
        #expect(browser.activePane === source && window.firstResponder === source.preferredResponder)
        if git { #expect(source.gitView?.state.selection == selected) }
        else {
            #expect(source.editorDirty && source.fileEditor?.model.text == "ext")
            try await waitFor { !source.isLoading }
            let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(source.table.numberOfRows == entries.count)
        }
    }
}

@Test @MainActor func quickSwitchCancelsUnknownKeysAndReusesTheCurrentEditor() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        for key in ["x", "\u{1b}"] {
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys(key, in: window)
            #expect(!pane.awaitingPrefixKey && !pane.isChoosingLocation && !pane.editorDirty)
        }
        try sendEditorKeys("x", in: window)
        window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
        try sendEditorKeys("r\r", in: window)
        try await waitFor { !pane.isChoosingLocation }
        #expect(window.firstResponder === editor.textView && browser.panes.count == 1)
        #expect(editor.model.text == "ext" && pane.editorDirty)
        window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
        pane.cancelPendingKeys()
        try sendEditorKeys("u", in: window)
        #expect(editor.model.text == "text")
    }
}

@MainActor
func recordUnexpectedHide() {
    Issue.record("テスト中にアプリを隠す操作が呼ばれました")
}

@MainActor
func withBrowser(preview: PreviewController = PreviewController { nil },
                         fixtureExtension: String = "rtf",
                         window testWindow: BrowserWindow? = nil, defaults: UserDefaults? = nil,
                         startupVisibleFrame: NSRect? = nil,
                         deferTitleBarDrawing: Bool = false,
                         pasteboard board: NSPasteboard = .withUniqueName(),
                         visitedFolders: VisitedFolderStore = VisitedFolderStore(),
                         keyWindowCheck: ((NSWindow) -> Bool)? = nil,
                         recentFileSearch: any RecentFileSearching = RecentFileSearchFixture(),
                         descendantSearch: DescendantSearch = DescendantSearch(),
                         iconLoader: FileIconLoader = .shared,
                         gitStatusLoader: GitStatusLoader = .shared,
                         fileSystem: LocalFileSystem = LocalFileSystem(trashDirectory: { _ in throw CocoaError(.featureUnsupported) },
                                                                      recycle: { _ in throw CocoaError(.featureUnsupported) }),
                         hide: @escaping @MainActor () -> Void = recordUnexpectedHide,
                         _ test: @MainActor (BrowserWindowController, NSWindow) async throws -> Void) async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    for number in 0..<35 { try Data("text".utf8).write(to: root.appending(component: "\(number).\(fixtureExtension)")) }
    defer { board.releaseGlobally() }
    let pane = PaneController(state: PaneState(directory: root, fileSystem: fileSystem), pasteboard: board,
                              operations: PaneOperations(), home: root, visitedFolders: visitedFolders,
                              recentFileSearch: recentFileSearch, descendantSearch: descendantSearch,
                              iconLoader: iconLoader, gitStatusLoader: gitStatusLoader)
    pane.openExternally = { _ in Issue.record("テスト中に既定のアプリで開く操作が呼ばれました") }
    preview.updateDelay = .milliseconds(10)
    let browser = BrowserWindowController(pane: pane, defaults: defaults ?? MemoryDefaults(), preview: preview,
                                          keyWindowCheck: keyWindowCheck, window: testWindow ?? BrowserWindow(),
                                          startupVisibleFrame: startupVisibleFrame, warmUpPreviewOnFirstDraw: deferTitleBarDrawing)
    browser.hideApplication = hide
    let window = try #require(browser.window)
    if deferTitleBarDrawing {
        // 一覧を待つ間のAppKitの自動描画を止め、テストがdisplay()する時点を最初の描画にする。
        let content = try #require(window.contentView)
        let titleBar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        titleBar.isHidden = true
    }
    try await waitFor { pane.table.numberOfRows == 35 }
    // 非表示のウィンドウでは一覧が届いても列幅が未確定のことがある。
    // 幅0で名前の入力を始めると、初回レイアウトでAppKitが編集を終了する。
    window.contentView?.layoutSubtreeIfNeeded()
    try await test(browser, window)
    #expect(!window.isVisible)
}

let roomyVisibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)

@MainActor
func resizeWindowAsUser(_ browser: BrowserWindowController, window: NSWindow, to frame: NSRect) {
    browser.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: window))
    window.setFrame(frame, display: false)
    browser.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
}

@Test @MainActor func configuredAppearanceUpdatesTheExistingBrowserWindow() async throws {
    try await withBrowser { browser, window in
        let original = NSApp.appearance
        defer { NSApp.appearance = original }
        for (mode, name) in [(TsuzuraConfig.Appearance.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
            TsuzuraApp.applyAppearance(mode)
            #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name)
            #expect(browser.preview.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name)
        }
        TsuzuraApp.applyAppearance(.system)
        #expect(NSApp.appearance == nil)
    }
}

@Test @MainActor func browserStartsAtTheDefaultWindowSizeWithTheUsualPreviewSplit() async throws {
    try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
        #expect(window.frame.size == NSSize(width: 1120, height: 700))
        #expect(roomyVisibleFrame.contains(window.frame))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(browser.preview.view.frame.width - 1120 * 0.4) <= 2)
    }
}

@Test @MainActor func togglingPreviewRepeatedlyPreservesTheDividerPosition() async throws {
    try await withBrowser(preview: PreviewController { nil }, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        let preview = browser.preview.view
        let split = try #require(preview.superview as? NSSplitView)
        split.setPosition(650, ofDividerAt: 0)
        let width = preview.frame.width
        for _ in 0..<3 {
            try sendEditorKey("P", code: 35, modifiers: .shift, in: window)
            #expect(preview.superview == nil)
            try sendEditorKey("P", code: 35, modifiers: .shift, in: window)
            #expect(preview.superview === split && preview.frame.width == width)
        }
    }
}

private enum PreviewAtQuit: CaseIterable {
    case visible, hiddenByKey, hiddenByEditor
}

@Test(arguments: PreviewAtQuit.allCases) @MainActor
private func quittingRestoresTheLastPreviewFraction(_ state: PreviewAtQuit) async throws {
    let defaults = MemoryDefaults()
    var fraction: CGFloat = 0
    try await withBrowser(defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        let preview = browser.preview.view
        let split = try #require(preview.superview as? NSSplitView)
        split.setPosition(810, ofDividerAt: 0)
        fraction = preview.frame.width / (split.bounds.width - split.dividerThickness)
        try #require(fraction < 0.3)
        switch state {
        case .visible: break
        case .hiddenByKey: try sendEditorKey("P", code: 35, modifiers: .shift, in: window)
        case .hiddenByEditor:
            try sendEditorKey("\r", code: 36, in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
        }
        #expect((preview.superview != nil) == (state == .visible))
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) == nil)
        let delegate = AppDelegate(browser: browser)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) as? Double == Double(fraction))
    }
    let smaller = NSRect(x: 0, y: 0, width: 853, height: 600)
    try await withBrowser(defaults: defaults, startupVisibleFrame: smaller) { browser, window in
        if state == .hiddenByKey {
            #expect(!browser.preview.isViewLoaded)
            try sendEditorKey("P", code: 35, modifiers: .shift, in: window)
        }
        let preview = browser.preview.view
        let split = try #require(preview.superview as? NSSplitView)
        #expect(abs(preview.frame.width - (split.bounds.width - split.dividerThickness) * fraction) <= 0.5)
    }
}

@Test(arguments: [nil, 0.2, 0.4, 0.7]) @MainActor
func resizingAndTogglingPreviewPreserveTheUnroundedFraction(_ fraction: Double?) async throws {
    let defaults = MemoryDefaults()
    if let fraction { defaults.set(fraction, forKey: BrowserWindowController.previewFractionKey) }
    try await withBrowser(defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        // 起動時に復元した値を保存し直したか、未設定のままかを区別する。
        defaults.set(nil, forKey: BrowserWindowController.previewFractionKey)
        let preview = browser.preview.view
        let split = try #require(preview.superview as? NSSplitView)
        let original = preview.frame.width
        for width in [420, 827, 828, 829, 1120] {
            window.setContentSize(NSSize(width: width, height: 500))
            if width == 420 && fraction == 0.2 { #expect(preview.frame.width == 140) }
            if width == 420 && fraction == 0.7 { #expect(split.arrangedSubviews[0].frame.width == 220) }
            try sendEditorKey("P", code: 35, modifiers: .shift, in: window)
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) as? Double == fraction)
            try sendEditorKey("P", code: 35, modifiers: .shift, in: window)
        }
        #expect(preview.frame.width == original)
    }
}

@Test @MainActor func invalidPreviewFractionsUseTheDefaultSplit() async throws {
    for value: Any in ["0.7", Double.nan, Double.infinity, -0.1, 0.0, 1.0, 1.1] {
        let defaults = MemoryDefaults()
        defaults.set(value, forKey: BrowserWindowController.previewFractionKey)
        try await withBrowser(defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, _ in
            let preview = browser.preview.view
            let split = try #require(preview.superview as? NSSplitView)
            #expect(abs(preview.frame.width - (split.bounds.width - split.dividerThickness) * 0.4) <= 0.5)
        }
    }
}

@Test @MainActor func restoredWindowDrawsTheFileListAndPreviewBelowTheTitleBar() async throws {
    let restoredSize = NSSize(width: 1140, height: 700)
    let defaults = MemoryDefaults()
    defaults.set(try JSONEncoder().encode(restoredSize), forKey: BrowserWindowController.windowSizeKey)
    try await withBrowser(preview: PreviewController { nil }, defaults: defaults,
                          startupVisibleFrame: roomyVisibleFrame) { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        try #require(window.frame.size == restoredSize && window.title == "~")
        let frameView = try #require(window.contentView?.superview)
        frameView.layoutSubtreeIfNeeded()
        let table = browser.activePane.table
        try #require(table.selectedRow >= 0)
        let cursorRow = table.rect(ofRow: table.selectedRow)
        let cursorPoint = table.convert(NSPoint(x: cursorRow.midX, y: cursorRow.midY), to: frameView)
        let preview = browser.preview.view
        let previewPoint = preview.convert(NSPoint(x: preview.bounds.midX, y: preview.bounds.maxY - 20), to: frameView)

        let bounds = frameView.bounds
        let bitmap = try #require(frameView.bitmapImageRepForCachingDisplay(in: bounds))
        // ウィンドウ全体を描画し、タイトルバーとその下のビューが重なる不具合を検出する。
        frameView.cacheDisplay(in: bounds, to: bitmap)
        func pixel(at point: NSPoint) throws -> NSColor {
            let x = Int((point.x - bounds.minX) / bounds.width * CGFloat(bitmap.pixelsWide))
            let y = Int((bounds.maxY - point.y) / bounds.height * CGFloat(bitmap.pixelsHigh))
            return try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }
        let cursor = try pixel(at: cursorPoint)
        #expect(cursor.greenComponent > cursor.redComponent + 0.15)
        let previewBackground = try pixel(at: previewPoint)
        #expect(abs(previewBackground.redComponent - 245.0 / 255) < 0.015)
    }
}

private enum StartupWindowSize: CaseIterable {
    case defaultOnSmallDisplay, visibleFrameBelowMinimum, malformed, narrowerThanMinimum, shorterThanMinimum, legacyHeight, oversized
}

@Test(arguments: StartupWindowSize.allCases) @MainActor
private func startupFitsTheWindowSizeToTheVisibleFrame(_ scenario: StartupWindowSize) async throws {
    let defaults = MemoryDefaults()
    let smallDisplay = NSRect(x: 50, y: 60, width: 960, height: 620)
    let visibleFrame = switch scenario {
    case .defaultOnSmallDisplay, .oversized: smallDisplay
    case .visibleFrameBelowMinimum: NSRect(x: 100, y: 80, width: 400, height: 180)
    default: roomyVisibleFrame
    }
    let data: Data? = switch scenario {
    case .defaultOnSmallDisplay, .visibleFrameBelowMinimum: nil
    case .malformed: Data("{\"width\":900}".utf8)
    case .narrowerThanMinimum: try JSONEncoder().encode(NSSize(width: 419, height: 600))
    case .shorterThanMinimum: try JSONEncoder().encode(NSSize(width: 900, height: 199))
    case .legacyHeight: try JSONEncoder().encode(NSSize(width: 900, height: 200))
    case .oversized: try JSONEncoder().encode(NSSize(width: 1800, height: 500))
    }
    defaults.set(data, forKey: BrowserWindowController.windowSizeKey)
    try await withBrowser(defaults: defaults, startupVisibleFrame: visibleFrame) { browser, window in
        let expected = switch scenario {
        case .defaultOnSmallDisplay: visibleFrame.size
        case .visibleFrameBelowMinimum: window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
        case .oversized: NSSize(width: 960, height: 500)
        case .legacyHeight: NSSize(width: 900, height: 226)
        default: NSSize(width: 1120, height: 700)
        }
        #expect(window.frame.size == expected)
        #expect(window.frame.midX == visibleFrame.midX && window.frame.midY == visibleFrame.midY)
        resizeWindowAsUser(browser, window: window, to: window.frame)
        browser.saveWindowState()
        #expect(defaults.data(forKey: BrowserWindowController.windowSizeKey) == data)
    }
}

@Test @MainActor func quittingSavesTheWindowSizeAndTheNextLaunchRestoresIt() async throws {
    let defaults = MemoryDefaults()
    let adjusted = NSRect(x: 80, y: 90, width: 920, height: 580)
    try await withBrowser(defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        resizeWindowAsUser(browser, window: window, to: adjusted)
        let delegate = AppDelegate(browser: browser)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        let data = try #require(defaults.data(forKey: BrowserWindowController.windowSizeKey))
        #expect(try JSONDecoder().decode(NSSize.self, from: data) == adjusted.size)
        #expect(defaults.string(forKey: BrowserWindowController.lastDirectoryKey) == browser.activePane.directoryPath)
    }
    try await withBrowser(defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        #expect(window.frame.size == adjusted.size && window.frame.origin != adjusted.origin)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(browser.preview.view.frame.width - adjusted.width * 0.4) <= 2)
    }
}

@MainActor
private func sendPathCopy(_ key: String, code: UInt16, in window: NSWindow) throws {
    try sendEditorKey("y", code: 16, in: window)
    try sendEditorKey(key, code: code, in: window)
}

@Test @MainActor func pathCopyUsesTheCursorAndReplacesCutWithPlainText() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "旅行 ノート", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(component: "京都 #1.md")
        try Data().write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.path == file.path && !pane.isLoading }
        try await runFileCommand("x", in: pane)
        let clipboard = FilePasteboard(board: board)
        try #require(clipboard.cutFiles()?.first?.url.path == file.path)
        try sendPathCopy("p", code: 35, in: window)
        #expect(board.string(forType: .string) == file.path)
        #expect(board.string(forType: .fileURL) == nil)
        #expect(clipboard.cutFiles() == nil)
        try sendPathCopy("f", code: 3, in: window)
        #expect(board.string(forType: .string) == "京都 #1.md")

        try sendEditorKey("h", code: 4, in: window)
        try await waitFor { pane.previewEntry?.path == folder.path && !pane.isLoading }
        try sendPathCopy("f", code: 3, in: window)
        #expect(board.string(forType: .string) == "旅行 ノート")
        try sendPathCopy("p", code: 35, in: window)
        #expect(board.string(forType: .string) == folder.path)
    }
}

@Test @MainActor func pathCopyFindsTheInnermostGitRootAndKeepsTheSelectedLinkName() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board, gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let repo = root.appending(path: "deps/repo", directoryHint: .isDirectory)
        let folder = repo.appending(path: "docs/日本語", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
        try Data("gitdir: ../metadata\n".utf8).write(to: repo.appending(component: ".git"))
        let alias = root.appending(component: "alias", directoryHint: .isDirectory)
        try manager.createSymbolicLink(at: alias, withDestinationURL: folder)
        try manager.createSymbolicLink(at: folder.appending(component: "link"), withDestinationURL: root)
        try Data().write(to: folder.appending(component: "note.md"))
        pane.open(path: alias.path)
        try await waitFor { pane.directoryPath == alias.path && !pane.isLoading }
        try sendPathCopy("p", code: 35, in: window)
        #expect(board.string(forType: .string) == alias.appending(component: "link").path)
        try sendPathCopy("r", code: 15, in: window)
        try sendEditorKey("j", code: 38, in: window)
        pane.setStatus("次の操作")
        await pane.operations.pathCopyTask?.value
        #expect(board.string(forType: .string) == "docs/日本語/link")
        #expect(try statusField(of: pane).stringValue == "次の操作")
        try sendPathCopy("r", code: 15, in: window)
        await pane.operations.pathCopyTask?.value
        #expect(board.string(forType: .string) == "docs/日本語/note.md")
    }
}

@Test @MainActor func pathCopyPreservesTheClipboardOutsideGitAndHonorsLaterCopies() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board, gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
        let pane = browser.activePane
        try #require(board.setString("keep", forType: .string))
        let count = board.changeCount
        try sendPathCopy("r", code: 15, in: window)
        await pane.operations.pathCopyTask?.value
        #expect(board.changeCount == count)
        #expect(try statusField(of: pane).stringValue.contains("Gitの作業ツリーが見つかりません"))

        let root = URL(filePath: pane.directoryPath)
        try FileManager.default.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
        try sendPathCopy("r", code: 15, in: window)
        await pane.operations.pathCopyTask?.value
        #expect(board.string(forType: .string) == "0.rtf")
        try sendPathCopy("r", code: 15, in: window)
        let task = try #require(pane.operations.pathCopyTask)
        board.clearContents()
        try #require(board.setString("new", forType: .string))
        await task.value
        #expect(board.string(forType: .string) == "new")
    }
}

@Test(arguments: [false, true]) @MainActor
func pathCopyDiscardsPendingResultAfterClosingOrCopyingInAnotherPane(close: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board, gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
        let first = browser.activePane
        first.layoutCommand?(.split(.columns))
        let second = browser.activePane
        try #require(second !== first)
        try await waitFor { !second.isLoading }
        let root = URL(filePath: second.directoryPath)
        try FileManager.default.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
        try #require(board.setString("keep", forType: .string))
        try sendPathCopy("r", code: 15, in: window)
        let task = try #require(second.operations.pathCopyTask)
        second.layoutCommand?(close ? .close : .next)
        try #require(browser.activePane === first)
        if !close {
            try sendPathCopy("p", code: 35, in: window)
            #expect(task.isCancelled)
        }
        await task.value
        #expect(board.string(forType: .string) == (close ? "keep" : root.appending(component: "0.rtf").path))
    }
}

@Test @MainActor func visualSelectionCopiesTwoSeparateRanges() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(preview: PreviewController { nil }, pasteboard: board) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        for name in ["a.md", "b.md", "c.md", "d.md", "e.md"] {
            try Data().write(to: root.appending(component: name))
        }
        pane.open(path: root.appending(component: "a.md").path)
        try await waitFor { pane.previewEntry?.name == "a.md" && !pane.isLoading }
        for key in ["v", "j", "v", "j", "j", "v", "j", "y"] {
            #expect(pane.handle(key: KeyStroke(key)))
        }
        try await waitFor { !pane.isOperating }
        let names = board.pasteboardItems?.compactMap {
            $0.string(forType: .fileURL).flatMap { URL(string: $0)?.lastPathComponent }
        }
        #expect(names == ["a.md", "b.md", "d.md", "e.md"])
    }
}

@Test(arguments: [false, true]) @MainActor
func cutPasteMovesOnceAndFocusesFirstSuccessfulItem(allConflicting: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, _ in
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
        for index in 0..<2 {
            let row = try #require(receiver.table.rowView(atRow: index, makeIfNecessary: true) as? FileRowView)
            #expect(row.showsPasteMark == (index == 1 && !allConflicting))
        }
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
            #expect(source.isOperating)
            _ = receiver.handle(key: KeyStroke("u"))
            #expect(!receiver.isOperating)
            try await waitFor {
                !source.isOperating && source.previewEntry?.name == "1.txt" && receiver.table.numberOfRows == 1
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

@Test @MainActor func openedPathMovesTheActivePaneAndFocusesAFile() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "fixture", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["a.txt", "b.txt", "c.txt"] { try Data([1]).write(to: folder.appending(component: name)) }
        let file = folder.appending(component: "b.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)

        _ = pane.handle(key: KeyStroke(","))
        _ = pane.handle(key: KeyStroke("m"))
        try #require(status.stringValue.contains("更新日時の古い順"))
        pane.open(path: file.path)
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.path == file.path }
        #expect(pane.table.numberOfRows == 3 && pane.table.selectedRow == 1)
        #expect(!status.stringValue.contains("更新日時"))

        pane.open(path: root.appending(component: "missing").path)
        try await waitFor { status.stringValue == "パスが見つかりません" }
        #expect(pane.directoryPath == folder.path)

        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == root.path }
        pane.open(path: folder.path)
        try await waitFor { pane.directoryPath == folder.path && pane.table.numberOfRows == 3 }

        // 確かめている間に打ったキーが勝ち、確かめ終わっても渡されたパスへは移り直さない。
        pane.open(path: file.path)
        let check = try #require(pane.externalOpenTask)
        _ = pane.handle(key: KeyStroke("h"))
        #expect(pane.externalOpenTask == nil)
        await check.value
        try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
        #expect(pane.directoryPath == root.path)
    }
}

@MainActor
func waitFor(sourceLocation: SourceLocation = #_sourceLocation, comment: @autoclosure () -> Comment? = nil,
             _ ready: () -> Bool) async throws {
    try await waitFor(sourceLocation: sourceLocation, comment: comment()) { () async -> Bool in ready() }
}

@MainActor
func waitFor(sourceLocation: SourceLocation = #_sourceLocation, comment: @autoclosure () -> Comment? = nil,
             _ ready: @MainActor () async throws -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(15))
    while try await !ready() {
        try #require(clock.now < deadline, comment(), sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(3))
    }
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
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, _ in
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
        #expect(try Data(contentsOf: root.appending(component: "0_2.txt")) == Data("text".utf8))
        #expect(try Data(contentsOf: root.appending(component: "0.txt")) == Data("text".utf8))
    }
}

@Test(arguments: ["yy", "x", "dd"], [false, true]) @MainActor
func emptyOrUnverifiableTransferClearsPreviousCut(keys: String, replaceTarget: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, _ in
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

@Test(arguments: ["yy", "x", "dd", "p"]) @MainActor
func emptyFolderCommandPreservesExternalClipboardText(keys: String) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, _ in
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
        let split = try #require(pane.view.superview?.superview as? NSSplitView)
        @MainActor func checkColumns() {
            split.layoutSubtreeIfNeeded()
            let width = scroll.contentView.bounds.width
            let narrow = pane.view.bounds.width < 380
            #expect(table.headerView == nil && table.rowHeight == 26)
            #expect(table.tableColumns[table.indexOfColumn("size")].isHidden == narrow)
            #expect(abs(table.rect(ofColumn: table.indexOfColumn(narrow ? "modified" : "size")).maxX - width) <= 1)
            #expect(table.frameOfCell(atColumn: table.indexOfColumn("icon"), row: 0).size == NSSize(width: 16, height: 16))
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

final class RecordingPreviewView: QLPreviewView {
    private(set) var refreshCount = 0
    private(set) var mouseDownCount = 0

    override func refreshPreviewItem() {
        refreshCount += 1
        super.refreshPreviewItem()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point).map { _ in self }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownCount += 1
        _ = window?.makeFirstResponder(self)
    }
}

private final class KeyConsumingPreviewView: QLPreviewView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
}

@Test(arguments: [SplitAxis.rows, .columns]) @MainActor
func panePathRowsKeepTheirInsetsWhenSplitInFullScreenOrWithoutPreview(axis: SplitAxis) async throws {
    let fullScreenWindow = RecordingBrowserWindow()
    try await withBrowser(window: fullScreenWindow) { browser, window in
        let content = try #require(window.contentView)
        let chrome = try #require(content.superview)
        let titleBar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        let sparrow = try #require(titleBar.subviews.compactMap { $0 as? WindowSparrow }.first)
        let standardHeight = window.frame.height - window.contentLayoutRect.height
        @MainActor func check(previewHidden: Bool) throws {
            chrome.layoutSubtreeIfNeeded()
            #expect(!titleBar.isHiddenOrHasHiddenAncestor)
            #expect(titleBar.frame.height == standardHeight)
            #expect(titleBar.frame.width == content.bounds.width && titleBar.frame.maxY == content.bounds.maxY)
            #expect(titleBar.label.alignment == .center && titleBar.label.frame.midX == titleBar.bounds.midX)
            #expect(titleBar.label.stringValue == window.title)
            #expect(!sparrow.isHiddenOrHasHiddenAncestor)
            #expect(sparrow.frame.size == NSSize(width: 18, height: 18))
            #expect(sparrow.frame.maxX == titleBar.bounds.maxX - 16)
            #expect(sparrow.frame.midY == titleBar.bounds.midY)
            #expect(sparrow.layer?.cornerRadius == 5 && sparrow.image?.isValid == true)
            #expect(!sparrow.acceptsFirstResponder)
            #expect(browser.tabBar.frame.maxY == titleBar.frame.minY && !browser.tabBar.isHidden)
            if !previewHidden {
                let frame = browser.preview.view.convert(browser.preview.view.bounds, to: content)
                #expect(frame.maxY == browser.tabBar.frame.minY)
            }
            for pane in browser.panes {
                let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
                let scroll = try #require(pane.table.enclosingScrollView)
                let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
                #expect(buttons.map(\.frame.minX) == [12, 34, 56])
                for button in buttons {
                    #expect(!button.isHidden)
                    #expect(button.frame.midY == path.ring.frame.midY)
                    #expect(button.frame.size == NSSize(width: 22, height: 22))
                }
                #expect(path.frame.minX == 86)
                #expect(path.ring.frame.minX == 18)
                #expect(pane.view.bounds.maxX - path.ring.frame.maxX == 18)
                #expect(pane.view.bounds.maxY - path.ring.frame.maxY == 6 && path.ring.frame.height == 28)
                #expect(pane.view.bounds.maxY - scroll.frame.maxY == 40)
                let frame = path.convert(path.bounds, to: content)
                #expect(frame.maxY <= browser.tabBar.frame.minY)
            }
        }
        try check(previewHidden: false)
        browser.activePane.layoutCommand?(.split(axis))
        try #require(browser.panes.count == 2)
        try check(previewHidden: false)
        _ = browser.activePane.handle(key: KeyStroke("p", modifiers: .shift))
        try check(previewHidden: true)
        fullScreenWindow.simulatedFullScreen = true
        try check(previewHidden: true)
        _ = browser.activePane.handle(key: KeyStroke("p", modifiers: .shift))
        try check(previewHidden: false)
        fullScreenWindow.simulatedFullScreen = false
        try check(previewHidden: false)
    }
}

@Test @MainActor func windowTitleFollowsTheActivePaneAndItsDirectory() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let content = try #require(window.contentView)
        let titleBar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        let home = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        let child = home.appending(component: "原稿", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        #expect(window.title == "~" && titleBar.label.stringValue == "~")
        browser.activePane.layoutCommand?(.split(.columns))
        try #require(browser.panes.count == 2)
        let right = browser.activePane
        right.open(path: child.path)
        try await waitFor { right.directoryPath == child.path && !right.isLoading }
        #expect(window.title == "原稿" && titleBar.label.stringValue == "原稿")
        right.layoutCommand?(.move(.left))
        #expect(window.title == "~" && titleBar.label.stringValue == "~")
        try #require(!right.isLoading)
        right.open(path: "/")
        try await waitFor { right.directoryPath == "/" && !right.isLoading }
        #expect(window.title == "~" && titleBar.label.stringValue == "~")
        browser.activePane.layoutCommand?(.move(.right))
        #expect(window.title == "/" && titleBar.label.stringValue == "/")
    }
}

@Test @MainActor func editingThePathFitsInsideItsRing() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        _ = pane.handle(key: KeyStroke("l", modifiers: .command))
        window.contentView?.layoutSubtreeIfNeeded()
        let editing = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        #expect(editing.frame.width == editing.ring.frame.width - 14)
    }
}

@Test @MainActor func minimumListWidthKeepsButtonsBelowTabsAndOutsideThePath() async throws {
    let window = RecordingBrowserWindow()
    try await withBrowser(window: window) { browser, _ in
        let folder = URL(filePath: browser.activePane.directoryPath).appending(component: String(repeating: "長い名前", count: 8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        browser.activePane.open(path: folder.path)
        try await waitFor { !browser.activePane.isLoading && browser.activePane.directoryPath == folder.path }
        try command("v", code: 9, in: window)
        try await waitFor { !browser.activePane.isLoading }
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        split.setPosition(425, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let chrome = try #require(window.contentView?.superview)
        var forwarded: [NSEvent.EventType] = []
        window.recordAppKitEvent = { forwarded.append($0.type) }
        try #require(browser.panes.count == 2)
        for pane in browser.panes {
            #expect(pane.view.bounds.width == 210)
            let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
            #expect(path.frame.minX == 86 && path.frame.maxX == 192)
            #expect(path.lineBreakMode == .byTruncatingHead)
            let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
            #expect(buttons.map(\.frame.minX) == [12, 34, 56])
            for button in buttons {
                let point = button.convert(NSPoint(x: 11, y: 11), to: nil)
                #expect(point.y < browser.tabBar.convert(browser.tabBar.bounds, to: nil).minY)
                #expect(chrome.hitTest(point) === button)
                forwarded = []
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                    try window.sendMouse(type, at: point)
                }
                #expect(forwarded == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
            }
        }
        #expect(window.actions.isEmpty)
    }
}

@MainActor private final class RecordingBrowserWindow: BrowserWindow {
    var actions: [String] = []
    var recordAppKitEvent: ((NSEvent) -> Void)?
    var simulatedFullScreen = false
    override var styleMask: NSWindow.StyleMask {
        get { simulatedFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue.subtracting(.fullScreen) }
    }
    override func performZoom(_ sender: Any?) { actions.append("Maximize") }
    override func performMiniaturize(_ sender: Any?) { actions.append("Minimize") }
    override func performDrag(with event: NSEvent) { actions.append("Drag") }
    override func sendAppKitEvent(_ event: NSEvent) {
        if let recordAppKitEvent { recordAppKitEvent(event) }
        else { super.sendAppKitEvent(event) }
    }

    func sendMouse(_ type: NSEvent.EventType, count: Int = 1, at point: NSPoint) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                                   context: nil, eventNumber: count, clickCount: count, pressure: 1))
        sendEvent(event)
    }
}

@Test @MainActor func previewFollowsSplitPaneFocusAndKeepsTheEditorScrollPosition() async throws {
    let window = RecordingBrowserWindow()
    var previewTarget: URL?
    let preview = PreviewController(readFolder: FolderPreviewRead.load, resolveContentType: { entry in
        previewTarget = entry.url
        return entry.contentType
    }, makeQuickLook: { nil })
    try await withBrowser(preview: preview, window: window, startupVisibleFrame: roomyVisibleFrame) { browser, _ in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(String(repeating: "long line ", count: 600).utf8).write(to: file)
        let width = preview.view.frame.width
        try command("v", code: 9, in: window)
        let list = browser.activePane
        try #require(list !== pane)
        try await waitFor { !list.isLoading }
        try sendEditorKey("j", code: 38, in: window)
        let listFile = try #require(list.previewEntry?.url)
        try #require(listFile != file)
        try command("h", code: 4, in: window)
        try sendEditorKey("\r", code: 36, in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        _ = pane.handle(key: KeyStroke("$"))
        let origin = editor.scrollView.contentView.bounds.origin
        let cursor = editor.model.cursor
        try #require(origin.x == 0 && origin.y > 0 && cursor > 0)
        try expectVisibleCursor(editor)

        try command("l", code: 37, in: window)
        #expect(browser.activePane === list && window.firstResponder === list.table)
        #expect(preview.view.superview != nil && preview.view.frame.width == width)
        #expect(previewTarget == listFile)
        try command("h", code: 4, in: window)
        #expect(browser.activePane === pane && window.firstResponder === editor.textView)
        #expect(preview.view.superview == nil)
        content.layoutSubtreeIfNeeded()
        #expect(editor.scrollView.contentView.bounds.origin == origin && editor.model.cursor == cursor)
        try expectVisibleCursor(editor)

        @MainActor func click(in view: NSView, xFraction: CGFloat, expectedPane: PaneController) throws {
            let point = view.convert(NSPoint(x: view.bounds.width * xFraction, y: view.bounds.midY), to: nil)
            var hit: NSView?
            window.recordAppKitEvent = { event in
                hit = content.superview?.hitTest(event.locationInWindow)
                #expect(browser.activePane === expectedPane)
            }
            defer { window.recordAppKitEvent = nil }
            try window.sendMouse(.leftMouseDown, at: point)
            #expect(hit?.isDescendant(of: expectedPane.view) == true)
        }
        try click(in: list.view, xFraction: 0.85, expectedPane: list)
        #expect(preview.view.superview != nil && preview.view.frame.width == width)
        #expect(previewTarget == listFile)
        content.layoutSubtreeIfNeeded()
        try click(in: editor, xFraction: 0.25, expectedPane: pane)
        #expect(preview.view.superview == nil)
        content.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === editor.textView)
        #expect(editor.scrollView.contentView.bounds.origin == origin && editor.model.cursor == cursor)

        let path = try #require(list.view.subviews.compactMap { $0 as? PathField }.first)
        let pathPoint = path.convert(NSPoint(x: path.bounds.midX, y: path.bounds.midY), to: nil)
        try window.sendMouse(.leftMouseDown, at: pathPoint)
        #expect(browser.activePane === list && preview.view.superview != nil)
        content.layoutSubtreeIfNeeded()
        #expect(!path.bounds.contains(path.convert(pathPoint, from: nil)))
        try window.sendMouse(.leftMouseUp, at: pathPoint)
        #expect(path.isEditable && path.currentEditor() === window.firstResponder)
    }
}

@Test(arguments: [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]) @MainActor
func titleBarPassesClicksToWindowButtons(type: NSWindow.ButtonType) async throws {
    let window = RecordingBrowserWindow()
    try await withBrowser(window: window) { _, _ in
        let button = try #require(window.standardWindowButton(type))
        let chrome = try #require(window.contentView?.superview)
        chrome.layoutSubtreeIfNeeded()
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        var forwarded: [NSEvent] = []
        // 非表示では標準ボタンのアクションを起動できないため、AppKitへ渡すイベントとヒット先を確かめる。
        window.recordAppKitEvent = { forwarded.append($0) }
        try window.sendMouse(.leftMouseDown, at: point)
        try window.sendMouse(.leftMouseUp, at: point)
        #expect(forwarded.map(\.type) == [.leftMouseDown, .leftMouseUp])
        for event in forwarded {
            let hit = try #require(chrome.hitTest(event.locationInWindow))
            #expect(hit.isDescendant(of: button))
        }
        #expect(window.actions.isEmpty)
    }
}

@Test(arguments: [false, true]) @MainActor
func clickingTheTitleBarKeepsListFocusAndKeysWorking(fullScreen: Bool) async throws {
    let window = RecordingBrowserWindow()
    try await withBrowser(window: window) { browser, _ in
        window.simulatedFullScreen = fullScreen
        let content = try #require(window.contentView)
        let titleBar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        let center = titleBar.convert(NSPoint(x: titleBar.bounds.midX, y: titleBar.bounds.midY), to: nil)
        let table = browser.activePane.table
        try #require(window.firstResponder === table)
        let row = table.selectedRow

        try window.sendMouse(.leftMouseDown, at: center)
        try window.sendMouse(.leftMouseUp, at: center)
        #expect(window.firstResponder === table)
        try sendEditorKey("j", code: 38, in: window)
        #expect(table.selectedRow == row + 1)

        if fullScreen {
            try window.sendMouse(.leftMouseDown, at: center)
            try window.sendMouse(.leftMouseDragged, at: NSPoint(x: center.x + 20, y: center.y))
            try window.sendMouse(.leftMouseUp, at: center)
            #expect(window.actions.isEmpty)
        }
    }
}

@Test(arguments: [nil, "Maximize", "Minimize", "None"] as [String?]) @MainActor
func titleBarDoubleClickUsesSystemSetting(action: String?) async throws {
    let window = RecordingBrowserWindow()
    let defaults = MemoryDefaults()
    defaults.doubleClickAction = action
    try await withBrowser(window: window, defaults: defaults) { _, _ in
        let content = try #require(window.contentView)
        let titleBar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        let text = titleBar.convert(NSPoint(x: titleBar.bounds.midX, y: titleBar.bounds.midY), to: nil)
        let space = titleBar.convert(NSPoint(x: 90, y: titleBar.bounds.midY), to: nil)
        let expected = action == "None" ? [] : [action ?? "Maximize"]
        try window.sendMouse(.leftMouseDown, at: text)
        try window.sendMouse(.leftMouseUp, at: text)
        try window.sendMouse(.leftMouseDown, count: 2, at: text)
        #expect(window.actions == expected)
        try window.sendMouse(.leftMouseDown, at: space)
        try window.sendMouse(.leftMouseUp, at: space)
        try window.sendMouse(.leftMouseDown, count: 2, at: space)
        #expect(window.actions == expected + expected)
        try window.sendMouse(.leftMouseDown, at: space)
        try window.sendMouse(.leftMouseDragged, at: space)
        #expect(window.actions == expected + expected + ["Drag"])
    }
}

@Test(arguments: [false, true]) @MainActor
func pathClickImmediatelySendsTypingToEditor(lowerPane: Bool) async throws {
    let window = RecordingBrowserWindow()
    try await withBrowser(window: window) { browser, _ in
        if lowerPane {
            browser.activePane.layoutCommand?(.split(.rows))
            try #require(browser.panes.count == 2 && browser.activePane.view.frame.minY > 0)
        }
        let pane = browser.activePane
        let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        window.contentView?.layoutSubtreeIfNeeded()
        let text = path.convert(NSPoint(x: path.bounds.midX, y: path.bounds.midY), to: nil)
        let space = path.convert(NSPoint(x: path.bounds.maxX + 20, y: path.bounds.midY), to: nil)
        for point in [space, text] {
            try window.sendMouse(.leftMouseDown, at: point)
            try window.sendMouse(.leftMouseDragged, at: point)
            try window.sendMouse(.leftMouseUp, at: point)
        }
        try window.sendMouse(.leftMouseDown, count: 2, at: space)
        try window.sendMouse(.leftMouseUp, count: 2, at: space)
        #expect(window.actions.isEmpty && !path.isEditable)
        let initialRow = pane.table.selectedRow
        for (input, codes) in [("docs", [2, 31, 8, 1]), ("dd", [2, 2])] {
            window.contentView?.layoutSubtreeIfNeeded()
            try window.sendMouse(.leftMouseDown, at: text)
            try window.sendMouse(.leftMouseUp, at: text)
            for (key, code) in zip(input, codes) {
                try sendEditorKey(String(key), code: UInt16(code), in: window)
            }
            let editor = try #require(path.currentEditor() as? NSTextView)
            #expect(window.firstResponder === editor && editor.string == input)
            #expect(pane.table.selectedRow == initialRow && !pane.isOperating)
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        }
    }
}

@Test @MainActor func cursorMoveRestoresPreviousRowTextColor() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        window.contentView?.layoutSubtreeIfNeeded()
        let old = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: 0, makeIfNecessary: true) as? NSTextField)
        let next = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: 1, makeIfNecessary: true) as? NSTextField)
        #expect(old.textColor == .white)
        _ = pane.handle(key: KeyStroke("j"))
        #expect(old.textColor == .labelColor && next.textColor == .white)
    }
}

@Test @MainActor func unchangedRangeDoesNotInvalidateFileRow() {
    final class RecordingRow: FileRowView {
        var redrawRequests = 0
        override var needsDisplay: Bool {
            get { super.needsDisplay }
            set {
                if newValue { redrawRequests += 1 }
                super.needsDisplay = newValue
            }
        }
    }
    let row = RecordingRow()
    row.setRange(selected: true, joinsAbove: false, joinsBelow: true)
    let initialRequests = row.redrawRequests
    row.setRange(selected: true, joinsAbove: false, joinsBelow: true)
    #expect(row.redrawRequests == initialRequests)
    row.setRange(selected: true, joinsAbove: true, joinsBelow: true)
    #expect(row.redrawRequests > initialRequests)
}

@Test(arguments: ["c", "path"], [false, true]) @MainActor
func previewDoesNotConsumeKeyEquivalents(command: String, split: Bool) async throws {
    try await withBrowser(preview: PreviewController {
        KeyConsumingPreviewView(frame: .zero, style: .compact)
    }, fixtureExtension: "rtf", keyWindowCheck: { _ in true }) { browser, window in
        if split {
            _ = browser.activePane.handle(key: KeyStroke("w", modifiers: .control))
            _ = browser.activePane.handle(key: KeyStroke("s"))
            try #require(browser.panes.count == 2)
            try await waitFor { !browser.activePane.isLoading }
        }
        let preview = browser.preview.view
        try await waitFor { preview.subviews.contains { $0 is KeyConsumingPreviewView && !$0.isHidden } }

        let rightArrow = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                                                       modifierFlags: [.function, .numericPad], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
                                                       isARepeat: false, keyCode: 124))
        #expect(window.firstResponder === browser.activePane.table)
        #expect(!window.performKeyEquivalent(with: rightArrow))

        if command == "path" {
            let commandL = try pathEntryKey(in: window)
            try #require(window.performKeyEquivalent(with: commandL))
        } else {
            try #require(browser.activePane.handle(key: KeyStroke(command)))
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor && !editor.string.isEmpty)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let handledArrow = window.performKeyEquivalent(with: rightArrow)
        #expect(!handledArrow)
        if !handledArrow { window.sendEvent(rightArrow) }
        #expect(editor.selectedRange() == NSRange(location: 1, length: 0))

        let commandA = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                      characters: "a", charactersIgnoringModifiers: "a",
                                                      isARepeat: false, keyCode: 0))
        let menu = try #require(TsuzuraApp.makeMainMenu().items.compactMap(\.submenu).first { $0.title == "編集" })
        let selectAll = try #require(menu.items.first { $0.keyEquivalent == "a" })
        // 非表示ウィンドウでは、編集メニューの送り先にフィールドエディタを指定する。
        selectAll.target = editor
        try #require(!window.performKeyEquivalent(with: commandA))
        #expect(menu.performKeyEquivalent(with: commandA))
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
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
    try await withBrowser(preview: controller, fixtureExtension: "rtf") { browser, window in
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
        try #require(target === quick)
        #expect(!window.makeFirstResponder(target))
        let location = quick.convert(point, to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        // テスト中のpostEvent(atStart: true)はメインのランループを止めるため、クリックをビューへ直接渡す。
        target.mouseDown(with: click)
        #expect(quick.mouseDownCount == 1 && window.firstResponder === pane.table)
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "j",
                                                 charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38))
        window.sendEvent(down)
        #expect(pane.table.selectedRow == 1)
    }
}

@Test @MainActor func sortKeysRefreshVisibleRowsAndYieldStatusToTemporaryMessages() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        window.contentView?.layoutSubtreeIfNeeded()
        let file = try #require(pane.previewEntry)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        let last = file.url.deletingLastPathComponent().appending(component: "34.rtf")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: last.path)
        try send(".", code: 47, to: window)
        try #require(pane.isLoading)
        try send(",", code: 43, to: window)
        #expect(try status(pane) == "隠しファイルを非表示")
        try send("M", code: 46, modifiers: .shift, to: window)
        try await waitFor { !pane.isLoading }
        #expect(try status(pane) == "隠しファイルを非表示　更新日時の新しい順")
        #expect(pane.previewEntry?.path == file.path && pane.table.selectedRow == 34)
        #expect(pane.table.visibleRect.contains(pane.table.rect(ofRow: 34)))

        try send(",", code: 43, to: window)
        try send("q", code: 12, to: window)
        #expect(try status(pane).contains("更新日時の新しい順"))
        try send("s", code: 1, to: window)
        try send("3", code: 20, to: window)
        try send("4", code: 21, to: window)
        try send("\r", code: 36, to: window)
        #expect(pane.previewEntry?.path == last.path && pane.table.selectedRow == 33)
        try send("j", code: 38, to: window)
        try send("v", code: 9, to: window)
        try send(",", code: 43, to: window)
        try send("m", code: 46, to: window)
        #expect(try status(pane) == "選択モード　1件　隠しファイルを非表示　更新日時の古い順")
        #expect(pane.previewEntry?.path == file.path && pane.table.selectedRow == 0)
        #expect(pane.table.visibleRect.contains(pane.table.rect(ofRow: 0)))
        try send("\u{1b}", code: 53, to: window)
        #expect(try status(pane).contains("更新日時の古い順"))
        pane.setStatus("保存しました")
        #expect(!(try status(pane)).contains("更新日時"))
        for key in ["g", "y", "d", ","] {
            _ = pane.handle(key: KeyStroke(key))
            #expect(try status(pane) == "隠しファイルを非表示　更新日時の古い順")
            pane.cancelPendingKeys()
        }
        try send("M", code: 46, modifiers: .shift, to: window)
        #expect(try status(pane).contains("更新日時の古い順"))
        try send(",", code: 43, to: window)
        try send(",", code: 43, to: window)
        #expect(try status(pane) == "隠しファイルを非表示")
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

@Test(arguments: [false, true]) @MainActor
func historyShortcutsGoBackAndForward(usesControl: Bool) async throws {
    try await withBrowser { browser, window in
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        let pane = browser.activePane
        try #require(first !== pane)
        try await waitFor { !pane.isLoading }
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
        let modifiers: NSEvent.ModifierFlags = usesControl ? .control : .command
        let back = usesControl ? "\u{F}" : "o"
        let forward = usesControl ? "\t" : "i"
        try sendEditorKey(back, code: 31, modifiers: modifiers, ignoringModifiers: "o", in: window)
        try await waitFor { pane.directoryPath == root.path && pane.table.numberOfRows == 36 }
        #expect(pane.previewEntry?.path == child.path)

        let status = try statusField(of: pane)
        try sendEditorKey(back, code: 31, modifiers: modifiers, ignoringModifiers: "o", in: window)
        #expect(pane.directoryPath == root.path)
        #expect(status.stringValue == "戻る先のフォルダがありません")
        if usesControl {
            try sendEditorKey("\t", code: 48, modifiers: .control, in: window)
            #expect(browser.activePane === first)
            try sendEditorKey("\u{19}", code: 48, modifiers: [.control, .shift], in: window)
            #expect(browser.activePane === pane && pane.directoryPath == root.path && !pane.isLoading)
        }
        try sendEditorKey(forward, code: 34, modifiers: modifiers, ignoringModifiers: "i", in: window)
        #expect(browser.activePane === pane)
        try await waitFor { pane.directoryPath == child.path && pane.table.numberOfRows == 0 }
        try sendEditorKey(forward, code: 34, modifiers: modifiers, ignoringModifiers: "i", in: window)
        #expect(pane.directoryPath == child.path)
        #expect(status.stringValue == "次のフォルダがありません")
    }
}

@Test(arguments: [false, true]) @MainActor
func gitRootKeyNavigatesDuringLoadingAndRecordsBackHistory(usesControl: Bool) async throws {
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath).resolvingSymlinksInPath()
            .appending(component: "repo", directoryHint: .isDirectory)
        let sources = root.appending(component: "sources", directoryHint: .isDirectory)
        let deep = sources.appending(path: "sub/deep", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: deep, withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
        try Data().write(to: deep.appending(component: "file.txt"))
        pane.open(path: deep.path)
        try await waitFor { pane.directoryPath == deep.path && !pane.isLoading }

        pane.reload()
        try #require(pane.isLoading)
        try sendEditorKey("g", code: 5, in: window)
        try sendEditorKey("r", code: 15, in: window)
        try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
        #expect(pane.previewEntry?.path == sources.path)

        try sendEditorKey(usesControl ? "\u{F}" : "o", code: 31, modifiers: usesControl ? .control : .command,
                          ignoringModifiers: "o", in: window)
        try await waitFor { pane.directoryPath == deep.path && !pane.isLoading }
        #expect(pane.previewEntry?.name == "file.txt")
    }
}

@Test @MainActor func gitRootKeyMovesOutOfNestedWorktreeAndReportsMissingRoots() async throws {
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
        let pane = browser.activePane
        let outside = URL(filePath: pane.directoryPath).resolvingSymlinksInPath()
        let outer = outside.appending(component: "outer", directoryHint: .isDirectory)
        let project = outer.appending(component: "project", directoryHint: .isDirectory)
        let inner = project.appending(path: "deps/inner", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: inner, withIntermediateDirectories: true)
        try manager.createDirectory(at: outer.appending(component: ".git"), withIntermediateDirectories: false)
        try Data("gitdir: ../metadata\n".utf8).write(to: inner.appending(component: ".git"))
        let status = try statusField(of: pane)

        pane.open(path: inner.path)
        try await waitFor { pane.directoryPath == inner.path && !pane.isLoading }
        try sendEditorKey("g", code: 5, in: window)
        try sendEditorKey("r", code: 15, in: window)
        try await waitFor { pane.directoryPath == outer.path && !pane.isLoading }
        #expect(pane.previewEntry?.path == project.path)

        try sendEditorKey("g", code: 5, in: window)
        try sendEditorKey("r", code: 15, in: window)
        try await waitFor { status.stringValue == "外側にGitの作業ツリーがありません" }
        #expect(pane.directoryPath == outer.path)
        #expect(pane.previewEntry?.path == project.path)

        try sendEditorKey("h", code: 4, in: window)
        try await waitFor { pane.directoryPath == outside.path && !pane.isLoading }
        try sendEditorKey("g", code: 5, in: window)
        try sendEditorKey("r", code: 15, in: window)
        try await waitFor { status.stringValue == "Gitの作業ツリーが見つかりません" }
        #expect(pane.directoryPath == outside.path)
    }
}

@Test @MainActor func gitRootKeyDuringAnInitialListingRevealsTheHiddenChild() async throws {
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath).appending(component: "repo", directoryHint: .isDirectory)
        let hidden = root.appending(component: ".sources", directoryHint: .isDirectory)
        let parent = hidden.appending(component: "sub", directoryHint: .isDirectory)
        let deep = parent.appending(component: "deep", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: deep, withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
        let status = try statusField(of: pane)
        pane.open(path: parent.path)
        try await waitFor { pane.directoryPath == parent.path && !pane.isLoading }
        try sendEditorKey(".", code: 47, in: window)
        try await waitFor { !pane.isLoading && status.stringValue.contains("隠しファイルを非表示") }
        try #require(pane.previewEntry?.path == deep.path)

        try sendEditorKey("l", code: 37, in: window)
        try #require(pane.directoryPath == deep.path && pane.isLoading)
        try sendEditorKey("g", code: 5, in: window)
        try sendEditorKey("r", code: 15, in: window)
        try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
        #expect(pane.previewEntry?.path == hidden.path)
        #expect(!status.stringValue.contains("隠しファイルを非表示"))
    }
}

@MainActor
private func pathEntryKey(in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                  characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
}

@MainActor
private func sendEditorKey(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
                           ignoringModifiers: String? = nil, in window: NSWindow) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                              timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters,
                                              isARepeat: false, keyCode: code))
    window.sendEvent(event)
}

@Test(arguments: [false, true]) @MainActor
func grepPickerPreviewsTheSelectedLineAndOpensItsFile(largeFile: Bool) async throws {
    let records = "# branch.head test\0? docs/added/\0" + "1 .M N... 100644 100644 100644 aa bb docs/b.md\0"
    let git = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: { _ in git })) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = String(repeating: "0123456789\r\n", count: 2000)
        let second = folder.appending(component: "b.md")
        let body = prefix + "日本語 match\r\n" + (largeFile ? String(repeating: "x", count: 1024 * 1024) : "end")
        try Data(body.utf8).write(to: second)
        try FileManager.default.createDirectory(at: folder.appending(component: "added"), withIntermediateDirectories: false)
        try Data("first match\n".utf8).write(to: folder.appending(path: "added/a.md"))
        let tool = root.appending(component: "rg-fixture")
        let script = #"""
        #!/bin/sh
        /bin/cat <<'JSON'
        {"type":"match","data":{"path":{"text":"./docs/added/a.md"},"lines":{"text":"first match\n"},"line_number":1,"absolute_offset":0,"submatches":[{"start":6,"end":11}]}}
        {"type":"match","data":{"path":{"text":"./docs/b.md"},"lines":{"text":"日本語 match\r\n"},"line_number":2001,"absolute_offset":24000,"submatches":[{"start":10,"end":15}]}}
        JSON
        """#
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        pane.grepCommand = tool.path

        @MainActor func openPicker() throws -> NSTextView {
            try sendEditorKey("F", code: 3, modifiers: .shift, in: window)
            let input = try #require(window.firstResponder as? NSTextView)
            #expect((input.delegate as? NSTextField)?.placeholderString == "このフォルダの配下を全文検索")
            return input
        }
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let input = try openPicker()
        #expect(list.numberOfCandidates == 0)
        input.insertText("match", replacementRange: input.selectedRange())
        try await waitFor { list.numberOfCandidates == 2 }
        let table = try #require(list.documentView as? FileTableView)
        try #require(table.indexOfColumn(GitStatusField.columnID) == 0)
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { mark(in: table, row: 0)?.stringValue == "?" && mark(in: table, row: 1)?.stringValue == "M" }
        #expect(mark(in: table, row: 0)?.textColor == .white)
        #expect(mark(in: table, row: 1)?.textColor == PaneStyle.gitModified)
        #expect(try await previewSource(browser.preview) == "first match\n")
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(try await previewSource(browser.preview)?.contains("日本語 match") == true)
        #expect(mark(in: table, row: 0)?.textColor == PaneStyle.gitUntracked)
        #expect(mark(in: table, row: 1)?.textColor == .white)
        let preview = try #require(browser.preview.webPreview)
        let stack = try #require(browser.preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let size = try #require(grid.cell(atColumnIndex: 1, rowIndex: 1).contentView as? NSTextField)
        let modified = try #require(grid.cell(atColumnIndex: 1, rowIndex: 2).contentView as? NSTextField)
        #expect(size.stringValue == FileListSize.string(body.utf8.count) + "（一致箇所の前後を表示）")
        let date = try #require(second.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        #expect(modified.stringValue == FileListDate.string(date))
        #expect(try await preview.evaluateJavaScript("document.querySelector('.match').textContent") as? String == "日本語 match")
        #expect(window.firstResponder === input)
        input.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await waitFor { pane.inputMode == .navigation && !pane.isLoading && !browser.preview.isUpdating }
        #expect(try await previewSource(browser.preview)?.contains("日本語 match") != true)

        let reopened = try openPicker()
        reopened.insertText("match", replacementRange: reopened.selectedRange())
        try await waitFor { list.numberOfCandidates == 2 }
        reopened.doCommand(by: #selector(NSResponder.moveDown(_:)))
        reopened.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && !pane.isLoading }
        #expect(pane.previewEntry?.path == second.path)
        if largeFile {
            #expect(pane.fileEditor == nil)
            #expect(window.firstResponder === pane.table)
            #expect(browser.preview.view.superview != nil)
        } else {
            @MainActor func expectMarkdown(startingWith prefix: String) async throws {
                try await waitFor { !browser.preview.isUpdating }
                #expect(preview.window === window && !preview.isHidden)
                let text = try await preview.evaluateJavaScript("document.querySelector('p')?.textContent") as? String
                #expect(text?.hasPrefix(prefix) == true && text?.contains("日本語 match") == true)
            }
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            try await expectMarkdown(startingWith: "0123456789")
            #expect(editor.model.row == 2000 && editor.model.column == 4)
            #expect(editor.scrollView.contentView.bounds.minY > 0)

            // 別のタブで同じファイルを検索したときも、元のエディターを一致位置へ移す。
            try sendEditorKeys("gg:tabnew\r", in: window)
            let tab = browser.activePane
            try #require(tab !== pane && editor.model.row == 0)
            tab.open(path: root.path)
            try await waitFor { tab.directoryPath == root.path && !tab.isLoading }
            let search = try openPicker()
            search.insertText("match", replacementRange: search.selectedRange())
            try await waitFor { tab.selectedGrepMatch != nil }
            search.doCommand(by: #selector(NSResponder.moveDown(_:)))
            search.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { browser.activePane === pane }
            #expect(window.firstResponder === editor.textView && editor.model.row == 2000 && editor.model.column == 4)
            try sendEditorKeys("gt:tabc\r", in: window)

            for key: Character in ["g", "g", "x"] { _ = editor.key(key) }
            try #require(pane.editorDirty && editor.model.row == 0)
            let savedCursor = editor.model.cursor
            pane.layoutCommand?(.split(.columns))
            let other = browser.activePane
            try #require(other !== pane)
            other.open(path: root.path)
            try await waitFor { other.directoryPath == root.path && !other.isLoading }
            try sendEditorKey("F", code: 3, modifiers: .shift, in: window)
            let picker = try #require(window.firstResponder as? NSTextView)
            picker.insertText("match", replacementRange: picker.selectedRange())
            try await waitFor { other.selectedGrepMatch != nil }
            picker.doCommand(by: #selector(NSResponder.moveDown(_:)))
            picker.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { browser.activePane === pane }
            // 検索から戻ったあとも、1文字を消した保存前の本文を表示する。gg は見た目の桁を保つので、消えるのは 7。
            try await expectMarkdown(startingWith: "012345689\n")
            #expect(editor.model.cursor == savedCursor && pane.editorDirty)
        }
    }
}

@Test(arguments: ["replace", "escape", "closePane", "hide"]) @MainActor
func grepPickerStopsTheRunningProcess(_ action: String) async throws {
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(fixtureExtension: "txt", defaults: defaults) { browser, window in
        if action == "closePane" { browser.activePane.layoutCommand?(.split(.columns)) }
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let pidFile = root.appending(component: "old.pid")
        let tool = root.appending(component: "rg-fixture")
        let script = #"""
        #!/bin/sh
        for arg do
          if [ "$arg" = absent ]; then exit 1; fi
          if [ "$arg" = first ]; then
            echo $$ > old.pid
            exec /bin/sleep 10
          fi
        done
        printf '%s\n' '{"type":"match","data":{"path":{"text":"./1.txt"},"lines":{"text":"text"},"line_number":1,"absolute_offset":0,"submatches":[{"start":0,"end":4}]}}'
        """#
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        pane.grepCommand = tool.path
        try sendEditorKey("F", code: 3, modifiers: .shift, in: window)
        let input = try #require(window.firstResponder as? NSTextView)
        input.insertText("text", replacementRange: input.selectedRange())
        try await waitFor { pane.selectedGrepMatch?.candidate.path == root.appending(component: "1.txt").path }
        input.selectAll(nil)
        input.insertText("first", replacementRange: input.selectedRange())
        let status = try statusField(of: pane)
        #expect(pane.selectedGrepMatch?.candidate.path == root.appending(component: "1.txt").path)
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(status.stringValue.contains("検索中です"))
        try await waitFor { (try? String(contentsOf: pidFile, encoding: .utf8))?.isEmpty == false }
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let cancelling = ContinuousClock.now
        switch action {
        case "replace":
            input.selectAll(nil)
            input.insertText("absent", replacementRange: input.selectedRange())
            try await waitFor { pane.selectedGrepMatch == nil && status.stringValue.hasSuffix("0 件") }
            input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(status.stringValue.contains("一致する行がありません") && window.firstResponder === input)
            window.makeFirstResponder(pane.table)
            try await waitFor { pane.inputMode == .navigation }
        case "escape":
            input.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            #expect(pane.inputMode == .navigation)
        case "closePane":
            pane.layoutCommand?(.close)
            #expect(browser.panes.count == 1 && browser.activePane !== pane)
        default:
            var hidden = false
            let hotKey = GlobalHotKeyController(browser: browser, environment: .init(hide: { hidden = true }))
            withExtendedLifetime(hotKey) { browser.hideApplication?() }
            #expect(hidden && pane.inputMode == .navigation)
        }
        try await waitFor { kill(pid, 0) == -1 && errno == ESRCH }
        #expect(cancelling.duration(to: .now) < .seconds(5))
        #expect(defaults.bool(forKey: "previewHidden"))
        #expect(!browser.preview.isViewLoaded || browser.preview.view.superview == nil)
    }
}

@Test @MainActor func renameRightArrowMovesFromTheSelectionAndAppendsToTheName() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        #expect(pane.handle(key: KeyStroke("c")))
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.string == "0.txt")
        #expect(editor.selectedRange() == NSRange(location: 0, length: 1))
        try sendEditorKey("\u{F703}", code: 124, modifiers: [.function, .numericPad], in: window)
        #expect(editor.selectedRange() == NSRange(location: 1, length: 0))
        editor.insertText("-more", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.previewEntry?.name == "0-more.txt" && !pane.isOperating }
    }
}

@Test(arguments: ["c", "o"]) @MainActor func nameInputUsesTextMovementAndSelection(command: String) async throws {
    try await withBrowser { browser, window in
        #expect(browser.activePane.handle(key: KeyStroke(command)))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("alpha beta", replacementRange: editor.selectedRange())
        editor.selectedRange = NSRange(location: 5, length: 0)

        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        try sendEditorKey("\u{F702}", code: 123, modifiers: arrow, in: window)
        #expect(editor.selectedRange() == NSRange(location: 4, length: 0))
        try sendEditorKey("\u{F703}", code: 124, modifiers: arrow.union(.shift), in: window)
        #expect(editor.selectedRange() == NSRange(location: 4, length: 1))
        try sendEditorKey("\u{F729}", code: 115, modifiers: .function, in: window)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        try sendEditorKey("\u{F72B}", code: 119, modifiers: .function, in: window)
        #expect(editor.selectedRange() == NSRange(location: 10, length: 0))
        try sendEditorKey("\u{F729}", code: 115, modifiers: [.function, .shift], in: window)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 10))
        try sendEditorKey("\u{F72B}", code: 119, modifiers: .function, in: window)
        try sendEditorKey("\u{F702}", code: 123, modifiers: arrow.union(.option), in: window)
        #expect(editor.selectedRange() == NSRange(location: 6, length: 0))
        try sendEditorKey("\u{F703}", code: 124, modifiers: arrow.union(.option), in: window)
        #expect(editor.selectedRange() == NSRange(location: 10, length: 0))
        try sendEditorKey("\u{F702}", code: 123, modifiers: arrow.union(.command), in: window)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        try sendEditorKey("\u{F703}", code: 124, modifiers: arrow.union(.command), in: window)
        #expect(editor.selectedRange() == NSRange(location: 10, length: 0))

        for (key, character, code, location) in [("a", "\u{1}", 0, 0), ("f", "\u{6}", 3, 1),
                                                  ("b", "\u{2}", 11, 0), ("e", "\u{5}", 14, 10)] {
            try sendEditorKey(character, code: UInt16(code), modifiers: .control, ignoringModifiers: key, in: window)
            #expect(editor.selectedRange() == NSRange(location: location, length: 0))
        }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test(arguments: [
    ("report.txt", false, "report"), ("README", false, "README"), ("work.old", true, "work.old"),
    (".zshrc", false, ".zshrc"), ("archive.tar.gz", false, "archive.tar"),
]) @MainActor
func renameFieldSelectsTheNameUpToTheLastExtension(name: String, isDirectory: Bool, expected: String) async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let url = URL(filePath: pane.directoryPath).appending(component: name)
        if isDirectory { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        else { try Data().write(to: url) }
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        let row = try #require((0..<pane.table.numberOfRows).first { row in
            (pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: row, makeIfNecessary: true) as? NSTextField)?.stringValue == name
        })
        pane.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        #expect(pane.handle(key: KeyStroke("c")))
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.string == name)
        #expect((editor.string as NSString).substring(with: editor.selectedRange()) == expected)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test(arguments: ["c", "o"]) @MainActor func nameInputDefersToIMEAndCancelsWhenFocusLeaves(command: String) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        #expect(pane.handle(key: KeyStroke(command)))
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        editor.setMarkedText("かな", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        for action in [#selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)),
                       #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))] {
            #expect(!pane.control(field, textView: editor, doCommandBy: action))
        }
        editor.insertText("仮名", replacementRange: editor.markedRange())
        #expect(!editor.hasMarkedText() && !pane.isOperating)
        for _ in 0..<2 { try sendEditorKey("d", code: 2, in: window) }
        #expect(editor.string.contains("dd") && !pane.isOperating)
        #expect(window.makeFirstResponder(pane.table))
        try await waitFor { pane.table.numberOfRows == 35 && field.superview == nil }
        #expect(pane.previewEntry?.name == "0.txt")
    }
}

@Test @MainActor func editMenuUsesTheFieldEditorsStandardActions() async throws {
    try await withBrowser { browser, window in
        let menu = try #require(TsuzuraApp.makeMainMenu().items.compactMap(\.submenu).first { $0.title == "編集" })
        #expect(browser.activePane.handle(key: KeyStroke("o")))
        let editor = try #require(window.firstResponder as? NSTextView)
        let actions: [(String, Selector)] = [("a", #selector(NSText.selectAll(_:))), ("c", #selector(NSText.copy(_:))),
                                              ("x", #selector(NSText.cut(_:))), ("v", #selector(NSText.paste(_:))),
                                              ("z", Selector(("undo:")))]
        for (key, action) in actions {
            let item = try #require(menu.items.first { $0.keyEquivalent == key })
            #expect(item.keyEquivalentModifierMask == .command && item.action == action && item.target == nil)
        }
        editor.insertText("temporary", replacementRange: editor.selectedRange())
        #expect(editor.tryToPerform(#selector(NSText.selectAll(_:)), with: nil))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 9))
        #expect(editor.tryToPerform(Selector(("undo:")), with: nil))
        #expect(editor.string.isEmpty)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test(arguments: ["path", "z", "e", "f", "/"]) @MainActor
func locationAndSearchInputUseTheSameTextMovement(command: String) async throws {
    try await withBrowser { browser, window in
        switch command {
        case "path": window.sendEvent(try pathEntryKey(in: window))
        case "z": _ = try beginVisitedInput(in: window)
        case "e": _ = try beginRecentFileInput(in: window)
        default: #expect(browser.activePane.handle(key: KeyStroke(command)))
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("alpha beta", replacementRange: editor.selectedRange())
        editor.selectAll(nil)
        try sendEditorKey("\u{F703}", code: 124, modifiers: [.numericPad, .function], in: window)
        #expect(editor.selectedRange() == NSRange(location: 10, length: 0))
        try sendEditorKey("\u{F729}", code: 115, modifiers: .function, in: window)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        try sendEditorKey("\u{F72B}", code: 119, modifiers: .function, in: window)
        #expect(editor.selectedRange() == NSRange(location: 10, length: 0))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func questionMarkStartsReverseSearchAndReachesTheFieldEditor() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let layout = try #require(ASCIIKeyboardLayout())
        let directKey = layout.keyCode(for: "?")
        let code = try #require(directKey ?? (UInt16(0)..<128).first { layout.key(for: $0, shifted: true) == "?" })
        let modifiers: NSEvent.ModifierFlags = directKey == nil ? .shift : []

        try sendEditorKey("?", code: code, modifiers: modifiers, in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == "? 名前を検索")

        try sendEditorKey("?", code: code, modifiers: modifiers, in: window)
        #expect(window.firstResponder === editor && editor.string == "?")
        editor.selectAll(nil)
        editor.insertText(".txt", replacementRange: editor.selectedRange())
        #expect(pane.previewEntry?.name == "34.txt")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table && pane.previewEntry?.name == "0.txt")
    }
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
    try sendEditorKey("e", code: 14, in: window)
    return try #require(window.firstResponder as? NSTextView)
}

@MainActor
private func statusField(of pane: PaneController) throws -> NSTextField {
    let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
    return try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
}

@Test @MainActor func descendantPickerPreviewsTheSelectionAndReturnsToTheListCursor() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let docs = root.appending(component: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        let first = docs.appending(component: "alpha.md")
        let second = docs.appending(component: "bravo.md")
        try Data("# Alpha\n".utf8).write(to: first)
        try Data("# Bravo\n".utf8).write(to: second)
        _ = pane.handle(key: KeyStroke("g", modifiers: .shift))
        let cursor = try #require(pane.previewEntry)
        let preview = browser.preview
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let heading = try #require(stack.arrangedSubviews.first as? NSTextField)

        try sendEditorKey("f", code: 3, in: window)
        let input = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { list.selectedRow == 0 && heading.stringValue == "0.rtf" }

        @MainActor func expectMarkdown(_ file: URL, title: String) async throws {
            try await waitFor { list.selectedPath == file.path && heading.stringValue == file.lastPathComponent }
            while let task = preview.pending ?? preview.textRead { await task.value }
            let web = try #require(preview.webPreview)
            try #require(!web.isHidden)
            #expect(try await web.evaluateJavaScript("document.querySelector('h1')?.textContent") as? String == title)
            #expect(try await web.evaluateJavaScript("document.querySelectorAll('.match').length") as? Int == 0)
        }

        input.insertText(".md", replacementRange: input.selectedRange())
        try await expectMarkdown(first, title: "Alpha")
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try await expectMarkdown(second, title: "Bravo")
        input.doCommand(by: #selector(NSResponder.moveUp(_:)))
        input.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await waitFor { pane.inputMode == .navigation && !pane.isLoading && !preview.isUpdating }
        #expect(heading.stringValue == cursor.name && pane.previewEntry?.path == cursor.path)
        #expect(preview.webPreview?.isHidden == true)
    }
}

@Test @MainActor func descendantPickerReturnsToTheListCursorWhenThereAreNoMatches() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        _ = pane.handle(key: KeyStroke("g", modifiers: .shift))
        let cursor = try #require(pane.previewEntry)
        let preview = browser.preview
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let heading = try #require(stack.arrangedSubviews.first as? NSTextField)

        try sendEditorKey("f", code: 3, in: window)
        let input = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { list.selectedRow == 0 && heading.stringValue == "0.rtf" }
        input.insertText("no-such-candidate", replacementRange: input.selectedRange())
        try await waitFor { list.numberOfCandidates == 0 && heading.stringValue == cursor.name }
        #expect(window.firstResponder === input)
    }
}

@Test(arguments: ["z", "e"]) @MainActor
func listedPickerReturnsToTheListCursorOnEscape(key: String) async throws {
    let visits = VisitedFolderStore()
    let search = RecentFileSearchFixture()
    try await withBrowser(visitedFolders: visits, recentFileSearch: search) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(component: "recent.txt")
        try Data("recent text".utf8).write(to: file)
        visits.record(folder.path)
        let cursor = try #require(pane.previewEntry)
        let preview = browser.preview
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let heading = try #require(stack.arrangedSubviews.first as? NSTextField)

        let input = try key == "z" ? beginVisitedInput(in: window) : beginRecentFileInput(in: window)
        if key == "e" {
            try await waitFor { search.requests.count == 1 }
            search.deliver([RecentFile(path: file.path, modificationDate: Date(), kind: .file)])
        }
        let candidate = key == "z" ? folder : file
        try await waitFor { heading.stringValue == candidate.lastPathComponent && !preview.isUpdating }

        input.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await waitFor { !pane.isLoading && !preview.isUpdating }
        #expect(window.firstResponder === pane.table)
        #expect(heading.stringValue == cursor.name)
    }
}

@Test(arguments: [
    ("Project sources", "Project sources", "deep"),
    ("prjsrcs ガイド", "Project sources/deep", "ガイド.txt"),
    ("prjsrcs 手引", "Project sources/deep", "手引.rtfd"),
]) @MainActor
func descendantInputUsesRelativePathsAndWaitsForMatchingOnEnter(query: String, destinationPath: String, focusedName: String) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(path: "Project sources/deep", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(component: "ガイド.txt", directoryHint: .notDirectory)
        try Data().write(to: file)
        let package = folder.appending(component: "手引.rtfd", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try sendEditorKey("f", code: 3, in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == "このフォルダの配下を絞り込む")
        #expect(editor.string.isEmpty)

        let status = try statusField(of: pane)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor {
            status.stringValue.hasSuffix(" 件") && Int(status.stringValue.dropLast(2)) == list.numberOfCandidates
        }
        try #require(list.numberOfCandidates == 39)
        let table = try #require(list.documentView as? FileTableView)
        #expect(table.indexOfColumn(GitStatusField.columnID) == 0)
        #expect(table.rect(ofColumn: 0).width == 18)
        let first = try #require(table.view(atColumn: table.indexOfColumn("name"), row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(first.stringValue == "0.txt")
        let selectionBeforeTyping = try #require(list.selectedPath)

        editor.insertText("見つからない", replacementRange: editor.selectedRange())
        editor.selectAll(nil)
        editor.insertText(query, replacementRange: editor.selectedRange())
        #expect(list.selectedPath == selectionBeforeTyping)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let destination = root.appending(path: destinationPath, directoryHint: .isDirectory)
        try await waitFor {
            pane.directoryPath == destination.path && !pane.isLoading && window.firstResponder === pane.table
        }
        #expect(pane.previewEntry?.name == focusedName)
        try sendEditorKey("o", code: 31, modifiers: .command, in: window)
        try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
    }
}

@Test(arguments: [true, false]) @MainActor
func descendantEnterWithNoMatchExpiresBeforeLaterCandidatesArrive(whileMatching: Bool) async throws {
    let resumeListing = DispatchSemaphore(value: 0)
    let search = DescendantSearch(git: GitDescendantListing { _, isCancelled, _, visit in
        guard visit(Data("0.txt\0".utf8)),
              resumeListing.wait(timeout: .now() + 10) == .success, !isCancelled() else { return .stopped }
        _ = visit(Data("Project/late-file.txt\0".utf8))
        return .finished
    })
    defer { resumeListing.signal() }
    try await withBrowser(fixtureExtension: "txt", descendantSearch: search) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(component: "late-file.txt")
        try Data().write(to: file)
        try sendEditorKey("f", code: 3, in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        let status = try statusField(of: pane)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { status.stringValue == "列挙中…　1 件" && list.numberOfCandidates == 1 }

        editor.insertText("late-file", replacementRange: editor.selectedRange())
        if !whileMatching { try await waitFor { list.numberOfCandidates == 0 } }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { status.stringValue == "Enter 時点の一致 0 件　列挙中…　1 件" }
        #expect(window.firstResponder === editor)
        #expect(pane.directoryPath == root.path)

        resumeListing.signal()
        try await waitFor { status.stringValue == "3 件" && list.selectedPath == file.path }
        #expect(window.firstResponder === editor)
        #expect(pane.directoryPath == root.path)

        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.path == file.path }
    }
}

@Test @MainActor func descendantInputRescansAfterEscapeAndClosesWhenFocusLeaves() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let status = try statusField(of: pane)
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        try sendEditorKey("f", code: 3, in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("0.txt", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)

        try Data().write(to: root.appending(component: "new.txt"))
        try sendEditorKey("f", code: 3, in: window)
        try await waitFor { status.stringValue == "36 件" }
        let reopened = try #require(window.firstResponder as? NSTextView)
        reopened.insertText("見つからない", replacementRange: reopened.selectedRange())
        reopened.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { status.stringValue == "一致する項目がありません　36 件" }
        #expect(window.firstResponder === reopened)
        #expect(window.makeFirstResponder(pane.table))
        try await waitFor { pane.inputMode == .navigation && status.stringValue.isEmpty }
        #expect(pane.directoryPath == root.path)
    }
}

@Test @MainActor func recentFileInputFiltersByPathAndNavigatesToTheFileWithBackHistory() async throws {
    let search = RecentFileSearchFixture()
    let guideIcon = NSImage(size: NSSize(width: 16, height: 16))
    let loader = FileIconLoader(read: { $0.hasSuffix("/Work/guide.rtfd") ? guideIcon : nil })
    try await withBrowser(recentFileSearch: search, iconLoader: loader) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let note = folder.appending(component: "notes.txt")
        let guide = folder.appending(component: "guide.rtfd", directoryHint: .isDirectory)
        try Data("recent note\n".utf8).write(to: note)
        try FileManager.default.createDirectory(at: guide, withIntermediateDirectories: false)

        try sendEditorKey("g", code: 5, in: window)
        try sendEditorKey("r", code: 15, in: window)
        #expect(window.firstResponder === pane.table)
        #expect(search.requests.isEmpty)

        let editor = try beginRecentFileInput(in: window)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == "最近更新されたファイルを絞り込む")
        #expect(editor.string.isEmpty)
        let status = try statusField(of: pane)
        #expect(status.stringValue == "検索中…")
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.handle(key: KeyStroke("d")))
        #expect(!pane.isOperating)
        try await waitFor { search.requests.count == 1 }
        #expect(search.requests.first?.home.path == root.path)

        let now = Date()
        let noteDate = now.addingTimeInterval(-120)
        search.deliver([
            RecentFile(path: note.path, modificationDate: noteDate, kind: .file),
            RecentFile(path: guide.path, modificationDate: now, kind: .package),
        ])
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        try await waitFor { table.numberOfRows == 2 }
        #expect(list.selectedRow == 0)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(table.tableColumns.first?.identifier.rawValue == "icon")
        #expect(table.rect(ofColumn: 0).width == 34)
        let icon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSImageView)
        let first = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? FileCandidateView)
        let modified = try #require(table.view(atColumn: 2, row: 0, makeIfNecessary: true) as? NSTextField)
        try await waitFor { icon.image === guideIcon }
        #expect(first.name.stringValue == "guide.rtfd")
        #expect(first.folder.stringValue == "~/Work")
        #expect(first.folder.lineBreakMode == .byTruncatingHead)
        #expect(first.name.frame.maxX < first.folder.frame.minX && first.folder.frame.width > 0)
        let title = try #require(first.name.cell?.titleRect(forBounds: first.name.bounds))
        #expect(title.width >= first.name.attributedStringValue.size().width)
        if !first.effectiveAppearance.hasHighContrast {
            #expect(first.name.alphaValue > first.folder.alphaValue)
        }
        #expect(modified.stringValue == FileListDate.string(now))
        let metadata = try #require(browser.preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let grid = try #require(metadata.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let previewDate = try #require(grid.cell(atColumnIndex: 1, rowIndex: 2).contentView as? NSTextField)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.selectedRow == 1)
        #expect(first.name.textColor != first.folder.textColor)
        #expect(previewDate.stringValue == FileListDate.string(noteDate))
        #expect(try await previewSource(browser.preview) == "recent note\n")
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
        try sendEditorKey("i", code: 34, modifiers: .command, in: window)
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.path == note.path }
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
        let table = try #require(list.documentView as? NSTableView)
        try await waitFor { list.selectedRow == 0 }
        let icon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSImageView)
        let expectedIcon = try #require(NSWorkspace.shared.icon(for: .item).tiffRepresentation)
        #expect(icon.image?.tiffRepresentation == expectedIcon)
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

@Test @MainActor func closingWindowCancelsRecentFileSearch() async throws {
    let search = RecentFileSearchFixture()
    try await withBrowser(recentFileSearch: search) { _, window in
        _ = try beginRecentFileInput(in: window)
        try await waitFor { search.requests.count == 1 }
        window.close()
        try await waitFor { search.cancellations == 1 }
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
        try await waitFor { status.stringValue == "最近更新されたファイルが見つかりません" }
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
        let label = try #require(candidates.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(label.stringValue == "~/Alpha")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && window.firstResponder === pane.table }
        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == root.path }
        try sendEditorKey("i", code: 34, modifiers: .command, in: window)
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.name == "marker.txt" }
        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == root.path }
        let reopened = try beginVisitedInput(in: window)
        reopened.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
        #expect(pane.directoryPath == root.path)
    }
}

@Test @MainActor func visitedInputShowsGitRootsAndNavigatesToTheSelectedRoot() async throws {
    let visits = VisitedFolderStore()
    try await withBrowser(visitedFolders: visits) { browser, window in
        let pane = browser.activePane
        let home = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let repo = home.appending(component: "repo", directoryHint: .isDirectory)
        let child = repo.appending(component: "Sources", directoryHint: .isDirectory)
        let linked = home.appending(component: "linked", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        try manager.createDirectory(at: repo.appending(component: ".git"), withIntermediateDirectories: false)
        try manager.createDirectory(at: linked, withIntermediateDirectories: false)
        try Data("gitdir: ../repo/.git/worktrees/linked\n".utf8).write(to: linked.appending(component: ".git"))
        for folder in [repo, linked, linked, child, child, child] { visits.record(folder.path) }
        _ = await visits.refreshGitRoots()

        let editor = try beginVisitedInput(in: window)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        #expect(list.selectedPath == linked.path)
        window.contentView?.layoutSubtreeIfNeeded()
        let icon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? GitRootIconView)
        let logo = try #require(icon.image)
        #expect(logo === GitIcons.repository && logo.isTemplate)
        #expect(icon.contentTintColor == .white)
        #expect(table.view(atColumn: 0, row: 1, makeIfNecessary: true) is GitRootIconView)
        #expect(table.view(atColumn: 0, row: 2, makeIfNecessary: true) is FileIconView)
        editor.insertText("Sources", replacementRange: editor.selectedRange())
        #expect(list.selectedPath == child.path)
        #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: true) is FileIconView)
        editor.insertText("repo", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        #expect(list.selectedPath == repo.path)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == repo.path && window.firstResponder === pane.table }
    }
}

@Test(arguments: [true, false]) @MainActor
func visitedRootScanOnlyReordersWithinTheDeadline(inTime: Bool) async throws {
    let visits = VisitedFolderStore()
    try await withBrowser(visitedFolders: visits) { browser, window in
        let pane = browser.activePane
        pane.visitedRootRefreshLimit = inTime ? .seconds(60) : .zero
        let home = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let repo = home.appending(component: "app-repo", directoryHint: .isDirectory)
        let child = repo.appending(component: "app-docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appending(component: ".git"), withIntermediateDirectories: false)
        for folder in [repo, child, child] { visits.record(folder.path) }
        let editor = try beginVisitedInput(in: window)
        editor.insertText("app", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        #expect(list.selectedPath == child.path)
        let refresh = try #require(pane.visitedRootTask)
        await refresh.value
        #expect(editor.string == "app")
        #expect(list.selectedPath == (inTime ? repo.path : child.path))
        editor.insertText("-", replacementRange: editor.selectedRange())
        #expect(list.selectedPath == repo.path)
    }
}

@Test @MainActor func visitedRootScanDoesNotMoveAnExplicitSelection() async throws {
    let visits = VisitedFolderStore()
    try await withBrowser(visitedFolders: visits) { browser, window in
        let pane = browser.activePane
        let home = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let repo = home.appending(component: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(component: ".git"), withIntermediateDirectories: true)
        visits.record(repo.path)
        visits.record(home.appending(component: "other").path)
        visits.record(home.appending(component: "other").path)
        pane.visitedRootRefreshLimit = .seconds(60)
        let editor = try beginVisitedInput(in: window)
        let refresh = try #require(pane.visitedRootTask)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.selectedPath == repo.path)
        #expect(refresh.isCancelled)
        await refresh.value
        _ = await visits.refreshGitRoots()
        #expect(list.selectedRow == 1 && list.selectedPath == repo.path)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        _ = try beginVisitedInput(in: window)
        #expect(list.selectedRow == 0 && list.selectedPath == repo.path)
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
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        let icon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSImageView)
        let expectedIcon = try #require(NSWorkspace.shared.icon(for: .folder).tiffRepresentation)
        #expect(icon.image?.tiffRepresentation == expectedIcon)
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

@Test @MainActor func longPathsDrawEllipsesAtTheRequestedEnd() async throws {
    try await withBrowser { browser, window in
        window.setContentSize(NSSize(width: 470, height: 420))
        let pane = browser.activePane
        let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        // 途中で切れても「…」と区別できるように、背の高い文字を並べる。
        let text = String(repeating: "H", count: 150) + "/END"
        let candidate = PathCandidate(path: pane.directoryPath, displayPath: text,
                                      matches: [(text as NSString).range(of: "END")], modificationDate: nil)
        path.show(path: text, active: true)
        pane.setStatus(text)
        list.show([candidate], lineBreakMode: .byTruncatingHead)
        window.contentView?.layoutSubtreeIfNeeded()
        try expectTruncation(path, atHead: true)
        try expectTruncation(statusField(of: pane), atHead: false)
        let head = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        try expectTruncation(head, atHead: true)

        list.show([candidate])
        window.contentView?.layoutSubtreeIfNeeded()
        let tail = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        try expectTruncation(tail, atHead: false)
    }
}

@MainActor
private func expectTruncation(_ field: NSTextField, atHead: Bool, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let bitmap = try #require(field.bitmapImageRepForCachingDisplay(in: field.bounds))
    field.cacheDisplay(in: field.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / field.bounds.width
    try #require(field.bounds.width >= 64, sourceLocation: sourceLocation)
    // 左右の余白を飛ばし、最初の文字の端から「…」の幅に収まる6 ptを調べる。
    func inkHeight(fromRight: Bool) throws -> CGFloat {
        func hasInk(_ offset: Int, _ y: Int) -> Bool {
            let x = fromRight ? bitmap.pixelsWide - 1 - offset : offset
            return (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1
        }
        let rows = 0..<bitmap.pixelsHigh
        let edge = try #require((0..<Int(24 * scale)).first { offset in
            rows.contains { hasInk(offset, $0) }
        }, sourceLocation: sourceLocation)
        let columns = edge..<(edge + Int(6 * scale))
        return CGFloat(rows.filter { y in columns.contains { hasInk($0, y) } }.count) / scale
    }
    let ellipsis = try inkHeight(fromRight: !atHead)
    let name = try inkHeight(fromRight: atHead)
    // 11 ptのステータス行と13 ptのパスで、どちらも「…」と英大文字の中間に境界を置く。
    let halfFontSize = try #require(field.font, sourceLocation: sourceLocation).pointSize / 2
    #expect(ellipsis < halfFontSize, sourceLocation: sourceLocation)
    #expect(name >= halfFontSize, sourceLocation: sourceLocation)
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
        #expect(table.tableColumns.first?.identifier.rawValue == "icon")
        let visited = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(visited.stringValue.hasSuffix("/EndFolder"))
        #expect(visited.lineBreakMode == .byTruncatingHead)

        window.sendEvent(try pathEntryKey(in: window))
        #expect(window.firstResponder === editor)
        #expect(editor.string == root.path + "/")
        #expect(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.placeholderString == nil)
        try await waitFor { !list.isHidden }
        #expect(table.tableColumns.first?.identifier.rawValue == "icon")
        let completion = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(completion.stringValue == parentName)
        #expect(completion.lineBreakMode == .byTruncatingTail)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test(arguments: [false, true]) @MainActor
func folderCandidatesUseThePaneIconInBothAppearances(dark: Bool) async throws {
    let visits = VisitedFolderStore()
    // macOSのファイル固有アイコンの取得時間を、候補の表示とキャッシュの検証から外す。
    let folderIcon = NSImage(size: NSSize(width: 16, height: 16))
    let loader = FileIconLoader(read: { $0.hasSuffix("/Custom") ? folderIcon : nil })
    try await withBrowser(visitedFolders: visits, iconLoader: loader) { browser, window in
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if dark { window.setContentSize(NSSize(width: 470, height: 420)) }
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Custom", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        visits.record(folder.path)
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        let paneIcon = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("icon"), row: 0, makeIfNecessary: true) as? NSImageView)
        try await waitFor { paneIcon.image === folderIcon }

        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        let editor = try beginVisitedInput(in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        let visitedIcon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSImageView)
        #expect(visitedIcon.image === folderIcon)
        #expect(visitedIcon.frame.height == paneIcon.frame.height)
        if !dark { #expect(visitedIcon.frame.width == paneIcon.frame.width) }
        #expect(table.rowView(atRow: 0, makeIfNecessary: true)?.isSelected == true)

        window.sendEvent(try pathEntryKey(in: window))
        editor.insertText("Cus", replacementRange: editor.selectedRange())
        try await waitFor { table.numberOfRows == 1 }
        window.contentView?.layoutSubtreeIfNeeded()
        let completionIcon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSImageView)
        #expect(completionIcon.image === folderIcon)
        #expect(completionIcon.frame.size == visitedIcon.frame.size)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

@Test @MainActor func iconViewKeepsTheCurrentImageAndRestoresItSynchronouslyOnReuse() async throws {
    let folderPath = "/Custom"
    let icon = NSImage(size: NSSize(width: 16, height: 16))
    let loader = FileIconLoader(read: { $0 == folderPath ? icon : nil })
    let view = FileIconView(icons: FileIconCache(loader: loader))
    view.show(path: folderPath, isDirectory: true)
    view.show(path: folderPath, isDirectory: true)
    try await waitFor { view.image === icon }

    view.show(path: folderPath, isDirectory: true)
    #expect(view.image === icon)
    view.show(path: "/missing.txt", isDirectory: false)
    #expect(view.image !== icon)
    view.show(path: folderPath, isDirectory: true)
    #expect(view.image === icon)
}

@Test @MainActor func paneReloadKeepsTheOldIconUntilItHasReadTheNewCustomIcon() async throws {
    let fixture = IconReadFixture()
    defer { fixture.completePendingReads() }
    let loader = FileIconLoader(read: { path in
        guard path.hasSuffix("/Custom") else { return nil }
        return await fixture.read(path)
    })
    let oldImage = NSImage(size: NSSize(width: 16, height: 16))
    let replacement = NSImage(size: NSSize(width: 16, height: 16))
    try await withBrowser(iconLoader: loader) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "Custom", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        let cell = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("icon"), row: 0, makeIfNecessary: true) as? NSImageView)
        try await waitFor { fixture.reads == [folder.path] }
        fixture.complete(folder.path, with: oldImage)
        try await waitFor { cell.image === oldImage }

        pane.applicationDidBecomeActive()
        try await waitFor { !pane.isLoading }
        let refreshed = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("icon"), row: 0, makeIfNecessary: true) as? NSImageView)
        try await waitFor { fixture.reads == [folder.path, folder.path] }
        #expect(refreshed.image === oldImage)
        fixture.complete(folder.path, with: replacement)
        try await waitFor { refreshed.image === replacement }
    }
}

@Test @MainActor func fileIconCacheKeepsARevisitedEntryWhenItExceedsItsLimit() {
    let cache = FileIconCache(loader: FileIconLoader(read: { _ in nil }))
    let keys = (0...256).map { FileIconCache.Key(path: Data("/\($0)".utf8), isDirectory: true) }
    let icon = NSImage(size: NSSize(width: 16, height: 16))
    for key in keys.dropLast() { cache.store(icon, for: key, generation: cache.generation) }
    let view = FileIconView(icons: cache)
    view.show(path: "/0", isDirectory: true)
    #expect(view.image === icon)
    cache.store(icon, for: keys[256], generation: cache.generation)
    #expect(cache[keys[1]] == nil)
    #expect(keys.dropFirst(2).allSatisfy { cache[$0] != nil })
    let reused = FileIconView(icons: cache)
    reused.show(path: "/0", isDirectory: true)
    #expect(reused.image === icon)
}

@MainActor
private final class IconReadFixture {
    private var replies: [String: [CheckedContinuation<NSImage?, Never>]] = [:]
    private(set) var reads: [String] = []

    func read(_ path: String) async -> NSImage? {
        reads.append(path)
        return await withCheckedContinuation { replies[path, default: []].append($0) }
    }

    func complete(_ path: String, with icon: NSImage?) {
        guard let reply = replies[path]?.popLast() else { return }
        reply.resume(returning: icon)
    }

    func completePendingReads() {
        for waiting in replies.values {
            for reply in waiting { reply.resume(returning: nil) }
        }
        replies.removeAll()
    }
}

@MainActor
private final class IconReadClock {
    private var now: Duration = .zero
    private var closed = false
    private var waiting: [(deadline: Duration, continuation: CheckedContinuation<Void, Never>)] = []
    var waitingCount: Int { waiting.count }

    func sleep(for delay: Duration) async {
        guard !closed else { return }
        await withCheckedContinuation { waiting.append((now + delay, $0)) }
    }

    func advance(by duration: Duration) {
        now += duration
        let ready = waiting.filter { $0.deadline <= now }
        waiting.removeAll { $0.deadline <= now }
        for item in ready { item.continuation.resume() }
    }

    func close() {
        closed = true
        for item in waiting { item.continuation.resume() }
        waiting.removeAll()
    }
}

@Test @MainActor func stalledFolderPreviewIconsLeaveSlotsForPaneIcons() async throws {
    let fixture = IconReadFixture()
    let clock = IconReadClock()
    defer {
        clock.close()
        fixture.completePendingReads()
    }
    let loader = FileIconLoader(sleep: clock.sleep, read: fixture.read)
    let preview = FileIconCache(loader: loader, isLowPriority: true)
    let pane = FileIconCache(loader: loader)
    let folderIcons = (1...4).map { index in
        let view = FileIconView(icons: preview)
        view.show(path: "/preview-\(index)", isDirectory: false)
        return view
    }
    try await waitFor { fixture.reads == ["/preview-1"] && clock.waitingCount == 1 }
    clock.advance(by: .seconds(2))
    try await waitFor { loader.occupiedSlots == 0 }
    let paneIcons = (1...4).map { index in
        let view = FileIconView(icons: pane)
        view.show(path: "/pane-\(index)", isDirectory: false)
        return view
    }
    try await waitFor { fixture.reads.count == 5 }
    #expect(Set(fixture.reads.dropFirst()) == Set((1...4).map { "/pane-\($0)" }))
    withExtendedLifetime((folderIcons, paneIcons)) {}
}

@Test @MainActor func stalledIconReadsReleaseSlotsAndLateResultsDoNotReleaseThemAgain() async throws {
    let fixture = IconReadFixture()
    let clock = IconReadClock()
    defer {
        clock.close()
        fixture.completePendingReads()
    }
    let loader = FileIconLoader(sleep: clock.sleep, read: fixture.read)
    let cache = FileIconCache(loader: loader)
    let paths = (1...9).map { "/\($0)" }
    let views = paths.map { path in
        let view = FileIconView(icons: cache)
        view.show(path: path, isDirectory: false)
        return view
    }

    try await waitFor { fixture.reads.count == 4 && clock.waitingCount == 4 }
    #expect(Set(fixture.reads) == Set(paths.prefix(4)))
    clock.advance(by: .seconds(1))
    #expect(clock.waitingCount == 4)
    clock.advance(by: .seconds(1))
    try await waitFor { fixture.reads.count == 8 && clock.waitingCount == 4 }
    #expect(fixture.reads.contains("/5"))

    let late = NSImage(size: NSSize(width: 16, height: 16))
    fixture.complete("/1", with: late)
    try await waitFor { views[0].image === late }
    #expect(!fixture.reads.contains("/9"))

    fixture.complete("/5", with: nil)
    try await waitFor { fixture.reads.contains("/9") && clock.waitingCount == 5 }
    withExtendedLifetime(views) {}
}

@Test @MainActor func timedOutIconReadsStillCountTowardTheUnfinishedReadLimit() async throws {
    let fixture = IconReadFixture()
    let clock = IconReadClock()
    defer {
        clock.close()
        fixture.completePendingReads()
    }
    let loader = FileIconLoader(sleep: clock.sleep, read: fixture.read)
    let cache = FileIconCache(loader: loader)
    let views = (1...18).map { number in
        let view = FileIconView(icons: cache)
        view.show(path: "/\(number)", isDirectory: false)
        return view
    }

    for batch in 1...4 {
        try await waitFor { fixture.reads.count == batch * 4 && clock.waitingCount == 4 }
        clock.advance(by: .seconds(2))
    }
    try await waitFor { loader.occupiedSlots == 0 || fixture.reads.count > 16 }
    try #require(Set(fixture.reads) == Set((1...16).map { "/\($0)" }))

    let late = NSImage(size: NSSize(width: 16, height: 16))
    fixture.complete("/1", with: late)
    try await waitFor { views[0].image === late && fixture.reads.contains("/17") }
    #expect(fixture.reads.count == 17)
    fixture.complete("/2", with: nil)
    try await waitFor { fixture.reads.contains("/18") }
    withExtendedLifetime(views) {}
}

@Test @MainActor func iconViewKeepsOnlyTheResultForItsNewPath() async throws {
    let fixture = IconReadFixture()
    defer { fixture.completePendingReads() }
    let loader = FileIconLoader(read: fixture.read)
    let cache = FileIconCache(loader: loader)
    let view = FileIconView(icons: cache)
    let firstPathView = FileIconView(icons: cache)
    let first = NSImage(size: NSSize(width: 16, height: 16))
    let second = NSImage(size: NSSize(width: 16, height: 16))
    view.show(path: "/A", isDirectory: false)
    view.show(path: "/B", isDirectory: false)
    firstPathView.show(path: "/A", isDirectory: false)
    try await waitFor { fixture.reads.count == 2 }
    fixture.complete("/B", with: second)
    try await waitFor { view.image === second }
    fixture.complete("/A", with: first)
    try await waitFor { firstPathView.image === first }
    #expect(view.image === second)
}

@Test @MainActor func iconViewsInDifferentPanesShareOneInFlightRead() async throws {
    let fixture = IconReadFixture()
    defer { fixture.completePendingReads() }
    let loader = FileIconLoader(read: fixture.read)
    let cache = FileIconCache(loader: loader)
    let first = FileIconView(icons: cache)
    let second = FileIconView(icons: FileIconCache(loader: loader))
    let icon = NSImage(size: NSSize(width: 16, height: 16))
    let cachedPath = FileIconCache.Key(path: Data("/cached".utf8), isDirectory: false)
    cache.store(NSImage(size: NSSize(width: 16, height: 16)), for: cachedPath, generation: cache.generation)
    first.show(path: "/same", isDirectory: false, contentType: .pdf)
    try await waitFor { fixture.reads.count == 1 }
    #expect(first.image?.tiffRepresentation == NSWorkspace.shared.icon(for: .pdf).tiffRepresentation)
    first.show(path: "/cached", isDirectory: false)
    second.show(path: "/same", isDirectory: false)
    first.show(path: "/same", isDirectory: false)
    fixture.complete("/same", with: icon)
    try await waitFor { first.image === icon && second.image === icon }
    #expect(fixture.reads == ["/same"])
}

@Test @MainActor func iconRefreshWaitsForTheEarlierReadThenLoadsTheNewIcon() async throws {
    let fixture = IconReadFixture()
    defer { fixture.completePendingReads() }
    let loader = FileIconLoader(read: fixture.read)
    let cache = FileIconCache(loader: loader)
    let view = FileIconView(icons: cache)
    let anotherPane = FileIconView(icons: FileIconCache(loader: loader))
    let old = NSImage(size: NSSize(width: 16, height: 16))
    let updated = NSImage(size: NSSize(width: 16, height: 16))
    view.show(path: "/same", isDirectory: true)
    anotherPane.show(path: "/same", isDirectory: true)
    try await waitFor { fixture.reads.count == 1 }
    cache.invalidate()
    view.show(path: "/same", isDirectory: true)
    fixture.complete("/same", with: old)
    try await waitFor { anotherPane.image === old && fixture.reads.count == 2 }
    #expect(view.image !== old)
    fixture.complete("/same", with: updated)
    try await waitFor { view.image === updated }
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
    try await withBrowser(fixtureExtension: "txt") { browser, window in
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
        try sendEditorKey("i", code: 34, modifiers: .command, in: window)
        try await waitFor { pane.directoryPath == child.path && pane.table.numberOfRows == 0 }
    }
}

@Test(arguments: ["i", "a"]) @MainActor
func pathEditingFromListSupportsTypingHistoryAndEscape(key: String) async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let directory = root.appending(component: String(repeating: "幅", count: 75), directoryHint: .isDirectory)
        let child = directory.appending(component: "ia", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        window.sendEvent(try pathEntryKey(in: window))
        let setupEditor = try #require(window.firstResponder as? NSTextView)
        setupEditor.insertText(directory.path, replacementRange: setupEditor.selectedRange())
        try sendEditorKey("\r", code: 36, in: window)
        try await waitFor { pane.directoryPath == directory.path && pane.table.numberOfRows == 1 }

        window.sendEvent(try pathEntryKey(in: window))
        let commandLEditor = try #require(window.firstResponder as? NSTextView)
        let currentPath = commandLEditor.string
        #expect(currentPath == directory.path + "/")
        try sendEditorKey("\u{1b}", code: 53, in: window)

        let layout = try #require(ASCIIKeyboardLayout())
        let i = try #require(layout.keyCode(for: "i"))
        let a = try #require(layout.keyCode(for: "a"))
        let startKeyCode = key == "i" ? i : a
        let initialText = key == "i" ? "" : currentPath
        for prefix in [KeyStroke("w", modifiers: .control), KeyStroke(":")] {
            #expect(pane.handle(key: prefix))
            try sendEditorKey(key, code: startKeyCode, in: window)
            #expect(window.firstResponder === pane.table)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKey(key, code: startKeyCode, in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.string == initialText)
        #expect(editor.selectedRange() == NSRange(location: initialText.utf16.count, length: 0))
        if key == "a" {
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(editor.visibleRect.minX > 0)
            #expect(editor.visibleRect.maxX >= editor.bounds.maxX)
        }
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { list.numberOfCandidates == 1 }
        try sendEditorKey("i", code: i, in: window)
        try sendEditorKey("a", code: a, in: window)
        #expect(window.firstResponder === editor)
        #expect(editor.string == initialText + "ia")
        try sendEditorKey("\r", code: 36, in: window)
        try await waitFor { pane.directoryPath == child.path && window.firstResponder === pane.table }

        _ = pane.handle(key: KeyStroke("o", modifiers: .command))
        try await waitFor { pane.directoryPath == directory.path && pane.previewEntry?.path == child.path }
        try sendEditorKey(key, code: startKeyCode, in: window)
        try #require(window.firstResponder is NSTextView)
        try sendEditorKey("\u{1b}", code: 53, in: window)
        #expect(window.firstResponder === pane.table)
        #expect(pane.directoryPath == directory.path)

        let modifiers: NSEvent.ModifierFlags = key == "i" ? .control : .command
        try sendEditorKey(key == "i" ? "\t" : "i", code: i, modifiers: modifiers, ignoringModifiers: "i", in: window)
        try await waitFor { pane.directoryPath == child.path && window.firstResponder === pane.table }
    }
}

@Test @MainActor func pathEntryTurnsOnHiddenFilesAndKeepsFocusAfterReload() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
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
    try await withBrowser(fixtureExtension: "txt") { browser, window in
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
        window.contentView?.layoutSubtreeIfNeeded()
        let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        let hit = try #require(window.contentView?.superview?.hitTest(point))
        #expect(hit.isDescendant(of: field))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(click)
        }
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
        try sendEditorKey("\t", code: 48, in: window)
        try await waitFor { editor.string == "Project " && !list.isHidden }
        let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(list.frame.width == field.ring.frame.width)
        #expect(list.frame.maxY == field.ring.frame.minY - 2)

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

@Test(arguments: [true, false]) @MainActor
func pathEntryNavigatesToSubstringMatchesAfterTabOrSelection(usesTab: Bool) async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let names = ["Archive Project", "Work Project"]
        for name in names {
            try FileManager.default.createDirectory(at: root.appending(component: name), withIntermediateDirectories: false)
        }
        window.sendEvent(try pathEntryKey(in: window))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("ject", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        try await waitFor { table.numberOfRows == 2 }
        #expect(list.selectedRow == nil)
        for (row, name) in names.enumerated() {
            let label = try #require(table.view(atColumn: 1, row: row, makeIfNecessary: true) as? NSTextField)
            #expect(label.stringValue == name)
        }
        let expected: String
        if usesTab {
            expected = names[0]
            editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
            #expect(editor.string == expected + "/")
        } else {
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            let status = try statusField(of: pane)
            try await waitFor { status.stringValue == "フォルダが見つかりません" }
            #expect(pane.directoryPath == root.path)
            expected = names[1]
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            #expect(editor.string == expected)
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == root.appending(component: expected).path && window.firstResponder === pane.table }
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
    try await withBrowser(fixtureExtension: "txt") { browser, window in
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

enum PathEntryTrigger {
    case commandL, click, insert, append
}

@Test(arguments: [PathEntryTrigger.commandL, .click, .insert, .append]) @MainActor
func longPathScrollsDuringEditingAndTruncatesAfterClosing(trigger: PathEntryTrigger) async throws {
    let window = RecordingBrowserWindow()
    try await withBrowser(window: window) { browser, _ in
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

        window.contentView?.layoutSubtreeIfNeeded()
        switch trigger {
        case .commandL:
            window.sendEvent(try pathEntryKey(in: window))
        case .click:
            let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
            try window.sendMouse(.leftMouseDown, at: point)
            try window.sendMouse(.leftMouseUp, at: point)
        case .insert, .append:
            let key = trigger == .insert ? "i" : "a"
            let layout = try #require(ASCIIKeyboardLayout())
            try sendEditorKey(key, code: try #require(layout.keyCode(for: key)), in: window)
        }
        let reopened = try #require(window.firstResponder as? NSTextView)
        #expect(field.lineBreakMode == .byClipping)
        #expect(field.cell?.isScrollable == true)
        if trigger == .commandL || trigger == .click {
            #expect(reopened.string == folder.path + "/")
            #expect(reopened.selectedRange() == NSRange(location: 0, length: reopened.string.utf16.count))
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let longText = String(repeating: "幅", count: 75) + "/end"
        reopened.insertText(longText, replacementRange: reopened.selectedRange())
        #expect(reopened.string.hasSuffix(longText))
        let value = field.attributedStringValue
        try #require(value.length > 0)
        let paragraph = try #require(value.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.lineBreakMode == .byClipping)
        let selection = reopened.selectedRange()
        #expect(selection == NSRange(location: reopened.string.utf16.count, length: 0))
        func expectCaretIsVisible(_ sourceLocation: SourceLocation = #_sourceLocation) {
            // 入力の直後は前の幅が残っていることがあるので、幅を確定してから測る。
            window.contentView?.layoutSubtreeIfNeeded()
            // カーソルが見える範囲の外にあると、macOS 27は空の矩形を返す。
            let caretOnScreen = reopened.firstRect(forCharacterRange: reopened.selectedRange(), actualRange: nil)
            let caret = reopened.convert(window.convertFromScreen(caretOnScreen), from: nil)
            #expect(reopened.visibleRect.minX > 0, sourceLocation: sourceLocation)
            #expect(caret.height > 0, sourceLocation: sourceLocation)
            #expect(reopened.visibleRect.contains(NSPoint(x: caret.midX, y: caret.midY)), sourceLocation: sourceLocation)
        }
        expectCaretIsVisible()
        // エディターの幅は丸められるので、文字列の幅の端数を変えて確かめる。
        for text in ["i", "W", "幅", "/"] {
            reopened.insertText(text, replacementRange: reopened.selectedRange())
            expectCaretIsVisible()
        }
        reopened.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(reopened.hasMarkedText())
        expectCaretIsVisible()
        reopened.unmarkText()

        reopened.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
        #expect(field.usesSingleLineMode)
        #expect(field.lineBreakMode == .byTruncatingHead)
        #expect(field.cell?.isScrollable == false)
        #expect(field.stringValue == "~/" + folder.lastPathComponent)

        // 同じエディターを使うほかの入力欄に余白を残さない。取り消しとフォーカスの移動の両方で確かめる。
        #expect(reopened.textContainerInset == .zero)
        window.sendEvent(try pathEntryKey(in: window))
        try #require(window.firstResponder === reopened)
        #expect(reopened.textContainerInset.width > 0)
        window.makeFirstResponder(pane.table)
        #expect(reopened.textContainerInset == .zero)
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

@Test(arguments: [false, true]) @MainActor
func nameSearchHighlightsAllMatchesUntilEscape(dark: Bool) async throws {
    try await withBrowser(fixtureExtension: "View---vIew") { browser, window in
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let pane = browser.activePane
        let table = pane.table
        let frame = try #require(window.contentView?.superview)
        let column = table.indexOfColumn("name")
        @MainActor func name(_ row: Int) throws -> FileNameField {
            try #require(table.view(atColumn: column, row: row, makeIfNecessary: true) as? FileNameField)
        }
        try sendEditorKeys("/view", in: window)
        let bitmap = try captureWindow(frame)
        for row in [0, 1] {
            let rect = table.convert(table.frameOfCell(atColumn: column, row: row), to: frame)
            @MainActor func hasMatch(_ x: CGFloat) -> Bool {
                let sample = NSRect(x: rect.minX + x, y: rect.minY, width: 9, height: rect.height)
                return pixels(in: sample, frame: frame, bitmap: bitmap).contains {
                    if row == 0 { return $0.greenComponent > 0.96 && $0.blueComponent - $0.redComponent > 0.16 }
                    return $0.blueComponent - $0.redComponent > 0.14 && $0.greenComponent < 0.94
                }
            }
            // 0.View---vIew と 1.View---vIew の両方で、区切りのハイフンには色を付けない。
            #expect(hasMatch(19))
            #expect(!hasMatch(48))
            #expect(hasMatch(68))
        }
        try sendEditorKeys("x", in: window)
        #expect(try name(0).searchQuery == "viewx")
        try send("\u{1b}", code: 53, to: window)
        try await waitFor { !pane.isLoading }
        #expect(try name(0).searchQuery.isEmpty)
        try sendEditorKeys("j?VIEW\r", in: window)
        try await waitFor { !pane.isLoading }
        #expect(table.selectedRow == 0)
        #expect(try name(0).searchQuery == "VIEW")
        try sendEditorKeys("s", in: window)
        #expect(try name(0).searchQuery.isEmpty)
        try send("\u{1b}", code: 53, to: window)
        #expect(try name(0).searchQuery == "VIEW")
        try send("\u{1b}", code: 53, to: window)
        #expect(try name(0).searchQuery.isEmpty)
        try sendEditorKeys("n", in: window)
        #expect(table.selectedRow == 34)
        #expect(try name(34).searchQuery == "VIEW")
        try sendEditorKeys("N", in: window)
        #expect(table.selectedRow == 0)
        #expect(try name(0).searchQuery == "VIEW")
    }
}

@Test @MainActor func nameSearchPreservesTruncationAndClearsDuringCopy() async throws {
    try await withBrowser(fixtureExtension: "View" + String(repeating: "H", count: 120)) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("/view\r", in: window)
        try await waitFor { !pane.isLoading }
        window.contentView?.layoutSubtreeIfNeeded()
        let field = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: 0,
                                                 makeIfNecessary: true) as? FileNameField)
        #expect(field.searchQuery == "view")
        try expectTruncation(field, atHead: false)
        try sendEditorKeys("yy", in: window)
        try #require(pane.isOperating)
        try send("\u{1b}", code: 53, to: window)
        #expect(field.searchQuery.isEmpty && pane.isOperating)
        try await waitFor { !pane.isOperating }
    }
}

@Test @MainActor func searchEmphasizesCursorAndDarkRangeTextIsLegible() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        window.appearance = NSAppearance(named: .darkAqua)
        _ = pane.handle(key: KeyStroke("v"))
        _ = pane.handle(key: KeyStroke("j"))
        let row = try #require(pane.table.rowView(atRow: 0, makeIfNecessary: true))
        let label = try #require(pane.table.view(atColumn: pane.table.indexOfColumn("name"), row: 0, makeIfNecessary: true) as? NSTextField)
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
