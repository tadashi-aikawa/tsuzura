import Darwin
import Foundation
import os
import Testing
@testable import TsuzuraCore

@Test func gitStatusParsesPorcelainRecordsAndAggregatesOnlyTheCurrentFolder() async throws {
    let output = [
        "# branch.oid (initial)",
        "# branch.head feature/preview",
        "# future.header value",
        "1 .M N... 100644 100644 100644 ab cd target/名前 with space\nline",
        "1 AM N... 000000 100644 100644 00 cd target/ added",
        "u UU N... 100644 100644 100644 100644 aa bb cc target/conflict",
        "2 R. N... 100644 100644 100644 ab cd R100 target/renamed",
        "? target/looks-like-a-record",
        "2 R. N... 100644 100644 100644 ab cd R100 target/destination/new",
        "target/source/old",
        "? target/new-folder/",
        "? target/mixed/deep/item",
        "1 .D N... 100644 100644 000000 ab cd target/replaced/old",
        "? target/replaced",
        "1 .D N... 100644 100644 000000 ab cd target/replaced-folder/old",
        "? target/replaced-folder/",
        "1 .D N... 100644 100644 000000 ab cd target/deleted/old",
        "! target/ignored/",
        "! target/partially-ignored/deep/cache",
        "! target/file.tmp",
        "? target/café",
        "! target/cafe\u{301}",
        "? target-neighbor/outsider",
    ].joined(separator: "\0") + "\0"
    let status = try #require(GitFolderStatus(Data(output.utf8), relativeDirectory: "target"))

    #expect(status.branch == "feature/preview")
    #expect(!status.isDetachedHead)
    #expect(status.status(of: "名前 with space\nline", isDirectory: false) == .modified)
    #expect(status.status(of: " added", isDirectory: false) == .added)
    #expect(status.status(of: "conflict", isDirectory: false) == .conflict)
    #expect(status.status(of: "renamed", isDirectory: false) == .modified)
    #expect(status.status(of: "looks-like-a-record", isDirectory: false) == nil)
    #expect(status.status(of: "destination", isDirectory: true) == .descendantChanged)
    #expect(status.status(of: "source", isDirectory: true) == .descendantChanged)
    #expect(status.status(of: "new-folder", isDirectory: true) == .untracked)
    #expect(status.status(of: "mixed", isDirectory: true) == .descendantChanged)
    #expect(status.status(of: "replaced", isDirectory: false) == .untracked)
    #expect(status.status(of: "replaced-folder", isDirectory: true) == .descendantChanged)
    #expect(await status.previewMarks(in: "replaced-folder", allowsPrecomposedName: true) == nil)
    #expect(status.status(of: "deleted", isDirectory: false) == nil)
    #expect(status.status(of: "deleted", isDirectory: true) == .descendantChanged)
    #expect(status.status(of: "ignored", isDirectory: true) == .ignored)
    #expect(status.status(of: "partially-ignored", isDirectory: true) == nil)
    #expect(status.status(of: "file.tmp", isDirectory: false) == .ignored)
    #expect(status.status(of: "café", isDirectory: false) == .untracked)
    #expect(status.status(of: "cafe\u{301}", isDirectory: false) == .ignored)
    #expect(status.status(of: "outsider", isDirectory: false) == nil)
}

@Test func gitStatusParsesDetachedHeadAndAnIgnoredAncestor() throws {
    let output = "# branch.oid 1234567890abcdef\0# branch.head (detached)\0! cache/\0"
    let status = try #require(GitFolderStatus(Data(output.utf8), relativeDirectory: "cache/inside"))
    #expect(status.branch == "1234567890ab")
    #expect(status.isDetachedHead)
    #expect(status.status(of: "file.txt", isDirectory: false) == .ignored)
    let neighbor = try #require(GitFolderStatus(Data(output.utf8), relativeDirectory: "cache-other"))
    #expect(neighbor.status(of: "file.txt", isDirectory: false) == nil)
    #expect(GitFolderStatus(Data(output.dropLast().utf8), relativeDirectory: "") == nil)
}

private func candidate(_ path: String, in directory: URL, folder: Bool = false) -> PathCandidate {
    // URL.appending が合成形の名前を分解する環境でも、テスト対象のバイト列を保つ。
    PathCandidate(path: directory.path + "/" + path,
                  displayPath: path, matches: [], modificationDate: nil, isDirectory: folder)
}

