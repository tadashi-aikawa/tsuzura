import AppKit
import ImageIO
import Quartz
import Testing
import UniformTypeIdentifiers
import WebKit
@testable import Tsuzura
import TsuzuraCore

@MainActor
private func folderTable(in preview: PreviewController) -> NSTableView? {
    preview.view.subviews.compactMap { $0 as? FileListScrollView }
        .first { !$0.isHidden }?.documentView as? NSTableView
}

@MainActor
private func names(in table: NSTableView) -> [String] {
    guard let column = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else {
        Issue.record("名前の列が見つかりません")
        return []
    }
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

@Test(arguments: ["i", "z"]) @MainActor
func folderPickerPreviewsTheSelectedFolderAndReturnsAfterFocusLeaves(key: String) async throws {
    let visits = VisitedFolderStore()
    let reader = DelayedTextRead()
    defer { reader.release?.resume() }
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read, makeQuickLook: { nil })
    let records = "# branch.head fixture\0? Project Alpha/alpha.txt\0! Target/bravo.txt\0"
    let marks = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
    let loader = GitStatusLoader(read: { _ in marks })
    try await withBrowser(preview: preview, visitedFolders: visits, gitStatusLoader: loader) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let fixtures = [("Current", "cursor.txt"), ("Project Alpha", "alpha.txt"), ("Target", "bravo.txt")]
        for (folder, name) in fixtures {
            let url = root.appending(component: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try Data().write(to: url.appending(component: name))
        }
        try FileManager.default.createSymbolicLink(at: root.appending(component: "Project Bravo"),
                                                   withDestinationURL: root.appending(component: "Target"))
        visits.record(root.appending(component: "Project Bravo").path)
        let alpha = root.appending(component: "Project Alpha").path
        visits.record(alpha)
        visits.record(alpha)
        let slow = root.appending(component: "slow.ts")
        try Data("// slow".utf8).write(to: slow)
        pane.open(path: slow.path)
        try await waitFor { reader.release != nil }

        try await reloadAndSelectFirstFolder(in: pane)
        @MainActor func hasPreview(_ name: String, mark: String = "") -> Bool {
            guard let table = folderTable(in: preview) else { return false }
            return names(in: table) == [name] && previewMark(in: table, row: 0)?.stringValue == mark
        }
        try await waitFor { hasPreview("cursor.txt") }

        _ = pane.handle(key: KeyStroke(key))
        let input = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        input.insertText("Project", replacementRange: input.selectedRange())
        try await waitFor { list.numberOfCandidates == 2 }
        if key == "i" {
            #expect(list.selectedRow == nil)
            #expect(hasPreview("cursor.txt"))
            input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        }
        try await waitFor { hasPreview("alpha.txt", mark: "?") }
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try await waitFor { hasPreview("bravo.txt", mark: "I") }

        #expect(window.makeFirstResponder(pane.table))
        try await waitFor { pane.inputMode == .navigation && !pane.isLoading && hasPreview("cursor.txt") }
    }
}

