import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor final class MenuWindow: BrowserWindow {
    var lastMenu: NSMenu?
    var duringMenu: (() -> Void)?
    var standardMenuEvents = 0
    var onActivateForInput: (() -> Void)?
    var active = false
    private let notifications = NotificationCenter()
    override var applicationIsActive: Bool { active }
    override var workspaceNotifications: NotificationCenter { notifications }

    override func activateForInput() {
        onActivateForInput?()
    }

    override func sendAppKitEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
            standardMenuEvents += 1
            return
        }
        super.sendAppKitEvent(event)
    }

    override func presentContextMenu(_ menu: NSMenu, at point: NSPoint, in page: NSView) {
        menu.update()
        _ = menu.size
        duringMenu?()
        lastMenu = menu
    }
}

@MainActor private func context(_ selector: String, in web: WKWebView, control: Bool = false) async throws -> NSMenu {
    let host = try #require(web.window as? MenuWindow)
    host.lastMenu = nil
    let point = try await gitMousePoint(selector, in: web)
    let event = try #require(NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown, location: point,
        modifierFlags: control ? .control : [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    host.sendEvent(event)
    try await waitFor(comment: "メニューの対象 \(selector)") { host.lastMenu != nil }
    let menu = try #require(host.lastMenu)
    #expect(menu.items.allSatisfy { $0.image == nil })
    return menu
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitContextMenuTests {
    @Test(arguments: [("変更を戻す…", true), ("切り替え…", false), ("切り替え…", true), ("push…", false), ("push…", true)])
    func activationReloadKeepsConfirmationAndTarget(_ action: String, approve: Bool) async throws {
        let host = MenuWindow()
        try await withBrowser(fixtureExtension: "txt", window: host, startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "config", "core.hooksPath", "/dev/null")
            try git(root, "branch", "topic")
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            for file in ["0.txt", "1.txt"] { try Data("changed".utf8).write(to: root.appending(path: file)) }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            var sent: [GitSync.PushPreview] = []
            pane.executeSync = { plan in
                sent.append(try #require(plan.push))
                return GitSync.Outcome(message: "完了", pushed: true)
            }
            pane.showSyncFailure = { alert, _ in Issue.record("pushの準備に失敗しました。\(alert.informativeText)") }
            var activations = 0
            var shown: NSView?
            host.onActivateForInput = { [weak browser] in
                activations += 1
                shown = pane.confirmPanel ?? pane.pushPanel
                #expect(shown?.window === window)
                browser?.panes.forEach { $0.applicationDidBecomeActive() }
            }
            defer { host.onActivateForInput = nil }
            let menu: NSMenu
            switch action {
            case "変更を戻す…": menu = try await context(".file[data-index='1']", in: view.diff)
            case "切り替え…": menu = try await context("[data-focus-ref='refs/heads/topic']", in: view.web)
            default: menu = try await context(".ref-choice[data-ref='refs/heads/main']", in: view.web)
            }
            #expect(activations == 0)
            // 対象は変えず、アクティブ化で必ず別のグラフを描く。
            try git(root, "branch", "extra", "HEAD~1")
            try menu.choose(action)
            try await waitFor { activations > 0 }
            await view.loading?.value
            await view.diffLoading?.value
            #expect(activations == 1 && view.graph?.refs.contains { $0.ref == "refs/heads/extra" } == true)
            switch action {
            case "変更を戻す…":
                let panel = try #require(pane.discardPanel)
                #expect(shown === panel && window.firstResponder === panel)
                #expect(panel.target.stringValue == "1.txt")
                try sendEditorKeys("\r", in: window)
                try await waitFor { !pane.isOperating }
                #expect(try Data(contentsOf: root.appending(path: "0.txt")) == Data("changed".utf8))
                #expect(try Data(contentsOf: root.appending(path: "1.txt")) == Data("text".utf8))
            case "切り替え…":
                let panel = try #require(pane.switchPanel)
                #expect(shown === panel && window.firstResponder === panel)
                #expect(panel.source.stringValue == "main" && panel.destination.stringValue == "topic")
                try sendEditorKeys(approve ? "\r" : "\u{1b}", in: window)
                try await waitFor { !pane.isOperating }
                #expect(try await view.reader.graph().branch == (approve ? "refs/heads/topic" : "refs/heads/main"))
            default:
                let panel = try #require(pane.pushPanel)
                #expect(shown === panel && window.firstResponder === panel.cancel)
                #expect(panel.phase == .confirming && panel.content.string.contains("main → origin/main"))
                #expect(panel.content.string.contains("<img src=x> & 件名"))
                #expect(sent.isEmpty)
                try sendEditorKeys(approve ? "\t\r" : "\r", in: window)
                try await waitFor { !pane.isOperating }
                if approve {
                    #expect(panel.phase == .success)
                    #expect(sent.map(\.route) == ["main → origin/main"])
                    #expect(sent.first?.commits.first?.hasSuffix("<img src=x> & 件名") == true)
                    panel.dismiss()
                } else {
                    #expect(sent.isEmpty)
                }
            }
            #expect(pane.confirmPanel == nil && pane.pushPanel == nil && window.firstResponder === view)
        }
    }

    enum Start { case key, activeMenu, backgroundMenu }

    @Test(arguments: ["B", "P"], [Start.key, .activeMenu, .backgroundMenu])
    func leavingDuringPreparationNeverActivates(_ key: String, start: Start) async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "branch", "topic")
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let graph = try #require(view.graph)
            let ref = try #require(graph.refs.first { $0.ref == (key == "B" ? "refs/heads/topic" : "refs/heads/main") })
            host.onActivateForInput = { Issue.record("準備中に離れたアプリを呼び戻しました") }
            if start == .key {
                host.active = true
                if key == "B" { try #require(view.selectCommit(ref.hash, pin: .branch(ref.ref))) }
                try sendEditorKeys(key, in: window)
            } else {
                let menu = view.refMenu(ref, graph: graph)
                host.active = start == .activeMenu
                try menu.choose(key == "B" ? "切り替え…" : "push…")
            }
            try #require(pane.isOperating)
            host.active = false
            if start == .backgroundMenu {
                host.workspaceNotifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            } else {
                browser.panes.forEach { $0.cancelPendingKeys() }
            }
            try await waitFor { !pane.isOperating }
            #expect(key == "B" ? pane.switchPanel != nil : pane.pushPanel?.phase == .confirming)
            try sendEditorKeys("\u{1b}", in: window)
            #expect(pane.switchPanel == nil && pane.pushPanel == nil)
        }
    }

    @Test func shortcutsKeepPlainTitlesAndSeparateKeyColumns() throws {
        let menu = ShortcutMenu(title: "")
        let first = menu.addCommand("開く", vim: "Enter") {}
        let copy = menu.addCommand("コピー", vim: "yy", keyEquivalent: "c") {}
        let last = menu.addCommand("すべてステージ", vim: "Space", enabled: false) {}
        menu.update()
        #expect(menu.items.map(\.title) == ["開く", "コピー", "すべてステージ"])
        #expect(menu.items.map(\.keyEquivalent) == ["", "c", ""])
        #expect(copy.keyEquivalentModifierMask == .command && copy.accessibilityLabel() == "コピー")
        #expect(first.attributedTitle?.string == "開く\t↩")
        #expect(last.attributedTitle?.string == "すべてステージ\tSpace")
        func attribute(_ item: NSMenuItem, _ key: NSAttributedString.Key) -> Any? {
            guard let title = item.attributedTitle else { return nil }
            return title.attribute(key, at: title.length - 1, effectiveRange: nil)
        }
        let tabs = menu.items.compactMap { (attribute($0, .paragraphStyle) as? NSParagraphStyle)?.tabStops.first }
        #expect(tabs.count == 3 && tabs.allSatisfy { $0.alignment == .right && $0.location == tabs.first?.location })
        #expect(attribute(first, .font) as? NSFont == NSFont.menuFont(ofSize: 0))
        #expect(attribute(copy, .font) as? NSFont == PaneFont.monospaced(ofSize: 13, weight: .medium))
        #expect(attribute(last, .foregroundColor) as? NSColor == .disabledControlTextColor)
        menu.menu(menu, willHighlight: copy)
        #expect(attribute(copy, .foregroundColor) as? NSColor == .selectedMenuItemTextColor)
        menu.menuDidClose(menu)
        #expect(attribute(copy, .foregroundColor) as? NSColor == .secondaryLabelColor)
        #expect(copy.attributedTitle?.string == "コピー\tyy")
    }

    @Test func submenuUpdatesAvailabilityAndHintColorEachTime() throws {
        let parent = NSMenu(title: "")
        let menu = ShortcutMenu(title: "編集")
        parent.addItem(withTitle: "編集", action: nil, keyEquivalent: "").submenu = menu
        let fixed = menu.addCommand("開く", vim: "Enter") {}
        let copy = menu.addCommand("コピー", vim: "yy", keyEquivalent: "c", enabledWhen: { !fixed.isEnabled }) {}
        func color(_ item: NSMenuItem) -> NSColor? {
            guard let title = item.attributedTitle else { return nil }
            return title.attribute(.foregroundColor, at: title.length - 1, effectiveRange: nil) as? NSColor
        }
        for enabled in [false, true, false] {
            fixed.isEnabled = !enabled
            // autoenablesItems が false だと update() は何もしない。開く直前の通知を送る。
            menu.delegate?.menuNeedsUpdate?(menu)
            #expect(copy.isEnabled == enabled)
            #expect(color(copy) == (enabled ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor))
            #expect(color(fixed) == (enabled ? NSColor.disabledControlTextColor : NSColor.secondaryLabelColor))
        }
    }

    @Test func fetchKeepsReadOnlyCommandsAvailable() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: MenuWindow(), startupVisibleFrame: roomyVisibleFrame,
                              pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            try git(root, "branch", "topic")
            try Data("text".utf8).write(to: root.appending(path: "extra.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            var fetching = false
            var hold = true
            defer { hold = false }
            pane.executeSync = { _ in
                fetching = true
                try await waitFor { !hold }
                return GitSync.Outcome(message: "完了")
            }
            pane.startSync(.fetch, graph: try #require(view.graph))
            // 準備が終わる前に、WebKitの応答を待たずに条件を確かめる。
            try #require(pane.isOperating && !fetching)
            #expect(view.acceptsMenu)
            let preparing = view.treeMenu()
            #expect(!preparing.items[0].isEnabled && preparing.items[1].isEnabled)
            #expect(!preparing.items[3].isEnabled && !preparing.items[4].isEnabled)
            #expect(preparing.items.suffix(3).allSatisfy { $0.isEnabled })
            try await waitFor { fetching }
            let file = try await context(".file", in: view.diff)
            #expect(!file.items[0].isEnabled && file.items[1].isEnabled)
            #expect(!file.items[3].isEnabled && !file.items[4].isEnabled)
            #expect(file.items.suffix(3).allSatisfy { $0.isEnabled })
            file.performActionForItem(at: 8)
            #expect(board.string(forType: .string) == "extra.txt")
            let main = try await context(".ref-choice[data-ref='refs/heads/main']", in: view.web)
            #expect(!main.items[1].isEnabled && !main.items[2].isEnabled)
            let topic = try await context("[data-focus-ref='refs/heads/topic']", in: view.web)
            #expect(!topic.items[0].isEnabled && topic.items.last?.isEnabled == true)
            let row = try await context(".history-row[data-hash] code", in: view.web)
            #expect(row.items[0].isEnabled)
            let commit = try #require(view.graph?.commits.first)
            let revision = view.revision
            hold = false
            try await waitFor { !pane.isOperating }
            await view.loading?.value
            try #require(view.revision != revision)
            row.performActionForItem(at: 0)
            #expect(board.string(forType: .string) == commit.hash)
            row.performActionForItem(at: 1)
            #expect(board.string(forType: .string) == commit.subject)
            topic.performActionForItem(at: 2)
            #expect(board.string(forType: .string) == "topic")
            row.performActionForItem(at: 3)
            #expect(view.state.rangeAnchor == nil && pane.statusMessage == "一覧の更新後にもう一度クリックしてください")
        }
    }

    @Test func discardAllowsPathCopyOnlyAfterConfirmationCloses() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", window: MenuWindow(), pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            try Data("changed".utf8).write(to: root.appending(path: "0.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try sendEditorKeys("d", in: window)
            try #require(pane.discardPanel != nil && !view.acceptsMenu)
            try sendEditorKeys("\r", in: window)
            try #require(pane.isOperating && view.acceptsMenu)
            let menu = view.treeMenu()
            #expect(!menu.items[3].isEnabled && !menu.items[4].isEnabled)
            menu.performActionForItem(at: 6)
            #expect(board.string(forType: .string) == "0.txt")
            try await waitFor { !pane.isOperating }
            await view.loading?.value
            #expect(try String(contentsOf: root.appending(path: "0.txt"), encoding: .utf8) == "text")
        }
    }

    @Test func refreshedMenuCopiesOriginalPathsAndRejectsWritesToReplacement() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: MenuWindow(), pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            try FileManager.default.createDirectory(at: root.appending(path: "dir"), withIntermediateDirectories: false)
            let original = root.appending(path: "dir/a.txt")
            try Data("old".utf8).write(to: original)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let menu = try await context(".file", in: view.diff)
            try #require(menu.items[3].isEnabled)
            try FileManager.default.moveItem(at: original, to: root.appending(path: "b.txt"))
            let version = try #require(view.treeRevision)
            view.reload(automatically: true)
            let hit = ["version": version, "index": 0, "depth": 0]
            #expect(view.contextMenu(for: hit, in: view.diff) == nil)
            #expect(browser.activePane.statusMessage == "一覧の更新後にもう一度右クリックしてください")
            await view.loading?.value
            await view.diffLoading?.value
            try #require(view.state.selectedPath == "b.txt")
            menu.performActionForItem(at: 6)
            #expect(board.string(forType: .string) == "a.txt")
            menu.performActionForItem(at: 7)
            #expect(board.string(forType: .string) == original.path)
            menu.performActionForItem(at: 8)
            #expect(board.string(forType: .string) == "dir/a.txt")
            menu.performActionForItem(at: 3)
            #expect(!browser.activePane.isOperating && view.state.file?.stage == .unstaged)
            #expect(browser.activePane.statusMessage == "一覧の更新後にもう一度クリックしてください")
            browser.activePane.setStatus("")
            menu.performActionForItem(at: 4)
            #expect(browser.activePane.discardPanel == nil)
            #expect(browser.activePane.statusMessage == "一覧の更新後にもう一度クリックしてください")
        }
    }

    @Test func unchangedGraphStillRejectsSwitchFromOldMenu() async throws {
        try await withBrowser(window: MenuWindow(), startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "branch", "topic")
            let view = try await openGraph(browser, window)
            let topic = try await context("[data-focus-ref='refs/heads/topic']", in: view.web)
            try #require(topic.items[0].isEnabled)
            let graph = view.graph
            view.reload(automatically: true)
            await view.loading?.value
            try #require(view.graph == graph)
            topic.performActionForItem(at: 0)
            #expect(!browser.activePane.isOperating && browser.activePane.switchPanel == nil)
            #expect(browser.activePane.statusMessage == "一覧の更新後にもう一度クリックしてください")
        }
    }

    @Test func treeTargetsClickedRowAndBlocksBackgroundKeys() async throws {
        let host = MenuWindow()
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: host, pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            try FileManager.default.createDirectory(at: root.appending(path: "dir"), withIntermediateDirectories: false)
            for name in ["dir/a", "dir/b"] { try Data(name.utf8).write(to: root.appending(path: name)) }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try sendEditorKeys("/a", in: window)
            #expect(window.firstResponder !== view)
            let key = try editorKeyEvent("k", [], "k", in: window)
            host.duringMenu = {
                window.sendEvent(key)
                #expect(window.performKeyEquivalent(with: key))
            }
            let file = try await context(".file[data-index='1']", in: view.diff)
            host.duringMenu = nil
            host.onActivateForInput = { Issue.record("コピーでアプリをアクティブにしました") }
            #expect(view.state.selectedPath == "dir/b" && window.firstResponder === view)
            #expect(file.items.map(\.title) == ["開く", "親フォルダを新しいタブで開く", "", "ステージ", "変更を戻す…",
                                              "", "名前をコピー", "絶対パスをコピー", "相対パスをコピー"])
            #expect(file.items.allSatisfy { $0.keyEquivalent.isEmpty })
            file.performActionForItem(at: 8)
            host.onActivateForInput = nil
            #expect(board.string(forType: .string) == "dir/b")
            window.sendEvent(key)
            #expect(view.state.selectedPath == "dir/a")
            await view.diffLoading?.value
            let folder = try await context(".dir", in: view.diff, control: true)
            #expect(view.state.activeFolder?.path == "dir" && folder.items.first?.title == "フォルダを新しいタブで開く")
            #expect(try await view.diff.evaluateJavaScript("document.querySelector('details').open") as? Bool == true)
            folder.performActionForItem(at: 3)
            try await waitFor { browser.activePane.discardPanel != nil }
            browser.activePane.discardPanel?.cancel.performClick(nil)
            let stage = try await context(".file[data-index='1']", in: view.diff)
            host.onActivateForInput = { Issue.record("ステージでアプリをアクティブにしました") }
            stage.performActionForItem(at: 3)
            try await waitFor { view.state.files.last?.stage == .staged }
            await view.diffLoading?.value
            let staged = try await context(".file[data-index='1']", in: view.diff)
            #expect(staged.items[3].title == "アンステージ" && !staged.items[4].isEnabled)
        }
    }

    @Test func commitAndLabelsUseDifferentTargets() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: MenuWindow(), startupVisibleFrame: roomyVisibleFrame,
                              pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "branch", "topic")
            try Data("text".utf8).write(to: root.appending(path: "extra"))
            let view = try await openGraph(browser, window)
            let web = view.web
            let blank = try await web.callAsyncJavaScript("return gitGraph.context(-1, -1) === null",
                                                         arguments: [:], in: nil, contentWorld: .defaultClient)
            #expect(blank as? Bool == true)
            let working = try await context(".worktree .summary", in: web)
            #expect(working.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
            let row = ".history-row[data-hash] code"
            let hash = try #require(view.graph?.commits.first?.hash)
            let commit = try await context(row, in: web)
            #expect(view.state.current == .commit(hash))
            commit.performActionForItem(at: 0)
            #expect(board.string(forType: .string) == hash && hash.count == 40)
            let subject = try await context(row, in: web)
            subject.performActionForItem(at: 1)
            #expect(board.string(forType: .string) == "<img src=x> & 件名")
            let range = try await context(row, in: web)
            range.performActionForItem(at: 3)
            #expect(view.state.rangeAnchor == hash)
            let tag = try await context("[data-focus-ref='refs/tags/v1']", in: web)
            #expect(tag.items.map(\.title) == ["名前をコピー"])
            tag.performActionForItem(at: 0)
            #expect(board.string(forType: .string) == "v1")
            #expect(view.state.rangeAnchor == hash && view.state.current == .commit(hash) && view.state.pin == nil)
            let main = try await context(".ref-choice[data-ref='refs/heads/main']", in: web, control: true)
            #expect(main.items.map(\.title) == ["切り替え…", "pull", "push…", "", "名前をコピー"])
            #expect(main.items.prefix(3).allSatisfy { !$0.isEnabled })
            let topic = try await context("[data-focus-ref='refs/heads/topic']", in: web)
            #expect(topic.items.map(\.title) == ["切り替え…", "", "名前をコピー"])
            #expect(view.state.pin == nil && view.state.rangeAnchor == hash)
            topic.performActionForItem(at: 0)
            try await waitFor { browser.activePane.switchPanel != nil }
            try sendEditorKeys("\u{1b}", in: window)
            #expect(window.firstResponder === view)
            let initial = try await context(".history-row[data-hash]:last-of-type code", in: web)
            #expect(initial.items[0].isEnabled && view.state.rangeAnchor == nil)
            await view.diffLoading?.value
            let historical = try await context(".file", in: view.diff)
            #expect(!historical.items[3].isEnabled && !historical.items[4].isEnabled)
        }
    }

    @Test func menuCopiesCapturedValuesAfterPushConfirmationAppears() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: MenuWindow(), pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            try Data("text".utf8).write(to: root.appending(path: "extra.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            pane.showSyncFailure = { alert, _ in Issue.record("pushの準備に失敗しました。\(alert.informativeText)") }
            await view.diffLoading?.value
            let file = try await context(".file", in: view.diff)
            let row = try await context(".history-row[data-hash] code", in: view.web)
            let graph = try #require(view.graph)
            let commit = try #require(graph.commits.first)
            let main = try #require(graph.refs.first { $0.ref == "refs/heads/main" })

            pane.startSync(.push, graph: graph)
            try #require(pane.isOperating && view.acceptsMenu)
            let branch = view.refMenu(main, graph: graph)
            try await waitFor { pane.pushPanel?.phase == .confirming }
            try #require(!view.acceptsMenu)
            row.performActionForItem(at: 0)
            #expect(board.string(forType: .string) == commit.hash)
            row.performActionForItem(at: 1)
            #expect(board.string(forType: .string) == commit.subject)
            let copyName = try #require(branch.items.firstIndex { $0.title == "名前をコピー" })
            branch.performActionForItem(at: copyName)
            #expect(board.string(forType: .string) == "main")
            file.performActionForItem(at: 6)
            #expect(board.string(forType: .string) == "extra.txt")
            file.performActionForItem(at: 7)
            #expect(board.string(forType: .string) == root.appending(path: "extra.txt").path)
            row.performActionForItem(at: 3)
            #expect(view.state.rangeAnchor == nil)
            try sendEditorKeys("\u{1b}", in: window)
            #expect(pane.pushPanel == nil)
        }
    }

    @Test func currentBranchOffersPushConfirmationOnlyWhenAhead() async throws {
        try await withBrowser(window: MenuWindow(), startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            let view = try await openGraph(browser, window)
            let main = ".ref-choice[data-ref='refs/heads/main']"
            let current = try await context(main, in: view.web)
            #expect(current.items[1].isEnabled && !current.items[2].isEnabled)
            try git(root, "commit", "--allow-empty", "-qm", "local")
            view.reload()
            await view.loading?.value
            let ahead = try await context(main, in: view.web)
            try #require(ahead.items[2].isEnabled)
            ahead.performActionForItem(at: 2)
            try await waitFor { browser.activePane.pushPanel != nil }
            try sendEditorKeys("\u{1b}", in: window)
            #expect(browser.activePane.pushPanel == nil && window.firstResponder === view)
        }
    }

    @Test(arguments: ["txt", "md"])
    func diffPreservesSelectionAndCopiesOnlyText(ext: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(window: MenuWindow(), pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            try Data("本文\n".utf8).write(to: root.appending(path: "extra.\(ext)"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let selector = ext == "md" ? ".msg-line" : ".diff-line-content-raw, .diff-line-syntax-raw"
            let empty = try await context(selector, in: view.diff)
            #expect(empty.items.count == 1 && !empty.items[0].isEnabled)
            try await view.diff.runScript("getSelection().selectAllChildren(document.querySelector(selector))",
                                          arguments: ["selector": selector])
            let selected = try await context(selector, in: view.diff, control: true)
            #expect(selected.items[0].isEnabled && selected.items[0].keyEquivalent == "c")
            selected.performActionForItem(at: 0)
            try await waitFor { board.string(forType: .string) == "本文" }
            #expect(window.firstResponder === view)
        }
    }
}
