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

    func complete(_ index: Int, displaying records: String, relativeDirectory: String = "") throws {
        let status = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: relativeDirectory))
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
func mark(in table: FileTableView, row: Int) -> GitStatusField? {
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
        #expect(mark(in: table, row: 2)?.stringValue == "I")
        #expect(mark(in: table, row: 2)?.textColor == PaneStyle.gitIgnoredMark)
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

@Test @MainActor func descendantGitMarksArriveWithoutMovingSelectionOrScrollPosition() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(defaults: defaults, gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let docs = root.appending(component: "docs", directoryHint: .isDirectory)
        for path in ["cache/repo", "new", "src"] {
            try FileManager.default.createDirectory(at: docs.appending(path: path), withIntermediateDirectories: true)
        }
        for path in ["added.txt", "changed.txt", "conflict.txt", "cache/ignored.txt", "cache/repo/file.txt",
                     "new/plain.txt", "src/deep.txt"] {
            try Data().write(to: docs.appending(path: path))
        }
        try await waitFor { fixture.requests.count == 1 }
        try send("f", code: 3, to: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("docs", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? FileTableView)
        try await waitFor { list.numberOfCandidates == 12 }
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(table.indexOfColumn(GitStatusField.columnID) == 0)
        #expect(table.rect(ofColumn: 0).width == 18)
        for id in [GitStatusField.columnID, "icon", "name"] {
            let frame = table.frameOfCell(atColumn: table.indexOfColumn(id), row: 0)
            let reference = pane.table.frameOfCell(atColumn: pane.table.indexOfColumn(id), row: 0)
            #expect(frame.minX == reference.minX)
            #expect(frame.midY == reference.midY)
        }
        list.select(7)
        table.layoutSubtreeIfNeeded()
        try #require(list.selectedCandidate?.displayPath == "docs/cache/ignored.txt")
        let before = table.visibleRect
        try #require(before.minY > 0)
        let ignored = try #require(mark(in: table, row: 7))
        #expect(ignored.stringValue.isEmpty)
        let name = try #require(table.view(atColumn: table.indexOfColumn("name"), row: 7, makeIfNecessary: true) as? FileNameField)
        // 検索結果を変えずに、無視されたフォルダ内の別の作業ツリーを再現する。
        try Data().write(to: docs.appending(path: "cache/repo/.git"))
        try fixture.complete(0, displaying: "# branch.head fixture\0"
            + "1 A. N... 000000 100644 100644 aa bb docs/added.txt\0"
            + "! docs/cache/\0"
            + "1 .M N... 100644 100644 100644 aa bb docs/changed.txt\0"
            + "u UU N... 100644 100644 100644 100644 aa bb cc docs/conflict.txt\0"
            + "? docs/new/\0? docs/src/deep.txt\0")
        try await waitFor { ignored.stringValue == "I" }
        #expect(list.selectedRow == 7)
        #expect(table.visibleRect == before)
        #expect(window.firstResponder === editor)
        #expect(ignored.textColor == PaneStyle.gitIgnoredMarkOnCursor)
        #expect(name.textColor == PaneStyle.gitIgnoredOnCursor)
        list.select(3)
        #expect(ignored.textColor == PaneStyle.gitIgnoredMark)
        #expect(name.textColor == PaneStyle.gitIgnored)
        #expect(mark(in: table, row: 3)?.textColor == .white)
        #expect(mark(in: table, row: 4)?.textColor == PaneStyle.gitConflict)
        for (row, symbol) in ["•", "A", "I", "M", "U", "?", "•", "I", "I", "?", "?", ""].enumerated() {
            #expect(mark(in: table, row: row)?.stringValue == symbol, "row \(row)")
        }
        #expect(fixture.requests.count == 1)
        try send("l", code: 37, modifiers: .command, to: window)
        try await waitFor { list.numberOfCandidates == 1 }
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(table.indexOfColumn(GitStatusField.columnID) == -1)
        #expect(table.indexOfColumn("icon") == 0)
        #expect(table.rect(ofColumn: 0).width == 34)
    }
}

@Test @MainActor func candidateGitMarksStayWithTheirPathsWhileFilteringAndReceivingMoreRows() async throws {
    let records = "# branch.head test\0? new/\0! new/skip.tmp\0"
    let status = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: { _ in status })) { browser, window in
        let pane = browser.activePane
        await pane.gitStatusTask?.value
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? FileTableView)
        func candidate(_ path: String) -> PathCandidate {
            PathCandidate(path: root.appending(path: path).path, displayPath: path,
                          matches: [], modificationDate: nil, isDirectory: false)
        }
        let added = candidate("new/a.txt"), ignored = candidate("new/skip.tmp")
        list.show([added, ignored], gitDirectory: root)
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { mark(in: table, row: 0)?.stringValue == "?" && mark(in: table, row: 1)?.stringValue == "I" }
        // 次の非同期処理に制御を渡す前に、絞り込み直後と途中経過のセルを確認する。
        list.show([ignored], gitDirectory: root)
        #expect(mark(in: table, row: 0)?.stringValue == "I")
        list.show([candidate("clean.txt"), ignored, ignored], gitDirectory: root)
        #expect(mark(in: table, row: 0)?.stringValue == "")
        #expect(mark(in: table, row: 1)?.stringValue == "I")
        #expect(mark(in: table, row: 2)?.stringValue == "I")
        list.setGitStatus(nil, ambiguousPaths: [])
        #expect(mark(in: table, row: 1)?.stringValue == "")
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

