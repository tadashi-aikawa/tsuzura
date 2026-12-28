import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

func git(_ root: URL, _ arguments: String...) throws {
    let process = Process()
    process.executableURL = try #require(GitWorktree.executable())
    process.currentDirectoryURL = root
    process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
    process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "user.name=テスト",
                         "-c", "user.email=test@example.invalid"] + arguments
    try process.runAndWait()
    try #require(process.terminationStatus == 0)
}

extension Process {
    /// 起動して終了を待つ。メインスレッドの `waitUntilExit()` は終了に気づくまで60ミリ秒ほどかかるので使わない。
    func runAndWait() throws {
        let exited = DispatchSemaphore(value: 0)
        terminationHandler = { _ in exited.signal() }
        try run()
        exited.wait()
    }
}

@MainActor
func repository(_ pane: PaneController) throws -> URL {
    let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
    try git(root, "init", "-q", "-b", "main")
    try git(root, "add", ".")
    try git(root, "commit", "-qm", "最初")
    try git(root, "tag", "v1")
    try git(root, "commit", "--allow-empty", "-qm", "<img src=x> & 件名")
    return root
}

@MainActor
func openGraph(_ browser: BrowserWindowController, _ window: NSWindow) async throws -> GitView {
    try sendEditorKeys("gl", in: window)
    try await waitFor { browser.activePane.gitView != nil }
    let view = try #require(browser.activePane.gitView)
    if ProcessInfo.processInfo.environment["TSUZURA_GRAPH_BENCHMARK"] != nil {
        view.web.configuration.preferences.inactiveSchedulingPolicy = .none
        view.diff.configuration.preferences.inactiveSchedulingPolicy = .none
    }
    window.contentView?.layoutSubtreeIfNeeded()
    await view.loading?.value
    try #require(!view.web.isHidden, "\(view.statusMessage)")
    return view
}

