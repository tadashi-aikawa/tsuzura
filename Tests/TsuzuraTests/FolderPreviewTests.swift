import AppKit
import Quartz
import Testing
@testable import Tsuzura
import TsuzuraCore

@MainActor
private func folderTable(in preview: PreviewController) -> NSTableView? {
    preview.view.subviews.compactMap { $0 as? FileListScrollView }
        .first { !$0.isHidden }?.documentView as? NSTableView
}

@MainActor
private func names(in table: NSTableView) -> [String] {
    let column = table.tableColumns[1]
    return (0..<table.numberOfRows).compactMap { row in
        (table.delegate?.tableView?(table, viewFor: column, row: row) as? NSTextField)?.stringValue
    }
}

@MainActor
private func reloadAndSelectFirstFolder(in pane: PaneController) async throws {
    pane.reload()
    try await waitFor { !pane.isLoading }
    for _ in 0..<2 { _ = pane.handle(key: KeyStroke("g")) }
    try #require(pane.previewEntry?.isDirectory == true)
}

@Test @MainActor func folderPreviewUsesPaneOrderAndHiddenSettingThroughADirectoryLink() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let manager = FileManager.default
        let folder = root.appending(component: "target")
        let link = root.appending(component: "alias")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try manager.createDirectory(at: folder.appending(component: "Zed"), withIntermediateDirectories: false)
        try manager.createDirectory(at: folder.appending(component: "Sample.app"), withIntermediateDirectories: false)
        for name in ["file10", "file2", ".hidden"] {
            try Data().write(to: folder.appending(component: name))
        }
        try manager.createSymbolicLink(at: link, withDestinationURL: folder)
        try await reloadAndSelectFirstFolder(in: pane)
        #expect(pane.previewEntry?.name == "alias")
        let preview = browser.preview
        try await waitFor { folderTable(in: preview)?.numberOfRows == 5 }
        let table = try #require(folderTable(in: preview))
        #expect(table.rowHeight == pane.table.rowHeight)
        #expect(table.tableColumns.map(\.identifier.rawValue) == ["icon", "name"])
        #expect(names(in: table) == ["Zed", ".hidden", "file2", "file10", "Sample.app"])
        window.contentView?.layoutSubtreeIfNeeded()
        let icon = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSImageView)
        #expect(icon.image != nil)
        #expect(!window.makeFirstResponder(table))
        let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        _ = pane.handle(key: KeyStroke("l", modifiers: .command))
        try #require(window.firstResponder is NSTextView)
        let location = table.convert(NSPoint(x: 40, y: 10), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                                                   timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 1, clickCount: 1, pressure: 1))
        let target = preview.view.hitTest(preview.view.superview?.convert(location, from: nil) ?? location)
        try #require(target === table)
        target?.mouseDown(with: click)
        #expect(window.firstResponder === pane.table && table.selectedRow == -1)

        try await waitFor { !path.isEditable && !pane.isLoading }
        _ = pane.handle(key: KeyStroke("."))
        try await waitFor { folderTable(in: preview)?.numberOfRows == 4 }
        let shown = names(in: table)
        _ = pane.handle(key: KeyStroke("l"))
        try await waitFor { !pane.isLoading && pane.directoryPath == link.path }
        #expect(shown == names(in: pane.table))
    }
}

@Test @MainActor func folderPreviewShowsTheFirst200RowsAndTheRemainingCount() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let folder = URL(filePath: pane.directoryPath).appending(component: "many")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for index in (0..<407).reversed() {
            try Data().write(to: folder.appending(component: "item\(index)"))
        }
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor { folderTable(in: browser.preview)?.numberOfRows == 201 }
        let table = try #require(folderTable(in: browser.preview))
        let shown = names(in: table)
        #expect(shown == (0..<200).map { "item\($0)" } + ["ほか 207 件"])
        _ = pane.handle(key: KeyStroke("l"))
        try await waitFor { !pane.isLoading && pane.directoryPath == folder.path }
        #expect(Array(shown.dropLast()) == Array(names(in: pane.table).prefix(200)))
    }
}

@Test @MainActor func folderPreviewShowsEmptyAndUnreadableFolders() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let empty = root.appending(component: "empty")
        let unreadable = root.appending(component: "unreadable")
        let manager = FileManager.default
        for folder in [empty, unreadable] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
        try await reloadAndSelectFirstFolder(in: pane)
        let preview = browser.preview
        try await waitFor { folderTable(in: preview)?.numberOfRows == 1 }
        let table = try #require(folderTable(in: preview))
        #expect(names(in: table) == ["空のフォルダ"])
        _ = pane.handle(key: KeyStroke("j"))
        #expect(folderTable(in: preview) == nil)
        try await waitFor { folderTable(in: preview)?.numberOfRows == 1 }
        let error = try #require(names(in: table).first)
        #expect(error.hasPrefix("フォルダを読めません。") && error != "フォルダを読めません。")
        #expect(!error.contains("\n"))
    }
}

@MainActor
private final class FolderReadFixture {
    private var release: CheckedContinuation<Void, Never>?
    private var waiting = true
    var dropsModificationDate = false
    private(set) var starts: [String] = []
    private(set) var cancelled: [String] = []
    private(set) var results: [Bool] = []

