import AppKit
import Quartz
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
private func keyEvent(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
                      isARepeat: Bool = false, in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: isARepeat, keyCode: code))
}

@MainActor
func send(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
                  isARepeat: Bool = false, to window: NSWindow) throws {
    window.sendEvent(try keyEvent(key, code: code, modifiers: modifiers, isARepeat: isARepeat, in: window))
}

@MainActor
func command(_ key: String, code: UInt16, in window: NSWindow, control: Bool = false) throws {
    try send("w", code: 13, modifiers: .control, to: window)
    try send(key, code: code, modifiers: control ? .control : [], to: window)
}

@MainActor
private func sendColon(to window: NSWindow) throws {
    let layout = try #require(ASCIIKeyboardLayout())
    if let code = layout.keyCode(for: ":") {
        try send(":", code: code, to: window)
    } else {
        let code = try #require((UInt16(0)..<128).first { layout.key(for: $0, shifted: true) == ":" })
        try send(":", code: code, modifiers: .shift, to: window)
    }
}

@MainActor
private func sendQuitCommand(to window: NSWindow) throws {
    try sendColon(to: window)
    try send("q", code: 12, to: window)
    try send("\r", code: 36, to: window)
}

@MainActor
func status(_ pane: PaneController) throws -> String {
    let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
    return try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.last).stringValue
}

@Test(arguments: [NSEvent.ModifierFlags.control, .command], ["\r", "s"]) @MainActor
func splitOpenTargetsTheCursorRow(_ modifier: NSEvent.ModifierFlags, _ key: String) async throws {
    for folder in [false, true] {
        try await withBrowser(fixtureExtension: "txt", startupVisibleFrame: roomyVisibleFrame,
                              keyWindowCheck: { _ in true }) { browser, window in
            let source = browser.activePane
            let root = URL(filePath: source.directoryPath, directoryHint: .isDirectory)
            if folder {
                let child = root.appending(component: "子", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
                try Data("中身".utf8).write(to: child.appending(component: "child.txt"))
                source.reload()
                try await waitFor { !source.isLoading }
                try sendEditorKeys("gg", in: window)
            } else {
                try sendEditorKeys("vj", in: window)
            }
            let item = try #require(source.previewEntry)
            try #require(item.isDirectory == folder)
            let characters = modifier == .control && key == "s" ? "\u{13}" : key
            let event = try editorKeyEvent(key, modifier, characters, in: window)
            if modifier == .command { try #require(window.performKeyEquivalent(with: event)) }
            else { window.sendEvent(event) }
            try await waitFor { browser.activePane !== source && !browser.activePane.isLoading }
            let target = browser.activePane
            #expect(browser.panes.count == 2 && target.workspace === source.workspace)
            #expect(source.directoryPath == root.path && source.previewEntry?.path == item.path && source.fileEditor == nil)
            #expect(window.firstResponder === target.preferredResponder)
            if key == "\r" {
                #expect(target.view.frame.minX >= source.view.frame.maxX)
            } else {
                #expect(target.view.frame.minY >= source.view.frame.maxY)
            }
            if folder {
                #expect(target.directoryPath == item.path && target.previewEntry?.name == "child.txt")
            } else {
                #expect(target.fileEditor?.file.url.path == item.path)
                #expect(try status(source).contains("選択モード"))
            }
            window.sendEvent(try editorKeyEvent(key, modifier, characters, isARepeat: true, in: window))
            await target.fileRead?.value
            #expect(browser.activePane === target && browser.panes.count == 2)
        }
    }
}

@Test @MainActor func splitOpenLeavesTheListingAloneWhenUnavailable() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let source = browser.activePane
        let file = try #require(source.previewEntry?.url)
        window.setContentSize(NSSize(width: 550, height: 500))
        let event = try editorKeyEvent("\r", .control, "\r", in: window)
        window.sendEvent(event)
        await source.fileRead?.value
        #expect(try status(source).contains("左右に分割する幅が足りません"))
        #expect(browser.activePane === source && source.fileEditor == nil)

        try Data([0]).write(to: file)
        var external: URL?
        source.openExternally = { external = $0 }
        window.sendEvent(event)
        await source.fileRead?.value
        #expect(external == file && browser.panes.count == 1)
    }
}

@Test @MainActor func splitOpenHandlesTheContextMenuShortcutAndCancelsStaleReads() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let source = browser.activePane
        try #require(window.makeFirstResponder(source.table))
        let event = try editorKeyEvent("\r", .control, "\r", in: window)
        source.reload()
        window.sendEvent(event)
        try await waitFor { !source.isLoading }
        #expect(source.fileRead == nil && browser.panes.count == 1)

        source.table.contextMenuKeyDown(event)
        let pending = try #require(source.fileRead)
        try sendEditorKeys("j", in: window)
        await pending.value
        #expect(browser.panes.count == 1 && source.previewEntry?.name == "1.txt")
        source.table.contextMenuKeyDown(event)
        await source.fileRead?.value
        #expect(browser.activePane.fileEditor?.file.url.lastPathComponent == "1.txt")
        #expect(browser.panes.count == 2)
    }
}

@Test @MainActor func splitOpenDoesNotTakeOverTextInputOrTheEditor() async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let source = browser.activePane
        for key in ["c", "/", "\r"] {
            try sendEditorKeys(key, in: window)
            if key == "\r" { try await waitFor { source.fileEditor != nil } }
            let responder = window.firstResponder
            _ = window.performKeyEquivalent(with: try editorKeyEvent("s", .command, "s", in: window))
            window.sendEvent(try editorKeyEvent("s", .control, "\u{13}", in: window))
            await source.fileRead?.value
            #expect(browser.panes.count == 1 && window.firstResponder === responder)
            try sendEditorKeys("\u{1b}", in: window)
            try await waitFor { !source.isLoading }
        }
    }
}

