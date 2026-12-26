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

@Test @MainActor func listFileShortcutsCopyPasteCutAndTrashOnce() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window, trash in
        let pane = browser.activePane
        @MainActor func shortcut(_ key: String, repeatKey: Bool = false) throws {
            let event = try editorKeyEvent(key, .command, key, isARepeat: repeatKey, in: window)
            #expect(window.performKeyEquivalent(with: event))
        }
        try sendEditorKeys("P", in: window)
        try send("\u{f701}", code: 125, modifiers: [.shift, .function, .numericPad], to: window)
        try shortcut("c")
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(board.pasteboardItems?.count == 2)
        #expect(try !status(pane).contains("選択モード"))
        try shortcut("v")
        try await waitFor { pane.table.numberOfRows == 37 && !pane.isLoading }
        try shortcut("v", repeatKey: true)
        #expect(!pane.isOperating)
        try shortcut("x")
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(FilePasteboard(board: board).cutFiles()?.count == 1)
        let count = board.changeCount
        try shortcut("x", repeatKey: true)
        #expect(!pane.isOperating && board.changeCount == count)
        let name = try #require(pane.previewEntry?.name)
        @MainActor func delete(repeatKey: Bool) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
                charactersIgnoringModifiers: "\u{7f}", isARepeat: repeatKey, keyCode: 51))
            #expect(window.performKeyEquivalent(with: event))
        }
        try delete(repeatKey: false)
        try await waitFor { pane.table.numberOfRows == 36 && !pane.isLoading }
        try delete(repeatKey: true)
        #expect(!pane.isOperating)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == [name])
        try shortcut("z")
        try await waitFor { pane.table.numberOfRows == 37 && !pane.isLoading }
        let redo = try editorKeyEvent("z", [.command, .shift], "Z", in: window)
        #expect(window.performKeyEquivalent(with: redo))
        try await waitFor { pane.table.numberOfRows == 36 && !pane.isLoading }
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == [name])
    }
}

@Test @MainActor func listFileShortcutsRenameAndLeaveTextInputAlone() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        for key in ["\u{f705}", "i", "/"] {
            if key == "\u{f705}" { try send(key, code: 120, modifiers: .function, to: window) }
            else { try sendEditorKeys(key, in: window) }
            let editor = try #require(window.firstResponder as? NSTextView)
            if key == "\u{f705}" {
                #expect(editor.string == "0.rtf")
                editor.insertText("new", replacementRange: editor.selectedRange())
                #expect(editor.string == "new.rtf")
                let menu = try #require(TsuzuraApp.makeMainMenu().items.compactMap(\.submenu).first { $0.title == "編集" })
                let undo = try #require(menu.items.first { $0.keyEquivalent == "z" })
                undo.target = pane.table
                menu.update()
                #expect(undo.isEnabled)
                menu.performActionForItem(at: menu.index(of: undo))
                #expect(editor.string == "0.rtf")
            }
            for letter in ["a", "c", "x", "v", "z"] {
                let event = try editorKeyEvent(letter, .command, letter, in: window)
                #expect(!window.performKeyEquivalent(with: event))
            }
            #expect(!pane.isOperating && pane.inputMode == .textEntry)
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { !pane.isLoading && pane.inputMode == .navigation }
        }
    }
}

@Test @MainActor func listFileShortcutsCopyFilesWhenWebPreviewHasNoSelection() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "md", pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        _ = try await previewSource(browser.preview)
        let copy = try editorKeyEvent("c", .command, "c", in: window)
        #expect(window.performKeyEquivalent(with: copy))
        try await waitFor { board.string(forType: .fileURL) != nil }
        #expect(board.string(forType: .fileURL) == browser.activePane.previewEntry?.url.absoluteString)
    }
}