@Test @MainActor func descendantPickerReplacesAPreviewWaitingForThePaneGitStatus() async throws {
    let status = try #require(GitFolderStatus(Data("# branch.head fixture\0? only.txt\0".utf8), relativeDirectory: ""))
    var waitsForPane = false
    var paneRead: CheckedContinuation<GitFolderStatus?, Never>?
    defer { paneRead?.resume(returning: nil) }
    let loader = GitStatusLoader(read: { _ in
        guard waitsForPane else { return nil }
        return await withCheckedContinuation { paneRead = $0 }
    }, readPreview: { directory in
        directory.lastPathComponent == "lookup-folder" ? status : nil
    })
    try await withBrowser(gitStatusLoader: loader) { browser, window in
        let pane = browser.activePane
        await pane.gitStatusTask?.value
        let root = URL(filePath: pane.directoryPath)
        let current = root.appending(component: "Current")
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        try Data().write(to: current.appending(component: "cursor.txt"))
        let folder = root.appending(path: "Parent/lookup-folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(component: "only.txt"))
        waitsForPane = true
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor { paneRead != nil && pane.hasGitStatusWaiters }

        try #require(pane.handle(key: KeyStroke("f")))
        let input = try #require(window.firstResponder as? NSTextView)
        input.insertText("lookup-folder", replacementRange: input.selectedRange())
        try await waitFor {
            guard let table = folderTable(in: browser.preview), names(in: table) == ["only.txt"] else { return false }
            return previewMark(in: table, row: 0)?.stringValue == "?"
        }
        #expect(pane.gitStatusTask != nil && !pane.hasGitStatusWaiters)
        #expect(window.firstResponder === input)
    }
}

@Test @MainActor func pathPickerReturnsToTheListCursorAfterTabCompletion() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let current = root.appending(component: "Current", directoryHint: .isDirectory)
        let project = root.appending(component: "Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        try Data().write(to: current.appending(component: "cursor.txt"))
        try FileManager.default.createDirectory(at: project.appending(component: "Child"), withIntermediateDirectories: true)
        try await reloadAndSelectFirstFolder(in: pane)
        let preview = browser.preview
        try await waitFor { folderTable(in: preview).map(names(in:)) == ["cursor.txt"] }

        _ = pane.handle(key: KeyStroke("i"))
        let input = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        input.insertText("Pro", replacementRange: input.selectedRange())
        try await waitFor { list.numberOfCandidates == 1 }
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try await waitFor { folderTable(in: preview).map(names(in:)) == ["Child"] }
        input.doCommand(by: #selector(NSResponder.insertTab(_:)))
        try await waitFor {
            list.numberOfCandidates == 1 && list.selectedRow == nil && folderTable(in: preview).map(names(in:)) == ["cursor.txt"]
        }
        #expect(input.string == "Project/" && window.firstResponder === input)
    }
}

@MainActor
private func previewMark(in table: NSTableView, row: Int) -> GitStatusField? {
    let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier(GitStatusField.columnID))
    return table.view(atColumn: column, row: row, makeIfNecessary: true) as? GitStatusField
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
        #expect(table.tableColumns.map(\.identifier.rawValue) == [GitStatusField.columnID, "icon", "name"])
        #expect(table.tableColumns.first?.width == GitStatusField.columnWidth)
        #expect(previewMark(in: table, row: 0)?.stringValue == "")
        #expect(names(in: table) == ["Zed", ".hidden", "file2", "file10", "Sample.app"])
        window.contentView?.layoutSubtreeIfNeeded()
        let icon = try #require(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSImageView)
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

@Test @MainActor func folderPreviewReusesPaneGitMarksAndRefreshesAnUnchangedListing() async throws {
    var requests: [URL] = []
    func snapshot(_ records: String) throws -> GitFolderStatus {
        try #require(GitFolderStatus(Data(("# branch.head fixture\0" + records).utf8), relativeDirectory: ""))
    }
    var result = try snapshot("1 .M N... 100644 100644 100644 aa bb folder/sub/file.txt\0"
        + "1 A. N... 100644 100644 100644 aa bb folder/added.txt\0"
        + "u UU N... 100644 100644 100644 100644 aa bb cc folder/conflict.txt\0"
        + "! folder/ignored.txt\0? folder/new.txt\0"
        + "1 .M N... 100644 100644 100644 aa bb folder/updated.txt\0")
    let statusLoader = GitStatusLoader { directory in requests.append(directory); return result }
    try await withBrowser(gitStatusLoader: statusLoader) { browser, window in
        let pane = browser.activePane
        await pane.gitStatusTask?.value
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "folder")
        try FileManager.default.createDirectory(at: folder.appending(component: "sub"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(component: "folder-link"), withDestinationURL: folder)
        for name in ["added.txt", "conflict.txt", "ignored.txt", "new.txt", "updated.txt"] {
            try Data().write(to: folder.appending(component: name))
        }
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor {
            guard let table = folderTable(in: browser.preview), table.numberOfRows == 6 else { return false }
            return previewMark(in: table, row: 5)?.stringValue == "M"
        }
        let table = try #require(folderTable(in: browser.preview))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(names(in: table) == ["sub", "added.txt", "conflict.txt", "ignored.txt", "new.txt", "updated.txt"])
        #expect((0..<6).map { previewMark(in: table, row: $0)?.stringValue } == ["•", "A", "U", "I", "?", "M"])
        #expect(previewMark(in: table, row: 3)?.textColor == PaneStyle.gitIgnoredMark)
        let name = try #require(table.view(atColumn: 2, row: 3, makeIfNecessary: true) as? FileNameField)
        #expect(name.textColor == PaneStyle.gitIgnored)
        #expect(requests.count == 2 && requests.allSatisfy { $0.path == root.path })

        result = try snapshot("? folder/updated.txt\0")
        pane.reload()
        try await waitFor { previewMark(in: table, row: 5)?.stringValue == "?" }
        #expect(previewMark(in: table, row: 3)?.stringValue == "")
        #expect(name.textColor == .labelColor)
        #expect(requests.count == 3 && requests.allSatisfy { $0.path == root.path })

        #expect(pane.handle(key: KeyStroke("j")))
        try #require(pane.previewEntry?.name == "folder-link")
        try await waitFor {
            guard let preview = folderTable(in: browser.preview), preview.numberOfRows == 6 else { return false }
            return previewMark(in: preview, row: 5)?.stringValue == "?"
        }
        #expect(requests.count == 3 && requests.allSatisfy { $0.path == root.path })
    }
}

@MainActor
private final class PreviewGitReadFixture {
    private var pending: [String: CheckedContinuation<GitFolderStatus?, Never>] = [:]
    private(set) var starts: [String] = []
    private(set) var cancelled: [String] = []

    func read(_ directory: URL) async -> GitFolderStatus? {
        let name = directory.lastPathComponent
        guard name.hasPrefix("preview-") else { return nil }
        starts.append(name)
        let status = await withCheckedContinuation { pending[name] = $0 }
        if Task.isCancelled { cancelled.append(name) }
        return status
    }

    func finish(_ name: String, status: GitFolderStatus? = nil) {
        pending.removeValue(forKey: name)?.resume(returning: status)
    }

    func finishRemaining() { for name in pending.keys { finish(name) } }
}

@Test @MainActor func folderPreviewShowsItemsBeforeGitAndWaitsForCancellationBeforeStartingTheLatestGitRead() async throws {
    let reader = PreviewGitReadFixture()
    defer { reader.finishRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: reader.read)) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        for index in 0..<7 {
            let folder = root.appending(component: "preview-\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(component: "file-\(index).txt"))
        }
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor { reader.starts == ["preview-0"] }
        let table = try #require(folderTable(in: browser.preview))
        #expect(names(in: table) == ["file-0.txt"])
        #expect(previewMark(in: table, row: 0)?.stringValue == "")

        for index in 1..<7 {
            #expect(pane.handle(key: KeyStroke("j")))
            try await waitFor { folderTable(in: browser.preview) != nil && names(in: table) == ["file-\(index).txt"] }
            #expect(reader.starts == ["preview-0"])
        }
        let stale = GitFolderStatus(Data("# branch.head fixture\0? file-6.txt\0".utf8), relativeDirectory: "")
        reader.finish("preview-0", status: stale)
        try await waitFor { reader.starts == ["preview-0", "preview-6"] }
        #expect(reader.cancelled == ["preview-0"])
        #expect(previewMark(in: table, row: 0)?.stringValue == "")

        let current = GitFolderStatus(Data("# branch.head fixture\0! file-6.txt\0".utf8), relativeDirectory: "")
        reader.finish("preview-6", status: current)
        try await waitFor { previewMark(in: table, row: 0)?.stringValue == "I" }
        #expect(names(in: table) == ["file-6.txt"])
    }
}

@Test(arguments: [false, true]) @MainActor
func folderPreviewCancelsGitWhenHiddenOrWhenAnEditorOpens(opensEditor: Bool) async throws {
    let reader = PreviewGitReadFixture()
    defer { reader.finishRemaining() }
    try await withBrowser(fixtureExtension: "txt", gitStatusLoader: GitStatusLoader(read: reader.read)) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let folder = root.appending(component: "preview-0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(component: "file.txt"))
        try await reloadAndSelectFirstFolder(in: pane)
        try await waitFor { reader.starts == ["preview-0"] }

        if opensEditor {
            pane.open(path: root.appending(component: "0.txt").path, edit: true)
            try await waitFor { pane.fileEditor != nil }
        } else {
            try send("P", code: 35, modifiers: .shift, to: window)
        }
        #expect(folderTable(in: browser.preview) == nil)
        reader.finish("preview-0")
        try await waitFor { reader.cancelled == ["preview-0"] }
        #expect(reader.starts == ["preview-0"])
    }
}

@Test @MainActor func folderPreviewRevisitsUseTheCacheUntilReloadActivationOrFileOperation() async throws {
    var reads: [String] = []
    let status = try #require(GitFolderStatus(Data("# branch.head fixture\0? file.txt\0".utf8), relativeDirectory: ""))
    let loader = GitStatusLoader(read: { _ in nil }, readPreview: { directory in
        reads.append(directory.lastPathComponent)
        return status
    })
    try await withBrowser(gitStatusLoader: loader) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        for index in 0..<2 {
            let folder = root.appending(component: "preview-\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: folder.appending(component: "file.txt"))
        }
        try await reloadAndSelectFirstFolder(in: pane)
        @MainActor func select(_ row: Int) async throws {
            pane.jump(to: row)
            try await waitFor {
                guard let table = folderTable(in: browser.preview) else { return false }
                return previewMark(in: table, row: 0)?.stringValue == "?"
            }
        }
        try await select(0)
        try await select(1)
        try await select(0)
        #expect(reads == ["preview-0", "preview-1"])

        pane.reload()
        try await waitFor { reads.count == 3 && !pane.isLoading }
        pane.applicationDidBecomeActive()
        try await waitFor { reads.count == 4 && !pane.isLoading }
        pane.reloadAfterOperation(focus: nil, removed: [])
        try await waitFor { reads.count == 5 }
        #expect(Array(reads.suffix(3)) == Array(repeating: "preview-0", count: 3))
    }
}

