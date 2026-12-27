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
        // 幅によっては、行を分けると折り返しの行数が減る。増減した高さの分だけ下の行がずれる。
        let upper = try #require(view.lineBounds(for: row, in: editor.model))
        let lower = try #require(view.lineBounds(for: row + 1, in: editor.model))
        try checkPosition(extraHeight: upper.height + lower.height - wrapped.height - view.lineHeight)
    }
}

@Test(arguments: ["abcdef", "日本語🐦e\u{301}"]) @MainActor
func fileEditorMovesByDisplayLinesAndKeepsLogicalJK(_ sample: String) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = String(repeating: sample, count: 1200) + "\nnext"
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let view = editor.textView
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("gk", in: window)
        #expect(editor.model.cursor == 0)
        try sendEditorKeys("3l", in: window)
        let start = editor.model.cursor
        let first = try #require(view.lineFragment(at: start))
        try sendEditorKeys("gj", in: window)
        let second = try #require(view.lineFragment(at: editor.model.cursor))
        #expect(abs(second.minY - first.maxY) <= 1 && editor.model.row == 0)
        try sendEditorKeys("gk", in: window)
        #expect(editor.model.cursor == start)
        try sendEditorKeys("50gj", in: window)
        #expect(editor.model.row == 0 && view.visibleRect.minY > 0)
        try expectVisibleCursor(editor)
        try sendEditorKeys("50gk", in: window)
        #expect(editor.model.cursor == start)
        try sendEditorKeys("j", in: window)
        #expect(editor.model.row == 1)
        try sendEditorKeys("k", in: window)
        #expect(editor.model.cursor == start)
        try sendEditorKeys("vgj", in: window)
        #expect(editor.model.mode == .visual && editor.model.selection.location == start)
        #expect(editor.model.selection.length > 1)
        try sendEditorKeys("\u{1b}Vgj", in: window)
        #expect(editor.model.mode == .visualLine && editor.model.row == 0)
        #expect(!editor.model.dirty && view.string == body)
    }
}

@Test @MainActor func fileEditorDisplayLinesRestoreXAcrossShortAndEmptyLines() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = "abcdefghij\nx\n\nabcdefghij\n\n"
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("6lgj", in: window)
        #expect(editor.model.row == 1 && editor.model.column == 0)
        try sendEditorKeys("gj", in: window)
        #expect(editor.model.row == 2)
        try sendEditorKeys("gj", in: window)
        #expect(editor.model.row == 3 && editor.model.column == 6)
        try sendEditorKeys("gjgj", in: window)
        #expect(editor.model.row == 4 && editor.model.column == 0)
        try sendEditorKeys("gk", in: window)
        #expect(editor.model.row == 3 && editor.model.column == 6)
        try sendEditorKeys("3gk", in: window)
        #expect(editor.model.row == 0 && editor.model.column == 6)
        try sendEditorKeys("0gj2gj", in: window)
        #expect(editor.model.row == 3 && editor.model.column == 0)
    }
}

@Test @MainActor func fileEditorRepeatsDisplayLineDeletionFromTheNewCursor() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = "abcdefghij\nx\nabcdefghij"
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("2j6ldgk", in: window)
        #expect(editor.model.text == "abcdefghij\nghij")
        try sendEditorKeys(".", in: window)
        #expect(editor.model.text == "ghij")
        try sendEditorKeys("2u", in: window)
        #expect(editor.model.text == body)
    }
}

