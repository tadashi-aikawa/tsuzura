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
        @MainActor func checkPosition() throws {
            let y = try anchorY()
            #expect(abs(y - before) <= 1)
            #expect(clip.bounds.minX == 0)
            let glyph = layout.glyphIndexForCharacter(at: anchor)
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            #expect(rect.minX + view.textContainerOrigin.x > view.visibleRect.minX)
            let below = try #require(view.lineFragment(at: editor.model.start(of: row + 3)))
            #expect(abs(below.minY - clip.bounds.minY - lowerY) <= 1)
            #expect(view.string == editor.model.text)
        }

        try sendEditorKeys(keys, in: window)
        #expect(editor.model.text != body)
        try checkPosition()
        if editor.model.mode == .insert { try sendEditorKeys("\u{1b}", in: window) }
        try sendEditorKeys("u", in: window)
        #expect(editor.model.text == body)
        try checkPosition()
        try sendEditorKeys("i", in: window)
        try checkPosition()
        for (code, chars, expected) in [(124, "\u{f703}", row), (125, "\u{f701}", row + 1),
                                        (123, "\u{f702}", row + 1), (126, "\u{f700}", row)] {
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))))
            #expect(editor.model.row == expected)
            try checkPosition()
        }
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.row == row + 1)
        try checkPosition()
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
        #expect(clip.bounds.minX > 0)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.column == 0)
        #expect(clip.bounds.minX == 0)
        try sendEditorKeys("\u{1b}u", in: window)
        #expect(clip.bounds.minX > 0)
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