@Test @MainActor func folderPreviewCacheEvictsTheLeastRecentlyUsedPathIncludingEmptyResults() async {
    var reads: [Int] = []
    let loader = GitStatusLoader(read: { _ in nil }, readPreview: { directory in
        if let index = Int(directory.lastPathComponent) { reads.append(index) }
        return nil
    })
    @MainActor func load(_ index: Int) async {
        _ = await loader.loadPreview(in: URL(filePath: "/preview-cache/\(index)"))
    }
    for index in 0..<32 { await load(index) }
    await load(0)
    await load(32)
    await load(0)
    await load(1)
    #expect(reads == Array(0...32) + [1])
}

@Test(arguments: [false, true]) @MainActor
func folderPreviewKeepsGitCacheWhenEnteringARepositoryAndReturning(usesHistory: Bool) async throws {
    let status = try #require(GitFolderStatus(Data("# branch.head fixture\0? file.txt\0".utf8), relativeDirectory: ""))
    var previewReads: [URL] = []
    let loader = GitStatusLoader(read: { $0.lastPathComponent == "repo" ? status : nil }, readPreview: { directory in
        previewReads.append(directory)
        return status
    })
    try await withBrowser(gitStatusLoader: loader) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let repo = root.appending(component: "repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
        try Data().write(to: repo.appending(component: "file.txt"))
        try await reloadAndSelectFirstFolder(in: pane)
        @MainActor func showsRepoMark() -> Bool {
            guard pane.directoryPath == root.path, !pane.isLoading, pane.previewEntry?.url.path == repo.path,
                  let table = folderTable(in: browser.preview), names(in: table) == ["file.txt"] else { return false }
            return previewMark(in: table, row: 0)?.stringValue == "?"
        }
        try await waitFor { showsRepoMark() }
        try #require(pane.handle(key: KeyStroke("l")))
        try await waitFor { pane.directoryPath == repo.path && !pane.isLoading }
        await pane.gitStatusTask?.value
        try #require(pane.handle(key: usesHistory ? KeyStroke("o", modifiers: .control) : KeyStroke("h")))
        try await waitFor { showsRepoMark() }
        #expect(previewReads.map(\.path) == [repo.path])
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
    private(set) var itemAssignments: [URL?] = []
    private(set) var refreshCount = 0

    override var previewItem: (any QLPreviewItem)? {
        get { item }
        set {
            item = newValue
            itemAssignments.append(newValue?.previewItemURL)
        }
    }

    override func refreshPreviewItem() { refreshCount += 1 }
}

@MainActor
private final class DelayedTextRead {
    var release: CheckedContinuation<Void, Never>?
    var starts: [String] = []

    func read(_ fs: any FileSystem, _ url: URL) async -> FileTextPreview? {
        starts.append(url.lastPathComponent)
        let result = await FileIO.run { try? fs.readTextPreview(url) }
        if ["slow.ts", "slow.md"].contains(url.lastPathComponent) {
            await withCheckedContinuation { release = $0 }
        }
        return result
    }
}

@Test @MainActor func hiddenPreviewSkipsCandidateReads() async throws {
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    let reader = DelayedTextRead()
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read, makeQuickLook: { nil })
    try await withBrowser(preview: preview, fixtureExtension: "txt", defaults: defaults) { browser, _ in
        let pane = browser.activePane
        _ = pane.handle(key: KeyStroke("f"))
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { list.selectedRow == 0 }
        #expect(!preview.isUpdating && reader.starts.isEmpty)
    }
}

@Test @MainActor func descendantPickerReadsOnlyTheLastCandidateWaitingForThePreview() async throws {
    let reader = DelayedTextRead()
    defer { reader.release?.resume() }
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read,
                                    makeQuickLook: { FolderTestQuickLook(frame: .zero, style: .compact) })
    try await withBrowser(preview: preview) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        for name in ["slow.ts", "t-middle.ts", "u-last.ts"] {
            try Data("// \(name)".utf8).write(to: root.appending(component: name))
        }
        let cursor = try #require(pane.previewEntry)
        let quick = try await requireQuickLook(in: preview, for: cursor.url)
        _ = pane.handle(key: KeyStroke("f"))
        let input = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        try await waitFor { list.numberOfCandidates > 1 && list.selectedRow == 0 }
        let previousQuickLookURL = quick.previewItem?.previewItemURL
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(!quick.isHidden && quick.previewItem?.previewItemURL == previousQuickLookURL)

        input.insertText(".ts", replacementRange: input.selectedRange())
        try await waitFor { list.selectedCandidate?.displayPath == "slow.ts" }
        #expect(quick.isHidden)
        try await waitFor { reader.release != nil }
        #expect(reader.starts == ["slow.ts"])
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(list.selectedCandidate?.displayPath == "u-last.ts")
        await preview.pending?.value
        #expect(reader.starts == ["slow.ts"])

        reader.release?.resume()
        reader.release = nil
        #expect(try await previewSource(preview) == "// u-last.ts")
        #expect(reader.starts == ["slow.ts", "u-last.ts"])
    }
}

@MainActor private func visibleWeb(in preview: PreviewController) -> WebPreview? {
    guard let web = preview.webPreview, !web.isHidden else { return nil }
    return web
}

@MainActor func previewSource(_ preview: PreviewController) async throws -> String? {
    while let task = preview.pending ?? preview.textRead { await task.value }
    guard let web = visibleWeb(in: preview) else { return nil }
    return try await web.evaluateJavaScript("document.querySelector('pre.source')?.textContent ?? null") as? String
}

@MainActor private func finishTextPreview(_ browser: BrowserWindowController, grepOffset: Int? = nil) async throws {
    let pane = browser.activePane
    browser.preview.update(try #require(pane.previewEntry), immediately: true,
                           folderSource: pane.previewFolderSource, grepOffset: grepOffset)
    // WebKitがページ読み込みとJavaScriptの完了を通知してから読み込みタスクが終了する。
    while let read = browser.preview.textRead { await read.value }
}

@MainActor private final class WebMouseWindow: BrowserWindow {
    var delivered: [NSEvent.EventType] = []
    override func sendAppKitEvent(_ event: NSEvent) { delivered.append(event.type) }
}

