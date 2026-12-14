import AppKit
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test @MainActor func editorNumberShortcutsEditAndSaveWithoutTouchingThePasteboard() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let increment = try editorKeyEvent("a", .command, "a", in: window)
        let decrement = try editorKeyEvent("x", .command, "x", in: window)
        try Data("残り 99 件 5\n残りなし\n42".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let changeCount = board.changeCount
        #expect(window.performKeyEquivalent(with: increment))
        #expect(editor.textView.string == "残り 100 件 5\n残りなし\n42")
        #expect(editor.model.column == 5 && editor.textView.selectedRange() == editor.model.selection)
        try sendEditorKeys("3", in: window)
        #expect(window.performKeyEquivalent(with: decrement))
        #expect(editor.model.column == 4 && editor.model.pending.isEmpty)
        try sendEditorKeys("j0", in: window)
        #expect(window.performKeyEquivalent(with: increment))
        #expect(window.performKeyEquivalent(with: decrement))
        #expect(editor.model.row == 1 && editor.model.column == 0)
        #expect(board.changeCount == changeCount)
        try sendEditorKeys(":wq\r", in: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(try String(contentsOf: file, encoding: .utf8) == "残り 97 件 5\n残りなし\n42")
    }
}

@Test(arguments: ["a", "x"]) @MainActor
func editorNumberShortcutsOnlyOverrideTheMenuInNormalMode(_ key: String) async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let event = try editorKeyEvent(key, .command, key, in: window)
        #expect(!window.performKeyEquivalent(with: event))
        let file = try #require(pane.previewEntry?.url)
        try Data("123".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.sendEvent(try editorKeyEvent("w", .control, "\u{17}", in: window))
        #expect(window.performKeyEquivalent(with: event))
        #expect(!pane.awaitingPrefixKey && !editor.model.dirty)
        for input in ["i", ":2", "/1", "v", "V"] {
            try sendEditorKeys(input, in: window)
            let pending = editor.model.pending
            #expect(!window.performKeyEquivalent(with: event))
            #expect(!editor.model.dirty && editor.model.pending == pending)
            try sendEditorKeys("\u{1b}", in: window)
        }
    }
}
