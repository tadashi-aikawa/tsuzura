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

    // 非表示ウィンドウではAppKitがクリックを配送しないので、WebKitのマウスイベントから通す。
    private func click(_ selector: String, in web: WebPreview, dragging: Bool = false,
                       modifiers: NSEvent.ModifierFlags = []) async throws {
        let window = try #require(web.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = try await gitMousePoint(selector, in: web)
        let types: [NSEvent.EventType] = dragging ? [.leftMouseDown, .leftMouseDragged, .leftMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            var location = point
            if dragging { location.x += type == .leftMouseDown ? -12 : 12 }
            let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if window is PreviewClickWindow || modifiers.contains(.control) { window.sendEvent(event) }
            else if type == .leftMouseDown { web.mouseDown(with: event) }
            else if type == .leftMouseDragged { web.mouseDragged(with: event) }
            else { web.mouseUp(with: event) }
        }
    }

    private final class PreviewClickWindow: BrowserWindow {
        override func sendAppKitEvent(_ event: NSEvent) {
            guard let web = (windowController as? BrowserWindowController)?.preview.markdownPage else {
                super.sendAppKitEvent(event)
                return
            }
            switch event.type {
            case .leftMouseDown: web.mouseDown(with: event)
            case .leftMouseUp: web.mouseUp(with: event)
            default: super.sendAppKitEvent(event)
            }
        }
    }

    @Test(arguments: [true, false])
    func markdownClickInCandidateKeepsInputUntilOpeningTheDocument(_ folder: Bool) async throws {
        try await withBrowser(window: PreviewClickWindow()) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            let source = root.appending(component: "target.md")
            let note = root.appending(component: folder ? "sub" : "next.md")
            try Data("https://example.invalid/page\n\n[次](\(note.lastPathComponent))".utf8).write(to: source)
            if folder { try FileManager.default.createDirectory(at: note, withIntermediateDirectories: false) }
            else { try Data("next".utf8).write(to: note) }
            var opened: [URL] = []
            pane.openExternally = { opened.append($0) }
            try sendEditorKeys("f", in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            field.insertText("target", replacementRange: field.selectedRange())
            try await waitFor { pane.selectedLocationPreview?.entry.path == source.path && browser.preview.showsMarkdownCandidate }
            let web = try #require(browser.preview.markdownPage)
            try await click("p a", in: web)
            try await waitFor { !opened.isEmpty }
            #expect(window.firstResponder === field && field.string == "target")
            try await click("p:last-child a", in: web)
            if folder {
                try await waitFor { pane.directoryPath == note.path && !pane.isLoading }
                #expect(window.firstResponder === pane.table)
            } else {
                try await waitFor { pane.fileEditor?.displayURL.path == note.path }
            }
            #expect(!pane.isChoosingLocation)
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func markdownClickFromGitCandidateLeavesGraphAtRoot() async throws {
        try await withBrowser(window: PreviewClickWindow()) { browser, window in
            let root = try repository(browser.activePane)
            let source = root.appending(component: "target.md")
            let note = root.appending(path: "sub/next.md")
            try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: false)
            try Data("[次](sub/next.md)".utf8).write(to: source)
            try Data("next".utf8).write(to: note)
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("f", in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            field.insertText("target", replacementRange: field.selectedRange())
            try await waitFor { pane.selectedLocationPreview?.entry.path == source.path && browser.preview.showsMarkdownCandidate }
            let web = try #require(browser.preview.markdownPage)
            try await click("a", in: web)
            try await waitFor { browser.activePane.fileEditor?.displayURL.path == note.path }
            #expect(browser.activePane !== pane && pane.gitView === graph && pane.directoryPath == root.path)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func markdownModifiedClickOpensDocumentInNewTab(control: Bool, editing: Bool) async throws {
        try await withBrowser(window: PreviewClickWindow()) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            let source = root.appending(component: "index.md")
            let note = root.appending(component: "別の 文書.md")
            try Data("[**文書**](別の%20文書.md#次)".utf8).write(to: source)
            try Data("# 最初\n\n## 次\n".utf8).write(to: note)
            pane.open(path: source.path, edit: editing)
            try await waitFor { editing ? pane.fileEditor?.displayURL == source : pane.previewEntry?.url == source }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            try await click("a strong", in: web, modifiers: control ? .control : .command)
            try await waitFor { browser.activePane.fileEditor?.displayURL == note }
            #expect(browser.hasOtherTabs && browser.panes.count == 2 && browser.activePane !== pane)
            #expect(browser.activePane.fileEditor?.model.row == 2)
            try sendEditorKeys(":q\r", in: window)
            try await waitFor { !browser.hasOtherTabs && browser.activePane === pane }
            if editing { #expect(pane.fileEditor?.displayURL == source) }
            else { #expect(pane.fileEditor == nil && pane.previewEntry?.url == source) }
        }
    }

    @Test(arguments: [false, true])
    func markdownModifiedClickSharesOpenDraftAndLeavesOriginalCursor(inserting: Bool) async throws {
        try await withBrowser(window: PreviewClickWindow()) { browser, window in
            let pane = browser.activePane
            let source = URL(filePath: pane.directoryPath).appending(component: "index.md")
            try Data("[別タブ](index.md#次)\n\n## 次".utf8).write(to: source)
            pane.open(path: source.path, edit: true)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys(inserting ? "3o!" : "A!\u{1b}", in: window)
            let typed = try #require(pane.fileEditor?.model.text)
            try await waitFor { browser.preview.markdownSource?.contains("!") == true }
            let web = try #require(browser.preview.markdownPage)
            try await click("a", in: web, modifiers: .command)
            try await waitFor { browser.activePane !== pane && browser.activePane.fileEditor != nil }
            let editor = try #require(browser.activePane.fileEditor)
            #expect(editor.document === pane.fileEditor?.document && editor.model.dirty)
            #expect(editor.model.text == typed)
            #expect(editor.model.row == (inserting ? 3 : 2) && pane.fileEditor?.model.row == (inserting ? 1 : 0))
        }
    }

    @Test func markdownModifiedClickSharesInsertionInAnotherTab() async throws {
        try await withBrowser(window: PreviewClickWindow()) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            let source = root.appending(component: "index.md")
            let note = root.appending(component: "note.md")
            try Data("[別タブ](note.md#次)".utf8).write(to: source)
            try Data("# 最初\n\n## 次".utf8).write(to: note)
            pane.open(path: source.path)
            try await waitFor { pane.previewEntry?.url == source }
            browser.handleTab(.new)
            let other = browser.activePane
            other.open(path: note.path, edit: true)
            try await waitFor { other.fileEditor?.displayURL == note }
            try sendEditorKeys("3o!", in: window)
            let original = try #require(other.fileEditor)
            let typed = original.model.text
            browser.handleTab(.previous)
            try #require(original.model.mode == .insert && browser.activePane === pane)
            try await waitFor { browser.preview.markdownSource?.contains("note.md") == true }
            let web = try #require(browser.preview.markdownPage)
            try await click("a", in: web, modifiers: .command)
            try await waitFor { browser.activePane.fileEditor?.displayURL == note }
            let editor = try #require(browser.activePane.fileEditor)
            #expect(editor !== original && editor.document === original.document)
            #expect(editor.model.text == typed && editor.model.row == 3)
        }
    }

    @Test func markdownControlClickKeepsMenusAndCancelsDraggedLink() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let pane = browser.activePane
            let source = URL(filePath: pane.directoryPath).appending(component: "index.md")
            try Data("[URL](https://example.invalid)\n\n[文書のリンク](0.rtf)".utf8).write(to: source)
            pane.open(path: source.path)
            try await waitFor { pane.previewEntry?.url == source }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            window.contentView?.layoutSubtreeIfNeeded()
            let urlPoint = try await gitMousePoint("p:first-child a", in: web)
            try host.rightClick(at: urlPoint, control: true)
            host.sendEvent(try #require(NSEvent.mouseEvent(with: .leftMouseDragged,
                location: NSPoint(x: urlPoint.x + 8, y: urlPoint.y), modifierFlags: .control,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            #expect(try await host.clickedMenu().commandTitles == ["コピー", "リンクを開く", "リンクをコピー"])
            let point = try await gitMousePoint("p:last-child a", in: web)
            try host.rightClick(at: point)
            #expect(try await host.clickedMenu().commandTitles == ["コピー"])
            host.lastMenu = nil
            try await click("p:last-child a", in: web, dragging: true, modifiers: .control)
            await host.expectNoMenu()
            try host.rightClick(at: point, control: true)
            await host.expectNoMenu()
            #expect(!browser.hasOtherTabs)
            let shifted = NSPoint(x: point.x + 1, y: point.y + 1)
            for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                host.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: shifted, modifierFlags: .control,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 0)))
            }
            try await waitFor { browser.hasOtherTabs && browser.activePane.fileEditor?.displayURL.lastPathComponent == "0.rtf" }
            #expect(browser.panes.count == 2)
        }
    }

    @Test(arguments: [false, true])
    func markdownWikiClickChoosesDuplicateAndKeepsHeading(newTab: Bool) async throws {
        try await withBrowser(window: PreviewClickWindow()) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            try FileManager.default.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
            for name in ["a", "b"] {
                let dir = root.appending(component: name)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                try Data("# 最初\n## 次\n".utf8).write(to: dir.appending(component: "ノート.md"))
            }
            let file = root.appending(component: "index.md")
            try Data("[[不在]]\n\n[[ノート#次]]".utf8).write(to: file)
            pane.open(path: file.path)
            try await waitFor { pane.previewEntry?.url == file }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            try await click("p a", in: web)
            try await waitFor { try status(pane).contains("不在 がVaultに見つかりません") }
            try await click("p:last-child a", in: web, modifiers: newTab ? .control : [])
            try await waitFor { pane.isChoosingLocation }
            let count = pane.table.numberOfRows
            if newTab {
                try Data().write(to: root.appending(component: "追加.md"))
                pane.reload()
            }
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor?.displayURL.path.hasSuffix("/a/ノート.md") == true }
            #expect(browser.activePane.fileEditor?.model.row == 1)
            #expect(browser.hasOtherTabs == newTab)
            if newTab {
                browser.handleTab(.previous)
                try await waitFor { !pane.isLoading && pane.table.numberOfRows == count + 1 }
            }
        }
    }

    @Test(arguments: ["[目次](#最後の見出し100)", "[[#親#最後の・見出し100%]]"])
    func markdownDragSelectsTextAndAnchorScrollsOnlyThePreview(_ anchor: String) async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            var opened: [URL] = []
            pane.openExternally = { opened.append($0) }
            let file = URL(filePath: pane.directoryPath).appending(component: "目次.md")
            let source = "[リンクの文字を選択](https://example.invalid)\n\n\(anchor)\n\n# 親\n\n"
                + String(repeating: "段落\n\n", count: 80) + "## 最後の・見出し100%\n"
            try Data(source.utf8).write(to: file)
            pane.open(path: file.path)
            try await waitFor { pane.previewEntry?.url == file }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            try await click("p a", in: web, dragging: true)
            try await waitFor { try await web.evaluateJavaScript("!getSelection().isCollapsed") as? Bool == true }
            try await click("p:nth-child(2) a", in: web)
            try await waitFor { try await web.evaluateJavaScript("scrollY > 0") as? Bool == true }
            #expect(opened.isEmpty && pane.fileEditor == nil && pane.previewEntry?.url == file)
            #expect(window.firstResponder === pane.table)
        }
    }

    @Test func markdownClickKeepsEncodedURLAndSeparatesJapaneseText() async throws {
        try await withBrowser { browser, _ in
            let pane = browser.activePane
            var opened: [URL] = []
            pane.openExternally = { opened.append($0) }
            let file = URL(filePath: pane.directoryPath).appending(component: "links.md")
            let encoded = "https://example.invalid/%E3%82%82"
            try Data("\(encoded)参照\n\nhttps://example.invalid/xとhttps://example.org/yを参照\n\n[日本語](https://example.invalid/も)".utf8).write(to: file)
            pane.open(path: file.path)
            try await waitFor { pane.previewEntry?.url == file }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            for selector in ["p:first-child a", "p:nth-child(2) a:first-of-type", "p:nth-child(2) a:last-of-type", "p:last-child a"] {
                let count = opened.count
                try await click(selector, in: web)
                try await waitFor { opened.count > count }
            }
            #expect(opened.map(\.absoluteString) == [encoded, "https://example.invalid/x", "https://example.org/y", encoded])
        }
    }

    @Test func markdownClickOpensWebAndLocalLinksWithoutNavigatingWebKit() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            var opened: [URL] = []
            pane.openExternally = { opened.append($0) }
            let root = URL(filePath: pane.directoryPath)
            let file = root.appending(component: "links.md")
            let note = root.appending(component: "別の 文書.md")
            try Data("# 最初\n\n## 1. git-view・目的地\n".utf8).write(to: note)
            try Data("""
                [**外部**](https://example.invalid/?q=1#anchor)

                詳細はhttps://example.invalid/plainを参照してください。

                <a href="tsuzura://edit?path=/tmp/test">app</a>
                <a href="https://user@example.invalid/">user</a>
                <a href="file:///tmp/test">file</a>

                [文書](別の%20文書.md#1-git-view目的地)
                """.utf8).write(to: file)
            pane.open(path: file.path)
            try await waitFor { pane.previewEntry?.url == file }
            _ = try await previewSource(browser.preview)
            let web = try #require(browser.preview.markdownPage)
            let cursors = try await web.evaluateJavaScript("[...document.querySelectorAll('a')].map(a => getComputedStyle(a).cursor)")
            let values = try #require(cursors as? [String])
            #expect(values.map { $0 == "pointer" } == [true, true, false, false, false, true])
            try await web.runScript("document.querySelector('a').click()", arguments: [:])
            for index in 1...3 { try await click("p:nth-child(3) a:nth-of-type(\(index))", in: web) }
            try await click("a strong", in: web)
            try await waitFor { !opened.isEmpty }
            try await click("p:nth-child(2) a", in: web)
            try await waitFor { opened.count >= 2 }
            #expect(opened.map(\.absoluteString) == ["https://example.invalid/?q=1#anchor", "https://example.invalid/plain"])
            #expect(window.firstResponder === pane.table)
            #expect(try await web.evaluateJavaScript("document.querySelectorAll('a[href]').length") as? Int == 0)
            try await click("p:last-child a", in: web)
            try await waitFor { pane.fileEditor?.displayURL.path == note.path }
            #expect(pane.fileEditor?.model.row == 2)
            #expect(opened.count == 2)
        }
    }

    @Test func markdownWikiClickPreservesUnsavedEditor() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath)
            let folder = root.appending(component: "sub")
            for dir in [root.appending(component: ".obsidian"), folder] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            }
            let file = root.appending(component: "index.md")
            let note = folder.appending(component: "ノート.md")
            try Data("[[ノート#次|別名]]\n".utf8).write(to: file)
            try Data("# 最初\n## 次\n".utf8).write(to: note)
            pane.open(path: file.path, edit: true)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys("A!\u{1b}", in: window)
            try #require(pane.editorDirty)
            try await waitFor { browser.preview.markdownSource?.contains("!") == true }
            let web = try #require(browser.preview.markdownPage)
            try await click("a", in: web)
            try await waitFor { browser.activePane.fileEditor?.displayURL.path == note.path }
            #expect(browser.activePane.fileEditor?.model.row == 1)
            #expect(browser.activePane !== pane && pane.editorDirty)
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
