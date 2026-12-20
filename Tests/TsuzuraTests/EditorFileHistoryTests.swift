import AppKit
import Testing
@testable import Tsuzura
import TsuzuraCore

@Test func editorHistoryRanksDistinctPathsAndLimitsTheDisplayedMatches() {
    var history = EditorFileHistory(paths: ["relative", "/bad\0path", "/tmp/a", "/tmp/a"])
    #expect(history.paths == ["/tmp/a"])
    for i in 0...200 { history.record("/home/.config/\(i)/config.toml") }
    history.record("/home/.config/1/config.toml")
    #expect(history.paths.count == 200)
    #expect(history.paths.prefix(2) == ["/home/.config/1/config.toml", "/home/.config/200/config.toml"])
    #expect(!history.paths.contains("/home/.config/0/config.toml"))
    #expect(history.candidates(matching: "", home: "/home").count == 50)
    let matches = history.candidates(matching: "2/ config", home: "/home")
    #expect(matches.contains { $0.displayPath == "~/.config/2/config.toml" })
}

@Test @MainActor func editorHistoryReopensAHiddenFileFromAnotherDirectoryAndPersists() async throws {
    let defaults = MemoryDefaults()
    try await withBrowser(defaults: defaults) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(path: ".config/設定", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(component: ".config.toml")
        try Data("enabled = true".utf8).write(to: file)
        try sendEditorKeys("r", in: window)
        #expect(try status(pane).contains("最近開いたファイルがありません"))
        try sendEditorKeys("\u{1b}", in: window)
        pane.open(path: file.path, edit: true)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys(":q\r", in: window)
        pane.open(path: root.path)
        try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
        try sendEditorKeys("r", in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("設定/.con", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        #expect(list.selectedPath == file.path)
        window.contentView?.layoutSubtreeIfNeeded()
        let table = try #require(list.documentView as? NSTableView)
        let cell = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? FileCandidateView)
        #expect(cell.name.stringValue == ".config.toml")
        #expect(cell.folder.stringValue == "~/.config/設定")
        #expect(cell.name.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == PaneFont.listBold)
        #expect(cell.folder.attributedStringValue.attribute(.font, at: 10, effectiveRange: nil) as? NSFont == PaneFont.listBold)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.fileEditor?.file.url.path == file.path }
        #expect(pane.fileEditor?.model.text == "enabled = true")
        #expect(pane.directoryPath == folder.path)
        browser.saveWindowState()
        #expect(defaults.object(forKey: BrowserWindowController.editorHistoryKey) as? [String] == [file.path])
    }
    // 前のウィンドウの一時フォルダはもう無い。確定しても現在のフォルダを離れない。
    try await withBrowser(defaults: defaults) { browser, window in
        let pane = browser.activePane
        let origin = pane.directoryPath
        try sendEditorKeys("r", in: window)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        #expect(list.numberOfCandidates == 1)
        try sendEditorKeys("\r", in: window)
        try await waitFor { list.numberOfCandidates == 0 }
        #expect(pane.directoryPath == origin && pane.fileEditor == nil)
        #expect(try status(pane).contains("ファイルが見つかりません"))
    }
}

@Test @MainActor func editorHistoryKeepsTheParentVisibleForLongNames() {
    let cell = FileCandidateView(frame: NSRect(x: 0, y: 0, width: 180, height: 22))
    cell.show(NSAttributedString(string: "~/projects/tsuzura/" + String(repeating: "長", count: 30) + ".toml"))
    cell.layoutSubtreeIfNeeded()
    #expect(cell.folder.frame.width >= 60)
    #expect(cell.name.frame.maxX < cell.folder.frame.minX)
    #expect(cell.folder.stringValue == "~/projects/tsuzura")
    #expect(cell.name.lineBreakMode == .byTruncatingMiddle)
}

@Test @MainActor func editorHistoryRefreshesFolderOpacityWhenAppearanceChanges() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        pane.operations.editorHistory.record(try #require(pane.previewEntry?.path))
        window.appearance = NSAppearance(named: .aqua)
        try sendEditorKeys("r", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? NSTableView)
        let cell = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? FileCandidateView)
        // 高コントラストの外観を指定しても通常のAquaが返る環境がある。
        // ライトからダークへ切り替え、選択を動かさずに不透明度を再計算することを確認する。
        cell.folder.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
        list.cacheDisplay(in: list.bounds, to: bitmap)
        #expect(cell.folder.alphaValue == (cell.effectiveAppearance.hasHighContrast ? 1 : 0.82))
        #expect(cell.name.textColor == .white)
    }
}

@Test @MainActor func editorHistoryKeepsUnavailableFilesAndNeverLaunchesAnExternalApp() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys(":q\r", in: window)
        try Data([0, 255]).write(to: file)
        try sendEditorKeys("r\r", in: window)
        try await waitFor { try status(pane).contains("このファイルはエディターで開けません") }
        #expect(pane.fileEditor == nil)
        #expect(pane.operations.editorHistory.paths == [file.path])
    }
}

@Test @MainActor func editorHistoryReturnsToUnsavedEditorAcrossTabs() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let original = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { original.fileEditor != nil }
        let editor = try #require(original.fileEditor)
        try sendEditorKeys("ix\u{1b}:tabnew\r", in: window)
        let other = browser.activePane
        try #require(other !== original)
        try sendEditorKeys("r\r", in: window)
        try await waitFor { browser.activePane === original }
        #expect(original.fileEditor === editor && original.editorDirty)
        #expect(editor.model.text == "xtext")
        #expect(other.fileEditor == nil && other.inputMode == .navigation)
    }
}
