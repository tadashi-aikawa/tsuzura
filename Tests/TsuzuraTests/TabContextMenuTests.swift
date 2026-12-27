import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor private final class TabMenuWindow: BrowserWindow {
    var menuShown: NSMenu?
    var duringMenu: (() -> Void)?

    override func presentTabMenu(_ menu: NSMenu, at point: NSPoint, in bar: TabBar) {
        menu.update()
        menuShown = menu
        duringMenu?()
    }

    var forwardedMenuClick = false

    override func sendAppKitEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
            forwardedMenuClick = true
            return
        }
        super.sendAppKitEvent(event)
    }

    func menuClick(_ bar: TabBar, x: CGFloat, control: Bool) throws {
        menuShown = nil
        forwardedMenuClick = false
        let point = bar.convert(NSPoint(x: x, y: 13), to: nil)
        let down = NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown, location: point,
            modifierFlags: control ? .control : [], timestamp: 0, windowNumber: windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        sendEvent(try #require(down))
    }

    func openMenu(_ bar: TabBar, x: CGFloat, control: Bool = false) throws -> NSMenu {
        try menuClick(bar, x: x, control: control)
        return try #require(menuShown)
    }
}

@MainActor private func choose(_ title: String, in menu: NSMenu) throws {
    let item = try #require(menu.item(withTitle: title))
    try #require(item.isEnabled)
    menu.performActionForItem(at: menu.index(of: item))
}

@MainActor struct TabContextMenuTests {
    @Test func reopenAfterClosingOtherTabsKeepsTheirOrder() async throws {
        let host = TabMenuWindow()
        try await withBrowser(window: host) { browser, window in
            try sendEditorKeys("jt", in: window)
            try await waitFor { !browser.activePane.isLoading }
            try sendEditorKeys("jt", in: window)
            try await waitFor { !browser.activePane.isLoading }
            try sendEditorKeys("j", in: window)
            let rows = browser.panes.map(\.cursorIndex)
            let first = browser.panes[0]
            try choose("ほかを閉じる", in: host.openMenu(browser.tabBar, x: 20))
            try #require(browser.panes == [first])
            browser.handleTab(.reopen)
            browser.handleTab(.reopen)
            try await waitFor { browser.panes.allSatisfy { !$0.isLoading } }
            #expect(browser.panes.map(\.cursorIndex) == rows && !browser.canReopenTab)
        }
    }

    @Test func tabMenuShowsOnlyAvailableKeysAndKeepsFocus() async throws {
        let host = TabMenuWindow()
        var hides = 0
        try await withBrowser(window: host, keyWindowCheck: { _ in true }, hide: { hides += 1 }) { browser, window in
            let bar = browser.tabBar
            let first = browser.activePane
            let new = try editorKeyEvent("t", .command, "t", in: window)
            let down = try editorKeyEvent("j", [], "j", in: window)
            host.duringMenu = {
                #expect(window.performKeyEquivalent(with: new))
                window.sendEvent(down)
            }
            defer { host.duringMenu = nil }
            let menu = try host.openMenu(bar, x: 20)
            #expect(menu is ShortcutMenu)
            #expect(menu.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["新しいタブ", "複製", "-", "閉じる", "ほかを閉じる"])
            #expect(menu.items.map(\.keyEquivalent) == ["t", "", "", "w", ""])
            #expect(menu.items[0].attributedTitle?.string == "新しいタブ\tt")
            #expect(menu.items[3].attributedTitle?.string == "閉じる\t:tabc")
            #expect(!menu.items[4].isEnabled && !bar.isTrackingPress)
            #expect(browser.panes == [first] && first.cursorIndex == 0 && window.firstResponder === first.table)
            host.duringMenu = nil
            try choose("閉じる", in: menu)
            #expect(hides == 1 && browser.panes == [first])
            for x: CGFloat in [147, 370] {
                let empty = try host.openMenu(bar, x: x, control: x == 147)
                #expect(empty.items.map(\.title) == ["新しいタブ"] && !bar.isTrackingPress)
            }
            try choose("新しいタブ", in: try #require(host.menuShown))
            let second = browser.activePane
            try await waitFor { !second.isLoading }
            try sendEditorKeys("iabc", in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            let background = try host.openMenu(bar, x: 20, control: true)
            #expect(!bar.isTrackingPress && browser.activePane === second && !background.items[4].isEnabled)
            #expect(background.items[0].attributedTitle?.string.contains("\t") != true)
            #expect(background.items[3].attributedTitle?.string.contains("\t") != true)
            try choose("閉じる", in: background)
            #expect(browser.panes == [second] && window.firstResponder === field && field.string == "abc")
        }
    }

    @Test func tabMenuUsesActiveEditorCommandsOnlyWhenAvailable() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            try sendEditorKeys("t", in: window)
            try await waitFor { !browser.activePane.isLoading }
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
            let point = NSPoint(x: 20, y: 13)
            let normal = browser.tabMenu(at: point)
            #expect(normal.items[0].attributedTitle?.string == "新しいタブ\t:tabnew")
            #expect(normal.items[3].attributedTitle?.string == "閉じる\t:tabc")
            for key in ["i", "/", ":"] {
                try sendEditorKeys(key, in: window)
                let menu = browser.tabMenu(at: point)
                #expect(menu.items[0].attributedTitle?.string.contains("\t") != true)
                #expect(menu.items[3].attributedTitle?.string.contains("\t") != true)
                #expect(menu.items[0].keyEquivalent == "t" && menu.items[3].keyEquivalent == (key == ":" ? "" : "w"))
                #expect(menu.items[4].isEnabled)
                try sendEditorKeys("\u{1b}", in: window)
            }
        }
    }

