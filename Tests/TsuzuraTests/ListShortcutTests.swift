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