@Test(arguments: ["untouched", "empty", "failure"], [true, false]) @MainActor
func listCopyKeepsOriginalFileAcrossImmediatePasteOrMove(_ selection: String, _ paste: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "md", pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let file = try #require(pane.previewEntry?.url)
        try #require(board.writeObjects([root.appending(component: "7.md") as NSURL]))
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        if selection != "untouched" {
            try clickWebPreview(web, in: window)
            try await web.runScript("getSelection().removeAllRanges()", arguments: [:])
            if selection == "failure" {
                try await web.runScript("window.getSelection = () => { throw new Error() }", arguments: [:])
            }
        }
        let copy = try editorKeyEvent("c", .command, "c", in: window)
        try #require(window.performKeyEquivalent(with: copy))
        #expect(pane.isOperating == (selection == "untouched"))
        if paste {
            let event = try editorKeyEvent("v", .command, "v", in: window)
            try #require(window.performKeyEquivalent(with: event))
        } else {
            try send("\u{f701}", code: 125, modifiers: .function, to: window)
            if selection != "untouched" { #expect(pane.cursorIndex == 1) }
        }
        try await waitFor { !pane.operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(board.string(forType: .fileURL) == file.absoluteString)
        #expect(!FileManager.default.fileExists(atPath: root.appending(component: "7_2.md").path))
        if paste {
            #expect(pane.previewEntry?.name == "0_2.md" && pane.table.numberOfRows == 36)
        }
    }
}

@Test(arguments: [false, true]) @MainActor
func listCopyNeverPastesOldFilesAfterTextSelectionOrClipboardChange(_ changed: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        try #require(board.writeObjects([root.appending(component: "7.txt") as NSURL]))
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        try clickWebPreview(web, in: window)
        try await web.runScript("await coloring; getSelection().selectAllChildren(document.querySelector('pre.source'))", arguments: [:])
        for key in ["c", "v"] {
            let event = try editorKeyEvent(key, .command, key, in: window)
            try #require(window.performKeyEquivalent(with: event))
        }
        if changed {
            board.clearContents()
            try #require(board.setString("later", forType: .string))
        }
        try await waitFor { !pane.operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(board.string(forType: .string) == (changed ? "later" : "text"))
        #expect(pane.table.numberOfRows == 35)
    }
}

@MainActor private func reserveListPaste(_ browser: BrowserWindowController, in window: NSWindow,
                                        click: Bool = true) async throws {
    let pane = browser.activePane
    if click {
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        try clickWebPreview(web, in: window)
        try await web.runScript("getSelection().removeAllRanges()", arguments: [:])
    }
    for key in ["c", "v"] {
        let event = try editorKeyEvent(key, .command, key, in: window)
        try #require(window.performKeyEquivalent(with: event))
    }
    try #require(pane.operations.pasteDestination === pane)
    #expect(try status(pane).contains("コピーを待っています…"))
}

@Test(arguments: ["undo", "redo", "u", "ctrlR", "cmdR"], [true, false]) @MainActor
func listReservedPasteConsumesHistoryBeforeOlderTrash(_ key: String, _ click: Bool) async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, trash in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("dd", in: window)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        try #require(!FileManager.default.fileExists(atPath: file.path))
        try await reserveListPaste(browser, in: window, click: click)
        #expect(pane.canPerformListEdit(.undo))
        switch key {
        case "u": try sendEditorKeys("u", in: window)
        case "ctrlR": try send("r", code: 15, modifiers: .control, to: window)
        default:
            let letter = key == "cmdR" ? "r" : "z"
            let event = try editorKeyEvent(letter, key == "redo" ? [.command, .shift] : .command, letter, in: window)
            try #require(window.performKeyEquivalent(with: event))
        }
        #expect(pane.operations.pasteDestination == nil)
        #expect(try status(pane).contains("貼り付けを取りやめました"))
        try await waitFor { !pane.operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(try status(pane).contains("貼り付けを取りやめました"))
        #expect(pane.table.numberOfRows == 34)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == [file.lastPathComponent])
        try sendEditorKeys("u", in: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Test(arguments: ["c", "x", "\u{7f}"], [false, true]) @MainActor
func listReservedPasteIgnoresRejectedClipboardCommands(_ key: String, _ reloading: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window, trash in
        let pane = browser.activePane
        let operations = pane.operations
        if reloading {
            // 一覧が届く前に、クリップボードへの書き込みだけが終わった状態。
            let file = try #require(pane.previewEntry?.url)
            try #require(board.writeObjects([file as NSURL]))
            operations.beginCopy()
            pane.reload()
            operations.beginCopyReload(operations.copyGeneration, in: pane)
            try send("v", code: 9, modifiers: .command, to: window)
            try #require(pane.isLoading)
        } else {
            try await reserveListPaste(browser, in: window, click: false)
            try #require(pane.isOperating)
        }
        try #require(operations.pasteDestination === pane)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "c" ? 8 : key == "x" ? 7 : 51))
        try #require(window.performKeyEquivalent(with: event))
        #expect(operations.pasteDestination === pane)
        #expect(try status(pane).contains("コピーを待っています…"))
        if reloading {
            try await waitFor { !pane.isLoading }
            operations.finishCopy(operations.copyGeneration, written: true)
        }
        try await waitFor { !operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(pane.table.numberOfRows == 36 && pane.previewEntry?.name == "0_2.txt")
        #expect(FilePasteboard(board: board).cutFiles() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }
}

@Test @MainActor func listReservedPasteUndoDuringReloadDoesNotRepeatIntoHistory() async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, _ in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("dd", in: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        // 大きいフォルダでコピーが終わり、一覧がまだ届いていない状態。
        let operations = pane.operations
        operations.beginCopy()
        pane.reload()
        operations.beginCopyReload(operations.copyGeneration, in: pane)
        try #require(pane.isLoading)
        try send("v", code: 9, modifiers: .command, to: window)
        try #require(operations.pasteDestination === pane)
        let undo = try editorKeyEvent("z", .command, "z", in: window)
        try #require(window.performKeyEquivalent(with: undo))
        try await waitFor { !pane.isLoading }
        operations.finishCopy(operations.copyGeneration, written: true)
        let repeatUndo = try editorKeyEvent("z", .command, "z", isARepeat: true, in: window)
        #expect(window.performKeyEquivalent(with: repeatUndo))
        #expect(!pane.isOperating && operations.history.canUndo)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try status(pane).contains("貼り付けを取りやめました"))
    }
}

@Test(arguments: ["trash", "cut", "folder", "pane", "tab", "hide", "rename", "editor"]) @MainActor
func listReservedPasteDoesNotResumeAfterLeavingList(_ action: String) async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, trash in
        if action == "pane" {
            try command("s", code: 1, in: window)
            try await waitFor { !browser.activePane.isLoading }
        }
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "child", directoryHint: .isDirectory)
        if action == "folder" {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            pane.reload()
            try await waitFor { !pane.isLoading }
        }
        try await reserveListPaste(browser, in: window)
        switch action {
        case "trash": try send("\u{7f}", code: 51, modifiers: .command, to: window)
        case "cut": try send("x", code: 7, modifiers: .command, to: window)
        case "folder":
            try sendEditorKeys("ggl", in: window)
            #expect(pane.directoryPath == folder.path)
            #expect(try status(pane).contains("貼り付けを取りやめました"))
            try sendEditorKeys("h", in: window)
        case "pane":
            try command("k", code: 40, in: window)
            #expect(browser.activePane !== pane)
            #expect(try status(pane).contains("貼り付けを取りやめました"))
            try command("j", code: 38, in: window)
        case "tab":
            try sendEditorKeys("t", in: window)
            #expect(browser.activePane !== pane)
            #expect(try status(pane).contains("貼り付けを取りやめました"))
            try sendEditorKeys("gT", in: window)
        case "hide":
            var hidden = false
            let hotKey = GlobalHotKeyController(browser: browser, environment: .init(hide: { hidden = true }))
            withExtendedLifetime(hotKey) { browser.hideApplication?() }
            #expect(hidden && pane.operations.pasteDestination == nil)
            #expect(try status(pane).contains("貼り付けを取りやめました"))
            pane.applicationDidBecomeActive()
        case "rename":
            try sendEditorKeys("c", in: window)
            #expect(pane.inputMode == .textEntry)
            try send("\u{1b}", code: 53, to: window)
        default:
            try sendEditorKeys("l", in: window)
            await pane.fileRead?.value
            #expect(pane.fileEditor != nil)
        }
        #expect(pane.operations.pasteDestination == nil)
        try await waitFor { !pane.operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(browser.activePane === pane && pane.directoryPath == root.path)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(files.count == (action == "trash" ? 34 : action == "folder" ? 36 : 35))
        #expect(!files.contains("0_2.txt"))
        if action == "trash" {
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["0.txt"])
        }
    }
}

