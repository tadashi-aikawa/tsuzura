import Foundation
import Testing
@testable import TsuzuraCore

@Test func failedGitFallsBackToLocalTraversalWithoutFollowingHiddenFoldersPackagesOrSymlinks() async throws {
    try await withWorkspace { root, fileSystem, outside in
        let folder = try makeDescendantFolder("Sources/Nested", in: root)
        let hidden = try makeDescendantFolder(".cache", in: root)
        let package = try makeDescendantFolder("Notes.rtfd", in: root)
        try Data().write(to: folder.appending(component: "File.swift"))
        try Data().write(to: hidden.appending(component: "ignored.txt"))
        try Data().write(to: package.appending(component: "document.rtf"))
        try Data().write(to: outside.appending(component: "external.txt"))
        try FileManager.default.createSymbolicLink(at: root.appending(component: "Alias"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appending(component: "Loop"), withDestinationURL: root)

        let search = DescendantSearch(git: GitDescendantListing { _, _, _, visit in
            _ = visit(Data(".cache/ignored.txt\0".utf8))
            return .unavailable
        })
        let snapshot = try await finishedSearch(search, in: root, fileSystem: fileSystem)
        let candidates = await snapshot.candidates(matching: "")
        #expect(snapshot.status == .finished)
        #expect(candidates.map(\.displayPath) == [".cache", "Alias", "Loop", "Notes.rtfd", "Sources",
                                                   "Sources/Nested", "Sources/Nested/File.swift"])
        #expect(candidates.map(\.isDirectory) == [true, true, true, false, true, true, false])
        let matches = await snapshot.candidates(matching: "srcs file")
        #expect(matches.map(\.displayPath) == ["Sources/Nested/File.swift"])
        #expect(matches.first?.path == folder.appending(component: "File.swift").path)
        #expect(matches.first?.matches.isEmpty == false)
    }
}

@Test func nulSeparatedGitPathsBuildDeduplicatedFoldersWithTheirOriginalNames() async throws {
    try await withWorkspace { root, fileSystem, outside in
        _ = try makeDescendantFolder("書類 フォルダ/Notes.rtfd", in: root)
        let submodule = try makeDescendantFolder("Submodule", in: root)
        try Data().write(to: submodule.appending(component: "Submodule.txt"))
        try Data().write(to: root.appending(path: "書類 フォルダ/ひらがな.txt"))
        try Data().write(to: root.appending(path: "書類 フォルダ/複数 行\nの名前.txt"))
        try FileManager.default.createSymbolicLink(at: root.appending(component: "Link"), withDestinationURL: outside)
        let paths = [
            "書類 フォルダ/ひらがな.txt", "書類 フォルダ/複数 行\nの名前.txt", "書類 フォルダ/ひらがな.txt",
            "書類 フォルダ/Notes.rtfd/Contents.rtf", "Link/External.txt", "Submodule", ".git/HEAD", "../outside.txt",
        ]
        let output = Data((paths.joined(separator: "\0") + "\0").utf8)
        let search = DescendantSearch(git: GitDescendantListing { _, _, _, visit in
            _ = visit(output)
            return .finished
        })
        let snapshot = try await finishedSearch(search, in: root, fileSystem: fileSystem)
        let candidates = await snapshot.candidates(matching: "")
        #expect(candidates.map(\.displayPath) == [
            "Link", "Submodule", "書類 フォルダ", "書類 フォルダ/Notes.rtfd",
            "書類 フォルダ/ひらがな.txt", "書類 フォルダ/複数 行\nの名前.txt",
        ])
        #expect(candidates.map(\.isDirectory) == [true, true, true, false, false, false])
    }
}

