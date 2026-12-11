import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
private final class GitStatusFixture {
    private(set) var requests: [URL] = []
    private var pending: [Int: CheckedContinuation<GitFolderStatus?, Never>] = [:]

    func load(in directory: URL) async -> GitFolderStatus? {
        let index = requests.count
        requests.append(directory)
        return await withCheckedContinuation { pending[index] = $0 }
    }

    func complete(_ index: Int, displaying records: String) throws {
        let status = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
        let pendingResult = pending.removeValue(forKey: index)
        let continuation = try #require(pendingResult)
        continuation.resume(returning: status)
    }

    func completeRemaining() {
        for continuation in pending.values { continuation.resume(returning: nil) }
        pending.removeAll()
    }
}

@MainActor
private func mark(in table: FileTableView, row: Int) -> GitStatusField? {
    table.view(atColumn: table.indexOfColumn(GitStatusField.columnID), row: row, makeIfNecessary: true) as? GitStatusField
}

@Test @MainActor func gitStatusAddsMarksAfterListingAndKeepsThemUntilARefreshArrives() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        let pane = browser.activePane
        let table = pane.table
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { fixture.requests.count == 1 }
        #expect(table.numberOfRows == 35)
        #expect(pane.handle(key: KeyStroke("j")))
        #expect(pane.cursorIndex == 1)
        let nameColumn = table.indexOfColumn("name")
        let iconColumn = table.indexOfColumn("icon")
        let modified = try #require(table.view(atColumn: nameColumn, row: 0, makeIfNecessary: true) as? FileNameField)
        let ignored = try #require(table.view(atColumn: nameColumn, row: 2, makeIfNecessary: true) as? FileNameField)
        let modifiedMark = try #require(mark(in: table, row: 0))
        #expect(modifiedMark.stringValue.isEmpty)
        let iconFrame = table.frameOfCell(atColumn: iconColumn, row: 0)
        let nameFrame = table.frameOfCell(atColumn: nameColumn, row: 0)
        try fixture.complete(0, displaying: "# branch.head fixture\0"
            + "1 .M N... 100644 100644 100644 aa bb \(modified.stringValue)\0! \(ignored.stringValue)\0")
        await pane.gitStatusTask?.value

        #expect(modifiedMark.stringValue == "M")
        #expect(modifiedMark.textColor == PaneStyle.gitModified)
        #expect(table.frameOfCell(atColumn: iconColumn, row: 0) == iconFrame)
        #expect(table.frameOfCell(atColumn: nameColumn, row: 0) == nameFrame)
        #expect(mark(in: table, row: 2)?.stringValue == "")
        #expect(ignored.textColor == PaneStyle.gitIgnored)
        #expect(ignored.superview?.alphaValue == 1)
        #expect(try status(pane) == "fixture")
        #expect(pane.handle(key: KeyStroke("k")))
        #expect(modifiedMark.textColor == modified.textColor)
        let markFrame = table.frameOfCell(atColumn: table.indexOfColumn(GitStatusField.columnID), row: 0)
        let cursor = NSBezierPath(roundedRect: table.rect(ofRow: 0), xRadius: 6, yRadius: 6)
        #expect(cursor.contains(NSPoint(x: markFrame.minX, y: markFrame.minY)))
        #expect(cursor.contains(NSPoint(x: markFrame.minX, y: markFrame.maxY)))
        #expect(markFrame.maxX < iconFrame.minX && iconFrame.maxX < nameFrame.minX)
        pane.setStatus("操作結果")
        #expect(try status(pane) == "操作結果")
        pane.setStatus("")

        pane.applicationDidBecomeActive()
        try await waitFor { fixture.requests.count == 2 }
        #expect(mark(in: table, row: 0)?.stringValue == "M")
        #expect(try status(pane) == "fixture")
        try fixture.complete(1, displaying: "# branch.head next\0")
        await pane.gitStatusTask?.value
        #expect(try status(pane) == "next")
        #expect(mark(in: table, row: 0)?.stringValue == "")
    }
}

@Test @MainActor func gitStatusDiscardsAResultAfterThePaneNavigatesAway() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let next = root.appending(component: "next", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
        try Data().write(to: next.appending(component: "0.txt"))
        try await waitFor { fixture.requests.count == 1 }
        let oldTask = try #require(pane.gitStatusTask)
        pane.open(path: next.path)
        try await waitFor { fixture.requests.count == 2 && pane.table.numberOfRows == 1 }
        try fixture.complete(1, displaying: "# branch.head new\0")
        await pane.gitStatusTask?.value
        try fixture.complete(0, displaying: "# branch.head old\0? 0.txt\0")
        await oldTask.value

        window.contentView?.layoutSubtreeIfNeeded()
        let table = pane.table
        let name = try #require(table.view(atColumn: table.indexOfColumn("name"), row: 0, makeIfNecessary: true) as? FileNameField)
        #expect(name.stringValue == "0.txt")
        #expect(mark(in: table, row: 0)?.stringValue == "")
        #expect(try status(pane) == "new")
    }
}