@Test @MainActor func markdownPreviewRendersLocalContentAndKeepsListKeys() async throws {
    let mouseWindow = WebMouseWindow()
    try await withBrowser(window: mouseWindow) { browser, window in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let file = root.appending(component: "0-preview.md")
        let icon = root.appending(component: "図 1.svg")
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="2" height="3"></svg>"#.write(to: icon, atomically: true, encoding: .utf8)
        let body = """
        ---
        title: Example
        ---
        # 見出し
        - 親
          1. 子
        - [x] 完了

        | A | B |
        |---|---|
        | 1 | 2 |

        > **強調**と~~取り消し~~

        `inline` [リンク](https://example.invalid/)

        ~~~swift
        let x = "<tag>"
        ~~~

        ---

        ![相対](<図 1.svg>) ![絶対](<\(icon.path)>) ![外部](https://example.invalid/no.svg)
        <script>window.fromMarkdown = true</script>
        """
        try body.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        try await finishTextPreview(browser)
        let web = try #require(browser.preview.webPreview)
        try #require(!web.isHidden)
        let markup = try await web.callAsyncJavaScript("""
            await Promise.all(Array.from(document.images, image => image.decode()));
            const has = selector => !!document.querySelector(selector);
            return document.body.firstElementChild.className === 'front-matter'
                && document.querySelector('h1').textContent === '見出し'
                && ['ul ol li', 'li.task input:checked', 'table td', 'blockquote strong', 's', 'pre code',
                    'p > code', 'hr', 'a[role=link]:not([aria-disabled])'].every(has)
                && !has('a[href], script') && document.body.textContent.includes('<script>window.fromMarkdown = true</script>')
                && window.fromMarkdown === undefined
                && document.images.length === 2 && Array.from(document.images).every(i => i.naturalWidth === 2);
            """, in: nil, contentWorld: .defaultClient)
        #expect(markup as? Bool == true)
        #expect(!web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(web.registeredDraggedTypes.isEmpty)
        web.effectiveAppearance.performAsCurrentDrawingAppearance {
            #expect(web.underPageBackgroundColor.usingColorSpace(.sRGB) == PaneStyle.preview.usingColorSpace(.sRGB))
        }
        #expect(!web.acceptsFirstResponder && !window.makeFirstResponder(web))

        _ = pane.handle(key: KeyStroke("l", modifiers: .command))
        try #require(window.firstResponder is NSTextView)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = web.convert(NSPoint(x: 8, y: 8), to: nil)
        @MainActor func mouse(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        mouseWindow.delivered = []
        let responder = window.firstResponder
        try mouse(.rightMouseDown)
        try mouse(.rightMouseUp)
        #expect(mouseWindow.delivered.isEmpty && window.firstResponder === responder)
        try mouse(.leftMouseDown, modifiers: .control)
        #expect(mouseWindow.delivered.isEmpty && window.firstResponder === responder && pane.isChoosingLocation)
        try mouse(.leftMouseDown)
        try mouse(.leftMouseDragged)
        try mouse(.leftMouseUp)
        #expect(mouseWindow.delivered == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        #expect(window.firstResponder === pane.table)
        try await waitFor { pane.inputMode == .navigation && !pane.isLoading }
        let row = pane.table.selectedRow
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "j",
                                                 charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38))
        window.sendEvent(down)
        #expect(pane.table.selectedRow == row + 1)
    }
}

@Test @MainActor func markdownPreviewDiscardsOldReadsAndReusesThePageForChangedFiles() async throws {
    let reader = DelayedTextRead()
    defer { reader.release?.resume() }
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read, makeQuickLook: { nil })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let latest = root.appending(component: "latest.markdown")
        let link = root.appending(component: "alias")
        let paragraphs = String(repeating: "\n\n本文", count: 150)
        try Data(("# Latest" + paragraphs).utf8).write(to: latest)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: latest)
        pane.open(path: latest.path)
        try await waitFor { pane.previewEntry?.url == latest }
        try await finishTextPreview(browser)
        let web = try #require(preview.webPreview)
        try #require(!web.isHidden)
        _ = try await web.evaluateJavaScript("window.pageMarker = 1")

        let slow = root.appending(component: "slow.md")
        try Data("# Old".utf8).write(to: slow)
        pane.open(path: slow.path)
        try await waitFor { reader.release != nil }
        pane.open(path: link.path)
        try await waitFor { pane.previewEntry?.url == link }
        #expect(web.isHidden)
        reader.release?.resume()
        reader.release = nil
        try await finishTextPreview(browser)
        #expect(preview.webPreview === web && !web.isHidden)
        #expect(try await web.evaluateJavaScript("document.querySelector('h1').textContent") as? String == "Latest")
        let scroll = try await web.evaluateJavaScript("window.scrollTo(0, 120); window.scrollY") as? Int
        #expect(scroll == 120)
        try Data(("# Replaced" + paragraphs).utf8).write(to: latest, options: .atomic)
        pane.reload()
        try await waitFor { !pane.isLoading }
        try await finishTextPreview(browser)
        #expect(try await web.evaluateJavaScript("document.querySelector('h1').textContent") as? String == "Replaced")
        #expect(try await web.evaluateJavaScript("window.pageMarker") as? Int == 1)
        #expect(try await web.evaluateJavaScript("window.scrollY") as? Int == scroll)
        // 別の項目を描画する前に選び直した場合も、読み直しとは区別する。
        preview.update(nil)
        try await finishTextPreview(browser)
        #expect(try await web.evaluateJavaScript("window.scrollY") as? Int == 0)
        pane.open(path: latest.path)
        try await waitFor { pane.previewEntry?.url == latest }
        try await finishTextPreview(browser, grepOffset: 2)
        #expect(visibleWeb(in: preview) === web)
        #expect(try await previewSource(preview)?.hasPrefix("# Replaced") == true)
        #expect(try await web.evaluateJavaScript("document.querySelector('.match')?.textContent") as? String == "# Replaced")
    }
}

@Test @MainActor func markdownPreviewShowsTruncationAndRecoversAfterWebContentStops() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "rules.md")
        let prefix = "---\n\nA paragraph.\n\n---\n\n"
        try Data((prefix + String(repeating: " ", count: FileTextPreview.markdownByteLimit)).utf8).write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        try await finishTextPreview(browser)
        let preview = browser.preview
        let web = try #require(visibleWeb(in: preview))
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let size = try #require(grid.cell(atColumnIndex: 1, rowIndex: 1).contentView as? NSTextField)
        #expect(size.stringValue.hasSuffix("（先頭1 MiBを表示）"))
        #expect(try await web.evaluateJavaScript("document.querySelectorAll('hr').length") as? Int == 2)
        web.webViewWebContentProcessDidTerminate(web)
        while let task = preview.textRead { await task.value }
        let recovered = try #require(visibleWeb(in: preview))
        #expect(recovered !== web)
        #expect(try await recovered.evaluateJavaScript("document.querySelector('p').textContent") as? String == "A paragraph.")
    }
}

@Test @MainActor func stalledWebRenderFallsBackAndReleasesTheNextRead() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane, preview = browser.preview
        try await finishTextPreview(browser)
        let stalled = try #require(visibleWeb(in: preview))
        let root = URL(filePath: pane.directoryPath)
        _ = try await stalled.callAsyncJavaScript("renderSource = () => { throw Error('fixture') }",
                                                  in: nil, contentWorld: .defaultClient)
        let bad = root.appending(component: "3.txt")
        pane.open(path: bad.path)
        try await waitFor { pane.previewEntry?.url == bad }
        try await finishTextPreview(browser)
        #expect(preview.webPreview === stalled && stalled.isHidden)
        stalled.responseTimeout = .milliseconds(40)
        _ = try await stalled.callAsyncJavaScript("""
            globalThis.stalled = new Promise(() => {});
            renderSource = () => globalThis.stalled;
            """, in: nil, contentWorld: .defaultClient)
        let next = root.appending(component: "1.txt")
        pane.open(path: next.path)
        try await waitFor { pane.previewEntry?.url == next }
        try await finishTextPreview(browser)
        #expect(preview.webPreview == nil)
        let fallback = try #require(preview.view.subviews.compactMap { $0 as? NSScrollView }.first { !$0.isHidden })
        #expect((fallback.documentView as? NSTextView)?.string == "text")
        let last = root.appending(component: "2.txt")
        pane.open(path: last.path)
        try await waitFor { pane.previewEntry?.url == last }
        #expect(try await previewSource(preview) == "text")
        #expect(visibleWeb(in: preview) !== stalled)
    }
}

