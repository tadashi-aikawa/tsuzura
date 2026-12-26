import Foundation
import Testing
@testable import TsuzuraCore

private extension LocalFileSystem {
    init() {
        self.init { _ in
            Issue.record("一覧の試験でゴミ箱への移動が呼ばれた")
            throw CocoaError(.featureUnsupported)
        }
    }
}

// 同じ読み込み要求と反映処理を同期で駆動し、テストをTaskの完了順に依存させない。
private extension PaneState {
    mutating func requireReload() throws -> DirectoryRead {
        let request = beginReload()
        return try #require(request)
    }

    mutating func reload() {
        guard let request = beginReload() else {
            Issue.record("同期テストの読み込みが重複した")
            return
        }
        apply(request.load())
    }

    mutating func perform(_ command: PaneCommand) -> URL? {
        switch handle(command) {
        case .none: break
        case .open(let url): return url
        case .read(let request): apply(request.load())
        default: Issue.record("移動のテストでファイル操作が要求された")
        }
        return nil
    }

    mutating func goBack() { followHistory(.back) }

    mutating func followHistory(_ command: PaneCommand) {
        guard case .readHistory(let request) = handle(command),
              case .some(.none) = apply(request.load()) else {
            Issue.record("履歴のフォルダへ移動できなかった")
            return
        }
    }
}

private func withFolder(in parent: URL = FileManager.default.temporaryDirectory, _ test: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let folder = parent.appending(path: "TsuzuraTests-" + UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    try test(folder)
}

@Test func navigationKeys() {
    for (key, command): (String, PaneCommand) in [
        ("j", .down), ("k", .up), ("h", .parent), ("-", .parent), ("l", .open), ("\r", .open), ("o", .create),
    ] {
        #expect(PaneKeys.interpret(KeyStroke(key), after: [], mode: .navigation) == .command(command))
    }
    let g = KeyStroke("g")
    #expect(PaneKeys.interpret(g, after: [], mode: .navigation) == .pending([g]))
    #expect(PaneKeys.interpret(g, after: [g], mode: .navigation) == .command(.first))
    #expect(PaneKeys.interpret(KeyStroke("x"), after: [g], mode: .navigation) == .command(.openExternally))
    #expect(PaneKeys.interpret(KeyStroke("j"), after: [g], mode: .navigation) == .command(.down))
    let r = KeyStroke("r")
    #expect(PaneKeys.interpret(r, after: [g], mode: .navigation) == .command(.gitRoot))
    #expect(PaneKeys.interpret(r, after: [g], mode: .navigation, isSelecting: true) == .command(.gitRoot))
    #expect(PaneKeys.interpret(r, after: [g], mode: .textEntry) == .unhandled)
    #expect(PaneKeys.interpret(r, after: [], mode: .navigation) == .command(.editorHistory))
    #expect(PaneKeys.interpret(KeyStroke("q"), after: [], mode: .navigation) == .command(.closeOrHide))
    #expect(PaneKeys.interpret(nil, after: [g], mode: .navigation) == .unhandled)
    #expect(PaneKeys.interpret(g, after: [g], mode: .textEntry) == .unhandled)
}

@Test func listNavigationKeysRespectModeAndPageBounds() throws {
    for (key, command): (String, PaneCommand) in [
        ("\u{f700}", .up), ("\u{f701}", .down), ("\u{f702}", .parent), ("\u{f703}", .enterFolder),
        ("\u{f729}", .first), ("\u{f72b}", .last), ("\u{f72c}", .pageUp), ("\u{f72d}", .pageDown),
    ] {
        #expect(PaneKeys.interpret(KeyStroke(key), after: [], mode: .navigation, isSelecting: true) == .command(command))
        #expect(PaneKeys.interpret(KeyStroke(key), after: [], mode: .textEntry) == .unhandled)
    }
    try withFolder { root in
        for i in 0..<6 { try Data().write(to: root.appending(component: "\(i)")) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        pane.placeCursor(at: 1)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.pageDown, pageSize: 3)
        #expect(pane.cursorIndex == 4 && pane.selectedPaths.count == 4)
        _ = pane.handle(.pageDown, pageSize: 3)
        #expect(pane.cursorIndex == 5 && pane.selectedPaths.count == 5)
        _ = pane.handle(.pageUp, pageSize: 3)
        #expect(pane.cursorIndex == 2 && pane.selectedPaths.count == 2)
        _ = pane.handle(.pageUp, pageSize: 3)
        #expect(pane.cursorIndex == 0 && pane.selectedPaths.count == 2)
        let read = try pane.requireReload()
        _ = pane.handle(.pageDown, pageSize: 3)
        _ = pane.handle(.last)
        #expect(pane.cursorIndex == 0)
        pane.apply(read.load())
    }
}

@Test func sortKeysWorkDuringSelectionAndLoading() throws {
    let comma = KeyStroke(",")
    for (key, order): (KeyStroke, PaneSortOrder) in [
        (KeyStroke("m"), .oldestFirst), (KeyStroke("m", modifiers: .shift), .newestFirst), (comma, .standard),
    ] {
        #expect(PaneKeys.interpret(key, after: [comma], mode: .navigation, isSelecting: true) == .command(.sort(order)))
        #expect(PaneKeys.interpret(key, after: [comma], mode: .textEntry) == .unhandled)
    }
    #expect(PaneKeys.interpret(comma, after: [], mode: .textEntry) == .unhandled)
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let read = try pane.requireReload()
        for (key, result): (String, KeyResult) in [("q", .unhandled), ("b", .unhandled), ("\u{1b}", .command(.cancelSelection))] {
            #expect(pane.interpret(comma) == .pending([comma]))
            #expect(pane.interpret(KeyStroke(key)) == result)
            #expect(pane.pendingKeys.isEmpty)
        }
        #expect(pane.interpret(comma) == .pending([comma]))
        #expect(pane.interpret(KeyStroke("m")) == .command(.sort(.oldestFirst)))
        _ = pane.handle(.sort(.oldestFirst))
        #expect(pane.interpret(comma) == .pending([comma]))
        pane.apply(read.load())
        #expect(pane.sortOrder == .oldestFirst)
        #expect(pane.interpret(comma) == .command(.sort(.standard)))
    }
}

@Test func modificationOrderMixesKindsAndKeepsTiesAndMissingDatesInStandardOrder() throws {
    try withFolder { root in
        func entry(_ name: String, _ time: TimeInterval?, folder: Bool = false) -> FileEntry {
            FileEntry(url: root.appending(component: name), isDirectory: folder, values: nil,
                      fallbackModificationDate: time.map { Date(timeIntervalSince1970: $0) })
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let read = try pane.requireReload()
        let rows = [entry("a10", 2), entry("z", nil, folder: true), entry("b", 1), entry("a2", 2),
                    entry("c", nil), entry("y", 2, folder: true), entry("d", 3)]
        _ = pane.handle(.sort(.newestFirst))
        pane.apply(.init(requestID: read.id, directory: root, rows: rows, error: nil))
        #expect(pane.entries.map(\.name) == ["d", "y", "a2", "a10", "b", "z", "c"])
        #expect(pane.cursorIndex == 0)
        _ = pane.handle(.sort(.oldestFirst))
        #expect(pane.entries.map(\.name) == ["b", "y", "a2", "a10", "d", "z", "c"])
        #expect(pane.cursorIndex == 4)
        let split = pane.splitCopy()
        #expect(split.sortOrder == .standard && split.cursorPath == pane.cursorPath)
        #expect(split.entries.map(\.name) == ["y", "z", "a2", "a10", "b", "c", "d"])
        _ = pane.handle(.sort(.standard))
        #expect(pane.entries.map(\.name) == split.entries.map(\.name))
        #expect(pane.cursorIndex == 6)
    }
}

@Test func sortingKeepsSelectionAndUsesDisplayedRowsForRangesAndSearch() throws {
    try withFolder { root in
        for (index, name) in ["c", "a", "d", "b"].enumerated() {
            let url = root.appending(component: name + ".txt")
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index + 1))],
                                                  ofItemAtPath: url.path)
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        pane.placeCursor(at: 1)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.down)
        let selected = pane.selectedPaths
        _ = pane.handle(.sort(.oldestFirst))
        #expect(pane.selectedPaths == selected && pane.cursorIndex == 0)
        pane.reload()
        #expect(pane.selectedPaths == selected && pane.cursorIndex == 0)
        _ = pane.handle(.down)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["a.txt", "d.txt", "b.txt"])
        _ = pane.handle(.cancelSelection)
        _ = pane.handle(.reverseSearch)
        let matched = pane.updateSearch(".txt")
        #expect(matched)
        pane.finishSearch(committing: ".txt")
        #expect(pane.previewEntry?.name == "c.txt")
        _ = pane.handle(.nextMatch)
        #expect(pane.previewEntry?.name == "b.txt")
        _ = pane.handle(.previousMatch)
        #expect(pane.previewEntry?.name == "c.txt")
    }
}

@Test func sortOrderResetsOnDirectoryChangesAndAcceptsNewInputDuringHistoryRead() throws {
    try withFolder { root in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.sort(.newestFirst))
        _ = pane.perform(.open)
        #expect(pane.directory == child && pane.sortOrder == .standard)
        _ = pane.handle(.sort(.oldestFirst))
        _ = pane.perform(.parent)
        #expect(pane.directory == root && pane.sortOrder == .standard)
        _ = pane.handle(.sort(.newestFirst))
        pane.goBack()
        #expect(pane.directory == child && pane.sortOrder == .standard)
        _ = pane.handle(.sort(.oldestFirst))
        pane.followHistory(.forward)
        #expect(pane.directory == root && pane.sortOrder == .standard)
        guard case .readHistory(let request) = pane.handle(.back) else {
            Issue.record("履歴を戻れない")
            return
        }
        _ = pane.handle(.sort(.newestFirst))
        _ = pane.apply(request.load())
        #expect(pane.directory == child && pane.sortOrder == .newestFirst)
        let same = pane.navigate(to: .directory(child))
        pane.apply(same.load())
        #expect(pane.sortOrder == .newestFirst)
        let visit = pane.readVisitedFolder(at: root.path)
        pane.navigate(using: visit, listing: visit.load())
        #expect(pane.sortOrder == .standard)
        _ = pane.handle(.sort(.oldestFirst))
        let path = pane.navigate(to: .directory(child))
        pane.apply(path.load())
        #expect(pane.sortOrder == .standard)
    }
}

