import AppKit
import Quartz
import Testing
@testable import Tsuzura
import TsuzuraCore

@MainActor
private func send(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], to window: NSWindow) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    window.sendEvent(event)
}

@MainActor
private func command(_ key: String, code: UInt16, in window: NSWindow, control: Bool = false) throws {
    try send("w", code: 13, modifiers: .control, to: window)
    try send(key, code: code, modifiers: control ? .control : [], to: window)
}

@MainActor
private func status(_ pane: PaneController) throws -> String {
    let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
    return try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.last).stringValue
}

@Test @MainActor func splitFocusRoutesNavigationAndPreviewAndClosePreservesSelection() async throws {
    try await withBrowser { browser, window in
        let right = browser.activePane
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        try #require(right.previewEntry?.name == "1.txt")
        try command("v", code: 9, in: window, control: true)
        let left = browser.activePane
        try #require(left !== right && browser.panes.count == 2)
        try await waitFor { !left.isLoading }
        #expect(left.view.frame.maxX < right.view.frame.minX)
        #expect(left.directoryPath == right.directoryPath)
        #expect(right.previewEntry?.name == "1.txt")
        #expect(left.previewEntry?.name == "1.txt")
        #expect(window.firstResponder === left.table)
        try send("j", code: 38, to: window)
        #expect(left.previewEntry?.name == "2.txt" && right.previewEntry?.name == "1.txt")
        @MainActor func previewName() -> String? {
            browser.preview.view.subviews.compactMap { $0 as? QLPreviewView }.first?.previewItem?.previewItemURL?.lastPathComponent
        }
        try await waitFor { previewName() == "2.txt" }
        try command("l", code: 37, in: window)
        #expect(previewName() == "1.txt")
        #expect(window.firstResponder === right.table)
        try command("h", code: 4, in: window)
        try command("c", code: 8, in: window)
        #expect(browser.panes.count == 1 && browser.activePane === right)
        #expect(window.firstResponder === right.table && right.table.selectedRow == 1)
        #expect(try status(right).contains("選択モード　2件"))
        try command("c", code: 8, in: window)
        #expect(try status(right).contains("最後のペイン"))
    }
}

@Test @MainActor func splitDuringReloadKeepsScrollAndStartsWithIndependentHistory() async throws {
    try await withBrowser { browser, window in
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
        let right = browser.activePane
        window.setContentSize(NSSize(width: 1200, height: 580))
        try command("v", code: 9, in: window)
        let left = browser.activePane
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
        divider.mouseDragged(with: try mouse(.leftMouseDragged, dx: -1000))
        #expect(left.view.frame.width == PaneLayout.minimumPaneSize.width)
        try command("v", code: 9, in: window)
        #expect(browser.panes.count == 2)
        #expect(try status(left).contains("幅が足りません"))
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

@Test @MainActor func copyPastesIntoAnotherSplitAndCutRefreshesBothLists() async throws {
    try await withBrowser { browser, window in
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
        try command("j", code: 38, in: window)
        try send("x", code: 7, to: window)
        try await waitFor { !source.isOperating && !source.isLoading }
        for pane in [source, receiver] {
            let row = try #require(pane.table.rowView(atRow: 1, makeIfNecessary: true))
            #expect(row.alphaValue == 0.5)
        }
        for _ in 0..<2 { try send("y", code: 16, to: window) }
        try await waitFor { !source.isOperating && !source.isLoading }
        try command("k", code: 40, in: window)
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
        try command("j", code: 38, in: window)
        try await waitFor { !source.isLoading }
        try send("j", code: 38, to: window)
        try send("x", code: 7, to: window)
        try await waitFor { !source.isOperating && !source.isLoading }
        try command("k", code: 40, in: window)
        try send("p", code: 35, to: window)
        try await waitFor { receiver.table.numberOfRows == 2 && source.table.numberOfRows == 35 }
        #expect(receiver.previewEntry?.name == "1.txt")
        #expect(!FileManager.default.fileExists(atPath: root.appending(component: "1.txt").path))
    }
}

@MainActor
private func withTrashBrowser(keyWindowCheck: ((NSWindow) -> Bool)? = nil,
                              _ test: @MainActor (BrowserWindowController, NSWindow, URL) async throws -> Void) async throws {
    let trash = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: trash) }
    let fs = LocalFileSystem(trashDirectory: { _ in trash }, recycle: { source in
        let destination = trash.appending(component: source.lastPathComponent)
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    })
    try await withBrowser(keyWindowCheck: keyWindowCheck, fileSystem: fs) { browser, window in
        try await test(browser, window, trash)
    }
}