private final class RejectedImageTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    let finish: (URLError.Code?) -> Void
    init(_ url: URL, finish: @escaping (URLError.Code?) -> Void) {
        request = URLRequest(url: url)
        self.finish = finish
    }
    func didReceive(_ response: URLResponse) { Issue.record("画像以外にレスポンスを返しました") }
    func didReceive(_ data: Data) { Issue.record("画像以外の本文を返しました") }
    func didFinish() { finish(nil) }
    func didFailWithError(_ error: Error) { finish((error as? URLError)?.code) }
}

@Test @MainActor func markdownImageHandlerRejectsOtherExtensionsAndNamedPipes() async throws {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let fifo = root.appending(component: "pipe.png")
    try #require(mkfifo(fifo.path, 0o600) == 0)
    let web = WebPreview()
    let handler = try #require(web.configuration.urlSchemeHandler(forURLScheme: "tsuzura-image"))
    for (file, expected) in [(root.appending(component: "body.txt"), URLError.Code.unsupportedURL), (fifo, .fileDoesNotExist)] {
        var url = URLComponents()
        url.scheme = "tsuzura-image"
        url.host = "local"
        url.path = file.path
        let imageURL = try #require(url.url)
        let error: URLError.Code? = await withCheckedContinuation { continuation in
            handler.webView(web, start: RejectedImageTask(imageURL) { continuation.resume(returning: $0) })
        }
        #expect(error == expected)
    }
}

private enum PreviewFixtureTypes: CaseIterable {
    case dynamic
    case declared
    case misidentified

    private static let unknown = UTType(filenameExtension: "tsuzura-preview-fixture-70e28973")!
    private static let transportStream = UTType("public.mpeg-2-transport-stream")!

    func resolve(_ entry: FileEntry) -> UTType? {
        resolve(entry.url, systemType: entry.contentType)
    }

    private func resolve(_ url: URL, systemType: UTType?) -> UTType? {
        guard systemType != .symbolicLink else { return .symbolicLink }
        switch url.lastPathComponent {
        case "video.ts": return Self.transportStream
        case "Dockerfile", ".gitignore", ".env.local", "settings.unknown-extension", "settings": return Self.unknown
        default: break
        }
        switch url.pathExtension {
        case "ts", "vue", "toml":
            switch self {
            case .dynamic: return Self.unknown
            case .declared: return url.pathExtension == "toml" ? .plainText : .sourceCode
            case .misidentified: return url.pathExtension == "ts" ? Self.transportStream : .zip
            }
        case "md": return .text
        case "plist": return .propertyList
        case "pem": return .x509Certificate
        case "png": return .png
        case "pdf": return .pdf
        case "rtf": return .rtf
        case "html": return .html
        case "txt": return .plainText
        case "json": return .json
        case "xml": return .xml
        case "swift": return .swiftSource
        default: return systemType
        }
    }

    func diagnostic(_ entry: FileEntry?, target: URL? = nil) -> Comment {
        let systemType = entry?.contentType?.identifier ?? "nil"
        let fixtureType = entry.flatMap(resolve)?.identifier ?? "nil"
        var message = "\(entry?.name ?? "nil"): contentType=\(systemType), fixture=\(fixtureType)"
        if let target {
            let systemTargetType = try? target.resourceValues(forKeys: [.contentTypeKey]).contentType
            let fixtureTargetType = resolve(target, systemType: systemTargetType)
            message += ", target=\(target.lastPathComponent), targetContentType=\(systemTargetType?.identifier ?? "nil")"
                + ", targetFixture=\(fixtureTargetType?.identifier ?? "nil")"
        }
        return Comment(rawValue: message)
    }
}

@Test func logsPreviewFilenameExtensionTypes() {
    for suffix in ["toml", "ts", "vue", "lock", "conf", "entitlements", "xcstrings", "mdx", "srt"] {
        let type = UTType(filenameExtension: suffix)
        let text = type?.conforms(to: .text) ?? false
        let data = type?.conforms(to: .data) ?? false
        let sourceCode = type?.conforms(to: .sourceCode) ?? false
        print("Preview UTType .\(suffix): \(type?.identifier ?? "nil") "
            + "public.text=\(text) public.data=\(data) public.source-code=\(sourceCode)")
    }
}

@Test @MainActor func symbolicLinkPreviewKeepsQuickLookUntilItsTargetChanges() async throws {
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readImageDimensions: { _, url in
        Issue.record("画像以外の項目で寸法の取得が始まりました \(url.lastPathComponent)")
        return nil
    }, makeQuickLook: { FolderTestQuickLook(frame: .zero, style: .compact) })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let manager = FileManager.default
        let link = root.appending(component: "alias")
        let target = root.appending(component: "target.rtf")
        let other = root.appending(component: "other.rtf")
        let stamp = Date(timeIntervalSince1970: 120)
        for file in [target, other] {
            try Data("# A".utf8).write(to: file)
            try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        }
        try manager.createSymbolicLink(at: link, withDestinationURL: target)
        pane.open(path: link.path)
        let quick = try await requireQuickLook(in: preview, for: link)
        let assignments = quick.itemAssignments
        let original = try #require(quick.previewItem)

        pane.reload()
        try await waitFor { !pane.isLoading }
        #expect(!quick.isHidden && quick.previewItem === original)
        try await Task.sleep(for: .milliseconds(200))
        #expect(quick.itemAssignments == assignments && quick.refreshCount == 0)

        let newStamp = stamp.addingTimeInterval(60)
        try Data("# B".utf8).write(to: target)
        try manager.setAttributes([.modificationDate: newStamp], ofItemAtPath: target.path)
        pane.reload()
        try await waitFor { quick.refreshCount == 1 }

        try Data("# C".utf8).write(to: target, options: .atomic)
        try manager.setAttributes([.modificationDate: newStamp], ofItemAtPath: target.path)
        pane.reload()
        try await waitFor { quick.refreshCount == 2 }

        try Data("# Longer".utf8).write(to: target)
        try manager.setAttributes([.modificationDate: newStamp], ofItemAtPath: target.path)
        pane.reload()
        try await waitFor { quick.refreshCount == 3 }
        #expect(quick.itemAssignments == assignments)

        let replacement = root.appending(component: "replacement")
        try manager.createSymbolicLink(at: replacement, withDestinationURL: other)
        try manager.removeItem(at: link)
        try manager.moveItem(at: replacement, to: link)
        pane.reload()
        try await waitFor { quick.itemAssignments.count > assignments.count && quick.previewItem?.previewItemURL == link }
    }
}

