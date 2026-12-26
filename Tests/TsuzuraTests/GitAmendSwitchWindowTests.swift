import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitAmendSwitchWindowTests {
    /// 利用者のグローバル設定のフックと署名を使わないリポジトリ。
    private func prepare(_ pane: PaneController) throws -> URL {
        let root = try repository(pane)
        try git(root, "config", "user.name", "修正した人")
        try git(root, "config", "user.email", "amend@example.invalid")
        try git(root, "config", "commit.gpgSign", "false")
        try git(root, "config", "core.hooksPath", "/dev/null")
        return root
    }

    /// `topic` に1件のファイルを足し、`main` へ戻る。
    private func addTopic(_ root: URL) throws {
        try git(root, "switch", "-qc", "topic")
        try Data("枝".utf8).write(to: root.appending(component: "topic.rtf"))
        try git(root, "add", "topic.rtf")
        try git(root, "commit", "-qm", "枝のコミット")
        try git(root, "switch", "-q", "main")
    }

    private func capture(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TSUZURA_PUSH_CAPTURE"] else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try #require(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.93]))
        try image.write(to: URL(fileURLWithPath: path).appending(component: name + ".jpg"))
    }

    private func pin(_ ref: String, in view: GitView) throws {
        let hash = try #require(view.graph?.refs.first { $0.ref == ref }?.hash)
        try #require(view.selectCommit(hash, pin: .branch(ref)))
    }

    @Test func amendAddsStagedChangesFromTheWorkingTreeRow() async throws {
        try await withBrowser { browser, window in
            let root = try prepare(browser.activePane)
            try Data("足す".utf8).write(to: root.appending(component: "added.rtf"))
            try git(root, "add", "added.rtf")
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            let head = try #require(view.graph?.head)
            let count = view.graph?.commits.count
            try #require(view.state.selection == .uncommitted)
            // 欄が開く前の ZZ でGitビューを閉じない。
            try sendEditorKeys("CZZ", in: window)
            #expect(pane.commitPanel == nil && pane.isOperating)
            try await waitFor { pane.commitPanel != nil }
            let panel = try #require(pane.commitPanel)
            #expect(browser.activePane === pane && pane.gitView === view)
            #expect(panel.title.stringValue == "直前のコミットを修正")
            #expect(panel.amended?.stringValue == "\(head.prefix(7))  <img src=x> & 件名")
            #expect(panel.target.stringValue == "main　ステージ済み 1件")
            #expect(panel.editor.model.text == "<img src=x> & 件名")
            #expect(panel.editor.model.mode == .normal && window.firstResponder === panel.editor.textView)
            try capture(pane.view, name: "amend-staged")
            try sendEditorKeys("ZZ", in: window)
            try await waitFor { !pane.isOperating }
            try #require(pane.commitPanel == nil, "\(pane.statusMessage)")
            #expect(try status(pane) == "直前のコミットを修正しました")
            await view.loading?.value
            #expect(view.graph?.head != head && view.graph?.commits.count == count)
            #expect(view.graph?.commits.first?.author == "テスト")
            #expect(view.graph?.dirtyCount == 0 && window.firstResponder === view)
        }
    }

    @Test func amendRewordsFromTheHeadRowAndExplainsRefusals() async throws {
        try await withBrowser { browser, window in
            let root = try prepare(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let head = try #require(view.graph?.head)
            try #require(view.state.selection == .commit(head))
            @MainActor func open() async throws -> GitCommitPanel {
                try sendEditorKeys("C", in: window)
                try await waitFor { !pane.isOperating }
                return try #require(pane.commitPanel, "\(pane.statusMessage)")
            }
            for (keys, message) in [(":q\r", "直前のコミットの修正を中止しました"),
                                    ("Axx\u{1b}:q!\r", "直前のコミットの修正を中止しました"),
                                    ("ZQ", "直前のコミットの修正を中止しました"),
                                    ("ZZ", "変更がないため、直前のコミットはそのままです")] {
                #expect(try await open().target.stringValue == "main　メッセージだけ")
                try sendEditorKeys(keys, in: window)
                #expect(pane.commitPanel == nil && !pane.isOperating && window.firstResponder === view)
                #expect(try status(pane) == message)
            }
            #expect(try await view.reader.graph().head == head)
            _ = try await open()
            try sendEditorKeys("ccreworded\u{1b}:x\r", in: window)
            try await waitFor { !pane.isOperating && pane.commitPanel == nil }
            await view.loading?.value
            let next = try #require(view.graph?.head)
            #expect(next != head && view.graph?.commits.first?.subject == "reworded")

            try sendEditorKeys("J", in: window)
            try sendEditorKeys("C", in: window)
            #expect(pane.commitPanel == nil && !pane.isOperating)
            #expect(try status(pane) == "修正できるのは直前のコミットだけです")
            try sendEditorKeys("K", in: window)
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
            try sendEditorKeys("C", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.commitPanel == nil)
            #expect(try status(pane) == "直前のコミットは origin/main にpush済みのため修正できません")
        }
    }

    @Test func amendRefusesStagedChangesThatDifferFromTheShownOnes() async throws {
        try await withBrowser { browser, window in
            let root = try prepare(browser.activePane)
            let file = root.appending(component: "added.rtf")
            try Data("見えている".utf8).write(to: file)
            try git(root, "add", "added.rtf")
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            // 件数は同じまま、ほかのプロセスが中身を差し替えてステージし直す。
            try Data("差し替え".utf8).write(to: file)
            try git(root, "add", "added.rtf")
            try sendEditorKeys("C", in: window)
            try await waitFor { !pane.isOperating }
            // 失敗したときにパネルの中身まで展開すると、テストのプロセスが落ちる。真偽値にしてから確かめる。
            let refused = pane.commitPanel == nil
            try #require(refused)
            #expect(try status(pane) == "ステージが表示中の内容から変わりました。R で読み直してください")
            try sendEditorKeys("R", in: window)
            await view.loading?.value
            await view.diffLoading?.value
            try sendEditorKeys("C", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.commitPanel != nil)
            try sendEditorKeys("ZQ", in: window)
        }
    }

    @Test func amendFromTheHeadRowListsTheStagedFiles() async throws {
        try await withBrowser { browser, window in
            let root = try prepare(browser.activePane)
            for n in 1...5 { try Data("足す".utf8).write(to: root.appending(component: "added-\(n).rtf")) }
            try git(root, "add", ".")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try sendEditorKeys("J", in: window)
            let head = try #require(view.graph?.head)
            try #require(view.state.selection == .commit(head))
            try sendEditorKeys("C", in: window)
            try await waitFor { !pane.isOperating }
            let panel = try #require(pane.commitPanel)
            @MainActor func labels() -> [String] {
                panel.layoutSubtreeIfNeeded()
                return panel.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
            }
            #expect(labels().filter { $0.hasPrefix("added-") } == ["added-1.rtf", "added-2.rtf", "added-3.rtf"])
            #expect(labels().contains("ほか2件"))
            try capture(pane.view, name: "amend-head-row")
            // 低いウィンドウでは一覧を省き、件数と本文を残す。
            window.setContentSize(window.contentMinSize)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(!labels().contains { $0.hasPrefix("added-") } && labels().contains("main　ステージ済み 5件"))
            #expect(panel.editor.frame.height >= 50)
            try sendEditorKeys("ZQ", in: window)
        }
    }

    @Test func stagingFollowedByAmendOpensThePanelAfterTheQueue() async throws {
        try await withBrowser { browser, window in
            let root = try prepare(browser.activePane)
            try Data("新規".utf8).write(to: root.appending(component: "added.rtf"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try sendEditorKeys("aC", in: window)
            try await waitFor { pane.commitPanel != nil }
            #expect(pane.commitPanel?.target.stringValue == "main　ステージ済み 1件")
            try sendEditorKeys("ZQ", in: window)
        }
    }

    @Test func switchConfirmsAndReloadsTheListing() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let list = browser.activePane
            let root = try prepare(list)
            try addTopic(root)
            try Data("書きかけ".utf8).write(to: root.appending(component: "0.rtf"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            let rows = list.table.numberOfRows
            try sendEditorKeys("B\r", in: window)
            #expect(pane.switchPanel == nil && pane.fileRead == nil && !pane.isOperating)
            #expect(try status(pane).contains("ブランチを、一覧かグラフのラベルのクリックで選んで"))
            try pin("refs/heads/main", in: view)
            try sendEditorKeys("B", in: window)
            try await waitFor { !pane.isOperating }
            #expect(try status(pane) == "今のブランチです")

            try pin("refs/heads/topic", in: view)
            for approved in [false, true] {
                try sendEditorKeys("B", in: window)
                try await waitFor { pane.switchPanel != nil }
                let panel = try #require(pane.switchPanel)
                #expect(!pane.isOperating && !pane.operations.isOperating && window.firstResponder === panel)
                #expect(panel.source.stringValue == "main" && panel.destination.stringValue == "topic")
                #expect(panel.notes.first?.stringValue == "未コミットの変更1件は、移る先へ持ち越します。")
                window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
                #expect(pane.switchPanel === panel)
                if approved { try capture(pane.view, name: "switch-local") }
                try sendEditorKeys(approved ? "\r" : "\u{1b}", in: window)
                #expect(pane.switchPanel == nil && pane.isOperating == approved && window.firstResponder === view)
            }
            // 切り替え中は重ねて操作できない。
            #expect(!pane.operations.reserve(try #require(view.graph?.syncRepository)))
            try await waitFor { !pane.isOperating }
            #expect(try status(pane) == "topic へ切り替えました")
            await view.loading?.value
            #expect(view.graph?.branch == "refs/heads/topic")
            // 一覧は git init より前に読んだので、topic.rtf に加えて .git も増える。
            try await waitFor { !list.isLoading && list.table.numberOfRows == rows + 2 }
            #expect(try String(contentsOf: root.appending(component: "0.rtf"), encoding: .utf8) == "書きかけ")
        }
    }

    @Test(arguments: [false, true])
    func switchAsksAgainWhenChangesAppearAfterThePanel(fromMenu: Bool) async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let root = try prepare(browser.activePane)
            try addTopic(root)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            var activations = 0
            host.onActivateForInput = { activations += 1 }
            if fromMenu {
                let graph = try #require(view.graph)
                let topic = try #require(graph.refs.first { $0.ref == "refs/heads/topic" })
                try view.refMenu(topic, graph: graph).choose("切り替え…")
            } else {
                host.active = true
                try pin("refs/heads/topic", in: view)
                try sendEditorKeys("B", in: window)
            }
            try await waitFor { pane.switchPanel != nil }
            #expect(activations == (fromMenu ? 1 : 0))
            let first = try #require(pane.switchPanel)
            #expect(first.notes.isEmpty)
            // 移る先と重ならない変更は、Gitは断らずに持ち越す。
            try Data("割り込み".utf8).write(to: root.appending(component: "0.rtf"))
            host.active = true
            host.onActivateForInput = { Issue.record("確認の出し直しで前面を奪いました") }
            try sendEditorKeys("\r", in: window)
            try #require(pane.isOperating)
            host.active = false
            browser.panes.forEach { $0.cancelPendingKeys() }
            try await waitFor { !pane.isOperating }
            let second = try #require(pane.switchPanel, "\(pane.statusMessage)")
            #expect(second !== first && window.firstResponder === second)
            #expect(second.notes.map(\.stringValue).contains("未コミットの変更1件は、移る先へ持ち越します。"))
            #expect(try await view.reader.graph().branch == "refs/heads/main")
            try capture(pane.view, name: "switch-again")
            try sendEditorKeys("\r", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.switchPanel == nil)
            #expect(try await view.reader.graph().branch == "refs/heads/topic")
        }
    }

    @Test func switchShowsGitRefusalAndRefusesOpenEditors() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let list = browser.activePane
            let root = try prepare(list)
            try addTopic(root)
            let blocked = root.appending(component: "topic.rtf")
            try Data("重なる".utf8).write(to: blocked)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            var failures: [NSAlert] = []
            pane.showSyncFailure = { alert, _ in failures.append(alert) }
            try pin("refs/heads/topic", in: view)
            try sendEditorKeys("B", in: window)
            try await waitFor { pane.switchPanel != nil }
            try sendEditorKeys("\r", in: window)
            try await waitFor { !pane.isOperating && failures.count == 1 }
            let alert = try #require(failures.first)
            #expect(alert.messageText == "ブランチを切り替えられませんでした")
            let text = try #require((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)
            #expect(text.string.contains("would be overwritten by checkout") && text.string.contains("topic.rtf"))
            #expect(try String(contentsOf: blocked, encoding: .utf8) == "重なる")
            await view.loading?.value
            #expect(view.graph?.branch == "refs/heads/main")

            // 裏のタブで編集中のファイルを、切り替えで差し替えない。
            try sendEditorKeys("gt\r", in: window)
            try await waitFor { list.fileEditor != nil }
            window.sendEvent(try editorKeyEvent("\t", .control, "\t", in: window))
            try #require(browser.activePane === pane)
            try sendEditorKeys("B", in: window)
            #expect(!pane.isOperating && pane.switchPanel == nil)
            #expect(try status(pane) == "ブランチの切り替えの前に、対象の作業ツリーのエディターを閉じてください")
        }
    }

    @Test func switchButtonCreatesATrackingBranch() async throws {
        try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
            let root = try prepare(browser.activePane)
            try addTopic(root)
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/feature/remote-only", "topic")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let button = "[...document.querySelectorAll('#history-refs .switch')].find(b => b.ariaLabel.startsWith('origin/feature'))"
            // 合成クリックでは始めない。
            _ = try await view.web.evaluateJavaScript("\(button).click()")
            #expect(!pane.isOperating)
            #expect(try await view.web.evaluateJavaScript(
                "[...document.querySelectorAll('#history-refs .switch')].map(b => b.ariaLabel).join()") as? String
                == "topic へ切り替える,origin/feature/remote-only へ切り替える")
            let value = try await view.web.evaluateJavaScript(
                "(() => { const r = \(button).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()")
            let xy = try #require(value as? [Double])
            let web = view.web
            let point = NSPoint(x: xy[0], y: web.isFlipped ? xy[1] : web.bounds.height - xy[1])
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: web.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
            }
            try await waitFor { pane.switchPanel != nil }
            let panel = try #require(pane.switchPanel)
            #expect(panel.destination.stringValue == "feature/remote-only")
            #expect(panel.notes.map(\.stringValue) == ["origin/feature/remote-only を追跡するローカルのブランチを作ります。"])
            try capture(pane.view, name: "switch-remote")
            for size in [window.contentMinSize, NSSize(width: 1200, height: 700)] {
                window.setContentSize(size)
                window.contentView?.layoutSubtreeIfNeeded()
                #expect(panel.bounds.contains(panel.panel) && panel.panel.contains(panel.approve.frame))
                #expect(panel.notes.allSatisfy { $0.frame.minY >= panel.approve.frame.maxY })
            }
            panel.approve.performClick(nil)
            try await waitFor { !pane.isOperating }
            await view.loading?.value
            #expect(view.graph?.branch == "refs/heads/feature/remote-only", "\(pane.statusMessage)")
            #expect(view.graph?.refs.first { $0.ref == "refs/heads/feature/remote-only" }?.upstream
                == "refs/remotes/origin/feature/remote-only")
        }
    }
}
