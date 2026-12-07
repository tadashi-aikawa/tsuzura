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
}

private func withFolder(_ test: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: "TsuzuraTests-" + UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    try test(folder)
}

@Test func navigationKeys() {
    for (key, command): (String, PaneCommand) in [
        ("j", .down), ("k", .up), ("h", .parent), ("l", .open), ("\r", .open),
    ] {
        #expect(PaneKeys.interpret(KeyStroke(key), after: [], mode: .navigation) == .command(command))
    }
    let g = KeyStroke("g")
    #expect(PaneKeys.interpret(g, after: [], mode: .navigation) == .pending([g]))
    #expect(PaneKeys.interpret(g, after: [g], mode: .navigation) == .command(.first))
    #expect(PaneKeys.interpret(KeyStroke("j"), after: [g], mode: .navigation) == .command(.down))
    #expect(PaneKeys.interpret(nil, after: [g], mode: .navigation) == .unhandled)
    #expect(PaneKeys.interpret(g, after: [g], mode: .textEntry) == .unhandled)
}

@Test func modifiedKeysOnlyMatchTheirExactBinding() {
    let shifted = KeyStroke("g", modifiers: .shift)
    #expect(PaneKeys.interpret(shifted, after: [], mode: .navigation) == .command(.last))
    for key in [KeyStroke("q", modifiers: .command), KeyStroke("w", modifiers: .control),
                KeyStroke("g", modifiers: [.shift, .command]), KeyStroke("l", modifiers: .option)] {
        #expect(PaneKeys.interpret(key, after: [KeyStroke("g")], mode: .navigation) == .unhandled)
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
            #expect(pane.perform(.open)?.path == entry.path)
            #expect(pane.directory.path == root.path)
        }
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
        guard case .read(let parent) = pane.handle(.parent) else {
            Issue.record("読み込み中もhで親へ移動できる"); return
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
    }
}

@Test func restoresLastDirectoryOrFallsBackToHome() throws {
    try withFolder { home in
        let folder = home.appending(path: "saved", directoryHint: .isDirectory)
        let file = home.appending(path: "plain")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: file)
        for (saved, expected): (String?, URL) in [
            (nil, home), (folder.path, folder), (home.appending(path: "missing").path, home), (file.path, home),
        ] {
            var pane = PaneState(lastDirectoryPath: saved, home: home, fileSystem: LocalFileSystem())
            pane.reload()
            #expect(pane.directory.path == expected.path)
            #expect(pane.readError == nil)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        var denied = PaneState(lastDirectoryPath: folder.path, home: home, fileSystem: LocalFileSystem())
        denied.reload()
        #expect(denied.directory.path == folder.path)
        #expect(denied.readError != nil)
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