@Test(arguments: [false, true]) @MainActor
func splitOpenReusesUnsavedText(throughLink: Bool) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let source = browser.activePane
        let file = try #require(source.previewEntry?.url)
        if throughLink {
            let link = file.deletingLastPathComponent().appending(component: "z.txt")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        }
        try sendEditorKeys("\r", in: window)
        try await waitFor { source.fileEditor != nil }
        try sendEditorKeys("x", in: window)
        try command("v", code: 9, in: window)
        let listing = browser.activePane
        try await waitFor { !listing.isLoading }
        if throughLink { try sendEditorKeys("G", in: window) }
        try #require(listing.previewEntry?.name == (throughLink ? "z.txt" : "0.txt"))
        window.sendEvent(try editorKeyEvent("s", .control, "\u{13}", in: window))
        await listing.fileRead?.value
        let target = browser.activePane
        try #require(target !== source && target !== listing && browser.panes.count == 3)
        #expect(target.view.frame.minY >= listing.view.frame.maxY)
        #expect(target.fileEditor?.displayURL.lastPathComponent == listing.previewEntry?.name)
        #expect(browser.activePane.fileEditor?.model.text == "ext")
        try sendEditorKeys("x", in: window)
        #expect(source.fileEditor?.model.text == "xt")
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil)) @MainActor
func splitOpenDoesNotInterruptFileOperationsOrGit() async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let source = browser.activePane
        _ = try repository(source)
        try sendEditorKeys("yy", in: window)
        try #require(source.isOperating)
        let key = try editorKeyEvent("s", .command, "s", in: window)
        try #require(window.performKeyEquivalent(with: key))
        #expect(source.fileRead == nil && browser.panes.count == 1)
        try await waitFor { !source.isOperating && !source.isLoading }
        let graph = try await openGraph(browser, window)
        let count = browser.panes.count
        _ = window.performKeyEquivalent(with: key)
        window.sendEvent(try editorKeyEvent("s", .control, "\u{13}", in: window))
        #expect(browser.activePane.gitView === graph && browser.panes.count == count)
    }
}

@Test @MainActor func quitKeyCancelsPendingListAndLayoutKeys() async throws {
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        try send("j", code: 38, to: window)
        try #require(pane.previewEntry?.name == "1.txt")
        try send("g", code: 5, to: window)
        try send("q", code: 12, to: window)
        try send("g", code: 5, to: window)
        #expect(pane.previewEntry?.name == "1.txt")
        try command("q", code: 12, in: window)
        #expect(!pane.awaitingPrefixKey)
        #expect(browser.panes.count == 1)
    }
}

@Test @MainActor func colonQuitClosesTheActivePaneAndHidesFromTheLastPane() async throws {
    var hides = 0
    try await withBrowser(preview: PreviewController { nil }, hide: { hides += 1 }) { browser, window in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        let split = browser.activePane
        try #require(split !== original && split.isLoading)
        try sendColon(to: window)
        #expect(try status(split) == ":")
        try send("q", code: 12, to: window)
        #expect(try status(split) == ":q")
        #expect(browser.panes.count == 2 && hides == 0)
        try send("\r", code: 36, to: window)
        #expect(browser.panes.count == 1 && browser.activePane === original)
        #expect(window.firstResponder === original.table && hides == 0)

        original.reload()
        try #require(original.isLoading)
        try sendQuitCommand(to: window)
        #expect(browser.panes.count == 1 && hides == 1)
        #expect(browser.window === window)
    }
}

@Test @MainActor func quitKeyClosesTheLoadingPaneAndHidesFromTheLastPaneInSelectionMode() async throws {
    var hides = 0
    try await withBrowser(preview: PreviewController { nil }, hide: { hides += 1 }) { browser, window in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        try #require(browser.activePane !== original && browser.activePane.isLoading)
        try send("q", code: 12, to: window)
        #expect(browser.panes.count == 1 && browser.activePane === original)
        #expect(window.firstResponder === original.table && hides == 0)

        try send("v", code: 9, to: window)
        let selectionStatus = try status(original)
        try #require(selectionStatus.contains("選択モード"))
        try send("q", code: 12, to: window)
        #expect(browser.panes.count == 1 && hides == 1 && browser.window === window)
        #expect(try status(original) == selectionStatus)
        try sendQuitCommand(to: window)
        #expect(hides == 2)
        #expect(try status(original) == selectionStatus)
    }
}

@Test @MainActor func repeatedQuitKeyIsConsumedWithoutClosingPanesOrChangingPendingCommands() async throws {
    var hides = 0
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt", keyWindowCheck: { _ in true },
                          hide: { hides += 1 }) { browser, window in
        let original = browser.activePane
        let repeatedQuit = try keyEvent("q", code: 12, isARepeat: true, in: window)
        try command("s", code: 1, in: window)
        let split = browser.activePane
        window.sendEvent(repeatedQuit)
        try #require(browser.panes.count == 2 && browser.activePane === split && hides == 0)

        try send("q", code: 12, to: window)
        try #require(browser.panes.count == 1 && browser.activePane === original)
        window.sendEvent(repeatedQuit)
        #expect(hides == 0)
        try send("j", code: 38, isARepeat: true, to: window)
        #expect(original.previewEntry?.name == "1.txt")
        try send("g", code: 5, to: window)
        window.sendEvent(repeatedQuit)
        try send("g", code: 5, to: window)
        #expect(original.previewEntry?.name == "0.txt")
        try send("j", code: 38, to: window)
        try send("k", code: 40, isARepeat: true, to: window)
        #expect(original.previewEntry?.name == "0.txt")

        try send("w", code: 13, modifiers: .control, to: window)
        #expect(window.performKeyEquivalent(with: repeatedQuit))
        window.sendEvent(repeatedQuit)
        #expect(original.awaitingPrefixKey)
        try send("\u{1b}", code: 53, to: window)

        try sendColon(to: window)
        try send("q", code: 12, to: window)
        #expect(window.performKeyEquivalent(with: repeatedQuit))
        window.sendEvent(repeatedQuit)
        #expect(try status(original) == ":q")
        try send("\r", code: 36, to: window)
        #expect(hides == 1)
    }
}