@Test(arguments: [false, true]) @MainActor
func redoKeysReplayTrashAndReloadPeers(usesCommand: Bool) async throws {
    try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, trash in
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
        try await waitFor { original.table.numberOfRows == 35 }

        try send("w", code: 13, modifiers: .control, to: window)
        try sendRedo()
        #expect(!original.isOperating && !original.awaitingLayoutKey)

        for (key, code, flags): (String, UInt16, NSEvent.ModifierFlags) in [("r", 15, []), ("l", 37, .command)] {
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
        let top = browser.activePane
        try await waitFor { !top.isLoading }
        #expect(original.previewEntry?.name == "0.txt" && top.previewEntry?.name == "0.txt")
        top.reload()
        try #require(top.isLoading)
        try sendRedo(viaKeyEquivalent: true)
        #expect(top.isOperating && !browser.canClose)
        #expect(try status(top) == "やり直し中…")
        try command("w", code: 13, in: window)
        try sendRedo()
        #expect(!original.isOperating)
        try await waitFor { original.table.numberOfRows == 34 && top.table.numberOfRows == 34 }
        #expect(try status(top) == "1件をやり直しました")
        #expect(FileManager.default.fileExists(atPath: trash.appending(component: "0.txt").path))
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        #expect(try status(original).contains("対象の行を選び直してください"))
        try await waitFor { !original.isLoading && !original.isOperating }
        try send("u", code: 32, to: window)
        try await waitFor { original.table.numberOfRows == 35 && top.table.numberOfRows == 35 }
        #expect(try status(original) == "1件を元に戻しました")
    }
}

@Test @MainActor func cancelledSplitPrefixDiscardsPendingTrashKey() async throws {
    try await withTrashBrowser { browser, window, trash in
        let pane = browser.activePane
        try send("d", code: 2, to: window)
        try command("\u{1b}", code: 53, in: window)
        try send("d", code: 2, to: window)
        #expect(!pane.isOperating && browser.panes.count == 1)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: pane.directoryPath + "/0.txt"))
    }
}

@Test @MainActor func trashRefreshesPeerAndBusyPaneSurvivesBothCloseCommands() async throws {
    try await withTrashBrowser { browser, window, trash in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        let top = browser.activePane
        try #require(original !== top)
        try await waitFor { !top.isLoading }
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        try #require(top.isOperating)
        try command("c", code: 8, in: window)
        #expect(try status(top).contains("操作中"))
        try command("w", code: 13, in: window)
        try command("o", code: 31, in: window)
        #expect(try status(original).contains("操作中"))
        #expect(browser.panes.count == 2 && browser.activePane === original)
        try await waitFor { top.table.numberOfRows == 34 && original.table.numberOfRows == 34 }
        #expect(FileManager.default.fileExists(atPath: trash.appending(component: "0.txt").path))
        try #require(original.previewEntry?.name == "1.txt")
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        #expect(try status(original).contains("対象の行を選び直してください"))
        try await waitFor { !original.isLoading && !original.isOperating }
        #expect(FileManager.default.fileExists(atPath: original.directoryPath + "/1.txt"))
        try send("u", code: 32, to: window)
        try await waitFor { original.table.numberOfRows == 35 && top.table.numberOfRows == 35 }
        #expect(try status(original).contains("戻しました"))
        #expect(try status(top).contains("ゴミ箱へ移しました"))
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
        let top = browser.activePane
        try await waitFor { !top.isLoading }
        try #require(top.previewEntry?.path == copy.path)
        try command("j", code: 38, in: window)
        try send("u", code: 32, to: window)
        try await waitFor { top.table.numberOfRows == 35 && original.table.numberOfRows == 35 }
        try command("k", code: 40, in: window)
        let neighbor = try #require(top.previewEntry)
        for _ in 0..<2 { try send("d", code: 2, to: window) }
        #expect(try status(top).contains("対象の行を選び直してください"))
        try await waitFor { !top.isLoading && !top.isOperating }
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
        let lower = browser.activePane
        let root = URL(filePath: lower.directoryPath)
        for index in 0..<6 {
            try FileManager.default.createDirectory(at: root.appending(component: "folder\(index)"), withIntermediateDirectories: false)
        }
        window.setContentSize(NSSize(width: 780, height: 285))
        try command("s", code: 1, in: window)
        let upper = browser.activePane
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

@Test(arguments: ["path", "z", "gr", "/", "r", "o"]) @MainActor
func textInputKeepsControlWAndClickingPeerCancels(mode: String) async throws {
    try await withBrowser { browser, window in
        let original = browser.activePane
        try command("s", code: 1, in: window)
        let top = browser.activePane
        try #require(original !== top)
        try await waitFor { !top.isLoading }
        if mode == "path" { try send("l", code: 37, modifiers: .command, to: window) }
        else { for key in mode { _ = top.handle(key: KeyStroke(String(key))) } }
        try #require(window.firstResponder is NSTextView)
        #expect(!top.handle(key: KeyStroke("w", modifiers: .control)))
        #expect(!top.handle(key: KeyStroke("s")))
        let point = original.view.convert(NSPoint(x: 2, y: 2), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(click)
        #expect(browser.activePane === original && browser.panes.count == 2)
        try await waitFor { !top.isLoading }
        #expect(window.firstResponder === original.table)
        #expect(top.table.numberOfRows == 35)
    }
}
