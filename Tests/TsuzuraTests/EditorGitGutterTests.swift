import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct EditorGitGutterTests {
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
            #expect(modified.greenComponent > modified.blueComponent + 0.1)
            #expect(deletion.redComponent > deletion.greenComponent + 0.2)
            let plain = try pixel(0)
            #expect(abs(plain.greenComponent - plain.redComponent) < 0.05)

            try sendEditorKeys("x", in: window)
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