@Test @MainActor func repeatedQuitKeyReachesTheFieldEditorWhileThePaneIsInNavigationMode() async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.isEditable = true
        browser.activePane.view.addSubview(field)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor && browser.activePane.inputMode == .navigation)

        editor.selectAll(nil)
        try send("q", code: 12, to: window)
        let repeatedQuit = try keyEvent("q", code: 12, isARepeat: true, in: window)
        #expect(!window.performKeyEquivalent(with: repeatedQuit))
        window.sendEvent(repeatedQuit)
        #expect(editor.string == "qq" && window.firstResponder === editor)
    }
}

@Test @MainActor func cancelledColonCommandDoesNotReplayTheCancellingKey() async throws {
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let commandL = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "l",
            charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
        for afterQuit in [false, true] {
            for (key, code): (String, UInt16) in [("\u{1b}", 53), ("j", 38)] {
                try sendColon(to: window)
                if afterQuit { try send("q", code: 12, to: window) }
                try send(key, code: code, to: window)
                #expect(try status(pane).isEmpty)
                #expect(pane.previewEntry?.name == "0.txt" && !pane.awaitingPrefixKey)
            }
        }
        try sendColon(to: window)
        #expect(window.performKeyEquivalent(with: commandL))
        #expect(window.firstResponder === pane.table && !pane.awaitingPrefixKey)
        try send("v", code: 9, to: window)
        let selectionStatus = try status(pane)
        try sendColon(to: window)
        #expect(try status(pane) == ":")
        try send("\u{1b}", code: 53, to: window)
        #expect(try status(pane) == selectionStatus)
        #expect(browser.panes.count == 1)
    }
}

@Test @MainActor func resigningActiveDiscardsPendingKeysInEveryPane() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let delegate = AppDelegate(browser: browser)
        let resign = Notification(name: NSApplication.didResignActiveNotification, object: NSApp)
        let become = Notification(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        let original = browser.activePane
        for paneCount in [1, 2] {
            if paneCount == 2 {
                try command("s", code: 1, in: window)
                try await waitFor { !browser.activePane.isLoading }
                _ = original.handle(key: KeyStroke("w", modifiers: .control))
                try #require(original.awaitingPrefixKey)
            }
            let pane = browser.activePane
            try send("v", code: 9, to: window)
            let selectionStatus = try status(pane)
            try sendColon(to: window)
            try send("q", code: 12, to: window)
            try #require(try status(pane) == ":q")

            delegate.applicationDidResignActive(resign)
            #expect(browser.panes.allSatisfy { !$0.awaitingPrefixKey })
            #expect(try status(pane) == selectionStatus)
            delegate.applicationDidBecomeActive(become)
            // 読み込み中にEnterを送ると、通常の一覧操作ではファイルを開かない。
            try #require(pane.isLoading)
            try send("\r", code: 36, to: window)
            #expect(browser.panes.count == paneCount && browser.activePane === pane)
            try await waitFor { browser.panes.allSatisfy { !$0.isLoading } }
        }

        let pane = browser.activePane
        try send("\u{1b}", code: 53, to: window)
        try send("d", code: 2, to: window)
        try #require(!pane.isOperating)
        delegate.applicationDidResignActive(resign)
        try send("d", code: 2, to: window)
        #expect(!pane.isOperating)
    }
}

@Test @MainActor func splitFocusRoutesNavigationAndPreviewAndClosePreservesSelection() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let left = browser.activePane
        for name in ["1.txt", "2.txt"] {
            try Data(name.utf8).write(to: URL(filePath: left.directoryPath).appending(component: name))
        }
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        try #require(left.previewEntry?.name == "1.txt")
        try command("v", code: 9, in: window, control: true)
        let right = browser.activePane
        try #require(left !== right && browser.panes.count == 2)
        try await waitFor { !right.isLoading }
        #expect(left.view.frame.maxX < right.view.frame.minX)
        #expect(abs(left.view.frame.width - right.view.frame.width) <= 1)
        #expect(left.directoryPath == right.directoryPath)
        #expect(right.previewEntry?.name == "1.txt")
        #expect(left.previewEntry?.name == "1.txt")
        #expect(window.firstResponder === right.table)
        try send("j", code: 38, to: window)
        #expect(right.previewEntry?.name == "2.txt" && left.previewEntry?.name == "1.txt")
        #expect(try await previewSource(browser.preview) == "2.txt")
        try command("h", code: 4, in: window)
        #expect(try await previewSource(browser.preview) == "1.txt")
        #expect(window.firstResponder === left.table)
        try command("l", code: 37, in: window)
        try command("c", code: 8, in: window)
        #expect(browser.panes.count == 1 && browser.activePane === left)
        #expect(window.firstResponder === left.table && left.table.selectedRow == 1)
        #expect(try status(left).contains("選択モード　2件"))
        try command("c", code: 8, in: window)
        #expect(try status(left).contains("最後のペイン"))
    }
}

