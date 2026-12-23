import Foundation
import Testing
@testable import TsuzuraCore

// SSHだけを置き換え、実際のupload-pack/receive-packを使い捨てのbareリポジトリへ向ける。
private struct SyncFixture {
    let root: URL
    let bare: URL
    let reader: GitViewReader
    let transport: GitTransport

    init(_ directory: URL, _ home: URL) throws {
        root = directory.resolvingSymlinksInPath()
        bare = home.appending(component: "origin.git")
        let git = try #require(GitWorktree.executable())
        try runFixtureGit(git, in: root, arguments: ["init", "-q", "-b", "main"])
        let tree = try #require(GitWorktree(containing: root, isCancelled: { false }))
        reader = GitViewReader(root: root, worktree: tree, executable: git, configurationHome: home)
        let ssh = home.appending(component: "ssh")
        try """
        unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS
        for arg do last="$arg"; done
        case "$last" in
          git-upload-pack*) exec '\(git.path)' upload-pack '\(bare.path)' ;;
          git-receive-pack*) exec '\(git.path)' receive-pack '\(bare.path)' ;;
          *) exit 1 ;;
        esac
        """.write(to: ssh, atomically: true, encoding: .utf8)
        transport = GitTransport(ssh: "/bin/sh '\(ssh.path)'")
        try run("config", "user.name", "Test")
        try run("config", "user.email", "test@example.invalid")
        try run("commit", "--allow-empty", "-qm", "base")
        try run("clone", "--bare", "-q", ".", bare.path)
        try run("remote", "add", "origin", "git@fixture.invalid:repo")
        try run("update-ref", "refs/remotes/origin/main", "HEAD")
        try run("branch", "-q", "--set-upstream-to=origin/main")
    }

    func run(_ args: String...) throws {
        try runFixtureGit(reader.executable, in: root, arguments: args)
    }

    func advanceRemote() throws {
        try run("switch", "-qc", "peer")
        try Data("remote".utf8).write(to: root.appending(component: "incoming"))
        try run("add", "incoming")
        try run("commit", "-qm", "peer")
        try run("-C", bare.path, "fetch", "-q", root.path, "peer:refs/heads/main")
        try run("switch", "-q", "main")
    }

