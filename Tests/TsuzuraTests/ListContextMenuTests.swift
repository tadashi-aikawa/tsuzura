import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor private final class ListMenuWindow: BrowserWindow {
    var presented: NSMenu?
    var duringMenu: (() -> Void)?
    var onActivateForInput: (() -> Void)?

    override func activateForInput() {
        onActivateForInput?()
    }

    override func presentTabMenu(_ menu: NSMenu, at point: NSPoint, in bar: TabBar) {
        menu.update()
        presented = menu
    }

    override func presentContextMenu(_ menu: NSMenu, at point: NSPoint, in page: NSView) {
        #expect(page is PaneFileTableView)
        menu.update()
        _ = menu.size
        presented = menu
        duringMenu?()
    }

    override func sendAppKitEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || event.type == .rightMouseUp {
            Issue.record("タブと一覧の右クリックがAppKitに渡りました")
            return
        }
        super.sendAppKitEvent(event)
    }

    func click(_ pane: PaneController, row: Int?, control: Bool = false, release: Bool = false) async throws {
        try sendClick(pane, row: row, control: control, release: release)
        await waitForMenuRequest()
    }

    func waitForMenuRequest() async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform { continuation.resume() }
        }
    }

    func sendClick(_ pane: PaneController, row: Int?, control: Bool = false, release: Bool = false) throws {
        contentView?.layoutSubtreeIfNeeded()
        let table = pane.table
        let clip = try #require(table.enclosingScrollView?.contentView)
        let rect = row.map { table.convert(table.rect(ofRow: $0), to: nil) } ?? clip.convert(clip.bounds, to: nil)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        try #require(table.row(at: table.convert(point, from: nil)) == (row ?? -1))
        presented = nil
        let type: NSEvent.EventType = control ? .leftMouseDown : release ? .rightMouseUp : .rightMouseDown
        let event = try #require(NSEvent.mouseEvent(with: type, location: point,
            modifierFlags: control ? .control : [], timestamp: 0, windowNumber: windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        sendEvent(event)
    }
}

@MainActor private extension NSMenu {
    var titles: [String] { items.map { $0.isSeparatorItem ? "-" : $0.title } }
}

@MainActor private func stubApps(_ pane: PaneController) {
    pane.listApplications = ListApplications(preferred: { _ in nil }, candidates: { _ in [] },
        name: { $0.deletingPathExtension().lastPathComponent }, icon: { _ in NSImage(size: NSSize(width: 32, height: 32)) },
        open: { _, _ in Issue.record("アプリを開く操作は想定していません") },
        reveal: { _ in Issue.record("Finderで表示する操作は想定していません") })
}

@MainActor struct ListContextMenuTests {
    @Test func menuKeyGlyphsAndVirtualKeysMatchListCommands() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            stubApps(pane)
            let row = try #require(pane.listMenu(at: 0))
            let space = try #require(pane.listMenu(at: -1))
            let layout = try #require(ASCIIKeyboardLayout())