@Test @MainActor func splitDuringReloadKeepsScrollAndStartsWithIndependentHistory() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let original = browser.activePane
        let child = URL(filePath: original.directoryPath).appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        for index in 0..<65 { try Data().write(to: child.appending(component: "\(index).txt")) }
        try Data().write(to: child.appending(component: ".hidden"))
        original.reload()
        try await waitFor { !original.isLoading }
        for _ in 0..<2 { try send("g", code: 5, to: window) }
        try send("l", code: 37, to: window)
        try await waitFor { !original.isLoading && original.directoryPath == child.path }
        try send(".", code: 47, to: window)
        try await waitFor { original.table.numberOfRows == 65 }
        try send("/", code: 44, to: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("64.txt", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { !original.isLoading && original.previewEntry?.name == "64.txt" }
        let scroll = try #require(original.table.enclosingScrollView)
        let offset = scroll.contentView.bounds.minY
        try #require(offset > 0)
        original.reload()
        try #require(original.isLoading)
        try command("v", code: 9, in: window)
        let copy = browser.activePane
        try #require(copy !== original && copy.isLoading)
        try command("w", code: 13, in: window)
        #expect(browser.activePane === original)
        try command("w", code: 13, in: window)
        try await waitFor { !copy.isLoading && !original.isLoading }
        #expect(copy.previewEntry?.name == "64.txt" && copy.table.numberOfRows == 65)
        try send("o", code: 31, modifiers: .command, to: window)
        #expect(try status(copy).contains("戻る先のフォルダがありません"))
        try command("c", code: 8, in: window)
        #expect(original.previewEntry?.name == "64.txt" && scroll.contentView.bounds.minY == offset)
        for _ in 0..<2 { try send("g", code: 5, to: window) }
        try send("n", code: 45, to: window)
        #expect(original.previewEntry?.name == "64.txt")
        try send("o", code: 31, modifiers: .command, to: window)
        try await waitFor { original.previewEntry?.url.path == child.path }
        try command("s", code: 1, in: window)
        let secondCopy = browser.activePane
        try #require(secondCopy !== original)
        #expect(original.view.frame.maxY < secondCopy.view.frame.minY)
        #expect(abs(original.view.frame.height - secondCopy.view.frame.height) <= 1)
        #expect(window.firstResponder === secondCopy.table)
        try await waitFor { !secondCopy.isLoading }
        try send("i", code: 34, modifiers: .command, to: window)
        #expect(try status(secondCopy).contains("次のフォルダがありません"))
        try command("w", code: 13, in: window)
        try #require(browser.activePane === original)
        for control in [false, true] {
            try command("i", code: 34, in: window, control: control)
            #expect(!original.isLoading && original.previewEntry?.url.path == child.path)
        }
        try command("o", code: 31, in: window, control: true)
        #expect(browser.panes.count == 1 && browser.activePane === original)
        try send("i", code: 34, modifiers: .control, to: window)
        try await waitFor { !original.isLoading && original.directoryPath == child.path }
    }
}

@Test @MainActor func draggingSplitDividerAndEqualizingUsesVisiblePaneSizes() async throws {
    try await withBrowser { browser, window in
        let left = browser.activePane
        window.setContentSize(NSSize(width: 1200, height: 580))
        try command("v", code: 9, in: window)
        let right = browser.activePane
        try #require(left !== right)
        let host = try #require(left.view.superview)
        let divider = try #require(host.subviews.first { $0 !== right.view && $0 !== left.view })
        let start = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        @MainActor func mouse(_ type: NSEvent.EventType, dx: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + dx, y: start.y),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        divider.mouseDown(with: try mouse(.leftMouseDown, dx: 0))
        divider.mouseDragged(with: try mouse(.leftMouseDragged, dx: 1000))
        #expect(right.view.frame.width == PaneLayout.minimumPaneSize.width)
        try command("v", code: 9, in: window)
        #expect(browser.panes.count == 2)
        #expect(try status(right).contains("幅が足りません"))
        // 「=」のキーコードとShiftの有無はASCII配列ごとに異なる。
        let equals = try #require([UInt16(24), 27].flatMap { code in
            [NSEvent.ModifierFlags(), .shift].compactMap { flags in
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "=", charactersIgnoringModifiers: "=",
                    isARepeat: false, keyCode: code)
            }
        }.first { KeyStroke(event: $0) == KeyStroke("=") })
        try send("w", code: 13, modifiers: .control, to: window)
        window.sendEvent(equals)
        #expect(abs(right.view.frame.width - left.view.frame.width) <= 1)
        window.setContentSize(window.contentMinSize)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(min(left.view.frame.width, right.view.frame.width) >= PaneLayout.minimumPaneSize.width)
    }
}

@Test @MainActor func splittingIntoRowsKeepsBothPanesAtTheirMinimumHeight() async throws {
    try await withBrowser { browser, window in
        try command("s", code: 1, in: window)
        try #require(browser.panes.count == 2)
        let startingHeight = window.frame.height

        window.setContentSize(window.contentMinSize)
        window.contentView?.layoutSubtreeIfNeeded()

        #expect(window.frame.height < startingHeight)
        #expect(window.contentView?.bounds.height == window.contentMinSize.height)
        for pane in browser.panes {
            #expect(pane.view.frame.height >= PaneLayout.minimumPaneSize.height)
        }
    }
}

@MainActor
func draggedURLs(from pane: PaneController, row: Int) throws -> [String] {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(pane.tableView(pane.table, writeRowsWith: IndexSet(integer: row), to: board))
    let items = try #require(board.pasteboardItems)
    return try items.map { try #require($0.string(forType: .fileURL)) }
}

@Test @MainActor func dragExportsTheSelectionOnlyWhenStartingOnASelectedRow() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let urls = (0...3).map { root.appending(component: "\($0).txt").absoluteString }
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        try #require(pane.cursorIndex == 2)
        #expect(try draggedURLs(from: pane, row: 1) == Array(urls.prefix(2)))
        #expect(try draggedURLs(from: pane, row: 3) == [urls[3]])
        #expect(try draggedURLs(from: pane, row: 0) == Array(urls.prefix(2)))
    }
}

