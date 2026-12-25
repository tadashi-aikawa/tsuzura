import Darwin
import Foundation

extension GitSync {
    package struct Outcome: Sendable {
        package let message: String
        package var checkedOut = false
        package var pushed = false
        package var fetchedChanges = false
        /// ブランチ一覧に短く出す結果。pushは専用のパネルで知らせる。
        package var feedback = ""
    }

    /// 実行後にTaskを取り消しても結果とロックを捨てない。通信とcheckoutは同じ期限を使う。
    package func execute() async throws -> Outcome {
        // pre-pushでテストを実行する時間を含める。
        try await execute(using: GitTransport(timeout: .seconds(action == .push ? 300 : 60)))
    }

    func execute(using transport: GitTransport) async throws -> Outcome {
        let current = try await Self.prepare(action, reader: reader, graph: graph, autoFetchFolders: autoFetchFolders)
        guard location == current.location, remotes.map(\.endpoints) == current.remotes.map(\.endpoints),
              tracking == current.tracking, push == current.push else {
            throw Self.changed
        }
        // 自動fetchだけはアプリ終了時に通信も打ち切る。手動操作は結果が確定するまで待つ。
        if autoFetchFolders != nil {
            return try await GitViewReader.background { cancelled in
                try run(transport, deadline: .now + transport.timeout, cancelled: cancelled)
            }
        }
        return try await FileIO.run {
            Result { try run(transport, deadline: .now + transport.timeout) }
        }.get()
    }

    private func run(_ transport: GitTransport, deadline: ContinuousClock.Instant,
                     cancelled: @escaping @Sendable () -> Bool = { false }) throws -> Outcome {
        let read = GitViewRead(reader, deadline: deadline, bytes: reader.limits.graphBytes, cancelled: { false })
        func write(_ args: [String], reserve: Duration = .zero) throws -> String {
            guard Location(root: root) == location else { throw Self.changed }
            return try transport.run(args, pushing: action == .push, reader: reader, deadline: deadline - reserve,
                                     cancelled: cancelled)
        }

        let fetch = ["fetch", "--no-all", "--no-tags", "--no-prune-tags", "--no-recurse-submodules",
                     "--no-auto-maintenance", "--no-write-commit-graph", "--refmap="]
        switch action {
        case .fetch:
            // 閲覧が契機のときはフックを起動せず、ターミナルでのfetchが残したFETCH_HEADも保つ。
            let config = autoFetchFolders == nil ? [] : [
                "-c", "core.hooksPath=/dev/null", "-c", "hook.reference-transaction.enabled=false",
            ]
            let options = autoFetchFolders == nil ? [] : ["--no-write-fetch-head", "--upload-pack=git-upload-pack"]
            var failures: [String] = []
            var updated = false
            for remote in remotes {
                do {
                    // --verbose を付けなければ更新・追加・削除したrefだけが出る。
                    let report = try write(config + remote.pin(push: false) + fetch + options + ["--prune", "--porcelain", "--",
                        remote.name, "+refs/heads/*:refs/remotes/\(remote.name)/*"])
                    if !report.isEmpty { updated = true }
                } catch let error as Failure {
                    if error.uncertain { throw error }
                    failures.append("\(remote.name)　\(error.message)")
                }
            }
            if !failures.isEmpty { throw Failure(failures.joined(separator: "\n")) }
            return Outcome(message: "fetchしました", fetchedChanges: updated, feedback: updated ? "fetch完了" : "変更なし")
        case .push:
            guard let t = tracking, let push else { throw Self.changed }
            // leaseだけでは履歴の上書きも通る。prepareで祖先を検証した組だけを完全なhashで送る。
            let output = try write(t.remote.pin(push: true) + [
                "-c", "remote.\(t.remote.name).mirror=false", "-c", "push.pushOption=",
                "push", "--porcelain", "--no-follow-tags",
                "--recurse-submodules=no", "--force-with-lease=\(t.destination):\(t.expected)",
                "--", t.remote.name, "\(t.source):\(t.destination)",
            ])
            guard let update = output.split(separator: "\n").first(where: { $0.contains(":\(t.destination)\t") })
            else { throw Failure.unknown("送信先の更新を確認できません") }
            if update.hasPrefix("=\t") { return Outcome(message: "送信先は更新済みです") }
            guard update.hasPrefix(" \t") else { throw Failure.unknown("送信先の更新を確認できません") }
            return Outcome(message: "\(push.commits.count)件をpushしました", pushed: true)
        case .pull:
            guard let t = tracking else { throw Self.changed }
            // 消えた追跡先の古いrefを使わない。今回取得したブランチ1件のhashを出力と照らす。
            let report = try write(t.remote.pin(push: false) + fetch + [
                "--no-prune", "--verbose", "--porcelain", "--", t.remote.name, "+\(t.destination):\(t.upstream)",
            ], reserve: .seconds(20))
            guard try read.syncRemotes(for: .pull, selected: t.remote.name).map(\.endpoints) == remotes.map(\.endpoints) else {
                throw Self.changed
            }
            let next = try read.tracking(graph, remotes: remotes, afterFetch: true)
            let hash = next.expected
            guard report.split(separator: "\n").contains(where: {
                $0.hasSuffix(" \(hash) \(t.upstream)")
            }) else { throw Self.changed }
            try read.checkPull(location)
            let base = try read.line(["--no-replace-objects", "merge-base", t.source, hash])
            if base == hash { return Outcome(message: "取り込む変更はありません", feedback: "変更なし") }
            guard base == t.source else { throw Failure("履歴が分岐しています。早送りできません") }
            // グラフの遅れは取得前の件数。今回実際に早送りする範囲を数える。
            let count = try? read.line(["--no-replace-objects", "rev-list", "--count", "\(t.source)..\(hash)", "--"])
            guard try read.tracking(graph, remotes: remotes, afterFetch: true) == next else { throw Self.changed }
            guard ContinuousClock.now + .seconds(15) < deadline else {
                throw Failure("早送りの時間が足りません。もう一度pullしてください")
            }
            do {
                _ = try write(["merge", "--ff-only", "--no-squash", "--no-autostash", "--no-overwrite-ignore", "--", hash])
                return Outcome(message: "pullしました", checkedOut: true,
                               feedback: count.map { "\($0)件をpull" } ?? "pull完了")
            } catch var error as Failure {
                if error.uncertain {
                    error = .unknown("""
                        \(error.message)
                        早送り先　\(hash)
                        直前の未コミット変更は0件でした。作業ツリーとHEADを確認してください。
                        """)
                }
                error.checkoutStarted = true
                throw error
            }
        }
    }
}

