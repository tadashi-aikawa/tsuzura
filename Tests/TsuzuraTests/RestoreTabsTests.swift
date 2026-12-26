import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

/// 使い捨てのフォルダを作る。実際の一時フォルダは、溜まった項目が多いと一覧を読む間に時間切れになるので、親としても開かない。
private func makeFolder(containing paths: [String] = []) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    for folder in [root] + paths.map({ root.appending(path: $0, directoryHint: .isDirectory) }) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    return root
}

/// 保存した状態から、起動し直したときと同じ手順でウィンドウを作る。
@MainActor
private func relaunch(_ defaults: UserDefaults, home: URL, operations: PaneOperations = PaneOperations(),
                      visibleFrame: NSRect = roomyVisibleFrame,
                      _ test: @MainActor (BrowserWindowController, BrowserWindow) async throws -> Void) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let window = BrowserWindow()
    let browser = BrowserWindowController(defaults: defaults, home: home, preview: PreviewController { nil }, window: window,
                                          startupVisibleFrame: visibleFrame) { saved in
        PaneController(state: PaneState(restoring: saved, home: home, fileSystem: LocalFileSystem(
            recycle: { _ in throw CocoaError(.featureUnsupported) })), pasteboard: board, operations: operations, home: home,
            gitStatusLoader: GitStatusLoader(read: { _ in nil }))
    }
    browser.hideApplication = recordUnexpectedHide
    defer { browser.panes.forEach { $0.prepareForClose() } }
    try await waitFor { browser.panes.allSatisfy { !$0.isLoading } }
    try await test(browser, window)
}

@MainActor
private func savedTabs(_ defaults: UserDefaults) throws -> SavedTabs {
    let data = try #require(defaults.data(forKey: SavedTabsStore.key))
    guard case .tabs(let saved) = SavedTabs.read(data) else { throw CocoaError(.coderReadCorrupt) }
    return saved
}

@MainActor
private func quit(_ browser: BrowserWindowController) {
    AppDelegate(browser: browser).applicationWillTerminate(
        Notification(name: NSApplication.willTerminateNotification, object: NSApp))
}

@Test @MainActor func relaunchRestoresTabsSplitsAndLists() async throws {
    let defaults = MemoryDefaults()
    try await withBrowser(fixtureExtension: "txt", defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        let root = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        // 1つ目のタブ: 左右に分け、右をさらに上下に分ける。
        try sendEditorKeys("jj,M", in: window)
        try command("v", code: 9, in: window)
        try command("s", code: 1, in: window)
        try await waitFor { !browser.activePane.isLoading }
        try sendEditorKeys("jjj.", in: window)
        try await waitFor { browser.panes.allSatisfy { !$0.isLoading } }
        try command("k", code: 40, in: window)
        let workspace = try #require(browser.activePane.workspace)
        let divider = try #require(workspace.arrangement.frames(in: workspace.bounds).dividers.values.first { $0.axis == .columns })
        divider.move(to: 230)
        // 2つ目のタブ: エディター。3つ目のタブ: 一覧。
        try sendEditorKeys("t", in: window)
        try await waitFor { !browser.activePane.isLoading }
        try sendEditorKeys("ggjl", in: window)
        try await waitFor { browser.activePane.fileEditor != nil }
        let edited = try #require(browser.activePane.fileEditor?.displayURL.path)
        window.sendEvent(try editorKeyEvent("t", .command, "t", in: window))
        try await waitFor { browser.panes.count == 5 && !browser.activePane.isLoading }
        try sendEditorKeys("gTgT", in: window)
        quit(browser)
        let saved = try savedTabs(defaults)
        try #require(saved.tabs.map(\.layout.panes.count) == [3, 1, 1] && saved.selectedTab == 0 && saved.tabs[0].activePane == 1)
        #expect(saved.tabs[1].layout.panes[0].cursorPath == edited)
        #expect(saved.tabs[0].layout.panes.map(\.showsHiddenFiles) == [true, true, false])
        #expect(saved.tabs[0].layout.panes.map(\.sortOrder) == [.newestFirst, .standard, .standard])
        guard case .split(.columns, let fraction, _, _) = saved.tabs[0].layout else { Issue.record("左右の分割が無い"); return }
        #expect(fraction < 0.4)

        try await relaunch(defaults, home: root) { restored, restoredWindow in
            quit(restored)
            #expect(try savedTabs(defaults) == saved)
            #expect(restored.panes.count == 5 && !restored.tabBar.isHidden && restoredWindow.title == window.title)
            #expect(restoredWindow.firstResponder === restored.activePane.table)
            #expect(restored.panes.map(\.isActivePane) == [false, true, false, false, false])
            restoredWindow.contentView?.layoutSubtreeIfNeeded()
            #expect(restored.panes.prefix(3).map(\.view.frame) == browser.panes.prefix(3).map(\.view.frame))
            #expect(restored.panes.prefix(3).map(\.previewEntry?.path) == browser.panes.prefix(3).map(\.previewEntry?.path))

            // 裏のタブは、表示するまでビューを作らず、一覧も読まない。
            let background = Array(restored.panes.suffix(2))
            restored.panes.forEach { $0.applicationDidBecomeActive(); $0.cancelInput(); $0.refreshGitMarks() }
            restored.activePane.operations.refreshCutRows()
            background[1].reloadAfterOperation(focus: nil, removed: [])
            try sendEditorKeys("j", in: restoredWindow)
            #expect(background.allSatisfy { !$0.isViewLoaded && !$0.isLoading })
            try sendEditorKeys("gt", in: restoredWindow)
            #expect(restored.activePane === background[0] && restoredWindow.firstResponder === background[0].table)
            #expect(background[0].fileEditor == nil && background[0].directoryPath == root.path)
            try await waitFor { background[0].previewEntry?.path == edited }
            #expect(background[0].table.selectedRow == background[0].cursorIndex && !background[1].isViewLoaded)
            #expect(background[0].view.frame == background[0].workspace?.bounds)
        }
    }
}

