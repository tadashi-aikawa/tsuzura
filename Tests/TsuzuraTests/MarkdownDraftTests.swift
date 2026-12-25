import AppKit
import Quartz
import Testing
import TsuzuraCore
import WebKit
@testable import Tsuzura

private struct DraftFixture {
    let browser: BrowserWindowController
    let window: NSWindow
    let pane: PaneController
    let editor: FileEditorView
    let file: URL
    let web: WebPreview

    @MainActor var preview: PreviewController { browser.preview }

    @MainActor func settle() async throws {
        // カーソル行への追従が遅れて届くと、このあとテストがプレビューだけを動かした位置が戻される。
        try await waitFor {
            preview.draftWait == nil && !preview.isUpdating && !pane.savingEditor && !pane.isLoading
                && preview.markdownScroll?.running != true
        }
        // 大きな文書の色付けは、描画の応答を待つ期限より長くかかることがある。
        _ = try await evaluate("await coloring")
    }

    @MainActor func evaluate(_ script: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
    }

    @MainActor func text() async throws -> String {
        try #require(try await evaluate("return document.body.textContent") as? String)
    }

    @MainActor func insert(_ text: String) {
        editor.textView.insertText(text, replacementRange: editor.textView.selectedRange())
    }

    /// ほかのアプリの保存と同じく、別のファイルで置き換えてからアプリへ戻る。
    @MainActor func replaceFile(with text: String) async throws {
        try Data(text.utf8).write(to: file, options: .atomic)
        let active = browser.activePane
        active.applicationDidBecomeActive()
        try await waitFor { !active.isLoading && !preview.isUpdating }
    }

    /// 色付けをページの中で止める。`entered` で止まったことを、`release()` で再開を伝える。
    @MainActor func holdColoring() async throws {
        _ = try await evaluate("""
            const tokens = previewSyntax.tokens;
            globalThis.entered = new Promise(resolve => globalThis.started = resolve);
            globalThis.gate = new Promise(resolve => globalThis.release = resolve);
            previewSyntax = { ...previewSyntax, async tokens(...args) { started(); await gate; return tokens(...args); } };
            """)
    }
}

/// テストが release を呼ぶまで、通りかかった処理を止める。hold を呼ぶまでは止めない。
@MainActor private final class Gate {
    private var holding = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var isWaiting: Bool { !waiting.isEmpty }

    func hold() { holding = true }

    func pass() async {
        if holding { await withCheckedContinuation { waiting.append($0) } }
    }