@Test func gitCandidateMarksRespectAmbiguousNamesInThePaneEvenWhenFiltered() async throws {
    try await withWorkspace { directory, fileSystem, _ in
        let records = "# branch.head test\0? café.txt\0? café/résumé.txt\0"
        let git = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
        let file = candidate("cafe\u{301}.txt", in: directory)
        let child = candidate("cafe\u{301}/re\u{301}sume\u{301}.txt", in: directory)
        let unique = await git.candidateStatuses([file, child], in: directory, ambiguousPaths: [])
        #expect(unique[Data(file.path.utf8)] == .untracked)
        #expect(unique[Data(child.path.utf8)] == .untracked)

        // APFS では共存しないため、合成形と分解形が別の項目として並ぶ一覧を渡す。
        var pane = PaneState(directory: directory, fileSystem: fileSystem)
        let rows = try ["café.txt", "cafe\u{301}.txt", "café", "cafe\u{301}"].map { name in
            let url = try #require(URL(string: directory.absoluteString + name))
            return FileEntry(url: url, isDirectory: !name.hasSuffix(".txt"), values: nil)
        }
        try #require(!rows[0].path.utf8.elementsEqual(rows[1].path.utf8))
        let pending = pane.beginReload()
        let request = try #require(pending)
        pane.apply(.init(requestID: request.id, directory: directory, rows: rows, error: nil))
        let filtered = await git.candidateStatuses([file, child], in: directory, ambiguousPaths: pane.ambiguousPaths)
        #expect(filtered.isEmpty)
        let exact = candidate("café.txt", in: directory)
        let both = await git.candidateStatuses([exact, file], in: directory, ambiguousPaths: pane.ambiguousPaths)
        #expect(both == [Data(exact.path.utf8): .untracked])
    }
}