@Test @MainActor func tabAndSplitChangesAreSavedWithoutQuitting() async throws {
    let defaults = MemoryDefaults()
    try await withBrowser(defaults: defaults, startupVisibleFrame: roomyVisibleFrame) { browser, window in
        #expect(defaults.data(forKey: SavedTabsStore.key) == nil)
        @MainActor func waitForSave(_ counts: [Int], selected: Int = 0) async throws {
            try await waitFor {
                guard defaults.data(forKey: SavedTabsStore.key) != nil else { return false }
                let saved = try savedTabs(defaults)
                return saved.tabs.map(\.layout.panes.count) == counts && saved.selectedTab == selected
            }
        }
        try command("v", code: 9, in: window)
        try await waitForSave([2])
        try sendEditorKeys("t", in: window)
        try await waitForSave([2, 1], selected: 1)
        browser.tabBar.moveSelected?(0)
        try await waitForSave([1, 2])
        browser.tabBar.close?(0)
        try await waitForSave([2])
        let workspace = try #require(browser.activePane.workspace)
        let divider = try #require(workspace.arrangement.frames(in: workspace.bounds).dividers.values.first)
        let start = workspace.convert(NSPoint(x: divider.bounds.midX, y: 200), to: nil)
        // 非表示のウィンドウはイベントをビューへ配らないので、境目へ直接渡す。
        let view = try #require(workspace.subviews.first { $0.frame == divider.bounds })
        func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let before = try savedTabs(defaults)
        view.mouseDown(with: try mouse(.leftMouseDown, x: start.x))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: start.x - 60))
        view.mouseUp(with: try mouse(.leftMouseUp, x: start.x - 60))
        #expect(try savedTabs(defaults) == before)
        try await waitFor { try savedTabs(defaults) != before }
        try command("c", code: 8, in: window)
        try await waitForSave([1])
    }
}

