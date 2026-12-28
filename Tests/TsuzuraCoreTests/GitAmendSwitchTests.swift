import Foundation
import Testing
@testable import TsuzuraCore

private struct Repository {
    let root: URL
    let home: URL
    let reader: GitViewReader

    init(_ directory: URL, _ home: URL) throws {
        root = directory.resolvingSymlinksInPath()
        self.home = home.resolvingSymlinksInPath()
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "main"])
        let tree = try #require(GitWorktree(containing: root, isCancelled: { false }))
        reader = GitViewReader(root: root, worktree: tree, executable: git, configurationHome: home)
        try run("config", "user.name", "修正した人")
        try run("config", "user.email", "amend@example.invalid")
    }

    func run(_ args: String...) throws {
        try runFixtureGit(reader.executable, in: root, arguments: args)
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func text(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    func commit(_ subject: String) throws {
        try run("add", "-A")
        try run("commit", "-qm", subject)
    }

    func output(_ args: String...) throws -> String {
        let read = GitViewRead(reader, deadline: .now + .seconds(10), bytes: 1_000_000, cancelled: { false })
        return String(decoding: try read.git(args), as: UTF8.self)
    }

    /// HEAD、ブランチの先端、インデックス、作業ツリーの変更。断られた操作の前後で比べる。
    func snapshot() throws -> [String] {
        [try output("rev-parse", "HEAD"), try output("rev-parse", "--symbolic-full-name", "HEAD"),
         try output("for-each-ref"), try output("ls-files", "-s"),
         try output("status", "--porcelain", "--untracked-files=all"), try output("config", "--local", "--list")]
    }

    func hook(_ name: String, _ body: String) throws {
        let url = root.appending(path: ".git/hooks/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func plan(_ ref: String) async throws -> GitSwitch {
        try await GitSwitch.prepare(ref, reader: reader, graph: reader.graph())
    }

    func resetPlan(_ ref: String = "HEAD^") async throws -> GitReset {
        let hash = try output("rev-parse", ref).trimmingCharacters(in: .newlines)
        return try await GitReset.prepare(hash, reader: reader, graph: reader.graph())
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
struct GitResetTests {
    @Test(arguments: GitReset.Mode.allCases)
    func resetMovesOnlyLocalBranch(_ mode: GitReset.Mode) async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "最初")
            try repo.commit("最初")
            try repo.write("a", "次")
            try repo.commit("次")
            try repo.run("update-ref", "refs/remotes/origin/main", "HEAD")
            try repo.write("b", "ステージ済み")
            try repo.run("add", "b")
            try repo.write("a", "作業中")
            try repo.write("c", "未追跡")
            let plan = try await repo.resetPlan()
            #expect(plan.paths == ["a", "b"] && plan.hasAdditions)
            #expect(plan.outgoing == 1 && plan.incoming == 0)
            #expect(plan.preview.first?.hasSuffix(" 次") == true)
            let message = try await plan.execute(mode)
            #expect(message.contains(plan.head.prefix(7)))
            #expect(try repo.output("rev-parse", "HEAD") == plan.target.hash + "\n")
            #expect(try repo.output("rev-parse", "refs/remotes/origin/main") == plan.head + "\n")
            #expect(try repo.output("show", ":a") == (mode == .soft ? "次" : "最初"))
            #expect(try repo.text("a") == (mode == .hard ? "最初" : "作業中"))
            #expect(try repo.text("c") == "未追跡")
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "b").path) == (mode != .hard))
        }
    }

    @Test func resetAcrossBranchesAndRejectStalePlan() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("元")
            try repo.run("switch", "-qc", "side")
            try repo.write("a", "別")
            try repo.commit("別")
            try repo.run("switch", "-q", "main")
            try repo.write("a", "今")
            try repo.commit("今")
            let plan = try await repo.resetPlan("side")
            #expect(plan.outgoing == 1 && plan.incoming == 1)
            try repo.write("a", "中")
            try repo.run("add", "a")
            try repo.write("a", "後")
            let blocked = try await repo.resetPlan("side")
            #expect(blocked.unsafeMixed == ["a"])
            let before = try repo.snapshot()
            await #expect(throws: GitReset.Changed.self) { try await plan.execute(.hard) }
            await #expect(throws: GitSync.Failure.self) { try await blocked.execute(.mixed) }
            #expect(try repo.snapshot() == before)
            try repo.write("a", "又")
            await #expect(throws: GitReset.Changed.self) { try await blocked.execute(.hard) }
            let fresh = try await repo.resetPlan("side")
            _ = try await fresh.execute(.soft)
            #expect(try repo.output("branch", "--show-current") == "main\n")
            #expect(try repo.output("show", ":a") == "中")
            #expect(try repo.text("a") == "又")
        }
    }

    @Test(arguments: [false, true])
    func resetProtectsSubmodule(replacedByFolder: Bool) async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            let source = try Repository(home, root)
            try source.write("a", "元")
            try source.commit("元")
            try repo.write(replacedByFolder ? "module/x" : "module", "ファイル")
            try repo.commit("最初")
            try repo.run("rm", "-qr", "module")
            try repo.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", "--", home.path, "module")
            try repo.commit("サブモジュール")
            try repo.write("module/a", "編集中")
            try repo.write("module/b", "未追跡")
            let plan = try await repo.resetPlan()
            #expect(await failure { _ = try await plan.execute(.hard) }.contains("中身を保護"))
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "module/x").path))
            #expect(try repo.text("module/a") == "編集中")
            #expect(try repo.text("module/b") == "未追跡")
        }
    }

    @Test func resetAllowsCaseOnlyRenameAndEmojiSubject() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("Readme.md", "元")
            try repo.write("Docs/a.md", "本文")
            try repo.commit("最初")
            try repo.run("mv", "Readme.md", "README.md")
            try repo.run("mv", "Docs", "temp")
            try repo.run("mv", "temp", "docs")
            try repo.commit("🧑‍💻 改名")
            let plan = try await repo.resetPlan()
            #expect(plan.preview.first?.contains("🧑‍💻") == true)
            _ = try await plan.execute(.hard)
            #expect(try repo.text("Readme.md") == "元")
            #expect(try repo.text("Docs/a.md") == "本文")
        }
    }

    @Test func resetProtectsIgnoredPathsAndChecksHead() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("dir/a", "元")
            try repo.commit("元")
            try repo.run("rm", "-qr", "dir")
            try repo.write(".gitignore", "dir\n")
            try repo.commit("削除")
            let plan = try await repo.resetPlan()
            try repo.write("dir", "無視対象")
            let before = try repo.snapshot()
            #expect(await failure { _ = try await plan.execute(.hard) }.contains("未追跡"))
            #expect(try repo.text("dir") == "無視対象")
            #expect(try repo.snapshot() == before)
            await #expect(throws: GitSync.Failure.self) { try await repo.resetPlan("HEAD") }
            try repo.run("switch", "-qc", "other")
            await #expect(throws: GitSync.Failure.self) { try await plan.execute(.soft) }
            try repo.write(".git/MERGE_HEAD", plan.target.hash + "\n")
            await #expect(throws: GitSync.Failure.self) { try await repo.resetPlan() }
        }
    }
}