@Test @MainActor func copyPastesIntoAnotherSplitAndCutRefreshesBothLists() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let source = browser.activePane
        let root = URL(filePath: source.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "dest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        source.reload()
        try await waitFor { !source.isLoading && source.table.numberOfRows == 36 }
        try command("s", code: 1, in: window)
        let receiver = browser.activePane
        try #require(receiver !== source)
        try await waitFor { !receiver.isLoading }
        try command("k", code: 40, in: window)
        try send("x", code: 7, to: window)
        try await waitFor { !source.isOperating && !source.isLoading }
        for pane in [source, receiver] {
            let row = try #require(pane.table.rowView(atRow: 1, makeIfNecessary: true))
            #expect(row.alphaValue == 0.45)
        }
        for _ in 0..<2 { try send("y", code: 16, to: window) }
        try await waitFor { !source.isOperating && !source.isLoading }
        try command("j", code: 38, in: window)
        try send("g", code: 5, to: window)
        try send("g", code: 5, to: window)
        try send("l", code: 37, to: window)
        try await waitFor { receiver.directoryPath == folder.path && !receiver.isLoading }
        var sourceUpdates = 0
        let previous = source.cursorDidChange
        source.cursorDidChange = { previous?(); sourceUpdates += 1 }
        try send("p", code: 35, to: window)
        try await waitFor { receiver.previewEntry?.name == "0.txt" && !receiver.isOperating && !receiver.isLoading }
        #expect(!source.isLoading && sourceUpdates == 0)
        source.cursorDidChange = previous
        #expect(try Data(contentsOf: folder.appending(component: "0.txt")) == Data("text".utf8))
        #expect(FileManager.default.fileExists(atPath: root.appending(component: "0.txt").path))
        try command("k", code: 40, in: window)
        try await waitFor { !source.isLoading }
        try send("j", code: 38, to: window)
        try send("x", code: 7, to: window)
        try await waitFor { !source.isOperating && !source.isLoading }
        try command("j", code: 38, in: window)
        try send("p", code: 35, to: window)
        try await waitFor { receiver.table.numberOfRows == 2 && source.table.numberOfRows == 35 }
        #expect(receiver.previewEntry?.name == "1.txt")
        #expect(!FileManager.default.fileExists(atPath: root.appending(component: "1.txt").path))
    }
}

@MainActor
func withTrashBrowser(pasteboard: NSPasteboard = .withUniqueName(), renameTrashedItems: Bool = false,
                      window testWindow: BrowserWindow? = nil,
                      keyWindowCheck: ((NSWindow) -> Bool)? = nil,
                      hide: @escaping @MainActor () -> Void = recordUnexpectedHide,
                      _ test: @MainActor (BrowserWindowController, NSWindow, URL) async throws -> Void) async throws {
    let trash = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: trash) }
    let fs = LocalFileSystem(trashDirectory: { _ in trash }, recycle: { source in
        let name = renameTrashedItems ? "trashed-" + source.lastPathComponent : source.lastPathComponent
        let destination = trash.appending(component: name)
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    })
    try await withBrowser(fixtureExtension: "txt", window: testWindow, pasteboard: pasteboard,
                          keyWindowCheck: keyWindowCheck, fileSystem: fs,
                          hide: hide) { browser, window in
        try await test(browser, window, trash)
    }
}

@Test(arguments: ["y", "d"]) @MainActor
func listCopyAndTrashNeedOneKeyOnlyInSelectionMode(_ key: String) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: board) { browser, window, trash in
        let pane = browser.activePane
        let code: UInt16 = key == "y" ? 16 : 2
        try send(key, code: code, to: window)
        #expect(!pane.isOperating)
        #expect(board.pasteboardItems?.isEmpty != false)
        try send("\u{1b}", code: 53, to: window)
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        try #require(try status(pane).hasPrefix("選択モード　2件"))
        let second = URL(filePath: pane.directoryPath).appending(component: "1.txt")
        if key == "d" { try Data([9]).write(to: second, options: .atomic) }

        try send(key, code: code, to: window)
        try #require(pane.isOperating)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(!(try status(pane)).contains("選択モード"))
        let urls = board.pasteboardItems?.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } ?? []
        if key == "y" {
            #expect(urls.map(\.lastPathComponent) == ["0.txt", "1.txt"])
            #expect(pane.table.numberOfRows == 35)
        } else {
            #expect(urls.map(\.path) == [trash.appending(component: "0.txt").path])
            #expect(pane.table.numberOfRows == 34)
            #expect(try status(pane).contains("1件失敗"))
            #expect(!FileManager.default.fileExists(atPath: trash.appending(component: "1.txt").path))
            #expect(try Data(contentsOf: second) == Data([9]))
        }
    }
}

@Test @MainActor func singleDRequiresReselectingAfterReloadLosesTheSelection() async throws {
    var hides = 0
    try await withTrashBrowser(hide: { hides += 1 }) { browser, window, trash in
        let pane = browser.activePane
        let directory = URL(filePath: pane.directoryPath)
        let manager = FileManager.default
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        try #require(try status(pane).hasPrefix("選択モード　2件"))

        for name in ["0.txt", "1.txt"] { try manager.removeItem(at: directory.appending(component: name)) }
        pane.reload()
        try await waitFor { !pane.isLoading && pane.table.numberOfRows == 33 }
        let neighbor = try #require(pane.previewEntry?.url)

        try send("d", code: 2, to: window)
        let reselectionStatus = try status(pane)
        #expect(reselectionStatus == "2件失敗　「0.txt」、「1.txt」は変更されました。対象の行を選び直してください。")
        #expect(!pane.isOperating)
        try await waitFor { !pane.isLoading }
        try send("q", code: 12, to: window)
        #expect(hides == 1 && browser.activePane === pane)
        #expect(try status(pane) == reselectionStatus)
        #expect(manager.fileExists(atPath: neighbor.path))
        #expect(try manager.contentsOfDirectory(atPath: trash.path).isEmpty)

        try send("v", code: 9, to: window)
        try send("d", code: 2, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 32 }
        #expect(!manager.fileExists(atPath: neighbor.path))
        #expect(manager.fileExists(atPath: trash.appending(component: neighbor.lastPathComponent).path))
    }
}

private enum TrashPasteScenario: CaseIterable {
    case move, conflict, undone, externalClipboard
}