@Test @MainActor func symbolicLinkPreviewKeepsTextOnReloadAndReadsTheNewTargetAfterRetargeting() async throws {
    let reader = DelayedTextRead()
    let types = PreviewFixtureTypes.dynamic
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read,
                                    resolveContentType: types.resolve, makeQuickLook: { nil })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let manager = FileManager.default
        let target = root.appending(component: "source.ts")
        let other = root.appending(component: "other.ts")
        let link = root.appending(component: "alias")
        try Data("const a = 1".utf8).write(to: target)
        try Data("const b = 2".utf8).write(to: other)
        try manager.createSymbolicLink(at: link, withDestinationURL: target)
        pane.open(path: link.path)
        try await waitFor { pane.previewEntry?.url == link }
        #expect(try await previewSource(preview) == "const a = 1")
        let body = try #require(visibleWeb(in: preview))

        pane.reload()
        try await waitFor { !pane.isLoading }
        #expect(visibleWeb(in: preview) === body)
        // 照合中にリンクを付け替えると、次の一覧の更新で新しいリンク先の読み込みがやり直される。
        try await waitFor { !preview.isUpdating }
        #expect(visibleWeb(in: preview) === body)
        #expect(reader.starts == ["source.ts"])

        try manager.removeItem(at: link)
        try manager.createSymbolicLink(at: link, withDestinationURL: other)
        pane.reload()
        try await waitFor { !pane.isLoading }
        #expect(try await previewSource(preview) == "const b = 2")
        #expect(reader.starts == ["source.ts", "other.ts"])
    }
}

@MainActor private func requireQuickLook(in preview: PreviewController, for url: URL) async throws -> FolderTestQuickLook {
    func quickLook() -> FolderTestQuickLook? { preview.view.subviews.compactMap { $0 as? FolderTestQuickLook }.first }
    try await waitFor { quickLook()?.previewItem?.previewItemURL == url }
    return try #require(quickLook())
}

@MainActor private func dimensionsRow(in preview: PreviewController) throws -> (row: NSGridRow, value: NSTextField) {
    let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
    let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
    let index = try #require((0..<grid.numberOfRows).first {
        (grid.cell(atColumnIndex: 0, rowIndex: $0).contentView as? NSTextField)?.stringValue == "寸法"
    })
    let value = try #require(grid.cell(atColumnIndex: 1, rowIndex: index).contentView as? NSTextField)
    return (grid.row(at: index), value)
}

private func writeJPEG(at url: URL, width: Int, height: Int, orientation: CGImagePropertyOrientation) throws {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
}

@Test(arguments: [false, true]) @MainActor
func imagePreviewShowsOrientedDimensionsAndReloadsChangedImages(throughLink: Bool) async throws {
    let preview = PreviewController { FolderTestQuickLook(frame: .zero, style: .compact) }
    try await withBrowser(preview: preview, fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let image = root.appending(component: "target.jpg")
        let selected = throughLink ? root.appending(component: "alias") : image
        try writeJPEG(at: image, width: 32, height: 16, orientation: .right)
        if throughLink { try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: image) }
        pane.open(path: selected.path)
        let quickLook = try await requireQuickLook(in: preview, for: selected)
        let (row, value) = try dimensionsRow(in: preview)
        try await waitFor { !row.isHidden && value.stringValue == "16 × 32" }

        let replacement = root.appending(component: "replacement.jpg")
        try writeJPEG(at: replacement, width: 40, height: 24, orientation: .up)
        _ = try FileManager.default.replaceItemAt(image, withItemAt: replacement)
        pane.reload()
        try await waitFor { !row.isHidden && value.stringValue == "40 × 24" }
        #expect(quickLook.refreshCount == 1)

        pane.open(path: root.appending(component: "0.txt").path)
        try await waitFor { pane.previewEntry?.name == "0.txt" && !preview.isUpdating }
        #expect(row.isHidden && value.stringValue.isEmpty)

        let invalid = root.appending(component: "invalid.jpg")
        try Data("invalid image".utf8).write(to: invalid)
        pane.open(path: invalid.path)
        try await waitFor { pane.previewEntry?.url == invalid && !preview.isUpdating }
        #expect(row.isHidden && value.stringValue.isEmpty)
    }
}

@MainActor private final class DelayedImageRead {
    private(set) var starts: [String] = []
    private var pending: [String: CheckedContinuation<Void, Never>] = [:]

    func read(_ fs: any FileSystem, _ url: URL) async -> (width: Int, height: Int)? {
        let name = url.lastPathComponent
        starts.append(name)
        await withCheckedContinuation { pending[name] = $0 }
        return name == "first.png" ? (32, 16) : (40, 24)
    }

    func finish(_ name: String) { pending.removeValue(forKey: name)?.resume() }
}

@Test @MainActor func imagePreviewKeepsDimensionsRowVisibleAndOnlyReadsTheLastWaitingImage() async throws {
    let reader = DelayedImageRead()
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readImageDimensions: reader.read,
                                    resolveContentType: { $0.url.pathExtension == "png" ? .png : .plainText },
                                    makeQuickLook: { nil })
    let source = PreviewController.FolderSource(fileSystem: LocalFileSystem(recycle: { $0 }), showsHiddenFiles: false,
                                                pane: ObjectIdentifier(preview), revision: 0)
    func select(_ name: String) {
        let entry = FileEntry(url: URL(filePath: "/\(name)"), isDirectory: false, values: nil)
        preview.update(entry, immediately: true, folderSource: source)
    }
    let names = ["shown.png", "first.png", "middle.png", "last.png"]
    defer { for name in names { reader.finish(name) } }
    select("shown.png")
    try await waitFor { reader.starts == ["shown.png"] }
    let (row, value) = try dimensionsRow(in: preview)
    reader.finish("shown.png")
    try await waitFor { !row.isHidden && value.stringValue == "40 × 24" }

    select("first.png")
    #expect(!row.isHidden && value.stringValue.isEmpty)
    try await waitFor { reader.starts == ["shown.png", "first.png"] }
    select("middle.png")
    select("last.png")
    reader.finish("first.png")
    try await waitFor { reader.starts.count >= 3 }
    #expect(reader.starts == ["shown.png", "first.png", "last.png"])
    #expect(!row.isHidden && value.stringValue.isEmpty)
    reader.finish("last.png")
    try await waitFor { !preview.isUpdating }
    #expect(!row.isHidden && value.stringValue == "40 × 24")

    select("0.txt")
    #expect(row.isHidden && value.stringValue.isEmpty)
    await preview.textRead?.value
    #expect(!preview.isUpdating && reader.starts == names.filter { $0 != "middle.png" })
}