@Test @MainActor func gitStatusMarksAnIgnoredFolderAndItsContents() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    try await withBrowser(gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        let pane = browser.activePane
        let table = pane.table
        let ignored = URL(filePath: pane.directoryPath).appending(component: "ignored", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: ignored.appending(component: "folder"), withIntermediateDirectories: true)
        try Data().write(to: ignored.appending(component: "file.txt"))

        let records = "# branch.head fixture\0! ignored/\0"
        try await waitFor { fixture.requests.count == 1 }
        try fixture.complete(0, displaying: records)
        await pane.gitStatusTask?.value
        pane.reload()
        try await waitFor { fixture.requests.count == 2 }
        try fixture.complete(1, displaying: records)
        await pane.gitStatusTask?.value
        window.contentView?.layoutSubtreeIfNeeded()

        @MainActor func expectIgnored(_ row: Int, name: String, onCursor: Bool) throws {
            let field = try #require(table.view(atColumn: table.indexOfColumn("name"), row: row, makeIfNecessary: true) as? FileNameField)
            #expect(field.stringValue == name)
            #expect(field.textColor == (onCursor ? PaneStyle.gitIgnoredOnCursor : PaneStyle.gitIgnored))
            let ignoredMark = try #require(mark(in: table, row: row))
            #expect(ignoredMark.stringValue == "I")
            #expect(ignoredMark.textColor == (onCursor ? PaneStyle.gitIgnoredMarkOnCursor : PaneStyle.gitIgnoredMark))
        }

        pane.jump(to: 0)
        try expectIgnored(0, name: "ignored", onCursor: true)
        try send("l", code: 37, to: window)
        try await waitFor { fixture.requests.count == 3 }
        #expect(fixture.requests[2] == ignored)
        try fixture.complete(2, displaying: records, relativeDirectory: "ignored")
        await pane.gitStatusTask?.value
        try #require(table.numberOfRows == 2)
        pane.jump(to: 1)
        try expectIgnored(0, name: "folder", onCursor: false)
        try expectIgnored(1, name: "file.txt", onCursor: true)
    }
}