@Test @MainActor func listReservedPasteTimesOutOnlyTheSelectionQuery() async throws {
    try await withBrowser(fixtureExtension: "md", keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        try clickWebPreview(web, in: window)
        try await web.runScript("""
            window.unanswered = new Promise(() => {});
            window.getSelection = () => ({isCollapsed: false, toString: () => window.unanswered});
            """, arguments: [:])
        let start = ContinuousClock.now
        try await reserveListPaste(browser, in: window, click: false)
        try await waitFor { !pane.operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(start.duration(to: .now) < .seconds(4))
        #expect(web.responseTimeout == .seconds(5))
        #expect(pane.previewEntry?.name == "0_2.md")
    }
}

@Test @MainActor func listReservedPasteInPeerSkipsSourceReload() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let source = browser.activePane
        let file = try #require(source.previewEntry?.url)
        try command("s", code: 1, in: window)
        let peer = browser.activePane
        try await waitFor { !peer.isLoading }
        let operations = source.operations
        // 読み直しの速さに依存せず、書き込みの前後で別ペインから貼り付ける。
        operations.beginCopy()
        try send("v", code: 9, modifiers: .command, to: window)
        try #require(operations.pasteDestination === peer)
        try #require(board.writeObjects([file as NSURL]))
        operations.beginCopyReload(operations.copyGeneration, in: source)
        #expect(peer.isOperating && operations.pasteDestination == nil)
        try await waitFor { !peer.isOperating && !peer.isLoading && !source.isLoading }
        #expect(peer.table.numberOfRows == 36)
        operations.beginCopy()
        operations.beginCopyReload(operations.copyGeneration, in: source)
        #expect(operations.waitsForCopy(in: source) && !operations.waitsForCopy(in: peer))
        operations.finishCopy(operations.copyGeneration, written: true)
    }
}