@Test @MainActor func richTextPreviewKeepsPreviousQuickLookUntilTheNextItemIsAssigned() async throws {
    let preview = PreviewController(readFolder: FolderPreviewRead.load, resolveContentType: PreviewFixtureTypes.declared.resolve,
                                    makeQuickLook: { FolderTestQuickLook(frame: .zero, style: .compact) })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let first = root.appending(component: "a.rtf"), second = root.appending(component: "b.rtf")
        let candidate = root.appending(component: "c.ts")
        try Data("# A".utf8).write(to: first)
        let secondBody = Data("# Second".utf8)
        let stamp = Date(timeIntervalSince1970: 120)
        try secondBody.write(to: second)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: second.path)
        try Data("const c = 3".utf8).write(to: candidate)
        pane.open(path: first.path)
        let quick = try await requireQuickLook(in: preview, for: first)
        let assignments = quick.itemAssignments
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let heading = try #require(stack.arrangedSubviews.first as? NSTextField)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)

        _ = pane.handle(key: KeyStroke("j"))
        #expect(pane.previewEntry?.url == second && heading.stringValue == second.lastPathComponent)
        let size = grid.cell(atColumnIndex: 1, rowIndex: 1).contentView as? NSTextField
        let modified = grid.cell(atColumnIndex: 1, rowIndex: 2).contentView as? NSTextField
        #expect(size?.stringValue == "\(secondBody.count) B")
        #expect(modified?.stringValue == FileListDate.string(stamp))
        #expect(!quick.isHidden && quick.previewItem?.previewItemURL == first)
        try await waitFor { quick.previewItem?.previewItemURL == second }
        #expect(quick.itemAssignments == assignments + [second])

        _ = pane.handle(key: KeyStroke("j"))
        #expect(pane.previewEntry?.url == candidate && quick.isHidden)
        #expect(try await previewSource(preview) == "const c = 3")
        _ = pane.handle(key: KeyStroke("k"))
        #expect(visibleWeb(in: preview) == nil)
        try await waitFor { quick.previewItem?.previewItemURL == second }
        #expect(visibleWeb(in: preview) == nil)
    }
}

@Test(arguments: PreviewFixtureTypes.allCases) @MainActor
private func symbolicLinkPreviewUsesTheTargetTypeAndRetainsTheLinkName(types: PreviewFixtureTypes) async throws {
    let reader = DelayedTextRead()
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read,
                                    resolveContentType: types.resolve,
                                    makeQuickLook: { FolderTestQuickLook(frame: .zero, style: .compact) })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let heading = try #require(stack.arrangedSubviews.first as? NSTextField)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let kind = try #require(grid.cell(atColumnIndex: 1, rowIndex: 0).contentView as? NSTextField)
        for (linkName, targetName, expectedKind) in [("code", "source.ts", "TypeScript"),
                                                     ("config.toml", "original.toml", "TOML"),
                                                     ("preferences.ts", "original.plist", nil),
                                                     ("broken.toml", "missing.toml", nil)] {
            let target = root.appending(component: targetName), link = root.appending(component: linkName)
            if targetName != "missing.toml" { try Data(targetName.utf8).write(to: target) }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            pane.open(path: link.path)
            try await waitFor { pane.previewEntry?.url == link }
            try #require(pane.previewEntry?.contentType == .symbolicLink)
            if let expectedKind {
                #expect(try await previewSource(preview) == targetName)
                #expect(kind.stringValue == expectedKind, types.diagnostic(pane.previewEntry, target: target))
                try Data("更新後の本文".utf8).write(to: target)
                pane.reload()
                try await waitFor { !pane.isLoading }
                #expect(try await previewSource(preview) == "更新後の本文")
            } else {
                try await waitFor(comment: types.diagnostic(pane.previewEntry, target: target)) {
                    preview.view.subviews.compactMap { $0 as? FolderTestQuickLook }.first?.previewItem?.previewItemURL == link
                }
                #expect(visibleWeb(in: preview) == nil)
                #expect(!reader.starts.contains(targetName))
            }
            #expect(heading.stringValue == linkName)
        }
    }
}

@Test @MainActor func textPreviewUpdatesFileMetadataBeforeTheDebouncedRead() async throws {
    let preview = PreviewController(readFolder: FolderPreviewRead.load, resolveContentType: PreviewFixtureTypes.dynamic.resolve,
                                    makeQuickLook: { nil })
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let source = pane.previewFolderSource
        let url = root.appending(component: "candidate.ts")
        try Data(repeating: 65, count: 12345).write(to: url)
        let date = Date(timeIntervalSince1970: 120)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let entries = try source.fileSystem.contents(of: root, showsHiddenFiles: true)
        let entry = try #require(entries.first { $0.url == url })
        preview.update(try #require(pane.previewEntry), immediately: true, folderSource: source)
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let heading = try #require(stack.arrangedSubviews.first as? NSTextField)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        preview.update(entry, folderSource: source)
        #expect(heading.stringValue == entry.name)
        let values = (0..<3).compactMap { (grid.cell(atColumnIndex: 1, rowIndex: $0).contentView as? NSTextField)?.stringValue }
        #expect(values == ["", ByteCountFormatter.string(fromByteCount: 12345, countStyle: .file), FileListDate.string(date)])
        #expect(try await previewSource(preview)?.utf8.count == 12345)
    }
}

