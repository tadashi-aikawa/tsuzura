import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
private func readDiff(_ view: GitView, _ script: String) async throws -> String {
    await view.diffLoading?.value
    try #require(!view.diff.isHidden, "\(view.statusMessage)")
    let value = try await view.diff.evaluateJavaScript(script)
    return try #require(value as? String)
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitDiffTests {
    @Test func gitArrowAndPageKeysMoveFilesGraphAndDiff() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for name in ["a.txt", "b.txt", "c.txt"] {
                try Data(String(repeating: "line\n", count: 200).utf8).write(to: root.appending(path: name))
            }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try send("\u{f701}", code: 125, modifiers: [.function, .numericPad], to: window)
            #expect(view.state.selectedPath == "b.txt")
            try send("\u{f701}", code: 125, modifiers: [.function, .numericPad], isARepeat: true, to: window)
            #expect(view.state.selectedPath == "c.txt")
            try send("\u{f700}", code: 126, modifiers: [.function, .numericPad], to: window)
            try send("\u{f700}", code: 126, modifiers: [.function, .numericPad], to: window)
            #expect(view.state.selectedPath == "a.txt")
            await view.diffLoading?.value
            let panel = "document.querySelector('.body')"
            let height = try await readDiff(view, "String(\(panel).clientHeight)")
            #expect(height != "0")
            try send("\u{f72d}", code: 121, modifiers: .function, to: window)
            #expect(try await readDiff(view, "String(\(panel).scrollTop)") == height)
            try send("\u{f72c}", code: 116, modifiers: .function, to: window)
            #expect(try await readDiff(view, "String(\(panel).scrollTop)") == "0")
            try sendEditorKeys("/txt", in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            try #require(field.isFieldEditor && field.string == "txt")
            let path = view.state.selectedPath
            field.setSelectedRange(NSRange(location: 0, length: 0))
            try send("\u{f701}", code: 125, modifiers: [.function, .numericPad], to: window)
            #expect(field.selectedRange().location == 3 && view.state.selectedPath == path)
            try send("\u{f700}", code: 126, modifiers: [.shift, .function, .numericPad], to: window)
            #expect(field.selectedRange() == NSRange(location: 0, length: 3))
            #expect(window.firstResponder === field && view.index == 0)
            try sendEditorKeys("\u{1b}", in: window)
            try send("\u{f701}", code: 125, modifiers: [.shift, .function, .numericPad], to: window)
            #expect(view.index == 1)
            try send("\u{f700}", code: 126, modifiers: [.shift, .function, .numericPad], to: window)
            #expect(view.index == 0)
            try sendEditorKeys("Jv", in: window)
            let anchor = try #require(view.state.rangeAnchor)
            try send("\u{f701}", code: 125, modifiers: [.shift, .function, .numericPad], to: window)
            #expect(view.index == 2 && view.state.rangeAnchor == anchor)
            #expect(view.state.rangeRows.count == 2)
        }
    }

    @Test func stagingKeepsTreeAndAcceptsRapidToggles() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            for name in ["0.txt", "1.txt", "2.txt"] {
                try Data("変更\n".utf8).write(to: root.appending(path: name))
            }
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            let tree = try #require(view.treeRevision)
            let marks = "[...document.querySelectorAll('.tree .stage-mark')].map(n => n.getAttribute('aria-label')).join(',')"
            var graphs = 0
            view.graphReloaded = { graphs += 1 }
            try sendEditorKeys(" j j  ", in: window)
            try await waitFor { !pane.isOperating }
            #expect(view.treeRevision == tree)
            #expect(try await readDiff(view, marks) == "ステージ済み,ステージ済み,未ステージ")
            #expect(try await readDiff(view, "document.querySelector('.stage-count').textContent") == "ステージ済み 2 / 3件")
            #expect(view.state.file?.path == "2.txt")
            try sendEditorKeys("aac", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.commitPanel == nil)
            #expect(try await readDiff(view, marks) == "未ステージ,未ステージ,未ステージ")
            try sendEditorKeys(" c", in: window)
            try await waitFor { !pane.isOperating }
            try #require(pane.commitPanel != nil)
            try sendEditorKeys("\u{1b}ZQ", in: window)
            #expect(graphs == 0 && view.treeRevision == tree)
            #expect(try await view.reader.staging().files() == view.state.files)
        }
    }

    @Test func stagingFileInUntrackedFolderUpdatesCountWithoutReloading() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let side = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: side) }
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            for tree in [root, side] {
                let folder = tree.appending(path: "folder", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                for name in ["1.txt", "2.txt"] { try Data("新規\n".utf8).write(to: folder.appending(path: name)) }
            }
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            // 右の一覧は幅が足りないと隠れるだけで、部品は同じ値で描かれている。
            @MainActor func counts() async throws -> String {
                let value = try await view.web.evaluateJavaScript("""
                    [document.querySelector('.worktree[aria-current] .summary').firstChild.textContent.trim(),
                     ...[...document.querySelectorAll('.branch-row .meta')].map(n => n.textContent.match(/変更\\d+件/)?.[0])].join(',')
                    """)
                return try #require(value as? String)
            }
            var graphs = 0
            view.graphReloaded = { graphs += 1 }
            let rows = try #require(view.graph?.worktreeRows)
            try #require(rows.count == 2 && view.state.selection == rows[0])
            for row in rows {
                if view.state.selection != row { try sendEditorKeys("J", in: window) }
                try #require(view.state.selection == row)
                await view.diffLoading?.value
                let tree = try #require(view.treeRevision)
                #expect(try await counts().hasPrefix("未コミット変更 1件"))
                try sendEditorKeys(" ", in: window)
                try await waitFor { !pane.isOperating }
                #expect(view.treeRevision == tree)
                #expect(try await counts().hasPrefix("未コミット変更 2件"))
            }
            #expect(try await counts() == "未コミット変更 2件,変更2件,変更2件")
            #expect(graphs == 0)
            // Swiftのグラフも同じ件数なら、アプリへ戻ったときの自動更新で描き直さない。
            view.reload(automatically: true)
            await view.loading?.value
            #expect(graphs == 0)
            // 描き直したあとは、読んだグラフの件数を使う。
            try git(root, "reset", "-q")
            view.reload()
            await view.loading?.value
            #expect(graphs == 1)
            #expect(Set(try await counts().split(separator: ",").dropFirst()) == ["変更1件", "変更2件"])
        }
    }

    @Test func stagingMarkdownChangesImageSourceWithoutRebuildingTree() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "note.md")
            func photo(_ size: Int) throws {
                let image = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 3,
                    hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                try #require(image.representation(using: .jpeg, properties: [:])).write(to: root.appending(path: "photo.jpg"))
            }
            try photo(80)
            try Data("# 元\n".utf8).write(to: file)
            try git(root, "add", "note.md", "photo.jpg")
            try git(root, "commit", "-qm", "Markdown")
            try photo(100)
            let lines = (1...50).map { "本文 \($0)\n\n" }.joined()
            try Data(("# 変更\n\n![写真](photo.jpg)\n\n" + lines).utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let tree = try #require(view.treeRevision)
            let width = "String(document.querySelector('.mdd img')?.naturalWidth)"
            try await waitFor { try await readDiff(view, width) == "100" }
            let top = try await readDiff(view, """
                document.querySelector('.body').scrollTop = 250;
                String(document.querySelector('.body').scrollTop)
                """)
            try #require(top == "250")
            let position = """
                String([...document.querySelectorAll('.mdd .msg-line-body')].find(e =>
                    e.textContent.trim() === '本文 6').getBoundingClientRect().top)
                """
            let paragraph = try await readDiff(view, position)
            for stage in [GitDiffFile.Stage.staged, .unstaged] {
                let document = view.state.document
                try sendEditorKeys(" d", in: window)
                try await waitFor { !browser.activePane.isOperating }
                await view.diffLoading?.value
                #expect(browser.activePane.statusMessage.contains("ステージ操作中"))
                #expect(view.state.file?.stage == stage)
                #expect(view.state.document == document)
                try await waitFor { try await readDiff(view, width) == (stage == .staged ? "80" : "100") }
                #expect(try await readDiff(view, position) == paragraph)
                #expect(try await readDiff(view, "String(document.querySelector('.body').scrollTop)") == top)
                #expect(view.treeRevision == tree)
            }

            // Markdownへ戻った直後、showの応答が届く前でも新しい画像を読める。
            try sendEditorKeys("j", in: window)
            await view.diffLoading?.value
            try await view.diff.runScript("""
                const show = gitDiff.show;
                gitDiff.show = async (...args) => {
                    gitDiff.show = show;
                    const result = await show(...args);
                    await new Promise(resolve => { globalThis.resumeShow = resolve; });
                    return result;
                };
                """, arguments: [:])
            try sendEditorKeys("k", in: window)
            try await waitFor {
                try await view.diff.callAsyncJavaScript("return !!globalThis.resumeShow", arguments: [:],
                                                        in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            try sendEditorKeys(" ", in: window)
            try await waitFor { !browser.activePane.isOperating }
            await view.diffLoading?.value
            try await view.diff.runScript("resumeShow()", arguments: [:])
            try await waitFor { try await readDiff(view, width) == "80" }
        }
    }

    @Test(arguments: ["md", "txt"]) func stagingKeepsGraphButtonsStatusAndDiffStill(_ ext: String) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
            try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
            try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            let lines = (1...90).map { "段落 \($0)\n\n" }.joined()
            try Data(("# 追加\n\n" + lines).utf8).write(to: root.appending(path: "long.\(ext)"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            let initial = try status(pane)
            _ = try await view.web.evaluateJavaScript("""
                window.locks = 0;
                new MutationObserver(records => window.locks += records.length)
                  .observe(document.body, { subtree: true, attributeFilter: ['disabled'] });
                """)
            let repo = try #require(view.graph?.syncRepository)
            let buttons = try await view.web.evaluateJavaScript("document.querySelectorAll('.sync:enabled').length")
            try #require(buttons as? Int == 3)
            let top = try await readDiff(view, """
                window.changes = 0;
                const body = document.querySelector('.body');
                new MutationObserver(records => window.changes += records.length)
                  .observe(body, { childList: true, subtree: true });
                body.scrollTop = 90;
                String(body.scrollTop)
                """)
            try #require(top != "0")
            for key in [" ", "a"] {
                try sendEditorKeys(key, in: window)
                #expect(!pane.operations.reserve(repo, action: .fetch))
                try await waitFor { !pane.isOperating }
                await view.diffLoading?.value
                let locks = try await view.web.evaluateJavaScript("window.locks") as? Int
                #expect(locks == 0)
                #expect(try status(pane) == initial)
                #expect(try await readDiff(view, "String(window.changes)") == "0")
                #expect(try await readDiff(view, "String(document.querySelector('.body').scrollTop)") == top)
            }
            let graph = try #require(view.graph)
            try sendEditorKeys(" ", in: window)
            pane.startSync(.fetch, graph: graph)
            try await waitFor { !pane.isOperating }
            #expect(try status(pane).contains("fetchを実行できません"))
        }
    }

    @Test func stagingAndCommittingFromGitView() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "config", "user.name", "テスト")
            try git(root, "config", "user.email", "test@example.invalid")
            try git(root, "config", "core.hooksPath", "/dev/null")
            try git(root, "config", "commit.gpgSign", "false")
            let url = root.appending(path: "new.txt")
            try Data("ステージ".utf8).write(to: url)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let mark = "document.querySelector('.on .stage-mark')?.getAttribute('aria-label') ?? ''"
            #expect(try await readDiff(view, mark) == "未ステージ")
            try sendEditorKeys("c", in: window)
            #expect(pane.commitPanel == nil)
            try sendEditorKeys(" ", in: window)
            try await waitFor { !pane.isOperating && view.state.file?.stage == .staged }
            #expect(try await readDiff(view, mark) == "ステージ済み")
            try Data("追記".utf8).write(to: url)
            view.reload(automatically: true)
            await view.loading?.value
            #expect(try await readDiff(view, mark) == "一部ステージ済み")
            #expect(view.state.content == .text(old: "ステージ", new: "追記"))
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.stage-side button:last-child').click()")
            try await waitFor { view.state.file?.stagedSide == true }
            await view.diffLoading?.value
            #expect(view.state.content == .text(old: nil, new: "ステージ"))
            try sendEditorKeys("m", in: window)
            await view.diffLoading?.value
            #expect(view.state.file?.stagedSide == false)
            #expect(view.state.content == .text(old: "ステージ", new: "追記"))
            try sendEditorKeys("c", in: window)
            let panel = try #require(pane.commitPanel)
            #expect(window.firstResponder === panel.editor.textView)
            panel.editor.textView.insertText("件名\n\n本文", replacementRange: NSRange(location: NSNotFound, length: 0))
            try sendEditorKeys("\u{1b}:w\r", in: window)
            #expect(pane.commitPanel === panel && !pane.isOperating)
            try sendEditorKeys(":q\r", in: window)
            try await waitFor { !pane.isOperating && pane.commitPanel == nil && view.graph?.commits.first?.subject == "件名" }
            await view.diffLoading?.value
            #expect(window.firstResponder === view)
            #expect(view.state.content == .text(old: "ステージ", new: "追記"))
            #expect(try await readDiff(view, mark) == "未ステージ")
            try sendEditorKeys("d", in: window)
            let discard = try #require(pane.discardPanel)
            #expect(discard.target.stringValue == "new.txt")
            discard.cancel.performClick(nil)
            #expect(try String(contentsOf: url, encoding: .utf8) == "追記")
            try sendEditorKeys("D\r", in: window)
            try await waitFor { !pane.isOperating && view.state.selection?.isWorkingTree == false }
            #expect(try String(contentsOf: url, encoding: .utf8) == "ステージ")
        }
    }

    @Test func stagingCommitRefreshesEditorInBackgroundTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let original = browser.activePane
            let url = try #require(original.previewEntry?.url)
            let root = try repository(original)
            try git(root, "config", "user.name", "テスト")
            try git(root, "config", "user.email", "test@example.invalid")
            try git(root, "config", "core.hooksPath", "/dev/null")
            try git(root, "config", "commit.gpgSign", "false")
            try Data("変更".utf8).write(to: url)
            try git(root, "add", "--", url.lastPathComponent)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try sendEditorKeys("gt\r", in: window)
            try await waitFor { original.fileEditor?.gitDiff.modified.contains(0) == true }
            try sendEditorKeys("gt", in: window)
            await view.loading?.value
            await view.diffLoading?.value
            try sendEditorKeys("csubject\u{1b}ZZ", in: window)
            try await waitFor { view.graph?.commits.first?.subject == "subject" }
            try await waitFor { original.fileEditor?.gitDiff == EditorGitDiff() }
            #expect(original.fileEditor?.model.text == "変更")
        }
    }

    @Test(arguments: ["c", "C"]) func holdingShiftZDoesNotCommit(key: String) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "config", "user.name", "テスト")
            try git(root, "config", "user.email", "test@example.invalid")
            try git(root, "config", "core.hooksPath", "/dev/null")
            try git(root, "config", "commit.gpgSign", "false")
            try Data("足す".utf8).write(to: root.appending(component: "added.rtf"))
            try git(root, "add", "added.rtf")
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            let head = view.graph?.head
            @MainActor func hold() throws {
                for _ in 0..<3 { window.sendEvent(try editorKeyEvent("z", .shift, "Z", isARepeat: true, in: window)) }
            }
            try sendEditorKeys(key, in: window)
            if key == "C" {
                // 欄が開く前から離さずにいた場合も、開いた欄へ渡さない。
                try sendEditorKeys("Z", in: window)
                try await waitFor { pane.commitPanel != nil }
                try hold()
                #expect(pane.commitPanel?.editor.model.pending == "")
            } else {
                try sendEditorKeys("message\u{1b}", in: window)
            }
            let panel = try #require(pane.commitPanel)
            try sendEditorKeys("Z", in: window)
            try hold()
            // パネルの中身まで展開すると、失敗したときにテストのプロセスが落ちる。
            let waiting = !pane.isOperating && pane.commitPanel === panel
            try #require(waiting)
            try sendEditorKeys("Q", in: window)
            let closed = !pane.isOperating && pane.commitPanel == nil
            #expect(closed)
            #expect(try await view.reader.graph().head == head)
        }
    }

    @Test func stagingCommitRunsHookWithoutGraftAdviceAndKeepsRejectedDraft() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "config", "user.name", "テスト")
            try git(root, "config", "user.email", "test@example.invalid")
            try git(root, "config", "commit.gpgSign", "false")
            try git(root, "config", "advice.graftFileDeprecated", "true")
            try git(root, "config", "core.hooksPath", ".git/hooks")
            let hook = root.appending(path: ".git/hooks/pre-commit")
            try """
                #!/bin/sh
                set -e
                # betterleaksと同じく、子のGitが標準エラーに書き込んだら検査を中止する。
                diagnostic=$(git diff --cached --name-only 2>&1 >/dev/null)
                if test -n "$diagnostic"; then echo "$diagnostic" >&2; exit 1; fi
                if ! test -e .git/allow; then echo "hook rejected" >&2; exit 1; fi

                """.write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            for path in ["a.md", "b.md"] {
                try Data("本文\n".utf8).write(to: root.appending(path: path))
            }
            try git(root, "add", "a.md", "b.md")
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            let head = view.graph?.head
            try sendEditorKeys("cmessage\u{1b}:wq\r", in: window)
            try await waitFor { !pane.isOperating }
            let panel = try #require(pane.commitPanel)
            #expect(pane.statusMessage == "hook rejected")
            #expect(panel.editor.model.text == "message")
            #expect(try await view.reader.graph().head == head)
            #expect(try await view.reader.staging().count == 2)
            try Data().write(to: root.appending(path: ".git/allow"))
            try sendEditorKeys(":wq\r", in: window)
            try await waitFor { !pane.isOperating }
            let closed = pane.commitPanel == nil
            try #require(closed, "\(pane.statusMessage)")
            #expect(try await view.reader.graph().commits.first?.subject == "message")
            #expect(try await view.reader.staging().files().isEmpty)
        }
    }

    @Test func stagingCommitCancellationAndChangedIndex() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let url = root.appending(path: "draft")
            try Data("初版".utf8).write(to: url)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try sendEditorKeys("a", in: window)
            try await waitFor { !pane.isOperating && view.state.file?.stage == .staged }
            await view.diffLoading?.value
            let head = view.graph?.head
            for keys in ["\u{1b}:wq\r", "   \u{1b}ZZ", "cancel\u{1b}:q!\r", "draft\u{1b}:w\rZQ"] {
                try sendEditorKeys("c", in: window)
                try #require(pane.commitPanel != nil)
                try sendEditorKeys(keys, in: window)
                #expect(pane.commitPanel == nil && !pane.isOperating && window.firstResponder === view)
            }
            try sendEditorKeys("cmessage\u{1b}", in: window)
            let panel = try #require(pane.commitPanel)
            try Data("差し替え".utf8).write(to: url)
            try git(root, "add", "draft")
            try sendEditorKeys(":wq\r", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.commitPanel === panel && panel.editor.model.text == "message")
            #expect(try await view.reader.graph().head == head)
            try sendEditorKeys("ZQ", in: window)
            #expect(pane.commitPanel == nil)
        }
    }

    @Test func mergeAndLimitShowOnlyCompleteChanges() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "switch", "-qc", "feature")
            try Data("feature".utf8).write(to: root.appending(component: "0.rtf"))
            try git(root, "commit", "-qam", "feature")
            try git(root, "switch", "-q", "main")
            try Data("main".utf8).write(to: root.appending(component: "1.rtf"))
            try git(root, "commit", "-qam", "main")
            try git(root, "merge", "-q", "--no-ff", "feature", "-m", "merge")
            let view = try await openGraph(browser, window)
            #expect(try await readDiff(view, "document.querySelector('.file.on').title") == "0.rtf")
            #expect(view.state.files.count == 1 && view.state.content == .text(old: "text", new: "feature"))
            var reader = view.reader
            reader.limits.diffBytes = 1
            let limited = GitView(reader: reader)
            limited.frame = view.bounds
            view.addSubview(limited)
            defer { limited.stop(); limited.removeFromSuperview() }
            limited.reload()
            await limited.loading?.value
            #expect(try await readDiff(limited, "document.querySelector('.state').textContent").contains("出力上限"))
            #expect(limited.state.files.isEmpty && limited.state.content == nil)
        }
    }

    @Test func clickStillWorksAfterGraphReplyFails() async throws {
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            try await view.web.runScript("""
                const load = gitGraph.load;
                gitGraph.load = async (...args) => { await load(...args); throw Error("reply"); };
                """, arguments: [:])
            view.reload()
            await view.loading?.value
            #expect(!view.statusMessage.isEmpty)
            _ = try await view.web.evaluateJavaScript("document.querySelectorAll('.history-row')[1].click()")
            try await waitFor { view.index == 1 }
            #expect(try await readDiff(view, "document.querySelector('.file.on').title") == "0.rtf")
            // グラフの選択と絞り込みも、応答の失敗のあとでWebへ届く(Astraのレビューの3周目)。
            @MainActor func graph(_ script: String) async throws -> String? {
                try await view.web.evaluateJavaScript(script) as? String
            }
            try await waitFor {
                try await graph("String([...document.querySelectorAll('.history-row')].findIndex(row => row.getAttribute('aria-current') === 'true'))") == "1"
            }
            view.setFilter("zzzz-no-hit")
            try await waitFor { try await graph("document.querySelector('.filter-none')?.textContent ?? ''") != "" }
        }
    }

    // 応答を待つ間に動かした選択は、応答が失敗したときもグラフへ届く(Astraのレビューの4周目)。
    @Test func selectionMovedWhileGraphReplyIsPendingIsDrawnAfterItFails() async throws {
        try await withBrowser { browser, window in
            _ = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            #expect(view.index == 0)
            try await view.web.runScript("""
                const load = gitGraph.load;
                gitGraph.load = async (...args) => {
                  await load(...args);
                  await new Promise(resolve => { globalThis.failReply = resolve; });
                  throw Error("reply");
                };
                """, arguments: [:])
            view.reload()
            // 描き終えて応答を止めている間に選択を動かし、動かしてから応答を失敗させる。
            try await waitFor {
                try await view.web.callAsyncJavaScript("return !!globalThis.failReply", arguments: [:],
                                                       in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            view.move(by: 1)
            try await view.web.runScript("failReply()", arguments: [:])
            await view.loading?.value
            #expect(view.index == 1 && !view.statusMessage.isEmpty)
            try await waitFor {
                try await view.web.evaluateJavaScript("String([...document.querySelectorAll('.history-row')].findIndex(row => row.getAttribute('aria-current') === 'true'))") as? String == "1"
            }
        }
    }

    @Test func repeatedDisplayPathsRemainSeparateRowsInCoreOrder() async throws {
        let web = WebPreview(content: .gitDiff)
        try await web.prepareIfNeeded()
        try await web.runScript("""
            const files = ["z", "a", "�", "�"].map(path => ({ path, status: "modified" }));
            return gitDiff.select(JSON.stringify(files), 1, 3, 1);
            """, arguments: [:])
        let rows = try await web.evaluateJavaScript("[...document.querySelectorAll('.file')].map(f => f.title)")
        let index = try await web.evaluateJavaScript("document.querySelector('.file.on').dataset.index")
        #expect(rows as? [String] == ["z", "a", "�", "�"])
        #expect(index as? String == "3")
    }

    @Test func treePathsAndListingFollowFilesAndCollapsedFolders() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(path: "src/sub dir", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(component: ".secret.txt")
            try Data("text".utf8).write(to: file)
            try Data("next".utf8).write(to: folder.appending(component: "next.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try #require(view.state.file?.path == "src/sub dir/.secret.txt")

            @MainActor func checkCopies(_ name: String, _ absolute: String, _ relative: String) throws {
                for (keys, expected) in [("yf", name), ("yp", absolute), ("yr", relative)] {
                    try sendEditorKeys(keys, in: window)
                    #expect(board.string(forType: .string) == expected)
                    #expect(browser.activePane === pane && window.firstResponder === view)
                }
            }
            try checkCopies(".secret.txt", file.path, "src/sub dir/.secret.txt")
            try sendEditorKeys("o", in: window)
            let held = try editorKeyEvent("o", [], "o", isARepeat: true, in: window)
            window.sendEvent(held)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            window.sendEvent(held)
            #expect(browser.activePane.inputMode == .navigation)
            #expect(browser.activePane.directoryPath == folder.path)
            #expect(browser.activePane.previewEntry?.path == file.path)
            #expect(browser.activePane.fileEditor == nil)
            try sendEditorKeys("q", in: window)
            #expect(browser.activePane.gitView === view)

            let click = "document.querySelector('summary.dir').click()"
            _ = try await view.diff.evaluateJavaScript(click)
            try await waitFor { view.state.visibleFiles == [] && view.state.selectedFolder != nil }
            #expect(try await readDiff(view, "document.querySelector('.dir.on .dir-name').textContent") == "src/sub dir")
            try checkCopies("sub dir", folder.path, "src/sub dir")
            try sendEditorKeys("o", in: window)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            #expect(browser.activePane.directoryPath == folder.path)
            try sendEditorKeys("q", in: window)
            _ = try await view.diff.evaluateJavaScript(click)
            try await waitFor { view.state.visibleFiles == [0, 1] }
            try sendEditorKeys("jyr", in: window)
            #expect(board.string(forType: .string) == "src/sub dir/.secret.txt")
            #expect(try await readDiff(view, "document.querySelector('.file.on').title") == "src/sub dir/.secret.txt")
        }
    }

    @Test func copyFlashesOnlyTheSelectedTreeName() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for name in ["a", "b"] { try Data().write(to: folder.appending(component: name)) }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let highlighted = """
                [...document.querySelectorAll('.side-scroll :is(.name, .dir-name) > span')]
                  .filter(el => getComputedStyle(el).backgroundColor !== 'rgba(0, 0, 0, 0)')
                  .map(el => el.textContent).join(',')
                """
            browser.activePane.feedbackTimeScale = 4
            try sendEditorKeys("yf", in: window)
            try await waitFor { try await readDiff(view, highlighted) == "a" }
            try await waitFor { try await readDiff(view, highlighted).isEmpty }

            browser.activePane.feedbackTimeScale = 100
            try sendEditorKeys("jyp", in: window)
            try await waitFor { try await readDiff(view, highlighted) == "b" }
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            #expect(try await readDiff(view, highlighted).isEmpty)
            try sendEditorKeys("yp", in: window)
            try await waitFor { try await readDiff(view, highlighted) == "b" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary.dir').click()")
            try await waitFor { view.state.selectedFolder != nil }
            #expect(try await readDiff(view, highlighted).isEmpty)
            try sendEditorKeys("yr", in: window)
            try await waitFor { try await readDiff(view, highlighted) == "src" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary.dir').click()")
            try await waitFor { view.state.visibleFiles == [0, 1] }
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, highlighted).isEmpty)
        }
    }

    @Test func copyWhileRefreshingWaitsForTheNewTree() async throws {
        let web = WebPreview(content: .gitDiff)
        try await web.prepareIfNeeded()
        try await web.runScript("""
            const files = JSON.stringify([{ path: "old", status: "modified" }]);
            await gitDiff.select(files, 1, 0, 1);
            gitDiff.pending(2);
            gitDiff.highlightCopy(2, null, 10000);
            """, arguments: [:])
        let selected = "document.querySelector('.side-scroll.copied .file.on')?.title ?? ''"
        #expect(try await web.evaluateJavaScript(selected) as? String == "")
        try await web.runScript("""
            const files = JSON.stringify([{ path: "new", status: "modified" }]);
            await gitDiff.select(files, 2, 0, 2);
            """, arguments: [:])
        #expect(try await web.evaluateJavaScript(selected) as? String == "new")
    }

    @Test func folderSelectionSurvivesDeferredContentAndReload() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let sub = root.appending(path: "src/sub", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data(String(repeating: "line\n", count: 5001).utf8).write(to: sub.appending(component: "many"))
            let sibling = root.appending(path: "src/other")
            try Data().write(to: sibling)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try #require(view.state.content == .deferred)
            let previous = view.state.revision
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary.dir').click()")
            try await waitFor { view.state.selectedPath == "src" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.body-open').click()")
            try await waitFor { view.state.revision > previous }
            let selected = "document.querySelector('.dir.on .dir-name')?.textContent ?? ''"
            #expect(try await readDiff(view, selected) == "src")
            try sendEditorKeys("yr", in: window)
            #expect(board.string(forType: .string) == "src")

            // 分岐が消えても src/sub へまとめず、選んだ src の行を残す。
            try FileManager.default.removeItem(at: sibling)
            view.reload(automatically: true)
            await view.loading?.value
            #expect(try await readDiff(view, selected) == "src")
            try sendEditorKeys("R", in: window)
            await view.loading?.value
            #expect(try await readDiff(view, selected) == "src")
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.gitView == nil && !browser.activePane.isLoading }
            window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
            #expect(browser.activePane.inputMode == .navigation)
            #expect(browser.activePane.directoryPath == root.appending(component: "src").path)
        }
    }

    @Test func deletedFileStillHasAPathButMissingOrLinkedFolderDoesNotOpen() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(component: "gone", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(component: "old"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "add")
            try git(root, "rm", "-qr", "gone")
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try sendEditorKeys("yro", in: window)
            #expect(board.string(forType: .string) == "gone/old")
            await pane.gitRootTask?.value
            #expect(browser.activePane === pane)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root)
            try sendEditorKeys("o", in: window)
            await pane.gitRootTask?.value
            #expect(browser.activePane === pane)
        }
    }

    @Test(arguments: [false, true])
    func folderMovementAfterHiddenTreeRefresh(inEditor: Bool) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let folder = root.appending(path: "src")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("編集".utf8).write(to: folder.appending(path: "a.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try sendEditorKeys(inEditor ? "\r" : "gt", in: window)
            try await waitFor { inEditor ? view.isHidden : view.window == nil }
            try Data("追加".utf8).write(to: folder.appending(path: "b.txt"))
            view.reload(automatically: true)
            await view.loading?.value
            await view.diffLoading?.value
            try await waitFor { view.state.visibleFiles == [0, 1] }
            try sendEditorKeys(inEditor ? ":q\r" : "gt", in: window)
            try await waitFor { browser.activePane === pane && !view.isHidden }
            await view.loading?.value
            await view.diffLoading?.value
            try sendEditorKeys("k", in: window)
            #expect(view.state.selectedPath == "src")
        }
    }

    @Test func folderActionsIncludeHiddenDescendantsAndKeepSiblingChanges() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let paths = ["src/lib/a", "src/b", "src2/c"]
            for path in paths {
                let url = root.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("元".utf8).write(to: url)
            }
            try git(root, "add", "src", "src2")
            try git(root, "commit", "-qm", "元")
            for path in paths { try Data("編集".utf8).write(to: root.appending(path: path)) }
            try git(root, "add", "src/b")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let mark = "document.querySelector('.dir.on .stage-mark')?.getAttribute('aria-label') ?? ''"
            await view.diffLoading?.value
            try sendEditorKeys("k", in: window)
            #expect(view.state.selectedPath == "src/lib")
            try sendEditorKeys("k", in: window)
            #expect(view.state.selectedPath == "src")
            #expect(try await readDiff(view, mark) == "一部ステージ済み")
            try sendEditorKeys(" ", in: window)
            try await waitFor { !pane.isOperating }
            #expect(try await readDiff(view, mark) == "ステージ済み")
            #expect(view.state.files.map(\.stage) == [.staged, .staged, .unstaged])
            // 2打目が実行される前に別のフォルダへ移っても、どちらもsrc配下を操作する。
            try sendEditorKeys("  Gk", in: window)
            #expect(view.state.selectedPath == "src2")
            try await waitFor { !pane.isOperating }
            #expect(view.state.files.map(\.stage) == [.staged, .staged, .unstaged])
            try sendEditorKeys("gg", in: window)
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary.dir').click()")
            try await waitFor { view.state.visibleFiles == [2] }
            try sendEditorKeys(" j", in: window)
            #expect(view.state.selectedPath == "src2")
            try await waitFor { !pane.isOperating }
            #expect(view.state.files.map(\.stage) == [.unstaged, .unstaged, .unstaged])
            try sendEditorKeys("kd", in: window)
            let panel = try #require(pane.discardPanel)
            #expect(panel.target.stringValue == "src/" && panel.count.stringValue == "2件")
            #expect(panel.title.stringValue.contains("フォルダ内"))
            #expect(panel.restore.title == "2件を戻す  Enter")
            try sendEditorKeys("\u{1b}", in: window)
            #expect(view.state.selectedPath == "src")
            for path in paths { #expect(try String(contentsOf: root.appending(path: path), encoding: .utf8) == "編集") }
            try sendEditorKeys("d\r", in: window)
            try await waitFor { !pane.isOperating && view.state.files.count == 1 }
            for path in paths.prefix(2) { #expect(try String(contentsOf: root.appending(path: path), encoding: .utf8) == "元") }
            #expect(try String(contentsOf: root.appending(path: "src2/c"), encoding: .utf8) == "編集")
        }
    }

    @Test func selectionFollowsTreeAndSurvivesReload() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for path in ["A/a.txt", "A/b.txt", "B/c.txt", "last.txt"] {
                let url = root.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(path.utf8).write(to: url)
            }
            let view = try await openGraph(browser, window)
            let selected = "document.querySelector('.file.on').title"
            #expect(try await readDiff(view, selected) == "A/a.txt")
            #expect(view.state.content == .text(old: nil, new: "A/a.txt"))
            #expect(try await readDiff(view, "document.querySelector('.src').textContent").contains("A/a.txt"))
            try sendEditorKeys("k", in: window)
            #expect(view.state.fileIndex == 0)
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary').click()")
            try await waitFor { view.state.visibleFiles == [2, 3] }
            try sendEditorKeys("G", in: window)
            #expect(try await readDiff(view, selected) == "last.txt")
            #expect(view.state.content == .text(old: nil, new: "last.txt"))
            try sendEditorKeys("gg", in: window)
            #expect(view.state.selectedPath == "A")
            try sendEditorKeys("j", in: window)
            #expect(view.state.selectedPath == "B")
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, selected) == "B/c.txt")
            #expect(view.state.content == .text(old: nil, new: "B/c.txt"))
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, selected) == "last.txt")
            try sendEditorKeys("kjjj", in: window)
            #expect(try await readDiff(view, selected) == "last.txt")
            _ = try await view.diff.evaluateJavaScript("document.querySelector('[data-index=\"2\"]').click()")
            try await waitFor { view.state.fileIndex == 2 }
            try sendEditorKeys("R", in: window)
            await view.loading?.value
            #expect(try await readDiff(view, selected) == "B/c.txt")
            try sendEditorKeys("J", in: window)
            #expect(try await readDiff(view, "document.querySelector('.state').textContent").contains("変更のあるファイルはありません"))
            try sendEditorKeys("J", in: window)
            #expect(try await readDiff(view, selected) == "0.rtf")
            #expect(view.state.content == .text(old: nil, new: "text"))
            try sendEditorKeys("KK", in: window)
            #expect(try await readDiff(view, selected) == "A/a.txt")
            try send("j", code: 38, isARepeat: true, to: window)
            let obsolete = try #require(view.diffLoading)
            try sendEditorKeys("jjjk", in: window)
            await obsolete.value
            #expect(obsolete.isCancelled)
            #expect(try await readDiff(view, selected) == "B/c.txt")
            #expect(view.state.content == .text(old: nil, new: "B/c.txt"))
            try send("J", code: 38, modifiers: .shift, isARepeat: true, to: window)
            let pending = try #require(view.diffLoading)
            let revision = view.state.revision
            try sendEditorKeys("q", in: window)
            await pending.value
            #expect(pending.isCancelled && view.state.revision == revision && view.state.files.isEmpty)
        }
    }

    @Test func rowChangeKeepsOldTreeAndBodyUntilBothAreReady() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("before".utf8).write(to: root.appending(component: "a"))
            try Data("other".utf8).write(to: root.appending(component: "b"))
            let view = try await openGraph(browser, window)
            let title = "document.querySelector('.file.on').title"
            #expect(try await readDiff(view, title) == "a")
            let old = view.state.revision
            // WebKit の応答を止めて、旧ツリーが操作できない期間を確実に作る。
            try await view.diff.runScript("""
                const select = gitDiff.select;
                gitDiff.select = async (...args) => {
                    if (args[3] > old) {
                        await new Promise(resolve => { globalThis.resumeTree = resolve; });
                    }
                    return select(...args);
                };
                """, arguments: ["old": old])
            try send("J", code: 38, modifiers: .shift, isARepeat: true, to: window)
            #expect(!view.diff.isHidden && view.diff.alphaValue < 1)
            try await waitFor {
                try await view.diff.evaluateJavaScript("String(document.body.inert)") as? String == "true"
            }
            try await view.diff.runScript("""
                document.querySelectorAll('.file')[1].click();
                await gitDiff.show(old, { message: 'obsolete' });
                await gitDiff.select('[]', old, -1, old);
                """, arguments: ["old": old])
            let snapshot = try await view.diff.evaluateJavaScript("""
                [document.querySelector('.file.on').title, document.querySelector('.src').textContent.includes('before')]
                """)
            #expect((snapshot as? [Any])?.first as? String == "a")
            #expect((snapshot as? [Any])?.last as? Bool == true)
            #expect(view.state.file == nil)
            try await waitFor {
                try await view.diff.callAsyncJavaScript("return !!globalThis.resumeTree", arguments: [:],
                                                        in: nil, contentWorld: .defaultClient) as? Bool == true
            }
            try await view.diff.runScript("resumeTree()", arguments: [:])
            #expect(try await readDiff(view, "document.querySelector('.state').textContent").contains("ありません"))
            #expect(view.diff.alphaValue == 1)
            #expect(try await readDiff(view, "String(document.body.inert)") == "false")
        }
    }

    @Test func repeatedRowMovesRestoreTheLastTreeAndDiff() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for name in ["target", "middle", "latest"] {
                try Data("body-\(name)".utf8).write(to: root.appending(component: name))
                try git(root, "add", name)
                try git(root, "commit", "-qm", name)
            }
            try Data("working".utf8).write(to: root.appending(component: "dirty"))
            let view = try await openGraph(browser, window)
            let title = "document.querySelector('.file.on').title"
            try #require(try await readDiff(view, title) == "dirty")
            for _ in 0..<3 {
                try send("J", code: 38, modifiers: .shift, isARepeat: true, to: window)
                #expect(!view.diff.isHidden && view.diff.alphaValue < 1)
            }
            #expect(view.index == 3)
            #expect(try await readDiff(view, title) == "target")
            #expect(try await readDiff(view, "document.querySelector('.src').textContent").contains("body-target"))
            #expect(view.state.file?.path == "target" && view.state.content == .text(old: nil, new: "body-target"))
            #expect(view.diff.alphaValue == 1)
            #expect(try await readDiff(view, "String(document.body.inert)") == "false")
        }
    }

    @Test func automaticGraphChangeKeepsCommitTreeAndScroll() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try FileManager.default.createDirectory(at: root.appending(path: "dir"), withIntermediateDirectories: false)
            try Data("short".utf8).write(to: root.appending(path: "dir/a"))
            try Data(String(repeating: "line\n", count: 250).utf8).write(to: root.appending(path: "long.txt"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "files")
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try sendEditorKeys("j", in: window)
            await view.diffLoading?.value
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary').click()")
            try await waitFor { view.state.visibleFiles == [1] }
            try sendEditorKeys("G", in: window)
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            #expect(view.state.selectedFolder == nil)
            let offset = "String(document.querySelector('.body').scrollTop)"
            let bottom = try await readDiff(view, offset)
            try #require(bottom != "0")
            try Data("dirty".utf8).write(to: root.appending(path: "other"))
            view.reload(automatically: true)
            await view.loading?.value
            #expect(view.index == 1)
            #expect(try await readDiff(view, offset) == bottom)
            #expect(try await readDiff(view, "String(document.querySelector('details').open)") == "false")
            #expect(view.state.visibleFiles == [1] && view.state.file?.path == "long.txt")
        }
    }

    @Test func scrollAndReloadWithSameDirtyCount() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(component: "0.rtf")
            let lines = String(repeating: "first\n", count: 250)
            try Data(lines.utf8).write(to: file)
            let view = try await openGraph(browser, window)
            let offset = "String(document.querySelector('.body').scrollTop)"
            #expect(try await readDiff(view, offset) == "0")
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            let middle = try await readDiff(view, offset)
            #expect(middle != "0")
            window.sendEvent(try editorKeyEvent("u", .command, "u", in: window))
            #expect(try await readDiff(view, offset) == "0")
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            let scrolled = try await readDiff(view, offset)
            #expect(scrolled != middle && scrolled != "0")
            try sendEditorKeys("G", in: window)
            #expect(try await readDiff(view, offset) == scrolled)
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.src').id = 'kept'")
            view.reload(automatically: true)
            await view.loading?.value
            #expect(try await readDiff(view, offset) == scrolled)
            #expect(try await readDiff(view, "document.querySelector('.src').id") == "kept")
            try sendEditorKeys("gg", in: window)
            #expect(try await readDiff(view, offset) == scrolled)
            try Data(lines.replacingOccurrences(of: "first", with: "second").utf8).write(to: file)
            view.reload(automatically: true)
            await view.loading?.value
            #expect(try await readDiff(view, "document.querySelector('.src').textContent").contains("second"))
        }
    }

    @Test func changeColorsFollowAppearance() async throws {
        try await withBrowser { _, window in
            let web = WebPreview(content: .gitDiff)
            window.contentView?.addSubview(web)
            try await web.prepareIfNeeded()
            for (revision, dark) in [(1, true), (3, false)] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try await web.runScript("""
                    gitDiff.layout('unified');
                    return gitDiff.select(JSON.stringify([{ path: 'a.js', status: 'modified' }]), revision, 0, revision,
                        { oldText: 'const id = 123; // fetch previous state',
                          newText: 'const id = 456; // fetch current state' }, false);
                    """, arguments: ["revision": revision])
                // 外観が替わってから差分ライブラリのテーマが追いつくまで待つ。
                let theme = "document.querySelector('.diff-tailwindcss-wrapper')?.dataset.theme"
                try await waitFor {
                    try await web.evaluateJavaScript(theme) as? String == (dark ? "dark" : "light")
                }
                let colors = try await web.runScriptString("""
                    const marks = [...document.querySelectorAll('.hljs-comment [data-diff-highlight]')];
                    const result = marks.flatMap(mark => [
                        getComputedStyle(mark.closest('td')).backgroundColor,
                        getComputedStyle(mark).backgroundColor,
                        getComputedStyle(mark).color
                    ]);
                    const number = document.querySelector('.hljs-number [data-diff-highlight]');
                    result.push(getComputedStyle(number).color === getComputedStyle(number.parentElement).color ? 'plain' : 'tinted');
                    await gitDiff.select(JSON.stringify([{ path: 'a.md', status: 'modified' }]), revision, 0, revision,
                        { oldText: '[地図](map.md) は [西口](west.md) です。',
                          newText: '[地図](map.md) は [東口](east.md) です。', markdown: true }, true);
                    const link = document.querySelector('.mark-ins .tok-link');
                    const plain = document.querySelector('.tok-link');
                    if (!link || !plain) return 'リンクの描画に失敗';
                    result.push(getComputedStyle(link).color === getComputedStyle(plain).color ? 'plain' : getComputedStyle(link).color);
                    return result.join('|');
                    """, arguments: ["revision": revision + 1])
                let expected = dark ? [
                    "rgb(70, 41, 39)", "rgb(119, 60, 55)", "rgb(201, 210, 219)",
                    "rgb(30, 57, 43)", "rgb(40, 99, 68)", "rgb(201, 210, 219)",
                    "tinted", "rgb(144, 202, 255)",
                ] : [
                    "rgb(252, 236, 235)", "rgb(246, 205, 201)", "rgb(106, 115, 125)",
                    "rgb(231, 243, 237)", "rgb(200, 233, 215)", "rgb(106, 115, 125)",
                    "plain", "plain",
                ]
                #expect(colors == expected.joined(separator: "|"))
            }
        }
    }

    @Test func restrictedWebContentAndTheme() async throws {
        let server = try PreviewHTTPProbe()
        defer { server.stop() }
        let probe = try await server.url()
        _ = try await URLSession.shared.data(from: probe)
        try await withBrowser { browser, window in
            window.appearance = NSAppearance(named: .aqua)
            let root = try repository(browser.activePane)
            let path = "<img src=x onerror=alert(1)>.swift"
            let source = "let text = \"<script>alert(1)</script><img src='\(probe.absoluteString)'>\"\n"
            try Data(source.utf8).write(to: root.appending(component: path))
            let view = try await openGraph(browser, window)
            let web = view.diff
            #expect(try await readDiff(view, "document.querySelector('.file.on').title") == path)
            #expect(try await readDiff(view, "typeof gitDiff") == "undefined")
            #expect(!web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
            let checks = try await web.callAsyncJavaScript("""
                const img = new Image();
                img.src = url;
                await img.decode().catch(() => {});
                const policy = document.querySelector('meta[http-equiv]').content;
                return [typeof gitDiff === 'object', policy.includes("default-src 'none'"),
                    !policy.includes('unsafe-eval'), !document.querySelector('img,script'),
                    document.querySelector('.src').textContent.includes('<script>alert(1)</script>'),
                    !!document.querySelector('.file.on .tree-icon svg'),
                    !!document.querySelector('[data-start][class*=hljs]'),
                    document.querySelector('.file.on').clientHeight === 26];
                """, arguments: ["url": probe.absoluteString], in: nil, contentWorld: .defaultClient)
            #expect(checks as? [Bool] == Array(repeating: true, count: 8))
            #expect(server.requests == 1)
            let theme = "document.querySelector('.diff-tailwindcss-wrapper').dataset.theme"
            #expect(try await readDiff(view, theme) == "light")
            window.appearance = NSAppearance(named: .darkAqua)
            try await waitFor { try await readDiff(view, theme) == "dark" }
            // バーのボタンは並べ方の切り替えだけ。Markdownでないファイルに描画・ソースは出さない。
            #expect(try await readDiff(view, "[...document.querySelectorAll('.bar button')].map(b => b.textContent).join(' ')") == "左右 1列")
        }
    }

    @Test func fileKindsAndExplicitCalculation() async throws {
        try await withBrowser { browser, window in
            // 同じ内容の削除が2件あると Git はどちらも改名元にできる。
            try Data("rename".utf8).write(to: URL(filePath: browser.activePane.directoryPath).appending(component: "1.rtf"))
            let root = try repository(browser.activePane)
            try git(root, "mv", "1.rtf", "renamed.txt")
            try git(root, "rm", "-q", "0.rtf")
            try Data([0, 1]).write(to: root.appending(component: "binary"))
            try Data(repeating: 65, count: 600_000).write(to: root.appending(component: "huge"))
            try FileManager.default.createSymbolicLink(atPath: root.appending(component: "link").path,
                                                       withDestinationPath: "2.rtf")
            try Data(String(repeating: "line\n", count: 5001).utf8).write(to: root.appending(component: "many"))
            let view = try await openGraph(browser, window)
            let reason = "document.querySelector('.state').textContent"
            await view.diffLoading?.value
            #expect(view.state.file?.status == .deleted)
            #expect(view.state.content == .text(old: "text", new: nil))
            try sendEditorKeys("\r", in: window)
            let pane = browser.activePane
            try await waitFor { (try? status(pane)) == "作業ツリーにありません" }
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, reason).contains("バイナリ"))
            var external: URL?
            pane.openExternally = { external = $0 }
            try sendEditorKeys("\r", in: window)
            await pane.fileRead?.value
            #expect(try status(pane) == "このファイルはエディターで開けません")
            #expect(external == nil && pane.fileEditor == nil)
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, reason).contains("大きすぎる"))
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, reason).contains("読み取れません"))
            try sendEditorKeys("\r", in: window)
            await pane.fileRead?.value
            #expect(try status(pane).contains("シンボリックリンク"))
            #expect(external == nil && pane.fileEditor == nil)
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, reason).contains("表示する"))
            let previous = view.state.revision
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.body-open').click()")
            try await waitFor { view.state.revision > previous }
            #expect(try await readDiff(view, "String(document.querySelectorAll('tr.diff-line[data-state=diff]').length)") == "5001")
            try sendEditorKeys("j", in: window)
            #expect(try await readDiff(view, reason).contains("名前だけ"))
            #expect(view.state.file?.oldPath == "1.rtf")
        }
    }

    @Test func gitEditorRejectsLinksOutsideWorktreeAndNonText() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let manager = FileManager.default
            let outside = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            try manager.createDirectory(at: outside, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: outside) }
            let target = outside.appending(component: "file")
            try Data("outside".utf8).write(to: target)
            let folder = root.appending(component: "folder", directoryHint: .isDirectory)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("inside".utf8).write(to: folder.appending(component: "file"))
            try manager.createSymbolicLink(at: root.appending(component: "link"), withDestinationURL: target)
            try Data([0xff]).write(to: root.appending(component: "test.command"))
            try Data(repeating: 65, count: EditorFile.limit + 1).write(to: root.appending(component: "too-large"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try manager.moveItem(at: folder, to: outside.appending(component: "original"))
            try manager.createSymbolicLink(at: folder, withDestinationURL: outside)
            var external: URL?
            pane.openExternally = { external = $0 }
            for (index, path) in ["folder/file", "link", "test.command", "too-large"].enumerated() {
                if index > 0 { try sendEditorKeys("j", in: window) }
                try #require(view.state.file?.path == path)
                try sendEditorKeys("\r", in: window)
                await pane.fileRead?.value
                #expect(try status(pane).contains(index < 2 ? "シンボリックリンク" : "エディターで開けません"))
                #expect(pane.fileEditor == nil && external == nil)
            }
        }
    }

    @Test func enterOpensAfterListingWhileWebKitRepliesArePending() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("first".utf8).write(to: root.appending(component: "0.rtf"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            // グラフと差分の応答を両方止め、描画のタイムアウトで開けた場合も区別する。
            for (web, method) in [(view.web, "gitGraph.load"), (view.diff, "gitDiff.select")] {
                try await web.runScript("""
                    const draw = \(method);
                    \(method) = async (...args) => {
                        await new Promise(resolve => { globalThis.resumeDraw = resolve; });
                        return draw(...args);
                    };
                    """, arguments: [:])
            }
            try Data("second".utf8).write(to: root.appending(component: "1.rtf"))
            view.reload(automatically: true)
            try sendEditorKeys("\r", in: window)
            for web in [view.web, view.diff] {
                try await waitFor {
                    try await web.callAsyncJavaScript("return !!globalThis.resumeDraw", arguments: [:],
                                                      in: nil, contentWorld: .defaultClient) as? Bool == true
                }
            }
            await pane.fileRead?.value
            #expect(view.state.files.count == 2)
            #expect(pane.fileEditor?.model.text == "first")
            #expect(view.loading != nil && !view.diff.isHidden && view.diff.alphaValue < 1)
            for web in [view.web, view.diff] { try await web.runScript("resumeDraw()", arguments: [:]) }
            await view.loading?.value
            await view.diffLoading?.value
            #expect(view.statusMessage.isEmpty && view.diff.alphaValue == 1)
        }
    }

    @Test(arguments: [false, true])
    func openDuringAutomaticRefresh(changed: Bool) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(component: "0.rtf")
            try Data("first".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try Data("second".utf8).write(to: root.appending(component: "1.rtf"))
            if changed { try Data("text".utf8).write(to: file) }
            try sendEditorKeys("\r", in: window)
            view.reload(automatically: true)
            await pane.fileRead?.value
            await view.loading?.value
            await view.diffLoading?.value
            if changed {
                #expect(view.state.file?.path == "1.rtf" && pane.fileEditor == nil)
                #expect(try status(pane).contains("選択中のファイルが変わった"))
            } else {
                #expect(view.state.files.count == 2 && pane.fileEditor?.model.text == "first")
            }
        }
    }

    @Test(arguments: [":q\r", ":wq\r", ":x\r", "ZZ", "ZQ", ":q!\r"])
    func editorReturnsToSameFile(close: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(component: "1.txt")
            try Data("other".utf8).write(to: root.appending(component: "0.txt"))
            try Data("current".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            await view.diffLoading?.value
            try sendEditorKeys("j", in: window)
            await view.diffLoading?.value
            let previous = pane.fileRead
            try send("e", code: 14, isARepeat: true, to: window)
            #expect(pane.fileRead == previous)
            try send("\r", code: 36, isARepeat: true, to: window)
            #expect(pane.fileRead == previous)
            try sendEditorKeys("\r", in: window)
            #expect(pane.fileRead != previous)
            try await waitFor { pane.fileEditor != nil }
            #expect(pane.fileEditor?.model.text == "current" && view.isHidden)
            for (key, code) in [("v", UInt16(9)), ("s", UInt16(1))] {
                try command(key, code: code, in: window)
                #expect(try status(pane).contains("Gitビューは分割できません"))
            }
            if close != ":q\r" { try sendEditorKeys("x", in: window) }
            try sendEditorKeys(close, in: window)
            try await waitFor { pane.fileEditor == nil }
            await view.loading?.value
            await view.diffLoading?.value
            #expect(!view.isHidden && window.firstResponder === view)
            #expect(view.state.selection == .uncommitted && view.state.file?.path == "1.txt")
            let saved = [":wq\r", ":x\r", "ZZ"].contains(close)
            #expect(view.state.content == .text(old: "text", new: saved ? "urrent" : "current"))
        }
    }

    @Test func listingOpensEarlierCommitInTheOnlyWorktree() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let first = try #require(view.graph?.commits.first { $0.parents.isEmpty }?.hash)
            try #require(view.selectCommit(first))
            await view.diffLoading?.value
            let path = try #require(view.state.selectedPath)
            try sendEditorKeys("o", in: window)
            await pane.gitRootTask?.value
            try #require(browser.activePane !== pane)
            try await waitFor { !browser.activePane.isLoading }
            #expect(browser.activePane.previewEntry?.path == root.appending(path: path).path)
        }
    }

    @Test func listingOpensCleanWorktreeForBranchAndChecksItAgainBeforeOpening() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let side = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: side) }
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            let folder = side.appending(component: "src", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = folder.appending(component: "side.txt")
            try Data("初版".utf8).write(to: file)
            try git(side, "add", "src")
            try git(side, "commit", "-qm", "追加")
            try Data("改訂".utf8).write(to: file)
            try git(side, "commit", "-qam", "更新")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let tree = try #require(view.graph?.worktrees.first { !$0.current })
            try #require(tree.dirtyCount == 0)
            let head = try #require(tree.head)
            let parent = try #require(view.graph?.commits.first { $0.hash == head }?.parents.first)
            for hash in [head, parent] {
                try #require(view.selectCommit(hash))
                await view.diffLoading?.value
                try #require(view.state.pin == nil && view.state.selectedPath == "src/side.txt")
                try sendEditorKeys("o", in: window)
                await pane.gitRootTask?.value
                try #require(browser.activePane !== pane)
                try await waitFor { !browser.activePane.isLoading }
                #expect(browser.activePane.previewEntry?.path == file.resolvingSymlinksInPath().path)
                try sendEditorKeys("q", in: window)
            }

            // 共通の履歴で固定を外すと、開く先がsideからmainに変わる。
            _ = try await view.web.evaluateJavaScript("document.querySelector(`.history-row [data-focus-ref='refs/heads/side']`).click()")
            try await waitFor { view.state.pin == .branch("refs/heads/side") }
            let common = try #require(view.graph?.commits.first { $0.parents.isEmpty }?.hash)
            try #require(view.selectCommit(common))
            await view.diffLoading?.value
            try #require(view.state.selectedPath != nil)
            try sendEditorKeys("\r", in: window)
            view.cancelRange()
            await pane.fileRead?.value
            #expect(pane.fileEditor == nil)
            #expect(pane.statusMessage == "選択中のファイルが変わったため開けません")
            try #require(view.selectCommit(common, pin: .branch("refs/heads/side")))
            try sendEditorKeys("o", in: window)
            view.cancelRange()
            await pane.gitRootTask?.value
            #expect(browser.activePane === pane)
            #expect(pane.statusMessage == "選択中の項目が変わったため開けません")
            #expect(view.state.pin == nil)
            try #require(view.selectCommit(head, pin: .branch("refs/heads/side")))
            try #require(view.selectCommit(parent))
            await view.diffLoading?.value
            _ = try await view.diff.evaluateJavaScript("document.querySelector('summary.dir').click()")
            try await waitFor { view.state.activeFolder != nil }
            try sendEditorKeys("yp", in: window)
            await pane.operations.pathCopyTask?.value
            #expect(board.string(forType: .string) == folder.resolvingSymlinksInPath().path)
            try sendEditorKeys("\r", in: window)
            await pane.gitRootTask?.value
            try #require(browser.activePane !== pane)
            #expect(browser.activePane.directoryPath == folder.resolvingSymlinksInPath().path)
            try sendEditorKeys("q", in: window)

            // 所属もフォルダも変わらず、ブランチだけが替わっている。
            try git(side, "switch", "-qc", "another")
            try sendEditorKeys("o", in: window)
            await pane.gitRootTask?.value
            #expect(browser.activePane === pane)
            #expect(pane.statusMessage == "side のworktreeを確認できません")
        }
    }

    @Test func commitEditorAndAbsolutePathFollowTheSameWorktree() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let side = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: side) }
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            let file = side.appending(component: "0.txt")
            for value in ["middle", "latest"] {
                try Data(value.utf8).write(to: file)
                try git(side, "commit", "-qam", value)
            }
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let head = try #require(view.graph?.worktrees.first { !$0.current }?.head)
            let middle = try #require(view.graph?.commits.first { $0.hash == head }?.parents.first)
            let common = try #require(view.graph?.commits.first { $0.parents.isEmpty }?.hash)
            let sidePath = file.resolvingSymlinksInPath().path
            for hash in [head, common, middle] {
                // 共通のコミットだけ固定が必要。途中のコミットでは外す。
                try #require(view.selectCommit(hash, pin: hash == head ? nil : .branch("refs/heads/side")))
                await view.diffLoading?.value
                try #require(view.state.selectedPath == "0.txt")
                try sendEditorKeys("yp", in: window)
                await pane.operations.pathCopyTask?.value
                #expect(board.string(forType: .string) == sidePath)
                try sendEditorKeys("\r", in: window)
                await pane.fileRead?.value
                let editor = try #require(pane.fileEditor)
                #expect(editor.file.url.path == sidePath)
                #expect(editor.model.text == "latest")
                if hash != middle { try sendEditorKeys("ZQ", in: window) }
            }
            try sendEditorKeys("x:w\r", in: window)
            try await waitFor { !pane.savingEditor && !pane.editorDirty }
            #expect(try String(contentsOf: file, encoding: .utf8) == "atest")
            #expect(try String(contentsOf: root.appending(component: "0.txt"), encoding: .utf8) == "text")
            await view.loading?.value
            await view.diffLoading?.value
            // 同じパス・同じファイルのままブランチだけが替わっても保存しない。
            try git(side, "switch", "-qc", "another")
            try sendEditorKeys("x:w!\r", in: window)
            try await waitFor { !pane.savingEditor && pane.statusMessage.contains("保存しません") }
            #expect(pane.editorDirty && pane.fileEditor?.model.text == "test")
            #expect(try String(contentsOf: file, encoding: .utf8) == "atest")
            try git(side, "switch", "-q", "side")
            try sendEditorKeys(":wq\r", in: window)
            try await waitFor { pane.fileEditor == nil }
            #expect(try String(contentsOf: file, encoding: .utf8) == "test")
        }
    }

    @Test(arguments: [false, true])
    func reopeningGitEditorAfterBranchSwitchPreservesUnsavedText(dirty: Bool) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(component: "0.txt")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let first = try #require(view.graph?.commits.first { $0.parents.isEmpty }?.hash)
            try #require(view.selectCommit(first, pin: .branch("refs/heads/main")))
            await view.diffLoading?.value
            try sendEditorKeys("yp", in: window)
            await pane.operations.pathCopyTask?.value
            #expect(board.string(forType: .string) == view.reader.root.appending(component: "0.txt").path)
            try sendEditorKeys("\r", in: window)
            await pane.fileRead?.value
            let editor = try #require(pane.fileEditor)
            #expect(editor.file.gitReader?.expectedBranch == "refs/heads/main")
            if dirty { try sendEditorKeys("x", in: window) }
            try sendEditorKeys("gt", in: window)
            try git(root, "switch", "-qc", "another")
            try Data("another".utf8).write(to: file)
            try git(root, "commit", "-qam", "another")
            if !dirty {
                pane.applicationDidBecomeActive()
                await pane.fileRead?.value
                #expect(pane.statusMessage.contains("main のworktree"))
                #expect(editor.model.text == "text")
            }
            let second = try await openGraph(browser, window)
            let otherPane = browser.activePane
            let head = try #require(second.graph?.head)
            try #require(second.selectCommit(head, pin: .branch("refs/heads/another")))
            await second.diffLoading?.value
            try sendEditorKeys("\r", in: window)
            await otherPane.fileRead?.value
            #expect(browser.activePane === pane && pane.fileEditor === editor)
            #expect(editor.model.text == (dirty ? "ext" : "another"))
            #expect(editor.file.gitReader?.expectedBranch == (dirty ? "refs/heads/main" : "refs/heads/another"))
            #expect(dirty ? pane.statusMessage.contains("main で開いた本文") : pane.statusMessage.isEmpty)
            if dirty {
                try sendEditorKeys(":w!\r", in: window)
                try await waitFor { !pane.savingEditor && pane.statusMessage.contains("main のworktree") }
                #expect(pane.editorDirty)
                #expect(try String(contentsOf: file, encoding: .utf8) == "another")
            }
        }
    }

    @Test func openingSameVersionFromPinnedBranchPreservesUndo() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try Data("edited".utf8).write(to: root.appending(component: "0.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try sendEditorKeys("\r", in: window)
            await pane.fileRead?.value
            let editor = try #require(pane.fileEditor)
            try sendEditorKeys("x:w\r", in: window)
            try await waitFor { !pane.savingEditor && !pane.editorDirty }
            try sendEditorKeys("gt", in: window)
            let second = try await openGraph(browser, window)
            let first = try #require(second.graph?.commits.first { $0.parents.isEmpty }?.hash)
            try #require(second.selectCommit(first, pin: .branch("refs/heads/main")))
            await second.diffLoading?.value
            try sendEditorKeys("\r", in: window)
            await browser.activePane.fileRead?.value
            #expect(browser.activePane === pane && pane.fileEditor === editor)
            #expect(editor.file.gitReader?.expectedBranch == "refs/heads/main")
            try sendEditorKeys("u", in: window)
            #expect(editor.model.text == "edited")
        }
    }

    @Test func absolutePathFromBranchAllowsDeletedPathsAndRespectsNewerCopies() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let side = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: side) }
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            try FileManager.default.createDirectory(at: side.appending(component: "gone"), withIntermediateDirectories: false)
            try Data("x".utf8).write(to: side.appending(path: "gone/deleted.txt"))
            try git(side, "add", "gone")
            try git(side, "commit", "-qm", "add")
            try git(side, "rm", "-qr", "gone")
            try git(side, "commit", "-qm", "delete")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let head = try #require(view.graph?.worktrees.first { !$0.current }?.head)
            try #require(view.selectCommit(head))
            await view.diffLoading?.value
            try sendEditorKeys("ypJ", in: window)
            await pane.operations.pathCopyTask?.value
            #expect(board.string(forType: .string) == side.resolvingSymlinksInPath().path + "/gone/deleted.txt")
            try #require(view.selectCommit(head))
            await view.diffLoading?.value
            try sendEditorKeys("yp", in: window)
            let pending = try #require(pane.operations.pathCopyTask)
            try sendEditorKeys("yf", in: window)
            await pending.value
            #expect(board.string(forType: .string) == "deleted.txt")
            try sendEditorKeys("yp", in: window)
            board.clearContents()
            board.setString("外部", forType: .string)
            await pane.operations.pathCopyTask?.value
            #expect(board.string(forType: .string) == "外部")
            try git(side, "switch", "-qc", "another")
            try sendEditorKeys("ypJ", in: window)
            await pane.operations.pathCopyTask?.value
            #expect(board.string(forType: .string) == "外部")
            #expect(pane.statusMessage == "side のworktreeを確認できません")
            try #require(view.selectCommit(head))
            await view.diffLoading?.value
            try sendEditorKeys("\r", in: window)
            await pane.fileRead?.value
            #expect(pane.fileEditor == nil && pane.statusMessage == "side のworktreeを確認できません")
        }
    }

    @Test func otherWorktreeRowReadsAndOpensItsOwnFiles() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            let outside = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: outside) }
            let side = outside.appending(component: "side", directoryHint: .isDirectory)
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            try Data("worktreeの変更".utf8).write(to: side.appending(component: "0.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            // このGitビューの作業ツリーに変更は無く、ほかのworktreeの行だけが出る。最初はHEADを選ぶ
            #expect(view.state.rows.first.map { if case .worktree = $0 { true } else { false } } == true)
            #expect(view.state.selection == view.graph?.head.map(GitViewSelection.commit))
            let names = try await view.web.evaluateJavaScript(
                "[...document.querySelectorAll('.history-row.worktree')].map(row => row.textContent.trim()).join('|')")
            #expect((names as? String)?.contains("未コミット変更 1件") == true)
            #expect((names as? String)?.contains("side") == true)
            try sendEditorKeys("K", in: window)
            await view.diffLoading?.value
            #expect(view.state.selection?.isWorkingTree == true)
            #expect(view.state.file?.path == "0.txt")
            #expect(view.state.content == .text(old: "text", new: "worktreeの変更"))
            try sendEditorKeys("ypo", in: window)
            let sideFile = side.appending(component: "0.txt").resolvingSymlinksInPath().path
            #expect(board.string(forType: .string) == sideFile)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            #expect(browser.activePane.previewEntry?.path == sideFile)
            try sendEditorKeys("q", in: window)
            #expect(browser.activePane === pane)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            #expect(pane.fileEditor?.model.text == "worktreeの変更")
            #expect(pane.fileEditor?.file.url.resolvingSymlinksInPath().path
                == side.appending(component: "0.txt").resolvingSymlinksInPath().path)
            let selection = view.state.selection
            try sendEditorKeys("ZQ", in: window)
            await view.loading?.value
            await view.diffLoading?.value
            #expect(view.state.selection == selection && view.state.file?.path == "0.txt")
            // ほかのworktreeの変更が無くなったら、そのworktreeのHEADへ移る
            try git(side, "checkout", "-q", "--", "0.txt")
            view.reload(automatically: true)
            await view.loading?.value
            #expect(view.state.selection == view.graph?.head.map(GitViewSelection.commit))
            #expect(view.state.rows.allSatisfy { !$0.isWorkingTree })
        }
    }

    @Test func editorFromAnotherWorktreeDoesNotSaveIntoARepositoryThatReplacedIt() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let outside = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: outside) }
            let side = outside.appending(component: "side", directoryHint: .isDirectory)
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            try Data("sideの変更".utf8).write(to: side.appending(component: "0.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let start = try #require(view.state.selection.flatMap { view.state.rows.firstIndex(of: $0) })
            try sendEditorKeys(String(repeating: "K", count: start), in: window)
            await view.diffLoading?.value
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys("x", in: window)
            // worktreeを消し、同じパスに別のリポジトリを置く
            try FileManager.default.removeItem(at: side)
            try FileManager.default.createDirectory(at: side, withIntermediateDirectories: false)
            try git(side, "init", "-q")
            let foreign = side.appending(component: "0.txt")
            try Data("別のリポジトリ".utf8).write(to: foreign)
            try sendEditorKeys(":w!\r", in: window)
            try await waitFor { !pane.savingEditor && (try? status(pane))?.contains("保存しません") == true }
            #expect(try String(contentsOf: foreign, encoding: .utf8) == "別のリポジトリ")
            #expect(pane.editorDirty)
        }
    }

    @Test func editorWaitingForRefreshDoesNotOpenTheSamePathInAnotherWorktree() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let outside = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: outside) }
            let side = outside.appending(component: "side", directoryHint: .isDirectory)
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            // sideのHEADも 0.txt を変える。変更が無くなった行からHEADへ移ると、先頭のファイルが同じ相対パスになる
            try Data("sideのコミット".utf8).write(to: side.appending(component: "0.txt"))
            try git(side, "commit", "-qam", "side")
            try Data("sideの変更".utf8).write(to: side.appending(component: "0.txt"))
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let start = try #require(view.state.selection.flatMap { view.state.rows.firstIndex(of: $0) })
            try sendEditorKeys(String(repeating: "K", count: start), in: window)
            await view.diffLoading?.value
            try #require(view.state.selection?.isWorkingTree == true && view.state.file?.path == "0.txt")
            try git(side, "checkout", "-q", "--", "0.txt")
            try sendEditorKeys("\r", in: window)
            view.reload(automatically: true)
            await view.loading?.value
            await pane.fileRead?.value
            await view.diffLoading?.value
            #expect(view.state.selection == view.graph?.worktrees.first { !$0.current }?.head.map(GitViewSelection.commit))
            #expect(view.state.file?.path == "0.txt")
            if let editor = pane.fileEditor {
                // 更新より先に読み終えたときは、入力した時点のworktreeのファイルを開く
                #expect(editor.file.url.resolvingSymlinksInPath().path
                    == side.appending(component: "0.txt").resolvingSymlinksInPath().path)
            } else {
                #expect(try status(pane).contains("選択中のファイルが変わった"))
            }
        }
    }

    @Test func editingCommitOpensCurrentVersionAndExternalPathsUseOtherTabs() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(component: "0.txt")
            try Data("current".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try sendEditorKeys("JJ", in: window)
            await view.diffLoading?.value
            let selection = view.state.selection
            #expect(view.state.content == .text(old: nil, new: "text"))
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            #expect(editor.model.text == "current")
            try sendEditorKeys("x:tabc\r", in: window)
            #expect(pane.editorDirty && browser.activePane === pane && browser.panes.count == 2)
            browser.open(.edit(file.path))
            await pane.externalOpenTask?.value
            #expect(browser.activePane === pane && pane.fileEditor === editor && browser.panes.count == 2)
            for edit in [true, false] {
                let other = root.appending(component: "2.txt").path
                browser.open(edit ? .edit(other) : .reveal(other))
                await pane.externalOpenTask?.value
                let next = browser.activePane
                try #require(next !== pane && browser.panes.count == 3)
                try await waitFor { !next.isLoading && (next.fileEditor != nil) == edit }
                #expect(pane.fileEditor === editor && pane.editorDirty)
                try sendEditorKeys(":tabc\r", in: window)
                #expect(browser.activePane === pane)
            }
            try sendEditorKeys("ZQ", in: window)
            #expect(view.state.selection == selection && view.state.file?.path == "0.txt")
            try sendEditorKeys("gt\r", in: window)
            let original = browser.activePane
            try await waitFor { original.fileEditor != nil }
            try sendEditorKeys("xgt\r", in: window)
            try await waitFor { browser.activePane === original }
            #expect(original.editorDirty && pane.fileEditor == nil)
        }
    }
}
