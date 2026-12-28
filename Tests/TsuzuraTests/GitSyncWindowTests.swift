import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
struct GitSyncWindowTests {
    @Test func pushPanelSizesAndDismissal() async throws {
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let preview = GitSync.PushPreview(route: "main → origin/main",
                url: "git@github.com:tadashi-aikawa/tsuzura.git", range: "5cdc2dd → e45259c",
                commits: ["e45259c  fix: Gitビューでpre-pushフックの実行環境とエラー表示を直す",
                          "ea79c53  feat: Gitビューのfetch・pull・pushを確認なしで実行する",
                          "eaa74d7  feat: キーマップをキーの形が分かる3列のフローティングパネルにする"])
            let overlay = GitPushPanel(preview, returningTo: view)
            browser.activePane.view.addSubview(overlay)
            for size in [NSSize(width: 420, height: 140), NSSize(width: 1120, height: 600)] {
                overlay.frame = NSRect(origin: .zero, size: size)
                overlay.layoutSubtreeIfNeeded()
                #expect(overlay.panel.contains(overlay.send.frame))
                #expect(overlay.panel.contains(overlay.cancel.frame))
                #expect(overlay.scroll.frame.height > 30)
                #expect(!overlay.scroll.frame.intersects(overlay.send.frame))
                #expect(overlay.content.frame.width > 300)
                try capture(overlay, name: "confirm-\(Int(size.width))")
            }
            let confirmation = Task { await overlay.confirm { true } }
            await Task.yield()
            try await waitFor { window.firstResponder === overlay.cancel }
            overlay.send.performClick(nil)
            #expect(await confirmation.value)
            try capture(overlay, name: "sending")
            overlay.successDuration = .milliseconds(100)
            overlay.complete()
            try capture(overlay, name: "success")
            try await waitFor { overlay.superview == nil }
        }
    }

    @Test func pushPanelButtonsRespondToHover() async throws {
        let window = TabHoverWindow()
        try await withBrowser(window: window) { browser, _ in
            window.simulatedKey = true
            _ = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let overlay = GitPushPanel(GitSync.PushPreview(route: "main → origin/main",
                url: "git@github.com:tadashi-aikawa/tsuzura.git", range: "5cdc2dd → e45259c",
                commits: ["e45259c  fix: Gitビューでpre-pushフックの実行環境とエラー表示を直す"]), returningTo: view)
            let host = browser.activePane.view
            overlay.frame = host.bounds
            host.addSubview(overlay)
            overlay.layoutSubtreeIfNeeded()
            @MainActor func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                try #require(NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
            }
            @MainActor func center(_ button: NSButton) -> NSPoint {
                button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            }
            /// 文字に掛からない左端の、描かれた背景の色。
            @MainActor func background(_ view: NSView) throws -> NSColor {
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return try #require(bitmap.colorAt(x: 6, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            }
            // 描いた色はディスプレイの色空間を通るので、同じ色で塗ったビューと比べる。
            let sample = NSBox(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
            sample.boxType = .custom
            sample.borderWidth = 0
            @MainActor func expectBackground(_ button: NSButton, _ expected: NSColor,
                                             location: SourceLocation = #_sourceLocation) throws {
                let drawn = try background(button)
                sample.fillColor = expected
                overlay.addSubview(sample)
                defer { sample.removeFromSuperview() }
                let color = try background(sample)
                #expect(abs(drawn.redComponent - color.redComponent) < 0.02
                    && abs(drawn.greenComponent - color.greenComponent) < 0.02
                    && abs(drawn.blueComponent - color.blueComponent) < 0.02, sourceLocation: location)
            }
            for dark in [false, true] {
                overlay.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for (button, name, color, text) in [(overlay.send, "send", PaneStyle.cursor, NSColor.white),
                                                    (overlay.cancel, "cancel", PaneStyle.buttonHover, .labelColor)] {
                    #expect(button.trackingAreas.contains {
                        $0.owner === button && $0.options.isSuperset(of: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect])
                    })
                    try expectBackground(button, PaneStyle.button)
                    let rest = try background(button)
                    window.pointer = center(button)
                    button.mouseEntered(with: try event(.mouseEntered, at: window.pointer))
                    try expectBackground(button, color)
                    #expect(button.contentTintColor == text)
                    try capture(overlay, name: "hover-\(name)-\(dark ? "dark" : "light")")
                    let hover = try background(button)
                    // ダークモードの送信ボタンは赤の成分がほぼ同じなので、どの組でも差が出る緑で比べる。
                    #expect(abs(hover.greenComponent - rest.greenComponent) > 0.05)
                    button.isHighlighted = true
                    #expect(try background(button).greenComponent < hover.greenComponent - 0.02)
                    try capture(overlay, name: "press-\(name)-\(dark ? "dark" : "light")")
                    button.isHighlighted = false
                    window.pointer = .zero
                    button.mouseExited(with: try event(.mouseExited, at: .zero))
                    try expectBackground(button, PaneStyle.button)
                    #expect(button.contentTintColor == .labelColor)
                }
                try capture(overlay, name: "rest-\(dark ? "dark" : "light")")
            }

            // マウスが静止したまま、パネルが出たときとキーウィンドウが替わったとき。
            window.pointer = center(overlay.send)
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
            #expect(overlay.send.hovered)
            #expect(!overlay.cancel.hovered)
            window.simulatedKey = false
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            #expect(!overlay.send.hovered)
            window.simulatedKey = true
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            #expect(overlay.send.hovered)
            overlay.dismiss()
        }
    }

    private func capture(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TSUZURA_PUSH_CAPTURE"] else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try #require(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.93]))
        try image.write(to: URL(fileURLWithPath: path).appending(component: name + ".jpg"))
    }

    @Test func pushKeyOpensConfirmationWithoutBranchList() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("text".utf8).write(to: root.appending(component: "note.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            var executions = 0
            pane.executeSync = { plan in
                executions += 1
                return try await plan.execute()
            }
            // 一覧が出ない幅でも使える。
            window.setContentSize(NSSize(width: 1000, height: 700))
            window.layoutIfNeeded()
            try #require(!view.refsAvailable)
            try sendEditorKeys("P", in: window)
            #expect(try status(pane) == "今のブランチに追跡先がないためpushできません")
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            view.reload()
            try sendEditorKeys("P", in: window)
            #expect(try status(pane) == "グラフの更新後にもう一度pushしてください")
            await view.loading?.value
            try sendEditorKeys("P", in: window)
            #expect(try status(pane) == "pushするコミットがありません")
            // 追跡先の設定だけが残っている。
            try git(root, "update-ref", "-d", "refs/remotes/origin/main")
            view.reload()
            await view.loading?.value
            try sendEditorKeys("P", in: window)
            #expect(try status(pane) == "今のブランチに追跡先がないためpushできません")
            #expect(!pane.isOperating && pane.pushPanel == nil)
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
            try git(root, "commit", "--allow-empty", "-qm", "local1")
            // 新しいグラフを描き終えるまでは始めない。
            try await view.web.runScript("""
                const draw = gitGraph.load;
                gitGraph.load = async (...args) => {
                    await new Promise(resolve => { globalThis.resumeDraw = resolve; });
                    gitGraph.load = draw;
                    return draw(...args);
                };
                """, arguments: [:])
            view.reload()
            try await waitFor {
                try await view.web.callAsyncJavaScript("return !!globalThis.resumeDraw", arguments: [:],
                                                       in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            try sendEditorKeys("P", in: window)
            #expect(try status(pane) == "グラフの更新後にもう一度pushしてください")
            #expect(!pane.isOperating && pane.pushPanel == nil)
            try await view.web.runScript("resumeDraw()", arguments: [:])
            await view.loading?.value
            try sendEditorKeys("p", in: window)
            #expect(!pane.isOperating && pane.pushPanel == nil)
            // 開きかけのエディターは取り消す。
            await view.diffLoading?.value
            try #require(view.state.selectedPath == "note.txt")
            try sendEditorKeys("\r", in: window)
            let read = try #require(pane.fileRead)
            #expect(!read.isCancelled)
            try sendEditorKeys("P", in: window)
            #expect(read.isCancelled)
            try await waitFor { pane.pushPanel?.phase == .confirming && window.firstResponder === pane.pushPanel?.cancel }
            #expect(pane.pushPanel?.send.title == "↑ 1件をpush")
            // 続けて打っても送信しない。
            try sendEditorKeys("P", in: window)
            #expect(pane.pushPanel?.phase == .confirming)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.pushPanel == nil && window.firstResponder === view }
            #expect(executions == 0 && pane.fileEditor == nil)
            // 一覧が出る幅で隠していても使える。
            window.setContentSize(NSSize(width: 1200, height: 700))
            window.layoutIfNeeded()
            try #require(view.refsAvailable)
            try sendEditorKeys("bP", in: window)
            try await waitFor { pane.pushPanel?.phase == .confirming }
            window.sendEvent(try editorKeyEvent("1", .command, "1", in: window))
            #expect(browser.activePane !== pane && pane.pushPanel == nil && executions == 0)
        }
    }

    @Test func syncAcceptsKeysThatOpenOtherTabs() async throws {
        try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
            // 失敗のシートを、ディスプレイの外で開く。
            let bottom = NSScreen.screens.map { $0.frame.minY }.min() ?? 0
            window.setFrameOrigin(NSPoint(x: 0, y: bottom - window.frame.height - 100))
            window.alphaValue = 0
            defer { window.orderOut(nil) }
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "src", directoryHint: .isDirectory)
            let other = root.appending(component: "repos/other", directoryHint: .isDirectory)
            let extra = root.appending(component: "repos/extra", directoryHint: .isDirectory)
            for item in [folder, other, extra] {
                try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
            }
            for item in [other, extra] { try git(item, "init", "-q", "-b", "main") }
            try Data("text".utf8).write(to: folder.appending(component: "note.txt"))
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            pane.operations.gitRepositoryParents = [root.appending(component: "repos")]
            try await waitFor { view.state.selectedPath != nil }
            var hold = true
            var fails = false
            var failures = 0
            let present = pane.showSyncFailure
            pane.showSyncFailure = { alert, window in
                await present(alert, window)
                failures += 1
            }
            pane.executeSync = { _ in
                try await waitFor { !hold }
                if fails { throw GitSync.Failure("拒否") }
                return GitSync.Outcome(message: "完了", pushed: true)
            }
            @MainActor func push() async throws -> GitPushPanel {
                hold = true
                await view.loading?.value
                try sendEditorKeys("P", in: window)
                try await waitFor { pane.pushPanel?.phase == .confirming && window.firstResponder === pane.pushPanel?.cancel }
                let overlay = try #require(pane.pushPanel)
                // 確認中は送信の可否だけを受け付ける。
                try sendEditorKeys("gz", in: window)
                #expect(!pane.isChoosingLocation && overlay.phase == .confirming)
                try sendEditorKeys("\t\r", in: window)
                try #require(overlay.phase == .sending)
                return overlay
            }
            @MainActor func closeTab() throws {
                try sendEditorKeys("q", in: window)
                try #require(browser.activePane === pane || browser.panes.count == 2)
                if browser.activePane !== pane { try sendEditorKeys("gt", in: window) }
                try #require(browser.activePane === pane)
            }

            // 今のGitビューを変えるキーは受け付けない。
            var overlay = try await push()
            #expect(window.performKeyEquivalent(with: try editorKeyEvent("1", .command, "1", in: window)))
            #expect(browser.activePane !== pane && overlay.phase == .sending)
            window.sendEvent(try editorKeyEvent("9", .command, "9", in: window))
            #expect(browser.activePane === pane && pane.pushPanel === overlay && overlay.phase == .sending)
            let index = view.index, path = view.state.selectedPath
            try sendEditorKeys("jJv /", in: window)
            try sendEditorKeys("\rRbcdFPq", in: window)
            try sendEditorKeys(":tabc\r:q\rZZ", in: window)
            window.sendEvent(try editorKeyEvent("w", .control, "\u{17}", in: window))
            try sendEditorKeys("v", in: window)
            #expect(view.index == index && view.state.selectedPath == path && view.state.rangeAnchor == nil)
            #expect(!view.refsHidden && pane.commitPanel == nil && pane.discardPanel == nil && pane.fileEditor == nil)
            #expect(browser.panes.count == 2 && pane.pushPanel === overlay && overlay.phase == .sending)

            // 候補はパネルの上に出し、Escでは送信中の表示に戻る。
            try sendEditorKeys("gz", in: window)
            try #require(pane.isChoosingLocation)
            try await waitFor { pane.selectedLocationPreview != nil }
            window.contentView?.layoutSubtreeIfNeeded()
            let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
            let point = pane.view.convert(NSPoint(x: list.frame.midX, y: list.frame.midY), to: pane.view.superview)
            let hit = try #require(pane.view.hitTest(point))
            #expect(hit.isDescendant(of: list))
            try capture(window.contentView!, name: "sending-gz")
            try sendEditorKeys("\u{1b}", in: window)
            #expect(!pane.isChoosingLocation && window.firstResponder === view && overlay.phase == .sending)

            // ⌘Wは閉じられない理由を出す。候補の入力は、ほかの閉じられないタブと同じく取り消す。
            try sendEditorKeys("gz", in: window)
            let close = try editorKeyEvent("w", .command, "w", in: window)
            let menu = TsuzuraApp.makeMainMenu()
            let file = try #require(menu.items.compactMap(\.submenu).first { $0.title == "ファイル" })
            try #require(file.item(withTitle: "閉じる")).target = window
            #expect(!window.performKeyEquivalent(with: close) && pane.isChoosingLocation)
            #expect(file.performKeyEquivalent(with: close))
            #expect(browser.activePane === pane && !pane.isChoosingLocation && overlay.phase == .sending)
            #expect(try status(pane).contains("閉じられません"))
            #expect(window.firstResponder === view)

            // ⌘Tはメニューのショートカットの経路でも使える。
            #expect(window.performKeyEquivalent(with: try editorKeyEvent("t", .command, "t", in: window)))
            try #require(browser.activePane !== pane && browser.panes.count == 3)
            try closeTab()

            // 候補の行のクリックはパネルではなく一覧が受け取り、入力を続けられる。
            try sendEditorKeys("gz", in: window)
            let clicked = try #require(window.firstResponder as? NSTextView)
            let table = try #require(list.documentView as? NSTableView)
            try await waitFor { table.numberOfRows == 2 && table.selectedRow == 0 }
            window.contentView?.layoutSubtreeIfNeeded()
            let row = table.rect(ofRow: 1)
            let target = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
            // 非表示のウィンドウではNSTableViewがクリックで行を選ばないので、配送先と入力の継続を確かめる。
            #expect(window.contentView?.superview?.hitTest(target) === table)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: target, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            }
            #expect(pane.isChoosingLocation && window.firstResponder === clicked)
            try sendEditorKeys("\u{1b}", in: window)

            // 送信中に別のリポジトリを開いても、送信は元のタブで続く。
            try sendEditorKeys("gz", in: window)
            var input = try #require(window.firstResponder as? NSTextView)
            input.insertText("other", replacementRange: input.selectedRange())
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.gitView?.reader.root.path == other.path }
            #expect(pane.isOperating && pane.pushPanel === overlay && overlay.phase == .sending)
            hold = false
            try await waitFor { !pane.isOperating }
            #expect(pane.pushPanel == nil && failures == 0)
            #expect(try status(pane) == "完了")
            try sendEditorKeys("qgT", in: window)
            if browser.activePane !== pane { try sendEditorKeys("gt", in: window) }
            try #require(browser.activePane === pane)

            // フォルダと新しいタブも開ける。
            overlay = try await push()
            try sendEditorKeys("o", in: window)
            try await waitFor { browser.activePane !== pane }
            #expect(browser.activePane.directoryPath == folder.path || browser.activePane.directoryPath == root.path)
            #expect(pane.pushPanel === overlay && overlay.phase == .sending)
            try closeTab()
            try sendEditorKeys(":tabnew\r", in: window)
            try #require(browser.activePane !== pane)
            try closeTab()

            // 入力中に成功しても、失敗しても、入力を続けられる。
            overlay.successDuration = .milliseconds(50)
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("z", in: window)
            input = try #require(window.firstResponder as? NSTextView)
            hold = false
            try await waitFor { overlay.phase == .success }
            try await waitFor { pane.pushPanel == nil }
            #expect(pane.isChoosingLocation && window.firstResponder === input)
            try sendEditorKeys("\u{1b}", in: window)

            // 送信中の Z は、パネルが閉じたあとの Z と合わせて ZZ にしない。
            overlay = try await push()
            overlay.successDuration = .milliseconds(50)
            try sendEditorKeys("Z", in: window)
            hold = false
            try await waitFor { pane.pushPanel == nil && !pane.isOperating }
            try sendEditorKeys("Z", in: window)
            #expect(browser.activePane === pane && browser.panes.count == 2)
            try sendEditorKeys("\u{1b}", in: window)
            fails = true
            overlay = try await push()
            try sendEditorKeys("gz", in: window)
            input = try #require(window.firstResponder as? NSTextView)
            hold = false
            try await waitFor { window.attachedSheet != nil }
            window.endSheet(try #require(window.attachedSheet), returnCode: .alertFirstButtonReturn)
            try await waitFor { failures == 1 }
            #expect(pane.pushPanel == nil && pane.isChoosingLocation && window.firstResponder === input)
            try sendEditorKeys("\u{1b}", in: window)
            fails = false

            // 成功の表示中は、受け付けないキーなら閉じるだけ。gz は続けて使える。
            for keys in ["J", "gz"] {
                overlay = try await push()
                hold = false
                try await waitFor { overlay.phase == .success }
                let row = view.index
                try sendEditorKeys(String(keys.first!), in: window)
                #expect((pane.pushPanel == nil) == (keys == "J") && view.index == row)
                try sendEditorKeys(String(keys.dropFirst()), in: window)
                #expect(pane.pushPanel == nil && pane.isChoosingLocation == (keys == "gz"))
                if keys == "gz" { try sendEditorKeys("\u{1b}", in: window) }
                try await waitFor { !pane.isOperating }
            }

            // パネルを出さないfetch中も同じ。
            hold = true
            await view.loading?.value
            pane.startSync(.fetch, graph: try #require(view.graph))
            try await waitFor { try status(pane) == "fetch中…" }
            try sendEditorKeys("gz", in: window)
            #expect(pane.isChoosingLocation && pane.isOperating)
            try sendEditorKeys("\u{1b}", in: window)
            hold = false
            try await waitFor { !pane.isOperating }
        }
    }

    @Test func editorInBackgroundTabPreventsPull() async throws {
        try await withBrowser { browser, window in
            let original = browser.activePane
            let root = try repository(original)
            _ = try await openGraph(browser, window)
            try sendEditorKeys("gt\r", in: window)
            try await waitFor { original.fileEditor != nil }
            try sendEditorKeys("xgt", in: window)
            let operations = browser.activePane.operations
            #expect(throws: GitViewError.self) { try operations.beginPull(root) }
            #expect(operations.pulling == nil && original.editorDirty)
        }
    }

    @Test func pullPreservesPasteboardAndRejectsOverlaps() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try sendEditorKeys("x", in: window)
            try await waitFor { !pane.isOperating }
            let count = board.changeCount
            let operations = pane.operations
            try #require(operations.reserve("test", action: .pull))
            #expect(!operations.reserve("test", action: .fetch))
            try operations.beginPull(root)
            try sendEditorKeys("p", in: window)
            #expect(board.changeCount == count)
            #expect(try status(pane).contains("pull中"))
            operations.finishSync("test", pullStarted: true, checkout: false, refresh: false)
            #expect(!operations.blocksHistory)
        }
    }

    @Test func syncReloadsTabsStillReadingTheirFirstGraph() async throws {
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            let opened = try await openGraph(browser, window)
            let repo = try #require(opened.graph?.syncRepository)
            try sendEditorKeys("gT", in: window)
            browser.activePane.workspace?.openGitView?(opened.reader, false)
            let pane = browser.activePane
            let view = try #require(pane.gitView)
            let first = try #require(view.loading)
            try #require(view !== opened && view.graph == nil)
            pane.operations.finishSync(repo, pullStarted: false, checkout: false, refresh: true)
            #expect(first.isCancelled)
            await view.loading?.value
            #expect(view.graph?.syncRepository == repo)
        }
    }

    private func incomingCommit(in pane: PaneController) throws -> (URL, URL, URL, URL) {
        let root = try repository(pane)
        let dir = root.appending(path: ".git")
        let origin = dir.appending(component: "origin.git")
        try git(root, "config", "core.hooksPath", "/dev/null")
        try git(root, "clone", "--bare", "-q", ".", origin.path)
        try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
        try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
        try git(root, "branch", "-q", "--set-upstream-to=origin/main")
        try git(root, "switch", "-qc", "peer")
        try Data("incoming".utf8).write(to: root.appending(component: "incoming"))
        try git(root, "add", "incoming")
        try git(root, "commit", "-qm", "incoming")
        try git(root, "-C", origin.path, "fetch", "-q", root.path, "peer:refs/heads/main")
        try git(root, "switch", "-q", "main")
        let ssh = dir.appending(component: "test-ssh")
        let executable = try #require(GitWorktree.executable())
        try """
        unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS
        export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
        for arg do last="$arg"; done
        case "$last" in
          git-upload-pack*) exec '\(executable.path)' upload-pack '\(origin.path)' ;;
          git-receive-pack*) exec '\(executable.path)' receive-pack '\(origin.path)' ;;
          *) exit 1 ;;
        esac
        """.write(to: ssh, atomically: true, encoding: .utf8)
        return (root, dir, origin, ssh)
    }

    @Test func autoFetchOnOpenAndAfterFiveMinutesOnActivation() async throws {
        try await withBrowser { browser, window in
            let (root, _, _, ssh) = try incomingCommit(in: browser.activePane)
            let operations = browser.activePane.operations
            var now = ContinuousClock.now
            operations.fetchClock = { now }
            operations.configureAutoFetch([root.resolvingSymlinksInPath()])
            var count = 0
            operations.executeAutoFetch = { plan in
                count += 1
                #expect(plan.action == .fetch)
                return try await plan.execute(using: GitTransport(ssh: "/bin/sh '\(ssh.path)'"))
            }
            let view = try await openGraph(browser, window)
            let head = view.graph?.head
            let pane = browser.activePane
            @MainActor func settle() async throws {
                await view.loading?.value
                try await waitFor { !operations.isAutoFetching }
                await view.loading?.value
            }
            try await settle()
            #expect(count == 1)
            #expect(view.graph?.head == head)
            #expect(view.graph?.refs.first { $0.ref == "refs/heads/main" }?.behind == 1)
            #expect(!FileManager.default.fileExists(atPath: root.appending(component: "incoming").path))
            now += .seconds(299)
            pane.applicationDidBecomeActive()
            try await settle()
            #expect(count == 1)
            now += .seconds(1)
            try sendEditorKeys("R", in: window)
            try await settle()
            try sendEditorKeys("gt", in: window)
            pane.applicationDidBecomeActive()
            try await settle()
            #expect(count == 1)
            try sendEditorKeys("gT", in: window)
            pane.applicationDidBecomeActive()
            try await settle()
            #expect(count == 2)
            try sendEditorKeys("gt", in: window)
            let next = try await openGraph(browser, window)
            try await waitFor { !operations.isAutoFetching }
            #expect(next !== view && count == 3)
        }
    }

    @Test func autoFetchWaitsForConfigAndDoesNotBlockClosingOrStaging() async throws {
        try await withBrowser { browser, window in
            let (root, _, _, ssh) = try incomingCommit(in: browser.activePane)
            let operations = browser.activePane.operations
            var count = 0
            var hold = true
            operations.executeAutoFetch = { plan in
                count += 1
                try await waitFor { !hold }
                return try await plan.execute(using: GitTransport(ssh: "/bin/sh '\(ssh.path)'"))
            }
            let view = try await openGraph(browser, window)
            let repo = try #require(view.graph?.syncRepository)
            #expect(!operations.isAutoFetching)
            operations.configureAutoFetch([root.resolvingSymlinksInPath()])
            try await waitFor { count == 1 }
            #expect(!operations.isOperating)
            #expect(!operations.reserve(repo, action: .fetch))
            try sendEditorKeys("gt", in: window)
            _ = try await openGraph(browser, window)
            try sendEditorKeys("q", in: window)
            #expect(browser.panes.count == 2)
            try #require(operations.reserve(repo, showActivity: false))
            hold = false
            try await waitFor { !operations.isAutoFetching }
            #expect(count == 1)
            #expect(view.graph?.refs.first { $0.ref == "refs/heads/main" }?.behind == 0)
            operations.finishSync(repo, pullStarted: false, checkout: false, refresh: true, updatedView: view)
            await view.loading?.value
            #expect(view.graph?.refs.first { $0.ref == "refs/heads/main" }?.behind == 1)
        }
    }

    @Test func autoFetchAfterOperationAndNotDuringPushConfirmation() async throws {
        try await withBrowser { browser, window in
            let (root, _, _, _) = try incomingCommit(in: browser.activePane)
            try git(root, "commit", "--allow-empty", "-qm", "ahead")
            let operations = browser.activePane.operations
            var now = ContinuousClock.now
            operations.fetchClock = { now }
            var count = 0
            operations.executeAutoFetch = { _ in
                count += 1
                return GitSync.Outcome(message: "")
            }
            let first = try await openGraph(browser, window)
            let repo = try #require(first.graph?.syncRepository)
            operations.configureAutoFetch([])
            operations.configureAutoFetch([root.resolvingSymlinksInPath()])
            try #require(operations.reserve(repo, action: .push, source: first))
            try sendEditorKeys("gt", in: window)
            let view = try await openGraph(browser, window)
            #expect(!operations.isAutoFetching)
            operations.finishSync(repo, pullStarted: false, checkout: false, refresh: false)
            try await waitFor { !operations.isAutoFetching }
            #expect(count == 1)
            let pane = browser.activePane
            try sendEditorKeys("P", in: window)
            try await waitFor { pane.pushPanel?.phase == .confirming }
            now += .seconds(301)
            pane.applicationDidBecomeActive()
            await view.loading?.value
            #expect(!operations.isAutoFetching && count == 1)
            #expect(pane.pushPanel?.phase == .confirming)
            pane.pushPanel?.dismiss()
        }
    }

    @Test func autoFetchLeavesSyncButtonsDisabledUntilCommitFinishes() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let (root, _, _, _) = try incomingCommit(in: browser.activePane)
            let operations = browser.activePane.operations
            var hold = true
            operations.executeAutoFetch = { _ in
                try await waitFor { !hold }
                return GitSync.Outcome(message: "")
            }
            operations.configureAutoFetch([root.resolvingSymlinksInPath()])
            let view = try await openGraph(browser, window)
            let repo = try #require(view.graph?.syncRepository)
            try await waitFor {
                try await view.web.evaluateJavaScript("!!document.querySelector('.fetch[aria-busy=true]')") as? Bool == true
            }
            try #require(operations.reserve(repo))
            hold = false
            try await waitFor { !operations.isAutoFetching }
            try await waitFor {
                try await view.web.evaluateJavaScript("!!document.querySelector('.fetch:disabled:not([aria-busy=true])')") as? Bool == true
            }
            operations.finishSync(repo, pullStarted: false, checkout: false, refresh: false)
            try await waitFor {
                try await view.web.evaluateJavaScript("!!document.querySelector('.fetch:enabled')") as? Bool == true
            }
        }
    }

    @Test func autoFetchStopsSSHOnQuit() async throws {
        try await withBrowser { browser, window in
            let (root, dir, _, ssh) = try incomingCommit(in: browser.activePane)
            let pidFile = dir.appending(component: "test-ssh.pid")
            try "echo $$ > '\(pidFile.path)'\nexec /bin/sleep 30\n".write(to: ssh, atomically: true, encoding: .utf8)
            let operations = browser.activePane.operations
            operations.executeAutoFetch = { try await $0.execute(using: GitTransport(ssh: "/bin/sh '\(ssh.path)'")) }
            operations.configureAutoFetch([root.resolvingSymlinksInPath()])
            _ = try await openGraph(browser, window)
            var sshPID: Int32?
            try await waitFor {
                guard let text = try? String(contentsOf: pidFile, encoding: .utf8), text.hasSuffix("\n") else { return false }
                sshPID = Int32(text.dropLast())
                return sshPID != nil
            }
            let pid = try #require(sshPID)
            try #require(pid > 0 && kill(pid, 0) == 0)
            var reply: Bool?
            let delegate = AppDelegate(browser: browser)
            #expect(delegate.terminationReply { reply = $0 } == .terminateLater)
            try await waitFor { reply != nil }
            #expect(reply == true && !operations.isAutoFetching)
            try await waitFor { kill(pid, 0) != 0 && errno == ESRCH }
        }
    }

    @Test func autoFetchFailureThrottlesRetriesAndManualFetchClearsIt() async throws {
        try await withBrowser { browser, window in
            let (root, _, _, ssh) = try incomingCommit(in: browser.activePane)
            let operations = browser.activePane.operations
            var count = 0
            operations.executeAutoFetch = { _ in
                count += 1
                throw GitViewError.failed("offline")
            }
            operations.configureAutoFetch([root.resolvingSymlinksInPath()])
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { !operations.isAutoFetching }
            await view.loading?.value
            #expect(try status(pane).contains("自動fetch失敗"))
            #expect(window.attachedSheet == nil)
            pane.applicationDidBecomeActive()
            await view.loading?.value
            #expect(!operations.isAutoFetching && count == 1)
            pane.executeSync = { try await $0.execute(using: GitTransport(ssh: "/bin/sh '\(ssh.path)'")) }
            pane.startSync(.fetch, graph: try #require(view.graph))
            try await waitFor { !pane.isOperating }
            #expect(!view.autoFetchFailed)
        }
    }

    @Test func syncFromBranchList() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let (root, dir, origin, ssh) = try incomingCommit(in: browser.activePane)

            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            var failures: [NSAlert] = []
            var fail = false
            var executions = 0
            pane.showSyncFailure = { alert, _ in failures.append(alert) }
            @MainActor func expectPage(_ expression: String) async throws {
                try await waitFor(comment: Comment(rawValue: expression)) {
                    try await view.web.evaluateJavaScript(expression) as? Bool == true
                }
            }
            pane.executeSync = { plan in
                executions += 1
                if plan.action == .fetch {
                    try await expectPage("document.querySelector('.fetch[aria-busy=true]')?.textContent.trim() === 'fetch中…'")
                } else if plan.action == .pull {
                    try await expectPage("""
                        document.querySelector('.pull-progress b')?.textContent === 'pull中…' &&
                        document.querySelectorAll('.pull-progress img').length === 3 &&
                        [...document.querySelectorAll('.pull-progress img')].every(img => img.naturalWidth > 0)
                        """)
                }
                return try await plan.execute(using: GitTransport(ssh: fail ? "/usr/bin/false" : "/bin/sh '\(ssh.path)'"))
            }
            enum Response { case cancel, switchTab, hide, send, sendInBackground, returnWhileSending }
            let next = try editorKeyEvent("\t", .control, "\t", in: window)
            @MainActor func request(_ action: GitSync.Action, response: Response = .send) async throws {
                try await waitFor {
                    try await view.web.evaluateJavaScript(
                        "!!document.querySelector('#history-refs button.\(action.rawValue):enabled')") as? Bool == true
                }
                let center = try await view.web.evaluateJavaScript("""
                    (() => {
                        const b = document.querySelector('#history-refs button.\(action.rawValue)');
                        const r = b.getBoundingClientRect();
                        return [r.x + r.width / 2, r.y + r.height / 2];
                    })()
                    """)
                let coordinates = center as? [Double]
                let xy = try #require(coordinates)
                let web = view.web
                let point = NSPoint(x: xy[0], y: web.isFlipped ? xy[1] : web.bounds.height - xy[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: web.convert(point, to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
                }
                try await waitFor { pane.isOperating || pane.pushPanel != nil }
                if action == .push {
                    try await waitFor { pane.pushPanel?.phase == .confirming }
                    let overlay = try #require(pane.pushPanel)
                    overlay.layoutSubtreeIfNeeded()
                    #expect(overlay.panel.width == 720)
                    #expect(overlay.content.string.contains("main → origin/main"))
                    #expect(overlay.content.string.contains("git@fixture.invalid:repo"))
                    #expect(overlay.content.string.contains("local1"))
                    #expect(overlay.content.string.contains("local2"))
                    #expect(overlay.send.title == "↑ 2件をpush")
                    #expect(!pane.isOperating)
                    #expect(!pane.operations.isOperating)
                    #expect(AppDelegate(browser: browser).applicationShouldTerminate(NSApp) == .terminateNow)
                    switch response {
                    case .cancel:
                        try sendEditorKeys("\r", in: window)
                    case .switchTab:
                        window.sendEvent(next)
                        #expect(browser.activePane !== pane)
                        window.sendEvent(next)
                    case .hide:
                        pane.cancelInput()
                    case .send, .sendInBackground, .returnWhileSending:
                        if response == .send {
                            try sendEditorKeys("\t\r", in: window)
                        } else {
                            overlay.send.performClick(nil)
                        }
                        #expect(pane.isOperating)
                        #expect(overlay.phase == .sending)
                        #expect(!overlay.art.isHidden)
                        try sendEditorKeys("\u{1b}", in: window)
                        #expect(overlay.phase == .sending)
                        if response == .sendInBackground || response == .returnWhileSending {
                            // 送信結果が届く前にタブを移る。
                            try sendEditorKeys("gt", in: window)
                            #expect(browser.activePane !== pane)
                            #expect(overlay.window == nil)
                            if response == .returnWhileSending {
                                window.sendEvent(next)
                                #expect(pane.pushPanel === overlay && overlay.window === window)
                                #expect(overlay.phase == .sending)
                            }
                        }
                    }
                }
                try await waitFor { !pane.isOperating }
                if !fail && action == .fetch {
                    try await expectPage("document.querySelector('.fetch:enabled')?.textContent.includes('✓ fetch完了')")
                } else if !fail && action == .pull {
                    try await expectPage("document.querySelector('.pull-progress.complete b')?.textContent === '1件をpull'")
                }
                if response == .sendInBackground {
                    #expect(browser.activePane.pushPanel == nil)
                    #expect(pane.pushPanel == nil)
                    window.sendEvent(next)
                    #expect(browser.activePane === pane)
                    #expect(window.firstResponder === view)
                    #expect(pane.pushPanel == nil)
                } else if response == .returnWhileSending {
                    // グラフの再読み込みを待つ間に成功パネルが自動で閉じる前に確かめる。
                    #expect(pane.pushPanel?.phase == .success)
                    #expect(pane.pushPanel?.art.succeeded == true)
                    #expect(pane.pushPanel?.art.drawingCheck == !RowFeedbackStyle.reducesMotion)
                    try sendEditorKeys("gT", in: window)
                    #expect(browser.activePane !== pane)
                    #expect(pane.pushPanel == nil)
                    window.sendEvent(next)
                    #expect(browser.activePane === pane)
                    #expect(pane.pushPanel == nil)
                }
                await view.loading?.value
            }
            // 合成クリックで実行しない。
            _ = try await view.web.evaluateJavaScript("document.querySelector('.fetch').click()")
            #expect(!pane.isOperating)
            // 別タブの操作は排他だけ。結果は元のタブだけに出す。
            let repo = try #require(view.graph?.syncRepository)
            try #require(pane.operations.reserve(repo, action: .pull))
            try await expectPage("!!document.querySelector('.fetch:disabled') && !document.querySelector('.pull-progress')")
            pane.operations.finishSync(repo, pullStarted: false, checkout: false, refresh: false, feedback: "変更なし")
            try await expectPage("!!document.querySelector('.fetch:enabled') && !document.querySelector('.pull-progress')")
            // 直前の結果が残っていても次の操作で消える。
            view.showSync("pull")
            view.showSync(nil, feedback: "変更なし")
            try await expectPage("document.querySelector('.pull-progress b')?.textContent === '変更なし'")
            view.showSync("fetch")
            try await expectPage("!!document.querySelector('.fetch:disabled') && !document.querySelector('.pull-progress')")
            view.showSync(nil)
            try await request(.fetch)
            #expect(executions == 1)
            #expect(try status(pane) == "fetchしました")
            #expect(failures.isEmpty)
            fail = true
            for action in [GitSync.Action.fetch, .pull] {
                try await request(action)
                #expect(failures.last?.messageText == action.rawValue + "できませんでした")
                try await expectPage("!document.querySelector('.pull-progress') && document.querySelector('.fetch')?.textContent.trim() === 'fetch'")
            }
            fail = false
            try await request(.pull)
            #expect(try status(pane) == "pullしました")
            try await expectPage("!document.querySelector('.pull-progress')")
            #expect(failures.count == 2)
            #expect(FileManager.default.fileExists(atPath: root.appending(component: "incoming").path))
            try git(root, "commit", "--allow-empty", "-qm", "local1")
            try git(root, "commit", "--allow-empty", "-qm", "local2")
            view.reload()
            await view.loading?.value
            // pre-pushの両方の出力を表示し、拒否されたら自動で再送しない。
            let hooks = dir.appending(component: "hooks")
            try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
            let hook = hooks.appending(component: "pre-push")
            try "#!/bin/sh\necho hook-stdout\necho hook-stderr >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            try git(root, "config", "core.hooksPath", hooks.path)
            let before = try #require(view.graph?.refs.first { $0.ref == "refs/remotes/origin/main" }?.hash)
            try await request(.push, response: .cancel)
            try await request(.push, response: .hide)
            try await request(.push, response: .switchTab)
            #expect(executions == 4)
            #expect(pane.pushPanel == nil)
            try await request(.push)
            #expect(executions == 5)
            #expect(pane.pushPanel == nil)
            let tab = try #require((browser.tabBar.accessibilityTabs() as? [NSView])?.last)
            #expect(tab.accessibilityLabel()?.hasSuffix("　未pushのコミット2件") == true)
            let alert = try #require(failures.last)
            #expect(alert.messageText == "pushできませんでした")
            let text = try #require((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)
            #expect(text.string.contains("hook-stdout"))
            #expect(text.string.contains("hook-stderr"))
            // 裏のタブでフックが拒否したときも、失敗を1回だけ知らせる。
            #expect(failures.count == 3)
            try await request(.push, response: .sendInBackground)
            #expect(failures.count == 4)
            #expect(failures.last?.messageText == "pushできませんでした")
            #expect(try status(pane) == "pushできませんでした")
            try git(root, "-C", origin.path, "merge-base", "--is-ancestor", "main", before)
            try git(root, "config", "core.hooksPath", "/dev/null")
            try await request(.push, response: .sendInBackground)
            #expect(executions == 7)
            #expect(try status(pane) == "2件をpushしました")
            #expect(tab.accessibilityLabel() == "Gitビュー　\(root.lastPathComponent)")
            // 戻った直後の最初のキーがGitビューに届く。
            try sendEditorKeys("b", in: window)
            try #require(view.refsHidden)
            try sendEditorKeys("b", in: window)

            // 送信中に戻れば成功を表示する。成功後に離れると再表示しない。
            try git(root, "commit", "--allow-empty", "-qm", "local1")
            try git(root, "commit", "--allow-empty", "-qm", "local2")
            view.reload()
            await view.loading?.value
            try await request(.push, response: .returnWhileSending)
            #expect(executions == 8)
            #expect(failures.count == 4)
            #expect(view.graph?.refs.first { $0.ref == "refs/remotes/origin/main" }?.hash == view.graph?.head)
        }
    }
}
