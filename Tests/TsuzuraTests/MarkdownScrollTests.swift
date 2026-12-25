import AppKit
import Testing
import TsuzuraCore
import WebKit
@testable import Tsuzura

@Test @MainActor func markdownScrollTracksEditorThroughJumpsAndTabChanges() async throws {
    try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
        let pane = browser.activePane, preview = browser.preview
        let file = URL(filePath: pane.directoryPath).appending(component: "note.md")
        let header = "---\ntitle: テスト\n---\n\n"
        let sections = (1...100).map { "## 見出し\($0)\n\n本文\($0)\n\n" }.joined()
        try Data((header + sections).utf8).write(to: file)
        pane.open(path: file.path, edit: true)
        try await waitFor { pane.fileEditor != nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("201Gzz", in: window)
        try #require(editor.model.row == 200)
        try await waitFor { !preview.isUpdating && preview.markdownPage != nil }
        let web = try #require(preview.markdownPage)
        @MainActor func centered() async throws -> Bool {
            try await web.evaluateJavaScript("""
                (() => {
                    const rect = document.querySelectorAll('h2')[49]?.getBoundingClientRect();
                    return !!rect && Math.abs(rect.top + rect.height / 2 - innerHeight / 2) < 35;
                })()
                """) as? Bool == true
        }
        try await waitFor { try await centered() }
        try sendEditorKeys("G", in: window)
        try await waitFor {
            try await web.evaluateJavaScript("scrollY + innerHeight >= document.body.scrollHeight - 2") as? Bool == true
        }
        try sendEditorKeys("gg", in: window)
        try await waitFor { try await web.evaluateJavaScript("scrollY") as? Int == 0 }
        try sendEditorKeys("201Gzz", in: window)
        try await waitFor { try await centered() }

        try sendEditorKeys(":tabnew\r", in: window)
        try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading && !preview.isUpdating }
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 0)")
        try sendEditorKeys("gT", in: window)
        try await waitFor { try await centered() }
        #expect(window.firstResponder === editor.textView)

        // 見出しの前に行を挿入・削除しても、保存済みの同じ見出しを追う。
        for keys in ["20yyP221Gzz", "40dd181Gzz"] {
            try sendEditorKeys("gg", in: window)
            try await waitFor { try await web.evaluateJavaScript("scrollY") as? Int == 0 }
            try sendEditorKeys(keys, in: window)
            try #require(editor.model.dirty)
            try await waitFor { try await centered() }
        }

        // 後半を削ってから描き直すまでの間、本文の末尾はプレビューでは文書の途中にある。
        preview.draftDelay = .seconds(60)
        try sendEditorKeys("jdGgg", in: window)
        try #require(editor.model.lineCount == 181)
        try await waitFor {
            try await web.evaluateJavaScript("Math.abs(document.querySelectorAll('h2')[4].getBoundingClientRect().top) < 40") as? Bool == true
        }
        try sendEditorKeys("G", in: window)
        try await waitFor {
            try await web.evaluateJavaScript("""
                (() => {
                    const rect = document.querySelectorAll('h2')[49].getBoundingClientRect();
                    return rect.bottom > 0 && rect.top < innerHeight;
                })()
                """) as? Bool == true
        }
    }
}

@Test @MainActor func markdownScrollTracksHTMLSiblingsAndExternalChanges() async throws {
    try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
        let pane = browser.activePane, preview = browser.preview
        let file = URL(filePath: pane.directoryPath).appending(component: "paragraphs.md")
        let html = "<div></div>" + (1...120).map { "<p>段落\($0)</p>" }.joined(separator: "\n")
        try Data(html.utf8).write(to: file)
        pane.open(path: file.path, edit: true)
        try await waitFor { pane.fileEditor != nil && !preview.isUpdating }
        window.contentView?.layoutSubtreeIfNeeded()
        let web = try #require(preview.markdownPage)
        for prefix in ["", String(repeating: "追加行\n\n", count: 50)] {
            if !prefix.isEmpty {
                try sendEditorKeys("ggAx\u{1b}", in: window)
                try Data((prefix + html).utf8).write(to: file, options: .atomic)
                pane.applicationDidBecomeActive()
                try await waitFor { !pane.isLoading && !preview.isUpdating }
                // 未保存の変更がある間は、外で書き換えられてもエディターの本文を表示する。
                try await waitFor { preview.draftWait == nil && !preview.isUpdating }
                try #require(try await web.evaluateJavaScript("document.body.textContent.includes('追加行')") as? Bool == false)
            }
            try sendEditorKeys("60Gzz", in: window)
            try await waitFor {
                try await web.evaluateJavaScript("""
                    (() => {
                        const p = [...document.querySelectorAll('p')].find(p => p.textContent === '段落60');
                        const r = p.getBoundingClientRect();
                        return Math.abs(r.top + r.height / 2 - innerHeight / 2) < 40;
                    })()
                    """) as? Bool == true
            }
        }
    }
}

@Test(arguments: [false, true]) @MainActor func markdownScrollFollowsWithinLongCodeBlock(html: Bool) async throws {
    try await withBrowser(startupVisibleFrame: roomyVisibleFrame) { browser, window in
        let pane = browser.activePane, preview = browser.preview
        let file = URL(filePath: pane.directoryPath).appending(component: "code.md")
        let code = (1...200).map { "line \($0)" }.joined(separator: "\n")
        let block = html ? "<pre>\n" + code + "\n</pre>" : "~~~\n" + code + "\n~~~"
        try Data(("# コード\n\n" + block + "\n\n末尾").utf8).write(to: file)
        pane.open(path: file.path, edit: true)
        try await waitFor { pane.fileEditor != nil && !preview.isUpdating }
        window.contentView?.layoutSubtreeIfNeeded()
        let web = try #require(preview.markdownPage)
        try sendEditorKeys("103Gzz", in: window)
        try await waitFor {
            try await web.evaluateJavaScript("""
                (() => {
                    const rect = document.querySelector('pre').getBoundingClientRect();
                    return Math.abs(rect.top + rect.height / 2 - innerHeight / 2) < 45;
                })()
                """) as? Bool == true
        }
        let before = try #require(try await web.evaluateJavaScript("scrollY") as? Double)
        try sendEditorKeys("25j", in: window)
        try await waitFor { (try await web.evaluateJavaScript("scrollY") as? Double ?? 0) > before }
    }
}