@Test(arguments: ["c", "a", "z"]) @MainActor
func listCommandRepeatAfterReleasingCommandDoesNotStartInput(_ key: String) async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let event = try editorKeyEvent(key, .command, key, in: window)
        try #require(window.performKeyEquivalent(with: event))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        window.sendEvent(try editorKeyEvent(key, [], key, isARepeat: true, in: window))
        #expect(pane.inputMode == .navigation && window.firstResponder === pane.table)
        try sendEditorKeys(key, in: window)
        #expect(pane.inputMode == .textEntry)
        try send("\u{1b}", code: 53, to: window)
    }
}

@Test @MainActor func listCommandHistoryRepeatsOnlyWithOriginalModifiers() async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, _ in
        let pane = browser.activePane
        for _ in 0..<2 {
            try sendEditorKeys("dd", in: window)
            try await waitFor { !pane.isOperating && !pane.isLoading }
        }
        for flags in [NSEvent.ModifierFlags.command, [.command, .shift]] {
            for repeatKey in [false, true] {
                let event = try editorKeyEvent("z", flags, flags.contains(.shift) ? "Z" : "z", isARepeat: repeatKey, in: window)
                try #require(window.performKeyEquivalent(with: event))
                try await waitFor { !pane.isOperating && !pane.isLoading }
            }
            #expect(pane.table.numberOfRows == (flags.contains(.shift) ? 33 : 35))
        }
        let releasedShift = try editorKeyEvent("z", .command, "z", isARepeat: true, in: window)
        #expect(window.performKeyEquivalent(with: releasedShift))
        #expect(!pane.isOperating)
    }
}

