import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct EditorGitGutterTests {
    private func click(_ row: Int, offset: CGFloat? = nil, in editor: FileEditorView) throws {
        let window = try #require(editor.window)
        let line = try #require(editor.textView.lineFragment(at: editor.model.start(of: row)))
        let y = offset.map { line.minY + $0 } ?? line.midY
        let point = NSPoint(x: editor.convert(NSPoint.zero, to: nil).x + 2,
                            y: editor.textView.convert(NSPoint(x: 0, y: y), to: nil).y)
        let hit = try #require(window.contentView?.superview?.hitTest(point))
        try #require(hit.superview === editor && hit !== editor.scrollView, "ガターのクリック先は \(hit)")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    @Test(arguments: [TsuzuraConfig.Appearance.light, .dark])
    func editorGitPreviewShowsOneHunkWithoutMovingTheCursor(_ appearance: TsuzuraConfig.Appearance) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let original = NSApp.appearance
            defer { NSApp.appearance = original }
            TsuzuraApp.applyAppearance(appearance)
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            try Data("先頭\n旧1\n間\n削除\n末尾\n消す\n".utf8).write(to: url)
            _ = try repository(pane)
            try Data("先頭\n新1\n新2\n間\n末尾\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            window.contentView?.layoutSubtreeIfNeeded()
            try sendEditorKeys("jj d", in: window)
            try await waitFor { editor.gitPreview != nil }
            let preview = try #require(editor.gitPreview)
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                #expect(preview.layer?.backgroundColor == PaneStyle.candidates.cgColor)
                #expect(preview.layer?.borderColor == PaneStyle.divider.cgColor)
            }
            #expect(preview.content.string == "- 旧1\n+ 新1\n+ 新2")
            #expect(editor.bounds.contains(preview.frame))
            #expect(window.firstResponder === editor.textView)
            let cursor = editor.model.cursor
            try sendEditorKeys("\u{1b}", in: window)
            #expect(editor.gitPreview == nil)

            try click(1, in: editor)
            try await waitFor { editor.gitPreview?.content.string == preview.content.string }
            try #require(editor.gitDiff.added.contains(2))
            try click(2, in: editor)
            try await waitFor { editor.gitPreview?.content.string == preview.content.string }
            try click(4, offset: -2, in: editor)
            try await waitFor { editor.gitPreview?.content.string == "- 削除" }
            #expect(editor.model.cursor == cursor && !editor.model.dirty)
            try click(0, in: editor)
            #expect(editor.gitPreview == nil)
            try sendEditorKeys("jj d", in: window)
            try await waitFor { editor.gitPreview?.content.string == "- 削除\n\n- 消す" }
            try sendEditorKeys("k", in: window)
            #expect(editor.gitPreview == nil && editor.model.row == 3)
            try sendEditorKeys("ggx d", in: window)
            try await waitFor { editor.gitPreview?.content.string == "- 先頭\n- 旧1\n+ 頭\n+ 新1\n+ 新2" }
            try sendEditorKeys("u dj", in: window)
            try await waitFor { !editor.model.dirty && !editor.gitDiff.modified.contains(0) }
            #expect(editor.gitPreview == nil)
        }
    }

    @Test func editorGitPreviewFollowsAWrappedChangeBeyondTheFirstScreen() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            try Data("old\n".utf8).write(to: url)
            _ = try repository(pane)
            let body = String(repeating: "変更", count: 2500)
            try Data((body + "\n").utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor?.gitDiff.modified.contains(0) == true }
            let editor = try #require(pane.fileEditor)
            window.contentView?.layoutSubtreeIfNeeded()
            try sendEditorKeys("$ d", in: window)
            try await waitFor { editor.gitPreview != nil }
            #expect(editor.gitPreview?.content.string == "- old\n+ " + body)
            try sendEditorKeys("\u{1b}", in: window)
            let first = try #require(editor.textView.lineFragment(at: 0))
            let last = try #require(editor.textView.lineFragment(at: editor.model.cursor))
            #expect(first.maxY < editor.textView.visibleRect.minY)
            try click(0, offset: last.midY - first.minY, in: editor)
            try await waitFor { editor.gitPreview != nil }
            #expect(editor.model.cursor == body.utf16.count - 1)
        }
    }

    @Test(arguments: [true, false])
    func editorGitPreviewOpensOnEmptyLastLineInInactivePane(_ deletion: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            let old = deletion ? "a\n\nb\n" : "a\nb\n"
            try Data(old.utf8).write(to: url)
            _ = try repository(pane)
            try Data("a\n\n".utf8).write(to: url)
            try command("v", code: 9, in: window)
            let other = browser.activePane
            try await waitFor { !other.isLoading }
            try command("h", code: 4, in: window)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            try await waitFor { editor.gitDiff != EditorGitDiff() }
            try command("l", code: 37, in: window)
            window.contentView?.layoutSubtreeIfNeeded()
            try #require(browser.activePane === other)
            let line = try #require(editor.textView.lineFragment(at: editor.model.start(of: 1)))
            try click(1, offset: deletion ? line.height - 1 : nil, in: editor)
            #expect(browser.activePane === pane)
            try await waitFor { editor.gitPreview != nil }
            #expect(editor.gitPreview?.content.string == (deletion ? "- b" : "- b\n+ "))
        }
    }

    @Test func editorGitRevertFromPreviewLeavesOtherHunksAndIndexAlone() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            try Data("先頭\n旧\n間\n末尾\n".utf8).write(to: url)
            let root = try repository(pane)
            let staged = "先頭\n新\n追加\n間\n別\n"
            try Data(staged.utf8).write(to: url)
            try git(root, "add", "--", url.lastPathComponent)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            window.contentView?.layoutSubtreeIfNeeded()
            try sendEditorKeys(" j", in: window)
            try await waitFor { editor.model.row == 1 }
            try sendEditorKeys("j d", in: window)
            try await waitFor { editor.gitPreview != nil }
            try sendEditorKeys(" u", in: window)
            try window.sendEvent(editorKeyEvent("u", [], "u", isARepeat: true, in: window))
            try await waitFor { Array(editor.gitDiff.modified) == [3] }
            #expect(editor.gitPreview == nil && editor.model.dirty)
            #expect(editor.textView.string == "先頭\n旧\n間\n別")
            #expect(try Data(contentsOf: url) == Data(staged.utf8))
            try git(root, "diff", "--quiet", "--", url.lastPathComponent)
            try sendEditorKeys("u", in: window)
            #expect(!editor.model.dirty && editor.model.row == 2)
            try window.sendEvent(editorKeyEvent("r", .control, "\u{12}", in: window))
            #expect(editor.model.dirty && editor.model.row == 1)
            try sendEditorKeys(":w\r", in: window)
            try await waitFor { !pane.savingEditor && !editor.model.dirty }
            #expect(try Data(contentsOf: url) == Data("先頭\n旧\n間\n別\n".utf8))
        }
    }

    @Test func editorGitRevertWaitsForComparisonAndCancelsOnInput() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            try Data("abc\nkeep\ndef\n".utf8).write(to: url)
            _ = try repository(pane)
            try Data("abc\nkeep\ndef".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor?.gitDiff.modified.contains(2) == true }
            let editor = try #require(pane.fileEditor)
            try sendEditorKeys("x uG", in: window)
            try await waitFor { editor.gitDiff.modified.contains(0) }
            #expect(editor.model.text == "bc\nkeep\ndef")
            try sendEditorKeys(" u", in: window)
            try await waitFor { Array(editor.gitDiff.modified) == [0] }
            #expect(editor.model.hasFinalNewline)
            try sendEditorKeys("u", in: window)
            try await waitFor { editor.gitDiff.modified.contains(2) }
            #expect(!editor.model.hasFinalNewline)
            try sendEditorKeys("ggx u", in: window)
            try window.sendEvent(editorKeyEvent("u", [], "u", isARepeat: true, in: window))
            try await waitFor { !editor.gitDiff.modified.contains(0) }
            #expect(editor.model.text == "abc\nkeep\ndef" && !editor.model.dirty)
            try sendEditorKeys(" u", in: window)
            #expect(!editor.model.dirty)
            try sendEditorKeys("u", in: window)
            #expect(editor.model.text == "c\nkeep\ndef")
        }
    }

    @Test func editorGitRevertSeparatesDeletionsAroundTheLastLine() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let url = try #require(browser.activePane.previewEntry?.url)
            try Data("a\nb\nc\n".utf8).write(to: url)
            _ = try repository(browser.activePane)
            try Data("b\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
            let editor = try #require(browser.activePane.fileEditor)
            try sendEditorKeys(" u", in: window)
            try await waitFor { editor.model.text == "a\nb" }
            #expect(editor.model.row == 1)
            try sendEditorKeys(" u", in: window)
            try await waitFor { editor.gitDiff == EditorGitDiff() }
            #expect(editor.model.text == "a\nb\nc")
            try sendEditorKeys("uu", in: window)
            #expect(editor.model.text == "b" && !editor.model.dirty)
        }
    }

    @Test func editorGitRevertProtectsNewFiles() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let url = try #require(browser.activePane.previewEntry?.url)
            try git(url.deletingLastPathComponent(), "init", "-q")
            try Data("new\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor?.gitDiff.added.contains(0) == true }
            let editor = try #require(browser.activePane.fileEditor)
            try sendEditorKeys(" u", in: window)
            #expect(editor.model.message.contains("HEAD"))
            #expect(!editor.model.dirty && editor.model.text == "new")
        }
    }

    @Test func editorGitJumpWaitsForEditAndUndoAndCancelsOnNewInput() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let url = try #require(browser.activePane.previewEntry?.url)
            try Data("top\none\ntwo\nthree\nfour\nold\n".utf8).write(to: url)
            _ = try repository(browser.activePane)
            try Data("top\none\ntwo\nthree\nfour\nnew\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor?.gitDiff.modified.contains(5) == true }
            let editor = try #require(browser.activePane.fileEditor)
            try sendEditorKeys("jjxgg j", in: window)
            try await waitFor { editor.model.row == 2 }
            try sendEditorKeys("ugg j", in: window)
            try await waitFor { editor.model.row == 5 }
            try sendEditorKeys("ggjjxgg jl", in: window)
            try await waitFor { editor.gitDiff.modified.contains(2) }
            #expect(editor.model.row == 0 && editor.model.column == 1)
        }
    }

    @Test func editorGitJumpsBetweenHunksAndKeepsJumpHistory() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let url = try #require(browser.activePane.previewEntry?.url)
            let middle = String(repeating: "keep\n", count: 120)
            try Data("first\nA\nB\nmiddle\n\(middle)deleted\nlast\n".utf8).write(to: url)
            _ = try repository(browser.activePane)
            try Data("first\na\nb\nmiddle\nadded1\nadded2\n\(middle)last\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
            let editor = try #require(browser.activePane.fileEditor)
            window.contentView?.layoutSubtreeIfNeeded()
            try sendEditorKeys("ll j", in: window)
            try await waitFor { editor.model.row == 1 }
            #expect(editor.model.column == 0)
            try sendEditorKeys("j j", in: window)
            #expect(editor.model.row == 4)
            try sendEditorKeys("j k", in: window)
            #expect(editor.model.row == 1)
            try sendEditorKeys(" j j", in: window)
            #expect(editor.model.row == 126)
            let line = try #require(editor.textView.lineFragment(at: editor.model.cursor))
            #expect(editor.textView.visibleRect.intersects(line))
            try sendEditorKeys(" j d", in: window)
            try await waitFor { editor.gitPreview?.content.string == "- deleted" }
            try sendEditorKeys(" k", in: window)
            #expect(editor.gitPreview == nil && editor.model.row == 4)
            _ = browser.activePane.handle(key: KeyStroke("o", modifiers: .control))
            #expect(editor.model.row == 126)
            #expect(!editor.model.dirty)
        }
    }

    @Test func editorGitPreviewShowsDeletionAtEndAndScrollsLargeHunks() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let url = try #require(browser.activePane.previewEntry?.url)
            try Data(("keep\n" + String(repeating: "gone\n", count: 200)).utf8).write(to: url)
            _ = try repository(browser.activePane)
            try Data("keep\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
            let editor = try #require(browser.activePane.fileEditor)
            window.contentView?.layoutSubtreeIfNeeded()
            try sendEditorKeys(" d", in: window)
            try window.sendEvent(editorKeyEvent("d", [], "d", isARepeat: true, in: window))
            try await waitFor { editor.gitPreview != nil }
            let panel = try #require(editor.gitPreview)
            try window.sendEvent(editorKeyEvent("d", [], "d", isARepeat: true, in: window))
            #expect(editor.gitPreview === panel && !editor.model.dirty && editor.model.pending.isEmpty)
            panel.layoutSubtreeIfNeeded()
            #expect(panel.content.string.split(separator: "\n").count == 200)
            #expect(panel.content.frame.height > panel.scroll.contentSize.height)
            #expect(editor.bounds.contains(panel.frame))
            browser.activePane.cancelPendingKeys()
            #expect(editor.gitPreview == nil)
            try sendEditorKeys("dd", in: window)
            #expect(editor.model.text.isEmpty && editor.model.dirty)
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func editorGitGutterDrawsStagedAndWorkingChanges(_ appearance: NSAppearance.Name) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            window.appearance = NSAppearance(named: appearance)
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            try Data("one\ntwo\nthree\nfour\nfive\n".utf8).write(to: url)
            let root = try repository(pane)
            try Data("one\nchanged\nthree\nfour\nfive\n".utf8).write(to: url)
            try git(root, "add", "--", url.lastPathComponent)
            try Data("one\nchanged\nthree\nfive\nsix\n".utf8).write(to: url)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)
            try await waitFor { editor.gitDiff.added.contains(4) }
            #expect(Array(editor.gitDiff.modified) == [1])
            #expect(Array(editor.gitDiff.deleted) == [3])
            window.contentView?.layoutSubtreeIfNeeded()
            // 現在行の行番号を強調しても、左端の変更の印は残る。
            try sendEditorKeys("j", in: window)
            let bitmap = try #require(editor.bitmapImageRepForCachingDisplay(in: editor.bounds))
            editor.cacheDisplay(in: editor.bounds, to: bitmap)
            @MainActor func pixel(_ row: Int, boundary: Bool = false) throws -> NSColor {
                let fragment = try #require(editor.textView.lineFragment(at: editor.model.start(of: row)))
                let line = editor.convert(fragment, from: editor.textView)
                let y = editor.bounds.maxY - (boundary ? line.maxY : line.midY)
                return try #require(bitmap.colorAt(x: Int(2 * CGFloat(bitmap.pixelsWide) / editor.bounds.width),
                    y: Int(y * CGFloat(bitmap.pixelsHigh) / editor.bounds.height))?.usingColorSpace(.sRGB))
            }
            let added = try pixel(4), modified = try pixel(1), deletion = try pixel(3, boundary: true)
            #expect(added.greenComponent > added.redComponent + 0.1)
            #expect(modified.redComponent > modified.greenComponent)
            #expect(modified.greenComponent > modified.blueComponent + 0.1)
            #expect(deletion.redComponent > deletion.greenComponent + 0.2)
            let plain = try pixel(0)
            #expect(abs(plain.greenComponent - plain.redComponent) < 0.05)

            try sendEditorKeys("kx", in: window)
            try await waitFor { editor.gitDiff.modified.contains(0) }
            try sendEditorKeys("u", in: window)
            try await waitFor { Array(editor.gitDiff.modified) == [1] }
            try git(root, "commit", "-qam", "更新")
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            try await waitFor { editor.gitDiff == EditorGitDiff() }
            try sendEditorKeys("i", in: window)
            editor.textView.insertText("新規行\n", replacementRange: editor.textView.selectedRange())
            try await waitFor { Array(editor.gitDiff.added) == [0] }
            try sendEditorKeys("\u{1b}:w\r", in: window)
            try await waitFor { !pane.savingEditor && !editor.model.dirty }
            #expect(Array(editor.gitDiff.added) == [0])
        }
    }

    @Test func editorGitGutterDistinguishesMissingHistoryAndIgnoredFiles() async throws {
        try await withBrowser { browser, _ in
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            let fs = LocalFileSystem(recycle: { _ in throw CocoaError(.featureUnsupported) })
            let file = try fs.readEditorFile(url)
            do {
                _ = try await EditorGitBase.load(file)
                Issue.record("作業ツリー外で比較元を取得できました")
            } catch GitViewError.noWorktree { }
            let root = url.deletingLastPathComponent()
            try git(root, "init", "-q")
            let untracked = try #require(try await EditorGitBase.load(file))
            #expect(Array(untracked.diff(text: file.text, finalNewline: false).added) == [0])
            try Data("*.rtf\n".utf8).write(to: root.appending(component: ".gitignore"))
            #expect(try await EditorGitBase.load(file) == nil)
            try git(root, "add", "-f", "--", url.lastPathComponent)
            let base = try #require(try await EditorGitBase.load(file))
            #expect(Array(base.diff(text: file.text, finalNewline: false).added) == [0])
            try git(root, "commit", "-qm", "最初")
            let other = root.appending(component: "新規 [1].txt")
            try Data("新規".utf8).write(to: other)
            try git(root, "add", "-N", "--", other.lastPathComponent)
            let intent = try fs.readEditorFile(other)
            let added = try #require(try await EditorGitBase.load(intent))
            #expect(Array(added.diff(text: intent.text, finalNewline: false).added) == [0])
        }
    }
}