@Test(.enabled(if: GitDescendantListing.executable() != nil))
func realGitListsExistingTrackedAndUnignoredPathsOnlyUnderTheCurrentFolder() async throws {
    try await withWorkspace { root, fileSystem, configurationHome in
        let git = try #require(GitDescendantListing.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q"])
        let subfolder = try makeDescendantFolder("target [files]", in: root)
        let ignored = try makeDescendantFolder("target [files]/ignored", in: root)
        let hidden = try makeDescendantFolder("target [files]/.visible", in: root)
        try Data("*.tmp\nignored/\n".utf8).write(to: root.appending(component: ".gitignore"))
        try Data().write(to: root.appending(component: "outside.txt"))
        try Data().write(to: subfolder.appending(component: "tracked.tmp"))
        try Data().write(to: subfolder.appending(component: "untracked.tmp"))
        try Data().write(to: ignored.appending(component: "file.txt"))
        try Data().write(to: hidden.appending(component: "file.txt"))
        try Data().write(to: subfolder.appending(component: "名前 with space.txt"))
        let deletedFile = subfolder.appending(component: "deleted.txt")
        let deletedFolder = try makeDescendantFolder("target [files]/deleted-folder", in: root)
        try Data().write(to: deletedFile)
        try Data().write(to: deletedFolder.appending(component: "file.txt"))
        try runFixtureGit(git, in: subfolder, arguments: ["add", "-f", "--", "tracked.tmp", "deleted.txt", "deleted-folder"])
        try FileManager.default.removeItem(at: deletedFile)
        try FileManager.default.removeItem(at: deletedFolder)

        let search = DescendantSearch(git: GitDescendantListing(configurationHome: configurationHome))
        let snapshot = try await finishedSearch(search, in: subfolder, fileSystem: fileSystem)
        let candidates = await snapshot.candidates(matching: "")
        #expect(snapshot.status == .finished)
        #expect(candidates.map(\.displayPath) == [".visible", "tracked.tmp", "名前 with space.txt", ".visible/file.txt"])

        let ignoredSnapshot = try await finishedSearch(search, in: ignored, fileSystem: fileSystem)
        let ignoredCandidates = await ignoredSnapshot.candidates(matching: "")
        #expect(ignoredCandidates.map(\.displayPath) == ["file.txt"])
    }
}

@Test func emptyGitResultsFallBackToTheFileSystem() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let folder = try makeDescendantFolder("Package/Sources", in: root)
        try Data().write(to: folder.appending(component: "File.swift"))
        let search = DescendantSearch(git: GitDescendantListing { _, _, _, _ in .finished })
        let snapshot = try await finishedSearch(search, in: root, fileSystem: fileSystem)
        let candidates = await snapshot.candidates(matching: "")
        #expect(snapshot.status == .finished)
        #expect(candidates.map(\.displayPath) == ["Package", "Package/Sources", "Package/Sources/File.swift"])
    }
}

@Test func gitPathsRetainEntriesWhoseKindCannotBeReadDueToPermissions() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let locked = try makeDescendantFolder("Locked", in: root)
        let file = locked.appending(component: "tracked.txt")
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let search = DescendantSearch(git: GitDescendantListing { _, _, _, visit in
            _ = visit(Data("Locked/tracked.txt\0".utf8))
            return .finished
        })
        let snapshot = try await finishedSearch(search, in: root, fileSystem: fileSystem)
        let candidates = await snapshot.candidates(matching: "")
        #expect(candidates.map(\.displayPath) == ["Locked", "Locked/tracked.txt"])
        #expect(candidates.map(\.isDirectory) == [true, false])
    }
}

@Test func descendantSearchStopsAtTheCountLimitAndKeepsTheResultsSearchable() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let names = ["first-file.txt", "second-file.txt", "third-file.txt"]
        for name in names { try Data().write(to: root.appending(component: name)) }
        let paths = Data((names.joined(separator: "\0") + "\0").utf8)
        let search = DescendantSearch(git: GitDescendantListing { _, _, _, visit in
            _ = visit(paths)
            return .finished
        }, limit: 2)
        let snapshot = try await finishedSearch(search, in: root, fileSystem: fileSystem)
        #expect(snapshot.status == .capacityLimit)
        #expect(snapshot.count == 2)
        let candidates = await snapshot.candidates(matching: "second")
        #expect(candidates.map(\.displayPath) == ["second-file.txt"])
    }
}

