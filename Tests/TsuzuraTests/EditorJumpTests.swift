import AppKit
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) @MainActor
func editorJumpShowsLabelsAndConsumesKeyRepeats(_ appearance: NSAppearance.Name) async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        window.appearance = NSAppearance(named: appearance)
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        try Data("let foo = foo + foo\nFoo".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let text = editor.textView
        let rect = text.visibleRect
        let bitmap = try #require(text.bitmapImageRepForCachingDisplay(in: rect))
        try sendEditorKeys("sfoo", in: window)
        let matches = try #require(text.jumpMatches)
        #expect(matches.map(\.range.location) == [4, 10, 16, 20])
        #expect(matches.compactMap(\.label) == ["a", "s", "d", "f"])
        #expect(try status(pane).contains("sfoo"))
        #expect(editor.model.cursor == 0)
        text.cacheDisplay(in: rect, to: bitmap)
        let layout = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        let box = layout.boundingRect(forGlyphRange: NSRange(location: 16, length: 3), in: container)
        let x = box.maxX + text.textContainerOrigin.x + 1 - rect.minX
        let y = box.minY + text.textContainerOrigin.y + 1 - rect.minY
        let color = try #require(bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide) / rect.width),
                                                y: Int(y * CGFloat(bitmap.pixelsHigh) / rect.height))?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.9 && color.blueComponent < 0.5)
        let cursor = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
        let cursorX = cursor.midX + text.textContainerOrigin.x - rect.minX
        let cursorY = cursor.maxY + text.textContainerOrigin.y - rect.minY - 1
        let line = try #require(bitmap.colorAt(x: Int(cursorX * CGFloat(bitmap.pixelsWide) / rect.width),
                                               y: Int(cursorY * CGFloat(bitmap.pixelsHigh) / rect.height))?.usingColorSpace(.sRGB))
        #expect(line.greenComponent > line.redComponent + 0.1)
        let down = try editorKeyEvent("d", [], "d", in: window)
        #expect(window.performKeyEquivalent(with: down))
        #expect(text.jumpMatches == nil && editor.model.cursor == 16)
        let held = try editorKeyEvent("d", [], "d", isARepeat: true, in: window)
        window.sendEvent(held)
        window.sendEvent(held)
        #expect(!editor.model.dirty && editor.model.pending.isEmpty)
        try sendEditorKeys("sF", in: window)
        #expect(text.jumpMatches?.count == 1 && editor.model.cursor == 16)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.cursor == 20 && text.jumpMatches == nil)
    }
}

private enum JumpBody: CaseIterable { case shortLines, wrappedLine, afterWrappedLine }

@Test(arguments: JumpBody.allCases) @MainActor
private func editorJumpCancelsWithoutEditingAndIgnoresHiddenText(_ variant: JumpBody) async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        let words = variant == .shortLines ? String(repeating: "word\n", count: 100) : String(repeating: "word ", count: 3000)
        let original = "abc def " + String(repeating: "x", count: 400) + "q\n" + words + (variant == .afterWrappedLine ? "\nz" : "z")
        try Data(original.utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(editor.textView.string == original)
        // 折り返した先頭行の末尾の q まで見えるよう、タブの行を除いた高さをそろえる。
        window.setContentSize(NSSize(width: 900, height: 380 + TabBar.height))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try sendEditorKeys("sq", in: window)
        #expect(editor.textView.jumpMatches?.first?.target.offset == 408)
        try sendEditorKeys("\u{1b}", in: window)
        let firstX = try #require(editor.textView.lineFragment(at: 8))
        let boundary = try #require(editor.textView.characterIndex(atY: firstX.maxY + 1))
        try #require((10..<408).contains(boundary))
        try sendEditorKeys("sxx", in: window)
        #expect(editor.textView.jumpMatches?.contains { $0.target.offset == boundary - 1 } == true)
        try sendEditorKeys("\u{1b}", in: window)
        // 改行の有無にかかわらず、表示範囲より下の z は削除先にならない。
        try sendEditorKeys("dsz", in: window)
        try #require(editor.textView.jumpMatches?.isEmpty == true)
        try sendEditorKeys("\r", in: window)
        #expect(try status(pane).contains("dsz　一致なし"))
        try sendEditorKeys("\u{7f}def\u{1b}", in: window)
        #expect(pane.workspace?.isJumping == false && editor.model.cursor == 0 && !editor.model.dirty)
        try sendEditorKeys("dsdef\r", in: window)
        #expect(editor.model.text == String(original.dropFirst(5)))
        #expect(editor.textView.string == editor.model.text)
        try sendEditorKeys("uvsdef\r", in: window)
        #expect(editor.model.selection == NSRange(location: 0, length: 5))
        try sendEditorKeys("swo\u{1b}", in: window)
        #expect(editor.model.mode == .visual && editor.model.selection == NSRange(location: 0, length: 5))
        try sendEditorKeys("\u{1b}sw", in: window)
        let first = try #require(editor.textView.jumpMatches?.first?.target.offset)
        let start = try #require(editor.textView.lineFragment(at: first))
        editor.scrollView.contentView.scroll(to: NSPoint(x: 0, y: start.maxY + 1))
        let scrolled = try #require(editor.textView.jumpMatches?.first?.target.offset)
        #expect(scrolled > first && pane.workspace?.isJumping == true)
        try sendEditorKeys("ord", in: window)
        #expect(try status(pane).contains("sword"))
        pane.cancelPendingKeys()
        #expect(pane.workspace?.isJumping == false && editor.model.text == original)
    }
}