@Test @MainActor func brokenOrOldSavesOpenASinglePane() async throws {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let folder = root.appending(component: "最後のフォルダ", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for value: Any? in [nil, Data("{".utf8), "文字列"] {
        let defaults = MemoryDefaults()
        defaults.set(value, forKey: SavedTabsStore.key)
        defaults.set(folder.path, forKey: BrowserWindowController.lastDirectoryKey)
        try await relaunch(defaults, home: root) { browser, window in
            #expect(browser.panes.map(\.directoryPath) == [folder.path] && !browser.tabBar.isHidden)
            #expect(window.frame.size == BrowserWindow.defaultFrameSize)
        }
    }
}

private func store(_ tabs: SavedTabs, in defaults: UserDefaults) throws {
    defaults.set(try JSONEncoder().encode(tabs), forKey: SavedTabsStore.key)
}

private func singlePaneTabs(_ paths: [String]) -> SavedTabs {
    SavedTabs(tabs: paths.map { .init(layout: .pane(.init(path: $0)), activePane: 0) }, selectedTab: 0)
}

@Test @MainActor func newerSavesAreNotOverwritten() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    try store(singlePaneTabs([root.path, "/", "/usr"]), in: defaults)
    let text = String(decoding: try #require(defaults.data(forKey: SavedTabsStore.key)), as: UTF8.self)
    let newer = Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8)
    defaults.set(newer, forKey: SavedTabsStore.key)
    defaults.set("/usr", forKey: BrowserWindowController.lastDirectoryKey)
    try await relaunch(defaults, home: root) { browser, window in
        #expect(browser.panes.map(\.directoryPath) == ["/usr"])
        browser.saveWindowState()
        #expect(defaults.data(forKey: SavedTabsStore.key) == newer)
        // 並びを変えて、まとめて書く期限を迎えても残す。期限の処理は最後のフォルダも書く。
        defaults.set(nil, forKey: BrowserWindowController.lastDirectoryKey)
        try sendEditorKeys("t", in: window)
        #expect(defaults.string(forKey: BrowserWindowController.lastDirectoryKey) == nil)
        try await waitFor { defaults.string(forKey: BrowserWindowController.lastDirectoryKey) != nil }
        #expect(defaults.data(forKey: SavedTabsStore.key) == newer)
        try sendEditorKeys("t", in: window)
        quit(browser)
        #expect(browser.panes.count == 3 && defaults.data(forKey: SavedTabsStore.key) == newer)
    }
}

@Test @MainActor func savesTooLargeToTellTheirVersionAreLeftInPlace() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    let huge = Data(("{\"version\":2," + String(repeating: " ", count: 4 << 20) + "\"tabs\":[]}").utf8)
    defaults.set(huge, forKey: SavedTabsStore.key)
    defaults.set("/usr", forKey: BrowserWindowController.lastDirectoryKey)
    try await relaunch(defaults, home: root) { browser, window in
        #expect(browser.panes.map(\.directoryPath) == ["/usr"])
        try sendEditorKeys("t", in: window)
        quit(browser)
        #expect(defaults.data(forKey: SavedTabsStore.key) == huge && defaults.data(forKey: SavedTabsStore.unreadableKey) == nil)
    }
}

@Test @MainActor func splitsThatFitNoWindowAreSetAside() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    var columns = PaneTree.pane(SavedTabs.Pane(path: "/"))
    for _ in 0..<6 { columns = .split(axis: .columns, fraction: 0.5, first: columns, second: columns) }
    try store(SavedTabs(tabs: [.init(layout: columns, activePane: 0)], selectedTab: 0), in: defaults)
    let saved = try #require(defaults.data(forKey: SavedTabsStore.key))
    try await relaunch(defaults, home: root) { browser, _ in
        #expect(browser.panes.count == 1 && defaults.data(forKey: SavedTabsStore.unreadableKey) == saved)
    }
}

@Test @MainActor func tooManyTabsAreReportedInTheStatusLine() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    try store(singlePaneTabs(Array(repeating: "/", count: 500)), in: defaults)
    let before = try savedTabs(defaults)
    try await relaunch(defaults, home: root) { browser, window in
        for _ in 0..<2 {
            try sendEditorKeys("t", in: window)
            try await waitFor { try status(browser.activePane).contains("次の起動で戻せません") }
            #expect(try savedTabs(defaults) == before)
            // 上限の中へ戻れば保存し、また超えたら知らせ直す。
            browser.tabBar.close?(499)
            try await waitFor { try savedTabs(defaults) != before }
            try store(before, in: defaults)
            browser.activePane.setStatus("")
        }
    }
}

