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
    @Test func stagingFolderPreservesIndexAndTrashesOnlyItsOwnNewFiles() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("src/a", "元")
            try repo.commit("初版")
            try repo.write("src/a", "ステージ")
            try repo.run("add", "src/a")
            try repo.write("src/a", "追記")
            try repo.write("src/sub/new", "新規")
            try repo.write("src2/a", "対象外")
            let changes = try await repo.reader.staging()
            let folder = GitViewState.Folder(firstFile: 0, depth: 1, prefix: Data("src/".utf8))
            let plan = try changes.plan(.discard, file: changes.files().last, folder: folder)
            #expect(plan.count == 2 && plan.trashCount == 1)
            let trash = home.appending(path: "trash")
            try await plan.execute { try FileManager.default.moveItem(at: $0, to: trash) }
            #expect(try String(contentsOf: trash, encoding: .utf8) == "新規")
            #expect(try String(contentsOf: root.appending(path: "src/a"), encoding: .utf8) == "ステージ")
            let updated = try await repo.reader.staging()
            #expect(updated.files().map(\.path) == ["src/a", "src2/a"])
            #expect(updated.files().map(\.stage) == [.staged, .unstaged])
            #expect(try updated.plan(.toggle, file: nil, folder: folder).operation == .unstage)
            #expect(try updated.plan(.toggleAll, file: nil, folder: folder).operation == .stage)
            #expect(try updated.plan(.discardAll, file: nil, folder: folder).singlePath == "src2/a")
            try repo.write("src/new", "未追跡")
            let separate = try await repo.reader.staging()
            let group = try separate.plan(.discard, file: nil, folder: folder)
            #expect(group.hasStagedChanges && group.singlePath == "src/new")
            let other = GitViewState.Folder(firstFile: 2, depth: 1, prefix: Data("src2/".utf8))
            #expect(try !separate.plan(.discard, file: nil, folder: other).hasStagedChanges)
        }
    }

    @Test func stagingFolderDoesNotUnstageDeletionOutsideRenamedDestination() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("before", "改名")
            try repo.write("src/keep", "残す")
            try repo.commit("初版")
            try repo.run("mv", "before", "src/after")
            let changes = try await repo.reader.staging()
            let folder = GitViewState.Folder(firstFile: 0, depth: 1, prefix: Data("src/".utf8))
            try await changes.plan(.toggle, file: nil, folder: folder).execute()
            let updated = try await repo.reader.staging().files()
            #expect(updated.map(\.path) == ["src/after", "before"])
            #expect(updated.map(\.stage) == [.unstaged, .staged])
        }
    }

    @Test func stagingChangesOnlyRequestedRowsAndRejectsStaleInput() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "基準\n")
            try repo.write("b", "残す\n")
            try repo.write("gone", "削除\n")
            try repo.commit("最初")
            try repo.write("a", "最初の編集\n")
            try repo.run("add", "a")
            try repo.write("a", "次の編集\n")
            try repo.write("b", "別の変更\n")
            try repo.write("new", "新規\n")
            try FileManager.default.removeItem(at: root.appending(path: "gone"))
            try repo.write("folder/1", "新規\n")
            try repo.write("folder/2", "新規\n")
            var graph = try await repo.reader.graph()
            #expect(graph.dirtyCount == 5)
            var changes = try await repo.reader.staging()
            for path in ["a", "b", "new", "gone", "folder/1", "folder/2", "folder/2", "folder/1", "gone", "new", "a", "b"] {
                let file = try #require(changes.files().first { $0.path == path })
                let result = try #require(try await changes.plan(.toggle, file: file).changeIndex())
                changes = result.staging
                let actual = try await repo.reader.staging()
                #expect(changes.files() == actual.files())
                #expect(changes.count == actual.count)
                // 未追跡のフォルダは1件に数えるので、中の1ファイルをステージすると件数が増える。
                let updated = result.dirtyCount.flatMap { graph.updateDirtyCount($0, for: .uncommitted) }
                #expect((updated != nil) == (path == "folder/1"))
                #expect(try await repo.reader.graph() == graph)
            }
            let pending = try changes.plan(.toggle, file: changes.files().first { $0.path == "a" })
            try repo.write("a", "別のプロセスの編集\n")
            await #expect(throws: GitViewError.self) { _ = try await pending.changeIndex() }
            #expect(try await repo.reader.staging().count == 0)
        }
    }

    @Test func stagingRequestsNewTreeWhenAnotherFileWasRewritten() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("b", "基準\n")
            try repo.commit("最初")
            try repo.write("b", "見えている編集\n")
            for name in ["1", "2"] { try repo.write("folder/\(name)", "新規\n") }
            let changes = try await repo.reader.staging()
            let plan = try changes.plan(.toggle, file: changes.files().first { $0.path == "folder/1" })
            // 変更行数もgit statusも同じまま、操作していないファイルの中身だけが替わる。
            try repo.write("b", "見せていない編集\n")
            let result = try await plan.changeIndex()
            #expect(result == nil)
            let actual = try await repo.reader.staging()
            #expect(actual.count == 1)
            #expect(actual.files().first { $0.path == "b" } == changes.files().first { $0.path == "b" })
        }
    }

    @Test func stagingCancelsOutChangesAndRequestsNewTree() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "元")
            try repo.commit("最初")
            try repo.write("a", "変更")
            try repo.run("add", "a")
            try repo.write("a", "元")
            let changes = try await repo.reader.staging()
            let plan = try changes.plan(.toggleAll, file: nil)
            let result = try await plan.changeIndex()
            #expect(result == nil)
            #expect(try await repo.reader.staging().files().isEmpty)
        }
    }

    @Test func stagingDiscardsIntentToAddViaTrash() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "最初")
            try repo.commit("初版")
            try repo.write("new.txt", "新しい本文")
            try repo.run("add", "-N", "new.txt")
            let plan = try await repo.reader.staging().plan(.discardAll, file: nil)
            try #require(plan.trashCount == 1)
            let destination = home.appending(path: "trashed")
            try await plan.execute { try FileManager.default.moveItem(at: $0, to: destination) }
            #expect(try String(contentsOf: destination, encoding: .utf8) == "新しい本文")
            #expect(try await repo.reader.staging().files().isEmpty)
        }
    }

    @Test func stagingRespectsCommitHookGlobsAndIgnoresNestedRepository() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a.txt", "最初")
            try repo.run("init", "-q", "nested")
            let hook = root.appending(path: ".git/hooks/pre-commit")
            try repo.write(".git/hooks/pre-commit", """
                #!/bin/sh
                test -z "$GIT_DIR$GIT_WORK_TREE" || exit 1
                test "$(git diff --cached --name-only -- '*.txt')" = a.txt || exit 1

                """)
            try #require(chmod(hook.path, 0o755) == 0)
            let changes = try await repo.reader.staging()
            try #require(changes.files().map(\.path) == ["a.txt"])
            try await changes.plan(.toggleAll, file: nil).execute()
            try await repo.reader.staging().plan(.commit, file: nil).execute(message: "検査済み")
            #expect(try await repo.reader.graph().commits.first?.subject == "検査済み")
        }
    }

    @Test func stagingHandlesSymlinksAndIgnoresUnrelatedEdits() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let link = root.appending(path: "docs/link")
            try repo.write("docs/target", "元")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target")
            let changes = try await repo.reader.staging()
            let file = try #require(changes.files().first { $0.path == "docs/link" })
            try repo.write("other", "別の変更")
            try await changes.plan(.toggle, file: file).execute()
            let staged = try await repo.reader.staging()
            try #require(staged.count == 1)
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "missing")
            let mixed = try await repo.reader.staging()
            try await mixed.plan(.discard, file: file).execute()
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "target")
            try await staged.plan(.toggleAll, file: nil).execute()
            #expect(try await repo.reader.staging().count == 3)
        }
    }

    @Test func stagingTargetsOnlySelectedWorktreeAndHandlesRenames() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("before", "元")
            try repo.commit("初版")
            let side = home.appending(component: "side", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "side", side.path)
            try repo.run("-C", side.path, "mv", "before", "after")
            try repo.write("before", "main")
            let graph = try await repo.reader.graph()
            let tree = try #require(graph.worktrees.first { !$0.current })
            let reader = try #require(await repo.reader.opening(worktree: tree.root, expected: tree.identity))
            var changes = try await reader.staging()
            #expect(changes.branch == "side" && changes.repository == graph.syncRepository)
            let rename = try #require(changes.files().first)
            #expect(rename.status == .renamed && rename.stage == .staged)
            try await changes.plan(.toggle, file: rename).execute()
            changes = try await reader.staging()
            #expect(changes.count == 0 && changes.files().count == 2)
            try await changes.plan(.toggleAll, file: nil).execute()
            try await reader.staging().plan(.commit, file: nil).execute(message: "改名")
            #expect(try await reader.graph().head != graph.head)
            #expect(try await repo.reader.graph().head == graph.head)
            #expect(try await repo.reader.staging().count == 0)
            #expect(try String(contentsOf: root.appending(path: "before"), encoding: .utf8) == "main")
        }
    }

    @Test func stagingTrashFailureKeepsUntrackedFile() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("new", "残す")
            let changes = try await repo.reader.staging()
            let plan = try changes.plan(.discard, file: changes.files().first)
            await #expect(throws: POSIXError.self) {
                try await plan.execute { _ in throw POSIXError(.EACCES) }
            }
            #expect(try String(contentsOf: root.appending(path: "new"), encoding: .utf8) == "残す")
        }
    }

    @Test func stagingMixedFileAndDiscardPreserveIndex() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "元")
            try repo.write("gone", "復元")
            try repo.commit("最初")
            try repo.write("a", "ステージ")
            let changes = try await repo.reader.staging()
            try await changes.plan(.toggle, file: changes.files().first).execute()
            try repo.write("a", "元")
            try FileManager.default.removeItem(at: root.appending(path: "gone"))
            try repo.write("new", "未追跡")
            try repo.write(".gitignore", "ignored\n")
            try repo.run("add", ".gitignore")
            try repo.write("ignored", "残す")
            let mixed = try await repo.reader.staging()
            let work = try #require(mixed.files().first { $0.path == "a" })
            let cached = try #require(mixed.files(preferStaged: work).first { $0.path == "a" })
            #expect(work.stage == .partial && !work.showsStaged && cached.showsStaged)
            #expect(try await repo.reader.content(of: work) == .text(old: "ステージ", new: "元"))
            #expect(try await repo.reader.content(of: cached) == .text(old: "元", new: "ステージ"))
            let discard = try mixed.plan(.discardAll, file: nil)
            #expect(discard.count == 3 && discard.trashCount == 1)
            #expect(discard.deletedCount == 1)
            let preview = discard.discardPreview(in: mixed.files(preferStaged: work), limit: 5)
            #expect(preview.map(\.path) == ["a", "gone", "new"])
            #expect(preview.first?.workingCopy == true)
            try await discard.execute { url in
                #expect(url.lastPathComponent == "new")
                try FileManager.default.moveItem(at: url, to: home.appending(path: "trashed"))
            }
            #expect(try String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "ステージ")
            #expect(try String(contentsOf: root.appending(path: "gone"), encoding: .utf8) == "復元")
            #expect(try String(contentsOf: root.appending(path: "ignored"), encoding: .utf8) == "残す")
            #expect(try await repo.reader.staging().files().allSatisfy { $0.stage == .staged })
        }
    }

    @Test func stagingUnbornLiteralPathsAndCommitOnlyIndex() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write(":*\n.txt", "first")
            try repo.write("a.txt", "next")
            var changes = try await repo.reader.staging()
            let file = try #require(changes.files().first { $0.path == ":*\n.txt" })
            try await changes.plan(.toggle, file: file).execute()
            changes = try await repo.reader.staging()
            #expect(changes.count == 1)
            try await changes.plan(.toggleAll, file: nil).execute()
            changes = try await repo.reader.staging()
            #expect(changes.count == 2)
            try await changes.plan(.toggleAll, file: nil).execute()
            changes = try await repo.reader.staging()
            #expect(changes.count == 0)
            try await changes.plan(.toggle, file: file).execute()
            let commit = try await repo.reader.staging().plan(.commit, file: nil)
            try repo.write(":*\n.txt", "later")
            try await commit.execute(message: "最初\n\n本文\n")
            #expect(try await repo.reader.graph().commits.first?.subject == "最初")
            let remaining = try await repo.reader.staging()
            #expect(remaining.count == 0 && remaining.files().count == 2)
            let later = try #require(remaining.files().first { $0.path == file.path })
            #expect(try await repo.reader.content(of: later) == .text(old: "first", new: "later"))
        }
    }

    @Test func stagingStopsAfterExternalEditOrIndexChange() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "最初")
            try repo.commit("最初")
            try repo.write("a", "変更")
            let discard = try await repo.reader.staging().plan(.discardAll, file: nil)
            try repo.write("a", "更新")
            await #expect(throws: GitViewError.self) { try await discard.execute() }
            #expect(try String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "更新")
            try repo.run("add", "a")
            let plan = try await repo.reader.staging().plan(.commit, file: nil)
            try repo.write("a", "差し替え")
            try repo.run("add", "a")
            await #expect(throws: GitViewError.self) { try await plan.execute(message: "別の内容") }
            #expect(try await repo.reader.graph().commits.count == 1)
        }
    }

    /// 照合が済んでから書き込むまでの間に、ほかのプロセスがインデックスかブランチを替える。
    @Test(arguments: ["replace", "add", "branch"]) func commitRefusesChangesMadeAfterTheCheck(change: String) async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "最初")
            try repo.commit("最初")
            try repo.run("branch", "other")
            try repo.write("a", "確かめた内容")
            try repo.run("add", "a")
            let plan = try await repo.reader.staging().plan(.commit, file: nil)
            var refusal = ""
            do {
                try await plan.execute(message: "二版", trash: { _ in }, checked: {
                    switch change {
                    case "replace":
                        try repo.write("a", "差し替え")
                        try repo.run("add", "a")
                    case "add":
                        try repo.write("late", "割り込み")
                        try repo.run("add", "late")
                    default: try repo.run("symbolic-ref", "HEAD", "refs/heads/other")
                    }
                })
            } catch GitViewError.failed(let message) { refusal = message }
            #expect(refusal == "ブランチまたはステージが変わりました。変更を確認してください")
            #expect(try await repo.reader.graph().commits.count == 1)
        }
    }

    @Test func commitRefusesARedirectedWorktree() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root.resolvingSymlinksInPath(), home: home)
            let other = home.appending(component: "elsewhere", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            try repo.write("a", "最初")
            try repo.run("add", "a")
            try repo.run("config", "core.worktree", other.path)
            let plan = try await repo.reader.staging().plan(.commit, file: nil)
            var refusal = ""
            do { try await plan.execute(message: "最初") } catch let error as GitSync.Failure { refusal = error.message }
            #expect(refusal.contains("core.worktree"))
            #expect(try await repo.reader.graph().commits.isEmpty)
            // 同じ作業ツリーを指す設定では、最初のコミットもできる。
            try repo.run("config", "core.worktree", repo.root.path)
            try await plan.execute(message: "最初")
            #expect(try await repo.reader.graph().commits.map(\.subject) == ["最初"])
        }
    }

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
            let changes = try await repo.reader.staging()
            #expect(throws: GitViewError.self) {
                _ = try changes.plan(.discard, file: changes.files().first)
            }
            try repo.write("new", "新規")
            let withNew = try await repo.reader.staging()
            let discard = try withNew.plan(.discardAll, file: nil)
            #expect(discard.skipped == 1)
            #expect(discard.discardPreview(in: withNew.files(), limit: 5).map(\.path) == ["new"])
            try FileManager.default.removeItem(at: root.appending(path: "new"))
            let pending = try changes.plan(.toggleAll, file: nil)
            try repo.run("-C", root.appending(component: "module").path, "-c", "user.name=Fixture",
                         "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "advance again")
            await #expect(throws: GitViewError.self) { try await pending.execute() }
            try await repo.reader.staging().plan(.toggleAll, file: nil).execute()
            #expect(try await repo.reader.staging().files().first?.stage == .staged)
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

    @Test func listingInSubmoduleUsesItsOwnFolderForBranchWithoutWorktree() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let source = try Repository(root: home, home: root)
            try source.write("a", "元")
            try source.commit("base")
            try repo.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", "--", home.path, "module")
            try repo.run("-C", "module", "branch", "feature")
            let reader = try await GitViewReader.open(in: root.appending(component: "module"))
            var graph = try await reader.graph()
            let head = try #require(graph.head)
            let ref = "refs/heads/feature"
            #expect(graph.worktreeSource(for: .commit(head), pin: .branch(ref)) == .row)
            graph.worktreesUnavailable = true
            #expect(graph.worktreeSource(for: .commit(head), pin: .branch(ref)) == .unavailable(ref))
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

    @Test func otherWorktreesGetTheirOwnUncommittedRowsReadWithTheirReaders() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            let side = home.appending(component: "side", directoryHint: .isDirectory)
            let trial = home.appending(component: "trial", directoryHint: .isDirectory)
            let clean = home.appending(component: "clean", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "side", side.path)
            try repo.run("worktree", "add", "-q", "--detach", trial.path)
            try repo.run("worktree", "add", "-q", "-b", "clean", clean.path)
            try Data("sideの変更".utf8).write(to: side.appending(component: "base"))
            try Data("新規".utf8).write(to: trial.appending(component: "new"))
            try Data("追加".utf8).write(to: trial.appending(component: "more"))
            // sideのHEADをmainより先へ進める。HEADの遠い行ほど上に並ぶ
            try runFixtureGit(repo.reader.executable, in: side, arguments: ["commit", "-qam", "side"])
            try Data("さらに".utf8).write(to: side.appending(component: "base"))
            try repo.write("base", "mainの変更")

            let graph = try await repo.reader.graph()
            let real = { (url: URL) in url.resolvingSymlinksInPath().path }
            // 同じ位置のHEADでは `git worktree list` の順(.git/worktrees の名前順)を保つ
            #expect(graph.worktrees.map { real(URL(filePath: $0.root)) }
                == [root, clean, trial, side].map(real))
            #expect(graph.worktrees.map(\.dirtyCount) == [1, 0, 2, 1])
            #expect(graph.worktrees.map(\.primary) == [true, false, false, false])
            #expect(graph.worktrees.map(\.current) == [true, false, false, false])
            #expect(graph.worktrees[2].branch == nil && graph.worktrees[3].branch == "refs/heads/side")
            // sideのコミットも履歴に入る
            #expect(graph.commits.map(\.subject).contains("side"))
            // 変更の無いworktreeは行を出さない
            let trialRoot = graph.worktrees[2].root, sideRoot = graph.worktrees[3].root
            #expect(graph.worktreeRows == [.uncommitted, .worktree(trialRoot), .worktree(sideRoot)])
            #expect(graph.rows.count == 3 + graph.commits.count)

            let trialReader = try #require(await repo.reader.opening(worktree: trialRoot))
            let files = try await trialReader.files(for: .worktree(trialRoot))
            #expect(files.map(\.path) == ["more", "new"])
            let added = try #require(files.last)
            #expect(try await trialReader.content(of: added) == .text(old: nil, new: "新規"))
            #expect(await repo.reader.opening(worktree: home.appending(component: "missing").path) == nil)

            // 変更が無くなったworktreeを選んでいたら、そのworktreeのHEADへ移る
            var state = GitViewState()
            state.reload(graph)
            state.select(.worktree(sideRoot))
            try Data("sideの変更".utf8).write(to: side.appending(component: "base"))
            try runFixtureGit(repo.reader.executable, in: side, arguments: ["checkout", "-q", "--", "base"])
            let after = try await repo.reader.graph()
            #expect(after.worktreeRows == [.uncommitted, .worktree(trialRoot)])
            state.reload(after)
            let sideHead = try #require(after.worktrees.first { $0.root == sideRoot }?.head)
            #expect(state.selection == .commit(sideHead))
        }
    }

    @Test func listingFollowsPinnedHistoryThenTipThenUniqueWorktreeHistory() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            let side = home.appending(component: "side", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "side", side.path)
            try runFixtureGit(repo.reader.executable, in: side, arguments: ["commit", "--allow-empty", "-qm", "途中"])
            try runFixtureGit(repo.reader.executable, in: side, arguments: ["commit", "--allow-empty", "-qm", "side"])
            try repo.run("branch", "alias", "side")
            try repo.write("base", "本流")
            try repo.commit("main")
            let graph = try await repo.reader.graph()
            let tree = try #require(graph.worktrees.first { !$0.current })
            let tip = try #require(tree.head)
            let main = try #require(graph.head)
            let parent = try #require(graph.commits.first { $0.hash == tip }?.parents.first)
            let common = try #require(graph.commits.first { $0.hash == parent }?.parents.first)
            let range = try #require(GitCommitRange(anchor: parent, edge: common, commits: graph.commits))
            let ref = "refs/heads/side"
            let pin = GitGraphPin.branch(ref)
            let other = GitCommitGraph.WorktreeSource.other(ref, root: tree.root, identity: try #require(tree.identity))
            #expect(graph.worktreeSource(for: .commit(tip), pin: nil) == other)
            #expect(graph.worktreeSource(for: .range(range), pin: nil) == other)
            #expect(graph.worktreeSource(for: .commit(tip), pin: .branch("refs/heads/alias")) == .row)
            #expect(graph.worktreeSource(for: .commit(parent), pin: pin) == other)
            #expect(graph.worktreeSource(for: .commit(parent), pin: nil) == other)
            #expect(graph.worktreeSource(for: .commit(parent), pin: .branch("refs/heads/alias")) == .row)
            #expect(graph.worktreeSource(for: .commit(common), pin: nil) == .row)
            #expect(graph.worktreeSource(for: .commit(common), pin: pin) == other)
            #expect(graph.worktreeSource(for: .commit(main), pin: pin) == .row)
            #expect(graph.worktreeSource(for: .uncommitted, pin: pin) == .row)
            #expect(graph.worktreeSource(for: .worktree(tree.root), pin: .branch("refs/heads/main")) == .row)

            let alias = home.appending(component: "alias", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", alias.path, "alias")
            let shared = try await repo.reader.graph()
            #expect(shared.worktreeSource(for: .commit(parent), pin: nil) == .row)
            #expect(shared.worktreeSource(for: .commit(tip), pin: nil) == .row)
            #expect(shared.worktreeSource(for: .commit(tip), pin: pin) == other)
            try FileManager.default.removeItem(at: side)
            let missing = try await repo.reader.graph()
            #expect(missing.worktreeSource(for: .commit(parent), pin: nil) == .row)
            #expect(missing.worktreeSource(for: .commit(tip), pin: nil) == .row)
            #expect(missing.worktreeSource(for: .commit(tip), pin: pin) == .unavailable(ref))
        }
    }

    @Test func listingCountsMergedHistoryAndDetachedWorktrees() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            try repo.run("switch", "-qc", "topic")
            try repo.write("topic", "変更")
            try repo.commit("topic")
            let topic = try #require(try await repo.reader.graph().head)
            try repo.run("switch", "-q", "main")
            try repo.run("commit", "--allow-empty", "-qm", "main")
            let single = try await repo.reader.graph()
            let base = try #require(single.commits.first { $0.hash == single.head }?.parents.first)
            #expect(single.worktreeSource(for: .commit(base), pin: nil) == .row)
            let side = home.appending(component: "side", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "side", side.path)
            try repo.run("-C", side.path, "merge", "-q", "--no-ff", "topic", "-m", "merge")
            let graph = try await repo.reader.graph()
            let tree = try #require(graph.worktrees.first { !$0.current })
            let other = GitCommitGraph.WorktreeSource.other("refs/heads/side", root: tree.root, identity: try #require(tree.identity))
            #expect(graph.worktreeSource(for: .commit(topic), pin: nil) == other)

            let detached = home.appending(component: "detached", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "--detach", detached.path, topic)
            let shared = try await repo.reader.graph()
            #expect(shared.worktreeSource(for: .commit(topic), pin: nil) == .row)
            try repo.run("worktree", "remove", detached.path)
            try repo.run("merge", "-q", "--no-ff", "side", "-m", "merged")
            let merged = try await repo.reader.graph()
            #expect(merged.worktreeSource(for: .commit(topic), pin: nil) == .row)
            #expect(merged.worktreeSource(for: .commit(try #require(tree.head)), pin: nil) == other)
        }
    }

    @Test func worktreeListSkipsGoneAndForeignTreesAndKeepsTheCurrentOneWithinTheLimit() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            let tree = { (name: String) in home.appending(component: name, directoryHint: .isDirectory) }
            for name in ["a", "b", "gone", "reused"] { try repo.run("worktree", "add", "-q", "-b", name, tree(name).path) }
            try repo.run("worktree", "add", "-q", "--lock", "-b", "locked", tree("locked").path)
            // フォルダごと消したworktree(prunable)と、消した跡に別のリポジトリを置いたworktree
            try FileManager.default.removeItem(at: tree("gone"))
            try FileManager.default.removeItem(at: tree("reused"))
            try FileManager.default.createDirectory(at: tree("reused"), withIntermediateDirectories: false)
            try runFixtureGit(repo.reader.executable, in: tree("reused"), arguments: ["init", "-q"])
            try Data("別のリポジトリ".utf8).write(to: tree("reused").appending(component: "base"))
            let list = { (reader: GitViewReader, limit: Int) in
                try await reader.read(bytes: 1 << 20) { read in
                    let found = try read.worktrees(limit: limit)
                    return (found.trees.map { URL(filePath: $0.root).lastPathComponent }, found.trees.map(\.current),
                            found.unresolved)
                }
            }
            let all = try await list(repo.reader, 32)
            #expect(all.0 == [root.lastPathComponent, "a", "b", "locked"])
            #expect(all.1 == [true, false, false, false])
            #expect(all.2.sorted() == ["refs/heads/gone", "refs/heads/reused"])
            let graph = try await repo.reader.graph()
            #expect(graph.unresolvedCheckoutRefs.sorted() == ["refs/heads/gone", "refs/heads/reused"])
            #expect(await repo.reader.opening(worktree: tree("reused").path) == nil)
            #expect(await repo.reader.opening(worktree: tree("a").path) != nil)

            // 上限の中で、この作業ツリーの枠を空けておく。見つけたあとは上限まで足す。外したworktreeのブランチは畳ませない
            #expect(try await list(repo.reader, 3).0 == [root.lastPathComponent, "a", "b"])
            #expect(try await list(repo.reader, 3).2.contains("refs/heads/locked"))
            let last = try #require(await repo.reader.opening(worktree: tree("locked").path))
            #expect(try await list(last, 3).0 == [root.lastPathComponent, "a", "locked"])
            #expect(try await list(last, 3).1 == [false, false, true])
            #expect(try await list(last, 4).0 == [root.lastPathComponent, "a", "b", "locked"])
        }
    }

    @Test func forcedSaveStaysInTheWorktreeWhenItsLinkIsReplaced() async throws {
        try await withWorkspace { root, fs, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            let other = home.appending(component: "other", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "other", other.path)
            let link = home.appending(component: "link", directoryHint: .isDirectory)
            func point(to target: URL) throws {
                try? FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            }
            try point(to: root)
            let opened = try await GitViewReader.open(in: link).readEditorFile(path: "base")
            #expect(opened.url.path == link.appending(component: "base").path)

            // 消えたファイルは、リンクをたどった元の場所へ作り直せる
            try FileManager.default.removeItem(at: root.appending(component: "base"))
            var saved = try fs.saveEditorFile(opened, text: "作り直し", force: true)
            saved = try fs.saveEditorFile(saved, text: "続き", force: false)
            #expect(try String(contentsOf: root.appending(component: "base"), encoding: .utf8) == "続き")

            try point(to: other)
            for force in [false, true] {
                #expect(throws: GitViewError.noWorktree) { try fs.saveEditorFile(saved, text: "別", force: force) }
            }
            #expect(try String(contentsOf: other.appending(component: "base"), encoding: .utf8) == "元")
        }
    }

    @Test func worktreeReaderStopsWhenItsPathIsReusedAndNewlinesInPathsAreKept() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            // 改行を含むフォルダ名のworktreeも照合できる
            let odd = home.appending(component: "改\n行", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "odd", odd.path)
            try Data("改行の変更".utf8).write(to: odd.appending(component: "base"))
            let graph = try await repo.reader.graph()
            let oddRoot = try #require(graph.worktrees.first { $0.branch == "refs/heads/odd" }?.root)
            #expect(graph.worktrees.first { $0.root == oddRoot }?.dirtyCount == 1)

            let reader = try #require(await repo.reader.opening(worktree: oddRoot))
            let opened = try reader.readEditorFile(path: "base")
            #expect(opened.text == "改行の変更")
            let base = try #require(try await EditorGitBase.load(opened))
            #expect(base.diff(text: "元", finalNewline: false) == EditorGitDiff())
            let files = try await reader.files(for: .worktree(oddRoot))
            #expect(files.map(\.path) == ["base"])
            let file = try #require(files.first)
            let image = GitImageLocation(source: .work("base"), size: 4)
            // 開いたあとで、消したworktreeの跡に別のリポジトリが置かれたら、一覧も本文も画像もエディターも読まない
            try FileManager.default.removeItem(at: odd)
            try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: false)
            try runFixtureGit(repo.reader.executable, in: odd, arguments: ["init", "-q"])
            try Data("別のリポジトリ".utf8).write(to: odd.appending(component: "base"))
            #expect(throws: GitViewError.noWorktree) { try reader.readEditorFile(path: "base") }
            await #expect(throws: GitViewError.noWorktree) { try await EditorGitBase.load(opened) }
            #expect(throws: GitViewError.noWorktree) { try reader.checkIdentity() }
            await #expect(throws: GitViewError.noWorktree) { try await reader.files(for: .worktree(oddRoot)) }
            await #expect(throws: GitViewError.noWorktree) { try await reader.content(of: file) }
            await #expect(throws: GitViewError.noWorktree) { try await reader.readImage(image) }
            try FileManager.default.removeItem(at: odd)
            try repo.run("worktree", "prune")

            // 同じリポジトリの別のworktreeが同じパスへ移ってきても見分ける
            let first = home.appending(component: "first", directoryHint: .isDirectory)
            let second = home.appending(component: "second", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "first", first.path)
            try repo.run("worktree", "add", "-q", "-b", "second", second.path)
            let firstReader = try #require(await repo.reader.opening(worktree: first.path))
            try firstReader.checkIdentity()
            let listed = try #require(await repo.reader.graph().worktrees.first { $0.branch == "refs/heads/first" }?.identity)
            try repo.run("worktree", "move", first.path, home.appending(component: "moved").path)
            try repo.run("worktree", "move", second.path, first.path)
            #expect(throws: GitViewError.noWorktree) { try firstReader.checkIdentity() }
            // 一覧のあとで入れ替わったら、一覧で照らした所属では開かない。開き直した読み手は前の読み手と別のもの
            #expect(await repo.reader.opening(worktree: first.path, expected: listed) == nil)
            let reopened = try #require(await repo.reader.opening(worktree: first.path))
            #expect(!reopened.sameWorktree(as: firstReader))
            #expect(reopened.sameWorktree(as: reopened))

            // 選んでいたworktreeが消えたら、この作業ツリーに変更があってもHEADへ移り、理由を残す
            let gone = home.appending(component: "gone", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "gone", gone.path)
            try Data("消える変更".utf8).write(to: gone.appending(component: "base"))
            try repo.write("base", "mainの変更")
            let before = try await repo.reader.graph()
            let goneRoot = try #require(before.worktrees.first { $0.branch == "refs/heads/gone" }?.root)
            var state = GitViewState()
            state.reload(before)
            state.select(.worktree(goneRoot))
            try #require(state.selection == .worktree(goneRoot))
            try FileManager.default.removeItem(at: gone)
            try repo.run("worktree", "prune")
            let after = try await repo.reader.graph()
            state.reload(after)
            #expect(state.selection == after.head.map(GitViewSelection.commit))
            #expect(state.selectionNotice == "選んでいたworktreeが見つからなくなりました")
        }
    }

    @Test func everyListedWorktreeIsMeasuredSoOnlyChangedOnesGetRows() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            for i in 1...9 {
                try repo.run("worktree", "add", "-q", "-b", "side\(i)", home.appending(component: "side\(i)").path)
            }
            try Data("変更".utf8).write(to: home.appending(components: "side9", "base"))
            let graph = try await repo.reader.graph()
            #expect(graph.worktrees.count == 10 && graph.worktrees.allSatisfy { $0.dirtyCount != nil })
            let changed = try #require(graph.worktrees.first { $0.branch == "refs/heads/side9" })
            #expect(graph.worktreeRows == [.worktree(changed.root)])
        }
    }

    @Test func worktreeCountsThatRunOutOfTimeAreUnmeasuredWithoutFailingTheGraph() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "元")
            try repo.commit("root")
            let side = home.appending(component: "side", directoryHint: .isDirectory)
            try repo.run("worktree", "add", "-q", "-b", "side", side.path)
            try Data("変更".utf8).write(to: side.appending(component: "base"))
            // 状態を調べる期限がグラフの期限の手前に取れない設定。ほかのworktreeは調べずに「未計測」にする
            var reader = repo.reader
            reader.limits.detailTimeout = .seconds(5)
            let graph = try await reader.graph()
            #expect(graph.worktrees.map(\.dirtyCount) == [0, nil])
            #expect(graph.worktreeRows.count == 1)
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

    @Test func localBranchesKnowWhetherTheDefaultBranchReachesThem() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a", "a")
            try repo.commit("最初")
            try repo.run("branch", "done")
            try repo.run("switch", "-qc", "topic")
            try repo.write("b", "b")
            try repo.commit("枝")
            try repo.run("switch", "-q", "main")
            try repo.write("c", "c")
            try repo.commit("幹")
            try repo.run("remote", "add", "origin", home.path)
            try repo.run("update-ref", "refs/remotes/origin/main", "HEAD")
            let graph = try await repo.reader.graph()
            let merged = Dictionary(uniqueKeysWithValues: graph.refs.map { ($0.ref, $0.merged) })
            #expect(merged == ["refs/heads/done": true, "refs/heads/main": true, "refs/heads/topic": false,
                               "refs/remotes/origin/main": nil])
            // 取得した範囲の外の先端はGitに聞く。
            let small = try await repo.reader.graph(limit: 1)
            #expect(small.commits.count == 1)
            #expect(Dictionary(uniqueKeysWithValues: small.refs.map { ($0.ref, $0.merged) }) == merged)
            // 既定ブランチ(main・master)が無ければ判じない。
            try repo.run("branch", "-qm", "main", "trunk")
            #expect(try await repo.reader.graph().refs.allSatisfy { $0.merged == nil })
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
            #expect(merge.subject == "マージ" && merge.author == "テスト" && merge.email == "test@example.invalid")
            // メールアドレスは画像を引くためだけに持ち、ページへは送らない。画像の番号は当たったときだけ送る。
            var faced = graph
            faced.assignFaces(GitAuthorFaces([.init(key: .email("TEST@example.invalid"), image: .file("/a.png"))]))
            let encoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(faced)) as? [String: Any])
            let commits = try #require(encoded["commits"] as? [[String: Any]])
            #expect(commits.allSatisfy { $0["email"] == nil && $0["face"] as? Int == 0 })
            let plain = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(graph)) as? [String: Any])
            #expect((plain["commits"] as? [[String: Any]])?.allSatisfy { $0["face"] == nil && $0["email"] == nil } == true)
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

    // 互いの枝をマージし合うと最良の共通の祖先が2つになる。parliamentの `diff-tree --merge-base` と同じく比べない。
    @Test func rangesRefuseMultipleCommonAncestors() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "土台\n")
            try repo.commit("最初")
            try repo.run("switch", "-qc", "y")
            try repo.write("y", "1\n")
            try repo.commit("Y1")
            try repo.run("switch", "-q", "main")
            try repo.write("x", "1\n")
            try repo.commit("X1")
            try repo.run("merge", "--no-ff", "-q", "-m", "X2", "y~0")
            try repo.run("switch", "-q", "y")
            try repo.run("merge", "--no-ff", "-q", "-m", "Y2", "main~1")
            let graph = try await repo.reader.graph()
            var hashes: [String: String] = [:]
            for commit in graph.commits { hashes[commit.subject] = commit.hash }
            let x2 = try #require(hashes["X2"]), y2 = try #require(hashes["Y2"])
            let range = try #require(GitCommitRange(anchor: x2, edge: y2, commits: graph.commits))
            #expect(!range.inclusive)
            await #expect(throws: GitViewError.failed("2つのコミットに共通の祖先が複数あります")) {
                try await repo.reader.files(for: .range(range))
            }
        }
    }

    @Test func rangesCompareFromTheFirstParentOrTheCommonAncestor() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("base", "土台\n")
            try repo.commit("最初")
            try repo.run("switch", "-qc", "topic")
            try repo.write("branch", "枝\n")
            try repo.commit("枝")
            try repo.run("switch", "-q", "main")
            try repo.write("main", "幹\n")
            try repo.commit("幹")
            try repo.run("merge", "--no-ff", "-q", "-m", "マージ", "topic")
            let graph = try await repo.reader.graph()
            var hashes: [String: String] = [:]
            for commit in graph.commits { hashes[commit.subject] = commit.hash }
            let first = try #require(hashes["最初"]), merge = try #require(hashes["マージ"])
            let trunkHash = try #require(hashes["幹"]), branchHash = try #require(hashes["枝"])
            func paths(_ range: GitCommitRange) async throws -> [String] {
                try await repo.reader.files(for: .range(range)).map(\.path)
            }
            // 下の端がルートなら空のツリーから比べ、ルートの変更も含める。どちらから選んでも同じ差分になる。
            let whole = try #require(GitCommitRange(anchor: first, edge: merge, commits: graph.commits))
            #expect(whole.to == merge && whole.start == first && whole.from == nil)
            #expect(whole.inclusive && whole.rows(in: graph.commits).count == 4)
            #expect(try await paths(whole) == ["base", "branch", "main"])
            let reversed = try #require(GitCommitRange(anchor: merge, edge: first, commits: graph.commits))
            #expect(try await paths(reversed) == ["base", "branch", "main"])
            // 下の端が祖先なら、その第1親から比べる。
            let trunk = try #require(GitCommitRange(anchor: merge, edge: trunkHash, commits: graph.commits))
            #expect(trunk.from == first && trunk.inclusive)
            #expect(trunk.rows(in: graph.commits) == [merge, trunkHash, branchHash])
            #expect(try await paths(trunk) == ["branch", "main"])
            // 祖先でなければ、下の端を比較元にし、共通の祖先から上の端までを比べる。比較元は反転しない。
            let side = try #require(GitCommitRange(anchor: branchHash, edge: trunkHash, commits: graph.commits))
            #expect(!side.inclusive && side.from == side.start)
            #expect(side.rows(in: graph.commits) == [side.to])
            #expect(try await paths(side) == [side.to == trunkHash ? "main" : "branch"])
            let listing = try await repo.reader.listing(for: .range(side))
            #expect(listing.base == GitDiffBase(old: first, new: side.to))
            #expect(GitCommitRange(anchor: branchHash, edge: branchHash, commits: graph.commits) == nil)
            // 履歴のつながらないコミットどうしは比べない。
            try repo.run("switch", "-q", "--orphan", "other")
            try repo.write("other", "別\n")
            try repo.commit("別")
            let unrelatedGraph = try await repo.reader.graph()
            let other = try #require(unrelatedGraph.commits.first { $0.subject == "別" })
            let unrelated = try #require(GitCommitRange(anchor: other.hash, edge: merge, commits: unrelatedGraph.commits))
            await #expect(throws: GitViewError.failed("2つのコミットに共通の祖先がありません")) {
                try await repo.reader.files(for: .range(unrelated))
            }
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

    @Test func markdownImagesAreReadFromTheirOwnVersionWithinTheBodyLimit() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            // 画像はNULを含んでも読む。本文と同じ片側512 KiBまで。
            try repo.write("docs/logo.png", "\0初版")
            try repo.write("face.webp", "\0ルート")
            try repo.write("docs/big.png", String(repeating: "x", count: 512 * 1024 + 1))
            try FileManager.default.createSymbolicLink(atPath: root.appending(path: "docs/link.png").path,
                                                       withDestinationPath: "logo.png")
            try repo.commit("root")
            let first = try #require(try await repo.reader.graph().head)
            try repo.write("docs/logo.png", "\0次の版")
            try repo.commit("second")
            let second = try #require(try await repo.reader.graph().head)
            try repo.write("docs/logo.png", "\0作業ツリー")

            let reader = repo.reader
            // 比較元は一覧を取得した時点のものを使う。
            var bases: [String: GitDiffBase] = [:]
            for selection in [GitViewSelection.commit(first), .commit(second), .uncommitted] {
                bases["\(selection)"] = try await reader.listing(for: selection).base
            }
            #expect(bases["\(GitViewSelection.commit(first))"] == GitDiffBase(old: nil, new: first))
            #expect(bases["\(GitViewSelection.commit(second))"] == GitDiffBase(old: first, new: second))
            #expect(bases["\(GitViewSelection.uncommitted)"] == GitDiffBase(old: second, new: nil))
            func read(_ paths: [String], _ side: GitImageSide, _ selection: GitViewSelection) async throws -> String? {
                try await reader.image(paths, side: side, base: try #require(bases["\(selection)"]))
                    .map { String(decoding: $0.dropFirst(), as: UTF8.self) }
            }
            #expect(try await read(["docs/logo.png"], .new, .commit(second)) == "次の版")
            #expect(try await read(["docs/logo.png"], .old, .commit(second)) == "初版")
            #expect(try await read(["docs/logo.png"], .old, .commit(first)) == nil)
            #expect(try await read(["docs/logo.png"], .new, .uncommitted) == "作業ツリー")
            #expect(try await read(["docs/logo.png"], .old, .uncommitted) == "次の版")
            // 先に見つかった候補を使う。見つからない・大きすぎる・リンク・作業ツリーの外は読まない。
            #expect(try await read(["docs/face.webp", "face.webp"], .new, .commit(second)) == "ルート")
            #expect(try await read(["docs/face.webp", "face.webp"], .new, .uncommitted) == "ルート")
            #expect(try await read(["docs/big.png"], .new, .commit(second)) == nil)
            #expect(try await read(["docs/big.png"], .new, .uncommitted) == nil)
            #expect(try await read(["docs/link.png"], .new, .commit(second)) == nil)
            #expect(try await read(["docs/link.png"], .new, .uncommitted) == nil)
            #expect(try await read(["../outside.png", "docs/../docs/logo.png", "docs", "docs/*.png"], .new, .commit(second)) == nil)
            // 一覧のあとに HEAD が動いても、未コミット変更の旧側は一覧を取得した時点の版から読む(2段目のレビューの7)。
            try repo.write("docs/logo.png", "\0三版")
            try repo.commit("third")
            #expect(try await read(["docs/logo.png"], .old, .uncommitted) == "次の版")
            #expect(try await reader.listing(for: .uncommitted).base.old != second)
            // .git の下は、Gitのツリーからも作業ツリーからも読まない。
            #expect(try await read([".git/HEAD"], .new, .uncommitted) == nil)
            #expect(try await read([".GIT/HEAD"], .new, .uncommitted) == nil)

            // 2段目のレビュー(2周目)の1: 中身を読む前に大きさを知る。読むのは見つけたときの大きさまで。
            let third = try #require(try await reader.graph().head)
            let committed = GitDiffBase(old: second, new: third)
            let blob = try #require(try await reader.locateImage(["docs/logo.png"], side: .new, base: committed).location)
            #expect(blob.size == "\0三版".utf8.count)
            #expect(try await reader.readImage(blob).map { String(decoding: $0.dropFirst(), as: UTF8.self) } == "三版")
            let work = GitDiffBase(old: third, new: nil)
            let lookup = try await reader.locateImage(["docs/none.png", "docs/logo.png"], side: .new, base: work)
            let file = try #require(lookup.location)
            #expect(file.size == "\0三版".utf8.count)
            #expect(lookup.examined.map(\.path) == [Data("docs/none.png".utf8), Data("docs/logo.png".utf8)])
            #expect(lookup.examined.map { $0.stamp == nil } == [true, false])
            // 見つけたあとに大きくなったら読まない。
            try repo.write("docs/logo.png", "\0三版のあとに伸びた")
            #expect(try await reader.readImage(file) == nil)
            // 3周目の4: 画像は、開いた fd の大きさが確保した大きさを超えていたら1バイトも読まずに断る。
            // 本文はバイナリか大きすぎるかを見分けるため、上限を超えても先頭だけ読む。
            #expect(GitViewReader.workReadLength(size: 101, limit: 100, allowsBinary: true) == nil)
            #expect(GitViewReader.workReadLength(size: 100, limit: 100, allowsBinary: true) == 101)
            #expect(GitViewReader.workReadLength(size: 20_000, limit: 10_000, allowsBinary: false) == 8_000)
            #expect(GitViewReader.workReadLength(size: 101, limit: 100, allowsBinary: false) == 101)
            #expect(try await reader.locateImage(["docs/big.png"], side: .new, base: committed).location == nil)

            // 2段目のレビュー(2周目)の8: Gitのパスはバイト列で照らす。NFCとNFDだけが違う名前を混同しない。
            let nfc = "docs/caf\u{e9}.png", nfd = "docs/cafe\u{301}.png"
            try repo.write(nfd, "\0アクセント")
            try repo.commit("accent")
            let fourth = try #require(try await reader.graph().head)
            let accent = GitDiffBase(old: third, new: fourth)
            let stored = try #require(try await reader.listing(for: .commit(fourth)).files.first?.rawPath)
            let storedName = String(decoding: stored, as: UTF8.self)
            let other = storedName.utf8.elementsEqual(nfc.utf8) ? nfd : nfc
            #expect(storedName == other, "Swiftの文字列としては同じ名前")
            #expect(try await reader.locateImage([storedName], side: .new, base: accent).location != nil)
            #expect(try await reader.locateImage([other], side: .new, base: accent).location == nil)
        }
    }

    @Test func markdownImageRequestCarriesDocumentGenerationSideAndCandidates() throws {
        let base = try #require(GitImageRequest.base(document: 12, generation: 2, side: .old, markdown: "docs/読み方.md"))
        #expect(base == "tsuzura-git-image://d12-2-old/docs/%E8%AA%AD%E3%81%BF%E6%96%B9.md")
        let request = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d12-2-old/docs/%E7%94%BB.png")!))
        #expect(request == GitImageRequest(URL(string: "tsuzura-git-image://d12-2-old/docs/画.png".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)!))
        #expect(request.document == 12 && request.generation == 2 && request.side == .old && request.candidates == ["docs/画.png"])
        let wiki = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/docs/a.png?wiki=a.png")!))
        #expect(wiki.candidates == ["docs/a.png", "a.png"])
        // 候補のうち読めないパスだけを外す。すべて外れたら要求にしない。
        let mixed = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/.git/a.png?wiki=a.png")!))
        #expect(mixed.candidates == ["a.png"])
        for text in ["tsuzura-image://d3-0-new/a.png", "tsuzura-git-image://d3-0-both/a.png",
                     "tsuzura-git-image://d3-new/a.png", "tsuzura-git-image://3-0-new/a.png",
                     "tsuzura-git-image://r3-0-new/a.png",
                     "tsuzura-git-image://d3-0-new/", "tsuzura-git-image://d3-0-new/a/%00.png",
                     "tsuzura-git-image://d3-0-new/.Git/config.png", "tsuzura-git-image://d3-x-new/a.png"] {
            #expect(GitImageRequest(URL(string: text)!) == nil)
        }
        // 2段目のレビュー(2周目)の8: NFCとNFDだけが違うパスは別の要求(1本にまとめない)。
        let nfc = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/caf%C3%A9.png")!))
        let nfd = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/cafe%CC%81.png")!))
        #expect(nfc.candidates == nfd.candidates, "Swiftの文字列としては同じ")
        #expect(nfc != nfd && Set([nfc, nfd]).count == 2)
        // Wikiリンクのパスも、正規化だけが違えば別の候補として残す。
        let both = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/caf%C3%A9.png?wiki=cafe%CC%81.png")!))
        #expect(both.candidateBytes == [Data("caf\u{e9}.png".utf8), Data("cafe\u{301}.png".utf8)])
    }

    /// Webと共有するURLの表(`scripts/git-view/markdown/image-url-cases.json`)。Webの `image-source.spec.ts` が同じ表を作る。
    private struct ImageURLCases: Decodable {
        struct Case: Decodable {
            let written: String
            let url: String
            let candidates: [String]
            /// 候補のパスに無く、名前で引いて決まるファイル。
            let found: String?
        }

        let names: [String]
        let cases: [Case]

        static func load() throws -> Self {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "scripts/git-view/markdown/image-url-cases.json")
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        }
    }

    // 2段目のレビュー(3周目)の1: Webが作ったURLを、Swiftが元の名前のバイト列へ戻す。空白は `+` にならず、`%20` は `%2520` にならない。
    @Test func markdownImageURLsMadeByTheWebDecodeToTheOriginalBytes() throws {
        let table = try ImageURLCases.load()
        // 表のNFDの名前が、読み込みでNFCへ変わっていない
        #expect(table.names.contains { Data($0.utf8) == Data("cafe\u{301}.webp".utf8) })
        #expect(table.cases.count == table.names.count * 9)
        for item in table.cases {
            let url = try #require(URL(string: item.url), "\(item.written)")
            let request = try #require(GitImageRequest(url), "\(item.written)")
            #expect(request.candidateBytes == item.candidates.map { Data($0.utf8) }, "\(item.written)")
            // 名前で引く要求は、引く名前を持つ。結び先のある要求は持たない。
            if let found = item.found {
                let name = try #require(found.utf8.split(separator: 47).last)
                #expect(request.name == Data(name), "\(item.written)")
            } else if !item.url.contains("?") {
                #expect(request.name == nil, "\(item.written)")
            }
        }
    }

    // 2段目のレビュー(3周目)の1: 表のURLで、コミットからも作業ツリーからも同じ画像を読む(実物の例は owlery の Another Quick Switcher.webp)。
    @Test func markdownImageURLsMadeByTheWebFindTheImageInGitAndTheWorkingTree() async throws {
        let table = try ImageURLCases.load()
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            // NFDの名前をNFDのまま記録する(macOSの既定ではGitがNFCへそろえる)。
            try repo.run("config", "core.precomposeunicode", "false")
            for name in table.names {
                let url = root.appending(path: "shared/images/projects").appending(component: name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("\0\(name)".utf8).write(to: url)
            }
            try repo.commit("images")
            let head = try #require(try await repo.reader.graph().head)
            let stored = try await repo.reader.listing(for: .commit(head)).files.map(\.rawPath)
            #expect(stored.contains(Data("shared/images/projects/cafe\u{301}.webp".utf8)))
            let committed = GitDiffBase(old: nil, new: head)
            let work = GitDiffBase(old: head, new: nil)
            for item in table.cases {
                let url = try #require(URL(string: item.url), "\(item.written)")
                let request = try #require(GitImageRequest(url), "\(item.written)")
                let path = try #require(item.found ?? item.candidates.last)
                let name = try #require(path.split(separator: "/").last)
                let expected = Data("\0\(name)".utf8)
                for base in [committed, work] {
                    let reader = repo.reader
                    let lookup = try await reader.locateImage(request, markdown: "shared/projects/note.md", base: base,
                                                              names: { try? await reader.imageNames(side: .new, base: base) })
                    let location = try #require(lookup.location, "\(item.written) \(base)")
                    #expect(try await reader.readImage(location) == expected, "\(item.written) \(base)")
                }
            }
        }
    }

    /// 名前で引いて読んだ画像の中身。見つからなければ nil。
    private func readByName(_ reader: GitViewReader, _ url: String, markdown: String, base: GitDiffBase) async throws -> String? {
        let request = try #require(GitImageRequest(URL(string: url)!), "\(url)")
        let lookup = try await reader.locateImage(request, markdown: markdown, base: base,
                                                  names: { try? await reader.imageNames(side: request.side, base: base) })
        guard let location = lookup.location else { return nil }
        return try await reader.readImage(location).map { String(decoding: $0.dropFirst(), as: UTF8.self) }
    }

    // 実機確認の不具合: Wikiリンクの短縮形の画像が、Markdownのフォルダにもルートにも無いと出なかった。
    // その版のツリーから同じ名前のファイルを、Markdownプレビューと同じ順で引く。
    @Test func wikiImagesAreFoundByNameInTheirOwnVersion() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("agents/obsidia/note.md", "本文\n")
            try repo.write("shared/images/members/face.webp", "\0コミット1")
            // 同じ名前が複数あれば、Markdownのフォルダから階層の移動が少ないもの。同じ距離ならパスのバイト順。
            try repo.write("agents/b/near.webp", "\0b")
            try repo.write("agents/a/near.webp", "\0a")
            try repo.write("x/y/z/near.webp", "\0遠い")
            try repo.write("agents/obsidia/sub/deep.webp", "\0下の階層")
            try repo.write("deep.webp", "\0ルート")
            // ドットで始まるフォルダとシンボリックリンクは引かない(プレビューと同じ)。
            try repo.write(".hidden/secret.webp", "\0隠し")
            try repo.write("target.webp", "\0リンク先")
            try FileManager.default.createDirectory(at: root.appending(path: "links"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: root.appending(path: "links/linked.webp").path,
                                                       withDestinationPath: "../target.webp")
            try repo.commit("first")
            let first = try #require(try await repo.reader.graph().head)
            try repo.write("shared/images/members/face.webp", "\0コミット2")
            try repo.write("shared/images/members/added.webp", "\0追加")
            try repo.commit("second")
            let second = try #require(try await repo.reader.graph().head)
            // 作業ツリーでは、未追跡の画像も引く。無視された画像は引かない。
            try repo.write("shared/images/members/face.webp", "\0作業ツリー")
            try repo.write(".gitignore", "ignored/\n")
            try repo.write("shared/untracked/new.webp", "\0未追跡")
            try repo.write("ignored/only.webp", "\0無視")

            let reader = repo.reader
            let md = "agents/obsidia/note.md"
            let commit2 = try await reader.listing(for: .commit(second)).base
            let work = try await reader.listing(for: .uncommitted).base
            func url(_ name: String, _ side: String) -> String {
                let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                return "tsuzura-git-image://d1-0-\(side)/agents/obsidia/\(encoded)?wiki=\(encoded)"
            }
            // コミットの行はそのコミットのツリー、旧側は親のツリーから引く。
            #expect(try await readByName(reader, url("face.webp", "new"), markdown: md, base: commit2) == "コミット2")
            #expect(try await readByName(reader, url("face.webp", "old"), markdown: md, base: commit2) == "コミット1")
            // その版に無い画像は出さない。
            #expect(try await readByName(reader, url("added.webp", "new"), markdown: md, base: commit2) == "追加")
            #expect(try await readByName(reader, url("added.webp", "old"), markdown: md, base: commit2) == nil)
            #expect(try await readByName(reader, url("new.webp", "new"), markdown: md, base: commit2) == nil)
            // 未コミット変更は、新しい側を作業ツリー、旧側をHEADから引く。
            #expect(try await readByName(reader, url("face.webp", "new"), markdown: md, base: work) == "作業ツリー")
            #expect(try await readByName(reader, url("face.webp", "old"), markdown: md, base: work) == "コミット2")
            #expect(try await readByName(reader, url("new.webp", "new"), markdown: md, base: work) == "未追跡")
            #expect(try await readByName(reader, url("new.webp", "old"), markdown: md, base: work) == nil)
            #expect(try await readByName(reader, url("only.webp", "new"), markdown: md, base: work) == nil)
            #expect(try await readByName(reader, url("secret.webp", "new"), markdown: md, base: work) == nil)
            #expect(try await readByName(reader, url("secret.webp", "new"), markdown: md, base: commit2) == nil)
            #expect(try await readByName(reader, url("linked.webp", "new"), markdown: md, base: work) == nil)
            #expect(try await readByName(reader, url("linked.webp", "new"), markdown: md, base: commit2) == nil)
            // 近い順。距離が同じなら UTF-8 のバイト順。
            // ルートの同名は名前で引く前の候補なので、Markdownのフォルダの下より先(今の順のあとへ足した)。
            for base in [commit2, work] {
                #expect(try await readByName(reader, url("near.webp", "new"), markdown: md, base: base) == "a")
                #expect(try await readByName(reader, url("deep.webp", "new"), markdown: md, base: base) == "ルート")
            }
            // 書かれたパスにあれば、名前では引かない(今の順のあとへ足した)。
            try repo.write("agents/obsidia/face.webp", "\0同じフォルダ")
            #expect(try await readByName(reader, url("face.webp", "new"), markdown: md, base: work) == "同じフォルダ")
            // 絶対パスのWikiリンクも、末尾の名前で同じ順に引く。
            #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/foo/near.webp?wiki=%2Ffoo%2Fnear.webp",
                                         markdown: md, base: commit2) == "a")
            // 大文字小文字とNFC・NFDは区別する(名前はUTF-8のバイトで照らす)。
            #expect(try await readByName(reader, url("FACE.webp", "new"), markdown: md, base: commit2) == nil)
            _ = first
        }
    }

    // 実機確認の不具合: サイトの `base` と公開フォルダを挟む `/` で始まる画像が出なかった。
    // そのパスに無ければ、末尾から一致する要素が最も多いファイルを引く(Markdownプレビューと同じ)。
    @Test func rootedImagesAreFoundByTheLongestMatchingTail() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("site/src/content/docs/docs/online-meetings.md", "本文\n")
            try repo.write("site/public/captures/earphones.webp", "\0公開")
            // 名前だけの一致より、末尾の2要素が一致するほうを先にする。名前だけなら近いほう。
            try repo.write("site/src/content/docs/docs/earphones.webp", "\0名前だけ")
            try repo.write("other/captures/unique.webp", "\0名前だけで1件")
            try repo.commit("first")
            let head = try #require(try await repo.reader.graph().head)
            let reader = repo.reader
            let md = "site/src/content/docs/docs/online-meetings.md"
            let commit = try await reader.listing(for: .commit(head)).base
            let work = try await reader.listing(for: .uncommitted).base
            for base in [commit, work] {
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/kikigaki/captures/earphones.webp?site",
                                             markdown: md, base: base) == "公開", "\(base)")
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/kikigaki/img/unique.webp?site",
                                             markdown: md, base: base) == "名前だけで1件", "\(base)")
                // そのパスにあればそれを読む。
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/site/public/captures/earphones.webp?site",
                                             markdown: md, base: base) == "公開", "\(base)")
                // `?site` の無い相対パスの画像は、名前では引かない。
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/site/src/content/docs/docs/captures/unique.webp",
                                             markdown: md, base: base) == nil, "\(base)")
            }
            // 末尾の一致が同じ長さなら、Markdownのフォルダに近いほう。
            let names = try await reader.imageNames(side: .new, base: commit)
            #expect(names.candidates(named: Data("earphones.webp".utf8), near: md, suffix: Data("x/earphones.webp".utf8))
                    == ["site/src/content/docs/docs/earphones.webp", "site/public/captures/earphones.webp"].map { Data($0.utf8) })
        }
    }

    // レビューの指摘: 指定の画像が512 KiBを超えて断られたとき、別の同名の画像を代わりに出していた。
    // 名前で引くのは、どの候補のパスにも実体が無いときだけ。名前で引いた候補どうしも、実体のある最初の候補で決める。
    @Test func unreadableImagesAreNotReplacedByAnotherFileOfTheSameName() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("docs/note.md", "本文\n")
            try repo.write("a/note.md", "本文\n")
            try repo.write("docs/logo.png", "\0" + String(repeating: "x", count: 512 * 1024))
            try repo.write("other/logo.png", "\0" + String(repeating: "y", count: 4_095))
            #expect(try Data(contentsOf: root.appending(path: "docs/logo.png")).count == 524_289)
            // 名前で引いた先頭の候補がシンボリックリンクでも、下の候補へ落ちない。
            try repo.write("target.png", "\0リンク先")
            try FileManager.default.createDirectory(at: root.appending(path: "b"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: root.appending(path: "b/mark.png").path,
                                                       withDestinationPath: "../target.png")
            try repo.write("c/mark.png", "\0通常")
            try repo.commit("first")
            let head = try #require(try await repo.reader.graph().head)
            let reader = repo.reader
            let commit = try await reader.listing(for: .commit(head)).base
            let work = try await reader.listing(for: .uncommitted).base
            for base in [commit, work] {
                // 書かれたパスに実体があり、大きすぎる。Wikiリンクも `/` で始まる画像も、other/logo.png を出さない。
                for url in ["tsuzura-git-image://d1-0-new/docs/logo.png?wiki=logo.png",
                            "tsuzura-git-image://d1-0-new/docs/logo.png?site"] {
                    #expect(try await readByName(reader, url, markdown: "docs/note.md", base: base) == nil, "\(url) \(base)")
                }
                // 書かれたパスに何も無ければ名前で引く。近い順で同距離のため docs/logo.png が先で、大きすぎるので断る。
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/a/logo.png?wiki=logo.png",
                                             markdown: "a/note.md", base: base) == nil, "\(base)")
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/kikigaki/logo.png?site",
                                             markdown: "a/note.md", base: base) == nil, "\(base)")
                // 先頭の候補がシンボリックリンク(b/mark.png)なら、c/mark.png へ落ちない。
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/a/mark.png?wiki=mark.png",
                                             markdown: "a/note.md", base: base) == nil, "\(base)")
                // 小さいほうを直接書けば読める(実体の無い候補は飛ばす)。
                #expect(try await readByName(reader, "tsuzura-git-image://d1-0-new/other/logo.png?wiki=other%2Flogo.png",
                                             markdown: "docs/note.md", base: base) == String(repeating: "y", count: 4_095))
            }
            // 書かれたパスにリンクがあれば、ルートの候補へ落ちない(候補の順でも同じ規則)。
            for base in [commit, work] {
                let lookup = try await reader.locateImage(["b/mark.png", "c/mark.png"], side: .new, base: base)
                #expect(lookup.location == nil && lookup.blocked, "\(base)")
                let absent = try await reader.locateImage(["none/mark.png", "c/mark.png"], side: .new, base: base)
                #expect(absent.location != nil && !absent.blocked, "\(base)")
            }
        }
    }

    // 名前の索引は、出力の上限で打ち切られても取れた範囲で引く。
    @Test func imageNamesUseTheRecordsReadBeforeTheOutputLimit() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            try repo.write("a/first.webp", "\0先")
            try repo.write("z/last.webp", "\0後")
            try repo.commit("first")
            let head = try #require(try await repo.reader.graph().head)
            var reader = repo.reader
            let commit = try await reader.listing(for: .commit(head)).base
            let work = try await reader.listing(for: .uncommitted).base
            for base in [commit, work] {
                let full = try await reader.imageNames(side: .new, base: base)
                #expect(!full.truncated)
                #expect(full.candidates(named: Data("last.webp".utf8), near: "n.md") == [Data("z/last.webp".utf8)])
            }
            // 最初のレコードの途中までで打ち切る。ls-tree の1件は約70バイト、ls-files は12バイト。
            reader.limits.diffBytes = 80
            let tree = try await reader.imageNames(side: .new, base: commit)
            #expect(tree.truncated)
            #expect(tree.candidates(named: Data("first.webp".utf8), near: "n.md") == [Data("a/first.webp".utf8)])
            #expect(tree.candidates(named: Data("last.webp".utf8), near: "n.md").isEmpty)
            reader.limits.diffBytes = 20
            let files = try await reader.imageNames(side: .new, base: work)
            #expect(files.truncated)
            #expect(files.candidates(named: Data("first.webp".utf8), near: "n.md") == [Data("a/first.webp".utf8)])
            #expect(files.candidates(named: Data("last.webp".utf8), near: "n.md").isEmpty)
        }
    }

    @Test func imageRequestCarriesTheNameToLookUp() throws {
        let wiki = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/docs/img/a.png?wiki=img%2Fa.png")!))
        #expect(wiki.name == Data("a.png".utf8) && wiki.suffix == nil)
        let site = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/kikigaki/captures/a.png?site")!))
        #expect(site.name == Data("a.png".utf8) && site.suffix == Data("kikigaki/captures/a.png".utf8))
        let plain = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/docs/a.png")!))
        #expect(plain.name == nil && plain.suffix == nil)
        // 引く名前が要素として読めなければ引かない。
        let dots = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/docs/a.png?wiki=..")!))
        #expect(dots.name == nil)
        // 引く名前と並べ方が違えば別の要求。
        let sameFile = try #require(GitImageRequest(URL(string: "tsuzura-git-image://d3-0-new/docs/img/a.png?site")!))
        #expect(wiki != sameFile)
    }

    // 画像の全候補を、Gitと作業ツリーへ分かれる前に同じUTF-8のバイトの規則で確かめる(2段目のレビューの8)。
    @Test func markdownImagePathsAreCheckedByOneByteRule() {
        for path in ["docs/画.png", "a.png", ".github/a.png", ".gitignore.png", "a/.gitx/b.png", "a b.png"] {
            #expect(GitImageRequest.isReadablePath(path), "\(path)")
        }
        for path in ["", "/abs.png", "a//b.png", "a/./b.png", "a/../b.png", "../a.png", "a/", ".git/a.png", "a/.GIT/b.png",
                     "a/.Git", "a\u{0}b.png", "a\nb.png", "a\u{7f}.png", "a\u{1b}.png"] {
            #expect(!GitImageRequest.isReadablePath(path), "\(path.debugDescription)")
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
            #expect(graph.aheadCount == 1)
            try repo.run("switch", "-q", "topic")
            #expect(try await repo.reader.graph().aheadCount == nil)
            try repo.run("switch", "-q", "--detach")
            try repo.write("a", "c")
            try repo.commit("detached")
            let next = try await repo.reader.graph()
            let detached = try #require(next.head)
            #expect(next.commits.first?.hash == detached)
            #expect(next.unpushed.count == 3)
            #expect(next.unpushed.contains { $0.name == "topic" && $0.kind == .noUpstream && $0.commitIndices == [1] })
            #expect(next.unpushed.contains { $0.name == root.lastPathComponent && $0.kind == .detached && $0.commitIndices == [0, 1] })
            #expect(next.branch == nil && next.aheadCount == nil)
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
        }
    }

    @Test func recreatedUntrackedFileIncludesDeletedLinesInLimit() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            let original = String(repeating: "before\n", count: 5_000)
            try repo.write("recreated", original)
            try repo.commit("before")
            try repo.run("rm", "-q", "recreated")
            try repo.write("recreated", "after\n")
            let files = try await repo.reader.files(for: .uncommitted)
            let file = try #require(files.first)
            #expect(try await repo.reader.content(of: file) == .deferred)
            #expect(try await repo.reader.content(of: file, explicit: true) == .text(old: original, new: "after\n"))
            let edited = original + "after\n"
            try repo.write("recreated", edited)
            #expect(try await repo.reader.content(of: file) == .text(old: original, new: edited))
            try repo.commit("末尾に1行追加")
            try repo.run("rm", "-q", "recreated")
            let moved = "after\n" + original
            try repo.write("recreated", moved)
            let changes = try await repo.reader.files(for: .uncommitted)
            let recreated = try #require(changes.first)
            #expect(try await repo.reader.content(of: recreated) == .text(old: edited, new: moved))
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

    @Test func imagesCarryPresenceAndSizeWithoutReadingTheirBodies() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root: root, home: home)
            func bytes(_ path: String, _ count: Int, _ byte: UInt8 = 0) throws {
                try Data(repeating: byte, count: count).write(to: root.appending(path: path))
            }
            try bytes("pic.png", 10)
            try bytes("gone.PNG", 20)
            try bytes("old.png", 30, 1)
            try repo.write("draw.svg", "<svg/>")
            try repo.write("icon.svg", "<svg><title>icon</title></svg>")
            try repo.commit("images")
            try bytes("pic.png", 11)
            try repo.run("rm", "-q", "gone.PNG")
            try repo.run("mv", "old.png", "new.txt")
            try repo.run("mv", "icon.svg", "icon.md")
            try repo.write("draw.svg", "<svg></svg>")
            try repo.commit("change")
            let hash = try #require(try await repo.reader.graph().head)
            let files = try await repo.reader.files(for: .commit(hash))
            func content(_ path: String, in files: [GitDiffFile]) async throws -> GitDiffContent {
                try await repo.reader.content(of: try #require(files.first { $0.path == path }, "\(path)"))
            }
            #expect(try await content("pic.png", in: files) == .image(old: .bytes(10), new: .bytes(11)))
            #expect(try await content("gone.PNG", in: files) == .image(old: .bytes(20), new: .absent))
            // どちらかの版が画像なら並べる。画像でない側は理由を持つ。
            #expect(try await content("new.txt", in: files) == .image(old: .bytes(30), new: .notImage))
            // SVGは本文を読み、ソース差分にも使う。
            #expect(try await content("draw.svg", in: files) == .text(old: "<svg/>", new: "<svg></svg>"))
            let svg = try #require(files.first { $0.path == "draw.svg" })
            #expect(try await repo.reader.imageFaces(of: svg) == GitImagePair(old: .bytes(6), new: .bytes(11)))
            // Markdownへの改名は描画差分で見せ、並べない。
            let markdown = try #require(files.first { $0.path == "icon.md" })
            #expect(markdown.oldPath == "icon.svg")
            #expect(!markdown.isImage && !markdown.isSVG)

            try bytes("pic.png", 12)
            try bytes("untracked.webp", 13)
            try FileManager.default.createSymbolicLink(atPath: root.appending(path: "link.gif").path,
                                                       withDestinationPath: "pic.png")
            try FileManager.default.removeItem(at: root.appending(path: "draw.svg"))
            let work = try await repo.reader.files(for: .uncommitted)
            #expect(try await content("pic.png", in: work) == .image(old: .bytes(11), new: .bytes(12)))
            #expect(try await content("untracked.webp", in: work) == .image(old: .absent, new: .bytes(13)))
            // 作業ツリーのシンボリックリンクはたどらない。
            #expect(try await content("link.gif", in: work) == .image(old: .absent, new: .unreadable))
            let deleted = try #require(work.first { $0.path == "draw.svg" })
            #expect(try await repo.reader.imageFaces(of: deleted) == GitImagePair(old: .bytes(11), new: .absent))

            // 本文の上限を超えるSVGは、ソース差分のためにも先頭を読まない。並置の上限を超えるかは読む前に決める。
            #expect(GitViewReader.workReadLength(size: 101, limit: 100, allowsBinary: false, probesOversize: false) == nil)
            #expect(GitViewReader.workReadLength(size: 100, limit: 100, allowsBinary: false, probesOversize: false) == 101)
            try bytes("huge.svg", 600_000, 0x20)
            let huge = try #require(try await repo.reader.files(for: .uncommitted).first { $0.path == "huge.svg" })
            #expect(try await repo.reader.content(of: huge) == .tooLarge)
            #expect(try await repo.reader.imageFaces(of: huge) == GitImagePair(old: .absent, new: .bytes(600_000)))
            // 行数で後回しにした本文も、片側が本文の上限を超えるSVGは大きすぎるとして並置に固定する。
            let over = GitImagePair(old: .bytes(10), new: .bytes(600_000))
            #expect(repo.reader.svgContent(.deferred, faces: over) == .tooLarge)
            #expect(repo.reader.svgContent(.deferred, faces: GitImagePair(old: .absent, new: .bytes(500_000))) == .deferred)
            #expect(repo.reader.svgContent(.deferred, faces: nil) == .deferred)
            #expect(repo.reader.svgContent(.text(old: nil, new: "a"), faces: over) == .text(old: nil, new: "a"))

            // 並置は本文の片側の上限(512 KiB)を超える画像も読む。
            try bytes("large.png", 600_000)
            let base = try await repo.reader.listing(for: .uncommitted).base
            #expect(try await repo.reader.locateImage(["large.png"], side: .new, base: base).location == nil)
            let located = try await repo.reader.locateImage(["large.png"], side: .new, base: base,
                                                            limit: repo.reader.imageBytes)
            #expect(located.location?.size == 600_000)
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
