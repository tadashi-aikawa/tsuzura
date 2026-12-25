import Foundation

/// このGitビューの作業ツリーで、選んだブランチへ切り替える。
/// 未コミットの変更の扱いはGitに任せ、退避・破棄・強制はしない。
package struct GitSwitch: Sendable {
    package let root: URL
    /// 今のブランチの `refs/heads/main` のような完全な名前。detached HEADなら nil。
    let branch: String?
    let head: String?
    /// 切り替えた後のローカルブランチの名前。
    package let destination: String
    /// リモートにだけあるブランチのとき、追跡先の `origin/main` のような名前。
    package let tracking: String?
    let target: String
    let targetHash: String
    /// 未コミットの変更の件数。グラフの件数と同じ数え方。
    package let dirtyCount: Int
    /// detached HEADのコミットを、どのブランチとタグも含まないか。
    package let leavesCommitBehind: Bool
    let status: Data
    let location: GitSync.Location
    let reader: GitViewReader
    let graph: GitCommitGraph

    package static let operation = "ブランチの切り替え"

    /// 今のブランチの名前。detached HEADなら短いhash。
    package var source: String {
        if let branch { return String(branch.dropFirst("refs/heads/".count)) }
        return head.map { "detached HEAD \($0.prefix(7))" } ?? "detached HEAD"
    }

    /// `ref` は `refs/heads/…` か `refs/remotes/…`。グラフの読み込み後に動いていても、今の先端で調べ直す。
    package static func prepare(_ ref: String, reader: GitViewReader, graph: GitCommitGraph) async throws -> Self {
        try await reader.read(bytes: reader.limits.graphBytes) { read in
            guard let location = graph.worktrees.first(where: \.current)?.syncLocation,
                  location == GitSync.Location(root: read.worktreeRoot) else {
                throw GitSync.Failure("作業ツリーが変わりました。グラフを読み直してください")
            }
            try read.checkIdle(location, operation: operation)
            let refs = try read.switchRefs()
            guard let target = refs.first(where: { $0.name.utf8.elementsEqual(ref.utf8) }) else {
                throw GitSync.Failure("ブランチが見つかりません。グラフを読み直してください")
            }
            guard !target.symbolic else { throw GitSync.Failure("ほかのブランチの別名へは切り替えられません") }
            let branch = try read.headBranch()
            let head = try read.headHash(on: branch)

            let destination: String, tracking: String?
            if ref.hasPrefix("refs/heads/") {
                destination = String(ref.dropFirst("refs/heads/".count))
                tracking = nil
            } else {
                destination = try read.newBranch(tracking: ref, refs: refs)
                tracking = String(ref.dropFirst("refs/remotes/".count))
            }
            guard branch?.utf8.elementsEqual("refs/heads/\(destination)".utf8) != true else {
                throw GitSync.Failure("今のブランチです")
            }
            // `-` で始まる名前などを、Gitのオプションとして渡さない。使えない名前は終了コード128になる。
            let accepted: String?
            do { accepted = try read.line(["check-ref-format", "--branch", destination]) } catch GitViewError.failed { accepted = nil }
            guard accepted == destination else { throw GitSync.Failure("このブランチ名では切り替えられません") }
            try GitViewRead.requireFullClone(read.configKeys(), operation: "切り替え")
            var behind = false
            if branch == nil, let head {
                behind = try read.git(["for-each-ref", "--count=1", "--contains=\(head)",
                                       "refs/heads", "refs/remotes", "refs/tags"]).isEmpty
            }
            return Self(root: read.worktreeRoot, branch: branch, head: head, destination: destination,
                        tracking: tracking, target: ref, targetHash: target.hash, dirtyCount: try read.dirtyCount(),
                        leavesCommitBehind: behind, status: try read.switchStatus(), location: location,
                        reader: reader, graph: graph)
        }
    }

    /// 確認のパネルに出した内容が、切り替える直前に替わっていた。`plan` でもう一度確認する。
    package struct Changed: Error {
        package let plan: GitSwitch
    }

    /// 実行後にTaskを取り消しても結果を捨てない。途中で打ち切ると作業ツリーが途中まで替わるので、期限を長く取る。
    package func execute() async throws -> String {
        try await execute(using: GitTransport(timeout: .seconds(300)))
    }

    func execute(using transport: GitTransport) async throws -> String {
        let current = try await Self.prepare(target, reader: reader, graph: graph)
        guard current.location == location, current.branch == branch, current.head == head,
              current.targetHash == targetHash, current.destination == destination else {
            throw GitSync.Failure("ブランチが変わりました。もう一度選んでください")
        }
        guard current.dirtyCount == dirtyCount, current.leavesCommitBehind == leavesCommitBehind else {
            throw Changed(plan: current)
        }
        return try await FileIO.run { Result { try current.run(transport) } }.get()
    }

    private func run(_ transport: GitTransport) throws -> String {
        // 同名のタグやファイルがあってもブランチだけを指すよう、推測を止める。無視しているファイルも上書きしない。
        var args = ["switch", "--no-guess", "--no-overwrite-ignore"]
        if tracking != nil {
            args += ["--track=direct", "-c", destination, target]
        } else {
            args.append(destination)
        }
        let moved = "refs/heads/\(destination)"
        let deadline = ContinuousClock.now + transport.timeout
        try transport.requireWorktree(location, operation: Self.operation, reader: reader, deadline: deadline)
        do {
            _ = try transport.run(args, pushing: false, reader: reader, deadline: deadline)
        } catch let failure as GitSync.Failure {
            throw afterFailure(failure, moved: moved)
        }
        guard (try? detail().headBranch()) == moved else {
            throw Self.started(.unknown("切り替え後のブランチを確認できません"))
        }
        return "\(destination) へ切り替えました"
    }

    private func detail() -> GitViewRead {
        GitViewRead(reader, deadline: .now + reader.limits.timeout, bytes: reader.limits.graphBytes, cancelled: { false })
    }

    /// Gitの知らせだけでは、作業ツリーを替える前に断ったのかが分からない。実行前のHEADと変更に照らす。
    private func afterFailure(_ failure: GitSync.Failure, moved: String) -> GitSync.Failure {
        let read = detail()
        // detached HEADのブランチと、最初のコミットの前のhashは nil になる。読み取りの失敗とは分ける。
        let now: String?, hash: String?, changes: Data
        do {
            now = try read.headBranch()
            hash = try read.headHash(on: now)
            changes = try read.switchStatus()
        } catch {
            return Self.started(.unknown(failure.message))
        }
        if !failure.uncertain {
            if now == branch, hash == head, changes == status { return failure }
            // post-checkoutフックの終了コードは、切り替えが済んだ後の git switch の終了コードになる。
            if now == moved {
                return Self.started(.unknown("\(destination) へ切り替わりましたが、Gitが失敗を返しました\n\n\(failure.message)"))
            }
        }
        return Self.started(.unknown("\(failure.message)\n\n作業ツリーとブランチを確認してください"))
    }

    private static func started(_ failure: GitSync.Failure) -> GitSync.Failure {
        var failure = failure
        failure.checkoutStarted = true
        return failure
    }
}