@Test @MainActor func gitStatusKeepsTheEmptyColumnOutsideARepository() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        await pane.gitStatusTask?.value
        window.contentView?.layoutSubtreeIfNeeded()
        let table = pane.table
        let markColumn = table.indexOfColumn(GitStatusField.columnID)
        #expect(markColumn == 0)
        #expect(table.frameOfCell(atColumn: markColumn, row: 0).width == 14)
        #expect(mark(in: table, row: 0)?.stringValue == "")
        let text = try status(pane)
        #expect(text.isEmpty)
    }
}

@Test @MainActor func gitStatusKeepsFileNameWidthInAMinimumWidthPane() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        let pane = browser.activePane
        try await waitFor { fixture.requests.count == 1 }
        try command("v", code: 9, in: window)
        try #require(browser.panes.count == 2)
        window.setContentSize(NSSize(width: window.contentMinSize.width, height: 420))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(pane.view.bounds.width == 210)
        let table = pane.table
        #expect(table.tableColumns[table.indexOfColumn("size")].isHidden)
        let nameColumn = table.indexOfColumn("name")
        let name = try #require(table.view(atColumn: nameColumn, row: 0, makeIfNecessary: true) as? FileNameField)
        let originalFrame = table.frameOfCell(atColumn: nameColumn, row: 0)
        #expect(originalFrame.width >= 40)
        try fixture.complete(0, displaying: "# branch.head fixture\0? \(name.stringValue)\0")
        await pane.gitStatusTask?.value
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(table.frameOfCell(atColumn: nameColumn, row: 0) == originalFrame)
        let untracked = try #require(mark(in: table, row: 0))
        #expect(untracked.stringValue == "?")
    }
}

@Test @MainActor func gitStatusShowsTheBranchAlongsideTheHiddenFilesSetting() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, _ in
        let pane = browser.activePane
        try await waitFor { fixture.requests.count == 1 }
        try fixture.complete(0, displaying: "# branch.head fixture\0")
        await pane.gitStatusTask?.value
        #expect(pane.handle(key: KeyStroke(".")))
        try await waitFor { fixture.requests.count == 2 }
        #expect(try status(pane) == "fixture　隠しファイルを非表示")
        pane.setStatus("操作結果")
        #expect(try status(pane) == "隠しファイルを非表示　操作結果")
        pane.setStatus("")
        #expect(pane.handle(key: KeyStroke("v")))
        #expect(try status(pane) == "選択モード　1件　隠しファイルを非表示")
        #expect(pane.handle(key: KeyStroke("\u{1b}")))
        #expect(try status(pane) == "fixture　隠しファイルを非表示")
    }
}

@Test @MainActor func gitStatusShowsAFileMarkForASymbolicLinkToAFolder() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        let pane = browser.activePane
        try await waitFor { fixture.requests.count == 1 }
        try fixture.complete(0, displaying: "# branch.head fixture\0")
        await pane.gitStatusTask?.value
        let directory = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let target = directory.appending(component: "target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: directory.appending(component: "link"), withDestinationURL: target)
        pane.reload()
        try await waitFor { fixture.requests.count == 2 }
        try fixture.complete(1, displaying: "# branch.head fixture\0" +
            "1 .M N... 120000 120000 120000 aa bb link\0")
        await pane.gitStatusTask?.value
        pane.jump(to: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(pane.previewEntry?.name == "link")
        #expect(pane.previewEntry?.isDirectory == true)
        #expect(mark(in: pane.table, row: 0)?.stringValue == "M")
    }
}

@Test @MainActor func gitStatusLoaderSharesAnInFlightReadOnlyWithListingsStartedBeforeIt() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    let loader = GitStatusLoader(read: fixture.load(in:))
    let directory = URL(filePath: "/fixture", directoryHint: .isDirectory)
    let listingStarted = ContinuousClock.now
    var branches: [String: String] = [:]
    Task { branches["first"] = await loader.load(in: directory, after: listingStarted)?.branch }
    try await waitFor { fixture.requests.count == 1 }

    var secondListingStarted = false
    Task {
        secondListingStarted = true
        branches["second"] = await loader.load(in: directory, after: listingStarted)?.branch
    }
    try await waitFor { secondListingStarted }
    let refreshStarted = ContinuousClock.now
    Task { branches["refresh"] = await loader.load(in: directory, after: refreshStarted)?.branch }
    try await waitFor { fixture.requests.count >= 2 }
    try fixture.complete(1, displaying: "# branch.head after-operation\0")
    try await waitFor { branches["refresh"] != nil || fixture.requests.count > 2 }
    #expect(branches == ["refresh": "after-operation"])
    try fixture.complete(0, displaying: "# branch.head before-operation\0")
    try await waitFor { branches.count == 3 }
    #expect(branches == ["first": "before-operation", "second": "before-operation", "refresh": "after-operation"])
    #expect(fixture.requests == [directory, directory])
}