@MainActor
private func position(_ pane: PaneController) throws -> String {
    let label = pane.view.subviews.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "カーソル位置" }
    return try #require(label).stringValue
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitGraphTests {
    @Test func newTabFromGitEditorShowsTheEditedFile() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(component: "example.txt")
            try Data("example".utf8).write(to: file)
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { graph.state.selectedPath == "src/example.txt" }
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys(":tabnew\r", in: window)
            let listing = browser.activePane
            try #require(listing !== pane)
            try await waitFor { !listing.isLoading }
            #expect(listing.directoryPath == folder.path && listing.previewEntry?.path == file.path)
            #expect(pane.fileEditor != nil && pane.gitView === graph)
        }
    }

    @Test func quickSwitchInGitEditorUsesTheGitRootAndRestoresFocus() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = folder.appending(component: "example.txt")
            try Data("example".utf8).write(to: file)
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { graph.state.selectedPath == "src/example.txt" }
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            try sendEditorKeys("x", in: window)
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("f", in: window)
            let input = try #require(window.firstResponder as? NSTextView)
            input.insertText("example", replacementRange: input.selectedRange())
            let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
            try await waitFor { list.selectedPath == file.path }
            #expect(list.selectedCandidate?.displayPath == "src/example.txt")
            let table = try #require(list.documentView as? FileTableView)
            window.contentView?.layoutSubtreeIfNeeded()
            try await waitFor { mark(in: table, row: 0)?.stringValue == "?" }
            try sendEditorKeys("\u{1b}", in: window)
            let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
            #expect(!field.isHidden && field.showsUnsavedMark && field.toolTip == file.path)
            #expect(window.firstResponder === editor.textView && editor.model.text == "xample")
            try sendEditorKeys("ZQ", in: window)
            #expect(window.firstResponder === graph && field.isHidden)
        }
    }

    @Test func visitedInputAfterDiscardingAnEditClosesOnGraphClick() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try Data("変更".utf8).write(to: root.appending(component: "0.txt"))
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { graph.state.file != nil }
            // Gitビューに戻るまでは、ロゴを外してファイル名を出す。
            let tab = try #require((browser.tabBar.accessibilityTabs() as? [NSView])?.last)
            let label = try #require(tab.subviews.first as? NSTextField)
            let logo = try #require(tab.subviews.compactMap { $0 as? NSImageView }.first)
            #expect(label.stringValue == root.lastPathComponent && !logo.isHidden)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            #expect(label.stringValue == "0.txt" && window.title == "0.txt" && logo.isHidden)
            #expect(tab.accessibilityLabel() == "0.txt")
            try sendEditorKeys("x", in: window)
            #expect(tab.accessibilityLabel() == "0.txt　未保存の変更あり")
            let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
            #expect(field.showsUnsavedMark)
            try sendEditorKeys(":q!\r", in: window)
            #expect(label.stringValue == root.lastPathComponent && window.title == root.lastPathComponent && !logo.isHidden)
            #expect(tab.accessibilityLabel() == "Gitビュー　\(root.lastPathComponent)")
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("z", in: window)
            #expect(pane.isChoosingLocation && !field.showsUnsavedMark)
            #expect(field.accessibilityLabel() == "現在のフォルダ" && field.toolTip == pane.directoryPath)
            graph.rowClicked?()
            #expect(!pane.isChoosingLocation && field.isHidden && window.firstResponder === graph)
            #expect(browser.preview.view.window == nil)
        }
    }

    @Test func visitedFolderOpensInNewTabOnlyAfterConfirmation() async throws {
        let visits = VisitedFolderStore()
        try await withBrowser(visitedFolders: visits, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "訪問先", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            visits.record(folder.path)
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            let selection = graph.state.selection
            #expect(window.performKeyEquivalent(with: try editorKeyEvent("j", .command, "j", in: window)))
            try sendEditorKeys("z", in: window)
            let input = try #require(window.firstResponder as? NSTextView)
            let field = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
            #expect(field.currentEditor() === input)
            #expect(!field.isHidden && field.placeholderString == "以前に開いたフォルダを絞り込む")
            #expect(pane.selectedLocationPreview?.entry.url.path == folder.path)
            #expect(browser.preview.view.window === window)
            input.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            #expect(window.firstResponder === graph && field.isHidden)
            #expect(browser.preview.view.window == nil && browser.panes.count == 2)

            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("z", in: window)
            let query = try #require(window.firstResponder as? NSTextView)
            query.insertText("訪問", replacementRange: query.selectedRange())
            query.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { browser.activePane.directoryPath == folder.path && !browser.activePane.isLoading }
            #expect(browser.panes.count == 3 && browser.panes[2] === browser.activePane)
            #expect(browser.activePane.gitView == nil && window.firstResponder === browser.activePane.table)
            try sendEditorKeys("gT", in: window)
            #expect(browser.activePane === pane && window.firstResponder === graph)
            #expect(graph.state.selection == selection && pane.directoryPath == root.path)
        }
    }

    @Test func outsideWorktreeAndSelectionDoNotOpenTabs() async throws {
        try await withBrowser { browser, window in
            let original = browser.activePane
            try sendEditorKeys("gl", in: window)
            try await waitFor { original.statusMessage == "Gitの作業ツリーが見つかりません" }
            _ = try repository(original)
            try sendEditorKeys("vgl", in: window)
            #expect(try status(original).contains("選択モード"))
            #expect(browser.panes.count == 1)
            #expect(browser.activePane === original)
        }
    }

    @Test func sparrowShowsOnlyWhileTheFirstGraphLoads() async throws {
        #expect(GitLoadingView.hasArtwork)
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            try sendEditorKeys("gl", in: window)
            try await waitFor { browser.activePane.gitView != nil }
            let view = try #require(browser.activePane.gitView)
            // タブを開いた時点で雀が見え、描いたら消える
            #expect(!view.loadingArt.isHidden)
            #expect(view.loadingArt.isHopping == !RowFeedbackStyle.reducesMotion)
            await view.loading?.value
            try #require(!view.web.isHidden, "\(view.statusMessage)")
            try await waitFor { view.loadingArt.isHidden }
            // 描いたあとの読み直しと自動更新では出さない
            view.reload()
            #expect(view.loadingArt.isHidden)
            await view.loading?.value
            view.reload(automatically: true)
            #expect(view.loadingArt.isHidden)
            await view.loading?.value
            #expect(view.loadingArt.isHidden)

            // 初回の読み込みに失敗したら消す。自動更新では出し直さず、r では出す
            var reader = view.reader
            reader.limits.graphBytes = 1
            let failing = GitView(reader: reader)
            failing.frame = view.bounds
            view.addSubview(failing)
            defer { failing.stop(); failing.removeFromSuperview() }
            failing.reload()
            #expect(!failing.loadingArt.isHidden)
            await failing.loading?.value
            #expect(failing.graph == nil)
            try await waitFor { failing.loadingArt.isHidden }
            failing.reload(automatically: true)
            #expect(failing.loadingArt.isHidden)
            await failing.loading?.value
            failing.reload()
            #expect(!failing.loadingArt.isHidden)
            await failing.loading?.value
            try await waitFor { failing.loadingArt.isHidden }
        }
    }

    @Test func sparrowShowsImmediatelyAndCanReappearDuringFade() async throws {
        try await withBrowser { _, window in
            let art = GitLoadingView()
            art.show()
            #expect(!art.isHidden && art.alphaValue == 1)
            window.contentView?.addSubview(art)
            defer { art.removeFromSuperview() }
            #expect(art.isHopping == !RowFeedbackStyle.reducesMotion)
            #expect(art.hitTest(.zero) == nil)
            art.dismiss()
            art.show()
            // 前のフェードが終わっても再試行中の雀は残る。
            try await Task.sleep(for: .milliseconds(250))
            #expect(!art.isHidden && art.alphaValue == 1)
            #expect(art.isHopping == !RowFeedbackStyle.reducesMotion)
            art.dismiss()
            try await waitFor { art.isHidden }
            #expect(!art.isHopping)
        }
    }

    @Test func tabShowsCommitsTheCurrentBranchHasNotPushed() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try Data("変更".utf8).write(to: root.appending(component: "0.txt"))
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            let tab = try #require((browser.tabBar.accessibilityTabs() as? [NSView])?.last)
            let name = root.lastPathComponent
            @MainActor func shown() -> [String] {
                browser.tabBar.layoutSubtreeIfNeeded()
                return texts(tab).map(\.stringValue)
            }
            // 追跡先が無いブランチはpushできないので、件数を出さない。
            #expect(shown() == [name])
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            // 裏のタブでも、アプリに戻ったときの読み直しで合わせる。
            try sendEditorKeys("gt", in: window)
            try #require(browser.activePane !== pane)
            pane.applicationDidBecomeActive()
            await graph.loading?.value
            #expect(shown() == [name, "↑1"])
            #expect(tab.accessibilityLabel() == "Gitビュー　\(name)　未pushのコミット1件")
            #expect(browser.activePane !== pane)
            try git(root, "commit", "--allow-empty", "-qm", "次")
            pane.applicationDidBecomeActive()
            await graph.loading?.value
            #expect(shown() == [name, "↑2"])
            // エディターを開いている間は、タブの名前がファイル名に変わるので出さない。
            try sendEditorKeys("gT", in: window)
            try #require(browser.activePane === pane)
            try await waitFor { graph.state.selectedPath == "0.txt" }
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            #expect(shown() == ["0.txt"])
            try sendEditorKeys(":q\r", in: window)
            #expect(shown() == [name, "↑2"])
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
            graph.reload()
            await graph.loading?.value
            #expect(shown() == [name])
        }
    }

    @Test func insertsToRightNavigatesAndClosesToLeft() async throws {
        try await withBrowser { browser, window in
            let original = browser.activePane
            let root = try repository(original)
            try sendEditorKeys("t", in: window)
            let right = browser.activePane
            try sendEditorKeys("gT", in: window)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            #expect(browser.panes.count == 3)
            #expect(browser.panes[1] === pane && browser.panes[2] === right)
            #expect(browser.preview.view.window == nil)
            #expect(window.title == root.lastPathComponent)
            #expect(window.firstResponder === view)
            let tabs = try #require(browser.tabBar.accessibilityTabs() as? [NSView])
            let label = try #require(tabs[1].subviews.first as? NSTextField)
            let icon = try #require(tabs[1].subviews.compactMap { $0 as? NSImageView }.first)
            #expect(label.stringValue == root.lastPathComponent && !icon.isHidden)
            let logo = try #require(icon.image)
            #expect(logo === GitIcons.repository)
            let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
            let statusLabel = try #require(footer.arrangedSubviews.last as? NSTextField)
            let branch = try #require(statusLabel.subviews.compactMap { $0 as? NSImageView }.first)
            #expect(!branch.isHidden && branch.image === GitIcons.branch)
            #expect(try status(pane) == "main")
            #expect(try position(pane) == "1 / 2")
            let head = try #require(view.graph?.head)
            #expect(view.state.selection == .commit(head))
            try sendEditorKeys("JJ", in: window)
            #expect(try position(pane) == "2 / 2")
            try sendEditorKeys("KK", in: window)
            #expect(try position(pane) == "1 / 2")
            try sendEditorKeys(":t", in: window)
            #expect(try status(pane) == ":t")
            try send("\u{1b}", code: 53, to: window)
            for (key, code) in [("v", UInt16(9)), ("s", UInt16(1))] {
                try command(key, code: code, in: window)
                #expect(try status(pane) == "Gitビューは分割できません")
                #expect(browser.panes.count == 3)
            }
            try sendEditorKeys("gt", in: window)
            #expect(browser.activePane === right)
            try sendEditorKeys("gTq", in: window)
            #expect(browser.activePane === original && browser.panes.count == 2)
            #expect(browser.preview.view.window === window)
        }
    }

    @Test(arguments: [false, true]) func externalOpenKeepsGraphToTheLeft(edit: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try sendEditorKeys("t", in: window)
            let right = browser.activePane
            try sendEditorKeys("gT", in: window)
            let view = try await openGraph(browser, window)
            try sendEditorKeys("J", in: window)
            let selected = view.state.selection
            let file = root.appending(component: "7.txt")
            var url = URLComponents(string: "tsuzura://edit")
            url?.queryItems = [URLQueryItem(name: "path", value: file.path)]
            let request = try #require(url?.url)
            AppDelegate(browser: browser).application(NSApp, open: [edit ? request : file])
            #expect(browser.activePane.gitView === view && browser.panes.count == 3)
            await browser.activePane.externalOpenTask?.value
            let opened = browser.activePane
            try #require(browser.panes.count == 4)
            #expect(browser.panes[1].gitView === view && browser.panes[2] === opened && browser.panes[3] === right)
            try await waitFor { !opened.isLoading && opened.previewEntry?.path == file.path && (!edit || opened.fileEditor != nil) }
            #expect(opened.gitView == nil)
            #expect(opened.fileEditor?.file.url.path == (edit ? file.path : nil))
            try sendEditorKeys("gT", in: window)
            #expect(browser.activePane.gitView === view && view.state.selection == selected)
        }
    }

    @Test func missingOrCancelledExternalPathLeavesOnlyTheGraphAndOriginalTab() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let delegate = AppDelegate(browser: browser)
            delegate.application(NSApp, open: [root.appending(component: "missing")])
            delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
            await pane.externalOpenTask?.value
            await view.loading?.value
            #expect(try status(pane) == "パスが見つかりません")
            #expect(browser.activePane === pane && browser.panes.count == 2)
            delegate.application(NSApp, open: [root])
            let task = try #require(pane.externalOpenTask)
            try sendEditorKeys("J", in: window)
            await task.value
            #expect(task.isCancelled && view.index == 1)
            #expect(browser.activePane === pane && browser.panes.count == 2)
        }
    }

    @Test(arguments: [false, true]) func editURLReusesEditorWithoutCreatingATab(throughLink: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let original = browser.activePane
            let root = try repository(original)
            let file = root.appending(component: "0.txt")
            let link = root.appending(component: "link.txt")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            let view = try await openGraph(browser, window)
            try sendEditorKeys("gt\r", in: window)
            try await waitFor { original.fileEditor != nil }
            let editor = try #require(original.fileEditor)
            try sendEditorKeys("xgt", in: window)
            let graphPane = browser.activePane
            try #require(graphPane.gitView === view && original.editorDirty)
            var url = URLComponents(string: "tsuzura://edit")
            url?.queryItems = [URLQueryItem(name: "path", value: (throughLink ? link : file).path)]
            AppDelegate(browser: browser).application(NSApp, open: [try #require(url?.url)])
            await graphPane.externalOpenTask?.value
            #expect(browser.activePane === original && original.fileEditor === editor && original.editorDirty)
            #expect(browser.panes.count == 2 && graphPane.gitView === view)
            #expect(window.firstResponder === editor.textView)
        }
    }

    @Test func externalPathDuringFileOperationsAndHistoryReportsOnGraph() async throws {
        try await withTrashBrowser { browser, window, _ in
            let original = browser.activePane
            let root = try repository(original)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            for key in ["dd", "u", "redo"] {
                try sendEditorKeys("gt", in: window)
                if key == "redo" { try send("r", code: 15, modifiers: .control, to: window) }
                else { try sendEditorKeys(key, in: window) }
                try #require(original.isOperating)
                #expect(original.operations.isReplayingHistory == (key != "dd"))
                try sendEditorKeys("gt", in: window)
                try #require(browser.activePane === pane)
                browser.open(.reveal(root.path))
                #expect(pane.externalOpenTask == nil)
                #expect(try status(pane) == "ファイル操作中は移動できません")
                try await waitFor { !original.isOperating && !original.isLoading }
                await view.loading?.value
                #expect(try status(pane) == "ファイル操作中は移動できません")
                #expect(browser.activePane === pane && browser.panes.count == 2)
            }
        }
    }

    @Test func editorIgnoresGLAndTabClickCancelsPendingLookup() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let original = browser.activePane
            _ = try repository(original)
            try sendEditorKeys("\r", in: window)
            try await waitFor { original.fileEditor != nil }
            try sendEditorKeys("gl", in: window)
            #expect(original.gitRootTask == nil && original.fileEditor != nil && browser.panes.count == 1)
            try sendEditorKeys("ZQtgl", in: window)
            let lookup = try #require(browser.activePane.gitRootTask)
            window.contentView?.layoutSubtreeIfNeeded()
            try tabMouse(.leftMouseDown, browser.tabBar, x: 20)
            try tabMouse(.leftMouseUp, browser.tabBar, x: 20)
            #expect(lookup.isCancelled)
            await lookup.value
            #expect(browser.activePane === original && browser.panes.count == 2)
        }
    }

    @Test func menuShortcutsPassThroughGButCancelLayoutAndCommandLine() async throws {
        try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
            let original = browser.activePane
            _ = try repository(original)
            let view = try await openGraph(browser, window)
            let close = try editorKeyEvent("w", .command, "w", in: window)
            let quit = try editorKeyEvent("q", .command, "q", in: window)
            for event in [quit, close] {
                try sendEditorKeys(":ta", in: window)
                #expect(window.performKeyEquivalent(with: event))
                #expect(!view.keys.isPending)
                try send("w", code: 13, modifiers: .control, to: window)
                #expect(window.performKeyEquivalent(with: event))
                #expect(!view.keys.isPending)
                try sendEditorKeys("g", in: window)
                #expect(!window.performKeyEquivalent(with: event))
                if event === quit { try send("\u{1b}", code: 53, to: window) }
            }
            let menu = TsuzuraApp.makeMainMenu()
            let file = try #require(menu.items.compactMap(\.submenu).first { $0.title == "ファイル" })
            let item = try #require(file.item(withTitle: "閉じる"))
            item.target = window
            #expect(file.performKeyEquivalent(with: close))
            #expect(browser.activePane === original && browser.panes.count == 1)
        }
    }

    @Test func holdingQuitClosesOnlyTheFirstGraph() async throws {
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            _ = try await openGraph(browser, window)
            try sendEditorKeys("gT", in: window)
            let remaining = try await openGraph(browser, window)
            try sendEditorKeys("gtq", in: window)
            let repeated = try editorKeyEvent("q", [], "q", isARepeat: true, in: window)
            window.sendEvent(repeated)
            #expect(browser.activePane.gitView === remaining)
            #expect(browser.panes.count == 2)
        }
    }

    @Test func uncommittedReloadAndFileKeysStayInGraph() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withTrashBrowser(pasteboard: board) { browser, window, trash in
            let original = browser.activePane
            // p と u が両方漏れても相殺されないよう、取り消せるコピーを先に作る。
            try sendEditorKeys("yy", in: window)
            try await waitFor { !original.isOperating && !original.isLoading }
            try sendEditorKeys("p", in: window)
            try await waitFor { !original.isOperating && !original.isLoading && original.table.numberOfRows == 36 }
            let change = board.changeCount
            let root = try repository(original)
            let extra = root.appending(component: "new")
            try Data("変更".utf8).write(to: extra)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            #expect(view.state.selection == .uncommitted)
            #expect(try position(pane) == "1 / 3")
            let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            try #require(FileDrop.accepts(board))
            #expect(!pane.acceptDrop(board, from: nil, mask: .copy))
            for key in ["J", "d", "d", "R", "p", "u", "o", "x"] {
                try sendEditorKeys(key, in: window)
                #expect(!pane.operations.isOperating, "キー \(key)")
                await view.loading?.value
                #expect(pane.inputMode == .navigation && original.inputMode == .navigation)
                #expect(window.firstResponder === view && pane.fileEditor == nil)
                #expect(board.changeCount == change)
                var history = pane.operations.history
                #expect(history.takeLast() != nil && history.takeLast() == nil)
                #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == before)
                #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
            }
            #expect(try position(pane) == "2 / 3")
            #expect(try status(pane) == "main")
            try git(root, "add", "new")
            try git(root, "commit", "-qm", "変更")
            try sendEditorKeys("R", in: window)
            await view.loading?.value
            #expect(view.graph?.dirtyCount == 0 && view.graph?.commits.count == 3)
            #expect(try position(pane) == "2 / 3")
            try sendEditorKeys("gtq", in: window)
            #expect(browser.activePane === pane && browser.panes.count == 1 && !browser.tabBar.isHidden)
            try sendEditorKeys(":q", in: window)
            try send("\r", code: 36, to: window)
            try await waitFor { pane.gitView == nil && !pane.isLoading }
            #expect(pane.directoryPath == root.path)
            #expect(pane.table.numberOfRows > 0 && window.firstResponder === pane.table)
            #expect(browser.preview.view.window === window)
        }
    }

    @Test func tabCommandsAndLastQuitFromSubdirectory() async throws {
        try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let folder = root.appending(component: "sub", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            pane.open(path: folder.path)
            try await waitFor { pane.directoryPath == folder.path && !pane.isLoading }
            try sendEditorKeys(".", in: window)
            try await waitFor { !pane.isLoading }
            try #require(!pane.previewFolderSource.showsHiddenFiles)
            let view = try await openGraph(browser, window)
            #expect(view.reader.root.path == root.path)
            let new = try editorKeyEvent("t", .command, "t", in: window)
            #expect(window.performKeyEquivalent(with: new))
            #expect(browser.activePane.gitView == nil && !browser.activePane.previewFolderSource.showsHiddenFiles)
            try sendEditorKeys("q", in: window)
            try sendEditorKeys(":tabnew", in: window)
            try send("\r", code: 36, to: window)
            #expect(browser.activePane.gitView == nil && browser.activePane.directoryPath == root.path)
            #expect(!browser.activePane.previewFolderSource.showsHiddenFiles)
            try send("\t", code: 48, modifiers: [.control, .shift], to: window)
            #expect(browser.activePane.gitView === view)
            try sendEditorKeys(":tabc", in: window)
            try send("\r", code: 36, to: window)
            #expect(browser.activePane === pane)
            try sendEditorKeys("gtq", in: window)
            let last = try await openGraph(browser, window)
            try sendEditorKeys("gtq", in: window)
            #expect(browser.activePane.gitView === last)
            try sendEditorKeys("q", in: window)
            try await waitFor { browser.activePane.gitView == nil && !browser.activePane.isLoading }
            #expect(browser.activePane.directoryPath == root.path)
            #expect(!browser.activePane.previewFolderSource.showsHiddenFiles)
            #expect(window.firstResponder === browser.activePane.table)
        }
    }

    @Test func automaticReloadSkipsUnchangedGraphWithoutShowingProgress() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let delegate = AppDelegate(browser: browser)
            let active = Notification(name: NSApplication.didBecomeActiveNotification)
            // 行の再利用だけでは履歴の再送を検出できないので、WebKit側の呼び出しを直接数える。
            try await view.web.runScript("""
                const load = gitGraph.load;
                globalThis.loadCount = 0;
                gitGraph.load = (...args) => { ++globalThis.loadCount; return load(...args); };
                """, arguments: [:])
            @MainActor func loads() async throws -> Int {
                let result = try await view.web.callAsyncJavaScript("return globalThis.loadCount",
                    arguments: [:], in: nil, contentWorld: .defaultClient)
                return try #require(result as? Int)
            }
            delegate.applicationDidBecomeActive(active)
            let task = try #require(view.loading)
            #expect(try status(pane) == "main")
            try sendEditorKeys("J", in: window)
            #expect(try status(pane) == "main")
            await view.diffLoading?.value
            let revision = view.state.revision
            await task.value
            #expect(try await loads() == 0)
            #expect(view.state.revision == revision && view.index == 1)
            // HEADと件数が同じでも、タグだけの変更は描画する。
            try git(root, "tag", "v2")
            delegate.applicationDidBecomeActive(active)
            #expect(try status(pane) == "main")
            await view.loading?.value
            #expect(try await loads() == 1)
            #expect(view.graph?.tags.count == 2 && view.index == 1)
            try sendEditorKeys("R", in: window)
            #expect(try status(pane) == "コミットを取得中…")
            await view.loading?.value
            #expect(try await loads() == 2)
        }
    }

    @Test func activationReloadsBackgroundGraphAndFallsBackToHead() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data().write(to: root.appending(component: "new"))
            let view = try await openGraph(browser, window)
            try #require(view.state.selection == .uncommitted)
            try sendEditorKeys("gt", in: window)
            try git(root, "add", "new")
            try git(root, "commit", "-qm", "変更")
            let delegate = AppDelegate(browser: browser)
            let active = Notification(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            await view.diffLoading?.value
            let revision = view.state.revision
            delegate.applicationDidBecomeActive(active)
            let old = try #require(view.loading)
            delegate.applicationDidBecomeActive(active)
            #expect(old.isCancelled)
            await old.value
            await view.loading?.value
            let head = try #require(view.graph?.head)
            await view.diffLoading?.value
            // グラフと、新しい行のファイル一覧の確定で1回ずつ進む。
            #expect(view.state.revision == revision + 2)
            #expect(view.graph?.dirtyCount == 0 && view.graph?.commits.count == 3)
            #expect(view.state.selection == .commit(head))
            #expect(browser.activePane.gitView == nil)
        }
    }

    @Test func operationsInSubdirectoryRefreshBackgroundGraphAndKeepSelection() async throws {
        try await withTrashBrowser { browser, window, _ in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            let folder = root.appending(component: "sub", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(component: "tracked"))
            _ = try repository(pane)
            pane.open(path: folder.path)
            try await waitFor { pane.previewEntry?.name == "tracked" && !pane.isLoading }
            let view = try await openGraph(browser, window)
            try sendEditorKeys("Jgt", in: window)
            let selected = view.state.selection
            await view.diffLoading?.value
            for (key, dirty) in [("dd", 1), ("u", 0), ("redo", 1)] {
                let revision = view.state.revision
                if key == "redo" { try send("r", code: 15, modifiers: .control, to: window) }
                else { try sendEditorKeys(key, in: window) }
                try await waitFor { !pane.isOperating && !pane.isLoading }
                await view.loading?.value
                #expect(view.graph?.dirtyCount == dirty)
                await view.diffLoading?.value
                #expect(view.state.revision == revision)
                #expect(view.state.selection == selected)
            }
        }
    }

    @Test func operationsAndEditorSavesOutsideWorktreeAlsoRefreshGraph() async throws {
        try await withTrashBrowser { browser, window, _ in
            let pane = browser.activePane
            let parent = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let root = parent.appending(component: "repo", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data().write(to: root.appending(component: "tracked"))
            pane.open(path: root.path)
            try await waitFor { pane.previewEntry?.name == "tracked" && !pane.isLoading }
            _ = try repository(pane)
            let view = try await openGraph(browser, window)
            try sendEditorKeys("gt", in: window)
            pane.open(path: parent.appending(component: "0.txt").path)
            try await waitFor { pane.previewEntry?.name == "0.txt" && !pane.isLoading }
            // 作業ツリーの外での操作はグラフに現れない。別途追加したタグで再取得を確かめる。
            try git(root, "tag", "outside")
            try sendEditorKeys("dd", in: window)
            try await waitFor { !pane.isOperating && !pane.isLoading }
            await view.loading?.value
            #expect(view.graph?.tags.count == 2)
            pane.open(path: parent.appending(component: "1.txt").path, edit: true)
            try await waitFor { pane.fileEditor != nil }
            try git(root, "tag", "saved")
            try sendEditorKeys("x:w\r", in: window)
            try await waitFor { !pane.savingEditor && !pane.editorDirty }
            await view.loading?.value
            #expect(view.graph?.tags.count == 3 && view.graph?.dirtyCount == 0)
            #expect(browser.activePane === pane && browser.panes.count == 2)
        }
    }

    @Test func movementDuringReloadKeepsProgressAndLatestSelection() async throws {
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let selected = view.state.rows.last
            try sendEditorKeys("RJ", in: window)
            #expect(try status(browser.activePane) == "コミットを取得中…")
            #expect(try position(browser.activePane) == "2 / 2")
            await view.loading?.value
            #expect(view.state.selection == selected)
            #expect(try status(browser.activePane) == "main")
        }
    }

    @Test func reloadReportsTheFirstDiagnosticAndKeepsTheLastGraph() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let config = root.appending(path: ".git/config")
            let previous = try Data(contentsOf: config)
            try Data("[invalid\n".utf8).write(to: config)
            try sendEditorKeys("R", in: window)
            await view.loading?.value
            let diagnostic = try status(browser.activePane)
            #expect(diagnostic.contains("config") && !diagnostic.contains("\n"))
            #expect(view.state.rows.count == 2 && !view.web.isHidden)
            try previous.write(to: config)
            try sendEditorKeys("R", in: window)
            await view.loading?.value
            #expect(try status(browser.activePane) == "main")
        }
    }

    @Test func clickAppearanceAndWebIsolation() async throws {
        let server = try PreviewHTTPProbe()
        defer { server.stop() }
        let probe = try await server.url()
        _ = try await URLSession.shared.data(from: probe)
        try await withBrowser { browser, window in
            window.appearance = NSAppearance(named: .aqua)
            let root = try repository(browser.activePane)
            try git(root, "switch", "--detach", "-q")
            let view = try await openGraph(browser, window)
            let web = view.web
            let head = try #require(view.graph?.head)
            #expect(try status(browser.activePane) == String(head.prefix(12)))
            #expect(!web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
            let page = try await web.evaluateJavaScript("typeof gitGraph")
            #expect(page as? String == "undefined")
            let check = try await web.callAsyncJavaScript("""
                const row = document.querySelector('.history-row');
                const csp = document.querySelector('meta[http-equiv="Content-Security-Policy"]').content;
                const img = new Image();
                img.src = url;
                await img.decode().catch(() => {});
                return [csp.includes("default-src 'none'") && !csp.includes('unsafe-eval'),
                    typeof gitGraph === 'object', row.clientHeight === 28,
                    row.querySelector('.subject').textContent === '<img src=x> & 件名',
                    !document.querySelector('img,input,.face,.history-head'),
                    getComputedStyle(document.querySelector('.ref.tag')).borderTopColor === 'rgb(163, 163, 163)',
                    !!row.querySelector('.lanes path'),
                    getComputedStyle(row).backgroundColor === 'rgb(61, 122, 53)'];
                """, arguments: ["url": probe.absoluteString], in: nil, contentWorld: .defaultClient)
            #expect(check as? [Bool] == Array(repeating: true, count: 8))
            #expect(server.requests == 1)
            _ = try await web.evaluateJavaScript("document.querySelectorAll('.history-row')[1].click()")
            try await waitFor { view.index == 1 }
            await view.drawing?.value
            window.appearance = NSAppearance(named: .darkAqua)
            var colors: [String] = []
            try await waitFor {
                let result = try await web.evaluateJavaScript("""
                    [getComputedStyle(document.body).backgroundColor,
                     getComputedStyle(document.querySelector('[aria-current=true]')).backgroundColor,
                     getComputedStyle(document.querySelector('.ref.tag')).borderTopColor]
                    """)
                colors = result as? [String] ?? []
                return colors.first == "rgb(30, 30, 30)"
            }
            #expect(colors == ["rgb(30, 30, 30)", "rgb(63, 123, 55)", "rgb(112, 112, 112)"])
        }
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitRangeTests {
    @Test func treeSearchWrapsInBothDirectionsAndRestoresOnEscape() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for name in ["a.txt", "b.md", "c.txt", "d.txt"] {
                try Data(name.utf8).write(to: root.appending(component: name))
            }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            #expect(view.state.selectedPath == "a.txt")
            try sendEditorKeys("/TXT", in: window)
            #expect(view.state.selectedPath == "c.txt")
            try sendEditorKeys("\rn", in: window)
            #expect(view.state.selectedPath == "d.txt")
            try sendEditorKeys("n", in: window)
            #expect(view.state.selectedPath == "a.txt")
            try sendEditorKeys("N", in: window)
            #expect(view.state.selectedPath == "d.txt")
            try sendEditorKeys("?txt\rn", in: window)
            #expect(view.state.selectedPath == "a.txt")
            try sendEditorKeys("N", in: window)
            #expect(view.state.selectedPath == "c.txt")
            try sendEditorKeys("/md", in: window)
            #expect(view.state.selectedPath == "b.md")
            try send("\u{1b}", code: 53, to: window)
            #expect(view.state.selectedPath == "c.txt" && window.firstResponder === view)
            try sendEditorKeys("n", in: window)
            #expect(view.state.selectedPath == "a.txt")
            try sendEditorKeys("/missing\r", in: window)
            #expect(view.state.selectedPath == "a.txt" && view.state.filterHits == nil)
            #expect(try status(browser.activePane) == "一致するファイルがありません")
            await view.diffLoading?.value
            #expect(try await view.diff.evaluateJavaScript("document.querySelector('.file.on').title") as? String == "a.txt")
        }
    }

    @Test func treeSearchHighlightsVisiblePathFragmentsAndRepeatsAfterEscape() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let dir = root.appending(path: "📁/View")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in ["ViewView.swift", "Other.swift"] {
                try Data(name.utf8).write(to: dir.appending(component: name))
            }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            @MainActor func marks() async throws -> [String] {
                let script = "[...document.querySelectorAll('.tree mark')].map(m => m.textContent)"
                return try await view.diff.evaluateJavaScript(script) as? [String] ?? []
            }
            try sendEditorKeys("/view", in: window)
            try await waitFor { try await marks() == ["View", "View", "View"] }
            try sendEditorKeys("/vi\r", in: window)
            try await waitFor { try await marks() == ["View", "Vi"] }
            #expect(view.state.selectedPath == "📁/View/ViewView.swift")
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await marks().isEmpty }
            try sendEditorKeys("n", in: window)
            try await waitFor { try await marks() == ["View", "Vi"] }
            let background = "getComputedStyle(document.querySelector('.file.on mark')).backgroundColor"
            for (theme, color) in [("light", "rgb(191, 229, 239)"), ("dark", "rgb(35, 71, 86)")] {
                _ = try await view.diff.evaluateJavaScript("document.documentElement.style.colorScheme = '\(theme)'")
                let folder = "getComputedStyle(document.querySelector('.dir mark')).backgroundColor"
                #expect(try await view.diff.evaluateJavaScript(folder) as? String == color)
                #expect(try await view.diff.evaluateJavaScript(background) as? String == "rgb(197, 255, 255)")
            }
            view.highlightCopy(scale: 5)
            try await waitFor { try await view.diff.evaluateJavaScript(background) as? String == "rgba(0, 0, 0, 0)" }
            try await waitFor { try await view.diff.evaluateJavaScript(background) as? String == "rgb(197, 255, 255)" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('details').open = false")
            try await waitFor { try await marks().isEmpty }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('details').open = true")
            try await waitFor { try await marks() == ["View", "Vi"] }
            try sendEditorKeys("?other", in: window)
            try await waitFor { try await marks() == ["Other"] }
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await marks().isEmpty }
        }
    }

    @Test func treeSearchWaitsForFilesAndKeepsItsOriginAcrossRefresh() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for name in ["a.txt", "ba.txt", "bab.txt", "z.md"] {
                try Data(name.utf8).write(to: root.appending(component: name))
            }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try sendEditorKeys("/b", in: window)
            #expect(view.state.selectedPath == "ba.txt")
            try Data().write(to: root.appending(component: "0.txt"))
            view.reload(automatically: true)
            await view.loading?.value
            await view.diffLoading?.value
            try sendEditorKeys("a", in: window)
            #expect(view.state.selectedPath == "ba.txt")
            try send("\u{1b}", code: 53, to: window)
            #expect(view.state.selectedPath == "a.txt")

            try sendEditorKeys("JK/md\r", in: window)
            window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
            #expect(try status(browser.activePane) != "一致するファイルがありません")
            try await waitFor { view.state.selectedPath == "z.md" }
            try sendEditorKeys("JKn", in: window)
            try await waitFor { view.state.selectedPath == "z.md" }
            await view.diffLoading?.value
            #expect(try await view.diff.evaluateJavaScript("document.querySelector('.file.on mark')?.textContent") as? String == "md")
            try sendEditorKeys("JK/bab", in: window)
            try await waitFor { view.state.selectedPath == "bab.txt" }
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { view.state.selectedPath == "0.txt" }
            await view.diffLoading?.value
            #expect(try await view.diff.evaluateJavaScript("document.querySelector('.file.on').title") as? String == "0.txt")
        }
    }

    @Test func keymapFitsAndReflowsInAllViews() async throws {
        try await withBrowser { _, window in
            let host = try #require(window as? BrowserWindow)
            for context in [KeymapView.Context.explorer, .git, .editor] {
                host.appearance = NSAppearance(named: context == .git ? .darkAqua : .aqua)
                window.setContentSize(NSSize(width: 850, height: 700))
                host.showKeymap(context)
                let map = try #require(host.keymap)
                let rows = try #require(map.scroll.documentView)
                let groups = rows.subviews
                let keys = groups.flatMap(\.subviews).compactMap { ($0 as? NSTextField)?.stringValue }
                #expect(keys.contains("⌘1〜⌘8") && keys.contains("⌘9"))
                try #require(groups.count == (context == .editor ? 7 : context == .git ? 6 : 5))
                let second = groups[context == .explorer ? 2 : 3]
                let lastColumn = groups.suffix(context == .editor ? 2 : 1)
                let last = try #require(lastColumn.first)
                map.scroll.scrollerStyle = .legacy
                map.needsLayout = true
                for width in [850, 1120, 850, 420, 1120] {
                    window.setContentSize(NSSize(width: width, height: 700))
                    window.contentView?.layoutSubtreeIfNeeded()
                    map.layoutSubtreeIfNeeded()
                    let columns = Set(groups.map { $0.frame.minX })
                    let header = map.panel.subviews.compactMap { $0 as? NSTextField }
                    #expect(header[0].frame.maxX < header[1].frame.minX)
                    #expect(map.panel.frame.minX > 0 && map.panel.frame.minY > 0)
                    #expect(abs(map.panel.frame.midX - map.bounds.midX) <= 1)
                    #expect(rows.frame.width == map.scroll.contentSize.width)
                    for (index, group) in groups.enumerated() {
                        for label in group.subviews.compactMap({ $0 as? NSTextField }) where label.stringValue == "or" {
                            #expect(label.frame.width >= (label.cell?.cellSize.width ?? 0))
                        }
                        #expect(group.frame.maxX <= map.scroll.contentSize.width)
                        #expect(group.frame.maxY <= rows.frame.height)
                        #expect(!groups.prefix(index).contains { $0.frame.intersects(group.frame) })
                    }
                    if width == 1120 {
                        #expect(groups[0].frame.maxX < second.frame.minX)
                        #expect(second.frame.maxX < last.frame.minX)
                        #expect(groups[0].frame.minY == last.frame.minY)
                        #expect(rows.frame.height <= map.scroll.contentSize.height)
                        #expect(map.scroll.contentView.bounds.minY == 0)
                    } else if width == 850 {
                        #expect(groups[0].frame.minX == last.frame.minX)
                        #expect(groups[0].frame.maxX < second.frame.minX)
                        #expect(groups.dropLast(lastColumn.count).allSatisfy { last.frame.minY > $0.frame.maxY })
                    } else {
                        #expect(columns.count == 1)
                        map.handle(KeyStroke("j"))
                        #expect(map.scroll.contentView.bounds.minY > 0)
                    }
                }
                host.dismissKeymap()
            }
        }
    }

    // 優先言語に日本語が無いMacでは漢字が中国語のフォントになり、説明文の幅が広がる。
    // どちらのフォントでも、既定の幅1120より12 pt狭いウィンドウで3列に収まることを確かめる。
    @Test(arguments: ["ja", "zh-Hans"])
    func keymapFitsThreeColumnsWithEitherKanjiFont(language: String) async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { _, window in
            let host = try #require(window as? BrowserWindow)
            let font = try #require(CTFontCreateUIFontForLanguage(.system, 12, language as CFString)) as NSFont
            window.setContentSize(NSSize(width: 1120 - 12, height: 700))
            for context in [KeymapView.Context.explorer, .git, .editor] {
                host.showKeymap(context)
                let map = try #require(host.keymap)
                map.scroll.scrollerStyle = .legacy
                let groups = try #require(map.scroll.documentView?.subviews)
                for group in groups {
                    let labels = group.subviews.compactMap { $0 as? NSTextField }
                    for label in labels where label.font == .systemFont(ofSize: 12) {
                        label.font = font
                        label.sizeToFit()
                    }
                    group.frame.size.width = try #require(labels.map(\.frame.maxX).max())
                }
                map.needsLayout = true
                window.contentView?.layoutSubtreeIfNeeded()
                map.layoutSubtreeIfNeeded()
                let name = Comment(rawValue: "\(context.rawValue) \(groups.map(\.frame))")
                #expect(Set(groups.map(\.frame.minX)).count == 3, name)
                #expect(groups.last.map { $0.frame.maxX <= map.scroll.contentSize.width } == true, name)
                #expect(map.panel.frame.minX >= 12, name)
                #expect(!map.scroll.hasVerticalScroller, name)
                host.dismissKeymap()
            }
        }
    }

    @Test(arguments: [false, true])
    func keymapCloseRepeatDoesNotStartSearch(inGitView: Bool) async throws {
        try await withBrowser { browser, window in
            let host = try #require(window as? BrowserWindow)
            if inGitView {
                _ = try repository(browser.activePane)
                _ = try await openGraph(browser, window)
            }
            let responder = window.firstResponder
            try sendEditorKeys("g?", in: window)
            try #require(host.keymap != nil)
            try sendEditorKeys("?", in: window)
            window.sendEvent(try editorKeyEvent("/", .shift, "?", isARepeat: true, in: window))
            #expect(host.keymap == nil && window.firstResponder === responder)
            #expect(browser.activePane.inputMode == .navigation)
        }
    }

    @Test func keymapFollowsTheViewAndConsumesNavigation() async throws {
        try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
            let host = try #require(window as? BrowserWindow)
            _ = try repository(browser.activePane)
            try sendEditorKeys("g?", in: window)
            let explorer = try #require(host.keymap)
            #expect(explorer.panel.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.contains("エクスプローラーのキーマップ"))
            for key in ["l", "r"] {
                let event = try editorKeyEvent(key, .command, key, in: window)
                #expect(window.performKeyEquivalent(with: event))
                #expect(browser.activePane.inputMode == .navigation)
                #expect(window.firstResponder === browser.activePane.table)
                #expect(browser.activePane.statusMessage.isEmpty)
            }
            window.setContentSize(NSSize(width: 800, height: 350))
            window.contentView?.layoutSubtreeIfNeeded()
            let clip = explorer.scroll.contentView
            try send("\u{f701}", code: 125, modifiers: [.function, .numericPad], to: window)
            #expect(clip.bounds.minY > 0 && clip.bounds.minY < clip.bounds.height)
            try send("\u{f700}", code: 126, modifiers: [.function, .numericPad], to: window)
            #expect(clip.bounds.minY == 0)
            try send("\u{f72d}", code: 121, modifiers: .function, to: window)
            #expect(clip.bounds.minY == clip.bounds.height)
            try send("\u{f72c}", code: 116, modifiers: .function, to: window)
            #expect(clip.bounds.minY == 0)
            try sendEditorKeys("jdd", in: window)
            #expect(explorer.scroll.contentView.bounds.minY > 0)
            #expect(browser.activePane.table.selectedRow == 0)
            try send("\u{1b}", code: 53, to: window)
            #expect(host.keymap == nil)
            let view = try await openGraph(browser, window)
            try sendEditorKeys("g?", in: window)
            let git = try #require(host.keymap)
            #expect(git.panel.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.contains("Gitビューのキーマップ"))
            try sendEditorKeys("JFq", in: window)
            #expect(host.keymap == nil && browser.activePane.gitView === view)
            #expect(view.index == 0 && window.firstResponder === view)
            try sendEditorKeys("g?", in: window)
            let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 4, y: 100),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(click)
            #expect(host.keymap == nil && window.firstResponder === view)
        }
    }

    @Test func shiftFFiltersTheGraphAndEnterSelectsTheFirstHit() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for subject in ["fix: a", "feat: b", "fix: c"] {
                try git(root, "commit", "--allow-empty", "-qm", subject)
            }
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            @MainActor func shown() async throws -> [String] {
                let result = try await view.web.evaluateJavaScript("""
                    [...document.querySelectorAll('.history-row:not(.worktree)')]
                        .filter(row => row.style.display !== 'none').map(row => row.querySelector('.subject').textContent)
                    """)
                return result as? [String] ?? []
            }
            @MainActor func text(_ selector: String) async throws -> String? {
                try await view.web.evaluateJavaScript("document.querySelector('\(selector)')?.textContent ?? null") as? String
            }
            try #require(try await shown().count == 5 && view.index == 0)
            let field = { window.firstResponder as? NSTextView }

            // 打つたびに当たらない行を隠し、当たった行の丸だけを残す。件数は右に出す。選んだ行と差分はそのまま。
            try sendEditorKeys("Ffix", in: window)
            #expect(field()?.isFieldEditor == true && field()?.string == "fix")
            try await waitFor { try await shown() == ["fix: c", "fix: a"] }
            let lines = try await view.web.evaluateJavaScript(
                "[...document.querySelectorAll('.history-row')].filter(row => row.style.display !== 'none').map(row => row.querySelectorAll('.lanes path').length)")
            #expect(lines as? [Int] == [0, 0])
            #expect(try position(pane) == "一致 2件")
            #expect(view.state.selection == view.graph?.head.map(GitViewSelection.commit))
            // 当たりが0件なら、空いた履歴に言う。
            try sendEditorKeys("x", in: window)
            try await waitFor { try await text(".filter-none") == "一致なし" }
            try send("\u{7f}", code: 51, to: window)
            try await waitFor { try await shown().count == 2 }

            // Enterで当たった先頭の行を選び、欄を閉じてグラフへ戻る。語は残す。
            try sendEditorKeys(" a\r", in: window)
            try await waitFor { try await shown() == ["fix: a"] }
            let hit = try #require(view.graph?.commits.first { $0.subject == "fix: a" }?.hash)
            #expect(view.state.selection == .commit(hit))
            #expect(window.firstResponder === view && view.state.filterQuery == "fix a")
            // J・K は見えている行だけを巡る。
            try sendEditorKeys("K", in: window)
            #expect(view.index == 2)

            // もう一度 F で語を全選択した欄を開く。Escは語を消し、もう一度のEscで欄を閉じる。
            try sendEditorKeys("F", in: window)
            #expect(field()?.string == "fix a" && field()?.selectedRange() == NSRange(location: 0, length: 5))
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await shown().count == 5 }
            #expect(field()?.string == "" && view.state.filterHits == nil)
            #expect(try position(pane) == "3 / 5")
            try send("\u{1b}", code: 53, to: window)
            #expect(window.firstResponder === view)

            // hashの形の語は、そのコミットを開いて語を消す。読み込んだコミットに無ければ知らせる。
            let first = try #require(view.graph?.commits.last?.hash)
            try sendEditorKeys("F" + first.prefix(7) + "\r", in: window)
            try await waitFor { view.state.selection == .commit(first) }
            #expect(view.state.filterQuery == "" && window.firstResponder === view)
            try await waitFor { try await shown().count == 5 }
            try sendEditorKeys("F0000000\r", in: window)
            #expect(try status(pane) == "読み込んだコミットに 0000000 はありません")
            try await waitFor { try await text(".filter-none") == "一致なし" }
            // 断りは語を替えると消す。
            try sendEditorKeys("0", in: window)
            #expect(try status(pane) != "読み込んだコミットに 0000000 はありません")
            try send("\u{7f}", code: 51, to: window)
            #expect(view.state.filterQuery == "0000000")
            // フォーカスが移ったら欄だけを閉じ、語は残す。自動更新でも残す。
            window.makeFirstResponder(view)
            try await waitFor { field() == nil }
            view.reload(automatically: true)
            await view.loading?.value
            #expect(view.state.filterQuery == "0000000" && view.state.filterHits == [])
        }
    }

    @Test func refsFieldFollowsTheTabsAndReleasesFocusWhenNarrow() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            _ = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            try await waitFor {
                try await view.web.evaluateJavaScript("document.getElementById('ref-panel').getBoundingClientRect().top") as? Double == 60
            }
            #expect(view.web.frame.maxY - view.refsField.frame.maxY >= 30)
            #expect(view.web.frame.maxY - view.refsField.frame.minY <= 60)
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("main", in: window)
            window.setContentSize(NSSize(width: 1000, height: 700))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.refsField.isHidden && window.firstResponder === view)
            try sendEditorKeys("Ffix\r", in: window)
            #expect(view.state.filterQuery == "fix" && view.refsQuery == "main")
            window.setContentSize(NSSize(width: 1120, height: 700))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(!view.refsField.isHidden && view.refsField.stringValue == "main")
        }
    }

    @Test func refsListSelectsCommitsAndFiltersByName() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "branch", "done", "HEAD~1")
            try git(root, "switch", "-qc", "work")
            try git(root, "commit", "--allow-empty", "-qm", "作業")
            try git(root, "switch", "-q", "main")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try #require(view.refsAvailable && !view.refsField.isHidden)
            let center = view.convert(NSPoint(x: view.refsField.frame.midX, y: view.refsField.frame.midY), to: view.superview)
            #expect(view.hitTest(center) === view.refsField)
            @MainActor func rows() async throws -> [String] {
                let result = try await view.web.evaluateJavaScript("""
                    [...document.querySelectorAll('#history-refs :is(.fold, h3, .ref-choice strong, p)')].map(e => e.textContent.trim())
                    """)
                return result as? [String] ?? []
            }
            @MainActor func current() async throws -> [String] {
                let result = try await view.web.evaluateJavaScript(
                    "[...document.querySelectorAll('#history-refs .ref-choice[aria-current=true] strong')].map(e => e.textContent)")
                return result as? [String] ?? []
            }
            // 今のブランチ、ほかの順に並べ、既定ブランチから辿れるブランチは畳む。選んだ行のコミットを指す行を示す。
            try await waitFor { try await rows() == ["main", "work", "› 取り込み済み 1"] }
            try await waitFor { try await current() == ["main"] }
            let work = try #require(view.graph?.refs.first { $0.ref == "refs/heads/work" }?.hash)
            let first = try #require(view.graph?.commits.last?.hash)

            // 行のクリックでそのコミットを選ぶ。
            _ = try await view.web.evaluateJavaScript(
                "[...document.querySelectorAll('#history-refs .ref-choice')].find(e => e.textContent.includes('work')).click()")
            try await waitFor { view.state.selection == .commit(work) }
            try await waitFor { try await current() == ["work"] }

            // b で隠し、もう一度で出す。隠してもタブの選択は保つ。
            _ = try await view.web.evaluateJavaScript("document.querySelector('[data-tab=タグ]').click()")
            try await waitFor { try await rows() == ["v1"] }
            try sendEditorKeys("b", in: window)
            #expect(view.refsField.isHidden)
            try await waitFor {
                try await view.web.evaluateJavaScript("getComputedStyle(document.querySelector('#history-refs')).display") as? String == "none"
            }
            try sendEditorKeys("b", in: window)
            try await waitFor {
                try await view.web.evaluateJavaScript("getComputedStyle(document.querySelector('#history-refs')).display") as? String != "none"
            }
            #expect(!view.refsField.isHidden)
            #expect(try await rows() == ["v1"])
            _ = try await view.web.evaluateJavaScript("document.querySelector('[data-tab=ブランチ]').click()")
            try await waitFor { try await rows().count == 3 }

            // Enterの答えを待つ間に欄を閉じたら、届いた答えでは選ばない。
            try await view.web.runScript("""
                const first = globalThis.originalFirst = gitGraph.firstRef;
                gitGraph.firstRef = async (...args) => {
                  await new Promise(resolve => { globalThis.releaseFirst = resolve; });
                  return first(...args);
                };
                """, arguments: [:])
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("main\r", in: window)
            try await waitFor {
                try await view.web.callAsyncJavaScript("return !!globalThis.releaseFirst", arguments: [:],
                                                       in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            window.makeFirstResponder(view)
            try await waitFor { !(window.firstResponder is NSTextView) }
            try await view.web.runScript("releaseFirst(); delete globalThis.releaseFirst", arguments: [:])
            try await Task.sleep(for: .milliseconds(200))
            #expect(view.state.selection == .commit(work))
            // 欄を開いたまま、答えを待つ間にクリックで選んだ行も、届いた答えでは選び直さない。
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("\r", in: window)
            try await waitFor {
                try await view.web.callAsyncJavaScript("return !!globalThis.releaseFirst", arguments: [:],
                                                       in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            _ = try await view.web.evaluateJavaScript("document.querySelectorAll('.history-row')[2].click()")
            try await waitFor { view.index == 2 }
            try await view.web.runScript("releaseFirst(); gitGraph.firstRef = originalFirst", arguments: [:])
            try await Task.sleep(for: .milliseconds(200))
            #expect(view.index == 2 && window.firstResponder is NSTextView)
            try send("\u{1b}", code: 53, to: window)
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await rows().count == 3 }

            // タブ直下の常設欄で名前を絞り込む。畳んだ行も当たれば出し、タブに件数を出す。Enterで先頭の行を選んで欄を閉じる。
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("DON", in: window)
            #expect((window.firstResponder as? NSTextView)?.string == "DON")
            try await waitFor { try await rows() == ["取り込み済み 1", "done"] }
            let tabs = try await view.web.evaluateJavaScript("[...document.querySelectorAll('[role=tab]')].map(e => e.textContent)")
            #expect(tabs as? [String] == ["ブランチ1", "タグ0"])
            try sendEditorKeys("\r", in: window)
            try await waitFor { view.state.selection == .commit(first) }
            try await waitFor { window.firstResponder === view }
            #expect(view.refsQuery == "DON")

            // 当たりが無ければEnterで断り、欄を開いたままにする。Escは語を消し、もう一度で閉じる。
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("x\r", in: window)
            try await waitFor { (try? status(pane)) == "当たるブランチ・タグがありません" }
            #expect(window.firstResponder is NSTextView)
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await rows() == ["main", "work", "› 取り込み済み 1"] }
            try send("\u{1b}", code: 53, to: window)
            #expect(window.firstResponder === view && view.refsQuery == "")
        }
    }

    @Test func labelsDotsAndRefsListPinWhatToKeepAndEscReleasesIt() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "switch", "-qc", "work", "HEAD~1")
            try git(root, "commit", "--allow-empty", "-qm", "作業")
            try git(root, "switch", "-q", "main")
            let view = try await openGraph(browser, window)
            let main = try #require(view.graph?.head)
            let work = try #require(view.graph?.refs.first { $0.ref == "refs/heads/work" }?.hash)
            let first = try #require(view.graph?.commits.last?.hash)
            @MainActor func faded() async throws -> [String] {
                let result = try await view.web.evaluateJavaScript(
                    "[...document.querySelectorAll('.history-row[data-hash][data-faded]')].map(row => row.dataset.hash)")
                return result as? [String] ?? []
            }
            @MainActor func pins() async throws -> Int {
                try await view.web.evaluateJavaScript("document.querySelectorAll('.pin-mark').length") as? Int ?? -1
            }
            @MainActor func unfaded(pins count: Int) async throws -> Bool {
                let rows = try await faded()
                let shown = try await pins()
                return rows.isEmpty && shown == count
            }
            @MainActor func click(_ selector: String, shift: Bool = false) async throws {
                _ = try await view.web.evaluateJavaScript("""
                    document.querySelector(`\(selector)`)
                        .dispatchEvent(new MouseEvent('click', { bubbles: true, shiftKey: \(shift) }))
                    """)
            }
            try #require(try await faded().isEmpty)

            // ラベルの押下でそのコミットを選び、そのブランチだけのコミットを濃く残す。既定ブランチの履歴は薄くする。
            // ラベルと一覧にピンを出す。
            try await click(".history-row [data-focus-ref='refs/heads/work']")
            try await waitFor { view.state.selection == .commit(work) && view.state.pin == .branch("refs/heads/work") }
            try await waitFor { try await Set(faded()) == [main, first] }
            #expect(try await pins() == 2)
            let dim = try await view.web.evaluateJavaScript(
                "document.querySelector(`.history-row[data-hash='\(main)'] circle:not(.hit)`).classList.contains('dim')")
            #expect(dim as? Bool == true)
            // もう一度押すと外す。選んだ行はそのまま。
            try await click(".history-row [data-focus-ref='refs/heads/work']")
            try await waitFor { view.state.pin == nil }
            try await waitFor { try await unfaded(pins: 0) }
            #expect(view.state.selection == .commit(work))

            // 丸の押下はそのコミットを固定し、そこから上へ辿れる行を残す。最初のコミットからは全部の行を辿れる。
            try await click(".history-row[data-hash='\(first)'] .hit")
            try await waitFor { view.state.pin == .commit(first) && view.state.selection == .commit(first) }
            try await waitFor { try await unfaded(pins: 1) }
            // Shift+クリックは範囲の選択だけで、固定を替えない。Escは範囲の起点を先に外し、次のEscで固定を外す。
            try await click(".history-row[data-hash='\(main)'] .hit", shift: true)
            try await waitFor { view.state.rangeAnchor == first }
            #expect(view.state.pin == .commit(first))
            try send("\u{1b}", code: 53, to: window)
            #expect(view.state.rangeAnchor == nil && view.state.pin == .commit(first))
            try send("\u{1b}", code: 53, to: window)
            #expect(view.state.pin == nil)
            try await waitFor { try await pins() == 0 }

            // 一覧の行と絞り込み欄のEnterも、そのブランチを固定する。
            _ = try await view.web.evaluateJavaScript(
                "[...document.querySelectorAll('#history-refs .ref-choice')].find(e => e.textContent.includes('work')).click()")
            try await waitFor { view.state.pin == .branch("refs/heads/work") }
            try await waitFor {
                try await view.web.evaluateJavaScript("document.querySelector('#history-refs .ref-choice.pinned strong')?.textContent")
                    as? String == "work"
            }
            // 一覧のShift+クリックも範囲の端を動かすだけで、固定を替えない。
            _ = try await view.web.evaluateJavaScript("""
                [...document.querySelectorAll('#history-refs .ref-choice')].find(e => e.textContent.includes('main'))
                    .dispatchEvent(new MouseEvent('click', { bubbles: true, shiftKey: true }))
                """)
            try await waitFor { view.state.rangeAnchor == work && view.state.current == .commit(main) }
            #expect(view.state.pin == .branch("refs/heads/work"))
            try send("\u{1b}", code: 53, to: window)
            #expect(view.state.rangeAnchor == nil && view.state.pin == .branch("refs/heads/work"))

            // Enterの答えを待つ間に一覧のタブを替えたら、届いた答えでは選ばず、固定も替えない。
            // 空欄なので、答えを捨てなければタグの v1 を選んで固定する。
            try await view.web.runScript("""
                const first = globalThis.originalFirst = gitGraph.firstRef;
                gitGraph.firstRef = async (...args) => {
                  await new Promise(resolve => { globalThis.releaseFirst = resolve; });
                  return first(...args);
                };
                """, arguments: [:])
            let selected = view.state.selection
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("\r", in: window)
            try await waitFor {
                try await view.web.callAsyncJavaScript("return !!globalThis.releaseFirst", arguments: [:],
                                                       in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            _ = try await view.web.evaluateJavaScript("document.querySelector('[data-tab=タグ]').click()")
            try await Task.sleep(for: .milliseconds(100))
            try await view.web.runScript("releaseFirst(); gitGraph.firstRef = originalFirst", arguments: [:])
            try await Task.sleep(for: .milliseconds(200))
            #expect(view.state.selection == selected && view.state.pin == .branch("refs/heads/work"))
            #expect(window.firstResponder is NSTextView)
            // 空欄のEscは欄を閉じる。
            try send("\u{1b}", code: 53, to: window)
            #expect(window.firstResponder === view && view.state.pin == .branch("refs/heads/work"))
            _ = try await view.web.evaluateJavaScript("document.querySelector('[data-tab=ブランチ]').click()")

            // 既定ブランチは、ほかの幹を除いた自分の履歴を残す。
            try #require(window.makeFirstResponder(view.refsField))
            try sendEditorKeys("main\r", in: window)
            try await waitFor { view.state.pin == .branch("refs/heads/main") && window.firstResponder === view }
            try await waitFor { try await faded() == [work] }

            // 読み直しでは固定を保ち、固定したブランチが消えたら外す。
            try git(root, "branch", "-qD", "work")
            view.reload()
            await view.loading?.value
            #expect(view.state.pin == .branch("refs/heads/main"))
            try await waitFor { try await unfaded(pins: 2) }
            try git(root, "switch", "-q", "--detach")
            try git(root, "branch", "-qD", "main")
            // 固定を外した読み込みは番号を進め、前の番号の固定つきの知らせをページに捨てさせる。
            let sequence = view.viewSequence
            view.reload()
            await view.loading?.value
            #expect(view.state.pin == nil && view.viewSequence > sequence)
            try await waitFor { try await unfaded(pins: 0) }
        }
    }

    @Test func vAndShiftClickSelectARangeAndShowItsRowsAndFiles() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for name in ["a", "b"] {
                try Data(name.utf8).write(to: root.appending(path: name))
                try git(root, "add", name)
                try git(root, "commit", "-qm", name)
            }
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try #require(view.index == 0)
            @MainActor func marks() async throws -> [Int] {
                let result = try await view.web.evaluateJavaScript("""
                    [...document.querySelectorAll('.history-row')].map((row, i) =>
                        row.classList.contains('range-base') ? -i - 1 : row.classList.contains('range-row') ? i : null)
                        .filter(i => i !== null)
                    """)
                return result as? [Int] ?? []
            }
            @MainActor func settle() async {
                await view.drawing?.value
                await view.diffLoading?.value
            }
            // v で起点を置き、J で端を動かす。最初のコミットの手前までは祖先なので、端の変更も含める。
            try sendEditorKeys("vJJ", in: window)
            await settle()
            #expect(try await marks() == [0, 1, 2])
            #expect(try status(pane) == "範囲選択　3件のコミット")
            #expect(view.state.files.map(\.path) == ["a", "b"])
            let tip = try await view.web.evaluateJavaScript("document.querySelectorAll('.history-row')[0].title")
            #expect((tip as? String)?.hasPrefix("終点\n") == true)
            // Shift+クリックは同じ起点のまま端を動かす。ルートまで広げると空のツリーから比べる。
            _ = try await view.web.evaluateJavaScript("""
                document.querySelectorAll('.history-row')[3]
                    .dispatchEvent(new MouseEvent('click', { bubbles: true, shiftKey: true }))
                """)
            try await waitFor { view.index == 3 }
            await settle()
            #expect(try await marks() == [0, 1, 2, 3])
            // 最初のコミットで足した一覧のファイルも含める。
            let paths = Set(view.state.files.map(\.path))
            #expect(paths.isSuperset(of: ["a", "b"]) && paths.count > 2)
            // Esc で起点を外し、動かした端の1件の選択に戻る。印とツールチップの字も外す。
            try send("\u{1b}", code: 53, to: window)
            await settle()
            let first = try #require(view.graph?.commits.last?.hash)
            #expect(view.state.selection == .commit(first))
            #expect(try await marks().isEmpty)
            let restored = try await view.web.evaluateJavaScript("document.querySelectorAll('.history-row')[0].title")
            #expect((restored as? String)?.hasPrefix("終点") == false)
            #expect(try status(pane) == "main")
        }
    }
}

