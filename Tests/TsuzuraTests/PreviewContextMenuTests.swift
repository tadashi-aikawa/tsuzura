import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor struct PreviewContextMenuTests {
    private struct Recent: RecentFileSearching {
        func search(in home: URL, since cutoff: Date) async -> [RecentFile] {
            [RecentFile(path: home.appending(component: "target.txt").path, modificationDate: Date(), kind: .file)]
        }
    }

    @Test(arguments: ["f", "F", "r", "e", "z", "i", "/", "c", "o"])
    func previewCopyPreservesInput(_ key: String) async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", window: host, pasteboard: board,
                              recentFileSearch: Recent()) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            let file = root.appending(component: "target.txt")
            try Data("text needle".utf8).write(to: file)
            pane.operations.editorHistory.record(file.path)
            if key == "F" {
                let tool = root.appending(component: "rg-fixture")
                let script = #"""
                #!/bin/sh
                echo '{"type":"match","data":{"path":{"text":"./target.txt"},"lines":{"text":"text needle"},"line_number":1,"absolute_offset":0,"submatches":[{"start":5,"end":11}]}}'
                """#
                try Data(script.utf8).write(to: tool)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
                pane.grepCommand = tool.path
            }
            try sendEditorKeys(key, in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            try #require(field.isFieldEditor)
            // z とパス入力ではフォルダ候補がないときに一覧の本文が残る。
            let query = key == "F" ? "needle" : key == "/" ? "0" : "target"
            field.insertText(query, replacementRange: field.selectedRange())
            let candidate = ["f", "F", "r", "e"].contains(key)
            if candidate { try await waitFor { pane.selectedLocationPreview?.entry.path == file.path } }
            let original = field.string, selection = field.selectedRange()
            let source = try await previewSource(browser.preview)
            try #require(source == (candidate ? "text needle" : "text"))
            let web = try #require(browser.preview.webPreview)
            window.contentView?.layoutSubtreeIfNeeded()
            try await web.runScript("""
                await coloring;
                const node = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT).nextNode();
                getSelection().setBaseAndExtent(node, 1, node, 3);
                """, arguments: [:])
            let point = try await gitMousePoint("pre.source", in: web)
            for control in [false, true] {
                try host.rightClick(at: point, control: control)
                let menu = try await host.clickedMenu()
                #expect(menu.items[0].keyEquivalent.isEmpty && menu.items[0].isEnabled)
                if control {
                    try menu.choose("コピー")
                    try await waitFor { !pane.operations.isCopyPending }
                    #expect(board.string(forType: .string) == "ex")
                }
                #expect(window.firstResponder === field && field.string == original && field.selectedRange() == selection)
                if candidate { #expect(pane.selectedLocationPreview?.entry.path == file.path) }
            }
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func gitChangePreviewLeavesPickerFocused() async throws {
        let host = MenuWindow()
        try await withBrowser(fixtureExtension: "txt", window: host) { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try Data("changed".utf8).write(to: root.appending(component: "0.txt"))
            try sendEditorKeys("gs", in: window)
            try await waitFor { browser.preview.changePage?.isHidden == false }
            let web = try #require(browser.preview.changePage)
            let field = try #require(window.firstResponder as? NSTextView)
            window.contentView?.layoutSubtreeIfNeeded()
            let point = try await gitMousePoint(".body", in: web)
            for control in [false, true] {
                try host.rightClick(at: point, control: control)
                await host.expectNoMenu()
                #expect(window.firstResponder === field && pane.isChoosingLocation)
            }
        }
    }

    @Test func markdownEditorKeepsFocusAndDoesNotAdvertiseListCopy() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "md", window: host, pasteboard: board) { browser, window in
            let pane = browser.activePane
            try sendEditorKeys("l", in: window)
            try await waitFor { pane.fileEditor != nil }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            window.contentView?.layoutSubtreeIfNeeded()
            try await web.runScript("getSelection().selectAllChildren(document.querySelector('p'))", arguments: [:])
            host.checkMainQueueDuringMenu()
            try await host.rightClick(at: gitMousePoint("p", in: web))
            let menu = try await host.clickedMenu()
            #expect(menu.items[0].keyEquivalent.isEmpty)
            try menu.choose("コピー")
            try await waitFor { !pane.operations.isCopyPending }
            #expect(board.string(forType: .string) == "text")
            #expect(window.firstResponder === pane.fileEditor?.textView)
        }
    }

    @Test(arguments: [false, true])
    func keyBeforePreviewMenuCancelsDisplay(afterPreparation: Bool) async throws {
        let host = MenuWindow()
        try await withBrowser(fixtureExtension: "txt", window: host) { browser, window in
            // 最終行で j を入力し、本文の切り替えによるキャンセルと区別する。
            try sendEditorKeys("G", in: window)
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.webPreview)
            window.contentView?.layoutSubtreeIfNeeded()
            try await host.interruptMenu(at: gitMousePoint("pre.source", in: web), afterPreparation: afterPreparation)
            await host.expectNoMenu()
            #expect(!web.isHidden && window.firstResponder === browser.activePane.table)
        }
    }

    @Test(arguments: ["txt", "swift", "md"])
    func copyOnlySelectedText(_ ext: String) async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: ext, window: host, pasteboard: board) { browser, window in
            let pane = browser.activePane
            try sendEditorKeys("v", in: window)
            let row = pane.table.selectedRow
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.webPreview)
            window.contentView?.layoutSubtreeIfNeeded()
            try await web.runScript("await coloring", arguments: [:])
            let point = try await gitMousePoint(ext == "md" ? "p" : "pre.source", in: web)
            try host.rightClick(at: point)
            let empty = try await host.clickedMenu()
            #expect(empty.commandTitles == ["コピー"])
            #expect(!empty.items[0].isEnabled && empty.items[0].keyEquivalent == "c")
            try await web.runScript("""
                const node = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT).nextNode();
                getSelection().setBaseAndExtent(node, 1, node, 3);
                """, arguments: [:])
            let key = try editorKeyEvent("j", [], "j", in: window)
            host.duringMenu = { window.sendEvent(key) }
            try host.rightClick(at: point, control: true)
            let selected = try await host.clickedMenu()
            #expect(selected.commandTitles == ["コピー"] && selected.items[0].keyEquivalentModifierMask == .command)
            try selected.choose("コピー")
            try await waitFor { board.string(forType: .string) == "ex" }
            #expect(try await web.evaluateJavaScript("getSelection().toString()") as? String == "ex")
            #expect(window.firstResponder === pane.table && pane.table.selectedRow == row)
            #expect(try status(pane).contains("選択モード　1件"))
            #expect(host.standardMenuEvents == 0)
            try await web.runScript("getSelection().removeAllRanges()", arguments: [:])
            let change = board.changeCount
            try selected.choose("コピー")
            try await waitFor { !pane.operations.isCopyPending }
            #expect(board.changeCount == change)
            #expect(try status(pane).contains("選択モード　1件"))
        }
    }

    @Test func plainTextFallbackHasOnlyCopy() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", window: host, pasteboard: board) { browser, window in
            let pane = browser.activePane, preview = browser.preview
            _ = try await previewSource(preview)
            let web = try #require(preview.webPreview)
            try await web.runScript("renderSource = () => { throw Error('fixture') }", arguments: [:])
            try sendEditorKeys("j", in: window)
            _ = try await previewSource(preview)
            window.contentView?.layoutSubtreeIfNeeded()
            let scroll = try #require(preview.view.subviews.compactMap { $0 as? NSScrollView }.first { !$0.isHidden })
            let view = try #require(scroll.documentView as? NSTextView)
            view.setSelectedRange(NSRange(1..<3))
            try host.rightClick(at: view.convert(NSPoint(x: 8, y: 8), to: nil))
            let menu = try await host.clickedMenu()
            #expect(menu.commandTitles == ["コピー"] && host.standardMenuEvents == 0)
            try menu.choose("コピー")
            #expect(board.string(forType: .string) == "ex" && window.firstResponder === pane.table)
        }
    }

    @Test func markdownOpensOnlyCheckedLinksAndRejectsOldMenus() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(window: host, pasteboard: board) { browser, window in
            let pane = browser.activePane
            var opened: [URL] = []
            pane.openExternally = { opened.append($0) }
            let file = URL(filePath: pane.directoryPath).appending(component: "links.md")
            let url = "https://example.invalid/path?q=a%20b#test"
            try Data("""
                [**表示名**](\(url))

                <a href="file:///tmp/test">file</a>
                <a href="javascript:alert(1)">js</a>
                <a href="tsuzura://edit">app</a>
                <a href="https://user@example.invalid/">user</a>
                <a href="https:///path">host</a>
                <a href="note.md">relative</a>
                """.utf8).write(to: file)
            pane.open(path: file.path)
            try await waitFor { pane.previewEntry?.url == file }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(try await web.evaluateJavaScript("document.querySelectorAll('a[href]').length") as? Int == 0)
            try await host.rightClick(at: gitMousePoint("a strong", in: web))
            let menu = try await host.clickedMenu()
            #expect(menu.commandTitles == ["コピー", "リンクを開く", "リンクをコピー"])
            #expect(menu.items.dropFirst().allSatisfy { $0.keyEquivalent.isEmpty })
            try menu.choose("リンクをコピー")
            #expect(board.string(forType: .string) == url && opened.isEmpty)
            try menu.choose("リンクを開く")
            #expect(opened.map(\.absoluteString) == [url])
            for index in 1...6 {
                try await host.rightClick(at: gitMousePoint("p:last-child a:nth-of-type(\(index))", in: web))
                let rejected = try await host.clickedMenu()
                #expect(rejected.commandTitles == ["コピー"])
            }
            browser.preview.update(nil)
            try menu.choose("リンクを開く")
            #expect(opened.count == 1)
            #expect(host.standardMenuEvents == 0 && window.firstResponder === pane.table)
        }
    }
}