    func plan(_ action: GitSync.Action) async throws -> GitSync {
        try await GitSync.prepare(action, reader: reader, graph: reader.graph())
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
struct GitSyncTests {
    @Test func autoFetchRequiresBothWorktreeAndGitDirectory() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            let graph = try await repo.reader.graph()
            let prefix = URL(filePath: String(repo.root.path.dropLast()))
            #expect(!graph.allowsAutoFetch(reader: repo.reader, folders: []))
            #expect(!graph.allowsAutoFetch(reader: repo.reader, folders: [prefix]))
            let other = home.resolvingSymlinksInPath().appending(component: "linked")
            try repo.run("worktree", "add", "-q", "-b", "another", other.path)
            let reader = try await GitViewReader.open(in: other)
            let linked = try await reader.graph()
            for folders in [[repo.root], [other]] {
                #expect(!linked.allowsAutoFetch(reader: reader, folders: folders))
                await #expect(throws: GitSync.Failure.self) {
                    _ = try await GitSync.prepare(.fetch, reader: reader, graph: linked, autoFetchFolders: folders)
                }
            }
            _ = try await GitSync.prepare(.fetch, reader: reader, graph: linked, autoFetchFolders: [repo.root, other])
            let link = repo.root.appending(component: "outside")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
            let alias = try await GitViewReader.open(in: link)
            #expect(!linked.allowsAutoFetch(reader: alias, folders: [repo.root]))
        }
    }

    @Test func autoFetchUpdatesTrackingRefsWithoutHooksOrCheckout() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.advanceRemote()
            let graph = try await repo.reader.graph()
            let head = root.appending(path: ".git/FETCH_HEAD")
            try Data("previous".utf8).write(to: head)
            try repo.run("config", "hook.reject.event", "reference-transaction")
            try repo.run("config", "hook.reject.command", "/usr/bin/false")
            let hook = root.appending(path: ".git/hooks/reference-transaction")
            try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            let plan = try await GitSync.prepare(.fetch, reader: repo.reader, graph: graph, autoFetchFolders: [repo.root])
            let outcome = try await plan.execute(using: repo.transport)
            #expect(outcome.fetchedChanges)
            let updated = try await repo.reader.graph()
            #expect(updated.head == graph.head)
            #expect(updated.refs.first { $0.ref == updated.branch }?.behind == 1)
            #expect(try Data(contentsOf: head) == Data("previous".utf8))
            #expect(!FileManager.default.fileExists(atPath: root.appending(component: "incoming").path))
        }
    }

    @Test func slowSSHIsNotReportedAsSuccess() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            let plan = try await repo.plan(.fetch)
            let slow = GitTransport(ssh: "/bin/sh -c 'exec /bin/sleep 5'", timeout: .milliseconds(250), terminationGrace: 0.2)
            do {
                _ = try await plan.execute(using: slow)
                Issue.record("時間切れを成功にした")
            } catch let error as GitSync.Failure {
                #expect(error.uncertain)
            }
        }
    }

    @Test func timeoutIncludesPrePushOutput() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.run("commit", "--allow-empty", "-qm", "local")
            let hook = root.appending(path: ".git/hooks/pre-push")
            try "#!/bin/sh\necho running-tests >&2\nexec /bin/sleep 10\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            let plan = try await repo.plan(.push)
            var transport = repo.transport
            transport.timeout = .seconds(2)
            transport.terminationGrace = 0.2
            do {
                _ = try await plan.execute(using: transport)
                Issue.record("時間切れを成功にした")
            } catch let error as GitSync.Failure {
                #expect(error.uncertain)
                #expect(error.message.contains("running-tests"))
            }
        }
    }

    @Test func prePushRunsToolsFromMiseAndCanInspectAnotherRepository() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.run("commit", "--allow-empty", "-qm", "local")
            let shims = home.appending(path: ".local/share/mise/shims")
            try FileManager.default.createDirectory(at: shims, withIntermediateDirectories: true)
            let tool = shims.appending(component: "check-other-repo")
            try """
            #!/bin/sh
            git -C '\(repo.bare.path)' rev-parse --is-bare-repository
            """.write(to: tool, atomically: true, encoding: .utf8)
            let hook = root.appending(path: ".git/hooks/pre-push")
            try """
            #!/bin/sh
            echo "bare=$(check-other-repo)"
            printf 'reason: https://user:secret@example.invalid/rule?token=hidden\\r\\nnext line\\r\\n'
            exit 1
            """.write(to: hook, atomically: true, encoding: .utf8)
            for executable in [tool, hook] {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            }
            let plan = try await repo.plan(.push)
            do {
                _ = try await plan.execute(using: repo.transport)
                Issue.record("pre-pushが拒否した変更を送信した")
            } catch let error as GitSync.Failure {
                #expect(error.message.contains("bare=true"))
                #expect(error.message.contains("reason: https://…@example.invalid/rule"))
                #expect(error.message.contains("next line"))
                #expect(!error.message.contains("secret"))
                #expect(!error.message.contains("hidden"))
            }
        }
    }

    @Test func postMergeChildDoesNotHoldPullLock() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.advanceRemote()
            let hook = root.appending(path: ".git/hooks/post-merge")
            try "#!/bin/sh\n/bin/sleep 10 &\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            let plan = try await repo.plan(.pull)
            let start = ContinuousClock.now
            let result = try await plan.execute(using: repo.transport)
            #expect(result.checkedOut)
            #expect(start.duration(to: .now) < .seconds(9))
        }
    }

    @Test func undoAndRedoKeepUnrelatedFiles() async throws {
        try await withWorkspace { outside, fs, _ in
            let root = try fs.create(named: "repo/", in: outside)
            let inside = try fs.reference(at: fs.create(named: "a", in: root))
            let other = try fs.reference(at: fs.create(named: "b", in: outside))
            let parent = FileReference(url: root.deletingLastPathComponent(), values: nil)
            var history = FileUndoHistory()
            history.record([.trash(inside), .trash(other), .trash(parent), .restore(other, to: inside.url)])
            let result = await FileActions(fileSystem: fs).undo([.trash(inside), .trash(other)])
            history.recordInverse(of: .undo, result)
            history.discardOperations(in: root)
            for direction in [FileHistoryDirection.undo, .redo] {
                let next = history.takeLast(direction)
                let batch = try #require(next)
                #expect(batch.map(\.name) == ["b"])
            }
        }
    }

    @Test func fetchFailureReportsCauseWithoutPorcelainRecords() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.advanceRemote()
            let plan = try await repo.plan(.fetch)
            try Data().write(to: root.appending(path: ".git/refs/remotes/origin/main.lock"))
            do {
                _ = try await plan.execute(using: repo.transport)
                Issue.record("追跡ブランチのロック中にfetchが成功した")
            } catch let error as GitSync.Failure {
                #expect(error.message.contains("cannot lock ref"))
                #expect(!error.message.split(separator: "\n").contains { $0.hasPrefix("! ") })
            }
        }
    }

    @Test func fetchPullAndPush() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.advanceRemote()
            let fetch = try await repo.plan(.fetch)
            let fetched = try await fetch.execute(using: repo.transport)
            #expect(fetched.feedback == "fetch完了")
            let unchanged = try await repo.plan(.fetch).execute(using: repo.transport)
            #expect(unchanged.feedback == "変更なし")
            let graph = try await repo.reader.graph()
            #expect(graph.refs.first { $0.ref == graph.branch }?.behind == 1)
            // fetch後にもう1件増えた。表示中の1件ではなく、pullで取り込む2件を知らせる。
            try repo.run("switch", "-q", "peer")
            try repo.run("commit", "--allow-empty", "-qm", "another")
            try repo.run("-C", repo.bare.path, "fetch", "-q", root.path, "peer:refs/heads/main")
            try repo.run("switch", "-q", "main")
            let pull = try await repo.plan(.pull)
            let result = try await pull.execute(using: repo.transport)
            #expect(result.checkedOut)
            #expect(result.feedback == "2件をpull")
            let current = try await repo.plan(.pull).execute(using: repo.transport)
            #expect(!current.checkedOut && current.feedback == "変更なし")
            #expect(try String(contentsOf: root.appending(component: "incoming"), encoding: .utf8) == "remote")
            try repo.run("commit", "--allow-empty", "-qm", "one")
            try repo.run("commit", "--allow-empty", "-qm", "two")
            let push = try await repo.plan(.push)
            #expect(push.push?.commits.map { String($0.suffix(3)) } == ["two", "one"])
            let sent = try await push.execute(using: repo.transport)
            #expect(sent.pushed)
            #expect(sent.message == "2件をpushしました")
            let tip = try #require(try await repo.reader.graph().head)
            try repo.run("-C", repo.bare.path, "merge-base", "--is-ancestor", tip, "refs/heads/main")
        }
    }

    @Test func alreadyPushedTipDoesNotCelebrate() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.run("commit", "--allow-empty", "-qm", "local")
            let plan = try await repo.plan(.push)
            try repo.run("-C", repo.bare.path, "fetch", "-q", root.path, "main:refs/heads/main")
            let result = try await plan.execute(using: repo.transport)
            #expect(!result.pushed)
            #expect(result.message == "送信先は更新済みです")
        }
    }

    @Test func changedAfterPreparation() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.run("commit", "--allow-empty", "-qm", "local")
            let push = try await repo.plan(.push)
            try repo.run("remote", "set-url", "origin", "git@fixture.invalid:other")
            let second = try await repo.plan(.push)
            await #expect(throws: GitSync.Failure.self) { try await push.execute(using: repo.transport) }
            try repo.run("commit", "--allow-empty", "-qm", "moved")
            await #expect(throws: GitSync.Failure.self) { try await second.execute(using: repo.transport) }
            let third = try await repo.plan(.push)
            try repo.run("switch", "-qc", "other")
            await #expect(throws: GitSync.Failure.self) { try await third.execute(using: repo.transport) }
            let expected = try #require(push.tracking?.expected)
            try repo.run("-C", repo.bare.path, "merge-base", "--is-ancestor", "main", expected)
            #expect(try await repo.reader.graph().refs.first { $0.ref == "refs/remotes/origin/main" }?.hash == push.tracking?.expected)
        }
    }

    @Test func staleLeaseCannotOverwriteRemote() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.advanceRemote()
            try repo.run("commit", "--allow-empty", "-qm", "local")
            let push = try await repo.plan(.push)
            await #expect(throws: GitSync.Failure.self) { try await push.execute(using: repo.transport) }
            try repo.run("-C", repo.bare.path, "cat-file", "-e", "main:incoming")
            let pull = try await repo.plan(.pull)
            await #expect(throws: GitSync.Failure.self) { try await pull.execute(using: repo.transport) }
            #expect(try await repo.reader.graph().head == push.tracking?.source)
        }
    }

    @Test func blocksDirtyAndUnsafeRefspec() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try Data().write(to: root.appending(component: "untracked"))
            await #expect(throws: GitSync.Failure.self) { try await repo.plan(.pull) }
            try repo.run("config", "remote.origin.fetch", "+refs/heads/*:refs/heads/*")
            await #expect(throws: GitSync.Failure.self) { try await repo.plan(.fetch) }
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".git/FETCH_HEAD").path))
        }
    }

    @Test func rejectsPartialCloneBeforeFetchButAllowsUnrelatedRemotes() async throws {
        try await withWorkspace { root, _, home in
            let repo = try SyncFixture(root, home)
            try repo.run("remote", "add", "backup", home.path)
            try repo.run("remote", "set-url", "origin", "git@fixture.invalid:/repo.git")
            _ = try await repo.plan(.pull)
            try repo.run("config", "remote.origin.promisor", "true")
            await #expect(throws: GitSync.Failure.self) { try await repo.plan(.pull) }
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".git/FETCH_HEAD").path))
        }
    }
}
