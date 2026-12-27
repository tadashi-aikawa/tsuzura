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
@MainActor final class ListClickWindow: BrowserWindow {
    private var forwardedButtons: [Int] = []

    func checkSideButtonsIgnored(over view: NSView) throws {
        contentView?.layoutSubtreeIfNeeded()
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        forwardedButtons = []
        for number in [3, 4] { try sendSideButton(number, at: point) }
        #expect(forwardedButtons == [3, 4])
    }

    func sendSideButton(_ number: Int, at point: NSPoint) throws {
        let mouse = try #require(NSEvent.mouseEvent(with: .otherMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let cg = try #require(mouse.cgEvent)
        cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
        let event = try #require(NSEvent(cgEvent: cg))
        try #require(event.buttonNumber == number)
        sendEvent(event)
    }

    override func sendAppKitEvent(_ event: NSEvent) {
        if event.type == .otherMouseDown { forwardedButtons.append(event.buttonNumber); return }
        guard event.type == .leftMouseDown else { super.sendAppKitEvent(event); return }
        var hit = contentView?.superview?.hitTest(event.locationInWindow)
        while let view = hit {
            if let button = view as? FolderNavigationButton { button.performClick(nil); return }
            if let table = view as? PaneFileTableView {
                // 非表示の表ではNSTableViewのマウスアップ待ちに入らず、フォーカス移動と行の選択を再現する。
                if event.clickCount.isMultiple(of: 2) {
                    table.mouseDown(with: event)
                } else if !table.handleListClick(event) {
                    makeFirstResponder(table)
                    let row = table.row(at: table.convert(event.locationInWindow, from: nil))
                    if row >= 0 { table.selectRowIndexes([row], byExtendingSelection: false) }
                }
                return
            }
            hit = view.superview
        }
        Issue.record("クリックした行に一覧がありません")
    }
}

@MainActor private func clickRow(_ row: Int, in pane: PaneController, count: Int, flags: NSEvent.ModifierFlags = [],
                                x: CGFloat? = nil) throws {
    let table = pane.table
    let window = try #require(table.window)
    window.contentView?.layoutSubtreeIfNeeded()
    let rect = table.rect(ofRow: row)
    let point = table.convert(NSPoint(x: x ?? rect.midX, y: rect.midY), to: nil)
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1))
    window.sendEvent(event)
}

@MainActor private func doubleClick(_ row: Int, in pane: PaneController, flags: NSEvent.ModifierFlags = []) throws {
    for count in 1...2 { try clickRow(row, in: pane, count: count, flags: flags) }
}

@Test @MainActor func listDoubleClickChecksThePathAcrossReloads() async throws {
    try await withBrowser(fixtureExtension: "txt", window: ListClickWindow()) { browser, window in
        let pane = browser.activePane
        try clickRow(3, in: pane, count: 1)
        try #require(pane.previewEntry?.name == "3.txt")
        let folder = URL(filePath: pane.directoryPath).appending(component: "先頭")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading }
        try #require(pane.cursorIndex == 4)
        try clickRow(3, in: pane, count: 2)
        #expect(pane.fileRead == nil && pane.cursorIndex == 4)
        pane.reload()
        try #require(pane.isLoading)
        try send("\r", code: 36, to: window)
        try doubleClick(4, in: pane)
        try await waitFor { !pane.isLoading }
        #expect(pane.fileRead == nil && pane.fileEditor == nil)
        try clickRow(4, in: pane, count: 1)
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        browser.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        try clickRow(4, in: pane, count: 2)
        #expect(pane.fileRead == nil)
        try clickRow(4, in: pane, count: 1)
        pane.reload()
        try await waitFor { !pane.isLoading }
        try clickRow(4, in: pane, count: 2)
        try await waitFor { pane.fileEditor != nil }
        #expect(pane.fileEditor?.displayURL.lastPathComponent == "3.txt")
    }
}

@Test @MainActor func listDoubleClickDismissingKeymapIgnoresEarlierRowClick() async throws {
    let window = ListClickWindow()
    try await withBrowser(fixtureExtension: "txt", window: window) { browser, _ in
        let pane = browser.activePane
        // キーマップのパネルの左側で、一覧の同じ行に重なる位置をクリックする。
        try clickRow(3, in: pane, count: 1, x: 2)
        try #require(pane.cursorIndex == 3)
        try sendEditorKeys("jg?", in: window)
        try #require(pane.cursorIndex == 4 && window.keymap != nil)
        try clickRow(3, in: pane, count: 1, x: 2)
        try #require(window.keymap == nil)
        try clickRow(3, in: pane, count: 2, x: 2)
        #expect(pane.cursorIndex == 4 && pane.fileRead == nil)
    }
}