@Test func gitChangeKeysRespectTextEntrySelectionAndLoading() throws {
    let space = KeyStroke(" ")
    #expect(PaneKeys.interpret(space, after: [], mode: .textEntry) == .unhandled)
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        for (key, direction): (String, SearchDirection) in [("j", .forward), ("k", .backward)] {
            let second = KeyStroke(key)
            #expect(PaneKeys.interpret(second, after: [space], mode: .navigation, isSelecting: true)
                    == .command(.moveToGitChange(direction)))
            let read = try pane.requireReload()
            #expect(pane.interpret(space) == .pending([space]))
            pane.apply(read.load())
            #expect(pane.interpret(second) == .consumeUntilKeyUp)
            #expect(pane.interpret(space) == .pending([space]))
            pane.reload()
            #expect(pane.interpret(second) == .consumeUntilKeyUp)
        }
    }
}

@Test func pathCopyKeysRespectTextEntrySelectionAndLoading() throws {
    let y = KeyStroke("y")
    #expect(PaneKeys.interpret(KeyStroke("y", modifiers: .shift), after: [], mode: .navigation) == .unhandled)
    #expect(PaneKeys.interpret(y, after: [], mode: .navigation, isSelecting: true) == .command(.copy))
    #expect(PaneKeys.interpret(y, after: [y], mode: .navigation) == .command(.copy))
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        for (key, format): (String, PathCopyFormat) in [("f", .name), ("p", .absolute), ("r", .gitRelative)] {
            let second = KeyStroke(key)
            #expect(PaneKeys.interpret(y, after: [], mode: .textEntry) == .unhandled)
            #expect(PaneKeys.interpret(second, after: [y], mode: .textEntry) == .unhandled)
            let read = try pane.requireReload()
            #expect(pane.interpret(y) == .pending([y]))
            pane.apply(read.load())
            #expect(pane.interpret(second) == .unhandled)
            let nextRead = try pane.requireReload()
            #expect(pane.interpret(y) == .pending([y]))
            pane.apply(nextRead.load())
            pane.reload()
            #expect(pane.interpret(second) == .unhandled)
            #expect(pane.interpret(y) == .pending([y]))
            pane.reload()
            #expect(pane.interpret(second) == .unhandled)
            #expect(pane.interpret(y) == .pending([y]))
            #expect(pane.interpret(second) == .command(.copyPath(format)))
        }
    }
}

