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
            var failures: [NSAlert] = []
            var fail = false
            var executions = 0
            pane.showSyncFailure = { alert, _ in failures.append(alert) }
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
            #expect(executions == 1)
            #expect(try status(pane) == "fetchしました")
            #expect(failures.isEmpty)
            fail = true
            for action in [GitSync.Action.fetch, .pull] {
                try await request(action)
                #expect(failures.last?.messageText == action.rawValue + "できませんでした")
            }
            fail = false
            try await request(.pull)
            #expect(try status(pane) == "pullしました")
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
            try await request(.push)
            #expect(executions == 5)
            let alert = try #require(failures.last)
            #expect(alert.messageText == "pushできませんでした")
            let text = try #require((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)
            #expect(text.string.contains("hook-stdout"))
            #expect(text.string.contains("hook-stderr"))
            try git(root, "-C", origin.path, "merge-base", "--is-ancestor", "main", before)
            try git(root, "config", "core.hooksPath", "/dev/null")
            try await request(.push)
            #expect(executions == 6)
            #expect(try status(pane) == "2件をpushしました")
            #expect(failures.count == 3)
            #expect(view.graph?.refs.first { $0.ref == "refs/remotes/origin/main" }?.hash == view.graph?.head)
        }
    }
}
