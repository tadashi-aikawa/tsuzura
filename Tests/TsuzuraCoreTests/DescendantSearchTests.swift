import Foundation
import Testing
@testable import TsuzuraCore

@Test func failedGitFallsBackToLocalTraversalWithoutFollowingHiddenFoldersPackagesOrSymlinks() async throws {
    try await withWorkspace { root, fileSystem, outside in
        let relativeFolder = "Sources/Nested\u{0600}"
        let folder = try makeDescendantFolder(relativeFolder, in: root)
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
                                                   relativeFolder, relativeFolder + "/File.swift"])
        #expect(candidates.map(\.isDirectory) == [true, true, true, false, true, true, false])
        let matches = await snapshot.candidates(matching: "srcs file")
        #expect(matches.map(\.displayPath) == [relativeFolder + "/File.swift"])
        #expect(matches.first?.path == folder.appending(component: "File.swift").path)
        #expect(matches.first?.matches.isEmpty == false)
    }
}

@Test func localTraversalKeepsShallowEntriesAtTheCountLimit() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let deep = try makeDescendantFolder("a/deep/inner", in: root)
        for index in 0..<10 { try Data().write(to: deep.appending(component: "\(index).txt")) }
        _ = try makeDescendantFolder("a!/child", in: root)
        _ = try makeDescendantFolder("z-last", in: root)
        try Data().write(to: root.appending(component: "Z.txt"))

        let search = DescendantSearch(git: GitDescendantListing { _, _, _, _ in .unavailable }, limit: 5)
        let snapshot = try await finishedSearch(search, in: root, fileSystem: fileSystem)
        #expect(snapshot.status == .capacityLimit)
        #expect(await snapshot.candidates(matching: "").map(\.displayPath) == ["Z.txt", "a", "a!", "z-last", "a!/child"])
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

@Test(.enabled(if: GitWorktree.executable() != nil))
func descendantGitProcessCannotWriteRepositoryConfiguration() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q"])
        let config = root.appending(path: ".git/config")
        let before = try Data(contentsOf: config)
        let worktree = try #require(GitWorktree(containing: root, isCancelled: { false }))
        var remaining = GitDescendantListing.outputLimit
        let end = worktree.read(["config", "--local", "tsuzura.fixture", "probe"], executable: git,
                                configurationHome: configurationHome, mode: .descendants,
                                deadline: ContinuousClock.now + .seconds(3), isCancelled: { false },
                                remainingBytes: &remaining) { _ in true }
        let after = try Data(contentsOf: config)
        #expect(end == .unavailable)
        #expect(after == before)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func realGitListsExistingTrackedAndUnignoredPathsOnlyUnderTheCurrentFolder() async throws {
    try await withWorkspace { root, fileSystem, configurationHome in
        let git = try #require(GitWorktree.executable())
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

@Test(.enabled(if: GitWorktree.executable() != nil))
func localTraversalUsesGitInEachWorktreeAndFallsBackOnlyWhereGitFails() async throws {
    try await withWorkspace { root, fileSystem, configurationHome in
        let git = try #require(GitWorktree.executable())
        let repository = try makeDescendantFolder("a-repo", in: root)
        try runFixtureGit(git, in: repository, arguments: ["init", "-q"])
        try Data("*.tmp\n".utf8).write(to: repository.appending(component: ".gitignore"))
        let deep = try makeDescendantFolder("tracked/deep", in: repository)
        try Data().write(to: deep.appending(component: "tracked.tmp"))
        try runFixtureGit(git, in: repository, arguments: ["add", "-f", "--", ".gitignore", "tracked"])
        try runFixtureGit(git, in: repository, arguments: [
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture",
        ])
        let worktree = root.appending(component: "b-worktree")
        try runFixtureGit(git, in: repository, arguments: ["worktree", "add", "-q", "--detach", worktree.path])
        #expect(try worktree.appending(component: ".git").resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        for folder in [repository, worktree] {
            try Data().write(to: folder.appending(component: "untracked.txt"))
            try Data().write(to: folder.appending(component: "ignored.tmp"))
        }
        let broken = try makeDescendantFolder("c-broken", in: root)
        try Data("invalid marker\n".utf8).write(to: broken.appending(component: ".git"))
        try Data().write(to: broken.appending(component: "local.txt"))

        let gitListing = GitDescendantListing(configurationHome: configurationHome)
        let snapshot = try await finishedSearch(DescendantSearch(git: gitListing), in: root, fileSystem: fileSystem)
        #expect(snapshot.status == .finished)
        #expect(await snapshot.candidates(matching: "").map(\.displayPath) == [
            "a-repo", "b-worktree", "c-broken",
            "a-repo/.gitignore", "a-repo/tracked", "a-repo/untracked.txt",
            "b-worktree/.gitignore", "b-worktree/tracked", "b-worktree/untracked.txt",
            "c-broken/.git", "c-broken/local.txt",
            "a-repo/tracked/deep", "b-worktree/tracked/deep",
            "a-repo/tracked/deep/tracked.tmp", "b-worktree/tracked/deep/tracked.tmp",
        ])
        let limited = try await finishedSearch(DescendantSearch(git: gitListing, limit: 11), in: root, fileSystem: fileSystem)
        #expect(limited.status == .capacityLimit)
        #expect(await limited.candidates(matching: "local").map(\.displayPath) == ["c-broken/local.txt"])
        #expect(await limited.candidates(matching: "deep").isEmpty)
    }
}

