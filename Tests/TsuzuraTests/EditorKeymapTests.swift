import AppKit
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test @MainActor func editorKeymapConsumesEditMenuShortcuts() async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let host = try #require(window as? BrowserWindow)
        try sendEditorKeys("\r", in: window)
        try await waitFor { browser.activePane.fileEditor != nil }
        let editor = try #require(browser.activePane.fileEditor)
        try sendEditorKeys("lxg?", in: window)
        try #require(host.keymap != nil)
        let selection = editor.textView.selectedRange()
        let text = editor.textView.string
        let menu = try #require(TsuzuraApp.makeMainMenu().items.compactMap(\.submenu).first { $0.title == "編集" })
        let selectAll = try #require(menu.items.first { $0.keyEquivalent == "a" })
        selectAll.target = editor.textView
        let commandA = try editorKeyEvent("a", .command, "a", in: window)
        if !window.performKeyEquivalent(with: commandA) {
            #expect(!menu.performKeyEquivalent(with: commandA))
        }
        for character in ["ち", "ф"] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: commandA.keyCode))
            #expect(window.performKeyEquivalent(with: event))
        }
        for key in ["x", "c", "v", "z"] {
            let event = try editorKeyEvent(key, .command, key, in: window)
            #expect(window.performKeyEquivalent(with: event))
        }
        #expect(host.keymap != nil)
        try sendEditorKeys("q", in: window)
        #expect(editor.textView.selectedRange() == selection && editor.textView.string == text)
        #expect(editor.model.text == text)
        // 非表示ウィンドウでもメニューまで届けば本文が全選択される。
        #expect(menu.performKeyEquivalent(with: commandA))
        #expect(editor.textView.selectedRange() == NSRange(location: 0, length: text.utf16.count))
    }
}

@Test @MainActor func editorKeymapPreservesEditingState() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let host = try #require(window as? BrowserWindow)
        let pane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let original = editor.model.text
        try sendEditorKeys("lx", in: window)
        let edited = editor.model.text
        try #require(edited != original)
        let selection = editor.textView.selectedRange()
        let cursor = editor.model.cursor
        window.setContentSize(NSSize(width: 420, height: 350))
        for close in ["q", "?", "\u{1b}"] {
            try sendEditorKeys("g?", in: window)
            let map = try #require(host.keymap)
            let first = try #require(map.scroll.documentView?.subviews.first)
            let labels = first.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
            #expect(["i", "a", "o", "Esc", ":w", ":q", "ZZ", "ZQ", "u", "Ctrl+R", "g?"].allSatisfy(labels.contains))
            try send("\u{f72d}", code: 121, modifiers: .function, to: window)
            #expect(map.scroll.contentView.bounds.minY == map.scroll.contentView.bounds.height)
            try sendEditorKeys("jux", in: window)
            try sendEditorKeys(close, in: window)
            if close == "?" {
                window.sendEvent(try editorKeyEvent("/", .shift, "?", isARepeat: true, in: window))
                #expect(editor.model.searchInput == nil)
            }
            #expect(host.keymap == nil && window.firstResponder === editor.textView)
            #expect(editor.model.text == edited && editor.model.mode == .normal)
            #expect(editor.model.cursor == cursor && editor.textView.selectedRange() == selection)
        }
        try sendEditorKeys("u", in: window)
        #expect(editor.model.text == original)
        try sendEditorKeys("vlg?", in: window)
        #expect(host.keymap == nil && editor.model.mode == .visual)
        try sendEditorKeys("\u{1b}dg?", in: window)
        #expect(host.keymap == nil && editor.model.text == original)
    }
}