private func failure(_ work: () async throws -> Void) async -> String {
    do {
        try await work()
        return ""
    } catch GitViewError.failed(let message) {
        return message
    } catch let error as GitSync.Failure {
        return error.message
    } catch {
        return "\(error)"
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
struct GitAmendTests {
    @Test func amendAddsStagedChangesAndKeepsAuthorAndUnstagedEdits() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("初版")
            try repo.write("a", "二版")
            try repo.run("add", "a")
            try repo.run("-c", "user.name=書いた人", "-c", "user.email=author@example.invalid",
                         "commit", "-qm", "件名\n\n# 本文\n二行目", "--date=2020-01-02T03:04:05+09:00")
            let parent = try repo.output("rev-parse", "HEAD^")
            try repo.write("a", "三版")
            try repo.write("new", "足す")
            try repo.run("add", "a", "new")
            try repo.write("a", "書きかけ")
            let plan = try await repo.reader.amendment()
            let amending = try #require(plan.amending)
            #expect(amending.subject == "件名")
            #expect(amending.message == "件名\n\n# 本文\n二行目")
            #expect(try amending.hash + "\n" == repo.output("rev-parse", "HEAD"))
            #expect(plan.snapshot.count == 2)
            #expect(!plan.leavesCommitUnchanged(amending.message))
            try await plan.execute(message: "直した件名\n\n# 本文\n")
            #expect(try repo.output("rev-parse", "HEAD^") == parent)
            #expect(try repo.output("log", "-1", "--format=%an %ae %aI%n%cn%n%B")
                == "書いた人 author@example.invalid 2020-01-02T03:04:05+09:00\n修正した人\n直した件名\n\n# 本文\n\n")
            #expect(try repo.output("show", "HEAD:a") == "三版")
            #expect(try repo.output("show", "HEAD:new") == "足す")
            #expect(try repo.output("status", "--porcelain") == " M a\n")
            #expect(try repo.text("a") == "書きかけ")
        }
    }

    @Test func amendRewordsWithoutStagedChanges() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("初版")
            for empty in [false, true] {
                if empty { try repo.run("commit", "--allow-empty", "-qm", "空のコミット") }
                let tree = try repo.output("rev-parse", "HEAD^{tree}")
                let count = try repo.output("rev-list", "--count", "HEAD")
                try repo.write("a", "書きかけ")
                let plan = try await repo.reader.amendment()
                #expect(plan.snapshot.count == 0)
                #expect(plan.leavesCommitUnchanged(try #require(plan.amending).message + "\n"))
                #expect(!plan.leavesCommitUnchanged("直した"))
                try await plan.execute(message: "直した")
                #expect(try repo.output("log", "-1", "--format=%B") == "直した\n\n")
                #expect(try repo.output("rev-parse", "HEAD^{tree}") == tree)
                #expect(try repo.output("rev-list", "--count", "HEAD") == count)
                #expect(try repo.text("a") == "書きかけ")
            }
        }
    }

    @Test func amendRejectsPushedCommitsAtBothChecks() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            #expect(await failure { _ = try await repo.reader.amendment() } == "直前のコミットがありません")
            try repo.write("a", "元")
            try repo.commit("初版")
            let pending = try await repo.reader.amendment()
            // 欄を開いている間に、ターミナルから別の名前のブランチへpushされた場合。
            try repo.run("update-ref", "refs/remotes/origin/other", "HEAD")
            try repo.run("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/other")
            let before = try repo.snapshot()
            let message = "直前のコミットは origin/other にpush済みのため修正できません"
            #expect(await failure { try await pending.execute(message: "直した") } == message)
            #expect(await failure { _ = try await repo.reader.amendment() } == message)
            #expect(try repo.snapshot() == before)

            // 先に進んだ追跡ブランチに含まれる場合も断り、その上へ積んだコミットは直せる。
            try repo.run("commit", "--allow-empty", "-qm", "先")
            try repo.run("update-ref", "refs/remotes/origin/other", "HEAD")
            try repo.run("reset", "-q", "--hard", "HEAD^")
            #expect(await failure { _ = try await repo.reader.amendment() } == message)
            try repo.run("commit", "--allow-empty", "-qm", "未push")
            #expect(try await repo.reader.amendment().amending?.subject == "未push")
        }
    }

    @Test func amendKeepsRootAndMergeParents() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("最初")
            try repo.write("b", "足す")
            try repo.run("add", "b")
            try await repo.reader.amendment().execute(message: "最初を直した")
            #expect(try repo.output("log", "--format=%s|%P") == "最初を直した|\n")
            #expect(try repo.output("show", "HEAD:b") == "足す")

            try repo.run("switch", "-qc", "topic")
            try repo.write("topic", "枝")
            try repo.commit("枝")
            try repo.run("switch", "-q", "main")
            try repo.write("main", "幹")
            try repo.commit("幹")
            try repo.run("merge", "-q", "--no-ff", "--no-edit", "topic")
            let parents = try repo.output("log", "-1", "--format=%P")
            #expect(parents.split(separator: " ").count == 2)
            try repo.write("fix", "マージの直し")
            try repo.run("add", "fix")
            try await repo.reader.amendment().execute(message: "マージを直した")
            #expect(try repo.output("log", "-1", "--format=%P") == parents)
            #expect(try repo.output("log", "-1", "--format=%s") == "マージを直した\n")
            #expect(try repo.output("show", "HEAD:fix") == "マージの直し")
            try await repo.reader.amendment().execute(message: "もう一度")
            #expect(try repo.output("log", "-1", "--format=%P") == parents)
        }
    }

    @Test func amendIgnoresOrRefusesChangesStagedAfterTheCheck() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("初版")
            let tree = try repo.output("rev-parse", "HEAD^{tree}")
            // メッセージだけの修正には、照合の後にステージされた変更を入れない。
            try await repo.reader.amendment().execute(message: "直した", trash: { _ in }, checked: {
                try repo.write("late", "割り込み")
                try repo.run("add", "late")
            })
            #expect(try repo.output("log", "-1", "--format=%s") == "直した\n")
            #expect(try repo.output("rev-parse", "HEAD^{tree}") == tree)
            #expect(try repo.output("status", "--porcelain") == "A  late\n")

            // ステージを含める修正は、確かめたステージと違えば書かない。件数が同じ差し替えも断る。
            let plan = try await repo.reader.amendment()
            let head = try repo.output("rev-parse", "HEAD")
            #expect(await failure {
                try await plan.execute(message: "足す", trash: { _ in }, checked: {
                    try repo.write("late", "差し替え")
                    try repo.run("add", "late")
                })
            }.contains("ステージが変わりました"))
            #expect(try repo.output("rev-parse", "HEAD") == head)
            #expect(try repo.output("show", ":late") == "差し替え")
        }
    }

    @Test(arguments: [false, true]) func amendRefusesAnotherBranchAtTheSameCommit(staged: Bool) async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("初版")
            try repo.run("branch", "other")
            if staged {
                try repo.write("a", "二版")
                try repo.run("add", "a")
            }
            let refs = try repo.output("for-each-ref")
            let plan = try await repo.reader.amendment()
            #expect(await failure {
                try await plan.execute(message: "直した", trash: { _ in }, checked: {
                    try repo.run("symbolic-ref", "HEAD", "refs/heads/other")
                })
            }.contains("変わりました"))
            #expect(try repo.output("for-each-ref") == refs)
        }
    }

    @Test func amendKeepsAnUneditedMessageByteForByte() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.write("message", "\n件名  \n\n\n\n本文\t \n# 見出し\n\n")
            try repo.run("add", "a")
            try repo.run("commit", "-q", "--cleanup=verbatim", "-F", "message")
            func body() throws -> String {
                let commit = try repo.output("cat-file", "commit", "HEAD")
                let gap = try #require(commit.range(of: "\n\n"))
                return String(commit[gap.upperBound...])
            }
            let original = try body()
            try #require(original == "\n件名  \n\n\n\n本文\t \n# 見出し\n\n")
            try repo.write("a", "二版")
            try repo.run("add", "a")
            let plan = try await repo.reader.amendment()
            let unedited = try #require(plan.amending).message
            try await plan.execute(message: unedited)
            #expect(try body() == original)
            #expect(try repo.output("show", "HEAD:a") == "二版")
            // 編集したメッセージは、コミットの欄と同じく行末の空白を除く。
            try await repo.reader.amendment().execute(message: "直した  \n")
            #expect(try body() == "直した\n")
        }
    }

    @Test func amendRefusesARedirectedWorktreeAndGrafts() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("初版")
            let other = repo.home.appending(component: "elsewhere", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            let head = try repo.output("rev-parse", "HEAD")
            try repo.run("config", "core.worktree", other.path)
            #expect(await failure { try await repo.reader.amendment().execute(message: "直した") }.contains("core.worktree"))
            #expect(try repo.output("rev-parse", "HEAD") == head)
            // 同じ作業ツリーを指す設定では直せる。サブモジュールはこの形になる。
            try repo.run("config", "core.worktree", repo.root.path)
            try await repo.reader.amendment().execute(message: "直した")
            #expect(try repo.output("log", "-1", "--format=%s") == "直した\n")
            // graftsは祖先の判定を変えるので、push済みかを確かめられない。
            try repo.write(".git/info/grafts", "")
            #expect(await failure { _ = try await repo.reader.amendment() }.contains("grafts"))
        }
    }

    @Test func amendRefusesAShallowRepository() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            for subject in ["一版", "二版", "三版"] {
                try repo.write("a", subject)
                try repo.commit(subject)
            }
            // 二版はpush済みで、リモートには三版がある。三版だけを浅く取得すると、二版とのつながりが手元に無い。
            let tip = try repo.output("rev-parse", "HEAD")
            try repo.run("update-ref", "refs/remotes/origin/main", "HEAD")
            try repo.run("reset", "-q", "--hard", "HEAD~1")
            #expect(await failure { _ = try await repo.reader.amendment() }.contains("push済み"))
            try repo.write(".git/shallow", tip)
            let before = try repo.snapshot()
            #expect(await failure { _ = try await repo.reader.amendment() }
                == "浅いcloneではpush済みかを確認できないため修正できません")

            // 欄を開いた後に浅くなっても、書き換える直前に断る。
            try FileManager.default.removeItem(at: repo.root.appending(path: ".git/shallow"))
            try repo.run("update-ref", "-d", "refs/remotes/origin/main")
            let plan = try await repo.reader.amendment()
            try repo.run("update-ref", "refs/remotes/origin/main", tip.trimmingCharacters(in: .newlines))
            try repo.write(".git/shallow", tip)
            #expect(await failure { try await plan.execute(message: "直した") }.contains("浅いclone"))
            #expect(try repo.snapshot() == before)
        }
    }

    @Test func refusedAmendLeavesTheRepositoryAsItWas() async throws {
        try await withWorkspace { root, _, home in
            let repo = try Repository(root, home)
            try repo.write("a", "元")
            try repo.commit("初版")
            try repo.write("a", "二版")
            try repo.commit("二版")
            // 直前のコミットを打ち消すステージ。空になるコミットはGitが断る。
            try repo.write("a", "元")
            try repo.run("add", "a")
            var before = try repo.snapshot()
            let plan = try await repo.reader.amendment()
            #expect(await failure { try await plan.execute(message: "空") }.contains("would make"))
            #expect(try repo.snapshot() == before)
            #expect(await failure { try await plan.execute(message: " \n") } == "コミットメッセージが空か無効です")

            try repo.write("a", "三版")
            try repo.run("add", "a")
            try repo.hook("pre-commit", "echo 'hook rejected' >&2\nexit 1")
            before = try repo.snapshot()
            let rejected = try await repo.reader.amendment()
            #expect(await failure { try await rejected.execute(message: "直した") } == "hook rejected")
            #expect(try repo.snapshot() == before)

            // 欄を開いている間に別のコミットが積まれたら、そのコミットを書き換えない。
            try FileManager.default.removeItem(at: repo.root.appending(path: ".git/hooks/pre-commit"))
            try repo.run("commit", "-qm", "割り込み")
            before = try repo.snapshot()
            #expect(await failure { try await rejected.execute(message: "直した") }.contains("変わりました"))
            #expect(try repo.snapshot() == before)
            try repo.output("rev-parse", "HEAD").write(to: repo.root.appending(path: ".git/MERGE_HEAD"), atomically: true, encoding: .utf8)
            #expect(await failure { _ = try await repo.reader.amendment() }.contains("Gitの操作中"))
        }
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
struct GitSwitchTests {
    private func branched(_ root: URL, _ home: URL) throws -> Repository {
        let repo = try Repository(root, home)
        try repo.write("shared", "幹")
        try repo.write("same", "同じ")
        try repo.commit("初版")
        try repo.run("switch", "-qc", "topic")
        try repo.write("shared", "枝")
        try repo.write("only-topic", "枝だけ")
        try repo.commit("枝")
        try repo.run("switch", "-q", "main")
        return repo
    }

    @Test func switchesToLocalBranchCarryingUnrelatedEdits() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            // 同じ名前のタグとファイルがあってもブランチへ移る。
            try repo.run("tag", "topic")
            try repo.write("topic", "同名のファイル")
            try repo.write("same", "書きかけ")
            let plan = try await repo.plan("refs/heads/topic")
            #expect(plan.source == "main" && plan.destination == "topic" && plan.tracking == nil)
            #expect(plan.dirtyCount == 2 && !plan.leavesCommitBehind)
            #expect(try await plan.execute() == "topic へ切り替えました")
            #expect(try repo.output("symbolic-ref", "HEAD") == "refs/heads/topic\n")
            #expect(try repo.text("shared") == "枝")
            #expect(try repo.text("same") == "書きかけ")
            #expect(try repo.text("topic") == "同名のファイル")
            #expect(await failure { _ = try await repo.plan("refs/heads/topic") } == "今のブランチです")
        }
    }

    @Test func overlappingEditsAreRefusedByGitWithoutTouchingAnything() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            for (path, ignored) in [("shared", false), ("only-topic", false), ("only-topic", true)] {
                if ignored { try repo.write(".git/info/exclude", "only-topic\n") }
                try repo.write(path, "書きかけ")
                let before = try repo.snapshot()
                let plan = try await repo.plan("refs/heads/topic")
                do {
                    _ = try await plan.execute()
                    Issue.record("重なる変更があるのに切り替わりました")
                } catch let error as GitSync.Failure {
                    #expect(error.message.contains("would be overwritten by checkout"))
                    #expect(error.message.contains(path))
                    #expect(!error.uncertain && !error.checkoutStarted)
                }
                #expect(try repo.snapshot() == before)
                #expect(try repo.text(path) == "書きかけ")
                try repo.run("checkout", "-q", "--", "shared")
                try? FileManager.default.removeItem(at: repo.root.appending(path: "only-topic"))
            }
        }
    }

    @Test func remoteOnlyBranchCreatesATrackingLocalBranch() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            try repo.run("remote", "add", "origin", "git@fixture.invalid:repo")
            try repo.run("update-ref", "refs/remotes/origin/feature/a", "topic")
            let plan = try await repo.plan("refs/remotes/origin/feature/a")
            #expect(plan.destination == "feature/a" && plan.tracking == "origin/feature/a")
            _ = try await plan.execute()
            #expect(try repo.output("rev-parse", "--abbrev-ref", "HEAD", "@{upstream}") == "feature/a\norigin/feature/a\n")
            #expect(try repo.text("shared") == "枝")
            try repo.run("switch", "-q", "main")
            #expect(await failure { _ = try await repo.plan("refs/remotes/origin/feature/a") }.contains("feature/a が追跡しています"))
        }
    }

    @Test func remoteBranchesThatCannotBeTrackedAreRefusedBeforeCheckout() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            try repo.run("remote", "add", "origin", "git@fixture.invalid:repo")
            try repo.run("update-ref", "refs/remotes/origin/other", "topic")
            let before = try repo.snapshot()
            for name in ["Topic", "topic/child"] {
                try repo.run("update-ref", "refs/remotes/origin/\(name)", "topic")
                #expect(await failure { _ = try await repo.plan("refs/remotes/origin/\(name)") }.contains("名前が重なる"))
                try repo.run("update-ref", "-d", "refs/remotes/origin/\(name)")
            }
            #expect(await failure { _ = try await repo.plan("refs/remotes/origin/none") }.contains("見つかりません"))
            #expect(try repo.snapshot() == before)
            try repo.run("remote", "add", "mirror", "git@fixture.invalid:mirror")
            try repo.run("config", "remote.mirror.fetch", "+refs/heads/*:refs/remotes/origin/*")
            #expect(await failure { _ = try await repo.plan("refs/remotes/origin/other") }.contains("重なっている"))
            try repo.run("remote", "remove", "mirror")
            try repo.run("update-ref", "refs/remotes/origin/other", "topic")
            try repo.run("config", "remote.origin.fetch", "+refs/heads/main:refs/remotes/origin/main")
            #expect(await failure { _ = try await repo.plan("refs/remotes/origin/other") }.contains("標準の追跡ブランチではありません"))
            #expect(try repo.output("symbolic-ref", "HEAD") == "refs/heads/main\n")
        }
    }

    @Test func redirectedWorktreeIsRefusedWithoutTouchingTheOtherFolder() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            let other = repo.home.appending(component: "elsewhere", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            for (name, text) in [("shared", "幹"), ("same", "同じ")] {
                try Data(text.utf8).write(to: other.appending(component: name))
            }
            try repo.run("config", "core.worktree", other.path)
            let plan = try await repo.plan("refs/heads/topic")
            #expect(await failure { _ = try await plan.execute() }.contains("core.worktree"))
            #expect(try String(contentsOf: other.appending(component: "shared"), encoding: .utf8) == "幹")
            #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).count == 2)
            #expect(try repo.output("symbolic-ref", "HEAD") == "refs/heads/main\n")
        }
    }

    @Test func hooksCanStillUseAnotherRepository() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            let other = repo.home.appending(component: "other", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            try runFixtureGit(repo.reader.executable, in: other, arguments: ["init", "-q", "-b", "trunk"])
            for name in ["post-checkout", "pre-commit"] {
                // メッセージだけの修正では、Gitが一時的なインデックスのパスをフックへ渡す。別のリポジトリでは外す。
                try repo.hook(name, "unset GIT_INDEX_FILE\ngit -C '\(other.path)' -c user.name=h -c user.email=h@example.invalid commit -q --allow-empty -m \(name)")
            }
            _ = try await repo.plan("refs/heads/topic").execute()
            try await repo.reader.amendment().execute(message: "直した")
            try runFixtureGit(repo.reader.executable, in: other, arguments: ["rev-parse", "--verify", "--quiet", "trunk~1"])
            #expect(try repo.output("log", "-1", "--format=%s") == "直した\n")
        }
    }

    @Test func gitErrorsAreNotTreatedAsMissingValues() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            let read = GitViewRead(repo.reader, deadline: .now + .seconds(10), bytes: 1_000_000, cancelled: { false })
            #expect(try read.optionalLine(["rev-parse", "--verify", "--quiet", "refs/heads/none"]) == nil)
            #expect(await failure { _ = try read.optionalLine(["symbolic-ref", "--unknown"]) } != "")

            // 取得先の設定が無いリモートは、追跡ブランチと重なりようがない。
            try repo.run("remote", "add", "origin", "git@fixture.invalid:repo")
            try repo.run("update-ref", "refs/remotes/origin/other", "topic")
            try repo.run("remote", "add", "mirror", "git@fixture.invalid:mirror")
            try repo.run("config", "--unset-all", "remote.mirror.fetch")
            _ = try await repo.plan("refs/remotes/origin/other")

            // Gitは壊れた参照も終了コード1で返す。最初のコミットの前とは区別する。
            let graph = try await repo.reader.graph()
            try repo.write(".git/refs/heads/main", "壊れた参照\n")
            #expect(await failure { _ = try await GitSwitch.prepare("refs/heads/topic", reader: repo.reader, graph: graph) } != "")
        }
    }

    @Test func switchesFromAnUnbornBranchAndRefusalOnDetachedHeadIsCertain() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            try repo.run("switch", "-q", "--detach", "main")
            try repo.write("shared", "書きかけ")
            let plan = try await repo.plan("refs/heads/topic")
            do {
                _ = try await plan.execute()
                Issue.record("重なる変更があるのに切り替わりました")
            } catch let error as GitSync.Failure {
                #expect(!error.uncertain && !error.checkoutStarted)
            }
            try repo.run("checkout", "-q", "--", "shared")
            try repo.run("switch", "-q", "--orphan", "empty")
            #expect(try await repo.plan("refs/heads/topic").execute() == "topic へ切り替えました")
        }
    }

    @Test func branchUsedByAnotherWorktreeShowsTheGitMessage() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            let other = repo.home.appending(component: "linked")
            try repo.run("worktree", "add", "-q", other.path, "topic")
            let before = try repo.snapshot()
            let plan = try await repo.plan("refs/heads/topic")
            let message = await failure { _ = try await plan.execute() }
            #expect(message.contains("already") && message.contains("worktree") && message.contains(other.path))
            #expect(try repo.snapshot() == before)
        }
    }

    @Test func amendsAndSwitchesInsideALinkedWorktree() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            let linked = repo.home.appending(component: "linked", directoryHint: .isDirectory)
            try repo.run("branch", "spare")
            try repo.run("worktree", "add", "-q", linked.path, "topic")
            let main = try repo.output("rev-parse", "main")
            let tree = try #require(GitWorktree(containing: linked, isCancelled: { false }))
            let reader = GitViewReader(root: tree.root, worktree: tree, executable: repo.reader.executable,
                                       configurationHome: home)
            try await reader.amendment().execute(message: "直した")
            #expect(try repo.output("log", "-1", "--format=%s", "topic") == "直した\n")
            let plan = try await GitSwitch.prepare("refs/heads/spare", reader: reader, graph: reader.graph())
            #expect(try await plan.execute() == "spare へ切り替えました")
            #expect(try String(contentsOf: linked.appending(component: "shared"), encoding: .utf8) == "幹")
            #expect(try repo.output("rev-parse", "main") == main && repo.output("symbolic-ref", "HEAD") == "refs/heads/main\n")
        }
    }

    @Test func detachedCommitAndChangesAfterConfirmation() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            try repo.run("switch", "-q", "--detach", "main")
            #expect(try await !repo.plan("refs/heads/topic").leavesCommitBehind)
            try repo.run("commit", "--allow-empty", "-qm", "どこにも無い")
            let plan = try await repo.plan("refs/heads/topic")
            #expect(plan.leavesCommitBehind && plan.source.hasPrefix("detached HEAD "))
            try repo.run("commit", "--allow-empty", "-qm", "確認中のコミット")
            #expect(await failure { _ = try await plan.execute() }.contains("ブランチが変わりました"))
            try repo.run("switch", "-q", "main")
            let next = try await repo.plan("refs/heads/topic")
            try repo.run("branch", "-qf", "topic", "main")
            #expect(await failure { _ = try await next.execute() }.contains("ブランチが変わりました"))
            #expect(try repo.output("symbolic-ref", "HEAD") == "refs/heads/main\n")
        }
    }

    @Test func failingPostCheckoutHookReportsThatTheBranchMoved() async throws {
        try await withWorkspace { root, _, home in
            let repo = try branched(root, home)
            try repo.hook("post-checkout", "echo 'hook failed' >&2\nexit 3")
            let plan = try await repo.plan("refs/heads/topic")
            do {
                _ = try await plan.execute()
                Issue.record("フックの失敗を知らせませんでした")
            } catch let error as GitSync.Failure {
                #expect(error.checkoutStarted && error.uncertain)
                #expect(error.message.contains("topic へ切り替わりました") && error.message.contains("hook failed"))
            }
            #expect(try repo.output("symbolic-ref", "HEAD") == "refs/heads/topic\n")
            #expect(try repo.text("shared") == "枝")
        }
    }
}