@Test(arguments: PreviewFixtureTypes.allCases) @MainActor
private func textPreviewShowsSourceAndKindAndKeepsTheLatestSelection(types: PreviewFixtureTypes) async throws {
    let reader = DelayedTextRead()
    defer { reader.release?.resume() }
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: reader.read,
                                    resolveContentType: types.resolve,
                                    makeQuickLook: { FolderTestQuickLook(frame: .zero, style: .compact) })
    try await withBrowser(preview: preview) { browser, window in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        @MainActor func select(_ name: String, _ data: Data) async throws {
            let url = root.appending(component: name)
            try data.write(to: url)
            pane.open(path: url.path)
            try await waitFor { pane.previewEntry?.name == name }
        }
        @MainActor func text() -> WebPreview? {
            visibleWeb(in: preview)
        }
        @MainActor func metadata() -> [String] {
            let stack = preview.view.subviews.compactMap { $0 as? NSStackView }.first
            guard let grid = stack?.arrangedSubviews.compactMap({ $0 as? NSGridView }).first else { return [] }
            return (0..<grid.numberOfRows).compactMap { (grid.cell(atColumnIndex: 1, rowIndex: $0).contentView as? NSTextField)?.stringValue }
        }
        for (name, kind) in [("source.ts", "TypeScript"), ("config.toml", "TOML"), ("card.vue", "Vue"),
                             ("Dockerfile", "Dockerfile"), (".gitignore", "Gitの無視設定"), (".env.local", "環境変数の設定"),
                             ("settings.unknown-extension", "テキスト"), ("settings", "テキスト"),
                             ("sample.xml", "XML"), ("sample.txt", "テキスト"),
                             ("sample.swift", "Swift"), ("sample.json", "JSON")] {
            try await select(name, Data(("\u{feff}" + name + "\r\n本文").utf8))
            #expect(try await previewSource(preview) == name + "\n本文")
            #expect(metadata().first == kind, types.diagnostic(pane.previewEntry))
            let body = try #require(text())
            #expect(!body.acceptsFirstResponder && !window.makeFirstResponder(body))
        }
        let knownFiles = [("video.ts", Data([0x47, 0x40, 0, 0x10])),
                          ("sample.html", Data("<h1>HTML</h1>".utf8)), ("sample.HTM", Data("<p>HTM</p>".utf8)),
                          ("sample.svg", Data(#"<svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8)),
                          ("binary.toml", Data([0, 1, 2])),
                          ("binary.md", Data([0x23, 0, 0xff])),
                          ("sample.png", Data([0x89, 0x50, 0x4e, 0x47])),
                          ("sample.pdf", Data("%PDF-1.7".utf8)),
                          ("sample.rtf", Data("{\\rtf1 text}".utf8)),
                          ("sample.plist", Data("<plist><dict/></plist>".utf8)),
                          ("sample.pem", Data("-----BEGIN CERTIFICATE-----".utf8))]
        let quick = { @MainActor in preview.view.subviews.compactMap { $0 as? FolderTestQuickLook }.first }
        for (name, data) in knownFiles {
            try await select(name, data)
            try await waitFor(comment: types.diagnostic(pane.previewEntry)) {
                quick()?.previewItem?.previewItemURL?.lastPathComponent == name
            }
            #expect(text() == nil)
            let type = try #require(pane.previewEntry.flatMap(types.resolve))
            #expect(metadata().first == (type.localizedDescription ?? "ファイル"))
            #expect(reader.starts.contains(name) == ["video.ts", "binary.toml", "binary.md"].contains(name))
            if ["html", "htm", "svg"].contains(URL(filePath: name).pathExtension.lowercased()) {
                try await finishTextPreview(browser, grepOffset: 1)
                let source = String(decoding: data, as: UTF8.self)
                #expect(try await previewSource(preview) == source)
                let web = try #require(text())
                let match = try await web.callAsyncJavaScript("await coloring; return document.querySelector('.match:has([style])')?.textContent",
                                                              in: nil, contentWorld: .defaultClient)
                #expect(match as? String == source)
            }
        }
        let before = reader.starts.count
        try await select("slow.ts", Data("古い対象".utf8))
        try await waitFor(comment: types.diagnostic(pane.previewEntry)) { reader.release != nil }
        #expect(metadata().first == "" && text() == nil && quick()?.previewItem == nil)
        let heading = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews.first as? NSTextField)
        try await select("middle.toml", Data("間の対象".utf8))
        preview.update(try #require(pane.previewEntry), immediately: true, folderSource: pane.previewFolderSource)
        try await select("large.ts", Data(repeating: 65, count: EditorFile.limit + 1))
        preview.update(try #require(pane.previewEntry), immediately: true, folderSource: pane.previewFolderSource)
        #expect(heading.stringValue == "large.ts")
        #expect(Array(reader.starts.dropFirst(before)) == ["slow.ts"])
        #expect(metadata().first == "" && text() == nil)
        reader.release?.resume()
        reader.release = nil
        #expect(try await previewSource(preview)?.utf8.count == FileTextPreview.byteLimit)
        #expect(metadata().first == "TypeScript")
        #expect(metadata().contains { $0.contains("先頭16 KiB") })
        #expect(Array(reader.starts.dropFirst(before)) == ["slow.ts", "large.ts"])
    }
}

@Test(arguments: [0, 1, 22, 450, 999, 1000]) @MainActor
func listAndPreviewShowTheSameFileSize(size: Int) async throws {
    let preview = PreviewController { nil }
    try await withBrowser(preview: preview) { browser, window in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "size.txt")
        try Data(repeating: 65, count: size).write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        window.contentView?.layoutSubtreeIfNeeded()
        let column = pane.table.column(withIdentifier: NSUserInterfaceItemIdentifier("size"))
        try #require(column >= 0)
        let row = pane.table.selectedRow
        let listSize = try #require(pane.table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTextField)
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let previewSize = try #require(grid.cell(atColumnIndex: 1, rowIndex: 1).contentView as? NSTextField)
        let expected = size < 1000 ? "\(size) B" : ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        #expect(listSize.stringValue == expected && previewSize.stringValue == expected)
        let cellWidth = pane.table.frameOfCell(atColumn: column, row: row).width
        #expect(cellWidth == 62)
        if size == 450 {
            #expect(listSize.fittingSize.width <= cellWidth)
        }
    }
}

private let vCalendarBody = """
BEGIN:VCALENDAR
VERSION:1.0
BEGIN:VEVENT
DTSTART:20261211T010000Z
DTEND:20261211T020000Z
SUMMARY:プレビュー
END:VEVENT
END:VCALENDAR

"""

@Test(arguments: [
    ("yaml", "value: true\n", "YAML"),
    ("yml", "value: true\n", "YAML"),
    ("css", "body { color: red; }\n", "CSS"),
    ("vtt", "WEBVTT\n\n00:00:00.000 --> 00:00:05.000\n本文\n", "WebVTT字幕"),
    ("ndjson", "{\"value\":true}\n{\"value\":false}\n", "NDJSON"),
    ("scc", "Scenarist_SCC V1.0\n\n00:00:01:00\t9420 9420 94ae 94ae c8e9 942f 942f\n", "Scenarist字幕"),
    ("pls", "[playlist]\nFile1=audio.aiff\nTitle1=プレビュー\nNumberOfEntries=1\nVersion=2\n", "PLSプレイリスト"),
    ("vcal", vCalendarBody, "vCalendar"),
    ("vcs", vCalendarBody, "vCalendar"),
]) @MainActor
func textPreviewShowsRegisteredFormatsUsingTheSystemContentType(fileExtension: String, body: String,
                                                                expectedKind: String) async throws {
    let preview = PreviewController { nil }
    try await withBrowser(preview: preview) { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "sample.\(fileExtension)")
        try Data(body.utf8).write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file && !preview.isUpdating }
        #expect(try await previewSource(preview) == body)
        let stack = try #require(preview.view.subviews.compactMap { $0 as? NSStackView }.first)
        let grid = try #require(stack.arrangedSubviews.compactMap { $0 as? NSGridView }.first)
        let kind = try #require(grid.cell(atColumnIndex: 1, rowIndex: 0).contentView as? NSTextField)
        #expect(kind.stringValue == expectedKind)
    }
}

@Test @MainActor func textPreviewReloadsExternalEditsAndReturnsClicksToTheList() async throws {
    let preview = PreviewController(readFolder: FolderPreviewRead.load, resolveContentType: PreviewFixtureTypes.dynamic.resolve,
                                    makeQuickLook: { nil })
    try await withBrowser(preview: preview) { browser, window in
        let pane = browser.activePane, preview = browser.preview
        let file = URL(filePath: pane.directoryPath).appending(component: "0-source.ts")
        try Data("初版".utf8).write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        #expect(try await previewSource(preview) == "初版")
        let changed = "12345678X\n\tX"
        try Data(changed.utf8).write(to: file)
        pane.applicationDidBecomeActive()
        try await waitFor { !pane.isLoading }
        #expect(try await previewSource(preview) == changed)
        let body = try #require(visibleWeb(in: preview))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try await body.evaluateJavaScript("getComputedStyle(document.querySelector('.line')).tabSize") as? String == "8")

        _ = pane.handle(key: KeyStroke("l", modifiers: .command))
        try #require(window.firstResponder is NSTextView)
        let point = body.convert(NSPoint(x: 5, y: 5), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                   timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(click)
        #expect(window.firstResponder === pane.table)
        try await waitFor { pane.inputMode == .navigation && !pane.isLoading }
        let oldRow = pane.table.selectedRow
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "j",
                                                 charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38))
        window.sendEvent(down)
        #expect(pane.table.selectedRow == oldRow + 1)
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