@Test @MainActor func listRepeatedClicksOpenAnExternalFileOnlyOnce() async throws {
    try await withBrowser(fixtureExtension: "bin", window: ListClickWindow()) { browser, _ in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data([0]).write(to: file)
        var opened: [URL] = []
        pane.openExternally = { opened.append($0) }
        for count in 1...6 {
            try clickRow(0, in: pane, count: count)
            await pane.fileRead?.value
            #expect(opened == (count == 1 ? [] : [file]))
        }
    }
}

@Test @MainActor func listFourClicksOpenTwoNestedFolders() async throws {
    try await withBrowser(window: ListClickWindow()) { browser, _ in
        let pane = browser.activePane
        let child = URL(filePath: pane.directoryPath).appending(component: "子")
        let nested = child.appending(component: "孫")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        pane.reload()
        try await waitFor { !pane.isLoading }
        try doubleClick(0, in: pane)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        try clickRow(0, in: pane, count: 3)
        #expect(pane.directoryPath == child.path)
        try clickRow(0, in: pane, count: 4)
        try await waitFor { !pane.isLoading && pane.directoryPath == nested.path }
    }
}

@Test @MainActor func listDoubleClickOpensOnlyTheClickedRow() async throws {
    try await withBrowser(fixtureExtension: "txt", window: ListClickWindow()) { browser, window in
        let pane = browser.activePane
        var external: [URL] = []
        pane.openExternally = { external.append($0) }
        try doubleClick(1, in: pane, flags: .shift)
        #expect(try status(pane).contains("選択モード　2件"))
        try clickRow(1, in: pane, count: 1, flags: .command)
        #expect(try status(pane).contains("選択モード　1件"))
        try clickRow(1, in: pane, count: 2, flags: .command)
        #expect(try status(pane).contains("選択モード　2件"))
        #expect(external.isEmpty && pane.fileRead == nil)
        try doubleClick(2, in: pane)
        #expect(external.map(\.lastPathComponent) == ["2.txt"])
        try send("\u{1b}", code: 53, to: window)
        try sendEditorKeys("c", in: window)
        try #require(pane.inputMode == .textEntry)
        try clickRow(4, in: pane, count: 1)
        try await waitFor { pane.inputMode == .navigation && !pane.isLoading }
        try clickRow(4, in: pane, count: 2)
        #expect(pane.inputMode == .navigation && pane.fileRead == nil)
        try doubleClick(3, in: pane)
        try await waitFor { pane.fileEditor != nil }
        #expect(pane.fileEditor?.displayURL.lastPathComponent == "3.txt")
        let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
        #expect(buttons.allSatisfy { $0.isHidden })
    }
}

@Test(arguments: [false, true]) @MainActor
func listFolderButtonsFollowHistoryAndActivateSplit(directAction: Bool) async throws {
    try await withBrowser(window: ListClickWindow()) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "子", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading }
        let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
        try #require(buttons.map(\.toolTip) == ["戻る (⌘O)", "進む (⌘I)", "親フォルダ (h)"])
        #expect(buttons.map(\.isEnabled) == [false, false, true])
        @MainActor func click(_ button: NSButton) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
        }
        try doubleClick(0, in: pane)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        let blank = pane.table.convert(NSPoint(x: 30, y: 10), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: blank, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 2, pressure: 1))
        pane.table.mouseDown(with: event)
        #expect(!pane.isLoading && pane.fileRead == nil && pane.directoryPath == child.path)
        #expect(buttons.map(\.isEnabled) == [true, false, true])
        try command("s", code: 1, in: window)
        let peer = browser.activePane
        try await waitFor { !peer.isLoading }
        if directAction { buttons[0].performClick(nil) }
        else { try click(buttons[0]) }
        try await waitFor { !pane.isLoading && pane.directoryPath == root.path }
        #expect(browser.activePane === pane && window.firstResponder === pane.table)
        #expect(peer.directoryPath == child.path && pane.previewEntry?.name == "子")
        #expect(buttons.map(\.isEnabled) == [false, true, true])
        try click(buttons[1])
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        try click(buttons[2])
        try await waitFor { !pane.isLoading && pane.directoryPath == root.path }
        #expect(buttons.map(\.isEnabled) == [true, false, true])
        try sendEditorKeys("c", in: window)
        #expect(buttons.allSatisfy { !$0.isEnabled })
        try send("\u{1b}", code: 53, to: window)
        try sendEditorKeys("i", in: window)
        #expect(buttons.allSatisfy { $0.isHidden && !$0.isEnabled })
    }
}

