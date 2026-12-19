import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitChangePreviewTests {
    @Test func pickerShowsUnifiedSourceThenReturnsToMarkdown() async throws {
        try await withBrowser(fixtureExtension: "md") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let file = root.appending(component: "0.md")
            try Data("# Staged\n".utf8).write(to: file)
            try git(root, "add", "0.md")
            try Data("# Working\n".utf8).write(to: file)
            try Data("Untracked\n".utf8).write(to: root.appending(component: "new.txt"))
            let layout = browser.gitDiffLayout
            try sendEditorKeys("gs", in: window)
            try await waitFor { pane.selectedLocationPreview?.entry.name == "0.md" }
            let field = try #require(window.firstResponder as? NSTextView)
            let preview = browser.preview
            try await waitFor { preview.changePage?.isHidden == false }
            let web = try #require(preview.changePage)
            let body = "document.querySelector('.body').innerText"
            let text = try #require(try await web.evaluateJavaScript(body) as? String)
            #expect(text.contains("text") && text.contains("Working") && !text.contains("Staged"))
            let unified = try await web.evaluateJavaScript("""
                !!document.querySelector('.src .unified-diff-table-wrapper tr.diff-line') &&
                ['.bar', '.side', '.grip'].every(s => !document.querySelector(s)?.offsetWidth)
                """)
            #expect(unified as? Bool == true)
            #expect(window.firstResponder === field)
            #expect(browser.gitDiffLayout == layout)

            field.doCommand(by: #selector(NSResponder.moveDown(_:)))
            try await waitFor { pane.selectedLocationPreview?.entry.name == "new.txt" && !preview.isUpdating }
            #expect(try await (web.evaluateJavaScript(body) as? String)?.contains("Untracked") == true)
            field.doCommand(by: #selector(NSResponder.moveUp(_:)))
            field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitFor { pane.inputMode == .navigation && preview.webPreview?.isHidden == false && !preview.isUpdating }
            #expect(pane.previewEntry?.name == "0.md")
            #expect(web.isHidden || web.superview == nil)
            let page = try #require(preview.webPreview)
            #expect(try await page.evaluateJavaScript("document.querySelector('h1')?.textContent") as? String == "Working")
        }
    }

    @Test func escapeWhileDrawingAnotherCandidateRestoresOriginalFile() async throws {
        try await withBrowser(fixtureExtension: "swift") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try Data("first\n".utf8).write(to: root.appending(component: "0.swift"))
            try git(root, "add", "0.swift")
            try Data("second\n".utf8).write(to: root.appending(component: "1.swift"))
            try sendEditorKeys("gs", in: window)
            let preview = browser.preview
            try await waitFor { preview.changePage?.isHidden == false }
            let diff = try #require(preview.changePage)
            let first = try await diff.evaluateJavaScript("document.querySelector('.body').innerText") as? String
            #expect(first?.contains("first") == true && first?.contains("text") == true)
            try await diff.runScript("""
                const select = gitDiff.select;
                gitDiff.select = async (...args) => {
                    await new Promise(resolve => { globalThis.resumeDiff = resolve; });
                    return select(...args);
                };
                """, arguments: [:])
            let field = try #require(window.firstResponder as? NSTextView)
            field.doCommand(by: #selector(NSResponder.moveDown(_:)))
            try await waitFor {
                try await diff.runScriptString("return typeof globalThis.resumeDiff", arguments: [:]) == "function"
            }
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { pane.inputMode == .navigation && !preview.isUpdating }
            #expect(preview.changePage == nil && diff.superview == nil)
            let page = try #require(preview.webPreview)
            #expect(!page.isHidden)
            #expect(try await page.evaluateJavaScript("document.body.innerText.includes('first')") as? Bool == true)
            try await diff.runScript("globalThis.resumeDiff()", arguments: [:])
            #expect(diff.isHidden && !page.isHidden)
        }
    }

    @Test func renamedFileUsesOriginalPathAndNextSelectionChecksCurrentSize() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try git(root, "rm", "-q", "0.txt")
            let renamed = root.appending(component: "a[1].txt")
            try Data("unrelated".utf8).write(to: renamed)
            try git(root, "add", "--", "a[1].txt")
            // status では追加のまま。HEAD と作業ツリーを比べると改名になる。
            try Data("text".utf8).write(to: renamed)
            let other = root.appending(component: "z.txt")
            try Data("small".utf8).write(to: other)
            try git(root, "add", "z.txt")
            try sendEditorKeys("gs", in: window)
            let preview = browser.preview
            try await waitFor { preview.changePage?.isHidden == false }
            let web = try #require(preview.changePage)
            let state = "document.querySelector('.state')?.textContent"
            #expect(try await web.evaluateJavaScript(state) as? String == "名前だけが変わりました")
            try Data(String(repeating: "more\n", count: 5_001).utf8).write(to: other)
            let field = try #require(window.firstResponder as? NSTextView)
            field.doCommand(by: #selector(NSResponder.moveDown(_:)))
            try await waitFor { pane.selectedLocationPreview?.entry.name == "z.txt" && !preview.isUpdating }
            #expect(try await (web.evaluateJavaScript(state) as? String)?.contains("5,000") == true)
        }
    }

    @Test func recreatedRenameSourceIsAnUntrackedAddition() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "mv", "0.txt", "renamed.txt")
            try Data("text".utf8).write(to: root.appending(component: "0.txt"))
            try sendEditorKeys("gs", in: window)
            try await waitFor { browser.preview.changePage?.isHidden == false }
            #expect(browser.activePane.selectedLocationPreview?.entry.name == "0.txt")
            let web = try #require(browser.preview.changePage)
            #expect(try await web.evaluateJavaScript("document.querySelector('.src')?.innerText.includes('text')") as? Bool == true)
        }
    }

    @Test func hiddenPreviewDoesNotCreateDiffPage() async throws {
        let defaults = MemoryDefaults()
        defaults.set(true, forKey: "previewHidden")
        try await withBrowser(defaults: defaults) { browser, window in
            let root = try repository(browser.activePane)
            try Data("new".utf8).write(to: root.appending(component: "1.rtf"))
            try sendEditorKeys("gs", in: window)
            try await waitFor { browser.activePane.selectedLocationPreview?.entry.name == "1.rtf" }
            #expect(browser.preview.changePage == nil && !browser.preview.isUpdating)
            try send("\u{1b}", code: 53, to: window)
            #expect(browser.preview.view.superview == nil)
        }
    }
}
