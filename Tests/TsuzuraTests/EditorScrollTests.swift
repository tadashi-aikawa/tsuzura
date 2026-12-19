import AppKit
import Testing
@testable import Tsuzura

private let scrollBlock = "普通の行です\n   あいうえお\n\nabcde\n🎉\n" + String(repeating: "長い", count: 120) + "\n"
private let scrollBody = String(repeating: scrollBlock, count: 850) + "end"

@Test(arguments: ["o", "O", "yyp", "yyP", "x"])
@MainActor func fileEditorKeepsVisibleRowsAcrossEditsAndUndo(_ keys: String) async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        // 行の長さがまちまちで、先頭からカーソルまでの全行をレイアウトしていない本文。
        let body = scrollBody
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let clip = editor.scrollView.contentView
        let view = editor.textView
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("3006Gzt20l", in: window)
        let row = editor.model.row
        let anchor = editor.model.start(of: row - 5)
        let layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        @MainActor func anchorY() throws -> CGFloat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let line = try #require(view.lineFragment(at: anchor))
            return line.minY - clip.bounds.minY
        }
        let before = try anchorY()
        try #require(abs(before) <= 1)
        let lowerY = try #require(view.lineFragment(at: editor.model.start(of: row + 3))).minY - clip.bounds.minY
        let wrapped = try #require(view.lineBounds(for: row, in: editor.model))
        @MainActor func checkPosition(extraHeight: CGFloat = 0) throws {
            let y = try anchorY()
            #expect(abs(y - before) <= 1)
            #expect(clip.bounds.minX == 0)
            let glyph = layout.glyphIndexForCharacter(at: anchor)
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            #expect(rect.minX + view.textContainerOrigin.x > view.visibleRect.minX)
            let below = try #require(view.lineFragment(at: editor.model.start(of: row + 3)))
            #expect(abs(below.minY - clip.bounds.minY - lowerY - extraHeight) <= 1)
            #expect(view.string == editor.model.text)
        }

        try sendEditorKeys(keys, in: window)
        #expect(editor.model.text != body)
        // 貼り付けた行の折り返し分だけ下の行がずれる。
        try checkPosition(extraHeight: keys.hasPrefix("yy") ? wrapped.height - view.lineHeight : 0)
        if editor.model.mode == .insert { try sendEditorKeys("\u{1b}", in: window) }
        try sendEditorKeys("u", in: window)
        #expect(editor.model.text == body)
        try checkPosition()
        try sendEditorKeys("i", in: window)
        try checkPosition()
        let first = try #require(view.lineFragment(at: editor.model.cursor))
        for (code, chars, nextFragment) in [(124, "\u{f703}", false), (125, "\u{f701}", true),
                                            (123, "\u{f702}", true), (126, "\u{f700}", false)] {
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))))
            #expect(editor.model.row == row)
            let current = try #require(view.lineFragment(at: editor.model.cursor))
            #expect(abs(current.minY - (nextFragment ? first.maxY : first.minY)) <= 1)
            try checkPosition()
        }
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.row == row + 1)
        try checkPosition()
    }
}

@Test @MainActor func fileEditorAlignsWrappedFragmentsWithinOneLogicalLine() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let half = String(repeating: "x", count: 8000)
        try Data((half + "needle" + half).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("/needle\r", in: window)
        try await waitFor { editor.model.cursor == half.utf16.count }
        try expectVisibleCursor(editor)
        let view = editor.textView
        let rows = Int(view.visibleRect.height / view.lineHeight)
        let match = try #require(view.lineFragment(at: editor.model.cursor))
        _ = editor.key("\u{04}")
        let down = try #require(view.lineFragment(at: editor.model.cursor))
        #expect(abs(down.minY - match.minY - CGFloat(rows / 2) * view.lineHeight) <= 1)
        _ = editor.key("\u{15}")
        #expect(editor.model.cursor == half.utf16.count)
        for (keys, above) in [("zt", 5), ("zz", (rows - 1) / 2), ("zb", rows - 6)] {
            try sendEditorKeys(keys, in: window)
            let fragment = try #require(view.lineFragment(at: editor.model.cursor))
            #expect(abs(fragment.minY - view.visibleRect.minY - CGFloat(above) * view.lineHeight) <= 1)
            #expect(editor.model.row == 0 && editor.model.cursor == half.utf16.count)
        }
        try sendEditorKeys("0", in: window)
        #expect(view.visibleRect.origin == .zero)
        try sendEditorKeys("$ztzb", in: window)
        #expect(editor.scrollView.contentView.bounds.maxY <= view.bounds.maxY + 1)
        try sendEditorKeys("/needle", in: window)
        try await waitFor { editor.model.cursor == half.utf16.count }
        window.setContentSize(NSSize(width: window.frame.width * 0.65, height: window.frame.height * 0.6))
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("\u{1b}", in: window)
        #expect(editor.model.cursor == editor.model.text.utf16.count - 1)
        try expectVisibleCursor(editor)
    }
}

@Test @MainActor func fileEditorReflowsWhenLineNumbersGainADigit() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = String(repeating: "x\n", count: 98) + String(repeating: "日本語", count: 2000)
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let width = editor.textView.frame.width
        try sendEditorKeys("G$o", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(editor.model.lineCount == 100)
        #expect(editor.textView.frame.width < width)
        #expect(editor.textView.frame.width == editor.scrollView.contentView.bounds.width)
        try expectVisibleCursor(editor)
        try sendEditorKeys("\u{1b}u", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(editor.textView.frame.width == width && editor.model.text == body)
        try expectVisibleCursor(editor)
    }
}

@Test @MainActor func fileEditorRevealsLineStartsWhenInsertingAfterUndo() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(scrollBody.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let clip = editor.scrollView.contentView
        try sendEditorKeys("3006Gzt$xui", in: window)
        try expectVisibleCursor(editor)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.column == 0)
        #expect(clip.bounds.minX == 0)
        try sendEditorKeys("\u{1b}u", in: window)
        try expectVisibleCursor(editor)
        try sendEditorKeys("0i", in: window)
        #expect(clip.bounds.minX == 0)
    }
}

@Test(arguments: [false, true]) @MainActor
func fileEditorKeepsCursorHeightWhenReloadingAnEarlierLine(insertLine: Bool) async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(scrollBody.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("3006Gzt", in: window)
        let clip = editor.scrollView.contentView
        let start = editor.model.start(of: editor.model.row)
        let before = try #require(editor.textView.lineFragment(at: start)).minY - clip.bounds.minY
        let changed = insertLine
            ? "普通の行です\n追加\n" + scrollBody.dropFirst("普通の行です\n".count)
            : "更新" + scrollBody.dropFirst(2)
        try Data(changed.utf8).write(to: file, options: .atomic)
        pane.applicationDidBecomeActive()
        try await waitFor { editor.model.text == changed }
        let newStart = editor.model.start(of: editor.model.row)
        let after = try #require(editor.textView.lineFragment(at: newStart)).minY - clip.bounds.minY
        #expect(abs(after - before) <= 1)
    }
}