@Test @MainActor func listCommandForwardDeleteDoesNotTrash() async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, trash in
        let pane = browser.activePane
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .function],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{f728}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 117))
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(pane.table.numberOfRows == 35)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }
}

@Test @MainActor func listHistoryShortcutsAndMenuWorkInUnreadableFolder() async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, _ in
        let pane = browser.activePane
        let manager = FileManager.default
        let file = try #require(pane.previewEntry?.url)
        let denied = file.deletingLastPathComponent().appending(component: "denied", directoryHint: .isDirectory)
        try sendEditorKeys("dd", in: window)
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 34 }
        try manager.createDirectory(at: denied, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o300])
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        pane.open(path: denied.path)
        try await waitFor { pane.directoryPath == denied.path && !pane.isLoading && pane.table.isHiddenOrHasHiddenAncestor }
        try #require(window.makeFirstResponder(nil))
        let menu = try #require(TsuzuraApp.makeMainMenu().items.compactMap(\.submenu).first { $0.title == "編集" })
        let undo = try #require(menu.items.first { $0.keyEquivalent == "z" })
        undo.target = window
        menu.update()
        #expect(undo.isEnabled)
        let z = try editorKeyEvent("z", .command, "z", in: window)
        try #require(window.performKeyEquivalent(with: z))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(manager.fileExists(atPath: file.path))
        menu.update()
        #expect(!undo.isEnabled)
        let redo = try editorKeyEvent("z", [.command, .shift], "Z", in: window)
        try #require(window.performKeyEquivalent(with: redo))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(!manager.fileExists(atPath: file.path))
        menu.update()
        menu.performActionForItem(at: menu.index(of: undo))
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(manager.fileExists(atPath: file.path))
    }
}

@Test @MainActor func listEditMenuTracksFilesClipboardAndHistory() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: board) { browser, window, _ in
        let pane = browser.activePane
        let menu = try #require(TsuzuraApp.makeMainMenu().items.compactMap(\.submenu).first { $0.title == "編集" })
        // 非表示ウィンドウではメニューの送り先を明示する。
        for item in menu.items where !item.keyEquivalent.isEmpty { item.target = pane.table }
        @MainActor func enabled() -> Set<String> {
            menu.update()
            return Set(menu.items.filter { !$0.keyEquivalent.isEmpty && $0.isEnabled }.map(\.keyEquivalent))
        }
        @MainActor func choose(_ key: String) throws {
            let index = try #require(menu.items.firstIndex(where: { $0.keyEquivalent == key }))
            menu.performActionForItem(at: index)
        }
        #expect(enabled() == ["x", "c", "a"])
        try choose("a")
        #expect(try status(pane).contains("選択モード　35件"))
        try send("\u{1b}", code: 53, to: window)
        try sendEditorKeys("P", in: window)
        try choose("c")
        #expect(enabled() == ["v"])
        try await waitFor { !pane.operations.isCopyPending && !pane.isOperating && !pane.isLoading }
        #expect(enabled() == ["x", "c", "a", "v"])
        try choose("v")
        #expect(enabled().isEmpty)
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 36 }
        #expect(enabled().contains("z"))
        try choose("z")
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 35 }
        #expect(!enabled().contains("z"))
        try choose("x")
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(FilePasteboard(board: board).cutFiles()?.count == 1)
        #expect(enabled().contains("v") && FilePasteboard(board: board).cutFiles()?.count == 1)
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
