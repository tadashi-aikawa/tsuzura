import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
func gitMousePoint(_ selector: String, in web: WKWebView) async throws -> NSPoint {
    let value = try await web.callAsyncJavaScript("""
        const el = document.querySelector(selector);
        el.scrollIntoView({block: 'nearest'});
        const r = el.getBoundingClientRect();
        return [r.x + r.width / 2, r.y + r.height / 2];
        """, arguments: ["selector": selector], in: nil, contentWorld: .defaultClient)
    let xy = try #require(value as? [Double])
    return web.convert(NSPoint(x: xy[0], y: web.isFlipped ? xy[1] : web.bounds.height - xy[1]), to: nil)
}

@MainActor
private func clickTree(_ selector: String, in git: GitView, clicks: ClosedRange<Int> = 1...1) async throws {
    await git.diffLoading?.value
    let web = git.diff
    let window = try #require(web.window)
    let point = try await gitMousePoint(selector, in: web)
    for count in clicks {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: count, clickCount: count, pressure: 1))
            if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
        }
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitMouseTests {
    @Test(arguments: [".toggleAll", ".file .stage-mark", ".dir .stage-mark"])
    func doubleClickStagesPartialFileOnlyOnce(selector: String) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try FileManager.default.createDirectory(at: root.appending(path: "dir"), withIntermediateDirectories: false)
            let file = root.appending(path: "dir/a")
            try Data("old".utf8).write(to: file)
            try git(root, "add", "dir/a")
            try Data("new".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            #expect(view.state.file?.stage == .partial)
            view.requestPush()
            #expect(!view.statusMessage.isEmpty)
            try await clickTree(selector, in: view, clicks: 1...2)
            try await waitFor { !pane.isOperating && view.state.file?.stage != .partial }
            #expect(view.state.file?.stage == .staged && view.statusMessage.isEmpty)
            #expect(pane.fileEditor == nil)
        }
    }

    @Test(arguments: [".toggleAll", ".file .stage-mark"])
    func refreshKeepsControlsVisibleButRejectsStaging(selector: String) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("text".utf8).write(to: root.appending(path: "a.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let version = try #require(view.treeRevision)
            try await view.diff.runScript("""
                const controls = gitDiff.controls;
                globalThis.dimmed = false;
                gitDiff.controls = value => {
                    if (!value.toggleAll || !value.discard) globalThis.dimmed = true;
                    controls(value);
                };
                """, arguments: [:])
            view.reload(automatically: true)
            let button = selector == ".toggleAll" ? "toggleAll" : "toggle"
            view.handleDiffAction(["version": version, "treeAction": button, "index": 0, "detail": 1])
            #expect(browser.activePane.statusMessage == "一覧の更新後にもう一度クリックしてください")
            await view.loading?.value
            await view.diffLoading?.value
            #expect(view.state.file?.stage == .unstaged)
            let dimmed = try await view.diff.callAsyncJavaScript("return globalThis.dimmed", arguments: [:],
                                                                in: nil, contentWorld: .defaultClient)
            #expect(dimmed as? Bool == false)
            try await clickTree(selector, in: view, clicks: 2...2)
            try await waitFor { !browser.activePane.isOperating && view.state.file?.stage == .staged }
        }
    }

    @Test func doubleClickWaitsForAutomaticRefreshToOpenFile() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("text".utf8).write(to: root.appending(path: "a.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let version = try #require(view.treeRevision)
            view.reload(automatically: true)
            try #require(view.isReadingFileList)
            view.handleDiffAction(["version": version, "treeAction": "open", "index": 0])
            try await waitFor { browser.activePane.fileEditor != nil }
            #expect(browser.activePane.fileEditor?.model.text == "text")
        }
    }

    @Test func cancelConfirmsDraftAndReturnsToTheEditor() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("text".utf8).write(to: root.appending(path: "a.txt"))
            try git(root, "add", "a.txt")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try sendEditorKeys("c", in: window)
            let empty = try #require(pane.commitPanel)
            empty.cancel.performClick(nil)
            #expect(pane.commitPanel == nil && window.firstResponder === view)
            try sendEditorKeys("c", in: window)
            let panel = try #require(pane.commitPanel)
            panel.layoutSubtreeIfNeeded()
            #expect(panel.commit.frame.minX - panel.cancel.frame.maxX > 100)
            panel.editor.textView.insertText("件名", replacementRange: NSRange(location: NSNotFound, length: 0))
            panel.cancel.performClick(nil)
            let confirm = try #require(panel.discardMessage)
            #expect(pane.commitPanel === panel && window.firstResponder === confirm)
            try sendEditorKeys("\u{1b}", in: window)
            #expect(panel.discardMessage == nil && window.firstResponder === panel.editor.textView)
            window.sendEvent(try editorKeyEvent("\u{1b}", [], "\u{1b}", isARepeat: true, in: window))
            #expect(panel.editor.model.mode == .insert)
            #expect(panel.editor.model.text == "件名")
            try sendEditorKeys("\u{1b}", in: window)
            #expect(panel.editor.model.mode == .normal)
            try sendEditorKeys(":w\r", in: window)
            panel.cancel.performClick(nil)
            try #require(panel.discardMessage != nil)
            try sendEditorKeys("\r", in: window)
            #expect(pane.commitPanel == nil && window.firstResponder === view)
            #expect(view.state.file?.stage == .staged)
        }
    }

    @Test func partialMarkFollowsVisibleSideAndControlsStayOutsideScroll() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "a.txt")
            try Data("old".utf8).write(to: file)
            try git(root, "add", "a.txt")
            try Data("new".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let web = view.diff
            #expect(try await web.evaluateJavaScript("document.querySelector('.toggleAll .stage-mark').className") as? String == "stage-mark partial")
            try sendEditorKeys("m", in: window)
            await view.diffLoading?.value
            let mark = ".file .stage-mark"
            let hit = try await web.evaluateJavaScript("""
                [...document.querySelectorAll('.tree .stage-mark')].every(mark => {
                    const row = mark.parentElement.getBoundingClientRect();
                    const r = mark.getBoundingClientRect();
                    return [row.top + 1, row.bottom - 1].every(y => document.elementFromPoint(r.x + r.width / 2, y) === mark);
                })
                """)
            #expect(hit as? Bool == true)
            #expect(try await web.evaluateJavaScript("document.querySelector('.file .stage-mark').title") as? String == "アンステージ (Space)")
            try await clickTree(mark, in: view)
            try await waitFor { !browser.activePane.isOperating && view.state.file?.stage == .unstaged }
            let repo = try #require(view.graph?.syncRepository)
            let operations = browser.activePane.operations
            try #require(operations.reserve(repo))
            defer { operations.finishSync(repo, pullStarted: false, checkout: false, refresh: false) }
            #expect(try await web.evaluateJavaScript("document.querySelector('.toggleAll').disabled") as? Bool == true)
            try await clickTree(mark, in: view)
            #expect(try await web.evaluateJavaScript("document.querySelector('.file .stage-mark').ariaDisabled") as? String == "true")
            #expect(view.state.file?.stage == .unstaged)
            let fits = try await web.evaluateJavaScript("""
                (() => {
                  const side = document.querySelector('.side');
                  const scroll = side.querySelector('.side-scroll');
                  const all = side.querySelector('.toggleAll'), actions = side.querySelector('.stage-actions');
                  const gap = actions.querySelector('.commit').getBoundingClientRect().left
                    - actions.querySelector('.discard').getBoundingClientRect().right;
                  side.style.height = '64px';
                  const small = !all.offsetHeight && !actions.offsetHeight && scroll.clientHeight >= 26;
                  const visible = (w, h) => {
                    side.style.width = w + 'px';
                    side.style.height = h + 'px';
                    return !!all.offsetHeight && !!actions.offsetHeight;
                  };
                  const thresholds = !visible(300, 136) && visible(300, 137)
                    && !visible(160, 164) && visible(160, 165);
                  side.style.width = '';
                  side.style.height = '';
                  return small && thresholds && gap > 100 && all.offsetHeight > 0 && actions.offsetHeight > 0
                    && !scroll.contains(all) && !scroll.contains(actions);
                })()
                """)
            #expect(fits as? Bool == true)
        }
    }

    @Test func stageMarksTargetTheClickedRowWithoutSelectingOrFolding() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try FileManager.default.createDirectory(at: root.appending(path: "dir"), withIntermediateDirectories: false)
            for name in ["dir/a", "dir/b", "other"] {
                try Data(name.utf8).write(to: root.appending(path: name))
            }
            let git = try await openGraph(browser, window)
            await git.diffLoading?.value
            let web = git.diff
            #expect(try await web.evaluateJavaScript("document.querySelector('.commit').disabled") as? Bool == true)
            try await clickTree(".file[data-index='1'] .stage-mark", in: git)
            try await waitFor { git.state.files[1].stage == .staged }
            #expect(git.state.selectedPath == "dir/a" && window.firstResponder === git)
            #expect(try await web.evaluateJavaScript("document.querySelector('.toggleAll .stage-mark').className") as? String == "stage-mark partial")
            try sendEditorKeys("G", in: window)
            try await clickTree(".dir .stage-mark", in: git)
            try await waitFor { git.state.files[0].stage == .staged }
            #expect(git.state.selectedPath == "other" && git.state.files[2].stage == .unstaged)
            #expect(try await web.evaluateJavaScript("document.querySelector('details').open") as? Bool == true)
            try await clickTree(".toggleAll", in: git)
            try await waitFor { git.state.files.allSatisfy { $0.stage == .staged } && !browser.activePane.isOperating }
            #expect(try await web.evaluateJavaScript("document.querySelector('.discard').disabled") as? Bool == true)
            try await clickTree(".toggleAll", in: git)
            try await waitFor { git.state.files.allSatisfy { $0.stage == .unstaged } && !browser.activePane.isOperating }
            try await clickTree(".dir", in: git)
            try await waitFor { git.state.activeFolder != nil }
            try await clickTree(".discard", in: git)
            try await waitFor { browser.activePane.discardPanel != nil }
            #expect(try await web.evaluateJavaScript("document.querySelector('.toggleAll').disabled") as? Bool == true)
            browser.activePane.discardPanel?.cancel.performClick(nil)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "dir/a").path))
            #expect(window.firstResponder === git)
        }
    }

    @Test func doubleClickAndCommitWithMouse() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "config", "user.name", "テスト")
            try git(root, "config", "user.email", "test@example.invalid")
            try git(root, "config", "core.hooksPath", "/dev/null")
            try git(root, "config", "commit.gpgSign", "false")
            try Data("first".utf8).write(to: root.appending(path: "a.txt"))
            try Data("second".utf8).write(to: root.appending(path: "b.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try await clickTree(".file[data-index='1'] .name", in: view, clicks: 1...2)
            try await waitFor { pane.fileEditor != nil }
            #expect(pane.fileEditor?.model.text == "second")
            try sendEditorKeys("ZQ", in: window)
            await view.loading?.value
            try await clickTree(".toggleAll", in: view)
            try await waitFor { !pane.isOperating && view.state.file?.stage == .staged }
            try await clickTree(".commit", in: view)
            try await waitFor { pane.commitPanel != nil }
            let panel = try #require(pane.commitPanel)
            #expect(!panel.commit.isEnabled)
            panel.editor.textView.insertText("件名", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(panel.commit.isEnabled)
            panel.commit.performClick(nil)
            try await waitFor { pane.commitPanel == nil && view.graph?.commits.first?.subject == "件名" }
            await view.diffLoading?.value
            #expect(window.firstResponder === view)
            #expect(try await view.diff.evaluateJavaScript("!!document.querySelector('.toggleAll, .stage-actions')") as? Bool == false)
        }
    }
}