@Test(arguments: TrashPasteScenario.allCases) @MainActor
private func pasteUsesTheTrashedItemOnceAndKeepsItsOriginalName(_ scenario: TrashPasteScenario) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withTrashBrowser(pasteboard: board, renameTrashedItems: true) { browser, window, trash in
        let source = browser.activePane
        let root = URL(filePath: source.directoryPath)
        let folder = root.appending(component: "dest", directoryHint: .isDirectory)
        let original = root.appending(component: "0.txt")
        let recycled = trash.appending(component: "trashed-0.txt")
        let pasted = folder.appending(component: "0.txt")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        if scenario == .conflict { try Data([9]).write(to: pasted) }
        source.reload()
        try await waitFor { !source.isLoading }
        try command("s", code: 1, in: window)
        let receiver = browser.activePane
        try #require(receiver !== source)
        try await waitFor { !receiver.isLoading }
        for _ in 0..<2 { try send("g", code: 5, to: window) }
        try send("l", code: 37, to: window)
        try await waitFor { receiver.directoryPath == folder.path && !receiver.isLoading }

        try command("k", code: 40, in: window)
        try send("j", code: 38, to: window)
        for _ in 0..<2 { try send("y", code: 16, to: window) }
        try await waitFor { !source.isOperating && !source.isLoading }
        #expect(board.pasteboardItems?.first?.string(forType: .fileURL)?.hasSuffix("/1.txt") == true)
        try send("k", code: 40, to: window)
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        try await waitFor { !source.isOperating && !source.isLoading }
        #expect(board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) } == [recycled.absoluteString])
        #expect(FilePasteboard(board: board).cutFiles()?.isEmpty == true)
        #expect(!manager.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: recycled) == Data("text".utf8))
        if scenario == .undone {
            try send("u", code: 32, to: window)
            try await waitFor { !source.isOperating && !source.isLoading }
            #expect(manager.fileExists(atPath: original.path) && !manager.fileExists(atPath: recycled.path))
        }
        let external = root.appending(component: "1.txt")
        if scenario == .externalClipboard {
            board.clearContents()
            try #require(board.setString(external.absoluteString, forType: .fileURL))
        }

        try command("j", code: 38, in: window)
        try send("p", code: 35, to: window)
        try await waitFor { !receiver.isOperating && !receiver.isLoading }
        if scenario != .externalClipboard { #expect(board.pasteboardItems?.isEmpty != false) }
        switch scenario {
        case .externalClipboard:
            #expect(try manager.contentsOfDirectory(atPath: folder.path) == ["1.txt"])
            #expect(try Data(contentsOf: recycled) == Data("text".utf8))
            #expect(try Data(contentsOf: external) == Data("text".utf8))
            #expect(board.string(forType: .fileURL) == external.absoluteString)
        case .conflict:
            #expect(try status(receiver).contains("同じ名前の項目があります"))
            #expect(try Data(contentsOf: pasted) == Data([9]))
            #expect(manager.fileExists(atPath: recycled.path) && !manager.fileExists(atPath: original.path))
        case .undone:
            #expect(try status(receiver).hasPrefix("1件失敗　「0.txt」"))
            #expect(!manager.fileExists(atPath: pasted.path) && manager.fileExists(atPath: original.path))
        case .move:
            #expect(try Data(contentsOf: pasted) == Data("text".utf8))
            #expect(!manager.fileExists(atPath: recycled.path))
            try send("p", code: 35, to: window)
            try await waitFor { !receiver.isOperating && !receiver.isLoading }
            #expect(try status(receiver) == "クリップボードにファイルがありません")
            #expect(try manager.contentsOfDirectory(atPath: folder.path) == ["0.txt"])

            try send("u", code: 32, to: window)
            try await waitFor { !receiver.isOperating && !receiver.isLoading }
            #expect(manager.fileExists(atPath: recycled.path) && !manager.fileExists(atPath: pasted.path))
            try send("r", code: 15, modifiers: .command, to: window)
            try await waitFor { !receiver.isOperating && !receiver.isLoading }
            #expect(manager.fileExists(atPath: pasted.path) && !manager.fileExists(atPath: recycled.path))
            for _ in 0..<2 {
                try send("u", code: 32, to: window)
                try await waitFor { !receiver.isOperating && !receiver.isLoading }
            }
            #expect(try Data(contentsOf: original) == Data("text".utf8))
            #expect(!manager.fileExists(atPath: recycled.path) && !manager.fileExists(atPath: pasted.path))
        }
    }
}

@Test @MainActor func closeAndQuitKeysHideDuringAFileOperationAndCommandQWaits() async throws {
    var hides = 0
    try await withTrashBrowser(hide: { hides += 1 }) { browser, window, trash in
        let delegate = AppDelegate(browser: browser)
        let quitItem = try #require(TsuzuraApp.makeMainMenu().items.first?.submenu?.item(withTitle: "TSUZURAを終了"))
        #expect(quitItem.keyEquivalent == "q" && quitItem.keyEquivalentModifierMask == .command)
        #expect(quitItem.action == #selector(NSApplication.terminate(_:)))
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        let pane = browser.activePane
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        try #require(pane.isOperating)
        let progress = try status(pane)

        try send("q", code: 12, to: window)
        #expect(try status(pane) == progress)
        #expect(hides == 1 && browser.panes.count == 1 && pane.isOperating)

        window.performClose(nil)
        #expect(hides == 2 && browser.window === window && pane.isOperating)
        try sendQuitCommand(to: window)
        #expect(try status(pane) == progress)
        #expect(hides == 3 && browser.panes.count == 1 && pane.isOperating)
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)

        try await waitFor { !pane.isOperating && pane.table.numberOfRows == 34 }
        #expect(FileManager.default.fileExists(atPath: trash.appending(component: "0.txt").path))
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
    }
}

