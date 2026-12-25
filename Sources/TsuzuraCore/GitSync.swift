import Foundation
import Darwin

/// 通信前に閲覧用のサンドボックスで作業ツリーと接続先を照合する。
package struct GitSync: Sendable {
    package enum Action: String, Sendable { case fetch, pull, push }

    package struct Failure: Error, Sendable {
        package let message: String
        package var uncertain = false
        package var checkoutStarted = false
        init(_ message: String) { self.message = message }
    }

    // 準備から実行までの間に同じパスで再cloneやworktreeの付け替えがあれば止める。
    struct Location: Sendable, Hashable {
        let common: String
        let gitDir: String
        let ids: [DirectoryID]

        struct DirectoryID: Hashable, Sendable {
            let device: UInt64
            let inode: UInt64

            init?(_ path: String) {
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                      let device = attributes[.systemNumber] as? NSNumber,
                      let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
                self.device = device.uint64Value
                self.inode = inode.uint64Value
            }
        }

        init?(root: URL) {
            guard let key = GitWorktreeIdentity.key(of: root),
                  let tree = DirectoryID(root.path), let git = DirectoryID(key.gitDir),
                  let repo = DirectoryID(key.common) else { return nil }
            common = key.common
            gitDir = key.gitDir
            ids = [repo, git, tree]
        }
    }

    struct Remote: Sendable, Equatable {
        let name: String
        let fetch: String
        let push: String
        var endpoints: [Data] { [name, fetch, push].map { Data($0.utf8) } }

        // get-url で展開した後のURLを固定する。空値で元のリストを消せないGitなら照合で断る。
        func pin(push sending: Bool) -> [String] {
            let key = "remote.\(name)." + (sending ? "pushurl" : "url")
            return ["-c", "\(key)=", "-c", "\(key)=\(sending ? push : fetch)"]
        }
    }

    struct Tracking: Equatable, Sendable {
        let local: String
        let source: String
        let upstream: String
        let expected: String
        let destination: String
        let remote: Remote
    }

    let action: Action
    package let root: URL
    let location: Location
    package struct PushPreview: Sendable, Equatable {
        package let route: String
        package let url: String
        package let range: String
        package let commits: [String]
    }
    package let push: PushPreview?
    let remotes: [Remote]
    let tracking: Tracking?
    let reader: GitViewReader
    let graph: GitCommitGraph
    let autoFetchFolders: [URL]?

    static let changed = Failure("作業ツリー、ブランチまたは接続先が変わりました。グラフを読み直してください")

    package static func prepare(_ action: Action, reader: GitViewReader, graph: GitCommitGraph,
                                autoFetchFolders: [URL]? = nil) async throws -> Self {
        try await reader.read(bytes: reader.limits.graphBytes) { read in
            guard let location = graph.worktrees.first(where: \.current)?.syncLocation,
                  location == Location(root: read.worktreeRoot),
                  reader.root.resolvingSymlinksInPath() == read.worktreeRoot else { throw changed }
            if let folders = autoFetchFolders {
                // Gitが実際に使う管理フォルダも照合する。作業ツリーだけが指定範囲内のworktreeでは通信しない。
                let common = try read.line(["rev-parse", "--path-format=absolute", "--git-common-dir"])
                let gitDir = try read.line(["rev-parse", "--absolute-git-dir"])
                // macOSの一時フォルダはGitとFoundationで /private/var と /var に分かれる。
                guard action == .fetch, graph.allowsAutoFetch(reader: reader, folders: folders),
                      URL(filePath: common).resolvingSymlinksInPath().path.utf8.elementsEqual(location.common.utf8),
                      URL(filePath: gitDir).resolvingSymlinksInPath().path.utf8.elementsEqual(location.gitDir.utf8) else {
                    throw changed
                }
            }
            let selected = graph.refs.first { $0.ref == graph.branch }?.remote
            if action != .fetch && selected == nil { throw Failure("追跡先がありません") }
            let remotes = try read.syncRemotes(for: action, selected: selected)
            guard !FileManager.default.fileExists(atPath: location.common + "/info/grafts") else {
                throw Failure("graftsがあるリポジトリでは実行できません")
            }
            let tracking = action == .fetch ? nil : try read.tracking(graph, remotes: remotes)
            var push: PushPreview?
            if action == .push, let tracking {
                guard GitViewRead.ssh(tracking.remote.push) else { throw Failure("pushの送り先はSSHに限ります") }
                try read.requireAncestor(tracking.expected, of: tracking.source)
                let range = "\(tracking.expected)..\(tracking.source)"
                let data = try read.git(["--no-replace-objects", "log", "--no-show-signature", "--no-notes",
                                         "-z", "--format=%H %s", range, "--"])
                let commits = try GitViewRead.records(data).map { bytes in
                    let text = String(decoding: bytes, as: UTF8.self)
                    guard let space = text.firstIndex(of: " "), GitViewRead.isHash(String(text[..<space])) else {
                        throw GitViewError.invalidOutput
                    }
                    return "\(text.prefix(7))  \(text[text.index(after: space)...])"
                }
                guard !commits.isEmpty else { throw Failure("送るコミットがありません") }
                let from = tracking.local.dropFirst("refs/heads/".count)
                let to = tracking.upstream.dropFirst("refs/remotes/".count)
                push = PushPreview(route: "\(from) → \(to)", url: tracking.remote.push,
                                   range: "\(tracking.expected.prefix(7)) → \(tracking.source.prefix(7))",
                                   commits: commits)
            }
            if action == .pull { try read.checkPull(location) }
            return Self(action: action, root: read.worktreeRoot, location: location, push: push,
                        remotes: remotes, tracking: tracking, reader: reader, graph: graph, autoFetchFolders: autoFetchFolders)
        }
    }
}