    @Test func tabMenuClosesOriginalTabAfterReorderingAndIgnoresRemovedTarget() async throws {
        let host = TabMenuWindow()
        try await withBrowser(window: host) { browser, window in
            let bar = browser.tabBar
            try sendEditorKeys("tt", in: window)
            let panes = browser.panes
            let menu = try host.openMenu(bar, x: 20)
            try tabMouse(.leftMouseDown, bar, x: 20)
            try tabMouse(.leftMouseDragged, bar, x: 500)
            try tabMouse(.leftMouseUp, bar, x: 500)
            try #require(browser.panes == [panes[1], panes[2], panes[0]])
            try choose("閉じる", in: menu)
            #expect(browser.panes == [panes[1], panes[2]] && browser.activePane === panes[2])

            let removed = try host.openMenu(bar, x: 20)
            browser.tabBar.close?(0)
            try #require(browser.panes == [panes[2]])
            for title in ["複製", "閉じる", "ほかを閉じる"] {
                try choose(title, in: removed)
                #expect(browser.panes == [panes[2]] && browser.activePane === panes[2])
            }
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil), arguments: ["c", "d", "B", "P"])
    func tabMenuClicksDoNotReachTabsBehindGitPanels(_ key: String) async throws {
        let host = TabMenuWindow()
        try await withBrowser(fixtureExtension: "txt", window: host) { browser, window in
            let root = try repository(browser.activePane)
            switch key {
            case "P":
                try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
                try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
                try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            case "B": try git(root, "branch", "topic", "HEAD~1")
            default:
                try Data("changed".utf8).write(to: root.appending(path: "0.txt"))
                if key == "c" { try git(root, "add", "0.txt") }
            }
            let graph = try await openGraph(browser, window)
            await graph.diffLoading?.value
            let pane = browser.activePane
            if key == "B" {
                let hash = try #require(graph.graph?.refs.first { $0.ref == "refs/heads/topic" }?.hash)
                try #require(graph.selectCommit(hash, pin: .branch("refs/heads/topic")))
            }
            try sendEditorKeys(key, in: window)
            try await waitFor { pane.commitPanel != nil || pane.confirmPanel != nil || pane.pushPanel?.phase == .confirming }
            let responder = window.firstResponder
            for control in [false, true] {
                try host.menuClick(browser.tabBar, x: 20, control: control)
                #expect(!host.forwardedMenuClick && host.menuShown == nil && !browser.tabBar.isTrackingPress)
                try tabMouse(control ? .leftMouseUp : .rightMouseUp, browser.tabBar, x: 20)
                #expect(browser.activePane === pane && window.firstResponder === responder)
            }
            if key == "c" { try sendEditorKeys("\u{1b}:q!\r", in: window) }
            else { try sendEditorKeys("\u{1b}", in: window) }
        }
    }