@Test func nestedWorktreesShareTheGitOutputLimit() async throws {
    try await withWorkspace { root, fileSystem, _ in
        for name in ["a", "b", "d"] {
            let folder = try makeDescendantFolder(name, in: root)
            try Data().write(to: folder.appending(component: ".git"))
        }
        let deep = try makeDescendantFolder("b/x/y", in: root)
        let plain = try makeDescendantFolder("c", in: root)
        try Data().write(to: root.appending(path: "a/listed.txt"))
        try Data().write(to: deep.appending(component: "z.txt"))
        try Data().write(to: plain.appending(component: "child.txt"))
        try Data().write(to: root.appending(path: "d/local.txt"))

        let cappedPaths = Data("x/y/z.txt\0".utf8)
        let listing = GitDescendantListing { request, _, remainingBytes, visit in
            guard request.onlyWorktreeRoot else { return .unavailable }
            switch request.directory.lastPathComponent {
            case "a":
                #expect(remainingBytes == GitDescendantListing.outputLimit)
                remainingBytes = cappedPaths.count
                _ = visit(Data("listed.txt\0".utf8))
                return .finished
            case "b":
                #expect(remainingBytes == cappedPaths.count)
                remainingBytes = 0
                _ = visit(cappedPaths)
                return .outputLimit
            default:
                Issue.record("出力上限のあとに別の作業ツリーを列挙した")
                return .unavailable
            }
        }
        let snapshot = try await finishedSearch(DescendantSearch(git: listing), in: root, fileSystem: fileSystem)
        #expect(snapshot.status == .capacityLimit)
        #expect(await snapshot.candidates(matching: "").map(\.displayPath) == [
            "a", "b", "c", "d", "a/listed.txt", "b/x", "c/child.txt", "d/.git", "d/local.txt", "b/x/y", "b/x/y/z.txt",
        ])
    }
}

@Test func oneNestedWorktreeTimeoutSwitchesTheRemainingWorktreesToLocalTraversal() async throws {
    try await withWorkspace { root, fileSystem, _ in
        for name in ["a", "b", "d"] {
            let folder = try makeDescendantFolder(name, in: root)
            try Data().write(to: folder.appending(component: ".git"))
            try Data().write(to: folder.appending(component: "local.txt"))
        }
        let deep = try makeDescendantFolder("a/nested", in: root)
        let plain = try makeDescendantFolder("c", in: root)
        try Data().write(to: deep.appending(component: "listed.txt"))
        try Data().write(to: plain.appending(component: "child.txt"))

        let listing = GitDescendantListing { request, _, _, visit in
            // 起点を調べるGitのタイムアウトでは、配下のGitまで止めない。
            guard request.onlyWorktreeRoot else { return .timedOut }
            switch request.directory.lastPathComponent {
            case "a":
                _ = visit(Data("nested/listed.txt\0".utf8))
                return .finished
            case "b":
                return .timedOut
            default:
                Issue.record("配下の作業ツリーがタイムアウトしたあとにGitを呼んだ")
                return .unavailable
            }
        }
        let snapshot = try await finishedSearch(DescendantSearch(git: listing), in: root, fileSystem: fileSystem)
        #expect(snapshot.status == .finished)
        #expect(await snapshot.candidates(matching: "").map(\.displayPath) == [
            "a", "b", "c", "d", "a/nested", "b/.git", "b/local.txt", "c/child.txt", "d/.git", "d/local.txt", "a/nested/listed.txt",
        ])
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
        let search = DescendantSearch(git: GitDescendantListing { request, isCancelled, _, _ in
            start.yield(())
            while !isCancelled(), ContinuousClock().now < request.deadline {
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

func runFixtureGit(_ git: URL, in directory: URL, arguments: [String]) throws {
    let process = Process()
    process.executableURL = git
    process.currentDirectoryURL = directory
    process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
    process.arguments = ["-c", "core.hooksPath=/dev/null"] + arguments
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}
