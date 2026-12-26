import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitDiffCopyTests {
    @Test func copiesVisibleMarkdownWithoutDecorations() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "a.md")
            let table = "|名前|数|\n|---|---|\n|猫|1|\n"
            try Data((table + "\n元[^a]\n\n[^a]: 注釈\n").utf8).write(to: file)
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "before")
            let after = """
            ---
            title:
            ---
            \(table)|犬|2|

            - [ ] foo
            - [x] bar

            one<br>two
            <ul><li>li1</li><li>li2</li></ul>
            ![猫](https://example.invalid/cat.png)

            """
            try Data(after.utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let copy = try editorKeyEvent("c", .command, "c", in: window)
            @MainActor func copied(_ selector: String) async throws -> String? {
                try await view.diff.runScript("""
                    const parts = document.querySelectorAll(selector);
                    const last = parts[parts.length - 1];
                    getSelection().setBaseAndExtent(parts[0], 0, last, last.childNodes.length);
                    """, arguments: ["selector": selector])
                #expect(window.performKeyEquivalent(with: copy))
                try await view.diff.runScript("return true", arguments: [:])
                return board.string(forType: .string)
            }
            #expect(try await copied(".mdd-side.is-side-old") == "名前\t数\n猫\t1")
            #expect(try await copied(".mdd-side.is-side-new") == "名前\t数\n猫\t1\n犬\t2")
            #expect(try await copied(".msg-bullet") == "foo\nbar")
            #expect(try await copied(".msg-line:has(br)") == "one\ntwo")
            #expect(try await copied(".msg-line:has(.html-li)") == "• li1\n• li2")
            #expect(try await copied(".tok-image") == "猫")
            #expect(try await copied(".msg-footnote-number:has(span)") == "1.")
            #expect(try await copied(".mdd-meta") == "title")
            let count = board.changeCount
            _ = try await copied(".tok-image-mark")
            #expect(board.changeCount == count)
        }
    }

    @Test func copySkipsLineEndingSymbolsAndLeavesSearchToFieldEditor() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "a.txt")
            try Data("first\r\nlast\r\n".utf8).write(to: file)
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "before")
            try Data("first\nlast\n".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let copy = try editorKeyEvent("c", .command, "c", in: window)
            try await view.diff.runScript("""
                const symbols = document.querySelectorAll('[data-newline-symbol]');
                const last = symbols[symbols.length - 1];
                getSelection().setBaseAndExtent(symbols[0].closest('td'), 0, last, last.childNodes.length);
                """, arguments: [:])
            #expect(window.performKeyEquivalent(with: copy))
            try await view.diff.runScript("return true", arguments: [:])
            #expect(board.string(forType: .string) == "first\nlast")
            try sendEditorKeys("/txt", in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            try #require(field.isFieldEditor && field.string == "txt")
            field.selectAll(nil)
            let count = board.changeCount
            #expect(!window.performKeyEquivalent(with: copy))
            try await view.diff.runScript("return true", arguments: [:])
            #expect(board.changeCount == count && window.firstResponder === field)
        }
    }

    @Test(arguments: ["txt", "md"])
    func dragAndCopyKeepsGitKeys(_ ext: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            try Data("text\n".utf8).write(to: root.appending(path: "a.\(ext)"))
            try Data("next\n".utf8).write(to: root.appending(path: "b.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let web = view.diff
            let rect = try await web.callAsyncJavaScript("""
                const line = document.querySelector('.msg-line-body, .diff-line-content-raw, .diff-line-syntax-raw');
                const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
                let node;
                while ((node = walker.nextNode()) && node.data !== 'text') {}
                const range = new Range();
                range.setStart(node, 1);
                range.setEnd(node, 3);
                const r = range.getBoundingClientRect();
                return [r.left, r.right, r.top + r.height / 2];
                """, in: nil, contentWorld: .defaultClient)
            let points = try #require(rect as? [Double])
            // 非表示ウィンドウではマウスイベントをWebKitに直接渡す。
            for (index, type) in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].enumerated() {
                let y = web.isFlipped ? points[2] : web.bounds.height - points[2]
                let point = web.convert(NSPoint(x: points[index == 0 ? 0 : 1], y: y), to: nil)
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: index + 1, clickCount: 1, pressure: 1))
                switch type {
                case .leftMouseDown: web.mouseDown(with: event)
                case .leftMouseDragged: web.mouseDragged(with: event)
                default: web.mouseUp(with: event)
                }
            }
            try await waitFor { try await web.evaluateJavaScript("getSelection().toString()") as? String == "ex" }
            let copy = try editorKeyEvent("c", .command, "c", in: window)
            #expect(window.performKeyEquivalent(with: copy))
            try await waitFor { board.string(forType: .string) == "ex" }
            #expect(window.firstResponder === view)
            try sendEditorKeys("j", in: window)
            await view.diffLoading?.value
            #expect(view.state.selectedPath == "b.txt")
            let count = board.changeCount
            #expect(window.performKeyEquivalent(with: copy))
            try await web.runScript("return true", arguments: [:])
            #expect(board.changeCount == count)
        }
    }

    @Test(arguments: ["txt", "md"])
    func copiesOnlyBodyAcrossLines(_ ext: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "a.\(ext)")
            try Data("old first\nold last\n".utf8).write(to: file)
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "before")
            try Data("new first\nnew last\n".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let copy = try editorKeyEvent("c", .command, "c", in: window)
            let web = view.diff
            try await web.runScript("""
                const lines = document.querySelectorAll('.msg-line, .diff-line-content-raw, .diff-line-syntax-raw');
                const last = [...lines].find(line => line.textContent === 'new last');
                getSelection().setBaseAndExtent(last, last.childNodes.length, lines[0], 0);
                """, arguments: [:])
            #expect(window.performKeyEquivalent(with: copy))
            try await web.runScript("return true", arguments: [:])
            #expect(board.string(forType: .string) == "new first\nnew last")
            try await web.runScript("""
                const lines = document.querySelectorAll('.msg-line, .diff-line-content-raw, .diff-line-syntax-raw');
                const last = [...lines].find(line => line.textContent === 'old last');
                getSelection().setBaseAndExtent(lines[0], 0, last, last.childNodes.length);
                """, arguments: [:])
            #expect(window.performKeyEquivalent(with: copy))
            try await web.runScript("return true", arguments: [:])
            #expect(board.string(forType: .string) == "old first\nold last")
            try sendEditorKeys("s", in: window)
            try await web.runScript("getSelection().selectAllChildren(document.querySelector('.body'))", arguments: [:])
            #expect(window.performKeyEquivalent(with: copy))
            try await web.runScript("return true", arguments: [:])
            let text = try #require(board.string(forType: .string))
            #expect(text.contains("old") && text.contains("new"))
            #expect(!text.contains(where: { $0.isNumber || "+-−".contains($0) }))
            #expect(window.performKeyEquivalent(with: copy))
            try sendEditorKeys("yf", in: window)
            try await web.runScript("return true", arguments: [:])
            #expect(board.string(forType: .string) == file.lastPathComponent)
        }
    }
}