    func release() {
        holding = false
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// Markdownをエディターで開き、保存済みの本文がプレビューに出たところから始める。link があれば、そのリンクから開く。
@MainActor private func withDraft(_ source: String, files: [String: String] = [:], link: String? = nil,
                                  delay: Duration = .milliseconds(20), preview: PreviewController = PreviewController { nil },
                                  window host: BrowserWindow? = nil, pasteboard: NSPasteboard = .withUniqueName(),
                                  keyWindowCheck: ((NSWindow) -> Bool)? = nil,
                                  _ test: @MainActor (DraftFixture) async throws -> Void) async throws {
    try await withBrowser(preview: preview, window: host, startupVisibleFrame: roomyVisibleFrame, pasteboard: pasteboard,
                          keyWindowCheck: keyWindowCheck) { browser, window in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        browser.preview.draftDelay = delay
        for (name, content) in files { try Data(content.utf8).write(to: root.appending(component: name)) }
        let file = root.appending(component: "0-note.md")
        try Data(source.utf8).write(to: file)
        let alias = link.map { root.appending(component: $0) }
        if let alias { try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file) }
        pane.open(path: (alias ?? file).path, edit: true)
        try await waitFor { pane.fileEditor != nil && !browser.preview.isUpdating && browser.preview.markdownPage != nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let fixture = DraftFixture(browser: browser, window: window, pane: pane, editor: try #require(pane.fileEditor),
                                   file: file, web: try #require(browser.preview.markdownPage))
        try await fixture.settle()
        try await test(fixture)
    }
}

@Test @MainActor func markdownDraftFollowsTypingUndoSaveAndDiscard() async throws {
    try await withDraft("# 題\n\n本文\n\n## 残る見出し\n") { note in
        _ = try await note.evaluate("document.querySelector('h2').untouched = true")
        @MainActor func isUntouched() async throws -> Bool {
            try await note.evaluate("return document.querySelector('h2').untouched === true") as? Bool == true
        }
        try sendEditorKeys("jjA", in: note.window)
        note.insert("の続き")
        try await note.settle()
        #expect(try await note.text().contains("本文の続き"))
        #expect(try String(contentsOf: note.file, encoding: .utf8) == "# 題\n\n本文\n\n## 残る見出し\n")
        #expect(note.window.firstResponder === note.editor.textView)

        try sendEditorKeys("\u{1b}u", in: note.window)
        try await note.settle()
        #expect(!note.pane.editorDirty)
        #expect(try await !note.text().contains("続き"))
        #expect(try await isUntouched())

        try sendEditorKeys("A", in: note.window)
        note.insert("を保存")
        try sendEditorKeys("\u{1b}:w\r", in: note.window)
        try await note.settle()
        #expect(!note.pane.editorDirty)
        #expect(try await note.text().contains("本文を保存"))

        try sendEditorKeys("A", in: note.window)
        note.insert("して捨てる")
        try await note.settle()
        #expect(try await note.text().contains("本文を保存して捨てる"))
        // 捨てた変更は、ファイルの更新日時を変えない。
        try sendEditorKeys("\u{1b}:q!\r", in: note.window)
        #expect(note.pane.fileEditor == nil)
        try await waitFor { try await !note.text().contains("捨てる") }
        try await note.settle()
        #expect(try await note.text().contains("本文を保存"))
        #expect(note.preview.markdownPage === note.web)
    }
}

@Test @MainActor func markdownDraftWaitsForTypingToStopAndForInputMethod() async throws {
    try await withDraft("本文\n", delay: .milliseconds(250)) { note in
        try sendEditorKeys("A", in: note.window)
        for _ in 0..<10 {
            note.insert("あ")
            try await Task.sleep(for: .milliseconds(20))
            #expect(try await !note.text().contains("あ"))
        }
        try await note.settle()
        #expect(try await note.text().contains("本文ああああああああああ"))

        note.preview.draftDelay = .milliseconds(20)
        note.editor.textView.setMarkedText("かんじ", selectedRange: NSRange(location: 3, length: 0),
                                           replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await !note.text().contains("かんじ"))
        note.editor.textView.insertText("漢字", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await note.settle()
        #expect(try await note.text().contains("あ漢字"))
    }
}

@Test @MainActor func markdownDraftKeepsScrollPosition() async throws {
    let source = (1...100).map { "## 見出し\($0)\n\n本文\($0)\n\n" }.joined()
    try await withDraft(source) { note in
        @MainActor func top(_ heading: Int) async throws -> Double {
            let value = try await note.evaluate("return document.querySelectorAll('h2')[\(heading - 1)].getBoundingClientRect().top")
            return try #require(value as? Double)
        }
        // カーソルのある2つ目の段落から離して、プレビューだけを動かす。
        try sendEditorKeys("jjA", in: note.window)
        try await note.settle()
        _ = try await note.evaluate("document.querySelectorAll('h2')[49].scrollIntoView()")
        let before = try await top(50)
        // エディターでは折り返さず、プレビューでは丈が伸びる。
        note.insert("<br><br><br>伸びる")
        try await note.settle()
        #expect(try await note.text().contains("伸びる"))
        #expect(abs(try await top(50) - before) < 2)

        // 表示中の段落の編集と保存でも動かない。
        try sendEditorKeys("\u{1b}201Gzz", in: note.window)
        try await waitFor { abs(try await top(51)) < 900 }
        try await note.settle()
        let shown = try await top(50)
        try sendEditorKeys("jjA", in: note.window)
        note.insert("追記")
        try await note.settle()
        #expect(abs(try await top(50) - shown) < 2)
        try sendEditorKeys("\u{1b}:w\r", in: note.window)
        try await note.settle()
        #expect(abs(try await top(50) - shown) < 2)

        // 末尾に書き足した行は、プレビューの表示範囲へ送る。
        try sendEditorKeys("Go", in: note.window)
        note.insert(String(repeating: "\n追加した段落\n", count: 40) + "\n最後の行")
        try await note.settle()
        try await waitFor {
            try await note.evaluate("""
                const last = [...document.querySelectorAll("p")].at(-1), rect = last.getBoundingClientRect();
                return last.textContent === "最後の行" && rect.bottom > 0 && rect.top < innerHeight;
                """) as? Bool == true
        }
    }
}

@Test @MainActor func markdownDraftKeepsImagesDiagramsAndDisclosure() async throws {
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="30"></svg>"#
    let diagram = "```mermaid\nflowchart LR\n  A --> B\n```"
    let source = """
        先頭

        ![図](a.svg)

        - 項目 ![中](b.svg)

          \(diagram.replacingOccurrences(of: "\n", with: "\n  "))

        \(diagram)

        <details><summary>開閉</summary>hidden</details>

        ```swift
        let value = 1
        ```

        ![無い画像](missing.svg)

        """
    try await withDraft(source, files: ["a.svg": svg, "b.svg": svg]) { note in
        try await waitFor {
            try await note.evaluate("return document.images.length === 4 && [...document.images].every(i => i.complete && i.naturalWidth)") as? Bool == true
        }
        _ = try await note.evaluate("""
            globalThis.loads = 0;
            document.addEventListener("load", () => loads++, true);
            globalThis.before = [...document.images];
            document.querySelector("details").open = true;
            """)
        for (keys, text) in [("ggA", "の編集"), ("ggjjjjA", " 項目の編集"), ("G?let\rA", "23"), ("G?hidden\ri", "折りたたみの編集")] {
            try sendEditorKeys("\u{1b}" + keys, in: note.window)
            note.insert(text)
            try await note.settle()
            #expect(try await note.text().contains(text))
        }
        let state = try await note.evaluate("""
            const images = [...document.images];
            return [loads, images.length, images.every((image, i) => image === before[i]),
                    document.querySelector("details").open,
                    document.querySelector("pre code").textContent.trim(), !!document.querySelector("pre code [style]"),
                    document.querySelectorAll("div.mermaid").length];
            """) as? [Any]
        let values = try #require(state)
        #expect(values[0] as? Int == 0)
        #expect(values[1] as? Int == 4)
        #expect(values[2] as? Bool == true)
        #expect(values[3] as? Bool == true)
        #expect(values[4] as? String == "let value = 123")
        #expect(values[5] as? Bool == true)
        #expect(values[6] as? Int == 2)

        // 保存では、読めなかった画像だけをもう一度読む。
        try Data(svg.utf8).write(to: note.file.deletingLastPathComponent().appending(component: "missing.svg"))
        try sendEditorKeys("\u{1b}:w\r", in: note.window)
        try await note.settle()
        #expect(!note.pane.editorDirty)
        try await waitFor {
            try await note.evaluate("""
                const images = [...document.images];
                return images.length === 5 && images.at(-1).naturalWidth > 0
                    && before.every((image, i) => image === images[i]) && loads === 1;
                """) as? Bool == true
        }
    }
}

// 差し替えた結果は、同じ本文を最初から描いた結果と、見た目も行の対応も同じになる。
@Test @MainActor func markdownDraftPatchMatchesFullRender() async throws {
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="30"></svg>"#
    try await withDraft("# 題\n", files: ["a.svg": svg]) { note in
        let fence = "```mermaid\nflowchart LR\n  A --> B\n"
        // 色を付けるのは32個まで。
        let blocks = (1...32).map { "```swift\nlet value\($0) = \($0)\n```\n" }.joined(separator: "\n")
        let steps = [
            "# 題\n\n- [ ] 未完了\n- [ ] 次\n\n段落\n\n段落\n",
            "# 題\n\n- [x] 未完了\n- [ ] 次\n\n段落\n\n段落\n",
            "---\ntitle: 前書き\n---\n\n# 題\n\n段落\n\n段落\n\n- [x] 未完了\n",
            "---\ntitle: 変えた前書き\ntags: []\n---\n# 題\n\n\n\n段落\n\n段落\n\n\(fence)",
            "# 題\n\n段落\n\n\(fence)```\n\n段落\n",
            "# 題\n\n\(fence)```\n\n段落\n\n<p>生1</p>\n<p>生2</p>\n<p>生3</p>\n\n後\n",
            "追加\n\n# 題\n\n段落\n\n\(fence)```\n\n<p>生1</p>\n<p>生2 変更</p>\n<p>生3</p>\n\n後\n",
            "追加\n\n# 題\n\n<p>生1</p>\n\n<p>生3</p>\n\n```swift\nlet a = 1\n```\n\n```json\n{\"a\": 1}\n```\n\n後\n",
            "```json\n{\"a\": 1}\n```\n\n> [!note]- 折り\n> 本文\n\n```swift\nlet a = 12\n```\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n",
            "| a | b |\n| --- | --- |\n| 1 | 23 |\n\n> [!note]+ 折り\n> 本文\n\n[参照]\n\n[参照]: https://example.invalid\n",
            // 表示は同じで、リンク先だけが違う。
            "| a | b |\n| --- | --- |\n| 1 | 23 |\n\n> [!note]+ 折り\n> 本文\n\n[参照]\n\n[参照]: https://example.invalid/other\n",
            "",
            "後\n",
            // 最上位にあった図と画像を、書き方を変えたブロックや、引用と段落の中へ移す。
            "\(fence)```\n\n後\n",
            "\(fence.replacingOccurrences(of: "mermaid", with: "MERMAID"))```\n\n後\n",
            "> \(fence.replacingOccurrences(of: "\n", with: "\n> "))```\n\n後\n",
            "<img src=\"a.svg\">\n\n後\n",
            "本文 <img src=\"a.svg\">\n\n後\n",
            "本文だけ\n",
            // 先頭に1個足すと最後のブロックが上限から外れ、消すと戻る。
            blocks,
            "```swift\nlet added = 0\n```\n\n" + blocks,
            blocks,
        ]
        let result = try await note.evaluate("""
            // 文法の初回コンパイルで色付けが打ち切られると、描く順番で色が変わる。
            const tokens = previewSyntax.tokens;
            previewSyntax = { ...previewSyntax, tokens: (source, lang) => tokens(source, lang, 0) };
            // 非表示のページではタイマーが1秒ごとに間引かれ、色付けをブロックの数だけ待つことになる。
            window.setTimeout = run => { queueMicrotask(run); return 0; };
            const snapshot = async () => {
                await coloring;
                const path = node => {
                    const steps = [];
                    for (; node !== document.body; node = node.parentNode) {
                        if (!node) return "外れた要素";
                        steps.unshift([...node.parentNode.childNodes].indexOf(node));
                    }
                    return steps.join("/");
                };
                return JSON.stringify([document.body.innerHTML,
                    [...document.querySelectorAll("input")].map(input => input.checked),
                    [...document.querySelectorAll("a")].map(link => previewLinks.get(link)),
                    markdownLines.map(line => [line.start, line.end, path(line.element), line.last ? path(line.last) : null])]);
            };
            const patched = [], colored = [];
            for (const step of steps) {
                await renderMarkdown(step, true, base, true);
                patched.push(await snapshot());
                colored.push([...document.querySelectorAll("pre code")].filter(code => code.querySelector("[style]")).length);
            }
            if (colored.slice(-3).join() !== "32,32,32") return ["色の付いた数 " + colored.slice(-3)];
            const failures = [];
            for (const [index, step] of steps.entries()) {
                await renderMarkdown(step, false, base);
                const full = await snapshot();
                if (full !== patched[index]) failures.push(index + "\\n" + patched[index] + "\\n" + full);
            }
            return failures;
            """, arguments: ["steps": steps, "base": "tsuzura-image://local" + note.file.path])
        let failures = try #require(result as? [String])
        #expect(failures.isEmpty, "\(failures.first ?? "")")
    }
}

@Test @MainActor func markdownDraftIsSharedWithOtherPanesAndSurvivesExternalChanges() async throws {
    try await withDraft("保存済み\n") { note in
        let other = note.editor
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        // 描き直しを待たずにペインを移っても、一覧から見た同じファイルに最後の本文を出す。
        try command("v", code: 9, in: note.window)
        let listing = note.browser.activePane
        try #require(listing !== note.pane)
        try await waitFor { !listing.isLoading && listing.previewEntry?.path == note.file.path }
        try await waitFor { try await note.text().contains("保存済みと下書き") }

        // 別のファイルを見て戻っても同じ。
        try sendEditorKeys("j", in: note.window)
        try await note.settle()
        #expect(note.preview.markdownPage == nil)
        try sendEditorKeys("k", in: note.window)
        try await waitFor { note.preview.markdownPage != nil }
        #expect(try await note.text().contains("保存済みと下書き"))

        // 同じ本文を開いたもう1つのエディターでの編集も続けて描く。
        try sendEditorKeys("\r", in: note.window)
        let editor = try #require(listing.fileEditor)
        #expect(editor.document === other.document)
        try sendEditorKeys("A", in: note.window)
        editor.textView.insertText("の続き", replacementRange: editor.textView.selectedRange())
        try sendEditorKeys("\u{1b}", in: note.window)
        try await waitFor { try await note.text().contains("保存済みと下書きの続き") }

        // 外で書き換えられても、未保存の本文を表示し続ける。
        try Data("外からの変更\n".utf8).write(to: note.file, options: .atomic)
        listing.applicationDidBecomeActive()
        try await waitFor { !listing.isLoading && !note.preview.isUpdating }
        #expect(editor.model.dirty)
        #expect(try await note.text().contains("保存済みと下書きの続き"))

        // 片方を閉じても本文は残り、最後のエディターで捨てるとファイルの内容へ戻る。
        try sendEditorKeys(":q!\r", in: note.window)
        try await note.settle()
        #expect(try await note.text().contains("保存済みと下書きの続き"))
        try command("h", code: 4, in: note.window)
        try sendEditorKeys(":q!\r", in: note.window)
        try await waitFor { try await note.text().contains("外からの変更") }
    }
}

// 編集中のファイルを開いたまま、エディターを別のファイルへ移す。前のファイルの本文を残さない。
@Test @MainActor func markdownDraftDoesNotLeakIntoAnotherFile() async throws {
    try await withDraft("元の本文\n", files: ["1-other.md": "別のファイル\n"]) { note in
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try await note.settle()
        #expect(try await note.text().contains("元の本文と下書き"))
        try sendEditorKeys("\u{1b}", in: note.window)

        let other = note.file.deletingLastPathComponent().appending(component: "1-other.md")
        try command("v", code: 9, in: note.window)
        let second = note.browser.activePane
        second.open(path: other.path, edit: true)
        try await waitFor { second.fileEditor != nil && note.preview.markdownPage != nil }
        try await waitFor { try await note.text().contains("別のファイル") }
        try await note.settle()
        #expect(try await !note.text().contains("下書き"))

        // 描き直しを待つ間に移っても、待っていた本文は移った先に出ない。
        note.preview.draftDelay = .milliseconds(150)
        try command("h", code: 4, in: note.window)
        try sendEditorKeys("A", in: note.window)
        note.insert("の続き")
        try sendEditorKeys("\u{1b}", in: note.window)
        try command("l", code: 37, in: note.window)
        try await Task.sleep(for: .milliseconds(300))
        try await waitFor { try await note.text().contains("別のファイル") }
        try await note.settle()
        #expect(try await !note.text().contains("下書き"))

        try command("h", code: 4, in: note.window)
        try await waitFor { try await note.text().contains("元の本文と下書きの続き") }
        #expect(try String(contentsOf: note.file, encoding: .utf8) == "元の本文\n")
    }
}

@Test @MainActor func markdownDraftMenuUsesTheDisplayedDraft() async throws {
    let host = MenuWindow(), board = NSPasteboard.withUniqueName()
    try await withDraft("[リンク](https://example.invalid/saved)\n", window: host, pasteboard: board) { note in
        try sendEditorKeys("$F/lC", in: note.window)
        note.insert("draft)と下書き")
        try await note.settle()
        #expect(note.pane.editorDirty)
        // 表示の変わらないリンク先の変更も、開く先とコピーするURLに反映する。
        try await host.rightClick(at: gitMousePoint("a", in: note.web))
        let linked = try await host.clickedMenu()
        #expect(linked.commandTitles == ["コピー", "リンクを開く", "リンクをコピー"])
        try linked.choose("リンクをコピー")
        #expect(board.string(forType: .string) == "https://example.invalid/draft")

        _ = try await note.evaluate("getSelection().selectAllChildren(document.querySelector('p'))")
        try await host.rightClick(at: gitMousePoint("a", in: note.web))
        let selected = try await host.clickedMenu()
        try selected.choose("コピー")
        try await waitFor { !note.pane.operations.isCopyPending }
        #expect(board.string(forType: .string) == "リンクと下書き")

        // 本文を描き直したら、前の本文を指すメニューは何もしない。
        note.insert("の続き")
        try await note.settle()
        let change = board.changeCount
        try linked.choose("リンクをコピー")
        try selected.choose("コピー")
        try await waitFor { !note.pane.operations.isCopyPending }
        #expect(board.changeCount == change)
        #expect(note.window.firstResponder === note.editor.textView)
    }
}

// 描いている途中で開いたメニューは、差し替わる前のリンク先を控えている。
@Test @MainActor func markdownDraftMenuOpenedWhileDrawingDoesNothingAfterTheRedraw() async throws {
    let host = MenuWindow(), board = NSPasteboard.withUniqueName()
    let source = "[リンク](https://example.invalid/saved)\n\n```swift\nlet a = 1\n```\n"
    try await withDraft(source, window: host, pasteboard: board) { note in
        try await note.holdColoring()
        note.preview.draftDelay = .seconds(60)
        try sendEditorKeys("$F/lC", in: note.window)
        note.insert("draft)")
        try sendEditorKeys("\u{1b}4GA", in: note.window)
        note.preview.draftDelay = .milliseconds(1)
        note.insert("0")
        _ = try await note.evaluate("await entered")
        try await host.rightClick(at: gitMousePoint("a", in: note.web))
        let menu = try await host.clickedMenu()
        #expect(menu.commandTitles == ["コピー", "リンクを開く", "リンクをコピー"])
        _ = try await note.evaluate("release()")
        try await note.settle()
        #expect(try await note.text().contains("let a = 10"))
        let change = board.changeCount
        try menu.choose("リンクをコピー")
        #expect(board.changeCount == change)

        // 描き終えてから開いたメニューは、新しいリンク先を指す。
        try await host.rightClick(at: gitMousePoint("a", in: note.web))
        try await host.clickedMenu().choose("リンクをコピー")
        #expect(board.string(forType: .string) == "https://example.invalid/draft")
    }
}

@Test @MainActor func markdownDraftLeavesALinkThatNowPointsToAnotherFile() async throws {
    try await withDraft("元の本文\n", files: ["1-other.md": "別のファイル\n"], link: "2-alias.md") { note in
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try await note.settle()
        #expect(try await note.text().contains("元の本文と下書き"))

        let root = note.file.deletingLastPathComponent(), alias = root.appending(component: "2-alias.md")
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root.appending(component: "1-other.md"))
        note.pane.applicationDidBecomeActive()
        try await waitFor { try await note.text().contains("別のファイル") }
        try await note.settle()
        #expect(note.pane.editorDirty && note.pane.fileEditor === note.editor)
        #expect(try await !note.text().contains("下書き"))

        // 続けて打っても、待ったあとの描き直しで混ざらない。
        note.insert("の続き")
        try await note.settle()
        #expect(try await note.text().trimmingCharacters(in: .whitespacesAndNewlines) == "別のファイル")
    }
}

@Test @MainActor func markdownDraftIsShownForALinkToTheEditedFile() async throws {
    try await withDraft("元の本文\n") { note in
        let root = note.file.deletingLastPathComponent(), alias = root.appending(component: "2-alias.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: note.file)
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try sendEditorKeys("\u{1b}", in: note.window)
        try command("v", code: 9, in: note.window)
        let listing = note.browser.activePane
        try await waitFor { !listing.isLoading }
        try await note.settle()
        // 選ぶ前の本文も同じなので、リンクから描き直すまで待ってから読む。
        let drawn = try #require(try await note.evaluate("return renderGeneration") as? Int)
        listing.open(path: alias.path)
        try await waitFor { !listing.isLoading && listing.previewEntry?.path == alias.path }
        try await waitFor { try await note.evaluate("return renderGeneration") as? Int != drawn }
        try await note.settle()
        #expect(try await note.text().trimmingCharacters(in: .whitespacesAndNewlines) == "元の本文と下書き")
        #expect(note.preview.markdownPage === note.web && listing.fileEditor == nil)
    }
}

@Test @MainActor func markdownDraftUndoneWhileCheckingTheLinkShowsTheFile() async throws {
    let gate = Gate()
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readLinkTarget: { fileSystem, url in
        await gate.pass()
        return fileSystem.previewTarget(ofSymbolicLink: url)
    }, makeQuickLook: { nil })
    try await withDraft("元の本文\n", link: "2-alias.md", preview: preview) { note in
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try sendEditorKeys("\u{1b}", in: note.window)
        try await note.settle()
        #expect(try await note.text().contains("元の本文と下書き"))

        gate.hold()
        note.pane.applicationDidBecomeActive()
        try await waitFor { gate.isWaiting && !note.pane.isLoading }
        try sendEditorKeys("u", in: note.window)
        try #require(!note.pane.editorDirty && preview.draftWait != nil)
        // 照合より先に、入力が止まるのを待つ時間が過ぎる。
        try await waitFor { preview.draftWait == nil }
        try #require(gate.isWaiting && preview.textRead != nil)
        gate.release()
        try await note.settle()
        #expect(try await note.text().trimmingCharacters(in: .whitespacesAndNewlines) == "元の本文")
    }
}

private enum FailedDraw: CaseIterable {
    case timeout, timeoutBeforeRetry, exception
}

/// WebKitで描けず、色なしで表示している本文。
@MainActor private func plainText(in preview: PreviewController) -> String? {
    let scroll = preview.view.subviews.compactMap { $0 as? NSScrollView }.first { !$0.isHidden }
    return (scroll?.documentView as? NSTextView)?.string
}

/// WebKitで表示している本文。
@MainActor private func pageText(in preview: PreviewController) async throws -> String? {
    guard let page = preview.markdownPage else { return nil }
    let text = try await page.callAsyncJavaScript("return document.body.textContent", arguments: [:],
                                                  in: nil, contentWorld: .defaultClient) as? String
    return text?.trimmingCharacters(in: .whitespacesAndNewlines)
}

@Test(arguments: FailedDraw.allCases, [false, true]) @MainActor
private func markdownDraftShownAsPlainTextFollowsEditsAndIsDiscarded(_ failure: FailedDraw, quits: Bool) async throws {
    let retry = Gate()
    retry.hold()
    var pages = 0, failingPages = 0
    let preview = PreviewController(readFolder: FolderPreviewRead.load, waitForWebRetry: { await retry.pass() },
                                    makeWebPreview: {
        pages += 1
        let web = WebPreview()
        if failingPages > 0 {
            failingPages -= 1
            web.responseTimeout = .zero
        }
        return web
    }, makeQuickLook: { nil })
    defer { retry.release() }
    try await withDraft("保存済み\n", preview: preview) { note in
        @MainActor func settle() async throws {
            try await waitFor { preview.draftWait == nil && !preview.isUpdating && !note.pane.isLoading }
        }
        if failure == .exception {
            _ = try await note.evaluate("renderMarkdown = () => { throw new Error('描けない') }")
        } else {
            _ = try await note.evaluate("renderMarkdown = () => new Promise(() => {})")
            note.web.responseTimeout = .milliseconds(1)
            failingPages = failure == .timeoutBeforeRetry ? 1 : 0
        }
        try sendEditorKeys("A", in: note.window)
        note.insert("1")
        try await settle()
        #expect(try await pageText(in: preview) == nil)
        #expect(plainText(in: preview) == "保存済み1\n")

        note.insert("2")
        try await settle()
        if failure == .timeout {
            // 1回だけの失敗なら、続けて打つと新しいページで描く。
            #expect(try await pageText(in: preview) == "保存済み12")
        } else {
            #expect(plainText(in: preview) == "保存済み12\n")
            note.insert("3")
            try await settle()
            #expect(plainText(in: preview) == "保存済み123\n")
        }
        // 失敗したときの表示がビューの参照をたどり続けて落ちないよう、真偽値にしてから確かめる。
        let waitsForRetry = preview.webRetry != nil
        #expect(waitsForRetry == (failure == .timeoutBeforeRetry))

        try sendEditorKeys(quits ? "\u{1b}:q!\r" : "\u{1b}u", in: note.window)
        let dirty = note.pane.editorDirty, closed = note.pane.fileEditor == nil
        #expect(!dirty && closed == quits)
        try await settle()
        if failure == .timeout {
            #expect(try await pageText(in: preview) == "保存済み")
        } else {
            #expect(plainText(in: preview) == "保存済み\n")
        }
        #expect(pages == (failure == .exception ? 1 : 2))

        guard failure == .timeoutBeforeRetry else { return }
        let waiting = preview.webRetry
        retry.release()
        await waiting?.value
        try await settle()
        #expect(try await pageText(in: preview) == "保存済み")
    }
}

/// 表示する項目だけを控え、実際には描かない。
private final class IdleQuickLook: QLPreviewView {
    private var item: (any QLPreviewItem)?
    override var previewItem: (any QLPreviewItem)? {
        get { item }
        set { item = newValue }
    }
    override func refreshPreviewItem() {}
}

/// 次に本文を読むときの結果を変える。
@MainActor private final class NextRead {
    enum Result { case file, failure, truncated }
    var result = Result.file
    private(set) var count = 0

    func text(_ fileSystem: any FileSystem, _ url: URL) -> FileTextPreview? {
        count += 1
        let saved = try? fileSystem.readTextPreview(url)
        switch result {
        case .file: return saved
        case .failure: return nil
        case .truncated:
            var large = FileTextPreview(draft: String(repeating: "a", count: FileTextPreview.markdownByteLimit + 1))
            large.file = saved?.file
            return large
        }
    }
}

/// WebKitの描画に2回続けて失敗し、再試行を待つ間に色なしで表示しているところから始める。
@MainActor private func withPlainTextDraft(_ test: @MainActor (DraftFixture, NextRead, Gate) async throws -> Void) async throws {
    let retry = Gate(), read = NextRead()
    retry.hold()
    defer { retry.release() }
    var failingPages = 0
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: { await read.text($0, $1) },
                                    waitForWebRetry: { await retry.pass() }, makeWebPreview: {
        let web = WebPreview()
        if failingPages > 0 {
            failingPages -= 1
            web.responseTimeout = .zero
        }
        return web
    }, makeQuickLook: { IdleQuickLook(frame: .zero, style: .compact) })
    try await withDraft("保存済み\n", preview: preview) { note in
        _ = try await note.evaluate("renderMarkdown = () => new Promise(() => {})")
        note.web.responseTimeout = .milliseconds(1)
        failingPages = 1
        try sendEditorKeys("A", in: note.window)
        for text in ["1", "2"] {
            note.insert(text)
            try await waitFor { preview.draftWait == nil && !preview.isUpdating }
        }
        let waitsForRetry = preview.webRetry != nil
        try #require(waitsForRetry && plainText(in: preview) == "保存済み12\n")
        try await test(note, read, retry)
    }
}

@Test(arguments: [false, true]) @MainActor
func markdownDraftComesBackAfterAFailedRead(byRetry: Bool) async throws {
    try await withPlainTextDraft { note, read, retry in
        let preview = note.preview
        @MainActor func showsQuickLook() -> Bool {
            preview.view.subviews.contains { $0 is IdleQuickLook && !$0.isHidden }
        }
        read.result = .failure
        let reads = read.count
        note.insert("3")
        try await waitFor { preview.draftWait == nil && !preview.isUpdating }
        // 失敗しても、続けて読み直さない。
        #expect(read.count == reads + 1)
        #expect(showsQuickLook() && plainText(in: preview) == nil)

        read.result = .file
        if byRetry {
            let waiting = preview.webRetry
            retry.release()
            await waiting?.value
            try await waitFor { !preview.isUpdating }
            #expect(try await pageText(in: preview) == "保存済み123")
        } else {
            note.insert("4")
            try await waitFor { preview.draftWait == nil && !preview.isUpdating }
            #expect(plainText(in: preview) == "保存済み1234\n")
        }
        #expect(!showsQuickLook())
    }
}

@Test @MainActor func markdownDraftKeepsASingleSizeNoteWhileShownAsPlainText() async throws {
    try await withPlainTextDraft { note, read, _ in
        let stack = try #require(note.preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let size = try #require(grid.cell(atColumnIndex: 1, rowIndex: 1).contentView as? NSTextField)
        let saved = FileListSize.string("保存済み\n".utf8.count)
        #expect(size.stringValue == saved)
        read.result = .truncated
        for text in ["3", "4"] {
            note.insert(text)
            try await waitFor { note.preview.draftWait == nil && !note.preview.isUpdating }
            #expect(size.stringValue == saved + "（先頭1 MiBを表示）")
        }
        read.result = .file
        note.insert("5")
        try await waitFor { note.preview.draftWait == nil && !note.preview.isUpdating }
        #expect(size.stringValue == saved)
        #expect(plainText(in: note.preview) == "保存済み12345\n")
    }
}

// 描画に失敗した直後に取り消す場合。
@Test @MainActor func markdownDraftUndoneRightAfterAFailedDrawShowsTheFile() async throws {
    try await withDraft("保存済み\n") { note in
        _ = try await note.evaluate("renderMarkdown = () => new Promise(() => {})")
        note.web.responseTimeout = .milliseconds(1)
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try sendEditorKeys("\u{1b}", in: note.window)
        try await waitFor { note.preview.draftWait == nil && !note.preview.isUpdating }
        #expect(plainText(in: note.preview) == "保存済みと下書き\n")
        try sendEditorKeys("u", in: note.window)
        try await waitFor { note.preview.draftWait == nil && !note.preview.isUpdating }
        #expect(try await pageText(in: note.preview) == "保存済み")
        #expect(plainText(in: note.preview) == nil)
    }
}

@Test @MainActor func markdownDraftUndoneAfterAnExternalChangeShowsTheFile() async throws {
    try await withDraft("本文A\n") { note in
        try sendEditorKeys("A", in: note.window)
        note.insert("の下書き")
        try sendEditorKeys("\u{1b}", in: note.window)
        try await note.settle()
        try await note.replaceFile(with: "本文B\n")
        try await note.settle()
        #expect(try await note.text().contains("本文Aの下書き"))

        try sendEditorKeys("u", in: note.window)
        #expect(!note.pane.editorDirty)
        try await note.settle()
        #expect(try await note.text().contains("本文B"))
        try sendEditorKeys(":q\r", in: note.window)
        try await waitFor { note.pane.fileEditor == nil }
        try await note.settle()
        #expect(try await note.text().contains("本文B"))
    }
}

@Test @MainActor func markdownDraftDiscardedBeforeWebKitIsReadyIsNotDrawn() async throws {
    try await withDraft("保存済み\n") { note in
        try await note.holdColoring()
        let warm = Task { try await note.preview.warmUpAfterWindowDisplay() }
        _ = try await note.evaluate("await entered")
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try sendEditorKeys("\u{1b}", in: note.window)
        // 準備中に別のファイルを見て戻ると、このファイルの描画は準備のあとへ回る。
        try command("v", code: 9, in: note.window)
        let listing = note.browser.activePane
        try await waitFor { !listing.isLoading && listing.previewEntry?.path == note.file.path }
        for key in ["j", "k"] {
            try sendEditorKeys(key, in: note.window)
            try await waitFor { note.preview.draftWait == nil && !note.preview.isUpdating }
        }
        #expect(listing.previewEntry?.path == note.file.path && note.preview.markdownPage == nil)
        try command("h", code: 4, in: note.window)
        try sendEditorKeys(":q!\r", in: note.window)
        #expect(note.pane.fileEditor == nil)
        try await waitFor { note.preview.draftWait == nil && !note.preview.isUpdating }

        _ = try await note.evaluate("release()")
        try await warm.value
        try await note.settle()
        #expect(note.preview.markdownPage === note.web)
        #expect(try await note.text().trimmingCharacters(in: .whitespacesAndNewlines) == "保存済み")
    }
}

@Test @MainActor func markdownDraftRedrawKeepsTheSelectionForCopy() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withDraft("変わる段落\n\n残る段落\n", pasteboard: board, keyWindowCheck: { _ in true }) { note in
        try sendEditorKeys("A", in: note.window)
        note.insert("の下書き")
        try sendEditorKeys("\u{1b}", in: note.window)
        try await note.settle()
        try command("v", code: 9, in: note.window)
        let listing = note.browser.activePane
        try await waitFor { !listing.isLoading && listing.previewEntry?.path == note.file.path }
        // ペインを移ってから最初の読み直しは全体を描く。その次から、一部だけの差し替えになる。
        try await note.replaceFile(with: "外からの変更1\n")
        try await note.settle()
        // クリックは遅れてページに届き、選択を外す。届いてから選ぶ。
        _ = try await note.evaluate("globalThis.clicked = new Promise(resolve => addEventListener('mouseup', resolve, { once: true }))")
        try clickWebPreview(note.web, in: note.window)
        _ = try await note.evaluate("""
            await clicked;
            await new Promise(resolve => setTimeout(resolve, 0));
            getSelection().selectAllChildren(document.querySelectorAll('p')[1]);
            """)
        // 未保存の本文のまま、同じページを描き直す。
        let drawn = try await note.evaluate("return renderGeneration") as? Int
        try await note.replaceFile(with: "外からの変更2 \n")
        try await note.settle()
        try #require(try await note.evaluate("return renderGeneration") as? Int != drawn)
        try #require(try await note.evaluate("return getSelection().toString()") as? String == "残る段落")
        #expect(note.window.performKeyEquivalent(with: try editorKeyEvent("c", .command, "c", in: note.window)))
        try await waitFor { board.string(forType: .string) != nil && !listing.operations.isCopyPending }
        #expect(board.string(forType: .string) == "残る段落")
    }
}

// 待ち時間を通らず、ファイルの読み直しから描く場合。
@Test @MainActor func markdownDraftReadAgainWhileComposingOmitsUnconfirmedText() async throws {
    try await withDraft("本文\n") { note in
        try sendEditorKeys("A", in: note.window)
        note.insert("と下書き")
        try await note.settle()
        note.editor.textView.setMarkedText("みかくてい", selectedRange: NSRange(location: 5, length: 0),
                                           replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(note.editor.model.text.contains("みかくてい"))
        let drawn = try await note.evaluate("return renderGeneration") as? Int
        try await note.replaceFile(with: "外からの変更\n")
        try #require(try await note.evaluate("return renderGeneration") as? Int != drawn)
        #expect(note.editor.textView.hasMarkedText())
        #expect(try await note.text().trimmingCharacters(in: .whitespacesAndNewlines) == "本文と下書き")

        note.editor.textView.insertText("確定", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await note.settle()
        #expect(try await note.text().contains("本文と下書き確定"))
    }
}

@Test func markdownDraftIsCutAtTheSamePlaceAsTheSavedFile() throws {
    let file = FileManager.default.temporaryDirectory.appending(component: "tsuzura-draft-\(UUID().uuidString).md")
    defer { try? FileManager.default.removeItem(at: file) }
    let fileSystem = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    for prefix in ["", "a", "ab"] {
        let text = prefix + String(repeating: "あ", count: 400_000)
        try Data(text.utf8).write(to: file)
        let saved = try fileSystem.readTextPreview(file), draft = FileTextPreview(draft: text)
        #expect(saved.truncated && draft.truncated)
        #expect(saved.text == draft.text)
    }
    let short = FileTextPreview(draft: "本文\n")
    #expect(!short.truncated && short.text == "本文\n")
}

// 見出し・表・リスト・コードブロックが混ざった実際の文書を、指定の大きさまで繰り返す。
private func sampleMarkdown(_ bytes: Int) throws -> String {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try ["README.md", "docs/editor.md", "docs/preview.md", "docs/git-view-design.md"].map {
        try String(contentsOf: root.appending(path: $0), encoding: .utf8)
    }.joined(separator: "\n\n")
    var text = ""
    while text.utf8.count < bytes { text += source + "\n\n" }
    var data = Data(text.utf8).prefix(bytes)
    while data.last != 10 { data.removeLast() }
    return String(decoding: data, as: UTF8.self)
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private func summary(_ values: [Double]) -> String {
    let sorted = values.sorted()
    guard let last = sorted.last else { return "なし" }
    func at(_ fraction: Double) -> Double { sorted[Int(Double(sorted.count - 1) * fraction)] }
    return String(format: "中央値 %.1f / 95%% %.1f / 最大 %.1f ms", at(0.5), at(0.95), last)
}

// 予定の時刻から本文に入るまでの時間を測る。メインスレッドが詰まると、入力そのものが速くても延びる。
@MainActor private func type(_ count: Int, every interval: Duration,
                             in editor: FileEditorView) async throws -> (input: [Double], latency: [Double]) {
    let clock = ContinuousClock()
    var input: [Double] = [], latency: [Double] = []
    var due = clock.now
    for _ in 0..<count {
        due = max(due.advanced(by: interval), clock.now)
        try await clock.sleep(until: due, tolerance: .zero)
        let start = clock.now
        editor.textView.insertText("a", replacementRange: editor.textView.selectedRange())
        editor.displayIfNeeded()
        input.append(milliseconds(start.duration(to: clock.now)))
        latency.append(milliseconds(due.duration(to: clock.now)))
    }
    return (input, latency)
}

// ほかのプロセスの負荷に左右されない、メインスレッドが実際に使った時間(ミリ秒)。
@MainActor private func mainThreadCPU() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
}

private let measures = ProcessInfo.processInfo.environment["TSUZURA_PREVIEW_BENCHMARK"] == "1"

@Test(.enabled(if: measures), arguments: [16, 100, 1024])
@MainActor func markdownDraftMeasuresTyping(size: Int) async throws {
    try await withDraft(try sampleMarkdown(size * 1024 - 1024), delay: .milliseconds(300)) { note in
        await note.editor.syntaxDrawing.pending?.value
        try sendEditorKeys("50Go", in: note.window)
        try await note.settle()
        // 通知を外すと、保存時だけ描いていたときと同じ動きになる。マシンの負荷の揺れをそろえるため、交互に測る。
        let notify = note.editor.textChanged
        var results: [Bool: (input: [Double], latency: [Double], cpu: [Double])] = [false: ([], [], []), true: ([], [], [])]
        for enabled in [false, true, true, false, false, true, true, false] {
            note.editor.textChanged = enabled ? notify : nil
            // 折り返しの位置をそろえるため、毎回新しい行に打つ。
            try sendEditorKeys("\u{1b}o", in: note.window)
            try await note.settle()
            let started = mainThreadCPU()
            let typed = try await type(30, every: .milliseconds(33), in: note.editor)
            results[enabled]?.cpu.append((mainThreadCPU() - started) / 30)
            results[enabled]?.input += typed.input
            results[enabled]?.latency += typed.latency
            // 次の回へ描き直しを持ち越さない。
            note.editor.textChanged = notify
            notify?()
            try await note.settle()
        }
        for enabled in [false, true] {
            let result = try #require(results[enabled])
            let cpu = result.cpu.map { String(format: "%.2f", $0) }.joined(separator: " ")
            print("typing \(size) KiB \(enabled ? "足した後" : "足す前") 1文字のCPU=\(cpu) ms input=\(summary(result.input)) latency=\(summary(result.latency))")
        }
    }
}

@Test(.enabled(if: measures), arguments: [16, 100, 1024])
@MainActor func markdownDraftMeasuresRedraw(size: Int) async throws {
    try await withDraft(try sampleMarkdown(size * 1024 - 1024), delay: .milliseconds(1)) { note in
        await note.editor.syntaxDrawing.pending?.value
        try sendEditorKeys("50Go", in: note.window)
        try await note.settle()
        var redraw: [Double] = [], input: [Double] = [], latency: [Double] = []
        for _ in 0..<12 {
            note.insert("a")
            await note.preview.draftWait?.value
            let started = ContinuousClock.now
            // 描き直している間も打ち続ける。
            while note.preview.textRead != nil {
                note.preview.draftDelay = .seconds(60)
                let typed = try await type(1, every: .milliseconds(10), in: note.editor)
                input += typed.input
                latency += typed.latency
            }
            redraw.append(milliseconds(started.duration(to: .now)))
            note.preview.draftDelay = .milliseconds(1)
            note.insert("b")
            try await note.settle()
        }
        print("redraw \(size) KiB while typing=\(summary(redraw)) input=\(summary(input)) latency=\(summary(latency))")
        // 入力を挟まない描き直し。待ち時間の終わりから本文の差し替えまで。
        var alone: [Double] = [], cpu: [Double] = []
        note.preview.draftDelay = .milliseconds(300)
        for _ in 0..<12 {
            note.insert("c")
            // 待っている間に、エディターの色付けを済ませる。
            await note.editor.syntaxDrawing.pending?.value
            let used = mainThreadCPU()
            await note.preview.draftWait?.value
            let started = ContinuousClock.now
            await note.preview.textRead?.value
            alone.append(milliseconds(started.duration(to: .now)))
            cpu.append(mainThreadCPU() - used)
            try await note.settle()
        }
        print("redraw \(size) KiB alone=\(summary(alone)) メインスレッドのCPU=\(summary(cpu))")
    }
}

@Test(.enabled(if: measures)) @MainActor func markdownDraftMeasuresMedia() async throws {
    var files: [String: String] = [:]
    var source = ""
    for index in 0..<10 {
        files["\(index).svg"] = #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(200 + index)" height="100"></svg>"#
        source += "## 節\(index)\n\n本文\n\n![](\(index).svg)\n\n```mermaid\nflowchart LR\n  A\(index) --> B --> C\n```\n\n"
    }
    try await withDraft(source, files: files, delay: .milliseconds(1)) { note in
        try await waitFor {
            try await note.evaluate("return document.images.length === 20 && [...document.images].every(i => i.complete)") as? Bool == true
        }
        _ = try await note.evaluate("""
            globalThis.loads = 0;
            document.addEventListener("load", () => loads++, true);
            """)
        try sendEditorKeys("jjA", in: note.window)
        var redraw: [Double] = []
        for _ in 0..<12 {
            note.insert("a")
            await note.preview.draftWait?.value
            let started = ContinuousClock.now, read = try #require(note.preview.textRead)
            await read.value
            redraw.append(milliseconds(started.duration(to: .now)))
            try await note.settle()
        }
        try await note.settle()
        let loads = try await note.evaluate("return loads") as? Int
        print("media 図10・画像10 redraw=\(summary(redraw)) 読み込みのやり直し=\(try #require(loads))回")
    }
}