    @Test func tabMenuDuplicatesOnlyTheActiveListingOfABackgroundSplit() async throws {
        let host = TabMenuWindow()
        try await withBrowser(window: host) { browser, window in
            let left = browser.activePane
            let root = URL(filePath: left.directoryPath, directoryHint: .isDirectory)
            let docs = root.appending(component: "docs", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
            try command("v", code: 9, in: window)
            let right = browser.activePane
            try await waitFor { !right.isLoading }
            right.open(path: docs.path)
            try await waitFor { !right.isLoading && right.directoryPath == docs.path }
            try sendEditorKeys("t", in: window)
            let last = browser.activePane
            try await waitFor { !last.isLoading }
            last.open(path: root.path)
            try await waitFor { !last.isLoading && last.directoryPath == root.path }
            let menu = try host.openMenu(browser.tabBar, x: 20)
            #expect(browser.activePane === last && window.firstResponder === last.table)
            try choose("複製", in: menu)
            let copy = browser.activePane
            #expect(browser.panes == [left, right, copy, last] && copy.directoryPath == docs.path)
            #expect(copy.workspace?.panes.count == 1 && window.firstResponder === copy.table)
            try choose("ほかを閉じる", in: try host.openMenu(browser.tabBar, x: 20))
            #expect(browser.panes == [left, right] && browser.activePane === right && window.firstResponder === right.table)
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func tabMenuDuplicatesListingBehindGitViewAndItsEditor() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("example".utf8).write(to: folder.appending(component: "example.txt"))
            let git = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { git.state.selectedPath == "src/example.txt" }
            let point = NSPoint(x: 150, y: 13)
            for editing in [false, true] {
                if editing {
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { pane.fileEditor != nil }
                }
                let background = browser.tabMenu(at: NSPoint(x: 20, y: 13))
                #expect(background.items[0].attributedTitle?.string == "新しいタブ\t:tabnew")
                #expect(background.items[3].attributedTitle?.string == "閉じる\t:tabc")
                try choose("複製", in: browser.tabMenu(at: point))
                let copy = browser.activePane
                #expect(copy.directoryPath == root.path && copy.fileEditor == nil && copy.gitView == nil)
                #expect(copy !== pane && pane.gitView === git && (pane.fileEditor != nil) == editing)
                window.performClose(nil)
                #expect(browser.activePane === pane && window.firstResponder === pane.preferredResponder)
            }
        }
    }

    @Test func tabMenuDuplicatesListingBehindMedia() async throws {
        try await withBrowser { browser, _ in
            let pane = browser.activePane
            let file = URL(filePath: pane.directoryPath).appending(component: "diagram.svg")
            try Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8).write(to: file)
            pane.showMedia(file, .webImage)
            let menu = browser.tabMenu(at: NSPoint(x: 20, y: 13))
            #expect(menu.items[0].attributedTitle?.string == "新しいタブ\tt")
            #expect(menu.items[3].attributedTitle?.string == "閉じる\t:tabc")
            try choose("複製", in: menu)
            let copy = browser.activePane
            try await waitFor { !copy.isLoading }
            #expect(copy.mediaView == nil && copy.directoryPath == pane.directoryPath)
            #expect(copy.previewEntry?.path == file.path && pane.mediaView?.url == file)
        }
    }

    @Test func tabMenuKeepsUnsavedAndOperatingTabsAndReportsBothReasons() async throws {
        try await withTrashBrowser { browser, window, _ in
            let first = browser.activePane
            try sendEditorKeys("j\r", in: window)
            try await waitFor { first.fileEditor != nil }
            try sendEditorKeys("x:tabnew\r", in: window)
            let keep = browser.activePane
            try await waitFor { !keep.isLoading }
            try sendEditorKeys("tt", in: window)
            let last = browser.activePane
            try await waitFor { !last.isLoading }
            try choose("閉じる", in: browser.tabMenu(at: NSPoint(x: 20, y: 13)))
            #expect(first.editorDirty && browser.panes.count == 4)
            #expect(try status(last).contains("ほかのペインに編集中のファイルがあります"))
            try sendEditorKeys("ggdd", in: window)
            try #require(last.isOperating)
            let tabs = try #require(browser.tabBar.accessibilityTabs() as? [NSView])
            browser.tabBar.layoutSubtreeIfNeeded()
            try choose("ほかを閉じる", in: browser.tabMenu(at: NSPoint(x: tabs[1].frame.midX, y: 13)))
            #expect(browser.activePane === keep && browser.panes == [first, keep, last])
            #expect(try status(keep).contains("操作中1件・未保存1件"))
            try await waitFor { !last.isOperating }
        }
    }

    @Test func tabMenuRechecksPendingPasteAndNameInputBeforeClosingOthers() async throws {
        try await withBrowser { browser, window in
            try sendEditorKeys("t", in: window)
            let pane = browser.activePane
            try await waitFor { !pane.isLoading }
            let point = NSPoint(x: 20, y: 13)
            let menu = browser.tabMenu(at: point)
            pane.operations.reservePaste(in: pane)
            #expect(browser.tabMenu(at: point).items[4].isEnabled == false)
            try choose("ほかを閉じる", in: menu)
            #expect(browser.panes.count == 2 && pane.operations.pasteDestination === pane)
            pane.operations.cancelPaste()
            try sendEditorKeys("c", in: window)
            try #require(pane.inputMode == .textEntry)
            #expect(browser.tabMenu(at: point).items[4].isEnabled == false)
            try choose("ほかを閉じる", in: menu)
            #expect(browser.activePane === pane && pane.inputMode == .textEntry && browser.panes.count == 2)
        }
    }
}