@Test func gitCandidateMarksInheritUntrackedUntilIgnoredOrInAnotherWorktree() async throws {
    try await withWorkspace { root, _, _ in
        let records = "# branch.head test\0? new/\0! new/sub/skip.tmp\0! new/cache/\0"
        let git = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
        let nested = root.appending(path: "new/sub/repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data().write(to: nested.appending(component: ".git"))
        let candidates = ["new/sub/a.txt", "new/sub/skip.tmp", "new/cache/file.txt", "new/sub/repo/b.txt"]
            .map { candidate($0, in: root) }
        let statuses = await git.candidateStatuses(candidates, in: root, ambiguousPaths: [])
        let actual = candidates.map { statuses[Data($0.path.utf8)] }
        #expect(actual == [.untracked, .ignored, .ignored, nil])
    }
}

@Test func gitCandidateMarksStopAndResumeIndexingWithoutLosingRecords() async throws {
    try await withWorkspace { root, _, _ in
        let records = "# branch.head test\0" + (0..<600).map { "? src/\($0).txt\0" }.joined()
        let git = try #require(GitFolderStatus(Data(records.utf8), relativeDirectory: ""))
        let files = [candidate("src/0.txt", in: root), candidate("src/599.txt", in: root)]
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let cancelled = git.candidateStatuses(files, in: root, ambiguousPaths: []) {
            checks.withLock { count in
                count += 1
                return count >= 2
            }
        }
        #expect(cancelled.isEmpty)
        let resumed = await git.candidateStatuses(files, in: root, ambiguousPaths: [])
        for file in files { #expect(resumed[Data(file.path.utf8)] == .untracked) }
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitChangesUsesTheSameWorktreeAsTheListingThroughASymlink() async throws {
    try await withWorkspace { root, _, home in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "vault"])
        try Data().write(to: root.appending(component: "target.txt"))
        let sub = root.appending(component: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        let alias = home.appending(component: "link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: sub)
        let reader = GitStatusReader(configurationHome: home)
        let target = root.resolvingSymlinksInPath().appending(component: "target.txt").path
        let changes = try await reader.changes(in: alias).get()
        #expect(await changes.candidates(matching: "").map(\.path) == [target])

        // リンク元に別の作業ツリーがあっても、一覧と gs はリンク先の作業ツリーを見る。
        try runFixtureGit(git, in: home, arguments: ["init", "-q", "-b", "home"])
        try Data().write(to: home.appending(component: "logical.txt"))
        #expect(await reader.load(in: alias)?.branch == "vault")
        let nested = try await reader.changes(in: alias).get()
        #expect(await nested.candidates(matching: "").map(\.path) == [target])

        let linkedRoot = home.appending(component: "vault", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        let linked = try await reader.changes(in: linkedRoot).get()
        #expect(await linked.candidates(matching: "").map(\.path) == [linkedRoot.appending(component: "target.txt").path])
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitChangesKeepsTheLinkedRootAboveANestedSymlink() async throws {
    try await withWorkspace { root, _, home in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q"])
        let sub = root.appending(component: "sub", directoryHint: .isDirectory)
        let linkedRoot = home.appending(component: "repo", directoryHint: .isDirectory)
        let nested = linkedRoot.appending(component: "alias", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: nested, withDestinationURL: sub)
        try Data().write(to: root.appending(component: "target.txt"))

        let reader = GitStatusReader(configurationHome: home)
        let changes = try await reader.changes(in: nested).get()
        let matches = await changes.candidates(matching: "target")
        #expect(matches.map(\.path) == [linkedRoot.appending(component: "target.txt").path])
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitChangesKeepsCompleteFilesWhenGitOutputReachesTheLimit() async throws {
    try await withWorkspace { root, _, home in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q"])
        for name in ["a.txt", "b.txt", "c.txt"] { try Data().write(to: root.appending(component: name)) }
        let limit = "? a.txt\0? b.txt\0? c".utf8.count
        let reader = GitStatusReader(configurationHome: home, outputLimit: limit)
        let changes = try await reader.changes(in: root).get()
        #expect(changes.status == .capacityLimit)
        #expect(await changes.candidates(matching: "").map(\.displayPath) == ["a.txt", "b.txt"])
        #expect(await reader.load(in: root) == nil)
        let short = GitStatusReader(configurationHome: home, outputLimit: 3)
        guard case .failure(.outputLimit) = await short.changes(in: root) else {
            Issue.record("完全なレコードがない場合に出力上限を通知しませんでした")
            return
        }
    }
}

@Test(arguments: [GitWorktree.End.outputLimit, .timedOut])
func gitChangesDiscardsAnIncompleteRenameButKeepsEarlierRecords(_ end: GitWorktree.End) async throws {
    let root = URL(filePath: "/repo", directoryHint: .isDirectory)
    let rename = "2 R. N... 100644 100644 100644 ab cd R100 new.txt\0"
    let output = Data(("? first.txt\0" + rename).utf8)
    let snapshot = try GitStatusReader.parseChanges(output, in: root, end: end).get()
    #expect(snapshot.status == (end == .timedOut ? .timeLimit : .capacityLimit))
    #expect(await snapshot.candidates(matching: "").map(\.displayPath) == ["first.txt"])
    let empty = GitStatusReader.parseChanges(Data(rename.utf8), in: root, end: end)
    guard case .failure(let failure) = empty else {
        Issue.record("改名元のパスが届いていない候補を表示しました")
        return
    }
    #expect(failure == (end == .timedOut ? .timedOut : .outputLimit))
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitChangesListsOnlyFilesAcrossTheWholeWorktree() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        func run(_ arguments: String...) throws { try runFixtureGit(git, in: root, arguments: arguments) }
        func write(_ path: String, _ contents: String) throws {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        try run("init", "-q", "-b", "fixture")
        try write(".gitignore", "*.tmp\n")
        try write("src/clean", "unchanged")
        try write("tracked", "before")
        try write("old name", "rename me")
        try write("removed", "deleted")
        try write("staged deletion", "deleted")
        for version in ["base", "theirs", "ours"] {
            try write("conflict", version)
            try run("add", ".")
            try run("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", version)
        }
        // 同じファイルの異なる3版をインデックスに載せ、マージ中の競合を作る。
        try run("read-tree", "-m", "HEAD~2", "HEAD", "HEAD~1")
        try run("mv", "old name", "new name")
        try run("rm", "-q", "staged deletion")
        try FileManager.default.removeItem(at: root.appending(component: "removed"))
        try write("tracked", "after")
        try write("src/added", "new")
        try run("add", "src/added")
        try write("docs/new/first.txt", "first")
        try write("docs/new/second.txt", "second")
        try write("docs/new/ignored.tmp", "ignored")
        let reader = GitStatusReader(configurationHome: configurationHome)
        let snapshot = try await reader.changes(in: root.appending(component: "src")).get()
        let rows = await snapshot.candidates(matching: "")
        #expect(rows.map(\.displayPath) == ["conflict", "docs/new/first.txt", "docs/new/second.txt",
                                          "new name", "src/added", "tracked"])
        #expect(rows.map(\.gitStatus) == [.conflict, .untracked, .untracked, .modified, .added, .modified])
        #expect(rows.allSatisfy { $0.isDirectory == false })
        for i in 0..<55 { try write("more/\(i)", "") }
        let many = try await reader.changes(in: root).get()
        #expect(many.count == 61)
        #expect(await many.candidates(matching: "").count == 50)
        let filtered = await many.candidates(matching: "src add")
        #expect(filtered.map(\.displayPath) == ["src/added"])
        #expect(filtered.first?.matches.count == 2)
        #expect(filtered.first?.gitStatus == .added)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func realGitStatusUsesTheDisplayedFolderAndPreservesTheIndex() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "fixture"])
        func write(_ path: String, _ contents: String = "") throws {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        try write(".gitignore", "ignored/\ntracked-in-ignored/\n*.tmp\n")
        try write("target [files]/mixed/clean.txt", "clean")
        try write("target [files]/tracked.txt", "original")
        try write("target [files]/deleted/file.txt")
        try write("target [files]/tracked-in-ignored/keep.txt", "original")
        try runFixtureGit(git, in: root, arguments: ["add", "--", "."])
        try runFixtureGit(git, in: root, arguments: ["add", "-f", "--", "target [files]/tracked-in-ignored/keep.txt"])
        try runFixtureGit(git, in: root, arguments: [
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture",
        ])

        let directory = root.appending(component: "target [files]")
        try write("target [files]/tracked.txt", "changed contents")
        try write("target [files]/added.txt")
        try write("target [files]/mixed/untracked.txt")
        try write("target [files]/mixed/skip.tmp")
        try write("target [files]/mixed/clean.txt", "changed")
        try write("target [files]/untracked/inner/file with space.txt")
        try write("target [files]/untracked/inner/skip.tmp")
        try write("target [files]/ignored/deep/file.txt")
        try write("target [files]/ignored/plain.txt")
        try write("target [files]/tracked-in-ignored/keep.txt", "modified")
        try write("target [files]/tracked-in-ignored/skip.txt")
        try write("target [files]/only-ignored/file.tmp")
        try write("target [files]/file.tmp")
        try write("target [files]/cafe\u{301}/te\u{301}.txt")
        try write("target-other/outside.txt")
        try FileManager.default.removeItem(at: directory.appending(path: "deleted/file.txt"))
        try runFixtureGit(git, in: directory, arguments: ["add", "--", "added.txt"])
        let index = root.appending(path: ".git/index")
        let indexBefore = try Data(contentsOf: index)
        let modificationDate = try index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let reader = GitStatusReader(configurationHome: configurationHome)

        let status = try #require(await reader.load(in: directory))
        #expect(status.branch == "fixture")
        #expect(status.status(of: "tracked.txt", isDirectory: false) == .modified)
        #expect(status.status(of: "added.txt", isDirectory: false) == .added)
        #expect(status.status(of: "deleted", isDirectory: true) == .descendantChanged)
        #expect(status.status(of: "mixed", isDirectory: true) == .descendantChanged)
        #expect(status.status(of: "untracked", isDirectory: true) == .untracked)
        #expect(status.status(of: "ignored", isDirectory: true) == .ignored)
        #expect(status.status(of: "only-ignored", isDirectory: true) == nil)
        #expect(status.status(of: "file.tmp", isDirectory: false) == .ignored)
        #expect(status.status(of: "target-other", isDirectory: true) == nil)
        let alias = configurationHome.appending(component: "alias", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        for base in [directory, alias] {
            let git = try #require(await reader.load(in: base))
            let candidates = [
                candidate("tracked.txt", in: base), candidate("mixed/clean.txt", in: base),
                candidate("untracked/inner", in: base, folder: true),
                candidate("untracked/inner/file with space.txt", in: base),
                candidate("untracked/inner/skip.tmp", in: base),
                candidate("cafe\u{301}/te\u{301}.txt", in: base),
            ]
            let statuses = await git.candidateStatuses(candidates, in: base, ambiguousPaths: [])
            let actual = candidates.map { statuses[Data($0.path.utf8)] }
            #expect(actual == [.modified, .modified, .untracked, .untracked, .ignored, .untracked])
        }
        let mixed = try #require(await status.previewMarks(in: "mixed", allowsPrecomposedName: true))
        #expect(mixed.status(of: "clean.txt", isDirectory: false) == .modified)
        #expect(mixed.status(of: "untracked.txt", isDirectory: false) == .untracked)
        #expect(mixed.status(of: "skip.tmp", isDirectory: false) == .ignored)
        let onlyIgnored = try #require(await status.previewMarks(in: "only-ignored", allowsPrecomposedName: true))
        #expect(onlyIgnored.status(of: "file.tmp", isDirectory: false) == .ignored)
        #expect(await status.previewMarks(in: "untracked", allowsPrecomposedName: true) == nil)
        let collapsed = try #require(await status.previewMarks(in: "ignored", allowsPrecomposedName: true))
        let direct = try #require(await reader.load(in: directory.appending(component: "ignored")))
        #expect(collapsed.status(of: "plain.txt", isDirectory: false) == .ignored)
        #expect(collapsed.status(of: "deep", isDirectory: true) == .ignored)
        #expect(direct.status(of: "plain.txt", isDirectory: false) == .ignored)
        #expect(direct.status(of: "deep", isDirectory: true) == .ignored)
        #expect(status.status(of: "tracked-in-ignored", isDirectory: true) == .descendantChanged)
        let trackedInside = try #require(await status.previewMarks(in: "tracked-in-ignored", allowsPrecomposedName: true))
        #expect(trackedInside.status(of: "keep.txt", isDirectory: false) == .modified)
        #expect(trackedInside.status(of: "skip.txt", isDirectory: false) == .ignored)
        let mixedEntry = FileEntry(url: directory.appending(component: "mixed"), isDirectory: true, values: nil)
        #expect(await GitStatusReader.previewChild(mixedEntry, of: directory) == "mixed")

        let untracked = try #require(await reader.load(in: directory.appending(path: "untracked/inner")))
        #expect(untracked.status(of: "file with space.txt", isDirectory: false) == .untracked)
        #expect(untracked.status(of: "skip.tmp", isDirectory: false) == .ignored)
        let unicode = try #require(await reader.load(in: directory.appending(component: "cafe\u{301}")))
        #expect(unicode.status(of: "te\u{301}.txt", isDirectory: false) == .untracked)
        let ignored = try #require(await reader.load(in: directory.appending(path: "ignored/deep")))
        #expect(ignored.status(of: "file.txt", isDirectory: false) == .ignored)
        let indexAfter = try Data(contentsOf: index)
        let dateAfter = try index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(indexAfter == indexBefore)
        #expect(dateAfter == modificationDate)

        try runFixtureGit(git, in: directory, arguments: ["init", "-q", "-b", "nested"])
        let nestedEntry = FileEntry(url: directory, isDirectory: true, values: nil)
        #expect(await GitStatusReader.previewChild(nestedEntry, of: root) == nil)
        let nested = try #require(await reader.load(in: directory))
        #expect(nested.branch == "nested")
        #expect(nested.status(of: "tracked.txt", isDirectory: false) == .untracked)
        #expect(await reader.load(in: directory.appending(component: ".git")) == nil)
        #expect(await reader.load(in: configurationHome) == nil)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitWorktreeCancelsAndReapsGitBeforeReturning() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "fixture"])
        let config = root.appending(path: ".git/config")
        try FileManager.default.removeItem(at: config)
        try #require(mkfifo(config.path, 0o600) == 0)
        let worktree = try #require(GitWorktree(containing: root, isCancelled: { false }))
        var pid: pid_t?
        defer { if let pid, kill(pid, 0) == 0 { _ = kill(pid, SIGKILL) } }
        var remainingBytes = 1024
        let end = worktree.read(["status", "--porcelain=v2", "-z"], executable: git,
                                configurationHome: configurationHome, mode: .status,
                                deadline: ContinuousClock.now.advanced(by: .seconds(1)),
                                isCancelled: { pid != nil }, remainingBytes: &remainingBytes,
                                didStart: { started in
            #expect(kill(started, 0) == 0)
            pid = started
        }, visit: { _ in true })
        let started = try #require(pid)
        #expect(end == .stopped)
        #expect(kill(started, 0) == -1 && errno == ESRCH)
    }
}

@Test func previewChildResolvesADirectoryLinkWithoutEntryAttributes() async throws {
    try await withWorkspace { root, _, _ in
        let target = root.appending(component: "target")
        let link = root.appending(component: "link")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let entry = FileEntry(url: link, isDirectory: true, values: nil)
        #expect(!entry.isSymbolicLink)
        #expect(await GitStatusReader.previewChild(entry, of: root) == "target")
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func realGitStatusUsesLinkedWorktreesAndSubmodulesAndSkipsBareRepositories() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "fixture"])
        try runFixtureGit(git, in: root, arguments: [
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "fixture",
        ])
        let linked = root.appending(component: "linked")
        try runFixtureGit(git, in: root, arguments: ["worktree", "add", "-q", "--detach", linked.path])
        let reader = GitStatusReader(configurationHome: configurationHome)
        let status = try #require(await reader.load(in: linked))
        #expect(status.branch.count == 12)
        let isHex = status.branch.allSatisfy(\.isHexDigit)
        #expect(isHex)

        try runFixtureGit(git, in: linked, arguments: [
            "-c", "protocol.file.allow=always", "submodule", "add", "-q", "--", root.path, "deps/module",
        ])
        let commit = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "submodule"]
        try runFixtureGit(git, in: linked, arguments: commit)
        let module = linked.appending(path: "deps/module")
        try Data().write(to: module.appending(component: "untracked.txt"))
        let moduleStatus = try #require(await reader.load(in: module))
        #expect(moduleStatus.branch == "fixture")
        #expect(moduleStatus.status(of: "untracked.txt", isDirectory: false) == .untracked)
        let beforeModuleCommit = try #require(await reader.load(in: linked))
        #expect(beforeModuleCommit.status(of: "deps", isDirectory: true) == nil)
        try runFixtureGit(git, in: module, arguments: commit + ["--allow-empty"])
        let afterModuleCommit = try #require(await reader.load(in: linked))
        #expect(afterModuleCommit.status(of: "deps", isDirectory: true) == .descendantChanged)
        let changes = try await reader.changes(in: linked).get()
        #expect(changes.count == 0)
        let nested = try await reader.changes(in: module).get()
        #expect(await nested.candidates(matching: "").map(\.displayPath) == ["untracked.txt"])

        let bare = root.appending(component: "bare")
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: false)
        try runFixtureGit(git, in: bare, arguments: ["init", "--bare", "-q", ".git"])
        #expect(await reader.load(in: bare) == nil)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitStatusTimesOutWhenGitCannotReadTheConfiguration() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "fixture"])
        let config = root.appending(path: ".git/config")
        try FileManager.default.removeItem(at: config)
        try #require(mkfifo(config.path, 0o600) == 0)
        let reader = GitStatusReader(configurationHome: configurationHome, timeLimit: .milliseconds(150))
        let start = ContinuousClock.now
        #expect(await reader.load(in: root) == nil)
        let elapsed = start.duration(to: .now)
        #expect(elapsed >= .milliseconds(150))
        #expect(elapsed < .seconds(3))
        guard case .failure(.timedOut) = await reader.changes(in: root) else {
            Issue.record("変更の取得が時間上限で打ち切られませんでした")
            return
        }
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitStatusAndDescendantListingDoNotRunRepositoryCommands() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "fixture"])
        let tracked = root.appending(component: "tracked.txt")
        try Data("initial\n".utf8).write(to: tracked)
        try Data("*.txt filter=fixture\n".utf8).write(to: root.appending(component: ".gitattributes"))
        try runFixtureGit(git, in: root, arguments: ["add", "--", "."])
        try runFixtureGit(git, in: root, arguments: [
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture",
        ])

        let hooks = configurationHome.appending(component: "hooks")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: false)
        let clean = configurationHome.appending(component: "clean")
        let monitor = configurationHome.appending(component: "fsmonitor")
        let hook = hooks.appending(component: "post-index-change")
        let filterProcess = configurationHome.appending(component: "process")
        for script in [clean, monitor, hook, filterProcess] {
            try Data("#!/bin/sh\n/usr/bin/touch \"$0.marker\"\n/bin/cat\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        try runFixtureGit(git, in: root, arguments: ["config", "filter.fixture.clean", clean.path])
        try runFixtureGit(git, in: root, arguments: ["config", "core.fsmonitor", monitor.path])
        try runFixtureGit(git, in: root, arguments: ["config", "core.hooksPath", hooks.path])
        try Data("changed\n".utf8).write(to: tracked)
        // Git が実際に clean を呼ぶ入力であることを、保護のないコマンドで確かめる。
        try runFixtureGit(git, in: root, arguments: ["-c", "core.fsmonitor=false", "status", "--short"])
        let cleanMarker = clean.appendingPathExtension("marker")
        try #require(FileManager.default.fileExists(atPath: cleanMarker.path))
        try FileManager.default.removeItem(at: cleanMarker)

        let reader = GitStatusReader(configurationHome: configurationHome)
        let status = try #require(await reader.load(in: root))
        #expect(status.status(of: "tracked.txt", isDirectory: false) == .modified)
        #expect(!FileManager.default.fileExists(atPath: cleanMarker.path))
        try runFixtureGit(git, in: root, arguments: ["config", "filter.fixture.process", filterProcess.path])
        let filteredStatus = try #require(await reader.load(in: root))
        #expect(filteredStatus.status(of: "tracked.txt", isDirectory: false) == .modified)
        try runFixtureGit(git, in: root, arguments: ["config", "filter.fixture.required", "true"])
        let requiredStatus = try #require(await reader.load(in: root))
        #expect(requiredStatus.branch == "fixture")
        #expect(requiredStatus.status(of: "tracked.txt", isDirectory: false) == .modified)
        let changes = try await reader.changes(in: root).get()
        #expect(await changes.candidates(matching: "tracked.txt").first?.gitStatus == .modified)

        let listing = GitDescendantListing(configurationHome: configurationHome)
        let request = GitDescendantListing.Request(directory: root, deadline: ContinuousClock.now + .seconds(3))
        var remaining = GitDescendantListing.outputLimit
        var output = Data()
        let end = listing.read(request, { false }, &remaining) { bytes in
            output.append(bytes)
            return true
        }
        #expect(end == .finished)
        #expect(output.split(separator: 0).contains(Data("tracked.txt".utf8)))
        for script in [clean, monitor, hook, filterProcess] {
            #expect(!FileManager.default.fileExists(atPath: script.appendingPathExtension("marker").path))
        }
    }
}

@Test func gitFilterRetryKeepsEightKiBAndRetriesFourDifferentFilters() {
    let filters = GitFilterRetry()
    for index in 1...5 {
        let message = Array("fatal: file: clean filter 'filter\(index)' failed\n".utf8)
        filters.receive(Array(repeating: 0x78, count: 8 * 1024)[...])
        filters.receive(message[...])
        filters.receive(Array(repeating: 0x78, count: 8 * 1024 - message.count)[...])
        #expect(filters.retry() == (index <= 4))
    }
    let outside = GitFilterRetry()
    outside.receive(Array("fatal: file: clean filter 'old' failed\n".utf8)[...])
    outside.receive(Array(repeating: 0x78, count: 8 * 1024)[...])
    #expect(!outside.retry())
}

@Test(.enabled(if: GitWorktree.executable() != nil))
func gitStatusRetriesDifferentRequiredFiltersWithoutRunningThem() async throws {
    try await withWorkspace { root, _, configurationHome in
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "fixture"])
        let script = configurationHome.appending(component: "clean")
        let marker = script.appendingPathExtension("marker")
        try Data("#!/bin/sh\n/usr/bin/touch \"$0.marker\"\nprintf 'filtered\\n'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let files = ["first.txt", "second.txt"]
        let attributes = "first.txt filter=fixture.first\nsecond.txt filter=fixture-second\n"
        try Data(attributes.utf8).write(to: root.appending(component: ".gitattributes"))
        for name in ["fixture.first", "fixture-second"] {
            try runFixtureGit(git, in: root, arguments: ["config", "filter.\(name).clean", script.path])
            try runFixtureGit(git, in: root, arguments: ["config", "filter.\(name).required", "true"])
        }
        for name in files { try Data("original\n".utf8).write(to: root.appending(component: name)) }
        try runFixtureGit(git, in: root, arguments: ["add", "--", "."])
        try runFixtureGit(git, in: root, arguments: [
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture",
        ])
        try FileManager.default.removeItem(at: marker)
        for name in files {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                  ofItemAtPath: root.appending(component: name).path)
        }
        let config = root.appending(path: ".git/config")
        let originalConfig = try Data(contentsOf: config)

        let status = try #require(await GitStatusReader(configurationHome: configurationHome).load(in: root))
        #expect(status.branch == "fixture")
        for name in files { #expect(status.status(of: name, isDirectory: false) == .modified) }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let currentConfig = try Data(contentsOf: config)
        #expect(currentConfig == originalConfig)
    }
}