extension GitSync.Failure {
    static func unknown(_ detail: String) -> Self {
        var failure = Self(detail)
        failure.uncertain = true
        return failure
    }
}

/// 通信・書き込みを伴う操作用。グラフの読み込み用Gitとは起動経路を分ける。
struct GitTransport: Sendable {
    var ssh = "/usr/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=yes"
    var timeout: Duration = .seconds(60)
    /// 時間切れでSIGTERMを送ってからSIGKILLを送るまでの猶予。テストでは短くする。
    var terminationGrace: TimeInterval = 2

    /// 書き込みと同じ探し方でGitが見つける場所が、確かめた作業ツリーと同じかを照らす。
    /// `commit` と `switch` にはフックのために場所を渡さないので、`core.worktree` が別のフォルダを指すとそちらを書き換える。
    func requireWorktree(_ location: GitSync.Location, operation: String, reader: GitViewReader,
                         deadline: ContinuousClock.Instant) throws {
        let found = try ["--git-common-dir", "--absolute-git-dir", "--show-toplevel"].map { option in
            let path = try run(["rev-parse", "--path-format=absolute", option], pushing: false, reader: reader, deadline: deadline)
            return GitSync.Location.DirectoryID(path.hasSuffix("\n") ? String(path.dropLast()) : path)
        }
        guard found == location.ids else {
            throw GitSync.Failure("Gitの設定(core.worktree)が別のフォルダを指しているため、\(operation)を実行できません")
        }
    }

