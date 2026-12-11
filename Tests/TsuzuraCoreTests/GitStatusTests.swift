import Darwin
import Foundation
import Testing
@testable import TsuzuraCore

@Test func gitStatusParsesPorcelainRecordsAndAggregatesOnlyTheCurrentFolder() throws {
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
        try write(".gitignore", "ignored/\n*.tmp\n")
        try write("target [files]/mixed/clean.txt", "clean")
        try write("target [files]/tracked.txt", "original")
        try write("target [files]/deleted/file.txt")
        try runFixtureGit(git, in: root, arguments: ["add", "--", "."])
        try runFixtureGit(git, in: root, arguments: [
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture",
        ])

        let directory = root.appending(component: "target [files]")
        try write("target [files]/tracked.txt", "changed contents")
        try write("target [files]/added.txt")
        try write("target [files]/mixed/untracked.txt")
        try write("target [files]/untracked/inner/file with space.txt")
        try write("target [files]/untracked/inner/skip.tmp")
        try write("target [files]/ignored/deep/file.txt")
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
        let nested = try #require(await reader.load(in: directory))
        #expect(nested.branch == "nested")
        #expect(nested.status(of: "tracked.txt", isDirectory: false) == .untracked)
        #expect(await reader.load(in: directory.appending(component: ".git")) == nil)
        #expect(await reader.load(in: configurationHome) == nil)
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
