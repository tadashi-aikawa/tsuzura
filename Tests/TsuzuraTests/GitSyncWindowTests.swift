import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
struct GitSyncWindowTests {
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

    @Test func syncFromBranchList() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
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

            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            var prompts: [String] = []
            var confirm = false
            var fail = false
            var executions = 0
            pane.syncPrompt = { alert, _ in
                prompts.append(alert.messageText)
                if alert.buttons.count == 2 {
                    #expect(alert.buttons[0].title == "キャンセル")
                    #expect(alert.buttons[1].keyEquivalent.isEmpty)
                }
                if alert.buttons.last?.title.contains("件をpush") == true {
                    let text = ((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)?.string
                    #expect(text?.contains("local1") == true && text?.contains("local2") == true)
                    #expect(alert.informativeText.contains("origin/main"))
                }
                return confirm ? .alertSecondButtonReturn : .alertFirstButtonReturn
            }
            pane.executeSync = { plan in
                executions += 1
                return try await plan.execute(using: GitTransport(ssh: fail ? "/usr/bin/false" : "/bin/sh '\(ssh.path)'"))
            }
            @MainActor func request(_ action: GitSync.Action) async throws {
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
                let xy = try #require(center as? [Double])
                let web = view.web
                let point = NSPoint(x: xy[0], y: web.isFlipped ? xy[1] : web.bounds.height - xy[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: web.convert(point, to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
                }
                try await waitFor { pane.isOperating }
                try await waitFor { !pane.isOperating }
                await view.loading?.value
            }
            // 合成クリックで実行しない。
            _ = try await view.web.evaluateJavaScript("document.querySelector('.fetch').click()")
            #expect(!pane.isOperating)
            try await request(.fetch)
            #expect(executions == 0)
            confirm = true
            try await request(.fetch)
            #expect(try status(pane) == "fetchしました")
            #expect(prompts.count == 2)
            fail = true
            for action in [GitSync.Action.fetch, .pull] {
                try await request(action)
                #expect(prompts.last == action.rawValue + "できませんでした")
            }
            fail = false
            try await request(.pull)
            #expect(try status(pane) == "pullしました")
            #expect(prompts.count == 4)
            #expect(FileManager.default.fileExists(atPath: root.appending(component: "incoming").path))
            try git(root, "commit", "--allow-empty", "-qm", "local1")
            try git(root, "commit", "--allow-empty", "-qm", "local2")
            view.reload()
            await view.loading?.value
            confirm = false
            try await request(.push)
            #expect(executions == 4)
            confirm = true
            fail = true
            try await request(.push)
            #expect(prompts.last == "pushできませんでした")
            fail = false
            try await request(.push)
            #expect(try status(pane) == "2件をpushしました")
            #expect(prompts.filter { $0.contains("送信先") }.count == 3)
            #expect(view.graph?.refs.first { $0.ref == "refs/remotes/origin/main" }?.hash == view.graph?.head)
        }
    }
}
