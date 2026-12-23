import AppKit
import Testing
@testable import TsuzuraCore
@testable import Tsuzura

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor
struct GitRepositoryPickerTests {
    @Test func gitRepositoryPickerOpensLinkedWorktreeAndReturnsWithoutCreatingListingTabs() async throws {
        let defaults = MemoryDefaults()
        try await withBrowser(defaults: defaults) { browser, window in
            let listing = browser.activePane
            let root = try repository(listing)
            let parent = root.appending(component: "repos", directoryHint: .isDirectory)
            let linked = parent.appending(component: "other", directoryHint: .isDirectory)
            try git(root, "worktree", "add", "-q", "-b", "other", linked.path)
            listing.operations.gitRepositoryParents = [parent]
            let graph = try await openGraph(browser, window)
            let selection = graph.state.selection
            // 検索結果が届く前の Enter も有効。
            try sendEditorKeys("gz\r", in: window)
            try await waitFor { browser.activePane.gitView?.reader.root.path == linked.path }
            let second = try #require(browser.activePane.gitView)
            #expect(browser.panes.count == 3 && browser.panes.first === listing)
            await second.loading?.value
            try sendEditorKeys("gz\r", in: window)
            try await waitFor { browser.activePane.gitView === graph }
            #expect(window.firstResponder === graph && graph.state.selection == selection)
            #expect(browser.panes.count == 3)
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitViewHistoryKey) as? [String] == [root.path, linked.path])

            try sendEditorKeys("gTgz", in: window)
            try #require(browser.activePane === listing)
            let input = try #require(window.firstResponder as? NSTextView)
            input.insertText("other", replacementRange: input.selectedRange())
            try await waitFor { listing.selectedLocationPreview?.entry.path == linked.path }
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.gitView === second }
            #expect(browser.panes.count == 3 && listing.directoryPath == root.path)
            try sendEditorKeys("gtgl", in: window)
            try await waitFor { browser.panes.count == 4 }
            #expect(browser.activePane.gitView !== graph && browser.activePane.directoryPath == root.path)
        }
    }

    @Test func gitRepositoryPickerPreservesDirtyEditorInGitTabAndCancelsQueuedEnter() async throws {
        try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            try Data("text2".utf8).write(to: root.appending(component: "0.txt"))
            let graph = try await openGraph(browser, window)
            try await waitFor { graph.state.selectedPath == "0.txt" }
            let source = browser.activePane
            try sendEditorKeys("\r", in: window)
            try await waitFor { source.fileEditor != nil }
            let editor = try #require(source.fileEditor)
            try sendEditorKeys("x", in: window)
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("g\r\u{1b}", in: window)
            #expect(!source.isChoosingLocation && window.firstResponder === editor.textView)
            let prefix = try editorKeyEvent("j", .command, "j", in: window)
            try #require(window.performKeyEquivalent(with: prefix))
            try sendEditorKeys("g", in: window)
            try await waitFor { source.selectedLocationPreview?.entry.path == root.path }
            #expect(browser.panes.count == 2)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.panes.count == 3 }
            #expect(browser.activePane.gitView != nil && browser.activePane.fileEditor == nil)
            #expect(source.fileEditor === editor && source.editorDirty && editor.model.text == "ext2")
        }
    }

    @Test func gitRepositoryPickerIncludesClosedTabsInQuickReturnAndMovement() async throws {
        try await withBrowser { browser, window in
            let listing = browser.activePane
            let parent = URL(filePath: listing.directoryPath, directoryHint: .isDirectory)
            listing.operations.gitRepositoryParents = [parent]
            for name in ["alpha", "bravo", "charlie"] {
                let target = parent.appending(component: name, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                try git(target, "init", "-q", "-b", "main")
                try sendEditorKeys("gz", in: window)
                let input = try #require(window.firstResponder as? NSTextView)
                input.insertText(name, replacementRange: input.selectedRange())
                input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                try await waitFor { browser.activePane.directoryPath == target.path }
            }
            try sendEditorKeys("q", in: window)
            #expect(browser.activePane.directoryPath.hasSuffix("/bravo"))
            try sendEditorKeys("gz\r", in: window)
            try await waitFor { browser.activePane.directoryPath.hasSuffix("/charlie") }
            #expect(browser.panes.count == 4)

            // 一覧から先に見えるのは bravo と alpha。履歴の2番目には閉じた charlie が入る。
            try sendEditorKeys("qgtgz", in: window)
            try #require(browser.activePane === listing)
            let input = try #require(window.firstResponder as? NSTextView)
            input.doCommand(by: #selector(NSResponder.moveDown(_:)))
            input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { browser.activePane.directoryPath.hasSuffix("/charlie") }
            #expect(browser.panes.count == 4)
        }
    }

    @Test func gitRepositoryPickerQueuesMovementBeforeEnterAndShowsParentErrors() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            for name in ["first", "second"] {
                let target = root.appending(component: name, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                try git(target, "init", "-q", "-b", "main")
            }
            pane.operations.gitRepositoryParents = [root, root.appending(component: "missing")]
            try sendEditorKeys("gz", in: window)
            let input = try #require(window.firstResponder as? NSTextView)
            input.doCommand(by: #selector(NSResponder.moveDown(_:)))
            input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { browser.activePane.gitView != nil }
            #expect(browser.activePane.directoryPath == root.path + "/second")
            try sendEditorKeys("gz", in: window)
            let filter = try #require(window.firstResponder as? NSTextView)
            filter.insertText("absent", replacementRange: filter.selectedRange())
            try await waitFor { (try? status(browser.activePane).contains("親フォルダを読めません")) == true }
            #expect(try status(browser.activePane).contains("一致するリポジトリがありません"))
        }
    }

    @Test func gitRepositoryPickerRestoresHistoryAndCancelsWhenQueryChanges() async throws {
        let defaults = MemoryDefaults()
        try await withBrowser { setup, _ in
            let root = try repository(setup.activePane)
            defaults.set([root.path], forKey: BrowserWindowController.gitViewHistoryKey)
            try await withBrowser(defaults: defaults) { browser, window in
                let pane = browser.activePane
                try sendEditorKeys("gz\r", in: window)
                let editor = try #require(window.firstResponder as? NSTextView)
                editor.insertText("missing", replacementRange: editor.selectedRange())
                try await waitFor { (try? status(pane)) == "一致するリポジトリがありません" }
                #expect(browser.panes.count == 1)
                editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try await waitFor { pane.selectedLocationPreview?.entry.path == root.path }
                try sendEditorKeys("\r", in: window)
                try await waitFor { browser.activePane.gitView?.reader.root.path == root.path }
                #expect(browser.panes.count == 2)
            }
        }
    }
}