@Test @MainActor func editorJumpSurvivesAListingChangeBehindTheEditor() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        let text = "one\ntwo add\nthree\nfour"
        try Data(text.utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try Data("x".utf8).write(to: url.deletingLastPathComponent().appending(component: "new.txt"))
        pane.reload()
        try sendEditorKeys("sa", in: window)
        try await waitFor { !pane.isLoading }
        try sendEditorKeys("dd", in: window)
        #expect(try status(pane).contains("sadd"))
        #expect(editor.model.text == text && !editor.model.dirty)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.cursor == 8)
    }
}

@Test @MainActor func editorJumpDoesNotConsumeTextInputOrSurviveTabSwitching() async throws {
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        try Data("// 🦉\nlet status = 2\n// end".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("/status\r", in: window)
        #expect(editor.model.cursor == 10)
        try sendEditorKeys("send\r", in: window)
        #expect(editor.model.cursor == 24)
        try sendEditorKeys("n", in: window)
        #expect(editor.model.cursor == 10)
        try sendEditorKeys(":tabnew\r", in: window)
        let listing = browser.activePane
        try await waitFor { !listing.isLoading }
        try sendEditorKeys("gt", in: window)
        try sendEditorKeys("dsend", in: window)
        #expect(editor.textView.jumpMatches?.count == 1)
        try send("\t", code: 48, modifiers: .control, to: window)
        #expect(browser.activePane === listing && editor.textView.jumpMatches == nil)
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === pane && !editor.model.dirty && editor.model.pending.isEmpty)
        try sendEditorKeys("i", in: window)
        #expect(!pane.handle(key: KeyStroke("s")) && pane.workspace?.isJumping == false)
    }
}

@Test @MainActor func editorJumpMovesBetweenEditorsInTheCurrentTab() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let url = try #require(first.previewEntry?.url)
        try Data("first target".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        try command("v", code: 9, in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        let secondURL = url.deletingLastPathComponent().appending(component: "other.txt")
        try Data("other target".utf8).write(to: secondURL)
        second.open(path: secondURL.path, edit: true)
        try await waitFor { second.fileEditor?.file.url == secondURL }
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("starg", in: window)
        let left = try #require(first.fileEditor)
        let right = try #require(second.fileEditor)
        let label = try #require(left.textView.jumpMatches?.first?.label)
        #expect(right.textView.jumpMatches?.first?.isEnterTarget == true)
        try sendEditorKeys(String(label), in: window)
        #expect(browser.activePane === first && window.firstResponder === left.textView)
        #expect(left.model.cursor == 6 && right.model.cursor == 0)
        #expect(left.textView.jumpMatches == nil && right.textView.jumpMatches == nil)
        try sendEditorKeys("sot\r", in: window)
        #expect(browser.activePane === second && window.firstResponder === right.textView)
        try sendEditorKeys("dsfir\r", in: window)
        #expect(browser.activePane === second && !left.model.dirty && !right.model.dirty)
        let remote = try #require(left.textView.jumpMatches?.first?.label)
        try sendEditorKeys(String(remote), in: window)
        #expect(browser.activePane === first && left.model.text == "arget" && !right.model.dirty)
        try sendEditorKeys("u", in: window)
        #expect(left.model.text == "first target" && !left.model.dirty)
    }
}