@Test @MainActor func gitStatusCentersTheRenderedMarksOnTheIconsInEveryRowState() async throws {
    let records = "# branch.head fixture\0"
        + "1 .M N... 100644 100644 100644 aa bb changed/file.txt\0"
        + "1 .M N... 100644 100644 100644 aa bb 0.txt\0"
        + "1 A. N... 000000 100644 100644 aa bb 1.txt\0"
        + "? 2.txt\0u UU N... 100644 100644 100644 100644 aa bb cc 3.txt\0! 4.txt\0"
    let fixtureStatus = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(fixtureExtension: "txt", defaults: defaults,
                          gitStatusLoader: GitStatusLoader(read: { _ in fixtureStatus })) { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        let pane = browser.activePane
        let table = pane.table
        let directory = URL(filePath: pane.directoryPath).appending(component: "changed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { table.numberOfRows == 36 }
        await pane.gitStatusTask?.value
        let frame = try #require(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()

        let symbols = ["•", "M", "A", "?", "U", "I"]
        let rows = symbols.indices
        let iconColumn = table.indexOfColumn("icon")
        let markColumn = table.indexOfColumn(GitStatusField.columnID)

        @MainActor func capture() throws -> NSBitmapImageRep {
            let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            return bitmap
        }

        @MainActor func centers(in state: String) throws -> [CGFloat] {
            let marks = try rows.map { try #require(mark(in: table, row: $0)) }
            try #require(marks.map(\.stringValue) == symbols)
            let drawn = try capture()
            marks.forEach { $0.stringValue = "" }
            defer { for (mark, symbol) in zip(marks, symbols) { mark.stringValue = symbol } }
            let blank = try capture()
            let scale = CGFloat(drawn.pixelsHigh) / frame.bounds.height
            let scaleX = CGFloat(drawn.pixelsWide) / frame.bounds.width
            return try rows.map { row in
                let markRect = table.convert(table.frameOfCell(atColumn: markColumn, row: row), to: frame)
                let iconRect = table.convert(table.frameOfCell(atColumn: iconColumn, row: row), to: frame)
                let top = frame.isFlipped ? markRect.minY : frame.bounds.maxY - markRect.maxY
                let iconCenter = frame.isFlipped ? iconRect.midY : frame.bounds.maxY - iconRect.midY
                let pixelsX = Int((markRect.minX * scaleX).rounded())..<Int((markRect.maxX * scaleX).rounded())
                // 同じ行で印だけを消した画像との差から、背景や透明度に関係なく字形の上下端を測る。
                let ink = (Int((top * scale).rounded())..<Int(((top + markRect.height) * scale).rounded())).filter { y in
                    pixelsX.contains { x in drawn.colorAt(x: x, y: y) != blank.colorAt(x: x, y: y) }
                }
                let first = try #require(ink.first, "\(state) \(symbols[row])")
                let last = try #require(ink.last, "\(state) \(symbols[row])")
                let center = CGFloat(first + last + 1) / (2 * scale)
                #expect(abs(center - iconCenter) <= 1, "\(state) \(symbols[row])")
                return center
            }
        }

        @MainActor func expectSameCenters(as normal: [CGFloat], in state: String) throws {
            for (center, original) in zip(try centers(in: state), normal) {
                #expect(abs(center - original) <= 0.5, "\(state)")
            }
        }

        pane.jump(to: rows.endIndex)
        let normal = try centers(in: "通常")
        pane.jump(to: 1)
        try #require(table.selectedRow == 1)
        try expectSameCenters(as: normal, in: "カーソル行")
        try send("v", code: 9, to: window)
        try send("j", code: 38, to: window)
        let selected = try #require(table.rowView(atRow: 1, makeIfNecessary: false))
        try #require(selected.backgroundColor == PaneStyle.selection)
        try expectSameCenters(as: normal, in: "選択行")
        try send("x", code: 7, to: window)
        try await waitFor {
            !pane.isOperating && !pane.isLoading
                && table.rowView(atRow: 1, makeIfNecessary: true)?.alphaValue == PaneStyle.cutOpacity
        }
        try expectSameCenters(as: normal, in: "切り取り")
        try send("s", code: 1, to: window)
        try send("2", code: 19, to: window)
        try #require(try status(pane) == "s2")
        try #require(table.rowView(atRow: 1, makeIfNecessary: false)?.alphaValue == 0.25)
        try expectSameCenters(as: normal, in: "ジャンプ中")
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
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let label = try #require(footer.arrangedSubviews.last as? NSTextField)
        let icon = try #require(label.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(icon.isHidden)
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

@Test @MainActor func gitStatusShowsTheIconOnlyAlongsideABranchName() async throws {
    let fixture = GitStatusFixture()
    defer { fixture.completeRemaining() }
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(defaults: defaults, gitStatusLoader: GitStatusLoader(read: fixture.load(in:))) { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        let pane = browser.activePane
        try await waitFor { fixture.requests.count == 1 }
        try fixture.complete(0, displaying: "# branch.head fixture\0")
        await pane.gitStatusTask?.value
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let label = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.last)
        let icon = try #require(label.subviews.compactMap { $0 as? NSImageView }.first)
        try #require(icon.image != nil && !icon.isHidden)
        #expect(try status(pane) == "fixture")
        #expect(icon.contentTintColor == label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)

        #expect(pane.handle(key: KeyStroke(".")))
        try await waitFor { fixture.requests.count == 2 }
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try status(pane) == "fixture　隠しファイルを非表示")
        #expect(!icon.isHidden)

        let frame = try #require(window.contentView?.superview)
        let image = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / frame.bounds.width
        let font = try #require(label.font)
        let branchWidth = NSAttributedString(string: "fixture", attributes: [.font: font]).size().width
        let letterWidth = NSAttributedString(string: "M", attributes: [.font: font]).size().width
        let iconRect = icon.convert(icon.bounds, to: frame)
        let labelRect = label.convert(label.bounds, to: frame)
        let branchRect = NSRect(x: iconRect.maxX, y: labelRect.minY, width: branchWidth + 5, height: labelRect.height)
        @MainActor func inkBounds(in rect: NSRect) -> NSRect {
            let top = frame.isFlipped ? rect.minY : frame.bounds.maxY - rect.maxY
            var ink = NSRect.null
            for y in Int((top * scale).rounded())..<Int(((top + rect.height) * scale).rounded()) {
                for x in Int((rect.minX * scale).rounded())..<Int((rect.maxX * scale).rounded()) {
                    if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent < 0.8 {
                        ink = ink.union(NSRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            return ink
        }
        let iconInk = inkBounds(in: iconRect)
        let branchInk = inkBounds(in: branchRect)
        try #require(!iconInk.isNull && !branchInk.isNull)
        #expect(abs(iconInk.midY - branchInk.midY) <= scale)
        #expect(abs(iconInk.height - branchInk.height) <= 2 * scale)
        let gap = (branchInk.minX - iconInk.maxX) / scale
        #expect(gap > 0 && gap < letterWidth)

        pane.setStatus("操作結果")
        #expect(try status(pane) == "隠しファイルを非表示　操作結果")
        #expect(icon.isHidden)
        pane.setStatus("")
        #expect(!icon.isHidden)
        try send("s", code: 1, to: window)
        #expect(try status(pane) == "s")
        #expect(icon.isHidden)
        try send("\u{1b}", code: 53, to: window)
        #expect(pane.handle(key: KeyStroke("v")))
        #expect(try status(pane) == "選択モード　1件　隠しファイルを非表示")
        #expect(icon.isHidden)
        #expect(pane.handle(key: KeyStroke("\u{1b}")))
        #expect(try status(pane) == "fixture　隠しファイルを非表示")
        #expect(!icon.isHidden)

        try send("\r", code: 36, to: window)
        try await waitFor { pane.fileEditor != nil }
        #expect(icon.isHidden)
        try send("Z", code: 6, modifiers: .shift, to: window)
        try send("Z", code: 6, modifiers: .shift, to: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(!icon.isHidden)

        try fixture.complete(1, displaying: "# branch.oid 1234567890abcdef\0# branch.head (detached)\0")
        await pane.gitStatusTask?.value
        #expect(try status(pane) == "1234567890ab　隠しファイルを非表示")
        #expect(icon.isHidden)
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
        try send("f", code: 3, to: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("link", replacementRange: editor.selectedRange())
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
        let table = try #require(list.documentView as? FileTableView)
        try await waitFor { list.selectedCandidate?.displayPath == "link" }
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { mark(in: table, row: 0)?.stringValue == "M" }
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