@Test @MainActor func fileEditorDisplayLineUsesTheColumnOfACrossPaneJump() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let url = try #require(first.previewEntry?.url)
        try Data("abcdefghij\nx\nabtarget\nabcdefghij".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let editor = try #require(first.fileEditor)
        try command("v", code: 9, in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        let other = url.deletingLastPathComponent().appending(component: "other.txt")
        try Data("other".utf8).write(to: other)
        second.open(path: other.path, edit: true)
        try await waitFor { second.fileEditor?.file.url == other }
        try command("h", code: 4, in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        // 分割で幅が変わると横位置の記録が消えるので、両方のエディターを開いてから移動する。
        try sendEditorKeys("6lgj", in: window)
        try #require(editor.model.row == 1 && editor.model.column == 0)
        try command("l", code: 37, in: window)
        try #require(browser.activePane === second)
        try sendEditorKeys("starg\r", in: window)
        try #require(browser.activePane === first && editor.model.column == 2)
        try sendEditorKeys("gj", in: window)
        #expect(editor.model.row == 3 && editor.model.column == 2)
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

@Test @MainActor func quickSwitchRestoresWrappedTextAndFocusAfterExternalCancellation() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let line = String(repeating: "折り返す本文", count: 35)
        try Data(String(repeating: line + "\n", count: 60).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("30Gxzz", in: window)
        let before = editor.scrollView.contentView.bounds
        try #require(before.minY > 0 && pane.editorDirty)
        for external in [false, true] {
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("r", in: window)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(editor.scrollView.contentView.bounds.width < before.width)
            if external {
                pane.open(path: pane.directoryPath)
                await pane.externalOpenTask?.value
                #expect(pane.statusMessage.contains("先に保存"))
            } else {
                try sendEditorKeys("\u{1b}", in: window)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(editor.scrollView.contentView.bounds == before)
            #expect(window.firstResponder === editor.textView)
        }
        try sendEditorKeys("ix\u{1b}", in: window)
        #expect(editor.model.text.contains("x"))
    }
}

@Test @MainActor func quickSwitchKeepsTheScrolledPositionWhenFocusMovesToTheText() async throws {
    try await withBrowser(fixtureExtension: "md") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(String(repeating: "text\n", count: 200).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
        try sendEditorKeys("r", in: window)
        try #require(pane.isChoosingLocation)
        // 本文をスクロールしてクリックしたときと同じ順で、フォーカスとカーソルを移す。
        let clip = editor.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 1200))
        editor.scrollView.reflectScrolledClipView(clip)
        try #require(clip.bounds.minY > clip.bounds.height)
        let offset = try #require(editor.textView.characterIndex(atY: clip.bounds.midY))
        try #require(window.makeFirstResponder(editor.textView))
        editor.model.placeCursor(offset)
        editor.render()
        try await waitFor { !pane.isChoosingLocation }
        let selectedLine = try #require(editor.textView.lineFragment(at: offset))
        #expect(editor.textView.visibleRect.intersects(selectedLine))
    }
}

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
@MainActor func fileEditorHighlightsOnlyTheCurrentLineNumber(_ appearance: NSAppearance.Name) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        window.appearance = NSAppearance(named: appearance)
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(("first\n" + String(repeating: "x", count: 250) + "\nlast").utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let gutter = try #require(editor.subviews.compactMap { $0 as? EditorLineNumbers }.first)
        let text = editor.textView
        let bitmap = try #require(gutter.bitmapImageRepForCachingDisplay(in: gutter.bounds))
        @MainActor func highlighted(at offset: Int, x: CGFloat = 5) throws -> Bool {
            let fragment = try #require(text.lineFragment(at: offset))
            let y = gutter.convert(fragment, from: text).midY
            let color = try #require(bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide) / gutter.bounds.width),
                y: Int(y * CGFloat(bitmap.pixelsHigh) / gutter.bounds.height))?.usingColorSpace(.sRGB))
            return color.greenComponent > color.redComponent + 0.1
        }
        try sendEditorKeys("Vj", in: window)
        gutter.cacheDisplay(in: gutter.bounds, to: bitmap)
        #expect(try !highlighted(at: 0))
        let start = editor.model.start(of: 1)
        #expect(try !highlighted(at: start, x: 4))
        #expect(try highlighted(at: start))
        #expect(try highlighted(at: start, x: gutter.bounds.width - 2))
        #expect(try !highlighted(at: start, x: gutter.bounds.width - 1))
        #expect(try !highlighted(at: editor.model.start(of: 2) - 1))

        try sendEditorKeys("\u{1b}Gi", in: window)
        gutter.cacheDisplay(in: gutter.bounds, to: bitmap)
        #expect(try highlighted(at: editor.model.start(of: 2)))
        text.moveUp(nil)
        gutter.cacheDisplay(in: gutter.bounds, to: bitmap)
        #expect(try highlighted(at: editor.model.start(of: 1)))
        #expect(try !highlighted(at: editor.model.start(of: 2)))

        editor.active = false
        gutter.cacheDisplay(in: gutter.bounds, to: bitmap)
        #expect(try !highlighted(at: editor.model.start(of: 1)))
    }
}

@Test @MainActor func fileEditorFitsWideCurrentLineNumbers() async throws {
    defer { PaneFont.configure([:]) }
    PaneFont.configure([.editor: .init(size: 30.7)])
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let file = try #require(browser.activePane.previewEntry?.url)
        try Data(String(repeating: "x\n", count: 9999).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { browser.activePane.fileEditor != nil }
        let editor = try #require(browser.activePane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let width = ("9999" as NSString).size(withAttributes: [.font: PaneFont.currentLineNumber]).width
        #expect(editor.scrollView.frame.minX >= width + 9)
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
