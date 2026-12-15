import Darwin
import Foundation
import Testing
@testable import TsuzuraCore

private struct Repository {
    let root: URL
    let home: URL
    let reader: GitViewReader

    init(root: URL, home: URL) throws {
        self.root = root
        self.home = home
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "main"])
        let tree = try #require(GitWorktree(containing: root, isCancelled: { false }))
        reader = GitViewReader(root: root, worktree: tree, executable: git, configurationHome: home)
        try run("config", "user.name", "テスト")
        try run("config", "user.email", "test@example.invalid")
    }

    func run(_ args: String...) throws {
        try runFixtureGit(reader.executable, in: root, arguments: args)
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func commit(_ subject: String) throws {
        try run("add", "-A")
        try run("commit", "-qm", subject)
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
struct GitViewTests {
    @Test func symlinkBlobContainsItsTargetButWorkingCopyDoesNotFollowIt() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let link = root.appending(component: "link")
            try repo.write("inside", "リンク先の本文")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "inside")
            try repo.commit("link")
            let hash = try #require(try await repo.reader.graph().head)
            let committed = try await repo.reader.files(for: .commit(hash))
            let blob = try #require(committed.first { $0.path == "link" })
            #expect(try await repo.reader.content(of: blob) == .text(old: nil, new: "inside"))

            let outside = home.appending(component: "outside")
            try Data("外の本文".utf8).write(to: outside)
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let changes = try await repo.reader.files(for: .uncommitted)
            let modified = try #require(changes.first { $0.path == "link" })
            #expect(modified.status == .modified)
            #expect(try await repo.reader.content(of: modified) == .unreadable)
        }
    }

    @Test func submoduleIgnoresInternalEditsAndReportsGitlinkChangesAsBinary() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let source = try Repository(root: home, home: root)
            try source.write("a", "元")
            try source.commit("base")
            try repo.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", "--", home.path, "module")
            try repo.commit("submodule")
            try repo.write("module/a", "変更")
            let status = GitStatusReader(configurationHome: home)
            let listing = try #require(await status.load(in: root))
            #expect(listing.status(of: "module", isDirectory: true) == nil)
            #expect(try await status.changes(in: root).get().count == 0)
            #expect(try await repo.reader.graph().dirtyCount == 0)
            #expect(try await repo.reader.files(for: .uncommitted).isEmpty)

            try repo.run("-C", root.appending(component: "module").path, "-c", "user.name=Fixture",
                         "-c", "user.email=fixture@example.invalid", "commit", "-qam", "advance")
            #expect(try await repo.reader.graph().dirtyCount == 1)
            let work = try await repo.reader.files(for: .uncommitted)
            try repo.commit("update gitlink")
            let hash = try #require(try await repo.reader.graph().head)
            let committed = try await repo.reader.files(for: .commit(hash))
            for files in [work, committed] {
                #expect(files.map(\.path) == ["module"])
                let gitlink = try #require(files.first)
                #expect(gitlink.status == .modified)
                #expect(try await repo.reader.content(of: gitlink) == .binary)
            }
        }
    }

    @Test func invalidUTF8PathDoesNotHideOtherFilesOrOpenItsReplacement() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let replacement = "a\u{fffd}"
            try repo.write(replacement, "別のファイル")
            try repo.write("b", "本文")
            try repo.commit("files")
            let hash = try #require(try await repo.reader.graph().head)
            let files = try await repo.reader.files(for: .commit(hash))
            let blob = try #require(files.first { $0.path == "b" }?.newBlob)
            // macOS で作れない名前を含む Git の出力を再現する。実在する置換文字のパスも同時に含める。
            let invalid = Data([0x61, 0xff])
            let paths = [invalid, Data(replacement.utf8), Data("b".utf8)]
            var raw = Data()
            var stats = Data()
            let zero = String(repeating: "0", count: blob.count)
            for path in paths {
                raw.append(contentsOf: ":000000 100644 \(zero) \(blob) A\0".utf8)
                raw.append(path)
                raw.append(0)
                stats.append(contentsOf: "1\t0\t".utf8)
                stats.append(path)
                stats.append(0)
            }
            let work = try GitViewRead.parseDiff(raw + stats, workingCopy: true)
            #expect(work.map(\.path) == [replacement, replacement, "b"])
            #expect(work.map(\.rawPath) == paths)
            try #require(work.count == 3)
            #expect(try await repo.reader.content(of: work[0]) == .unreadable)
            #expect(try await repo.reader.content(of: work[1]) == .text(old: nil, new: "別のファイル"))
            #expect(try await repo.reader.content(of: work[2]) == .text(old: nil, new: "本文"))
            var state = GitViewState()
            let graph = try await repo.reader.graph()
            state.reload(graph)
            state.setFiles(work, for: state.revision)
            state.selectFile(at: 1)
            state.reload(graph)
            state.setFiles(work, for: state.revision)
            #expect(state.fileIndex == 1)
            let committed = try GitViewRead.parseDiff(raw + stats, workingCopy: false)
            let first = try #require(committed.first)
            #expect(try await repo.reader.content(of: first) == .text(old: nil, new: "本文"))
        }
    }

    @Test func innermostWorktreeAndOnlyItsChangesAreShown() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            await #expect(throws: GitViewError.noWorktree) { try await GitViewReader.open(in: home) }
            let linked = home.appending(component: "linked", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "linked", linked.path)
            try repo.write("base", "元の作業ツリーだけを変更")
            let alias = root.appending(component: "alias", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: linked)
            let reader = try await GitViewReader.open(in: alias)
            #expect(reader.root == alias)
            let graph = try await reader.graph()
            #expect(graph.branch == "refs/heads/linked" && graph.dirtyCount == 0)
            #expect(try await reader.files(for: .uncommitted).isEmpty)
            try Data("別の作業ツリー".utf8).write(to: linked.appending(component: "base"))
            let files = try await reader.files(for: .uncommitted)
            let file = try #require(files.first)
            #expect(try await reader.content(of: file) == .text(old: "元", new: "別の作業ツリー"))
        }
    }

    @Test func refAndDetailLimitsKeepTrackingRefsAndReportIncompleteData() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "a")
            try repo.commit("root")
            try repo.run("tag", "v1")
            try repo.run("tag", "v2")
            try repo.run("remote", "add", "origin", home.path)
            for name in ["a", "b", "main"] { try repo.run("update-ref", "refs/remotes/origin/" + name, "HEAD") }
            try repo.run("branch", "-q", "--set-upstream-to=origin/main", "main")
            var reader = repo.reader
            reader.limits.refs = 1
            let graph = try await reader.graph()
            #expect(graph.remoteRefsTruncated && graph.tagsTruncated)
            #expect(graph.refs.count == 3 && graph.tags.count == 1)
            #expect(graph.refs.contains { $0.ref == "refs/remotes/origin/main" })
            reader.limits.detailBytes = 1
            try repo.write("a", "dirty")
            let limited = try await reader.graph()
            #expect(limited.tagsUnavailable && limited.dirtyCount == nil)
            #expect(limited.commits.count == 1)
            try repo.run("branch", "extra")
            await #expect(throws: GitViewError.outputLimit) { try await reader.graph() }
        }
    }

    @Test func rootAndMergeCompareWithEmptyTreeAndFirstParent() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "土台\n")
            try repo.commit("最初")
            try repo.run("tag", "v1")
            try repo.run("switch", "-qc", "topic")
            try repo.write("branch", "枝\n")
            try repo.commit("枝")
            try repo.run("switch", "-q", "main")
            try repo.write("main", "幹")
            try repo.commit("幹")
            try repo.run("merge", "--no-ff", "-q", "-m", "マージ", "topic")
            try repo.run("tag", "-a", "v2", "-m", "注釈")
            let graph = try await repo.reader.graph()
            let first = try #require(graph.commits.last)
            let merge = try #require(graph.commits.first)
            #expect(graph.commits.count == 4)
            #expect(graph.initialSelection == .commit(merge.hash))
            #expect(graph.branch == "refs/heads/main")
            #expect(graph.defaultBranch == graph.branch)
            #expect(graph.tags.first { $0.ref == "refs/tags/v1" }?.hash == first.hash)
            #expect(graph.tags.first { $0.ref == "refs/tags/v2" }?.hash == merge.hash)
            #expect(merge.subject == "マージ" && merge.author == "テスト")
            #expect(merge.parents.count == 2)
            #expect(merge.parents.first == graph.commits.first { $0.subject == "幹" }?.hash)
            #expect(graph.unpushed.isEmpty)
            let files = try await repo.reader.files(for: .commit(merge.hash))
            #expect(files.map(\.path) == ["branch"])
            let added = try #require(files.first)
            #expect(try await repo.reader.content(of: added) == .text(old: nil, new: "枝\n"))
            let initial = try await repo.reader.files(for: .commit(first.hash))
            #expect(initial.map(\.path) == ["base"])
            let base = try #require(initial.first)
            #expect(try await repo.reader.content(of: base) == .text(old: nil, new: "土台\n"))
            let limited = try await repo.reader.graph(limit: 2)
            #expect(limited.hasMore && limited.commits.count == 2)
            try repo.run("switch", "-q", "--detach", first.hash)
            let detached = try await repo.reader.graph()
            #expect(detached.branch == nil)
            #expect(detached.head == first.hash)
            #expect(detached.commits.first?.hash == merge.hash)
            #expect(detached.initialSelection == .commit(first.hash))
        }
    }

    @Test func unbornHeadAndWorkingCopyIncludeUntrackedWithoutWritingIndex() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let empty = try await repo.reader.graph()
            #expect(empty.head == nil && empty.initialSelection == nil && empty.rows.isEmpty)
            try repo.write("a", "ステージ\n")
            try repo.run("add", "a")
            try repo.write("a", "作業ツリー\n")
            try repo.write("sub/新\t規\n.txt", "改行なし")
            let index = root.appending(path: ".git/index")
            let before = try Data(contentsOf: index)
            let graph = try await repo.reader.graph()
            #expect(graph.rows == [.uncommitted] && graph.initialSelection == .uncommitted)
            let files = try await repo.reader.files(for: .uncommitted)
            #expect(files.map(\.path) == ["sub/新\t規\n.txt", "a"])
            #expect(files.allSatisfy { $0.status == .added })
            let untracked = try #require(files.first)
            let tracked = try #require(files.last)
            // status と diff のどちらも、出力中のオフセットを持つスライスを一覧に残さない。
            #expect(untracked.rawPath.startIndex == 0)
            #expect(tracked.rawPath.startIndex == 0)
            #expect(try await repo.reader.content(of: untracked) == .text(old: nil, new: "改行なし"))
            #expect(try await repo.reader.content(of: tracked) == .text(old: nil, new: "作業ツリー\n"))
            #expect(try Data(contentsOf: index) == before)
        }
    }

    @Test func changesReadDiskAndCommittedBlobsIndependently() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "元\n")
            try repo.write("old", "名前だけ\n")
            try repo.write("gone", "削除\n")
            try repo.write(".gitignore", "ignored\n")
            try repo.commit("root")
            try repo.run("mv", "old", "renamed\tfile")
            try repo.run("rm", "-q", "gone")
            try repo.write("a", "ステージ\n")
            try repo.write("bin", "\0a")
            try repo.run("add", "a", "bin")
            try repo.write("a", "最新\n増加\n")
            try repo.write("ignored", "無視")
            try repo.write("z", "未追跡")
            let graph = try await repo.reader.graph()
            #expect(graph.dirtyCount == 5)
            #expect(graph.initialSelection == .uncommitted)
            let work = try await repo.reader.files(for: .uncommitted)
            #expect(work.map(\.path) == ["a", "bin", "gone", "renamed\tfile", "z"])
            try repo.commit("changes")
            let head = try #require(try await repo.reader.graph().head)
            let commit = try await repo.reader.files(for: .commit(head))
            for files in [work, commit] {
                #expect(files.map(\.status) == [.modified, .added, .deleted, .renamed, .added])
                let renamed = try #require(files.first { $0.status == .renamed })
                #expect(renamed.oldPath == "old")
                #expect(try await repo.reader.content(of: renamed) == .text(old: "名前だけ\n", new: "名前だけ\n"))
                let gone = try #require(files.first { $0.status == .deleted })
                #expect(try await repo.reader.content(of: gone) == .text(old: "削除\n", new: nil))
                let binary = try #require(files.first { $0.path == "bin" })
                #expect(try await repo.reader.content(of: binary) == .binary)
                let changed = try #require(files.first)
                #expect(changed.additions == 2 && changed.deletions == 1)
                #expect(try await repo.reader.content(of: changed) == .text(old: "元\n", new: "最新\n増加\n"))
            }
            try repo.write("a", "次の保存")
            let saved = try #require(work.first)
            let fixed = try #require(commit.first)
            #expect(try await repo.reader.content(of: saved) == .text(old: "元\n", new: "次の保存"))
            #expect(try await repo.reader.content(of: fixed) == .text(old: "元\n", new: "最新\n増加\n"))
        }
    }

    @Test func localTrackingAndDetachedHistoryUseOnlyVisibleAncestors() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "a")
            try repo.commit("base")
            try repo.run("remote", "add", "origin", home.path)
            try repo.run("update-ref", "refs/remotes/origin/main", "HEAD")
            try repo.run("branch", "-q", "--set-upstream-to=origin/main", "main")
            try repo.write("a", "b")
            try repo.commit("local")
            let graph = try await repo.reader.graph()
            let tip = try #require(graph.head)
            let mark = try #require(graph.unpushed.first)
            #expect(mark.name == "main" && mark.kind == .tracked)
            #expect(mark.commitIndices.map { graph.commits[$0].hash } == [tip])
            try repo.run("branch", "topic")
            let branch = try #require(graph.refs.first { $0.ref == "refs/heads/main" })
            #expect(branch.ahead == 1 && branch.behind == 0)
            try repo.run("switch", "-q", "--detach")
            try repo.write("a", "c")
            try repo.commit("detached")
            let next = try await repo.reader.graph()
            let detached = try #require(next.head)
            #expect(next.commits.first?.hash == detached)
            #expect(next.unpushed.count == 3)
            #expect(next.unpushed.contains { $0.name == "topic" && $0.kind == .noUpstream && $0.commitIndices == [1] })
            #expect(next.unpushed.contains { $0.name == root.lastPathComponent && $0.kind == .detached && $0.commitIndices == [0, 1] })
            #expect(next.branch == nil)
        }
    }

    @Test func diffLimitsAndCancellationNeverReturnPartialResults() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("file", "content\n")
            try repo.commit("root")
            let hash = try #require(try await repo.reader.graph().head)
            let files = try await repo.reader.files(for: .commit(hash))
            let file = try #require(files.first)
            var reader = repo.reader
            reader.limits.diffBytes = 60
            await #expect(throws: GitViewError.outputLimit) { try await reader.files(for: .commit(hash)) }
            await #expect(throws: GitViewError.outputLimit) { try await reader.content(of: file) }
            reader.limits.graphBytes = 20
            await #expect(throws: GitViewError.outputLimit) { try await reader.graph() }
            reader.limits.timeout = .zero
            await #expect(throws: GitViewError.timedOut) { try await reader.files(for: .uncommitted) }
            #expect(throws: GitViewError.invalidOutput) { try GitViewRead.parseDiff(Data("incomplete".utf8), workingCopy: true) }
            let task = Task { try await repo.reader.content(of: file, repeating: true) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            let start = ContinuousClock.now
            _ = try await repo.reader.files(for: .commit(hash), repeating: true)
            #expect(start.duration(to: .now) >= .milliseconds(150))
            await #expect(throws: GitViewError.unsupportedSelection) {
                try await repo.reader.files(for: .range(from: hash, to: hash))
            }
        }
    }

    @Test func binaryLinksAndLargeChanges() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let lines = String(repeating: "x\n", count: 5_000)
            try repo.write("exact", lines)
            try repo.write("over", lines + "x")
            try repo.write("large", String(repeating: "x", count: 512 * 1024 + 1))
            try repo.commit("sizes")
            let hash = try #require(try await repo.reader.graph().head)
            let files = try await repo.reader.files(for: .commit(hash))
            let exact = try #require(files.first { $0.path == "exact" })
            let over = try #require(files.first { $0.path == "over" })
            let large = try #require(files.first { $0.path == "large" })
            #expect(try await repo.reader.content(of: exact) == .text(old: nil, new: lines))
            #expect(try await repo.reader.content(of: over) == .deferred)
            #expect(try await repo.reader.content(of: over, explicit: true) == .text(old: nil, new: lines + "x"))
            #expect(try await repo.reader.content(of: large) == .tooLarge)
            try repo.write("untracked", lines + "x")
            try repo.write("binary", "a\0b")
            try repo.write("dir/file", "inside")
            let work = try await repo.reader.files(for: .uncommitted)
            let binary = try #require(work.first { $0.path == "binary" })
            let untracked = try #require(work.first { $0.path == "untracked" })
            let nested = try #require(work.first { $0.path == "dir/file" })
            #expect(try await repo.reader.content(of: binary) == .binary)
            #expect(try await repo.reader.content(of: untracked) == .deferred)
            let dir = root.appending(component: "dir")
            try FileManager.default.moveItem(at: dir, to: root.appending(component: "moved"))
            try Data("outside".utf8).write(to: home.appending(component: "file"))
            try FileManager.default.createSymbolicLink(at: dir, withDestinationURL: home)
            #expect(try await repo.reader.content(of: nested) == .unreadable)
        }
    }

    @Test func rawPipesHandlePartialWritesAndEmbeddedNuls() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("blob", "a\0b")
            try repo.commit("binary")
            let input = Data(String(repeating: "HEAD:blob\n", count: 20_000).utf8)
            var output = Data()
            var remaining = 2 * 1024 * 1024
            let end = repo.reader.worktree.run(["cat-file", "--batch"], input: input, executable: repo.reader.executable,
                                               configurationHome: home, mode: .status, deadline: .now + .seconds(10),
                                               isCancelled: { false }, remainingBytes: &remaining) { bytes, _ in
                output.append(contentsOf: bytes)
                return true
            }
            #expect(end == .finished)
            #expect(output.count { $0 == 0 } == 20_000)
            #expect(output.suffix(4).elementsEqual("a\0b\n".utf8))
        }
    }
}