            @MainActor func check(_ menu: NSMenu, _ name: String, _ command: PaneCommand, _ character: String,
                                  glyph: Int? = nil, virtualKey: UInt16? = nil, modifiers: Int = 0) throws {
                let item = try #require(menu.item(withTitle: name))
                // NSAccessibility の新しいプロトコルにメニューのキーを読むメソッドはない。
                func attribute(_ suffix: String) -> Any? {
                    item.accessibilityAttributeValue(.init(rawValue: "AXMenuItemCmd" + suffix))
                }
                #expect(attribute("Glyph") as? Int == glyph)
                #expect(attribute("VirtualKey") as? UInt16 == virtualKey)
                #expect(attribute("Modifiers") as? Int == modifiers)
                let label = try #require(attribute("Char") as? String)
                #expect(label == character)
                // 英字はAXに仮想キーがないので、一覧と同じASCII配列で文字に対応するキーを引く。
                let code = try #require(virtualKey ?? layout.keyCode(for: label.lowercased()))
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: item.keyEquivalentModifierMask, timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: label, charactersIgnoringModifiers: label, isARepeat: false, keyCode: code))
                #expect(PaneKeys.interpret(KeyStroke(event: event), after: [], mode: .navigation) == .command(command))
            }
            try check(row, "右に開く", .openInSplit(.columns), "\r", glyph: 11, virtualKey: 36)
            try check(row, "下に開く", .openInSplit(.rows), "S")
            try check(row, "切り取り", .cut, "X")
            try check(row, "コピー", .copy, "C")
            try check(row, "貼り付け", .paste, "V")
            try check(row, "名前を変更", .rename, "\u{f705}", glyph: 112, virtualKey: 120, modifiers: 8)
            try check(row, "ゴミ箱に入れる", .trash, "\u{8}", glyph: 23, virtualKey: 51)
            #expect(ListShortcut.trash.keyLabel == "⌘⌫")
            try check(space, "新規フォルダ", .createFolder, "N", modifiers: 1)
            try check(space, "貼り付け", .paste, "V")
            try sendEditorKeys("vj", in: window)
            let selected = try #require(pane.listMenu(at: 1))
            try check(selected, "ゴミ箱に入れる", .trash, "\u{8}", glyph: 23, virtualKey: 51)
            try check(selected, "コピー", .copy, "C")
        }
    }

    @Test func plainReturnIsOnlyAHintToTheRightOfVimKeys() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            stubApps(pane)
            let menu = try #require(pane.listMenu(at: 0))
            let item = try #require(menu.item(withTitle: "開く"))
            #expect(item.keyEquivalent.isEmpty && item.accessibilityLabel() == "開く")
            let title = try #require(item.attributedTitle)
            #expect(title.string == "開く\tl\t↩")
            let style = try #require(title.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            try #require(style.tabStops.count == 2)
            #expect(style.tabStops[0].location < style.tabStops[1].location)
            let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            #expect(!menu.performKeyEquivalent(with: enter))
            #expect(PaneKeys.interpret(KeyStroke(event: enter), after: [], mode: .navigation) == .command(.open))
        }
    }

    @Test func laterKeyCancelsScheduledListMenu() async throws {
        let window = ListMenuWindow()
        try await withBrowser(window: window) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            try window.sendClick(pane, row: 1)
            #expect(window.presented == nil && pane.cursorIndex == 1)
            try send("j", code: 38, to: window)
            await window.waitForMenuRequest()
            #expect(window.presented == nil && pane.cursorIndex == 2)
        }
    }

    @Test func copyCanFinishWhileTrackingListMenu() async throws {
        let window = ListMenuWindow()
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: window, pasteboard: board) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            window.duringMenu = { [weak window] in
                do { try window?.presented?.choose("コピー") } catch { Issue.record(error) }
                #expect(pane.isOperating)
                let deadline = Date().addingTimeInterval(2)
                while pane.isOperating && Date() < deadline {
                    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                }
                #expect(!pane.isOperating)
                #expect(board.string(forType: .fileURL).flatMap(URL.init(string:))?.lastPathComponent == "2.rtf")
            }
            try await window.click(pane, row: 2)
            window.duringMenu = nil
            try #require(window.presented != nil)
            try await waitFor { !pane.isLoading }
        }
    }

    @Test func tabAndListClicksOnlyOpenTheMenuUnderThePointer() async throws {
        let window = ListMenuWindow()
        try await withBrowser(window: window) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            let bar = browser.tabBar
            try tabMouse(.rightMouseDown, bar, x: 20)
            #expect(window.presented?.items.first?.title == "新しいタブ")
            try await window.click(pane, row: 2, release: true)
            #expect(window.presented == nil && pane.cursorIndex == 0)
            try tabMouse(.leftMouseDown, bar, x: 20)
            try #require(bar.isTrackingPress)
            try await window.click(pane, row: 2)
            #expect(window.presented == nil && pane.cursorIndex == 0)
            try tabMouse(.leftMouseUp, bar, x: 20)
            try await window.click(pane, row: 2)
            let menu = try #require(window.presented)
            #expect(menu.items.first?.title == "開く" && pane.cursorIndex == 2)
            try tabMouse(.rightMouseUp, bar, x: 20)
            #expect(window.presented === menu)
        }
    }

    @Test func rowActivatesPaneAndKeepsKeysOutOfList() async throws {
        let window = ListMenuWindow()
        try await withBrowser(window: window) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            try command("v", code: 9, in: window)
            try #require(browser.activePane !== pane)
            window.duringMenu = {
                #expect(browser.activePane === pane && window.firstResponder === pane.table)
                try? send("j", code: 38, to: window)
                if let key = try? editorKeyEvent("a", .command, "a", in: window) {
                    #expect(window.performKeyEquivalent(with: key))
                }
            }
            try await window.click(pane, row: 3)
            window.duringMenu = nil
            let menu = try #require(window.presented)
            #expect(menu.titles == ["開く", "右に開く", "下に開く", "既定のアプリで開く", "このアプリで開く", "-",
                "切り取り", "コピー", "貼り付け", "-", "名前をコピー", "絶対パスをコピー", "-", "名前を変更",
                "ゴミ箱に入れる", "-", "Finderで表示"])
            #expect(menu.items.compactMap { $0.attributedTitle?.string } == [
                "開く\tl\t↩", "右に開く\t⌃↩", "下に開く\t⌃S", "既定のアプリで開く\tgx", "切り取り\tx",
                "コピー\tyy", "貼り付け\tp", "名前をコピー\tyf", "絶対パスをコピー\typ", "名前を変更\tc", "ゴミ箱に入れる\tdd"])
            let keys = menu.items.filter { !$0.keyEquivalent.isEmpty }
            #expect(keys.map(\.keyEquivalent) == ["\r", "s", "x", "c", "v", "\u{f705}", "\u{8}"])
            #expect(keys.map(\.keyEquivalentModifierMask) == [.command, .command, .command, .command, .command, [], .command])
            #expect(menu.item(withTitle: "このアプリで開く")?.isEnabled == false)
            #expect(menu.item(withTitle: "貼り付け")?.isEnabled == false)
            #expect(pane.cursorIndex == 3 && window.firstResponder === pane.table)
            try sendEditorKeys("j", in: window)
            #expect(pane.cursorIndex == 4)
        }
    }

    @Test func selectionAndCursorHaveDifferentTargets() async throws {
        let board = NSPasteboard.withUniqueName()
        let window = ListMenuWindow()
        try await withBrowser(window: window, pasteboard: board) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            var revealed: [String] = []
            var opened: [String] = []
            pane.listApplications.reveal = { revealed = $0.map(\.lastPathComponent) }
            pane.openExternally = { opened.append($0.lastPathComponent) }
            try sendEditorKeys("vjj", in: window)
            try await window.click(pane, row: 1, control: true)
            let menu = try #require(window.presented)
            #expect(pane.cursorIndex == 1)
            #expect(menu.item(withTitle: "コピー")?.attributedTitle?.string == "コピー\ty")
            #expect(menu.item(withTitle: "ゴミ箱に入れる")?.attributedTitle?.string == "ゴミ箱に入れる\td")
            #expect(menu.item(withTitle: "名前をコピー")?.attributedTitle == nil)
            try menu.choose("Finderで表示")
            #expect(revealed == ["0.rtf", "1.rtf", "2.rtf"])
            try menu.choose("開く")
            try menu.choose("既定のアプリで開く")
            #expect(opened == ["1.rtf", "1.rtf"])
            try menu.choose("名前をコピー")
            #expect(board.string(forType: .string) == "0.rtf\n1.rtf\n2.rtf")
            try sendEditorKeys("vj", in: window)
            try await window.click(pane, row: 5)
            let single = try #require(window.presented)
            try single.choose("Finderで表示")
            #expect(revealed == ["5.rtf"])
            try single.choose("絶対パスをコピー")
            #expect(board.string(forType: .string) == pane.directoryPath + "/5.rtf")
            try single.choose("名前を変更")
            let field = try #require(window.firstResponder as? NSTextView)
            #expect(field.string == "5.rtf")
            try await window.click(pane, row: 2)
            #expect(window.presented == nil && window.firstResponder === field)
        }
    }

    @Test func applicationSubmenuLoadsOnlyTheClickedFileOnce() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            stubApps(pane)
            let apps = ["Z", "B", "A", "B"].map { URL(filePath: pane.directoryPath + "/" + $0 + ".app") }
            var queries: [String] = []
            var opened: [URL] = []
            pane.listApplications.preferred = { _ in apps[0] }
            pane.listApplications.candidates = { queries.append($0.lastPathComponent); return apps }
            pane.listApplications.open = { opened = [$0, $1] }
            try sendEditorKeys("vjj", in: window)
            let menu = try #require(pane.listMenu(at: 1))
            let submenu = try #require(menu.item(withTitle: "このアプリで開く")?.submenu)
            #expect(queries.isEmpty)
            for _ in 0..<2 { submenu.delegate?.menuNeedsUpdate?(submenu) }
            #expect(queries == ["1.rtf"])
            #expect(submenu.titles == ["Z", "-", "A", "B"])
            #expect(submenu.items.filter { $0.image != nil }.count == 3)
            try submenu.choose("B")
            #expect(opened.map(\.lastPathComponent) == ["1.rtf", "B.app"])
            opened = []
            pane.reload()
            try await waitFor { !pane.isLoading }
            try submenu.choose("Z")
            #expect(opened.isEmpty)
        }
    }

    @Test func emptyFolderAndPackageWithoutPreferredApp() async throws {
        let window = ListMenuWindow()
        try await withBrowser(window: window) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            let folder = URL(filePath: pane.directoryPath).appending(component: "empty", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            pane.open(path: folder.path)
            try await waitFor { pane.directoryPath == folder.path && !pane.isLoading }
            try await window.click(pane, row: nil, control: true)
            let menu = try #require(window.presented)
            try menu.choose("新規作成")
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.insertText("手引.rtfd/", replacementRange: editor.selectedRange())
            try send("\r", code: 36, to: window)
            try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 1 }
            let package = try #require(pane.previewEntry)
            try #require(!package.isDirectory && package.name == "手引.rtfd")
            let app = folder.appending(component: "Reader.app")
            var opened: [URL] = []
            pane.listApplications.candidates = { _ in [app] }
            pane.listApplications.open = { opened = [$0, $1] }
            let row = try #require(pane.listMenu(at: 0))
            #expect(row.item(withTitle: "既定のアプリで開く")?.isEnabled == true)
            let submenu = try #require(row.item(withTitle: "このアプリで開く")?.submenu)
            submenu.delegate?.menuNeedsUpdate?(submenu)
            #expect(submenu.titles == ["Reader"])
            try submenu.choose("Reader")
            #expect(opened == [package.url, app])
        }
    }

    @Test(arguments: [1, 5])
    func trashMovesOnlyTheRightClickedTargetsAndUndoRestoresThem(_ row: Int) async throws {
        let window = ListMenuWindow()
        try await withTrashBrowser(window: window) { browser, _, trash in
            let pane = browser.activePane
            stubApps(pane)
            let manager = FileManager.default
            let root = pane.directoryPath
            let before = Set(try manager.contentsOfDirectory(atPath: root))
            try sendEditorKeys("vjj", in: window)
            try #require(try status(pane).contains("選択モード　3件"))
            try await window.click(pane, row: row)
            let menu = try #require(window.presented)
            try menu.choose("ゴミ箱に入れる")
            try await waitFor { !pane.isOperating && !pane.isLoading }
            let moved: Set<String> = row == 1 ? ["0.txt", "1.txt", "2.txt"] : ["5.txt"]
            #expect(Set(try manager.contentsOfDirectory(atPath: trash.path)) == moved)
            #expect(Set(try manager.contentsOfDirectory(atPath: root)) == before.subtracting(moved))
            try send("u", code: 32, to: window)
            try await waitFor { !pane.isOperating && !pane.isLoading }
            #expect(try manager.contentsOfDirectory(atPath: trash.path).isEmpty)
            #expect(Set(try manager.contentsOfDirectory(atPath: root)) == before)
        }
    }

    @Test(arguments: ["名前を変更", "新規作成", "新規フォルダ"])
    func activatingAfterListMenuPreservesNameInput(_ title: String) async throws {
        let window = ListMenuWindow()
        try await withBrowser(window: window) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            let folder = URL(filePath: pane.directoryPath).appending(component: "docs", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(component: "before"))
            pane.open(path: folder.path)
            try await waitFor { pane.directoryPath == folder.path && !pane.isLoading }
            var activations = 0
            window.onActivateForInput = { [weak browser] in
                activations += 1
                #expect(browser?.activePane.inputMode == .textEntry)
                browser?.panes.forEach { $0.applicationDidBecomeActive() }
            }
            var field: NSTextView?
            window.duringMenu = { [weak window] in
                #expect(activations == 0)
                do { try window?.presented?.choose(title) } catch { Issue.record(error) }
                field = window?.firstResponder as? NSTextView
            }
            try await window.click(pane, row: title == "名前を変更" ? 0 : nil)
            window.duringMenu = nil
            window.onActivateForInput = nil
            #expect(activations == 1 && !pane.isLoading)
            let editor = try #require(field)
            try #require(window.firstResponder === editor && editor.isFieldEditor)
            editor.insertText("after", replacementRange: editor.selectedRange())
            try send("\r", code: 36, to: window)
            try await waitFor { !pane.isOperating && !pane.isLoading }
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(names.sorted() == (title == "名前を変更" ? ["after"] : ["after", "before"]))
            #expect(pane.previewEntry?.isDirectory == (title == "新規フォルダ"))
        }
    }

    @Test func fileOperationsReuseListTargetsAndRejectStaleMenu() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withTrashBrowser(pasteboard: board) { browser, window, trash in
            let pane = browser.activePane
            stubApps(pane)
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let stale = try #require(pane.listMenu(at: 0))
            try sendEditorKeys("j", in: window)
            try stale.choose("ゴミ箱に入れる")
            #expect(!pane.isOperating && pane.statusMessage == "一覧の更新後にもう一度右クリックしてください")
            try sendEditorKeys("vj", in: window)
            let files = try #require(pane.listMenu(at: 1))
            try files.choose("コピー")
            try await waitFor { !pane.isOperating && !pane.isLoading }
            let paste = try #require(pane.listMenu(at: -1))
            try paste.choose("貼り付け")
            try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 37 }
            for name in ["1_2.txt", "2_2.txt"] {
                #expect(FileManager.default.fileExists(atPath: root.appending(component: name).path))
            }
            let cut = try #require(pane.listMenu(at: 0))
            try cut.choose("切り取り")
            try await waitFor { !pane.isOperating && !pane.isLoading }
            let menu = try #require(pane.listMenu(at: 0))
            #expect(menu.item(withTitle: "貼り付け")?.isEnabled == true)
            try menu.choose("ゴミ箱に入れる")
            try await waitFor { !pane.isOperating && !pane.isLoading }
            #expect(FileManager.default.fileExists(atPath: trash.appending(component: "0.txt").path))
        }
    }

    @Test func busyLoadingAndReservedPasteUseListAvailability() async throws {
        try await withBrowser { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            let copy = try #require(pane.listMenu(at: 1))
            try copy.choose("コピー")
            try #require(pane.isOperating)
            let busy = try #require(pane.listMenu(at: 2))
            #expect(busy.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
            try await waitFor { !pane.isOperating && !pane.isLoading }
            pane.reload()
            let loading = try #require(pane.listMenu(at: 0))
            #expect(loading.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
            let space = try #require(pane.listMenu(at: -1))
            #expect(space.item(withTitle: "並べ替え")?.isEnabled == true)
            #expect(space.item(withTitle: "新規作成")?.isEnabled == false)
            try await waitFor { !pane.isLoading }
            pane.operations.beginCopy()
            let waiting = try #require(pane.listMenu(at: -1))
            try waiting.choose("貼り付け")
            let reserved = try #require(pane.listMenu(at: 1))
            #expect(reserved.item(withTitle: "貼り付け")?.isEnabled == false)
            #expect(pane.operations.pasteDestination === pane)
            pane.operations.cancelPathCopy()
        }
    }

    @Test func relativePathsDoNotRequireGitMarks() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, gitStatusLoader: GitStatusLoader(read: { _ in nil })) { browser, window in
            let pane = browser.activePane
            stubApps(pane)
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let folder = root.appending(component: "docs", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
            for name in ["a", "b"] { try Data().write(to: folder.appending(component: name)) }
            pane.open(path: folder.path)
            try await waitFor { pane.directoryPath == folder.path && !pane.isLoading && pane.gitStatusTask == nil }
            let menu = try #require(pane.listMenu(at: 1))
            #expect(menu.item(withTitle: "相対パスをコピー")?.attributedTitle?.string == "相対パスをコピー\tyr")
            try send("a", code: 0, modifiers: .command, to: window)
            let selected = try #require(pane.listMenu(at: 0))
            try selected.choose("相対パスをコピー")
            await pane.operations.pathCopyTask?.value
            #expect(board.string(forType: .string) == "docs/a\ndocs/b")
        }
    }

    @Test func inputAndHiddenListsHaveNoMenu() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            stubApps(pane)
            for key in ["/", "f", "i", "o"] {
                try sendEditorKeys(key, in: window)
                #expect(pane.listMenu(at: 0) == nil && pane.listMenu(at: -1) == nil)
                try send("\u{1b}", code: 53, to: window)
                try await waitFor { !pane.isLoading && pane.inputMode == .navigation }
            }
            let menu = try #require(pane.listMenu(at: 2))
            try menu.choose("開く")
            try await waitFor { pane.fileEditor != nil }
            #expect(pane.listMenu(at: 0) == nil)
        }
    }

    @Test(arguments: ["右に開く", "下に開く"])
    func splitsOpenOnlyCursor(_ title: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            stubApps(pane)
            try sendEditorKeys("vjj", in: window)
            let menu = try #require(pane.listMenu(at: 1))
            try menu.choose(title)
            try await waitFor { browser.activePane.fileEditor?.displayURL.lastPathComponent == "1.txt" }
            #expect(browser.activePane !== pane && !pane.holdsLastKey)
            #expect(try status(pane).contains("選択モード　3件"))
        }
    }

    @Test func whitespacePreservesSelectionAndOffersFolderCommands() async throws {
        let window = ListMenuWindow()
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: window, pasteboard: board) { browser, _ in
            let pane = browser.activePane
            stubApps(pane)
            let folder = URL(filePath: pane.directoryPath).appending(component: "docs", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for name in ["a", "b", ".hidden"] { try Data().write(to: folder.appending(component: name)) }
            pane.reload()
            try await waitFor { !pane.isLoading }
            let row = try #require(pane.listMenu(at: 0))
            #expect(row.item(withTitle: "既定のアプリで開く")?.isEnabled == false)
            #expect(row.item(withTitle: "このアプリで開く")?.isEnabled == false)
            try row.choose("開く")
            try await waitFor { !pane.isLoading && pane.directoryPath == folder.path }
            try sendEditorKeys("vj", in: window)
            let cursor = pane.cursorIndex
            try await window.click(pane, row: nil)
            let menu = try #require(window.presented)
            #expect(menu.titles == ["新規作成", "新規フォルダ", "貼り付け", "-", "並べ替え", "隠しファイルを表示", "-", "Finderで表示"])
            #expect(menu.item(withTitle: "新規フォルダ")?.keyEquivalentModifierMask == [.command, .shift])
            #expect(menu.item(withTitle: "隠しファイルを表示")?.state == .on)
            #expect(cursor == pane.cursorIndex)
            #expect(try status(pane).contains("選択モード　2件"))
            var revealed: [URL] = []
            pane.listApplications.reveal = { revealed = $0 }
            try menu.choose("Finderで表示")
            #expect(revealed == [folder])
            let sort = try #require(menu.item(withTitle: "並べ替え")?.submenu)
            #expect(sort.titles == ["標準", "更新の新しい順", "更新の古い順"])
            #expect(sort.items.map(\.state) == [.on, .off, .off])
            try sort.choose("更新の新しい順")
            #expect(pane.saved.sortOrder == .newestFirst)
            try await window.click(pane, row: nil, control: true)
            let again = try #require(window.presented)
            #expect(again.item(withTitle: "並べ替え")?.submenu?.items.map(\.state) == [.off, .on, .off])
            try again.choose("隠しファイルを表示")
            try await waitFor { !pane.isLoading && pane.table.numberOfRows == 2 }
            let hidden = try #require(pane.listMenu(at: -1))
            #expect(hidden.item(withTitle: "隠しファイルを表示")?.state == .off)
            try hidden.choose("新規フォルダ")
            let field = try #require(window.firstResponder as? NSTextView)
            field.insertText("new", replacementRange: field.selectedRange())
            try send("\r", code: 36, to: window)
            try await waitFor { !pane.isOperating && !pane.isLoading && pane.previewEntry?.name == "new" }
            #expect(pane.previewEntry?.isDirectory == true)
        }
    }
}