@Test @MainActor func listFolderButtonsRefreshWhenJumpCancelsHistory() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = pane.directoryPath
        let child = URL(filePath: root).appending(component: "子")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.open(path: child.path)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        try send("o", code: 31, modifiers: .command, to: window)
        try await waitFor { !pane.isLoading && pane.directoryPath == root }
        let back = try #require(pane.view.subviews.compactMap { $0 as? FolderNavigationButton }.first)
        try #require(!back.isEnabled)
        try send("i", code: 34, modifiers: .command, to: window)
        try #require(pane.isLoading && back.isEnabled)
        try sendEditorKeys("s8\r", in: window)
        #expect(!pane.isLoading && pane.previewEntry?.name == "8.rtf")
        #expect(!back.isEnabled)
    }
}

@Test @MainActor func listFolderButtonCancelsReservedPasteWithNotice() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = pane.directoryPath
        let child = URL(filePath: root).appending(component: "子")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.open(path: child.path)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        let back = try #require(pane.view.subviews.compactMap { $0 as? FolderNavigationButton }.first)
        pane.operations.beginCopy()
        try send("v", code: 9, modifiers: .command, to: window)
        try #require(pane.operations.pasteDestination === pane)
        back.performClick(nil)
        try await waitFor { !pane.isLoading && pane.directoryPath == root }
        #expect(pane.operations.pasteDestination == nil)
        #expect(try status(pane).contains("貼り付けを取りやめました"))
    }
}

@Test @MainActor func listFolderButtonsRefreshHoverWhenSwitchingTabs() async throws {
    let window = TabHoverWindow()
    try await withBrowser(window: window) { browser, _ in
        let first = browser.activePane
        window.contentView?.layoutSubtreeIfNeeded()
        let parent = try #require(first.view.subviews.compactMap { $0 as? FolderNavigationButton }.last)
        window.simulatedKey = true
        window.pointer = parent.convert(NSPoint(x: 11, y: 11), to: nil)
        browser.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        try #require(parent.contentTintColor == .labelColor)
        try sendEditorKeys("t", in: window)
        try #require(browser.activePane !== first)
        let other = try #require(browser.activePane.view.subviews.compactMap { $0 as? FolderNavigationButton }.last)
        #expect(other.contentTintColor == .labelColor)
        window.pointer = .zero
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === first && parent.contentTintColor == .secondaryLabelColor)
    }
}

@Test @MainActor func listFolderButtonsRefreshHoverWhenWindowRegainsKey() async throws {
    let window = TabHoverWindow()
    try await withBrowser(window: window) { browser, _ in
        window.contentView?.layoutSubtreeIfNeeded()
        let parent = try #require(browser.activePane.view.subviews.compactMap { $0 as? FolderNavigationButton }.last)
        window.pointer = parent.convert(NSPoint(x: 11, y: 11), to: nil)
        window.simulatedKey = true
        browser.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        #expect(parent.contentTintColor == .labelColor)
        window.simulatedKey = false
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        #expect(parent.contentTintColor == .secondaryLabelColor)
        window.pointer = .zero
        window.simulatedKey = true
        browser.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        #expect(parent.contentTintColor == .secondaryLabelColor)
    }
}

@Test @MainActor func listMouseSideButtonsNavigateUnderPointer() async throws {
    let window = ListClickWindow()
    try await withBrowser(window: window) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "子", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.open(path: child.path)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        try command("s", code: 1, in: window)
        try await waitFor { !browser.activePane.isLoading }
        window.contentView?.layoutSubtreeIfNeeded()
        let point = pane.view.convert(NSPoint(x: 50, y: 60), to: nil)
        for (number, target) in [(3, root), (4, child)] {
            try window.sendSideButton(number, at: point)
            try #require(browser.activePane === pane && pane.isLoading)
            try await waitFor { !pane.isLoading }
            #expect(pane.directoryPath == target.path)
        }
    }
}

