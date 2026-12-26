import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@Test @MainActor func listNavigationKeysMoveCursorAndScroll() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let table = pane.table
        window.setContentSize(NSSize(width: 850, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()
        let rows = Int(table.visibleRect.height / table.rowHeight)
        try #require(rows > 1 && rows < table.numberOfRows - 1)
        try send("v", code: 9, to: window)
        for (key, code, index): (String, UInt16, Int) in [
            ("\u{f72d}", 121, rows), ("\u{f72c}", 116, 0), ("\u{f72b}", 119, 34), ("\u{f729}", 115, 0),
        ] {
            try send(key, code: code, modifiers: .function, to: window)
            #expect(table.selectedRow == index)
            #expect(table.visibleRect.contains(table.rect(ofRow: index)))
            #expect(try status(pane).contains("選択モード　\(index + 1)件"))
        }
    }
}

@Test(arguments: ["p", "u", "o"]) @MainActor
func listSelectionStartsNewShiftRangeAfterOperation(_ key: String) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: board) { browser, window, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        if key == "u" {
            pane.table.selectRowIndexes([10], byExtendingSelection: false)
            try sendEditorKeys("dd", in: window)
            try await waitFor { pane.table.numberOfRows == 34 && !pane.isLoading }
        } else if key == "p" {
            try #require(board.writeObjects([root.appending(component: "10.txt") as NSURL]))
        }
        try sendEditorKeys("gg", in: window)
        try send("\u{f701}", code: 125, modifiers: [.shift, .function], to: window)
        try sendEditorKeys(key, in: window)
        if key == "o" {
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.insertText("10-new.txt", replacementRange: editor.selectedRange())
            try send("\r", code: 36, to: window)
        }
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.selectedRow > 3 }
        try send("\u{f701}", code: 125, modifiers: [.shift, .function], to: window)
        #expect(try status(pane).contains("選択モード　4件"))
        let urls = try draggedURLs(from: pane, row: pane.table.selectedRow)
        #expect(urls.compactMap { URL(string: $0)?.lastPathComponent }.prefix(2) == ["0.txt", "1.txt"])
    }
}

// 非表示ウィンドウでAppKitが省くマウスイベントの配送だけを補う。
@MainActor private final class ListClickWindow: BrowserWindow {
    override func sendAppKitEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown else { super.sendAppKitEvent(event); return }
        var hit = contentView?.superview?.hitTest(event.locationInWindow)
        while let view = hit {
            if let table = view as? PaneFileTableView { table.mouseDown(with: event); return }
            hit = view.superview
        }
        Issue.record("クリックした行に一覧がありません")
    }
}

@Test(arguments: [NSEvent.ModifierFlags.shift, .command]) @MainActor
func listSelectionClickActivatesPeerAndCancelsNameEditing(_ flags: NSEvent.ModifierFlags) async throws {
    try await withBrowser(window: ListClickWindow()) { browser, window in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        let peer = browser.activePane
        try await waitFor { !peer.isLoading }
        try sendEditorKeys("c", in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("changed", replacementRange: editor.selectedRange())
        window.contentView?.layoutSubtreeIfNeeded()
        let table = original.table
        let rect = table.rect(ofRow: 2)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try await waitFor { !peer.isLoading && peer.inputMode == .navigation }
        #expect(browser.activePane === original && window.firstResponder === table)
        #expect(peer.previewEntry?.name == "0.rtf" && peer.cursorIndex == 0)
        #expect(try !status(peer).contains("選択モード"))
        #expect(original.cursorIndex == 2)
        #expect(try status(original).contains("選択モード　\(flags == .shift ? 3 : 1)件"))
    }
}

@Test @MainActor func listSelectionCombinesModifiedClicksKeysAndDragging() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let table = pane.table
        window.contentView?.layoutSubtreeIfNeeded()
        @MainActor func click(_ row: Int, _ flags: NSEvent.ModifierFlags) throws {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            table.mouseDown(with: event)
        }
        let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
        try send("\u{f701}", code: 125, modifiers: arrow.union(.shift), to: window)
        try click(4, .shift)
        #expect(try status(pane).contains("選択モード　5件"))
        try send("\u{f700}", code: 126, modifiers: arrow.union(.shift), to: window)
        try send("\u{f701}", code: 125, modifiers: arrow, to: window)
        #expect(pane.cursorIndex == 4)
        #expect(try status(pane).contains("選択モード　4件"))
        try click(1, .command)
        try click(6, .command)
        try click(8, .shift)
        #expect(pane.cursorIndex == 8)
        #expect(try status(pane).contains("選択モード　6件"))
        let urls = try draggedURLs(from: pane, row: 6)
        #expect(urls.compactMap { URL(string: $0)?.lastPathComponent } == ["0.rtf", "2.rtf", "3.rtf", "6.rtf", "7.rtf", "8.rtf"])
        table.selectRowIndexes([5], byExtendingSelection: false)
        #expect(try status(pane).contains("選択モード　6件"))
        let all = try editorKeyEvent("a", .command, "a", in: window)
        #expect(window.performKeyEquivalent(with: all))
        #expect(pane.cursorIndex == 5)
        #expect(try status(pane).contains("選択モード　35件"))
        try send("\u{1b}", code: 53, to: window)
        #expect(try !status(pane).contains("選択モード"))
    }
}

@Test @MainActor func listNavigationArrowsOnlyEnterFolders() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let flags: NSEvent.ModifierFlags = [.function, .numericPad]
        try send("\u{f703}", code: 124, modifiers: flags, to: window)
        #expect(pane.fileRead == nil && pane.directoryPath == root.path)
        let folder = root.appending(component: "子", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading }
        try send("\u{f729}", code: 115, modifiers: .function, to: window)
        try send("\u{f703}", code: 124, modifiers: flags, to: window)
        #expect(pane.directoryPath == folder.path)
        try send("\u{f702}", code: 123, modifiers: flags, to: window)
        try await waitFor { !pane.isLoading }
        #expect(pane.directoryPath == root.path && pane.previewEntry?.path == folder.path)
    }
}