    func read(_ files: any FileSystem, directory: URL, showsHiddenFiles: Bool,
              previousModificationDate: Date?) async -> FolderPreviewRead? {
        let result = await FolderPreviewRead.load(files, directory: directory, showsHiddenFiles: showsHiddenFiles,
                                                  previousModificationDate: previousModificationDate)
        let name = directory.lastPathComponent
        starts.append(name)
        if waiting { await withCheckedContinuation { release = $0 } }
        if Task.isCancelled { cancelled.append(name) }
        if case .unchanged? = result { results.append(false) }
        if case .loaded(let listing, _)? = result {
            results.append(true)
            if dropsModificationDate { return .loaded(listing, modificationDate: nil) }
        }
        return result
    }

    func finishWaiting() {
        waiting = false
        release?.resume()
        release = nil
    }
}

@Test @MainActor func folderPreviewCancelsOldReadsAndKeepsOnlyTheLatestRequest() async throws {
    let reader = FolderReadFixture()
    defer { reader.finishWaiting() }
    let preview = PreviewController(readFolder: reader.read, makeQuickLook: { nil })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        for name in ["a-first", "b-middle", "c-last"] {
            let folder = root.appending(component: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(component: name + ".txt"))
        }
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor { reader.starts == ["a-first"] }
        for _ in 0..<2 { _ = pane.handle(key: KeyStroke("j")) }
        try await Task.sleep(for: .milliseconds(180))
        #expect(reader.starts == ["a-first"] && folderTable(in: preview) == nil)
        reader.finishWaiting()
        try await waitFor { folderTable(in: preview)?.numberOfRows == 1 }
        let table = try #require(folderTable(in: preview))
        #expect(reader.starts == ["a-first", "c-last"] && reader.cancelled == ["a-first"])
        #expect(names(in: table) == ["c-last.txt"])
    }
}

private final class FolderTestQuickLook: QLPreviewView {
    private var item: (any QLPreviewItem)?
    override var previewItem: (any QLPreviewItem)? {
        get { item }
        set { item = newValue }
    }
}

@Test @MainActor func folderPreviewReturnsToQuickLookForAPackage() async throws {
    let preview = PreviewController { FolderTestQuickLook(frame: .zero, style: .compact) }
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "folder")
        let app = root.appending(component: "00.app")
        for item in [folder, app] {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false)
        }
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor { folderTable(in: preview) != nil }
        _ = pane.handle(key: KeyStroke("j"))
        #expect(folderTable(in: preview) == nil)
        #expect(pane.previewEntry?.isDirectory == false && pane.previewEntry?.name == app.lastPathComponent)
        try await waitFor {
            preview.view.subviews.compactMap { $0 as? FolderTestQuickLook }.first?.previewItem?.previewItemURL?.path == app.path
        }
    }
}

@Test @MainActor func folderPreviewRefreshesAfterActivationAndWhenAPeerChangesItsContents() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let folder = URL(filePath: pane.directoryPath).appending(component: "folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await reloadAndSelectFirstFolder(in: pane)
        let preview = browser.preview
        try await waitFor { folderTable(in: preview)?.numberOfRows == 1 }
        let table = try #require(folderTable(in: preview))
        try Data().write(to: folder.appending(component: "new.txt"))
        pane.applicationDidBecomeActive()
        #expect(names(in: table) == ["空のフォルダ"])
        try await waitFor { names(in: table) == ["new.txt"] }

        let peer = pane.splitCopy()
        try Data().write(to: folder.appending(component: "second.txt"))
        pane.operations.reloadPeers(of: peer, in: [folder])
        try await waitFor { table.numberOfRows == 2 }
        #expect(names(in: table) == ["new.txt", "second.txt"])
    }
}

@Test(arguments: [false, true]) @MainActor
func folderPreviewReusesUnchangedListingsAndReloadsWhenHiddenSettingChanges(missingDate: Bool) async throws {
    let reader = FolderReadFixture()
    reader.finishWaiting()
    reader.dropsModificationDate = missingDate
    let preview = PreviewController(readFolder: reader.read, makeQuickLook: { nil })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "target")
        let link = root.appending(component: "alias")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: link, withDestinationURL: folder)
        try Data().write(to: folder.appending(component: ".hidden"))
        try Data().write(to: folder.appending(component: "visible"))
        try await reloadAndSelectFirstFolder(in: pane)
        try #require(pane.previewEntry?.name == "alias")
        try await waitFor { folderTable(in: preview)?.numberOfRows == 2 }

        pane.applicationDidBecomeActive()
        try await waitFor { reader.results.count == 2 }
        #expect(reader.results == [true, missingDate])

        try Data().write(to: folder.appending(component: "new"))
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 60)], ofItemAtPath: folder.path)
        pane.applicationDidBecomeActive()
        try await waitFor { folderTable(in: preview)?.numberOfRows == 3 }
        #expect(reader.results == [true, missingDate, true])

        _ = pane.handle(key: KeyStroke("."))
        try await waitFor { folderTable(in: preview)?.numberOfRows == 2 }
        let table = try #require(folderTable(in: preview))
        #expect(names(in: table) == ["new", "visible"])
        #expect(reader.results == [true, missingDate, true, true])
    }
}