extension GitViewRead {
    fileprivate struct SwitchRef {
        let name: String
        let hash: String
        let upstream: String
        let symbolic: Bool
    }

    /// 終了コード1だけを「無い」として扱う。ほかの失敗は調べられなかったものとして投げる。
    private func absentAsNil<T>(_ body: () throws -> T) throws -> T? {
        do { return try body() } catch GitViewError.failed where failedStatus == 1 { return nil }
    }

    func optionalLine(_ args: [String]) throws -> String? { try absentAsNil { try line(args) } }

    /// 今のブランチの完全な名前。detached HEADなら nil。
    func headBranch() throws -> String? { try optionalLine(["symbolic-ref", "--quiet", "--no-recurse", "HEAD"]) }

    /// 今のコミット。最初のコミットの前だけ nil。
    func headHash(on branch: String?) throws -> String? {
        if let hash = try optionalLine(["rev-parse", "--verify", "--quiet", "HEAD"]) { return hash }
        // rev-parse は壊れた参照でも終了コード1になる。最初のコミットの前なら、statusがブランチ名を答える。
        let name = Data("# branch.head \(branch?.dropFirst("refs/heads/".count) ?? "")".utf8)
        let status = try git(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=no", "--ignore-submodules=all"])
        guard branch != nil, try Self.records(status).contains(name) else {
            throw GitSync.Failure("今のブランチの参照を読み取れません")
        }
        return nil
    }

    fileprivate func switchStatus() throws -> Data {
        try git(["status", "--porcelain=v2", "-z", "--no-renames", "--untracked-files=normal", "--ignore-submodules=dirty"])
    }

    fileprivate func switchRefs() throws -> [SwitchRef] {
        let data = try git(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(upstream)%00%(symref)",
                            "refs/heads", "refs/remotes"])
        return try Self.records(data, separator: 10).map { record in
            let fields = record.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 4, Self.isHash(fields[1]) else { throw GitViewError.invalidOutput }
            return SwitchRef(name: fields[0], hash: fields[1], upstream: fields[2], symbolic: !fields[3].isEmpty)
        }
    }