// 計測対象のコミット以外から到達する履歴や、元の作業ツリーの変更を混ぜない。
@MainActor
private func isolatedHistory(_ browser: BrowserWindowController, _ window: NSWindow,
                             objects: String, head: String) async throws -> GitView {
    let pane = browser.activePane
    let root = URL(filePath: pane.directoryPath).appending(component: "tsuzura", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try git(root, "init", "-q", "-b", "main")
    try Data((objects + "\n").utf8).write(to: root.appending(path: ".git/objects/info/alternates"))
    try git(root, "checkout", "-q", "-B", "main", head)
    try #require(!window.isVisible)
    pane.open(path: root.path)
    try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
    return try await openGraph(browser, window)
}

/// TSUZURA_GRAPH_FACES に設定ファイルを渡すと、その `[[git.authors]]` の作者の画像を出した状態で測る・撮る。
@MainActor private func configureBenchmarkFaces(_ environment: [String: String]) throws {
    guard let faces = environment["TSUZURA_GRAPH_FACES"] else { return }
    let config = try TsuzuraConfig.load(from: URL(filePath: faces), home: FileManager.default.homeDirectoryForCurrentUser)
    try #require(config.errors.isEmpty && !config.gitAuthors.isEmpty)
    GitAuthorImages.shared.launch(with: GitAuthorFaces(config.gitAuthors))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_GRAPH_BENCHMARK"] != nil))
@MainActor func gitGraphHoldJ() async throws {
    let environment = ProcessInfo.processInfo.environment
    let objects = try #require(environment["TSUZURA_GRAPH_BENCHMARK"])
    let head = try #require(environment["TSUZURA_GRAPH_HEAD"])
    try configureBenchmarkFaces(environment)
    defer { GitAuthorImages.shared.configure(GitAuthorFaces()) }
    try await withBrowser { browser, window in
        let view = try await isolatedHistory(browser, window, objects: objects, head: head)
        try #require(!window.isVisible && view.state.rows.count == 2_000 && view.index == 0)
        // 非表示の計測中だけWebKitの休止を避ける。キーの送信は描画完了を待たずに行う。
        _ = try await view.web.takeSnapshot(configuration: nil)
        let layout = try #require(ASCIIKeyboardLayout())
        let key = try #require(layout.keyCode(for: "j"))
        let root = view.reader.root
        // TSUZURA_GRAPH_MARKDOWN を付けると、未コミット変更にMarkdownの描画差分を表示した状態で J を長押しする。
        // 1回の実行で5件目以降の計測は、差分の種類によらず遅く出る(実測)。描画差分は別の実行で測る。
        let markdownOnly = environment["TSUZURA_GRAPH_MARKDOWN"] != nil
        let cases = markdownOnly ? [(500, true), (5000, true)] : [(0, false), (500, false), (5000, false), (100, false)]
        for (lines, markdown) in cases {
            let files = lines == 100
            let sample = root.appending(component: markdown ? "benchmark.md" : "benchmark.ts")
            if lines > 0 {
                let source = (0..<(files ? 1 : lines)).map {
                    markdown ? "- 項目 \($0) の **説明** と `code`\n" : "const value\($0) = \($0);\n"
                }.joined()
                // ツリーの先頭を benchmark.md にして、未コミット変更を選んだときに描画差分を開く。
                if markdown { try? FileManager.default.removeItem(at: root.appending(component: "benchmark.ts")) }
                if !markdown { try? FileManager.default.removeItem(at: root.appending(component: "benchmark.md")) }
                if markdown {
                    // 描く要素の数の上限があるので、5,000行を追加した本文は描かない。5,000行の本文をコミットし、
                    // 100行ごとに1行を書き換えた未コミット変更を、変わらない区間を畳んだ描画差分で開く。
                    try Data(source.utf8).write(to: sample)
                    try git(root, "add", "benchmark.md")
                    try git(root, "commit", "-qm", "benchmark \(lines)")
                    let edited = (0..<lines).map {
                        "- 項目 \($0) の **説明** と `code`\($0.isMultiple(of: 100) ? " を直す" : "")\n"
                    }.joined()
                    try Data(edited.utf8).write(to: sample)
                } else {
                    try Data(source.utf8).write(to: sample)
                }
                if files {
                    for i in 1..<100 {
                        try Data(source.utf8).write(to: root.appending(component: "benchmark\(i).ts"))
                    }
                }
                // グラフを先頭に戻し、未コミット変更を選んでから長押しを始める。
                view.reload()
                await view.loading?.value
                view.move(by: -(try #require(view.index)))
                await view.drawing?.value
                await view.diffLoading?.value
                try #require(view.state.selection == .uncommitted && view.graph?.commits.count == 2_000)
                if markdown, let index = view.state.files.firstIndex(where: { $0.path == "benchmark.md" }),
                   view.state.fileIndex != index {
                    // 前の計測で選んだファイルが残るので、描画差分を開くファイルを選び直す。
                    _ = try await view.diff.evaluateJavaScript("document.querySelector('[data-index=\"\(index)\"]').click()")
                    try await waitFor { view.state.fileIndex == index }
                    await view.diffLoading?.value
                }
                if markdown {
                    // 書き換えた行に印があり、変わらない区間を畳んだ描画差分を描いている。
                    let drawn = try await view.diff.evaluateJavaScript(
                        "[document.querySelectorAll('.mdd-gutter.is-modified').length, document.querySelectorAll('.mdd-gap').length].join(' ')")
                    let counts = (drawn as? String ?? "").split(separator: " ").compactMap { Int($0) }
                    try #require(counts.count == 2 && counts[0] >= lines / 100 && counts[1] > 0, "\(counts)")
                } else {
                    let count = try await view.diff.evaluateJavaScript("document.querySelectorAll('tr.diff-line[data-state=diff]').length")
                    try #require(count as? Int == (files ? 1 : lines))
                }
                if files { try #require(view.state.files.count == 100) }
            } else {
                await view.diffLoading?.value
                view.diff.isHidden = true
            }
            let origin = ContinuousClock.now
            var replies: [Task<Double, Error>] = []
            for step in 0..<200 {
                if files, step > 0, step.isMultiple(of: 99) {
                    // 端で止まる打鍵を計測に入れず、次の打鍵までに先頭へ戻す。
                    try await view.fileDrawing?.value
                    view.moveSidebar(.first, repeating: true)
                    try await view.fileDrawing?.value
                }
                try await Task.sleep(until: origin + .milliseconds(30 * step), clock: .continuous)
                let sent = ContinuousClock.now
                try send(files ? "j" : "J", code: key, modifiers: files ? [] : .shift, isARepeat: true, to: window)
                let graphDraw = view.drawing
                let fileDraw = view.fileDrawing
                replies.append(Task { @MainActor in
                    if files { try await fileDraw?.value }
                    else { await graphDraw?.value }
                    let elapsed = sent.duration(to: .now).components
                    return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                })
            }
            var durations: [Double] = []
            for reply in replies { durations.append(try await reply.value) }
            durations.sort()
            if files {
                let index = try await view.diff.evaluateJavaScript("document.querySelector('.file.on').dataset.index")
                try #require(index as? String == "2" && view.state.fileIndex == 2)
            } else {
                let hash = try await view.web.evaluateJavaScript("document.querySelector('[aria-current=true]').dataset.hash")
                let expected = try #require(hash as? String)
                try #require(view.index == 200 && view.state.selection == .commit(expected))
            }
            print("GRAPH \(files ? "j files" : markdown ? "J markdown" : "J lines")=\(lines) median=\((durations[99] + durations[100]) / 2)"
                  + " p95=\(durations[189]) max=\(durations[199]) over30=\(durations.filter { $0 > 30 }.count)")
        }
    }
}

// 非表示の AppKit の描画には WebKit の別プロセスの内容が入らないため、同じ位置に重ねる。
@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_GRAPH_SHOTS"] != nil))
@MainActor func gitViewSnapshots() async throws {
    let env = ProcessInfo.processInfo.environment
    let output = URL(filePath: try #require(env["TSUZURA_GRAPH_SHOTS"]), directoryHint: .isDirectory)
    let objects = try #require(env["TSUZURA_GRAPH_OBJECTS"])
    let head = try #require(env["TSUZURA_GRAPH_HEAD"])
    let encoder = try #require(env["TSUZURA_CWEBP"])
    try configureBenchmarkFaces(env)
    defer { GitAuthorImages.shared.configure(GitAuthorFaces()) }
    for theme in ["light", "dark"] {
        try await withBrowser { browser, window in
            window.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
            window.setFrame(NSRect(x: 0, y: 0, width: 1120, height: 700), display: false)
            let view = try await isolatedHistory(browser, window, objects: objects, head: head)
            let root = view.reader.root
            let frame = try #require(window.contentView?.superview)
            // TSUZURA_GRAPH_MARKDOWN_SOURCE に README.md が今と異なるコミットを渡すと、その版との描画差分も撮る。
            // TSUZURA_GRAPH_MARKDOWN_FILE で対象のパスを変え、TSUZURA_GRAPH_MARKDOWN_TEXT にはコミットの代わりに
            // 新しい本文のファイルを渡せる。TSUZURA_GRAPH_MARKDOWN_NAME を付けると、描画差分だけをその名前で撮る。
            let markdownSource = env["TSUZURA_GRAPH_MARKDOWN_SOURCE"]
            let markdownText = env["TSUZURA_GRAPH_MARKDOWN_TEXT"]
            let markdownFile = env["TSUZURA_GRAPH_MARKDOWN_FILE"] ?? "README.md"
            let markdownName = env["TSUZURA_GRAPH_MARKDOWN_NAME"]
            let markdown = markdownSource != nil || markdownText != nil
            for kind in (markdownName == nil ? ["commit", "uncommitted"] : []) + (markdown ? ["markdown"] : []) {
                if kind == "markdown" {
                    if let markdownSource {
                        try git(root, "restore", "--source=\(markdownSource)", "--worktree", "--", markdownFile)
                    } else if let markdownText {
                        try Data(contentsOf: URL(filePath: markdownText)).write(to: root.appending(path: markdownFile))
                    }
                    view.reload()
                    await view.loading?.value
                    await view.diffLoading?.value
                    if view.state.selection != .uncommitted {
                        view.move(by: -(try #require(view.index)))
                        await view.drawing?.value
                        await view.diffLoading?.value
                    }
                    let index = try #require(view.state.files.firstIndex { $0.path == markdownFile })
                    _ = try await view.diff.evaluateJavaScript("document.querySelector('[data-index=\"\(index)\"]').click()")
                    try await waitFor { view.state.fileIndex == index }
                    await view.diffLoading?.value
                    let rendered = try await view.diff.evaluateJavaScript("document.querySelectorAll('.mdd-gutter').length")
                    try #require((rendered as? Int ?? 0) > 0)
                }
                if kind == "uncommitted" {
                    let file = try #require(view.state.file?.worktreePath)
                    try git(root, "restore", "--source=HEAD^", "--worktree", "--", file)
                    view.reload()
                    await view.loading?.value
                    view.move(by: -1)
                    await view.drawing?.value
                }
                await view.diffLoading?.value
                frame.layoutSubtreeIfNeeded()
                try #require(!window.isVisible && !view.diff.isHidden && !view.web.isHidden)
                try #require(view.state.selection == (kind == "commit" ? .commit(head) : .uncommitted))
                // 先頭のファイルがMarkdownなら描画差分を表示するので、テーマはソース差分のときだけ確かめる。
                let actual = try await view.diff.evaluateJavaScript("document.querySelector('.diff-tailwindcss-wrapper')?.dataset.theme ?? (document.querySelector('.mdd-gutter') ? 'rendered' : null)")
                try #require(actual as? String == theme || actual as? String == "rendered")
                let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                for web in [view.diff, view.web] {
                    let image = try await web.takeSnapshot(configuration: nil)
                    var rect = web.convert(web.bounds, to: frame)
                    if frame.isFlipped { rect.origin.y = frame.bounds.height - rect.maxY }
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
                    image.draw(in: rect)
                    NSGraphicsContext.restoreGraphicsState()
                }
                let source = root.appending(component: "capture.tiff")
                try #require(bitmap.tiffRepresentation).write(to: source)
                let process = Process()
                process.executableURL = URL(filePath: encoder)
                let target = output.appending(component: kind == "markdown"
                    ? "\(markdownName.map { "\($0)-tsuzura" } ?? "p2-rendered")-\(theme).webp" : "stage3-\(kind)-\(theme).webp")
                process.arguments = ["-quiet", "-q", "92", source.path, "-o", target.path]
                try process.run()
                process.waitUntilExit()
                try #require(process.terminationStatus == 0)
                try FileManager.default.removeItem(at: source)
            }
        }
    }
}