@Test @MainActor func oversizedSavesAreSetAside() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    try store(singlePaneTabs(Array(repeating: "/", count: 1001)), in: defaults)
    let oversized = try #require(defaults.data(forKey: SavedTabsStore.key))
    defaults.set("/usr", forKey: BrowserWindowController.lastDirectoryKey)
    try await relaunch(defaults, home: root) { browser, _ in
        #expect(browser.panes.map(\.directoryPath) == ["/usr"])
        #expect(defaults.data(forKey: SavedTabsStore.unreadableKey) == oversized)
        quit(browser)
        #expect(defaults.data(forKey: SavedTabsStore.key) != oversized && defaults.data(forKey: SavedTabsStore.unreadableKey) == oversized)
    }
}

@Test @MainActor func anUntouchedSecondProcessKeepsTheTabsOfTheFirst() async throws {
    let root = try makeFolder(containing: ["home/1", "home/2"])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appending(component: "home", directoryHint: .isDirectory)
    for hasSave in [true, false] {
        let defaults = MemoryDefaults()
        if hasSave { try store(singlePaneTabs([home.path]), in: defaults) }
        try await relaunch(defaults, home: home) { second, secondWindow in
            try await relaunch(defaults, home: home) { first, firstWindow in
                try sendEditorKeys("t", in: firstWindow)
                quit(first)
            }
            let saved = try savedTabs(defaults)
            try #require(saved.tabs.count == 2)
            quit(second)
            #expect(try savedTabs(defaults) == saved)
            // カーソルとフォルダが変わっただけなら、別のプロセスが保存した並びを残す。
            try sendEditorKeys("jh", in: secondWindow)
            quit(second)
            #expect(try savedTabs(defaults) == saved)
            // 両方が並びを変えたら、後から書いた方が残る。
            try command("v", code: 9, in: secondWindow)
            quit(second)
            #expect(try savedTabs(defaults).tabs.map(\.layout.panes.count) == [2])
        }
    }
}

@Test @MainActor func anEarlierLayoutChangeDoesNotOverwriteLaterTabsOfAnotherProcess() async throws {
    let root = try makeFolder(containing: ["1", "2"])
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    try store(singlePaneTabs([root.path, "/usr"]), in: defaults)
    try await relaunch(defaults, home: root) { a, aWindow in
        try await relaunch(defaults, home: root) { b, bWindow in
            try command("v", code: 9, in: aWindow)
            a.saveWindowState()
            #expect(try savedTabs(defaults).tabs.map(\.layout.panes.count) == [2, 1])
            try sendEditorKeys("t", in: bWindow)
            b.saveWindowState()
        }
        let saved = try savedTabs(defaults)
        try #require(saved.tabs.map(\.layout.panes.count) == [1, 1, 1])
        try sendEditorKeys("j", in: aWindow)
        a.saveWindowState()
        #expect(try savedTabs(defaults) == saved)
        // タブのドラッグをEscで取り消したときと同じく、並びを元へ戻す。
        a.tabBar.moveSelected?(1)
        a.tabBar.moveSelected?(0)
        a.saveWindowState()
        #expect(try savedTabs(defaults) == saved)
        // 1ペインのタブで大きさをそろえても、並びは変わらない。
        try sendEditorKeys("gt", in: aWindow)
        try #require(a.activePane.workspace?.panes.count == 1)
        try command("=", code: 24, in: aWindow)
        a.saveWindowState()
        #expect(try savedTabs(defaults) == saved)
        // 並べ替えだけでも、変えたプロセスが書く。
        a.tabBar.moveSelected?(0)
        quit(a)
        #expect(try savedTabs(defaults).tabs.map(\.layout.panes.count) == [1, 2])
    }
}

@Test @MainActor func movingFoldersAloneIsSavedOnQuit() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    try store(singlePaneTabs(["/usr/bin"]), in: defaults)
    try await relaunch(defaults, home: root) { browser, window in
        try sendEditorKeys("h", in: window)
        try await waitFor { !browser.activePane.isLoading }
        quit(browser)
        #expect(try savedTabs(defaults).tabs[0].layout.panes == [.init(path: "/usr", cursorPath: "/usr/bin")])
    }
}