    func run(_ args: [String], pushing: Bool, reader: GitViewReader, deadline: ContinuousClock.Instant,
             input: Data? = nil, cancelled: @Sendable () -> Bool = { false }) throws -> String {
        guard ContinuousClock.now < deadline else { throw GitSync.Failure("実行時間の上限に達しました") }
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME", "TMPDIR", "XDG_CONFIG_HOME", "SSH_AUTH_SOCK"].contains($0.key)
        }
        if let home = reader.configurationHome {
            env["HOME"] = home.path
            env["GIT_CONFIG_NOSYSTEM"] = "1"
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        }
        let root = reader.worktree.root
        if pushing || ["commit", "switch", "rev-parse"].contains(args.first) {
            // フックの git -C が別のリポジトリを扱えるよう、親への探索だけを止める。
            // rev-parse は、commit と switch が見つける場所を先に調べるために使う。
            let parent = root.deletingLastPathComponent().path
            guard !parent.contains(":") else { throw GitSync.Failure("親フォルダのパスに : が含まれています") }
            env["GIT_CEILING_DIRECTORIES"] = parent
        } else {
            env["GIT_DIR"] = root.appending(component: ".git").path
            env["GIT_WORK_TREE"] = root.path
        }
        var path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let home = env["HOME"], home.hasPrefix("/"), !home.contains(":") {
            path += ":\(home)/.local/share/mise/shims"
        }
        env["PATH"] = path
        env["GIT_ALLOW_PROTOCOL"] = pushing ? "ssh" : "https:ssh"
        env["GIT_SSH_COMMAND"] = ssh
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/false"
        env["GIT_NO_REPLACE_OBJECTS"] = "1"
        env["GIT_GRAFT_FILE"] = "/dev/null"
        env["GIT_NO_LAZY_FETCH"] = "1"
        env["LC_ALL"] = "C"
        let process = Process()
        process.environment = env
        process.executableURL = reader.executable
        process.currentDirectoryURL = reader.worktree.root
        process.arguments = ["--no-pager", "-c", "maintenance.auto=false", "-c", "gc.auto=0",
                             "-c", "submodule.recurse=false", "-c", "core.fsmonitor=false",
                             // GIT_GRAFT_FILE=/dev/null でもGitは非推奨のヒントを標準エラーに出す。
                             // フック内のGitにもこの指定を引き継ぎ、betterleaksの検査を妨げない。
                             "-c", "advice.graftFileDeprecated=false"] + args
        // 長いパス一覧やコミットメッセージは引数に載せない。匿名の一時ファイルなら、
        // hookの出力待ちと標準入力の書き込み待ちが互いに詰まらない。
        let stream = input == nil ? nil : tmpfile()
        defer { if let stream { fclose(stream) } }
        if let input {
            guard let stream else { throw GitSync.Failure("Gitの入力を準備できません") }
            let handle = FileHandle(fileDescriptor: fileno(stream), closeOnDealloc: false)
            try handle.write(contentsOf: input)
            try handle.seek(toOffset: 0)
            process.standardInput = handle
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let handles = [out.fileHandleForReading, err.fileHandleForReading]
        defer { for handle in handles { try? handle.close() } }
        if cancelled() { throw CancellationError() }
        try process.run()
        let pid = process.processIdentifier
        let group = getpgid(pid) == pid
        var streams = handles.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var data = [Data(), Data()]
        func diagnostics() -> String {
            // fetchの標準出力はrefごとの機械処理用の行。pushではhookの標準出力も残す。
            var details = String(decoding: data[1], as: UTF8.self)
            if pushing || !args.contains("--porcelain") { details += "\n" + String(decoding: data[0], as: UTF8.self) }
            return details.split(whereSeparator: \.isNewline).map { line in
                guard line.contains("://") else { return String(line) }
                return String(line)
                    .replacingOccurrences(of: #"://[^/\s?#]*@"#, with: "://…@", options: .regularExpression)
                    .replacingOccurrences(of: #"(://[^\s?#]*)[?#]\S*"#, with: "$1…", options: .regularExpression)
            }.joined(separator: "\n")
        }
        var drainUntil: ContinuousClock.Instant?
        var buffer = [UInt8](repeating: 0, count: 32768)
        // hookやsshがパイプを保ったままでも期限を超えてロックを握らない。
        while process.isRunning || streams.contains(where: { $0.fd >= 0 }) {
            if !process.isRunning {
                // hookの子がパイプを引き継いでも、終了したGitの成否は確定している。
                if drainUntil == nil { drainUntil = .now + .seconds(1) }
                if let drainUntil, ContinuousClock.now >= drainUntil {
                    if group { _ = kill(-pid, SIGTERM) }
                    break
                }
            } else if cancelled() || ContinuousClock.now >= deadline {
                if group { _ = kill(-pid, SIGTERM) } else if process.isRunning { process.terminate() }
                Thread.sleep(forTimeInterval: cancelled() ? 0.2 : terminationGrace)
                if group { _ = kill(-pid, SIGKILL) } else if process.isRunning { _ = kill(pid, SIGKILL) }
                process.waitUntilExit()
                if cancelled() { throw CancellationError() }
                let detail = diagnostics()
                throw GitSync.Failure.unknown("時間切れです。実行結果を確認してから再試行してください"
                    + (detail.isEmpty ? "" : "\n\n" + detail))
            }
            // 両方ともEOFならpollは通知を受けられない。終了通知までの短い間だけ待つ。
            if streams.allSatisfy({ $0.fd < 0 }) {
                Thread.sleep(forTimeInterval: 0.001)
                continue
            }
            let ready = streams.withUnsafeMutableBufferPointer { poll($0.baseAddress, 2, 50) }
            if ready <= 0 { continue }
            for i in streams.indices where streams[i].revents != 0 {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(streams[i].fd, $0.baseAddress!, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { streams[i].fd = -1; continue }
                data[i].append(contentsOf: buffer.prefix(n))
                if data[i].count > 262144 { data[i].removeFirst(data[i].count - 262144) }
            }
        }
        // ループを抜ける条件にプロセスの終了も含む。ここで再びRunLoopを回さない。
        let output = String(decoding: data[0], as: UTF8.self)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let safe = diagnostics()
            if process.terminationReason != .exit { throw GitSync.Failure.unknown(safe) }
            throw GitSync.Failure(safe.isEmpty ? "Gitの終了コード \(process.terminationStatus)" : safe)
        }
        return output
    }
}
