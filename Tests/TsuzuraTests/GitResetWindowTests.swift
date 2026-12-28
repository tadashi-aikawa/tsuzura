import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitResetWindowTests {
    private func capture(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TSUZURA_RESET_CAPTURE"] else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try #require(bitmap.representation(using: .tiff, properties: [:]))
        try image.write(to: URL(fileURLWithPath: path).appending(component: name + ".tiff"))
    }

    @Test(arguments: GitReset.Mode.allCases)
    func resetFromGraph(_ mode: GitReset.Mode) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "new.txt")
            try Data("追加".utf8).write(to: file)
            try git(root, "add", "new.txt")
            try git(root, "commit", "-qm", "追加")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try sendEditorKeys("r", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.resetPanel == nil)
            try sendEditorKeys("Jvr", in: window)
            #expect(pane.resetPanel == nil)
            try sendEditorKeys("\u{1b}r", in: window)
            try await waitFor { pane.resetPanel != nil }
            #expect(pane.resetPanel?.mode == .mixed && pane.resetPanel?.cancel.keyboardFocus == true)
            try sendEditorKeys("\r", in: window)
            #expect(pane.resetPanel == nil)
            let menu = view.commitMenu()
            let item = try #require(menu.item(withTitle: "ここへリセット…"))
            try #require(item.isEnabled)
            menu.performActionForItem(at: menu.index(of: item))
            try await waitFor { pane.resetPanel != nil }
            let panel = try #require(pane.resetPanel)
            let hash = panel.plan.target.hash
            if mode == .mixed { try capture(panel, name: "mixed") }
            if mode == .soft { try sendEditorKeys("j", in: window) }
            if mode == .hard {
                try sendEditorKeys("jj\t\r", in: window)
                let warning = try #require(panel.confirmation)
                try capture(panel, name: "hard-clean")
                #expect(warning.warning != nil && warning.cancel.keyboardFocus)
                #expect(warning.notes.contains { $0.stringValue.contains("変更はありません") })
                window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
                let doubleClick = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 2, pressure: 1))
                warning.restore.mouseDown(with: doubleClick)
                #expect(panel.confirmation === warning)
                try sendEditorKeys("\u{1b}", in: window)
                #expect(panel.confirmation == nil && panel.cancel.keyboardFocus)
                try sendEditorKeys("\t\r\r", in: window)
                #expect(panel.confirmation == nil && panel.cancel.keyboardFocus)
                try sendEditorKeys("\t\r", in: window)
                #expect(panel.confirmation?.cancel.keyboardFocus == true)
            }
            #expect(panel.mode == mode)
            try sendEditorKeys("\t\r", in: window)
            try await waitFor { !pane.isOperating && view.graph?.head == hash }
            #expect(pane.resetPanel == nil)
            #expect(view.state.selection == (mode == .hard ? .commit(hash) : .uncommitted))
            #expect(FileManager.default.fileExists(atPath: file.path) == (mode != .hard))
        }
    }

    @Test func hardRefusesAnEditorInAnotherTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let list = browser.activePane
            let root = try repository(list)
            let file = root.appending(path: "0.txt")
            try Data("開く内容".utf8).write(to: file)
            try git(root, "commit", "-qam", "変更")
            let view = try await openGraph(browser, window)
            let head = view.graph?.head
            let pane = browser.activePane
            var failure: NSAlert?
            pane.showSyncFailure = { alert, _ in failure = alert }
            try sendEditorKeys("gt\r", in: window)
            try await waitFor { list.fileEditor != nil }
            window.sendEvent(try editorKeyEvent("\t", .control, "\t", in: window))
            try #require(browser.activePane === pane)
            await view.loading?.value
            try sendEditorKeys("Jr", in: window)
            try await waitFor { pane.resetPanel != nil }
            try sendEditorKeys("jj\t\r\t\r", in: window)
            try await waitFor { !pane.isOperating && failure != nil }
            let text = try #require((failure?.accessoryView as? NSScrollView)?.documentView as? NSTextView)
            #expect(text.string.contains("エディターを閉じてください"))
            #expect(view.graph?.head == head)
            #expect(try String(contentsOf: file, encoding: .utf8) == "開く内容")
        }
    }

    @Test func stageChangesBeforeConfirmation() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let head = view.graph?.head
            try sendEditorKeys("Jr", in: window)
            try await waitFor { pane.resetPanel != nil }
            let panel = try #require(pane.resetPanel)
            let file = root.appending(path: "new.txt")
            try Data("ステージ".utf8).write(to: file)
            try git(root, "add", "new.txt")
            try Data("作業中".utf8).write(to: file)
            try sendEditorKeys("\t\r", in: window)
            try await waitFor { pane.resetPanel != nil && pane.resetPanel !== panel }
            let changed = try #require(pane.resetPanel)
            try capture(changed, name: "blocked")
            #expect(!changed.approve.isEnabled && changed.mode == .mixed)
            #expect(changed.plan.unsafeMixed == ["new.txt"])
            try sendEditorKeys("jj\t\r", in: window)
            let warning = try #require(changed.confirmation)
            try capture(changed, name: "hard")
            #expect(warning.notes.contains { $0.stringValue.contains("ゴミ箱に移さず削除") })
            warning.cancel.performClick(nil)
            try sendEditorKeys("\u{1b}", in: window)
            #expect(view.graph?.head == head && pane.resetPanel == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == "作業中")
        }
    }
}