@Test @MainActor func openingAFolderInASplitSavesItsDestination() async throws {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let child = root.appending(component: "child", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    try store(singlePaneTabs([root.path]), in: defaults)
    try await relaunch(defaults, home: root) { _, window in
        window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
        try await waitFor { try savedTabs(defaults).tabs[0].layout.panes.count == 2 }
        #expect(try savedTabs(defaults).tabs[0].layout.panes.map(\.path) == [root.path, child.path])
    }
}

private final class CountingDefaults: UserDefaults, @unchecked Sendable {
    private(set) var values: [String: Any] = [:]
    private(set) var tabWrites = 0
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func bool(forKey key: String) -> Bool { false }
    override func set(_ value: Double, forKey key: String) {}
    override func set(_ value: Bool, forKey key: String) {}
    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
        if key == SavedTabsStore.key { tabWrites += 1 }
    }
}

@Test @MainActor func rapidTabChangesAreWrittenOnce() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = CountingDefaults()
    try await relaunch(defaults, home: root) { browser, window in
        for _ in 0..<5 { try sendEditorKeys("t", in: window) }
        for index in [3, 1, 4] { browser.tabBar.moveSelected?(index) }
        browser.tabBar.close?(0)
        #expect(defaults.tabWrites == 0)
        try await waitFor { defaults.tabWrites > 0 }
        #expect(try defaults.tabWrites == 1 && savedTabs(defaults).tabs.count == 5)
        // 書くのを待つ間に終了しても、最後の状態を書く。
        browser.tabBar.close?(0)
        quit(browser)
        #expect(try defaults.tabWrites == 2 && savedTabs(defaults).tabs.count == 4)
        // 終了や隠す操作のあとに、待っていた保存は動かない。動けば最後のフォルダも書く。
        defaults.set(nil, forKey: BrowserWindowController.lastDirectoryKey)
        try await Task.sleep(for: BrowserWindowController.tabsSaveDelay + .milliseconds(300))
        #expect(defaults.tabWrites == 2 && defaults.string(forKey: BrowserWindowController.lastDirectoryKey) == nil)
    }
}

@Test @MainActor func continuousChangesDoNotPostponeSaving() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = CountingDefaults()
    try await relaunch(defaults, home: root) { _, window in
        let before = defaults.tabWrites
        // 待ち時間より短い間隔で操作し続ける。期限の瞬間に元の並びへ戻っていると書かれないので、毎回違う並びにする。
        for _ in 0..<30 where defaults.tabWrites == before {
            try sendEditorKeys("t", in: window)
            try await Task.sleep(for: BrowserWindowController.tabsSaveDelay / 10)
        }
        #expect(defaults.tabWrites > before)
    }
}

@Test @MainActor func theActivePaneStaysInFrontWithoutMovingFocus() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = MemoryDefaults()
    let rows = PaneTree.split(axis: .rows, fraction: 0.1, first: .pane(SavedTabs.Pane(path: root.path)), second: .pane(.init(path: root.path)))
    try store(SavedTabs(tabs: [.init(layout: rows, activePane: 0), .init(layout: rows, activePane: 0)], selectedTab: 0), in: defaults)
    try await relaunch(defaults, home: root) { browser, window in
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            let workspace = try #require(browser.activePane.workspace)
            // 上のペインの候補一覧は、下のペインへはみ出す。
            #expect(browser.activePane === workspace.panes[0] && workspace.subviews.last === browser.activePane.view)
            try sendEditorKeys("gt", in: window)
        }
        try command("v", code: 9, in: window)
        #expect(browser.activePane.workspace?.subviews.last === browser.activePane.view)
    }
}

