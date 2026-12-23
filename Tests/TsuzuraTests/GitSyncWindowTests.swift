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
            pane.pushPanel?.dismiss()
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
            let tab = try #require(browser.tabBar.subviews.last)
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