@Test @MainActor func listMouseSideButtonsLeaveInputAndEditorAlone() async throws {
    let window = ListClickWindow()
    try await withBrowser(fixtureExtension: "txt", window: window) { browser, _ in
        let pane = browser.activePane
        for key in ["c", "i"] {
            try sendEditorKeys(key, in: window)
            let editor = try #require(window.firstResponder as? NSTextView)
            try window.checkSideButtonsIgnored(over: editor)
            #expect(window.firstResponder === editor && pane.inputMode == .textEntry)
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { !pane.isLoading }
        }
        try send("\r", code: 36, to: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try window.checkSideButtonsIgnored(over: editor.textView)
        #expect(pane.fileEditor === editor)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil)) @MainActor
func listMouseSideButtonsLeaveGitViewAlone() async throws {
    let window = ListClickWindow()
    try await withBrowser(window: window) { browser, _ in
        _ = try repository(browser.activePane)
        let view = try await openGraph(browser, window)
        try window.checkSideButtonsIgnored(over: view)
        #expect(browser.activePane.gitView === view)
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

@Test(.enabled(if: GitWorktree.executable() != nil)) @MainActor
func listCreateFolderLeavesGitViewAlone() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        _ = try repository(browser.activePane)
        let view = try await openGraph(browser, window)
        let create = try editorKeyEvent("n", [.command, .shift], "N", in: window)
        _ = window.performKeyEquivalent(with: create)
        #expect(window.firstResponder === view && browser.activePane.inputMode == .navigation)
    }
}

@Test(arguments: ["原稿", "原稿/"]) @MainActor
func listCreateFolderAcceptsEitherSpellingAndUndo(_ name: String) async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, trash in
        let pane = browser.activePane
        let create = try editorKeyEvent("n", [.command, .shift], "N", in: window)
        try #require(window.performKeyEquivalent(with: create))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(name, replacementRange: editor.selectedRange())
        _ = window.performKeyEquivalent(with: create)
        #expect(window.firstResponder === editor && editor.string == name)
        try send("\r", code: 36, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        let folder = try #require(pane.previewEntry)
        try #require(folder.name == "原稿" && folder.isDirectory)
        try sendEditorKeys("u", in: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["原稿"])
    }
}

@Test @MainActor func listCreateFolderRejectsNestedNameAndRequiresListFocus() async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, _ in
        let pane = browser.activePane
        let create = try editorKeyEvent("n", [.command, .shift], "N", in: window)
        try #require(window.performKeyEquivalent(with: create))
        let field = try #require(window.firstResponder as? NSTextView)
        field.insertText("子/孫", replacementRange: field.selectedRange())
        try send("\r", code: 36, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try status(pane).contains("この名前は使えません"))
        #expect(pane.table.numberOfRows == 35)
        try sendEditorKeys("i", in: window)
        let path = try #require(window.firstResponder as? NSTextView)
        _ = window.performKeyEquivalent(with: create)
        #expect(window.firstResponder === path && pane.isChoosingLocation)
        try send("\u{1b}", code: 53, to: window)
        try await waitFor { !pane.isLoading }
        try send("\r", code: 36, to: window)
        try await waitFor { pane.fileEditor != nil }
        _ = window.performKeyEquivalent(with: create)
        #expect(window.firstResponder === pane.fileEditor?.textView && pane.inputMode == .navigation)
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
        let main = TsuzuraApp.makeMainMenu(browser: { browser })
        let menu = try #require(main.items.compactMap(\.submenu).first { $0.title == "編集" })
        let undo = try #require(menu.item(withTitle: "取り消し"))
        menu.delegate?.menuNeedsUpdate?(menu)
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
        let main = TsuzuraApp.makeMainMenu(browser: { browser })
        let menu = try #require(main.items.compactMap(\.submenu).first { $0.title == "編集" })
        // 打鍵用の標準アクションと、一覧で開いた「編集」の有効条件を両方確かめる。
        let standard = main.responderActions
        for item in standard.items { item.target = pane.table }
        @MainActor func enabled() -> Set<String> {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            standard.update()
            let keys = Set(menu.items.filter { $0.keyEquivalentModifierMask == .command && $0.isEnabled }.map(\.keyEquivalent))
            #expect(keys == Set(standard.items.filter { $0.keyEquivalent != "w" && $0.isEnabled }.map(\.keyEquivalent)))
            return keys
        }
        @MainActor func choose(_ key: String) throws {
            let index = try #require(standard.items.firstIndex(where: { $0.keyEquivalent == key }))
            standard.performActionForItem(at: index)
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

@Test @MainActor func browserShortcutsTravelFolderHistory() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "子", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading }
        try sendEditorKeys("ggl", in: window)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        let arrows: NSEvent.ModifierFlags = [.command, .function, .numericPad]
        try send("\u{f702}", code: 123, modifiers: arrows, to: window)
        try await waitFor { !pane.isLoading && pane.directoryPath == root.path }
        #expect(pane.previewEntry?.path == child.path)
        try send("\u{f703}", code: 124, modifiers: arrows, to: window)
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
        let back = try editorKeyEvent("[", .command, "[", in: window)
        let forward = try editorKeyEvent("]", .command, "]", in: window)
        #expect(window.performKeyEquivalent(with: back))
        try await waitFor { !pane.isLoading && pane.directoryPath == root.path }
        #expect(window.performKeyEquivalent(with: forward))
        try await waitFor { !pane.isLoading && pane.directoryPath == child.path }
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