@Test @MainActor func externalPathOpensInTheRestoredActivePane() async throws {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let folders = ["a", "b", "c", "外から"].map { root.appending(component: $0, directoryHint: .isDirectory) }
    for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    let file = folders[3].appending(component: "note.txt")
    try Data("本文".utf8).write(to: file)
    func pane(_ index: Int) -> PaneTree<SavedTabs.Pane> { .pane(.init(path: folders[index].path)) }
    let saved = SavedTabs(tabs: [.init(layout: pane(0), activePane: 0),
                                 .init(layout: .split(axis: .rows, fraction: 0.5, first: pane(1), second: pane(2)), activePane: 1)],
                          selectedTab: 1)
    let defaults = MemoryDefaults()
    defaults.set(try JSONEncoder().encode(saved), forKey: SavedTabsStore.key)
    // ウィンドウを作る前に届いた依頼と同じく、一覧の読み込みを待たずに開く。
    let operations = PaneOperations()
    let browser = BrowserWindowController(defaults: defaults, home: root, preview: PreviewController { nil },
                                          startupVisibleFrame: roomyVisibleFrame) { saved in
        PaneController(state: PaneState(restoring: saved, home: root, fileSystem: LocalFileSystem(
            recycle: { _ in throw CocoaError(.featureUnsupported) })), operations: operations, home: root,
            gitStatusLoader: GitStatusLoader(read: { _ in nil }))
    }
    defer { browser.panes.forEach { $0.prepareForClose() } }
    browser.open(.edit(file.path))
    try await waitFor { browser.activePane.fileEditor != nil }
    #expect(browser.panes.map(\.directoryPath) == [folders[0], folders[1], folders[3]].map(\.path))
    #expect(browser.activePane === browser.panes[2] && browser.activePane.fileEditor?.file.url.path == file.path)
    // 戻したフォルダへ、履歴で戻れる。
    try sendEditorKeys(":q\r", in: try #require(browser.window))
    _ = browser.activePane.handle(key: KeyStroke("o", modifiers: .control))
    try await waitFor { browser.activePane.directoryPath == folders[2].path && !browser.activePane.isLoading }
}

@Test @MainActor func restoredSplitsKeepAWindowSizeSmallerThanTheirMinimum() async throws {
    let root = try makeFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let columns = PaneTree.split(axis: .columns, fraction: 0.5, first: .pane(SavedTabs.Pane(path: root.path)),
        second: .split(axis: .columns, fraction: 0.5, first: .pane(.init(path: root.path)), second: .pane(.init(path: root.path))))
    let defaults = MemoryDefaults()
    defaults.set(try JSONEncoder().encode(SavedTabs(tabs: [.init(layout: columns, activePane: 0)], selectedTab: 0)),
                 forKey: SavedTabsStore.key)
    let size = NSSize(width: 500, height: 400)
    defaults.set(try JSONEncoder().encode(size), forKey: BrowserWindowController.windowSizeKey)
    try await relaunch(defaults, home: root) { browser, window in
        // 3列と、プレビューの最小の幅が入る大きさまで広げる。
        #expect(window.contentMinSize.width == 640 + 141 && window.frame.size == NSSize(width: 781, height: 400))
        browser.saveWindowState()
        let data = try #require(defaults.data(forKey: BrowserWindowController.windowSizeKey))
        #expect(try JSONDecoder().decode(NSSize.self, from: data) == size)
    }
}

@Test @MainActor func savedConfigReachesTabsNotShownSinceLaunch() async throws {
    let home = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let url = TsuzuraConfig.fileURL(in: home)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer {
        PaneFont.configure([:])
        try? FileManager.default.removeItem(at: home)
    }
    try Data("[fonts]\nlist = { size = 14 }\n".utf8).write(to: url)
    let defaults = MemoryDefaults()
    let tab = SavedTabs.Tab(layout: .pane(.init(path: home.path)), activePane: 0)
    defaults.set(try JSONEncoder().encode(SavedTabs(tabs: [tab, tab], selectedTab: 0)), forKey: SavedTabsStore.key)
    try await relaunch(defaults, home: home) { browser, window in
        let controller = GlobalHotKeyController(browser: browser, register: { _, _ in {} })
        let reloader = ConfigReloader(url: url, home: home, browser: browser, globalHotKey: controller,
                                      authors: GitAuthorImages(fetch: { _ in nil }), delay: .milliseconds(50))
        try await waitFor { PaneFont.list.pointSize == 14 }
        try Data("[fonts]\nlist = { size = 32 }\n[grep]\ncommand = '/bin/rg'\n".utf8).write(to: url, options: .atomic)
        try await waitFor { PaneFont.list.pointSize == 32 }
        // 反映のために、裏のタブのビューを作らない。表示したときは、保存した設定で作る。
        let background = browser.panes[1]
        #expect(!background.isViewLoaded && background.grepCommand == "/bin/rg")
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === background && background.table.rowHeight == PaneFont.listRowHeight)
        #expect(PaneFont.listRowHeight > 32)
        withExtendedLifetime(reloader) {}
    }
}