@Test(arguments: [false, true]) @MainActor
func redoKeysReplayTrashAndReloadPeers(usesCommand: Bool) async throws {
    var hides = 0
    try await withTrashBrowser(keyWindowCheck: { _ in true }, hide: { hides += 1 }) { browser, window, trash in
        let original = browser.activePane
        let modifiers: NSEvent.ModifierFlags = usesCommand ? .command : .control
        let redo = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: usesCommand ? "r" : "\u{12}",
            charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
        @MainActor func sendRedo(viaKeyEquivalent: Bool = false) throws {
            if usesCommand || viaKeyEquivalent { try #require(window.performKeyEquivalent(with: redo)) }
            else { window.sendEvent(redo) }
        }

        try sendRedo()
        #expect(try status(original) == "やり直す操作がありません")
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        try await waitFor { original.table.numberOfRows == 34 }
        try send("u", code: 32, to: window)
        try #require(original.isOperating)
        try send("q", code: 12, to: window)
        #expect(hides == 1 && original.isOperating)
        #expect(try status(original) == "取り消し中…")
        try await waitFor { original.table.numberOfRows == 35 }

        try send("w", code: 13, modifiers: .control, to: window)
        try sendRedo()
        #expect(!original.isOperating && !original.awaitingPrefixKey)

        for (key, code, flags): (String, UInt16, NSEvent.ModifierFlags) in [("c", 8, []), ("l", 37, .command)] {
            try send(key, code: code, modifiers: flags, to: window)
            let editor = try #require(window.firstResponder as? NSTextView)
            #expect(editor.isFieldEditor)
            #expect(!window.performKeyEquivalent(with: redo))
            if !usesCommand { window.sendEvent(redo) }
            #expect(!original.isOperating && window.firstResponder === editor)
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { !original.isLoading }
        }

        try command("s", code: 1, in: window)
        let bottom = browser.activePane
        try await waitFor { !bottom.isLoading }
        #expect(original.previewEntry?.name == "0.txt" && bottom.previewEntry?.name == "0.txt")
        bottom.reload()
        try #require(bottom.isLoading)
        try sendRedo(viaKeyEquivalent: true)
        #expect(bottom.isOperating)
        #expect(try status(bottom) == "やり直し中…")
        try send("q", code: 12, to: window)
        #expect(browser.panes.count == 2 && browser.activePane === bottom && hides == 1)
        #expect(try status(bottom) == "ファイル操作中のペインは閉じられません")
        try command("w", code: 13, in: window)
        try sendRedo()
        #expect(!original.isOperating)
        try command("v", code: 9, in: window)
        try #require(browser.panes.count == 3 && bottom.isOperating && !browser.activePane.isOperating)
        try send("q", code: 12, to: window)
        try #require(browser.panes.count == 2 && browser.activePane === original && hides == 1)
        try await waitFor { original.table.numberOfRows == 34 && bottom.table.numberOfRows == 34 }
        #expect(try status(bottom) == "1件をやり直しました")
        #expect(FileManager.default.fileExists(atPath: trash.appending(component: "0.txt").path))
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        #expect(try status(original).contains("対象の行を選び直してください"))
        try await waitFor { !original.isLoading && !original.isOperating }
        try send("u", code: 32, to: window)
        try await waitFor { original.table.numberOfRows == 35 && bottom.table.numberOfRows == 35 }
        #expect(try status(original) == "1件を元に戻しました")
    }
}

@Test @MainActor func cancelledPrefixesDiscardPendingTrashKey() async throws {
    try await withTrashBrowser { browser, window, trash in
        let pane = browser.activePane
        for useColon in [false, true] {
            pane.cancelPendingKeys()
            try send("d", code: 2, to: window)
            if useColon { try sendColon(to: window) }
            else { try send("w", code: 13, modifiers: .control, to: window) }
            try send("\u{1b}", code: 53, to: window)
            try send("d", code: 2, to: window)
            #expect(!pane.isOperating && !pane.awaitingPrefixKey && browser.panes.count == 1)
            try await waitFor { !pane.isOperating && !pane.isLoading }
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
            #expect(FileManager.default.fileExists(atPath: pane.directoryPath + "/0.txt"))
        }
    }
}

@Test @MainActor func trashRefreshesPeerAndBusyPaneSurvivesCloseCommands() async throws {
    try await withTrashBrowser { browser, window, trash in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        let bottom = browser.activePane
        try #require(original !== bottom)
        try await waitFor { !bottom.isLoading }
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        try #require(bottom.isOperating)
        try sendQuitCommand(to: window)
        #expect(browser.panes.count == 2 && browser.activePane === bottom)
        let quitStatus = try status(bottom)
        #expect(quitStatus.contains("操作中"))
        try send("q", code: 12, to: window)
        #expect(browser.panes.count == 2 && browser.activePane === bottom)
        #expect(try status(bottom) == quitStatus)
        try command("c", code: 8, in: window)
        #expect(try status(bottom).contains("操作中"))
        try command("w", code: 13, in: window)
        try command("o", code: 31, in: window)
        #expect(try status(original).contains("操作中"))
        #expect(browser.panes.count == 2 && browser.activePane === original)
        try await waitFor { bottom.table.numberOfRows == 34 && original.table.numberOfRows == 34 }
        #expect(FileManager.default.fileExists(atPath: trash.appending(component: "0.txt").path))
        try #require(original.previewEntry?.name == "1.txt")
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        #expect(try status(original).contains("対象の行を選び直してください"))
        try await waitFor { !original.isLoading && !original.isOperating }
        #expect(FileManager.default.fileExists(atPath: original.directoryPath + "/1.txt"))
        try send("u", code: 32, to: window)
        try await waitFor { original.table.numberOfRows == 35 && bottom.table.numberOfRows == 35 }
        #expect(try status(original).contains("戻しました"))
        #expect(try status(bottom).contains("ゴミ箱へ移しました"))
        try command("o", code: 31, in: window)
        #expect(browser.panes.count == 1 && original === browser.activePane)
    }
}

@Test @MainActor func undoRemovingPeerCursorRequiresReselectionBeforeTrash() async throws {
    try await withTrashBrowser { browser, window, _ in
        let original = browser.activePane
        for _ in 0..<2 { try send("y", code: 16, to: window) }
        try await waitFor { !original.isOperating && !original.isLoading }
        try send("p", code: 35, to: window)
        try await waitFor { original.table.numberOfRows == 36 }
        let copy = try #require(original.previewEntry)
        try command("s", code: 1, in: window)
        let bottom = browser.activePane
        try await waitFor { !bottom.isLoading }
        try #require(bottom.previewEntry?.path == copy.path)
        try command("k", code: 40, in: window)
        try send("u", code: 32, to: window)
        try await waitFor { bottom.table.numberOfRows == 35 && original.table.numberOfRows == 35 }
        try command("j", code: 38, in: window)
        let neighbor = try #require(bottom.previewEntry)
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        #expect(try status(bottom).contains("対象の行を選び直してください"))
        try await waitFor { !bottom.isLoading && !bottom.isOperating }
        #expect(FileManager.default.fileExists(atPath: neighbor.path))
    }
}

@Test @MainActor func movingForwardAfterCutAllowsTrashOnlyInThePaneThatPasted() async throws {
    try await withTrashBrowser { browser, window, trash in
        let peer = browser.activePane
        let root = URL(filePath: peer.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        for name in ["a", "b"] { try Data().write(to: child.appending(component: name)) }
        peer.reload()
        try await waitFor { !peer.isLoading }
        try command("s", code: 1, in: window)
        let mover = browser.activePane
        try #require(mover !== peer)
        try await waitFor { !mover.isLoading }

        for pane in [mover, peer] {
            try #require(browser.activePane === pane)
            for _ in 0..<2 { try send("g", code: 5, to: window) }
            try send("l", code: 37, to: window)
            try await waitFor { pane.directoryPath == child.path && pane.previewEntry?.name == "a" }
            if pane === mover {
                try send("x", code: 7, to: window)
                try await waitFor { !pane.isOperating && !pane.isLoading }
            }
            try send("o", code: 31, modifiers: .control, to: window)
            try await waitFor { !pane.isLoading && pane.directoryPath == root.path }
            try command("w", code: 13, in: window)
        }
        try send("p", code: 35, to: window)
        try await waitFor { mover.previewEntry?.name == "a" && !peer.isLoading }

        for pane in [peer, mover] {
            try command("w", code: 13, in: window)
            try #require(browser.activePane === pane)
            try send("i", code: 34, modifiers: .control, to: window)
            try await waitFor { pane.directoryPath == child.path && pane.previewEntry?.name == "b" }
            for _ in 0..<2 { try send("d", code: 2, to: window) }
            try await waitFor { !pane.isOperating && !pane.isLoading }
            if pane === peer {
                try #require(try status(peer).contains("対象の行を選び直してください"))
                try #require(FileManager.default.fileExists(atPath: child.appending(component: "b").path))
            }
        }
        #expect(FileManager.default.fileExists(atPath: trash.appending(component: "b").path))
    }
}

@Test @MainActor func clickingCompletionOverPeerSelectsCandidateInActivePane() async throws {
    try await withBrowser { browser, window in
        let upper = browser.activePane
        let root = URL(filePath: upper.directoryPath)
        for index in 0..<6 {
            try FileManager.default.createDirectory(at: root.appending(component: "folder\(index)"), withIntermediateDirectories: false)
        }
        let titleBarHeight = window.frame.height - window.contentLayoutRect.height
        let paneHeight = PaneLayout.minimumPaneSize.height * 2 + PaneLayout.dividerWidth
        window.setContentSize(NSSize(width: 780, height: paneHeight + titleBarHeight + TabBar.height))
        try command("s", code: 1, in: window)
        let lower = browser.activePane
        try #require(lower !== upper)
        try command("k", code: 40, in: window)
        try #require(browser.activePane === upper)
        let list = try #require(upper.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        table.rowHeight = 28
        try send("l", code: 37, modifiers: .command, to: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        try await waitFor { table.numberOfRows == 6 }
        window.contentView?.layoutSubtreeIfNeeded()
        let row = table.rect(ofRow: 5)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        try #require(lower.view.bounds.contains(lower.view.convert(point, from: nil)))
        @MainActor func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        window.sendEvent(try mouse(.leftMouseDown))
        window.sendEvent(try mouse(.leftMouseUp))
        #expect(browser.activePane === upper && window.firstResponder === editor)
        #expect(table.selectedRow == 5)
        #expect(editor.string.hasSuffix("/folder5"))
    }
}

@Test(arguments: ["path", "z", "e", "/", "r", "c", "o"]) @MainActor
func textInputKeepsColonQuitKeyAndControlWAndClickingPeerCancels(mode: String) async throws {
    try await withBrowser { browser, window in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        let bottom = browser.activePane
        try #require(original !== bottom)
        try await waitFor { !bottom.isLoading }
        if mode == "path" { try send("l", code: 37, modifiers: .command, to: window) }
        else { for key in mode { _ = bottom.handle(key: KeyStroke(String(key))) } }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        try sendColon(to: window)
        #expect(editor.string == ":" && !bottom.awaitingPrefixKey)
        try send("q", code: 12, to: window)
        #expect(editor.string == ":q" && !bottom.awaitingPrefixKey && browser.activePane === bottom)
        try send("q", code: 12, isARepeat: true, to: window)
        #expect(editor.string == ":qq" && window.firstResponder === editor)
        try send("e", code: 14, to: window)
        #expect(editor.string == ":qqe" && window.firstResponder === editor)
        #expect(!bottom.handle(key: KeyStroke("q")))
        #expect(!bottom.handle(key: KeyStroke("w", modifiers: .control)))
        #expect(!bottom.handle(key: KeyStroke("s")))
        let point = original.view.convert(NSPoint(x: 2, y: 2), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(click)
        #expect(browser.activePane === original && browser.panes.count == 2)
        try await waitFor { !bottom.isLoading }
        #expect(window.firstResponder === original.table)
        #expect(bottom.table.numberOfRows == 35)
    }
}