@Test func descendantSearchReportsTimeLimitWhileTheFileSystemWorkerIsWaiting() async throws {
    try await withWorkspace { root, fileSystem, _ in
        try Data().write(to: root.appending(component: "first.txt"))
        try Data().write(to: root.appending(component: "second.txt"))
        let (read, reportRead) = AsyncStream<Void>.makeStream()
        let search = DescendantSearch(git: GitDescendantListing { _, _, _, visit in
            _ = visit(Data("first.txt\0second.txt\0".utf8))
            reportRead.yield(())
            Thread.sleep(forTimeInterval: 0.3)
            return .unavailable
        }, timeLimit: .milliseconds(200))
        let enumeration = search.start(in: root, fileSystem: fileSystem)
        var updates = enumeration.updates.makeAsyncIterator()
        let progress = await updates.next()
        #expect(progress?.status == .enumerating)
        #expect(progress?.count == 1)
        var readIterator = read.makeAsyncIterator()
        await readIterator.next()
        let captured = enumeration.snapshot()
        #expect(captured.count == 2)
        #expect(await captured.candidates(matching: "second").map(\.displayPath) == ["second.txt"])
        var final: DescendantSearch.Snapshot?
        while let update = await updates.next() { final = update }
        let snapshot = try #require(final)
        #expect(snapshot.status == .timeLimit)
        #expect(snapshot.count == 2)
    }
}

@Test func cancellingDescendantUpdatesStopsTheGitWorker() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let (started, start) = AsyncStream<Void>.makeStream()
        let (stopped, stop) = AsyncStream<Bool>.makeStream()
        let search = DescendantSearch(git: GitDescendantListing { _, deadline, isCancelled, _ in
            start.yield(())
            while !isCancelled(), ContinuousClock().now < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            stop.yield(isCancelled())
            return .unavailable
        })
        let reader = Task {
            for await _ in search.start(in: root, fileSystem: fileSystem).updates {}
        }
        var running = started.makeAsyncIterator()
        await running.next()
        reader.cancel()
        await reader.value
        var result = stopped.makeAsyncIterator()
        #expect(await result.next() == true)
    }
}

@Test func descendantSearchKeyWorksDuringReadAndPassesThroughDuringTextEntry() async throws {
    try await withWorkspace { root, fileSystem, _ in
        var pane = PaneState(directory: root, fileSystem: fileSystem)
        let read = pane.beginReload()
        try #require(read != nil)
        let key = KeyStroke("f")
        #expect(pane.interpret(key) == .command(.findDescendants))
        guard case .findDescendants = pane.handle(.findDescendants) else {
            Issue.record("読み込み中に f で配下の絞り込みが始まらなかった")
            return
        }
        pane.beginLocationEntry()
        #expect(pane.interpret(key) == .unhandled)
    }
}

private func finishedSearch(_ search: DescendantSearch, in directory: URL,
                            fileSystem: LocalFileSystem) async throws -> DescendantSearch.Snapshot {
    var updates = search.start(in: directory, fileSystem: fileSystem).updates.makeAsyncIterator()
    while let snapshot = await updates.next() {
        if snapshot.status != .enumerating { return snapshot }
    }
    throw CocoaError(.fileReadUnknown)
}

private func makeDescendantFolder(_ path: String, in root: URL) throws -> URL {
    let folder = root.appending(path: path, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func runFixtureGit(_ git: URL, in directory: URL, arguments: [String]) throws {
    let process = Process()
    process.executableURL = git
    process.currentDirectoryURL = directory
    process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
    process.arguments = ["-c", "core.hooksPath=/dev/null"] + arguments
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}