extension GitCommitGraph {
    package func allowsAutoFetch(reader: GitViewReader, folders: [URL]) -> Bool {
        guard hasRemote, !folders.isEmpty, let location = worktrees.first(where: \.current)?.syncLocation else { return false }
        return [reader.worktree.root.path, location.gitDir, location.common].allSatisfy { path in
            folders.contains { folder in
                path.utf8.elementsEqual(folder.path.utf8) || path.utf8.starts(with: (folder.path + "/").utf8)
            }
        }
    }

    /// ルートの表記やworktreeが違っても共通の管理フォルダで排他する。
    package var syncRepository: String? {
        guard let id = worktrees.first(where: \.current)?.syncLocation?.ids.first else { return nil }
        return "\(id.device):\(id.inode)"
    }
}

extension GitViewRead {
    func values(_ args: [String], separator: UInt8 = 10) throws -> [String] {
        try Self.records(git(args), separator: separator).map {
            guard let text = String(data: $0, encoding: .utf8), !text.isEmpty,
                  !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw GitViewError.invalidOutput
            }
            return text
        }
    }

    func config(_ key: String) throws -> [String] {
        try values(["config", "--null", "--get-all", key], separator: 0)
    }

    func configKeys() throws -> [String] {
        try values(["config", "--name-only", "--list", "-z"], separator: 0)
    }

    /// 通信を止めて作業ツリーを替えるので、手元に無いファイルがあると途中で止まる。
    static func requireFullClone(_ keys: [String], operation: String) throws {
        guard keys.contains(where: {
            $0 == "extensions.partialclone" || $0.hasPrefix("remote.") && $0.hasSuffix(".promisor")
        }) else { return }
        throw GitSync.Failure("partial cloneではファイルを展開できないことがあるため\(operation)できません")
    }

    static func ssh(_ url: String) -> Bool {
        url.hasPrefix("ssh://") || !url.contains("://") && url.range(of: #"^([a-zA-Z0-9._-]+@)?[a-zA-Z0-9._-]+:[^:].*"#,
                                             options: .regularExpression) != nil
    }

    func syncRemotes(for action: GitSync.Action, selected: String?) throws -> [GitSync.Remote] {
        let names = try values(["remote"]).filter { action == .fetch || $0 == selected }
        guard !names.isEmpty else { throw GitSync.Failure("リモートがありません") }
        var result: [GitSync.Remote] = []
        let keys = try configKeys()
        if action == .pull { try Self.requireFullClone(keys, operation: "pull") }
        if action == .push, keys.contains("core.sshcommand") {
            throw GitSync.Failure("core.sshCommandで指定した鍵を使うため、ターミナルからpushしてください")
        }
        // 追跡refがローカルブランチへの別名なら、fetchだけで手元の先端が動く。
        let aliases = try git(["for-each-ref", "--format=%(refname)%00%(symref)", "refs/remotes", "refs/heads"])
        for line in try Self.records(aliases, separator: 10) {
            let parts = line.split(separator: 0, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw GitViewError.invalidOutput }
            if parts[1].isEmpty { continue }
            let ref = String(decoding: parts[0], as: UTF8.self)
            let target = String(decoding: parts[1], as: UTF8.self)
            if !names.contains(where: { ref.hasPrefix("refs/remotes/\($0)/") }) && !ref.hasPrefix("refs/heads/") { continue }
            guard names.contains(where: { ref == "refs/remotes/\($0)/HEAD" && target.hasPrefix("refs/remotes/\($0)/") }) else {
                throw GitSync.Failure("特殊なシンボリック参照があります")
            }
        }
        for name in names {
            guard name.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil,
                  !keys.contains("remote.\(name).vcs"), !keys.contains("remotes.\(name)"),
                  !keys.contains("remote.\(name).mirror"), !keys.contains("remote.\(name).pushoption") else {
                throw GitSync.Failure("このリモート設定には対応していません")
            }
            let refspec = "refs/heads/*:refs/remotes/\(name)/*"
            let specs = try config("remote.\(name).fetch")
            guard specs == ["+" + refspec] || specs == [refspec] else {
                throw GitSync.Failure("\(name) の取得先が標準の追跡ブランチではありません")
            }
            let fetch = ["remote", "get-url", "--all", "--", name]
            let push = ["remote", "get-url", "--push", "--all", "--", name]
            let source = try line(fetch), target = try line(push)
            for url in [source, target] {
                guard !url.contains("?"), !url.contains("#"), !url.hasPrefix("-"),
                      !url.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
                      Self.ssh(url) || (url.hasPrefix("https://") && !url.contains("@")),
                      !url.contains("://") || URLComponents(string: url)?.password == nil else {
                    throw GitSync.Failure("\(name) のURLを確認してください。認証情報を含まないSSHかHTTPSを使えます")
                }
            }
            let remote = GitSync.Remote(name: name, fetch: source, push: target)
            guard try line(remote.pin(push: false) + fetch).utf8.elementsEqual(source.utf8),
                  try line(remote.pin(push: true) + push).utf8.elementsEqual(target.utf8) else {
                throw GitSync.Failure("このGitでは接続先を固定できません")
            }
            result.append(remote)
        }
        return result
    }

    func tracking(_ graph: GitCommitGraph, remotes: [GitSync.Remote], afterFetch: Bool = false) throws -> GitSync.Tracking {
        guard let branch = graph.branch, branch.hasPrefix("refs/heads/"), !branch.contains("="),
              let local = graph.refs.first(where: { $0.ref.utf8.elementsEqual(branch.utf8) }),
              let upstream = local.upstream, let remote = remotes.first(where: { $0.name == local.remote }),
              let expected = graph.refs.first(where: { $0.ref.utf8.elementsEqual(upstream.utf8) })?.hash,
              graph.head == local.hash else { throw GitSync.Failure("今のブランチの追跡先が見つかりません") }
        let key = "branch.\(branch.dropFirst(11))"
        let merge = try config("\(key).merge")
        guard try !configKeys().contains("\(key).mergeoptions") else {
            throw GitSync.Failure("ブランチ固有のmergeOptionsがあります")
        }
        guard merge.count == 1, let destination = merge.first, destination.hasPrefix("refs/heads/"),
              upstream.utf8.elementsEqual("refs/remotes/\(remote.name)/\(destination.dropFirst(11))".utf8),
              try config("\(key).remote") == [remote.name],
              try line(["symbolic-ref", "--quiet", "--no-recurse", "HEAD"]).utf8.elementsEqual(branch.utf8),
              try line(["rev-parse", "--verify", "HEAD"]) == local.hash else { throw GitSync.changed }
        let tip = try line(["rev-parse", "--verify", upstream])
        guard Self.isHash(tip), afterFetch || tip == expected else { throw GitSync.changed }
        return .init(local: branch, source: local.hash, upstream: upstream, expected: tip,
                     destination: destination, remote: remote)
    }

    func checkIdle(_ location: GitSync.Location, operation: String) throws {
        for marker in ["MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply",
                       "rebase-merge", "sequencer", "BISECT_START", "index.lock"] {
            if FileManager.default.fileExists(atPath: location.gitDir + "/" + marker) {
                throw GitSync.Failure("Gitの操作中は\(operation)を実行できません")
            }
        }
    }

    func checkPull(_ location: GitSync.Location) throws {
        try checkIdle(location, operation: "pull")
        guard try git(["status", "--porcelain=v1", "-z", "--untracked-files=normal",
                       "--ignore-submodules=dirty"]).isEmpty else { throw GitSync.Failure("未コミット変更があります") }
    }

    func requireAncestor(_ base: String, of tip: String) throws {
        guard try line(["--no-replace-objects", "merge-base", base, tip]) == base else {
            throw GitSync.Failure("履歴が分岐しています。早送りできません")
        }
    }
}