@Test func pathCopyRejectsTheNeighborAfterLosingASelection() throws {
    try withFolder { root in
        let selected = root.appending(component: "a")
        try Data().write(to: selected)
        try Data().write(to: root.appending(component: "b"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        try FileManager.default.removeItem(at: selected)
        pane.reload()
        guard case .targetsChanged(let names) = pane.handle(.copyPath(.name)) else {
            Issue.record("選択が消えたときに別の行をコピーしようとした")
            return
        }
        #expect(names == ["a"])
    }
}

@Test func gitViewKeySurvivesLoadingButNotTextEntryOrSelection() throws {
    let g = KeyStroke("g"), l = KeyStroke("l")
    #expect(PaneKeys.interpret(l, after: [g], mode: .textEntry) == .unhandled)
    try withFolder { root in
        try Data().write(to: root.appending(component: "file"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let loading = try pane.requireReload()
        #expect(pane.interpret(g) == .pending([g]))
        #expect(pane.interpret(l) == .command(.gitView))
        guard case .gitView = pane.handle(.gitView) else {
            Issue.record("読み込み中にGitビューを開けない")
            return
        }
        #expect(pane.interpret(g) == .pending([g]))
        pane.apply(loading.load())
        #expect(pane.interpret(l) == .command(.gitView))
        pane.setSelected(true, path: root.appending(component: "file").path)
        guard case .none = pane.handle(.gitView) else { Issue.record("選択モードでGitビューが開く"); return }
    }
}

@Test func gitRepositoryKeySurvivesLoadingButNotTextEntryOrSelection() throws {
    let g = KeyStroke("g"), z = KeyStroke("z")
    #expect(PaneKeys.interpret(z, after: [g], mode: .textEntry) == .unhandled)
    try withFolder { root in
        try Data().write(to: root.appending(component: "file"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let loading = try pane.requireReload()
        #expect(pane.interpret(g) == .pending([g]))
        pane.apply(loading.load())
        #expect(pane.interpret(z) == .command(.gitRepositories))
        pane.setSelected(true, path: root.appending(component: "file").path)
        guard case .none = pane.handle(.gitRepositories) else { Issue.record("選択モードでgzが始まる"); return }
    }
}

@Test func gitChangesKeyIsSeparateFromJumpAndSurvivesLoading() throws {
    let g = KeyStroke("g")
    let s = KeyStroke("s")
    #expect(PaneKeys.interpret(s, after: [], mode: .navigation) == .command(.jump))
    #expect(PaneKeys.interpret(s, after: [g], mode: .navigation) == .command(.gitChanges))
    #expect(PaneKeys.interpret(s, after: [g], mode: .navigation, isSelecting: true) == .unhandled)
    #expect(PaneKeys.interpret(s, after: [g], mode: .textEntry) == .unhandled)
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let loading = try pane.requireReload()
        #expect(pane.interpret(g) == .pending([g]))
        #expect(pane.interpret(s) == .command(.gitChanges))
        guard case .gitChanges = pane.handle(.gitChanges) else {
            Issue.record("読み込み中にGitの変更を取得できない")
            return
        }
        #expect(pane.interpret(g) == .pending([g]))
        pane.apply(loading.load())
        #expect(pane.interpret(s) == .command(.gitChanges))
    }
}

@Test func gitRootKeyWorksDuringLoadingAndWhenTheListingArrivesBetweenKeys() throws {
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let g = KeyStroke("g")
        let r = KeyStroke("r")
        let loading = try pane.requireReload()
        #expect(pane.interpret(g) == .pending([g]))
        #expect(pane.interpret(r) == .command(.gitRoot))
        guard case .findGitRoot = pane.handle(.gitRoot) else {
            Issue.record("読み込み中にGitの作業ツリーを探せない")
            return
        }
        #expect(pane.interpret(g) == .pending([g]))
        pane.apply(loading.load())
        #expect(pane.interpret(r) == .command(.gitRoot))

        let next = try pane.requireReload()
        #expect(pane.interpret(g) == .pending([g]))
        pane.apply(next.load())
        #expect(pane.interpret(KeyStroke("x")) == .command(.cut))
    }
}

@Test func gitRootDestinationUsesTheNearestWorktreeAndTheChildUnderItsRoot() throws {
    try withFolder { temporaryFolder in
        let folder = temporaryFolder.resolvingSymlinksInPath()
        let outer = folder.appending(path: "outer", directoryHint: .isDirectory)
        let project = outer.appending(path: "project", directoryHint: .isDirectory)
        let inner = project.appending(path: "deps/inner", directoryHint: .isDirectory)
        let sources = inner.appending(path: "sources", directoryHint: .isDirectory)
        let deep = sources.appending(path: "sub/deep", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: deep, withIntermediateDirectories: true)
        try manager.createDirectory(at: outer.appending(component: ".git"), withIntermediateDirectories: false)
        try Data("gitdir: ../metadata\n".utf8).write(to: inner.appending(component: ".git"))

        #expect(GitRootDestination.resolve(from: deep) == .directory(inner, child: sources))
        #expect(GitRootDestination.resolve(from: inner) == .directory(outer, child: project))
        #expect(GitRootDestination.resolve(from: project) == .directory(outer, child: project))
        #expect(GitRootDestination.resolve(from: outer) == .noOuterWorktree)
        #expect(GitRootDestination.resolve(from: folder) == .noWorktree)
    }
}

@Test func gitRootDestinationPrefersTheEnteredPathAndFallsBackToTheSymlinkTarget() throws {
    try withFolder(in: URL(filePath: "/private/tmp", directoryHint: .isDirectory)) { folder in
        let repo = folder.appending(component: "repo", directoryHint: .isDirectory)
        let sources = repo.appending(component: "sources", directoryHint: .isDirectory)
        let deep = sources.appending(component: "deep", directoryHint: .isDirectory)
        let repoLink = folder.appending(component: "repo-link", directoryHint: .isDirectory)
        let innerLink = repo.appending(component: "inner-link", directoryHint: .isDirectory)
        let outsideLink = folder.appending(component: "outside-link", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: deep, withIntermediateDirectories: true)
        try manager.createDirectory(at: repo.appending(component: ".git"), withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: repoLink, withDestinationURL: repo)
        try manager.createSymbolicLink(at: innerLink, withDestinationURL: deep)
        try manager.createSymbolicLink(at: outsideLink, withDestinationURL: deep)

        #expect(GitRootDestination.resolve(from: deep) == .directory(repo, child: sources))
        let linkedSources = repoLink.appending(component: "sources", directoryHint: .isDirectory)
        let linkedDeep = linkedSources.appending(component: "deep", directoryHint: .isDirectory)
        #expect(GitRootDestination.resolve(from: linkedDeep) == .directory(repoLink, child: linkedSources))
        #expect(GitRootDestination.resolve(from: innerLink) == .directory(repo, child: innerLink))
        #expect(GitRootDestination.resolve(from: outsideLink) ==
                .directory(repo.resolvingSymlinksInPath(), child: sources.resolvingSymlinksInPath()))
    }
}

@Test func gitRootDestinationFindsTheOuterWorktreeThroughTheSymlinkTarget() throws {
    try withFolder { temporaryFolder in
        let folder = temporaryFolder.resolvingSymlinksInPath()
        let outer = folder.appending(component: "outer", directoryHint: .isDirectory)
        let project = outer.appending(component: "project", directoryHint: .isDirectory)
        let inner = project.appending(component: "inner", directoryHint: .isDirectory)
        let innerLink = folder.appending(component: "inner-link", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: inner, withIntermediateDirectories: true)
        try manager.createDirectory(at: outer.appending(component: ".git"), withIntermediateDirectories: false)
        try Data("gitdir: ../metadata\n".utf8).write(to: inner.appending(component: ".git"))
        try manager.createSymbolicLink(at: innerLink, withDestinationURL: inner)

        #expect(GitRootDestination.resolve(from: innerLink) == .directory(outer, child: project))
    }
}

@Test func quitKeyClosesOrHidesWhileLoadingAndInSelectionMode() throws {
    try withFolder { root in
        try Data().write(to: root.appending(path: "file"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        try #require(pane.isSelecting)
        _ = try pane.requireReload()
        try #require(pane.isLoading && pane.isSelecting)

        let quit = KeyStroke("q")
        let g = KeyStroke("g")
        #expect(pane.interpret(g) == .pending([g]))
        #expect(pane.pendingKeys.isEmpty)
        try #require(pane.interpret(quit) == .command(.closeOrHide))
        guard case .closeOrHide = pane.handle(.closeOrHide) else {
            Issue.record("読み込み中もペインを閉じるかTSUZURAを隠せる")
            return
        }
        #expect(pane.isSelecting)
        for firstKey in ["g", "y", "d"] {
            #expect(PaneKeys.interpret(quit, after: [KeyStroke(firstKey)], mode: .navigation) == .unhandled)
        }
        #expect(PaneKeys.interpret(quit, after: [], mode: .textEntry) == .unhandled)

        // エディターの ZZ・ZQ と同じ打鍵でも閉じる。
        let z = KeyStroke("z", modifiers: .shift)
        for second in [z, KeyStroke("q", modifiers: .shift)] {
            #expect(pane.interpret(z) == .pending([z]))
            #expect(pane.interpret(second) == .command(.closeOrHide))
            // 2打の間に再読み込みが始まっても、終わっても閉じる。
            for finishes in [false, true] {
                var loaded = PaneState(directory: root, fileSystem: LocalFileSystem())
                loaded.reload()
                #expect(loaded.interpret(z) == .pending([z]))
                let read = try loaded.requireReload()
                if finishes { loaded.apply(read.load()) }
                var cancelled = loaded
                #expect(loaded.interpret(second) == .command(.closeOrHide))
                #expect(cancelled.interpret(quit) == .unhandled && cancelled.pendingKeys.isEmpty)
            }
        }
        #expect(PaneKeys.interpret(quit, after: [z], mode: .navigation) == .unhandled)
        #expect(PaneKeys.interpret(KeyStroke("z"), after: [z], mode: .navigation) == .command(.visitFolder))
        #expect(PaneKeys.interpret(z, after: [z], mode: .textEntry) == .unhandled)
    }
}

@Test func modifiedKeysOnlyMatchTheirExactBinding() {
    let shifted = KeyStroke("g", modifiers: .shift)
    #expect(PaneKeys.interpret(shifted, after: [], mode: .navigation) == .command(.last))
    for modifiers: KeyStroke.Modifiers in [.command, .control] {
        for (letter, command): (String, PaneCommand) in [
            ("o", .back), ("i", .forward), ("\r", .openInSplit(.columns)), ("s", .openInSplit(.rows)),
        ] {
            let key = KeyStroke(letter, modifiers: modifiers)
            #expect(PaneKeys.interpret(key, after: [KeyStroke("g")], mode: .navigation) == .command(command))
            #expect(PaneKeys.interpret(key, after: [], mode: .textEntry) == .unhandled)
        }
    }
    for key in [KeyStroke("q", modifiers: .command), KeyStroke("w", modifiers: .control),
                KeyStroke("s", modifiers: [.command, .shift]), KeyStroke("\r", modifiers: [.command, .control]),
                KeyStroke("g", modifiers: [.shift, .command]), KeyStroke("l", modifiers: .option),
                KeyStroke("\t", modifiers: .control), KeyStroke("o", modifiers: [.shift, .command])] {
        #expect(PaneKeys.interpret(key, after: [], mode: .navigation) == .unhandled)
        #expect(PaneKeys.interpret(key, after: [KeyStroke("g")], mode: .navigation) == .unhandled)
    }
}

@Test func pathEditingKeysWorkWhileLoadingAndInSelectionMode() throws {
    try withFolder { root in
        let file = root.appending(path: "file")
        try Data().write(to: file)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        let selectionKey = KeyStroke("v")
        try #require(pane.interpret(selectionKey) == .command(.toggleSelection))
        _ = pane.handle(.toggleSelection)
        try #require(pane.isSelecting && pane.selectedPaths == [file.path])
        _ = try pane.requireReload()
        try #require(pane.isLoading && pane.isSelecting)
        for (key, command, start): (KeyStroke, PaneCommand, PathEntryStart) in [
            (KeyStroke("l", modifiers: .command), .enterPath, .selectCurrentPath),
            (KeyStroke("i"), .enterEmptyPath, .empty),
            (KeyStroke("a"), .appendPath, .appendToCurrentPath),
        ] {
            #expect(PaneKeys.interpret(key, after: [], mode: .textEntry) == .unhandled)
            #expect(pane.interpret(key) == .command(command))
            guard case .enterPath(let actualStart) = pane.handle(command) else {
                Issue.record("読み込み中もパスを編集できる")
                continue
            }
            #expect(actualStart == start)
        }
    }
}

@Test func selectionSearchAndPreviewBindings() {
    for (key, command): (KeyStroke, PaneCommand) in [
        (KeyStroke("v"), .toggleSelection), (KeyStroke("\u{1b}"), .cancelSelection),
        (KeyStroke("/"), .search), (KeyStroke("?"), .reverseSearch),
        (KeyStroke("n"), .nextMatch), (KeyStroke("n", modifiers: .shift), .previousMatch),
        (KeyStroke("."), .toggleHidden), (KeyStroke("p", modifiers: .shift), .togglePreview),
    ] {
        #expect(PaneKeys.interpret(key, after: [], mode: .navigation) == .command(command))
        #expect(PaneKeys.interpret(key, after: [], mode: .textEntry) == .unhandled)
    }
}

@Test func listFileShortcutsMatchVimCommands() {
    for (key, command): (KeyStroke, PaneCommand) in [
        (KeyStroke("c", modifiers: .command), .copy), (KeyStroke("x", modifiers: .command), .cut),
        (KeyStroke("v", modifiers: .command), .paste), (KeyStroke("z", modifiers: .command), .undo),
        (KeyStroke("z", modifiers: [.command, .shift]), .redo),
        (KeyStroke("n", modifiers: [.command, .shift]), .createFolder),
        (KeyStroke("\u{7f}", modifiers: .command), .trash), (KeyStroke("\u{f705}"), .rename),
    ] {
        for selecting in [false, true] {
            #expect(PaneKeys.interpret(key, after: [], mode: .navigation, isSelecting: selecting) == .command(command))
            #expect(PaneKeys.interpret(key, after: [], mode: .textEntry, isSelecting: selecting) == .unhandled)
        }
    }
    #expect(PaneKeys.interpret(KeyStroke("\u{7f}"), after: [], mode: .navigation) == .unhandled)
    #expect(PaneKeys.interpret(KeyStroke("n", modifiers: .command), after: [], mode: .navigation) == .unhandled)
    #expect(PaneKeys.interpret(KeyStroke("o"), after: [], mode: .navigation) == .command(.create))
}

@Test func listSelectionKeysShareRangesWithVisualMode() throws {
    for (key, command): (KeyStroke, PaneCommand) in [
        (KeyStroke("\u{f700}", modifiers: .shift), .extendUp),
        (KeyStroke("\u{f701}", modifiers: .shift), .extendDown),
        (KeyStroke("a", modifiers: .command), .selectAll),
    ] {
        #expect(PaneKeys.interpret(key, after: [], mode: .navigation) == .command(command))
        #expect(PaneKeys.interpret(key, after: [], mode: .textEntry) == .unhandled)
    }
    try withFolder { root in
        for i in 0..<9 { try Data().write(to: root.appending(component: "\(i)")) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        let paths = pane.entries.map(\.path)
        for _ in 0..<3 { _ = pane.handle(.extendDown) }
        _ = pane.handle(.down)
        #expect(pane.cursorIndex == 4 && pane.selectedPaths == Set(paths[0...3]))
        pane.placeCursor(at: 6)
        _ = pane.handle(.extendUp)
        pane.reload()
        pane.extendSelection(to: 8)
        #expect(pane.selectedPaths == Set(paths[0...3] + paths[6...8]))
        pane.jump(to: 4)
        _ = pane.handle(.extendDown)
        #expect(pane.selectedPaths == Set(paths))
        pane.toggleRow(at: 2)
        _ = pane.handle(.first)
        #expect(pane.selectedPaths == Set(paths).subtracting([paths[2]]))
        _ = pane.handle(.cancelSelection)
        _ = pane.handle(.toggleSelection)
        pane.extendSelection(to: 4)
        _ = pane.handle(.extendUp)
        _ = pane.handle(.up)
        #expect(pane.selectedPaths == Set(paths[0...2]))
        _ = pane.handle(.selectAll)
        #expect(pane.cursorIndex == 2)
        _ = pane.handle(.first)
        #expect(pane.selectedPaths == Set(paths))
        let read = try pane.requireReload()
        pane.toggleRow(at: 0)
        _ = pane.handle(.extendDown)
        #expect(pane.cursorIndex == 0 && pane.selectedPaths == Set(paths))
        pane.apply(read.load())
    }
}

@Test func listSelectionReloadEndsShiftOnlyWhenCursorChangesItem() throws {
    try withFolder { root in
        for i in 1...7 { try Data().write(to: root.appending(component: "\(i)")) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        pane.extendSelection(to: 3)
        try Data().write(to: root.appending(component: "0"))
        pane.reload()
        _ = pane.handle(.extendUp)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["1", "2", "3"])
        try FileManager.default.removeItem(at: root.appending(component: "3"))
        pane.reload()
        _ = pane.handle(.extendUp)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["1", "2", "4"])
        _ = pane.handle(.cancelSelection)
        _ = pane.handle(.toggleSelection)
        let reload = pane.beginReload(preferredPath: root.appending(component: "6").path)
        let request = try #require(reload)
        pane.apply(request.load())
        _ = pane.handle(.extendDown)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["2", "4", "5", "6", "7"])
    }
}

@Test func listSelectionSearchCommitsOnlyTheShiftOriginThatMoved() throws {
    try withFolder { root in
        for i in 0..<6 { try Data().write(to: root.appending(component: "\(i)")) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.extendDown)
        _ = pane.handle(.search)
        _ = pane.updateSearch("4")
        pane.finishSearch(committing: nil)
        _ = pane.handle(.extendDown)
        #expect(pane.selectedPaths.count == 3)
        _ = pane.handle(.search)
        _ = pane.updateSearch("4")
        pane.finishSearch(committing: "4")
        _ = pane.handle(.extendDown)
        #expect(pane.selectedPaths == Set(pane.entries.map(\.path)).subtracting([pane.entries[3].path]))
    }
}

@Test func visualSelectionFollowsAnchorAndEndsBeforeOperations() throws {
    try withFolder { root in
        for name in ["a", "b", "c", "d"] { try Data().write(to: root.appending(path: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        pane.placeCursor(at: 2)
        _ = pane.handle(.toggleSelection)
        #expect(pane.isSelecting && pane.selectedPaths == [pane.entries[2].path])
        _ = pane.handle(.first)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["a", "b", "c"])
        _ = pane.handle(.last)
        let y = KeyStroke("y")
        guard case .command(let copy) = pane.interpret(y),
              case .copy(let copied) = pane.handle(copy) else { Issue.record("コピー対象がない"); return }
        #expect(copied.map(\.url.lastPathComponent) == ["c", "d"])
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
        #expect(pane.interpret(y) == .pending([y]))
        _ = pane.interpret(KeyStroke("\u{1b}"))
        #expect(pane.pendingKeys.isEmpty)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.up)
        let d = KeyStroke("d")
        guard case .command(let delete) = pane.interpret(d),
              case .trash(let trash) = pane.handle(delete) else { Issue.record("ゴミ箱の対象がない"); return }
        #expect(trash.map(\.url.lastPathComponent) == ["c", "d"])
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
        #expect(pane.interpret(d) == .pending([d]))
        _ = pane.interpret(KeyStroke("\u{1b}"))
        #expect(pane.pendingKeys.isEmpty)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.down)
        guard case .cut(let cut) = pane.handle(.cut) else { Issue.record("切り取り対象がない"); return }
        #expect(cut.map(\.url.lastPathComponent) == ["c", "d"])
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.cancelSelection)
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
    }
}

@Test func selectionRetainsSeparateRangesAndShrinksOnlyTheCurrentRange() throws {
    try withFolder { root in
        for name in ["a", "b", "c", "d", "e"] { try Data().write(to: root.appending(component: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.down)
        _ = pane.handle(.toggleSelection)
        pane.placeCursor(at: 3)
        #expect(pane.isSelecting && pane.targets().map(\.url.lastPathComponent) == ["a", "b"])
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.first)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["a", "b", "c", "d"])
        _ = pane.handle(.last)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["a", "b", "d", "e"])

        try Data([1]).write(to: root.appending(component: "a"), options: .atomic)
        pane.reload()
        _ = pane.handle(.up)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["b", "d"])
        try FileManager.default.removeItem(at: root.appending(component: "d"))
        pane.reload()
        _ = pane.handle(.first)
        #expect(pane.previewEntry?.name == "a" && pane.isSelecting && pane.targets().map(\.url.lastPathComponent) == ["b"])

        _ = try pane.requireReload()
        _ = pane.handle(.cancelSelection)
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
    }
}

@Test(arguments: ["y", "x", "d"])
func retainedSelectionUsesSingleKeyFileOperations(key: String) throws {
    try withFolder { root in
        for name in ["a", "b", "c"] { try Data().write(to: root.appending(component: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.down)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.last)
        guard case .command(let command) = pane.interpret(KeyStroke(key)) else {
            Issue.record("選択を残した状態でファイル操作を実行できない")
            return
        }
        let files: [FileReference]
        switch (key, pane.handle(command)) {
        case ("y", .copy(let copied)): files = copied
        case ("x", .cut(let cut)): files = cut
        case ("d", .trash(let trashed)): files = trashed
        default: Issue.record("対応するファイル操作が実行されない"); return
        }
        #expect(files.map(\.url.lastPathComponent) == ["a", "b"])
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
    }
}

@Test func retainedSelectionPrunesChangedItemsAndAsksToReselectBeforeTrash() throws {
    try withFolder { root in
        let a = root.appending(component: "a")
        let b = root.appending(component: "b")
        let c = root.appending(component: "c")
        for item in [a, b, c] { try Data().write(to: item) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.down)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.last)

        try FileManager.default.removeItem(at: a)
        pane.reload()
        #expect(pane.isSelecting && pane.cursorPath == c.path && pane.selectedPaths == [b.path])
        try Data([1]).write(to: b, options: .atomic)
        pane.reload()
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
        let d = KeyStroke("d")
        try #require(pane.interpret(d) == .command(.trash))
        guard case .targetsChanged(["b"]) = pane.handle(.trash) else {
            Issue.record("消えた選択の代わりにカーソル行をゴミ箱へ移そうとした")
            return
        }
        pane.placeCursor(at: 1)
        #expect(pane.interpret(d) == .pending([d]))
    }
}

@Test func visualSelectionSurvivesOnlyForOriginalItemsAndClearsOnNavigation() throws {
    try withFolder { root in
        let folder = root.appending(path: "child")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = root.appending(path: "a")
        try Data([1]).write(to: file)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.last)
        try Data([2]).write(to: file, options: .atomic)
        pane.reload()
        #expect(pane.isSelecting && pane.selectedPaths == [folder.path])
        _ = pane.handle(.first)
        _ = pane.perform(.open)
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
        try Data().write(to: folder.appending(path: "inside"))
        pane.reload()
        _ = pane.handle(.toggleSelection)
        _ = pane.perform(.parent)
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
    }
}

@Test func nameMatchRangesUseTheOriginalUnicodeSpelling() {
    let name = "📁が-か\u{3099}"
    var matches: [NSRange] = []
    name.forEachNameMatch("が") { matches.append($0) }
    #expect(matches == [NSRange(location: 2, length: 1), NSRange(location: 4, length: 2)])
}

@Test func searchWrapsBothWaysAndCancelRestoresCursorAndTerm() throws {
    try withFolder { root in
        let folder = root.appending(path: "child")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["a-が.TxT", "b", "c-が.txt"] { try Data().write(to: root.appending(path: name)) }
        try Data().write(to: folder.appending(path: "x-が.txt"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.last)
        let last = pane.cursorPath
        let query = "か\u{3099}.TXT"
        _ = pane.handle(.search)
        let key = pane.interpret(KeyStroke("j"))
        #expect(key == .unhandled)
        let matched = pane.updateSearch(query)
        #expect(matched && pane.cursorPath == last)
        pane.finishSearch(committing: query)
        _ = pane.handle(.nextMatch)
        #expect(pane.previewEntry?.name == "a-が.TxT")
        _ = pane.handle(.previousMatch)
        #expect(pane.cursorPath == last)
        _ = pane.handle(.search)
        let wrapped = pane.updateSearch("b")
        #expect(wrapped && pane.previewEntry?.name == "b")
        let missing = pane.updateSearch("zz")
        #expect(!missing && pane.previewEntry?.name == "b")
        pane.finishSearch(committing: nil)
        #expect(pane.cursorPath == last && pane.searchTerm == query)
        _ = pane.handle(.first)
        _ = pane.perform(.open)
        _ = pane.handle(.nextMatch)
        #expect(pane.previewEntry?.name == "x-が.txt" && pane.searchTerm == query)
        _ = pane.handle(.search)
        pane.finishSearch(committing: "zz")
        guard case .noMatch = pane.handle(.previousMatch) else { Issue.record("不一致の通知がない"); return }
    }
}

@Test(arguments: [("e-match", "c-match"), ("a-match", "e-match")])
func reverseSearchStartsAboveItsOriginAndWraps(origin: String, match: String) throws {
    try withFolder { root in
        for name in ["a-match", "b-other", "c-match", "d-other", "e-match"] {
            try Data().write(to: root.appending(component: name))
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        pane.placeCursor(at: try #require(pane.entries.firstIndex { $0.name == origin }))
        guard case .search(.backward) = pane.handle(.reverseSearch) else {
            Issue.record("逆方向の検索を始められませんでした")
            return
        }
        let prefixMatched = pane.updateSearch("mat")
        #expect(prefixMatched && pane.previewEntry?.name == match)
        let matched = pane.updateSearch("match")
        #expect(matched && pane.previewEntry?.name == match)
        pane.finishSearch(committing: nil)
        #expect(pane.previewEntry?.name == origin && pane.inputMode == .navigation)
    }
}

@Test func confirmedReverseSearchKeepsItsDirectionAfterCancellationAndFolderNavigation() throws {
    try withFolder { root in
        let folder = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["a-match", "c-match", "d-other"] { try Data().write(to: root.appending(component: name)) }
        for name in ["a-match", "m-other", "z-match"] { try Data().write(to: folder.appending(component: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.last)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.reverseSearch)
        let matched = pane.updateSearch("match")
        #expect(matched)
        pane.finishSearch(committing: "match")
        #expect(pane.previewEntry?.name == "c-match" && pane.isSelecting)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["c-match", "d-other"])

        _ = pane.handle(.nextMatch)
        #expect(pane.previewEntry?.name == "a-match")
        _ = pane.handle(.previousMatch)
        #expect(pane.previewEntry?.name == "c-match")

        _ = pane.handle(.search)
        let forwardMatched = pane.updateSearch("other")
        #expect(forwardMatched)
        pane.finishSearch(committing: nil)
        #expect(pane.previewEntry?.name == "c-match")
        _ = pane.handle(.nextMatch)
        #expect(pane.previewEntry?.name == "a-match")

        _ = pane.handle(.first)
        _ = pane.perform(.open)
        try #require(pane.directory.path == folder.path && !pane.isSelecting)
        pane.placeCursor(at: 1)
        _ = pane.handle(.nextMatch)
        #expect(pane.previewEntry?.name == "a-match")
        _ = pane.handle(.previousMatch)
        #expect(pane.previewEntry?.name == "z-match")
    }
}

@Test func togglingDotFilesPrunesSelectionAndPreviewTracksLoadedCursor() throws {
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        #expect(pane.previewEntry == nil)
        for name in [".a", "b"] { try Data().write(to: root.appending(path: name)) }
        pane.reload()
        _ = pane.handle(.last)
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.first)
        #expect(pane.previewEntry?.name == ".a")
        guard case .read(let read) = pane.handle(.toggleHidden) else { Issue.record("再読込されない"); return }
        #expect(!pane.showsHiddenFiles && pane.previewEntry?.name == ".a")
        pane.apply(read.load())
        #expect(pane.previewEntry?.name == "b" && pane.selectedPaths == [root.appending(path: "b").path])
        _ = pane.perform(.toggleHidden)
        #expect(pane.previewEntry?.name == "b" && pane.selectedPaths.count == 1)
        try FileManager.default.removeItem(at: root)
        pane.reload()
        #expect(pane.readError != nil && pane.previewEntry == nil)
    }
}

@Test(arguments: [false, true])
func hidingCursorOrEntireSelectionAllowsOperationsOnVisibleNeighbor(selected: Bool) throws {
    try withFolder { root in
        for name in [".foo", ".bar", "visible"] { try Data().write(to: root.appending(path: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        if selected {
            _ = pane.handle(.toggleSelection)
            _ = pane.handle(.down)
        }
        _ = pane.perform(.toggleHidden)
        #expect(pane.selectedPaths.isEmpty)
        guard case .trash(let trash) = pane.handle(.trash), case .copy(let copy) = pane.handle(.copy) else {
            Issue.record("非表示にした項目が次の操作を妨げた"); return
        }
        #expect(trash.map(\.url.lastPathComponent) == ["visible"])
        #expect(copy.map(\.url.lastPathComponent) == ["visible"])
    }
}

@Test(arguments: [false, true], ["", "不一致"])
func confirmingSearchWithoutMovingKeepsTrashGuard(lostSelection: Bool, query: String) throws {
    try withFolder { root in
        for name in ["a", "b"] { try Data().write(to: root.appending(path: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        let removed = root.appending(path: lostSelection ? "b" : "a")
        if lostSelection { pane.setSelected(true, path: removed.path) }
        try FileManager.default.removeItem(at: removed)
        pane.reload()
        let origin = pane.cursorPath
        _ = pane.handle(.search)
        _ = pane.updateSearch(query)
        pane.finishSearch(committing: query)
        pane.reload()
        #expect(pane.cursorPath == origin)
        guard case .targetsChanged(let names) = pane.handle(.trash) else {
            Issue.record("カーソルが動いていない検索で別の行にddが効いた"); return
        }
        #expect(names == [removed.lastPathComponent])
    }
}

@Test func confirmingMissingMatchSelectsThroughLastIncrementalMatch() throws {
    try withFolder { root in
        for name in ["a", "b", "c"] { try Data().write(to: root.appending(path: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.toggleSelection)
        _ = pane.handle(.search)
        _ = pane.updateSearch("c")
        _ = pane.updateSearch("cx")
        pane.finishSearch(committing: "cx")
        #expect(pane.cursorIndex == 2 && pane.isSelecting)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["a", "b", "c"])
    }
}

@Test func sameDirectoryReloadKeepsPreviewUntilNavigation() throws {
    try withFolder { root in
        try FileManager.default.createDirectory(at: root.appending(path: "child"), withIntermediateDirectories: false)
        try Data().write(to: root.appending(path: "a.txt"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.last)
        let original = try #require(pane.previewEntry)
        #expect(original.contentType != nil)
        let refresh = try pane.requireReload()
        #expect(pane.previewEntry?.isSameItem(as: original) == true)
        pane.apply(refresh.load())
        #expect(pane.previewEntry?.isSameItem(as: original) == true)
        _ = pane.handle(.first)
        guard case .read(let move) = pane.handle(.open) else { Issue.record("フォルダへ移動できない"); return }
        #expect(pane.previewEntry == nil)
        pane.apply(move.load())
        #expect(pane.previewEntry == nil)
    }
}

@Test func listsFoldersFirstAndSortsNamesNaturally() throws {
    try withFolder { root in
        for name in ["folder10", "folder2"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
        }
        for name in ["file10", "file2", ".hidden"] {
            try Data([1, 2, 3]).write(to: root.appending(path: name))
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        #expect(pane.entries.map(\.name) == ["folder2", "folder10", ".hidden", "file2", "file10"])
        #expect(pane.entries.first?.size == nil)
        #expect(pane.entries.last?.size == 3)
        #expect(pane.entries.last?.modificationDate != nil)
        pane.showsHiddenFiles = false
        pane.reload()
        #expect(!pane.entries.contains { $0.name == ".hidden" })
    }
}

@Test func reloadFollowsPathAndFallsBackToNearestRow() throws {
    try withFolder { root in
        for name in ["b", "c", "d"] { try Data().write(to: root.appending(path: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.down)
        let file = root.appending(path: "c")
        #expect(pane.cursorPath == file.path)
        try Data().write(to: root.appending(path: "a"))
        pane.reload()
        #expect(pane.cursorIndex == 2)
        #expect(pane.cursorPath == file.path)
        try FileManager.default.removeItem(at: file)
        pane.reload()
        #expect(pane.cursorPath == root.appending(path: "d").path)
        try FileManager.default.removeItem(at: root.appending(path: "d"))
        pane.reload()
        #expect(pane.cursorPath == root.appending(path: "b").path)
    }
}

@Test func detectsReplacementAtSamePath() throws {
    try withFolder { root in
        let file = root.appending(path: "same")
        try Data([1]).write(to: file)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        let original = try #require(pane.entries.first)
        pane.setSelected(true, path: file.path)
        pane.reload()
        let unchanged = try #require(pane.entries.first)
        #expect(original.isSameItem(as: unchanged))
        #expect(pane.selectedPaths == [file.path])
        try Data([1]).write(to: file, options: .atomic)
        pane.reload()
        let replacement = try #require(pane.entries.first)
        #expect(original.path == replacement.path)
        #expect(!original.isSameItem(as: replacement))
        #expect(pane.selectedPaths.isEmpty)
        #expect(pane.cursorPath == file.path)
    }
}

@Test func packagesAndLinksToPackagesOpenAsFiles() throws {
    try withFolder { root in
        let manager = FileManager.default
        for name in ["Sample.app", "Text.rtfd", "ZFolder"] {
            try manager.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
        }
        try manager.createSymbolicLink(at: root.appending(path: "AppLink"), withDestinationURL: root.appending(path: "Sample.app"))
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        #expect(pane.entries.map(\.name) == ["ZFolder", "AppLink", "Sample.app", "Text.rtfd"])
        for (index, entry) in pane.entries.enumerated() where entry.name != "ZFolder" {
            pane.placeCursor(at: index)
            #expect(!entry.isDirectory)
            #expect(pane.perform(.enterFolder) == nil)
            #expect(pane.perform(.open)?.path == entry.path)
            #expect(pane.directory.path == root.path)
        }
    }
}

@Test func previewEntryKeepsThePathOfALinkToAFolder() throws {
    try withFolder { root in
        let folder = root.appending(component: "folder", directoryHint: .isDirectory)
        let link = root.appending(component: "alias", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let entry = try #require(LocalFileSystem().previewEntry(at: link))
        #expect(entry.path == link.path && entry.isDirectory && entry.isSymbolicLink)
    }
}

@Test func previewEntryTreatsAPackageAsAFile() throws {
    try withFolder { root in
        let package = root.appending(component: "Sample.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        let entry = try #require(LocalFileSystem().previewEntry(at: package))
        #expect(entry.path == package.path && !entry.isDirectory)
        #expect(entry.contentType != nil && entry.modificationDate != nil)
    }
}

@Test func previewEntryReturnsNilForAMissingPath() throws {
    try withFolder { root in
        let missing = root.appending(component: "missing.txt", directoryHint: .notDirectory)
        #expect(LocalFileSystem().previewEntry(at: missing) == nil)
    }
}

@Test func onlyNewestReadCanChangePane() throws {
    try withFolder { root in
        let child = root.appending(path: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "file"))
        var pane = PaneState(directory: child, fileSystem: LocalFileSystem())
        pane.reload()
        let old = try pane.requireReload()
        #expect(pane.perform(.open) == nil)
        pane.setSelected(true, path: child.appending(path: "file").path)
        #expect(pane.selectedPaths.isEmpty)
        guard case .command(let command) = pane.interpret(KeyStroke("-")),
              case .read(let parent) = pane.handle(command) else {
            Issue.record("読み込み中も-で親へ移動できる"); return
        }
        let acceptedOld = pane.apply(old.load())
        #expect(!acceptedOld)
        #expect(pane.isLoading)
        let acceptedParent = pane.apply(parent.load())
        #expect(acceptedParent)
        let acceptedLate = pane.apply(old.load())
        #expect(!acceptedLate)
        #expect(!pane.isLoading)
        #expect(pane.directory.path == root.path)
        #expect(pane.cursorPath == child.path)
    }
}

@Test func repeatedReloadsSharePendingReadUntilItFinishes() throws {
    try withFolder { root in
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        let request = try pane.requireReload()
        #expect(pane.beginReload() == nil)
        #expect(pane.beginReload() == nil)
        pane.apply(request.load())
        #expect(!pane.isLoading)
        #expect(pane.beginReload() != nil)
    }
}

@Test func readErrorDistinguishesAccessDenialFromOtherFailures() {
    let cocoaDenied = CocoaError(.fileReadNoPermission)
    let posixDenied = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
    let notPermitted = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
    func cocoaWrapping(_ cause: NSError) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: cocoaDenied.code.rawValue, userInfo: [NSUnderlyingErrorKey: cause])
    }
    for error in [notPermitted, cocoaWrapping(notPermitted)] {
        #expect(DirectoryReadError(error) == .permissionDenied)
    }
    #expect(DirectoryReadError.permissionDenied.message ==
            "このフォルダは読めません。\nシステム設定の「プライバシーとセキュリティ」で許可できます。")
    for error in [posixDenied, cocoaWrapping(posixDenied), cocoaDenied as NSError,
                  CocoaError(.fileReadNoSuchFile) as NSError, NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))] {
        let failure = DirectoryReadError(error)
        #expect(failure == .other(error.localizedDescription))
        #expect(failure.message == "このフォルダは読めません。\n" + error.localizedDescription)
    }
}

@Test func readErrorUsesDeepestPOSIXCode() {
    func nested(_ outer: Int32, _ inner: Int32) -> NSError {
        let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(inner))
        return NSError(domain: NSPOSIXErrorDomain, code: Int(outer), userInfo: [NSUnderlyingErrorKey: cause])
    }
    let filePermissions = nested(EPERM, EACCES)
    #expect(DirectoryReadError(filePermissions) == .other(filePermissions.localizedDescription))
    #expect(DirectoryReadError(nested(EACCES, EPERM)) == .permissionDenied)
}

@Test @MainActor func directoryReadLeavesMainThread() async throws {
    struct ThreadCheckingFileSystem: DirectoryReading {
        func isMissingDirectory(_ url: URL) -> Bool {
            #expect(!Thread.isMainThread)
            return false
        }

        func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry] {
            #expect(!Thread.isMainThread)
            return []
        }
    }
    let home = FileManager.default.temporaryDirectory
    let request = DirectoryRead(directory: home, startupFallback: home, showsHiddenFiles: true,
                                preferredPath: nil, fallbackIndex: 0, fileSystem: ThreadCheckingFileSystem())
    let snapshot = await request.loadInBackground()
    #expect(snapshot.error == nil)
    let visit = DirectoryVisit(directory: home, cursorPath: nil, standardCursorIndex: 0, cursorEntry: nil,
                               changedCursorName: nil, lostSelectionNames: [])
    let history = DirectoryHistoryRead(visits: [visit],
                                       showsHiddenFiles: true, fileSystem: ThreadCheckingFileSystem())
    let historySnapshot = await history.loadInBackground()
    #expect(historySnapshot.destination?.listing.error == nil)
    #expect(historySnapshot.destination?.listing.directory == home)
}

@Test func canonicallyEquivalentNamesDoNotShareSelection() throws {
    try withFolder { root in
        let url = root.appending(path: "\u{00E9}")
        try Data().write(to: url)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        let entry = try #require(pane.entries.first)
        pane.setSelected(true, path: entry.path)
        let otherURL = root.appending(path: "e\u{0301}")
        let other = FileEntry(url: otherURL, isDirectory: false, values: nil)
        #expect(entry.path == other.path)
        // APFSでは同時に作れないため、異なる正規化の名前を返すボリュームの列挙結果を渡す。
        let request = try pane.requireReload()
        pane.apply(.init(requestID: request.id, directory: root, rows: [entry, other], error: nil))
        #expect(pane.selectedPaths.isEmpty)
        pane.setSelected(true, path: other.path)
        #expect(pane.selectedPaths.isEmpty)
        let plain = FileEntry(url: root.appending(component: "z"), isDirectory: false, values: nil)
        let next = try pane.requireReload()
        pane.apply(.init(requestID: next.id, directory: root, rows: [entry, other, plain], error: nil))
        let index = try #require(pane.entries.firstIndex { $0.path == plain.path })
        pane.placeCursor(at: index == 0 ? 1 : 0)
        pane.extendSelection(to: index)
        #expect(pane.cursorIndex == index && !pane.isSelecting)
    }
}

@Test func restoringFallsBackToTheNearestRemainingFolder() throws {
    try withFolder { root in
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let folder = root.appending(path: "work/saved", directoryHint: .isDirectory)
        let work = folder.deletingLastPathComponent()
        let file = work.appending(path: "plain")
        for url in [home, folder] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try Data().write(to: file)
        // 最後の2つはルートしか残らない。`..` を含む壊れた保存でも、親をたどる処理が終わる。
        for (saved, expected) in [
            (folder.path, folder), (folder.path + "/a/b/c", folder), (work.path + "/missing", work), (file.path, work), ("/", URL(filePath: "/")),
            ("/tsuzura-missing/a/b", home), ("/tsuzura-missing/../../..", home),
        ] {
            var pane = PaneState(restoring: .init(path: saved, sortOrder: .newestFirst), home: home, fileSystem: LocalFileSystem())
            pane.reload()
            #expect(pane.directory.path == expected.path, "\(saved)")
            #expect(pane.readError == nil)
            // 代わりに開いた親フォルダへは並び順を引き継がない。
            #expect(pane.sortOrder == (saved == expected.path ? .newestFirst : .standard), "\(saved)")
            // 代わりに開いた場所も訪問に数えない。そのあとの移動は数える。
            #expect(pane.takeVisitedPath() == nil, "\(saved)")
            pane.reload()
            #expect(pane.takeVisitedPath() == nil, "\(saved)")
            let next = home == expected ? work : home
            let request = pane.navigate(to: .directory(next))
            pane.apply(request.load())
            #expect(pane.takeVisitedPath() == next.path, "\(saved)")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        var denied = PaneState(restoring: .init(path: folder.path), home: home, fileSystem: LocalFileSystem())
        denied.reload()
        #expect(denied.directory.path == folder.path)
        #expect(denied.readError != nil)
    }
}

@Test func restoringKeepsTheRowsWithoutCountingAVisit() throws {
    try withFolder { root in
        for (index, name) in ["a", "b", ".c"].enumerated() {
            let file = root.appending(path: name)
            try Data().write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index) * 100)], ofItemAtPath: file.path)
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.toggleHidden)
        _ = pane.handle(.sort(.newestFirst))
        _ = pane.perform(.first)
        let saved = pane.saved
        #expect(saved == .init(path: root.path, cursorPath: root.appending(path: "b").path,
                               sortOrder: .newestFirst, showsHiddenFiles: false))
        var restored = PaneState(restoring: saved, home: root, fileSystem: LocalFileSystem())
        // 一度も表示しないまま終了しても、前回の状態を残す。
        #expect(restored.saved == saved)
        let request = try restored.requireReload()
        #expect(restored.saved == saved)
        restored.apply(request.load())
        #expect(restored.entries.map(\.name) == ["b", "a"] && restored.saved == saved)
        #expect(restored.takeVisitedPath() == nil)
    }
}

@Test func parentRestoresChildAndOpenReturnsFile() throws {
    try withFolder { root in
        let child = root.appending(path: "second", directoryHint: .isDirectory)
        let file = child.appending(path: "note.txt")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: root.appending(path: "first"), withIntermediateDirectories: false)
        try Data().write(to: file)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.last)
        _ = pane.perform(.open)
        #expect(pane.directory.path == child.path)
        #expect(pane.perform(.open)?.path == file.path)
        _ = pane.perform(.parent)
        #expect(pane.directory.path == root.path)
        #expect(pane.cursorPath == child.path)
        #expect(pane.cursorIndex == 1)
    }
}

@Test func historyRestoresCursorClearsSelectionAndFollowsNewBranch() throws {
    #expect(!PaneState(directory: URL(filePath: "/"), fileSystem: LocalFileSystem()).canGoToParent)
    try withFolder { root in
        let manager = FileManager.default
        let first = root.appending(component: "first", directoryHint: .isDirectory)
        let second = root.appending(component: "second", directoryHint: .isDirectory)
        for folder in [first, second] { try manager.createDirectory(at: folder, withIntermediateDirectories: false) }
        for name in ["b", "c", "d"] { try Data().write(to: second.appending(component: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        #expect(!pane.canGoBack && !pane.canGoForward && pane.canGoToParent)
        pane.placeCursor(at: 1)
        _ = pane.perform(.open)
        pane.placeCursor(at: 1)
        let previousCursor = pane.cursorPath
        _ = pane.perform(.parent)
        _ = pane.handle(.toggleSelection)
        try Data().write(to: second.appending(component: "a"))
        pane.goBack()
        #expect(pane.directory.path == second.path)
        #expect(pane.cursorPath == previousCursor && pane.cursorIndex == 2)
        #expect(!pane.isSelecting && pane.selectedPaths.isEmpty)
        pane.goBack()
        #expect(pane.directory.path == root.path && pane.cursorPath == second.path)
        #expect(!pane.canGoBack && pane.canGoForward)
        pane.followHistory(.forward)
        #expect(pane.directory.path == second.path && pane.cursorPath == previousCursor && pane.cursorIndex == 2)
        #expect(pane.canGoBack && pane.canGoForward)
        pane.followHistory(.forward)
        #expect(pane.directory.path == root.path && pane.cursorPath == second.path)
        #expect(pane.canGoBack && !pane.canGoForward)
        guard case .noNextDirectory = pane.handle(.forward) else { Issue.record("最後の履歴から先へ進めた"); return }
        pane.goBack()
        pane.goBack()
        pane.placeCursor(at: 0)
        _ = pane.perform(.open)
        #expect(pane.directory.path == first.path)
        guard case .noNextDirectory = pane.handle(.forward) else { Issue.record("新しい移動の後も進む履歴が残った"); return }
        pane.goBack()
        #expect(pane.directory.path == root.path && pane.cursorPath == first.path)
        guard case .noPreviousDirectory = pane.handle(.back) else { Issue.record("古い履歴が残っている"); return }
    }
}

@Test func forwardHistorySkipsDeletedFoldersAndProtectsTheNearestRemainingRow() throws {
    try withFolder { root in
        let manager = FileManager.default
        let gone = root.appending(component: "gone", directoryHint: .isDirectory)
        let stay = root.appending(component: "stay", directoryHint: .isDirectory)
        for folder in [gone, stay] { try manager.createDirectory(at: folder, withIntermediateDirectories: false) }
        for name in ["a", "b", "c"] { try Data().write(to: stay.appending(component: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        for folder in [gone, stay] {
            let request = pane.navigate(to: .directory(folder))
            pane.apply(request.load())
        }
        pane.placeCursor(at: 1)
        pane.goBack()
        pane.goBack()
        try manager.removeItem(at: gone)
        try manager.removeItem(at: stay.appending(component: "b"))

        pane.followHistory(.forward)
        #expect(pane.directory.path == stay.path && pane.previewEntry?.name == "c" && pane.cursorIndex == 1)
        guard case .targetsChanged(let names) = pane.handle(.trash) else { Issue.record("進んだ先で近くの行にddが効いた"); return }
        #expect(names == ["b"])
        guard case .noNextDirectory = pane.handle(.forward) else { Issue.record("消えたフォルダが履歴に残った"); return }
    }
}

@Test func historySkipsDeletedFolderAndBlocksTrashOnNearestRemainingRow() throws {
    try withFolder { root in
        let manager = FileManager.default
        let gone = root.appending(component: "gone", directoryHint: .isDirectory)
        let stay = root.appending(component: "stay", directoryHint: .isDirectory)
        for name in ["a", "gone", "stay", "z"] {
            try manager.createDirectory(at: root.appending(component: name), withIntermediateDirectories: false)
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        pane.placeCursor(at: 1)
        _ = pane.perform(.open)
        _ = pane.perform(.parent)
        pane.placeCursor(at: 2)
        _ = pane.perform(.open)
        try manager.removeItem(at: gone)
        pane.goBack()
        #expect(pane.directory.path == root.path && pane.cursorPath == stay.path)
        pane.goBack()
        #expect(pane.directory.path == root.path && pane.cursorPath == stay.path && pane.cursorIndex == 1)
        guard case .targetsChanged(let names) = pane.handle(.trash) else {
            Issue.record("履歴から戻った先で近くの行にddが効いた"); return
        }
        #expect(names == [gone.lastPathComponent])
    }
}

@Test(arguments: [false, true], [PaneCommand.parent, .open])
func historyRestoresPendingTrashGuard(lostSelection: Bool, departure: PaneCommand) throws {
    try withFolder { root in
        let manager = FileManager.default
        let folder = root.appending(component: "folder", directoryHint: .isDirectory)
        let child = folder.appending(component: "child", directoryHint: .isDirectory)
        let removed = folder.appending(component: "removed.txt", directoryHint: .notDirectory)
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        try Data().write(to: removed)
        var pane = PaneState(directory: folder, fileSystem: LocalFileSystem())
        pane.reload()
        if lostSelection {
            pane.setSelected(true, path: removed.path)
        } else {
            pane.placeCursor(at: 1)
        }
        try manager.removeItem(at: removed)
        pane.reload()
        #expect(pane.cursorPath == child.path && pane.selectedPaths.isEmpty)
        guard case .targetsChanged(let before) = pane.handle(.trash) else {
            Issue.record("離れる前にddが止まらなかった"); return
        }
        #expect(before == [removed.lastPathComponent])

        _ = pane.perform(departure)
        pane.goBack()
        #expect(pane.directory.path == folder.path && pane.cursorPath == child.path)
        guard case .targetsChanged(let after) = pane.handle(.trash) else {
            Issue.record("履歴から戻ったらddが効いた"); return
        }
        #expect(after == before)

        pane.placeCursor(at: 0)
        guard case .trash(let targets) = pane.handle(.trash) else {
            Issue.record("行を選び直してもddが止まった"); return
        }
        #expect(targets.map(\.url.path) == [child.path])
    }
}

@Test func missingHistoryKeepsCurrentFolderAndSelection() throws {
    try withFolder { root in
        let gone = root.appending(component: "gone", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: gone, withIntermediateDirectories: false)
        try Data().write(to: root.appending(component: "note.txt"))
        var pane = PaneState(directory: gone, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.parent)
        pane.placeCursor(at: 1)
        _ = pane.handle(.toggleSelection)
        let selection = pane.selectedPaths
        try manager.removeItem(at: gone)
        guard case .readHistory(let request) = pane.handle(.back),
              case .some(.noPreviousDirectory) = pane.apply(request.load()) else {
            Issue.record("戻る先がないことが通知されなかった")
            return
        }
        #expect(pane.directory.path == root.path)
        #expect(pane.previewEntry?.name == "note.txt")
        #expect(pane.isSelecting && pane.selectedPaths == selection)
    }
}

@Test(arguments: [false, true], [PaneCommand.back, .forward])
func historyChecksCursorIdentityBeforeTrash(replaced: Bool, direction: PaneCommand) throws {
    try withFolder { root in
        let folder = root.appending(component: "folder", directoryHint: .isDirectory)
        let file = folder.appending(component: "same.txt", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: file)
        var pane = PaneState(directory: direction == .back ? folder : root, fileSystem: LocalFileSystem())
        pane.reload()
        if direction == .forward { _ = pane.perform(.open) }
        let original = try #require(pane.previewEntry)
        if direction == .forward { pane.goBack() }
        else { _ = pane.perform(.parent) }
        if replaced { try Data([2]).write(to: file, options: .atomic) }
        pane.followHistory(direction)

        let returned = try #require(pane.previewEntry)
        #expect(returned.path == original.path)
        #expect(returned.isSameItem(as: original) == !replaced)
        switch (replaced, pane.handle(.trash)) {
        case (true, .targetsChanged(let names)):
            #expect(names == [file.lastPathComponent])
        case (false, .trash(let targets)):
            #expect(targets.map(\.url.path) == [file.path])
        default:
            Issue.record("戻った行の実体とddの結果が合わなかった")
        }
    }
}

@Test func sortDuringQueuedHistoryReadsReachesFinalDirectory() throws {
    try withFolder { root in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        let grandchild = child.appending(component: "grandchild", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: grandchild, withIntermediateDirectories: true)
        let file = root.appending(component: "old.txt")
        try Data().write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.open)
        _ = pane.perform(.open)
        guard case .readHistory(let first) = pane.handle(.back) else { Issue.record("履歴を戻れない"); return }
        _ = pane.handle(.back)
        _ = pane.interpret(KeyStroke(","))
        guard case .command(let command) = pane.interpret(KeyStroke("m")) else { Issue.record(",m を解釈できない"); return }
        _ = pane.handle(command)
        guard case .some(.readHistory(let second)) = pane.apply(first.load()) else { Issue.record("2件目を読めない"); return }
        _ = pane.apply(second.load())
        #expect(pane.directory == root && pane.sortOrder == .oldestFirst)
        #expect(pane.entries.map(\.name) == ["old.txt", "child"])
        pane.followHistory(.forward)
        #expect(pane.sortOrder == .standard)
    }
}

@Test func historyUsesStandardRowWhenTheSortedCursorItemDisappears() throws {
    try withFolder { root in
        let manager = FileManager.default
        for (index, name) in ["a", "c", "b"].enumerated() {
            let folder = root.appending(component: name, directoryHint: .isDirectory)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index + 1))],
                                      ofItemAtPath: folder.path)
        }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.handle(.sort(.newestFirst))
        _ = pane.handle(.first)
        try #require(pane.previewEntry?.name == "b" && pane.cursorIndex == 0)
        _ = pane.perform(.open)
        let child = root.appending(component: "b", directoryHint: .isDirectory)
        try #require(pane.directory == child)
        try manager.removeItem(at: child)
        pane.goBack()
        #expect(pane.sortOrder == .standard)
        #expect(pane.previewEntry?.name == "c" && pane.cursorIndex == 1)
    }
}

@Test func queuedHistoryKeysContinueInOrderDuringAForwardRead() throws {
    try withFolder { root in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        let grandchild = child.appending(component: "grandchild", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: grandchild, withIntermediateDirectories: true)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.open)
        _ = pane.perform(.open)
        pane.goBack()
        pane.goBack()

        let oldListing = try pane.requireReload()
        guard case .readHistory(let first) = pane.handle(.forward) else { Issue.record("読み込み中に履歴へ進めなかった"); return }
        _ = pane.handle(.forward)
        _ = pane.handle(.back)
        guard case .some(.readHistory(let second)) = pane.apply(first.load()) else { Issue.record("2つ目の進む操作が処理されなかった"); return }
        #expect(pane.directory.path == child.path && pane.isLoading)
        let acceptedOldListing = pane.apply(oldListing.load())
        #expect(!acceptedOldListing)
        guard case .some(.readHistory(let third)) = pane.apply(second.load()) else { Issue.record("続けて入力した戻る操作が処理されなかった"); return }
        #expect(pane.directory.path == grandchild.path && pane.isLoading)
        guard case .some(.none) = pane.apply(third.load()) else { Issue.record("子フォルダへ戻れなかった"); return }
        #expect(pane.directory.path == child.path && !pane.isLoading)
    }
}

@Test func shownFilesStayInTheHistoryAfterTheirFolder() throws {
    try withFolder { root in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        let file = child.appending(component: "a.png", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: child.appending(component: "b", directoryHint: .isDirectory),
                                                withIntermediateDirectories: true)
        try Data().write(to: file)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        func shown(_ effect: PaneEffect?) -> URL? { if case .some(.showFile(let url)) = effect { url } else { nil } }
        pane.reload()
        _ = pane.perform(.open)
        // ファイルを表示すると、進む先のフォルダを破棄する。
        _ = pane.perform(.open)
        pane.goBack()
        _ = pane.perform(.last)
        _ = pane.perform(.toggleSelection)
        pane.visitFile(file)
        #expect(!pane.isSelecting)
        // 戻ると、まず一覧へ戻る。
        guard case .none = pane.handle(.back) else { Issue.record("一覧へ戻らなかった"); return }
        #expect(pane.directory.path == child.path && shown(pane.handle(.forward)) == file)

        // 前のフォルダまで戻っても、同じ順に進める。
        pane.leaveFile()
        pane.goBack()
        #expect(pane.directory.path == root.path)
        pane.followHistory(.forward)
        #expect(pane.directory.path == child.path && shown(pane.handle(.forward)) == file)

        // 続けて入力した操作も1回ずつ数える。ファイルより先へ進む操作は捨てる。
        for (keys, showsFile): ([PaneCommand], Bool) in [
            ([.forward], true), ([.forward, .forward], true), ([.forward, .back], false),
            ([.forward, .forward, .back, .forward], true),
        ] {
            pane.leaveFile()
            pane.goBack()
            guard case .readHistory(let request) = pane.handle(.forward) else { Issue.record("進めなかった"); return }
            for key in keys { _ = pane.handle(key) }
            let effect = pane.apply(request.load())
            #expect((shown(effect) != nil) == showsFile && pane.directory.path == child.path && !pane.isLoading)
        }

        // 一覧から新しくフォルダへ移ると破棄し、そのフォルダから戻っても残さない。
        pane.leaveFile()
        _ = pane.perform(.parent)
        guard case .noNextDirectory = pane.handle(.forward) else { Issue.record("ファイルの履歴が残った"); return }
        pane.goBack()
        #expect(pane.directory.path == child.path && shown(pane.handle(.forward)) == nil)
    }
}

/// ファイルの表示から移った先では、ファイルが1つ前の履歴になる。
@Test func historyReturnsToTheShownFileBeforeItsFolder() throws {
    try withFolder { root in
        let other = root.appending(component: "other", directoryHint: .isDirectory)
        let file = root.appending(component: "a.png", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try Data().write(to: file)
        func shown(_ effect: PaneEffect?) -> URL? { if case .some(.showFile(let url)) = effect { url } else { nil } }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        func follow(_ first: PaneCommand, _ queued: [PaneCommand] = []) -> PaneEffect? {
            guard case .readHistory(var request) = pane.handle(first) else { Issue.record("移れなかった"); return nil }
            for command in queued { _ = pane.handle(command) }
            while true {
                let effect = pane.apply(request.load())
                guard case .some(.readHistory(let next)) = effect else {
                    #expect((shown(effect) != nil) == pane.showsFile)
                    return effect
                }
                request = next
            }
        }
        pane.reload()
        pane.visitFile(file)
        pane.apply(pane.navigate(to: .directory(other)).load())
        #expect(!pane.showsFile)
        guard case .readHistory(let request) = pane.handle(.back) else { Issue.record("戻れなかった"); return }
        #expect(shown(pane.apply(request.load())) == file && pane.directory.path == root.path)
        // もう一度表示しても、進む先のフォルダを残す。
        pane.visitFile(file, again: true)
        #expect(shown(follow(.forward)) == nil && pane.directory.path == other.path)
        #expect(shown(follow(.back)) == file)
        // 一覧まで戻っても、ファイル・フォルダの順に進める。
        _ = pane.handle(.back)
        #expect(!pane.showsFile && shown(pane.handle(.forward)) == file)
        #expect(shown(follow(.forward)) == nil && pane.directory.path == other.path)
        // 続けて入力した操作も1回ずつ数える。
        #expect(shown(follow(.back, [.back])) == nil && pane.directory.path == root.path)
        _ = pane.handle(.forward)
        _ = follow(.forward)
        #expect(shown(follow(.back, [.forward, .back])) == file && pane.directory.path == root.path)
        // 表示できなくなったら、次は先のフォルダへ進む。
        pane.forgetFile()
        #expect(shown(follow(.forward)) == nil && pane.directory.path == other.path)
        // 先のフォルダが消えていたら、表示を残す。
        pane.apply(pane.navigate(to: .directory(root)).load())
        pane.visitFile(file)
        pane.apply(pane.navigate(to: .directory(other)).load())
        #expect(shown(follow(.back)) == file)
        try FileManager.default.removeItem(at: other)
        #expect(shown(follow(.forward)) == file && pane.directory.path == root.path)
        // 新しく移ると、先のフォルダを破棄する。
        pane.visitFile(file)
        #expect(shown(pane.handle(.forward)) == file && !pane.isReadingHistory)
    }
}

@Test func rereadingFocusesTheFileWithoutHistoryAndKeepsALaterJump() throws {
    try withFolder { root in
        for name in ["a", "b", "c"] { try Data().write(to: root.appending(component: name)) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        let file = root.appending(component: "b", directoryHint: .notDirectory)
        let first = pane.reread(focusing: file)
        #expect(pane.saved.cursorPath == file.path)
        pane.apply(first.load())
        #expect(pane.cursorIndex == 1)
        guard case .noPreviousDirectory = pane.handle(.back) else { Issue.record("同じフォルダが履歴に残った"); return }
        // 読み込みの間に s で移った行を保つ。
        let second = pane.reread(focusing: file)
        pane.jump(to: 2)
        pane.apply(second.load())
        #expect(pane.cursorIndex == 2)
    }
}

@Test func queuedBackKeysContinueWhileListingAndStaleReadsAreIgnored() throws {
    try withFolder { root in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        let grandchild = child.appending(component: "grandchild", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: grandchild, withIntermediateDirectories: true)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.open)
        guard case .read(let oldListing) = pane.handle(.open),
              case .readHistory(let firstBack) = pane.handle(.back) else {
            Issue.record("一覧の読み込み中に履歴へ戻れなかった")
            return
        }
        _ = pane.handle(.back)
        guard case .some(.readHistory(let secondBack)) = pane.apply(firstBack.load()) else {
            Issue.record("続けて入力した⌘Oが処理されなかった")
            return
        }
        #expect(pane.directory.path == child.path && pane.isLoading)
        let acceptedOldListing = pane.apply(oldListing.load())
        #expect(!acceptedOldListing)
        guard case .some(.none) = pane.apply(secondBack.load()) else { Issue.record("2件前の履歴へ戻れなかった"); return }
        #expect(pane.directory.path == root.path && !pane.isLoading)
        _ = pane.perform(.open)
        guard case .readHistory(let supersededBack) = pane.handle(.back) else { Issue.record("履歴へ戻れなかった"); return }
        _ = pane.perform(.parent)
        let supersededEffect = pane.apply(supersededBack.load())
        #expect(supersededEffect == nil)
        pane.goBack()
        #expect(pane.directory.path == child.path)
    }
}

@Test func historyKeepsOnly100PreviousVisitsInEachPane() throws {
    try withFolder { root in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let fs = LocalFileSystem()
        var pane = PaneState(directory: root, fileSystem: fs)
        var otherPane = PaneState(directory: root, fileSystem: fs)
        pane.reload()
        for _ in 0..<51 {
            _ = pane.perform(.open)
            _ = pane.perform(.parent)
        }
        guard case .noPreviousDirectory = otherPane.handle(.back) else { Issue.record("ほかのペインの履歴を参照した"); return }
        for offset in 0..<100 {
            pane.goBack()
            #expect(pane.directory.path == (offset.isMultiple(of: 2) ? child : root).path)
        }
        guard case .noPreviousDirectory = pane.handle(.back) else { Issue.record("101件前の履歴が残っている"); return }
        for offset in 0..<100 {
            pane.followHistory(.forward)
            #expect(pane.directory.path == (offset.isMultiple(of: 2) ? child : root).path)
        }
        guard case .noNextDirectory = pane.handle(.forward) else { Issue.record("100件を超えて履歴へ進めた"); return }
    }
}

@Test func failedReadKeepsDestinationAndAllowsParent() throws {
    try withFolder { root in
        let child = root.appending(path: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        try FileManager.default.removeItem(at: child)
        _ = pane.perform(.open)
        #expect(pane.directory.path == child.path)
        #expect(pane.readError != nil)
        #expect(pane.entries.isEmpty)
        #expect(pane.cursorPath == nil)
        _ = pane.perform(.parent)
        #expect(pane.directory.path == root.path)
        #expect(pane.readError == nil)
        #expect(pane.entries.isEmpty)
    }
}

@Test func followsDirectoryLinkAndReturnsToItsRow() throws {
    try withFolder { root in
        let manager = FileManager.default
        let directory = root.appending(path: "folder", directoryHint: .isDirectory)
        let link = root.appending(path: "link", directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data().write(to: directory.appending(path: "inside"))
        try manager.createSymbolicLink(at: link, withDestinationURL: directory)
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.last)
        #expect(pane.perform(.open) == nil)
        #expect(pane.directory.path == link.path)
        #expect(pane.cursorPath == link.appending(path: "inside").path)
        _ = pane.perform(.parent)
        #expect(pane.directory.path == root.path)
        #expect(pane.cursorPath == link.path)
    }
}

@Test func deniedFolderShowsErrorAndReturnsToItsRow() throws {
    try withFolder { root in
        let manager = FileManager.default
        let child = root.appending(path: "denied", directoryHint: .isDirectory)
        try manager.createDirectory(at: child, withIntermediateDirectories: false)
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: child.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path) }
        var pane = PaneState(directory: root, fileSystem: LocalFileSystem())
        pane.reload()
        _ = pane.perform(.open)
        #expect(pane.directory.path == child.path)
        guard case .other(let description) = pane.readError else {
            Issue.record("chmod 000 のフォルダにはシステムのメッセージを表示する")
            return
        }
        #expect(!description.isEmpty)
        #expect(pane.readError?.message == "このフォルダは読めません。\n" + description)
        _ = pane.perform(.parent)
        #expect(pane.readError == nil)
        #expect(pane.cursorPath == child.path)
    }
}