    /// リモートにだけあるブランチを追跡する、新しいローカルブランチの名前。
    /// `git switch -c` は作業ツリーを替えた後にブランチを作る。そこで断られると、途中の状態が残るので先に調べる。
    fileprivate func newBranch(tracking ref: String, refs: [SwitchRef]) throws -> String {
        if let local = refs.first(where: { $0.name.hasPrefix("refs/heads/") && $0.upstream.utf8.elementsEqual(ref.utf8) }) {
            throw GitSync.Failure("\(local.name.dropFirst("refs/heads/".count)) が追跡しています。ローカルのブランチを選んでください")
        }
        let remotes = try values(["remote"])
        guard let remote = remotes.filter({ ref.hasPrefix("refs/remotes/\($0)/") }).max(by: { $0.utf8.count < $1.utf8.count }) else {
            throw GitSync.Failure("リモートの設定が見つからないため、追跡するブランチを作れません")
        }
        let name = String(ref.dropFirst("refs/remotes/\(remote)/".count))
        for other in remotes {
            let specs = try absentAsNil { try config("remote.\(other).fetch") } ?? []
            if other == remote {
                let accepted = ["refs/heads/*:refs/remotes/\(remote)/*", "refs/heads/\(name):\(ref)"]
                guard specs.contains(where: { accepted.contains($0.hasPrefix("+") ? String($0.dropFirst()) : $0) }),
                      !specs.contains(where: { $0.hasPrefix("^") }) else {
                    throw GitSync.Failure("\(remote) の取得先が標準の追跡ブランチではありません")
                }
            } else if specs.contains(where: { spec in
                // 2つのリモートが同じ追跡ブランチへ書く設定では、Gitが追跡先を決められない。
                guard let into = spec.split(separator: ":").dropFirst().first else { return false }
                return ref.hasPrefix(String(into.prefix { $0 != "*" }))
            }) {
                throw GitSync.Failure("\(remote) と \(other) の取得先が重なっているため、追跡先を決められません")
            }
        }
        // 大文字と小文字だけが違う名前と、foo と foo/bar の組は、macOSのファイルとして同時に置けない。
        let wanted = name.lowercased()
        for local in refs where local.name.hasPrefix("refs/heads/") {
            let existing = local.name.dropFirst("refs/heads/".count)
            let key = existing.lowercased()
            if key == wanted || key.hasPrefix(wanted + "/") || wanted.hasPrefix(key + "/") {
                throw GitSync.Failure("ローカルのブランチ \(existing) と名前が重なるため、\(name) を作れません")
            }
        }
        return name
    }
}
