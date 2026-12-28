import Darwin
import Foundation

/// 選んだコミットは固定し、この作業ツリーがチェックアウトしているブランチを動かす。
package struct GitReset: Sendable {
    package enum Mode: String, CaseIterable, Sendable { case mixed, soft, hard }
    package struct Changed: Error { package let plan: GitReset }
    package let root: URL
    package let branch: String
    package let head: String
    package let target: GitCommitGraph.Commit
    package let outgoing: Int
    package let incoming: Int
    package let preview: [String]
    package var paths: [String] { changes.paths }
    package var unsafeMixed: [String] { changes.unsafeMixed }
    package var hasAdditions: Bool { changes.hasAdditions }
    package var submodules: Int { changes.submodules }
    package var movement: String { "\(branch)　\(head.prefix(7)) → \(target.hash.prefix(7))" }
    package var counts: String {
        "履歴から外れるコミット \(outgoing)件" + (incoming > 0 ? "　入るコミット \(incoming)件" : "")
    }

    private let changes: Changes
    private let location: GitSync.Location
    private let reader: GitViewReader
    private let graph: GitCommitGraph

    package static func prepare(_ hash: String, reader: GitViewReader, graph: GitCommitGraph) async throws -> Self {
        guard let target = graph.commits.first(where: { $0.hash == hash }), GitViewRead.isHash(hash),
              let branch = graph.branch, branch.hasPrefix("refs/heads/"), let head = graph.head else {
            throw GitSync.Failure("今のブランチの先端を確認できません")
        }
        guard head != hash else { throw GitSync.Failure("今の先端です。移動先のコミットを選んでください") }
        return try await reader.read(bytes: reader.limits.graphBytes) { read in
            guard let location = graph.worktrees.first(where: \.current)?.syncLocation,
                  location == GitSync.Location(root: read.worktreeRoot) else {
                throw GitSync.Failure("作業ツリーが変わりました。グラフを読み直してください")
            }
            try read.checkIdle(location, operation: "リセット")
            try GitViewRead.requireFullClone(read.configKeys(), operation: "リセット")
            guard try read.line(["rev-parse", "--is-shallow-repository"]) == "false",
                  !FileManager.default.fileExists(atPath: location.common + "/info/grafts") else {
                throw GitSync.Failure("履歴が完全でないためリセットできません")
            }
            let data = try read.git(["--no-replace-objects", "rev-list", "--left-right", "--count", "\(head)...\(hash)", "--"])
            let counts = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
            guard counts.count == 2, let outgoing = Int(counts[0]), let incoming = Int(counts[1]) else {
                throw GitViewError.invalidOutput
            }
            let log = try read.git(["--no-replace-objects", "log", "-5", "--no-show-signature", "--no-notes",
                                    "--no-decorate", "--color=never", "-z", "--format=%h %s", "\(hash)..\(head)", "--"])
            let preview = try GitViewRead.records(log).map { String(decoding: $0, as: UTF8.self) }
            let changes = try Changes(read)
            guard try read.headBranch()?.utf8.elementsEqual(branch.utf8) == true, try read.headHash(on: branch) == head else {
                throw GitSync.Failure("ブランチか先端が変わりました。グラフを読み直してください")
            }
            return Self(root: read.worktreeRoot, branch: String(branch.dropFirst("refs/heads/".count)), head: head,
                        target: target, outgoing: outgoing, incoming: incoming, preview: preview,
                        changes: changes, location: location, reader: reader, graph: graph)
        }
    }

    private struct Changes: Equatable, Sendable {
        let status: Data
        var paths: [String] = []
        var unsafeMixed: [String] = []
        var hasAdditions = false
        var submodules = 0
        var missing: [Data] = []
        var stamps: [Data: GitStaging.Stamp] = [:]
        var unverified = false

        init(_ read: GitViewRead) throws {
            // リネームの両端を別々に数え、ステージ後に削除された新規ファイルも拾う。
            status = try read.git(["status", "--porcelain=v2", "-z", "--no-renames",
                                   "--untracked-files=no", "--ignore-submodules=dirty"])
            for record in try GitViewRead.records(status) {
                let fields = record.split(separator: 32, maxSplits: 8, omittingEmptySubsequences: false)
                guard fields.count == 9, fields[0].elementsEqual("1".utf8), fields[1].count == 2 else {
                    throw GitSync.Failure("競合を解決してからリセットしてください")
                }
                let raw = Data(fields[8])
                let path = try GitViewRead.path(raw)
                guard raw.elementsEqual(path.utf8) else { throw GitViewError.invalidOutput }
                let xy = String(decoding: fields[1], as: UTF8.self)
                if !xy.contains(".") { unsafeMixed.append(path) }
                if fields[5].elementsEqual("160000".utf8) {
                    submodules += 1
                    if xy.first == "." { continue }
                }
                paths.append(path)
                if xy.contains("A") { hasAdditions = true }
                if fields[5].elementsEqual("000000".utf8) {
                    missing.append(raw)
                } else if let stamp = GitStaging.Stamp(root: read.worktreeRoot, path: path,
                                                       submodule: fields[5].elementsEqual("160000".utf8)) {
                    stamps[raw] = stamp
                } else {
                    unverified = true
                }
            }
        }
    }

    package func execute(_ mode: Mode) async throws -> String {
        let current = try await Self.prepare(target.hash, reader: reader, graph: graph)
        guard location == current.location else { throw GitSync.Failure("作業ツリーが変わりました") }
        guard changes == current.changes, outgoing == current.outgoing, incoming == current.incoming else {
            throw Changed(plan: current)
        }
        if mode == .mixed, !unsafeMixed.isEmpty {
            throw GitSync.Failure("ステージと作業ツリーで内容が異なるファイルがあります")
        }
        return try await FileIO.run { Result { try run(mode) } }.get()
    }

    private func run(_ mode: Mode) throws -> String {
        let transport = GitTransport(timeout: .seconds(300))
        let deadline = ContinuousClock.now + transport.timeout
        try transport.requireWorktree(location, operation: "リセット", reader: reader, deadline: deadline)
        let read = GitViewRead(reader, deadline: deadline, bytes: reader.limits.graphBytes, cancelled: { false })
        if mode == .hard { try protectUntracked(read) }
        try read.checkIdle(location, operation: "リセット")
        let ref = "refs/heads/" + branch
        guard try read.headBranch()?.utf8.elementsEqual(ref.utf8) == true, try read.headHash(on: ref) == head,
              try Changes(read) == changes else { throw GitSync.Failure("確認中に変更がありました。もう一度選んでください") }
        do {
            _ = try transport.run(["reset", "--" + mode.rawValue, "--no-recurse-submodules", target.hash, "--"],
                                  pushing: false, reader: reader, deadline: deadline)
        } catch let failure as GitSync.Failure {
            throw GitSync.Failure.unknown(failure.message + "\n\n作業ツリーとブランチを確認してください")
        }
        guard (try? read.headBranch()) == ref, (try? read.headHash(on: ref)) == target.hash else {
            throw GitSync.Failure.unknown("リセット後のブランチを確認できません")
        }
        return "\(branch) を \(target.hash.prefix(7)) へリセットしました　元の先端 \(head.prefix(7))"
    }

    /// reset --hard は無視対象まで消せる。インデックスにない復元先と、削除された追跡ファイルの
    /// 位置を親から調べる。親がリンクならたどらず、ディレクトリとの置き換えも許さない。
    private func protectUntracked(_ read: GitViewRead) throws {
        let entries = try GitViewRead.records(read.git(["ls-files", "-v", "-z"]))
        guard !changes.unverified, entries.allSatisfy({ $0.starts(with: "H ".utf8) }) else {
            throw GitSync.Failure("変更を確認できないファイルがあるため hard でリセットできません")
        }
        // gitlink から通常ファイルへ替わると、再帰を止めていてもフォルダごと消え得る。
        let diff = ["diff", "--cached", "--no-renames", "--name-only", "-z", "--ignore-submodules=none"]
        let replaced = try GitViewRead.records(read.git(diff + ["--diff-filter=T", target.hash, "--"]))
        let restored = try GitViewRead.records(read.git(diff + ["--diff-filter=D", target.hash, "--"]))
        let tracked = Set(entries.map { Data($0.dropFirst(2)) })
        lazy var aliases = Dictionary(grouping: tracked) { String(decoding: $0, as: UTF8.self).lowercased() }
        for raw in Set(restored + replaced + changes.missing) {
            let path = try GitViewRead.path(raw)
            guard raw.elementsEqual(path.utf8) else { throw GitViewError.invalidOutput }
            var current = root.path
            let components = path.split(separator: "/")
            for (index, component) in components.enumerated() {
                current += "/" + component
                var info = stat()
                if lstat(current, &info) != 0 {
                    if errno == ENOENT { break }
                    throw GitSync.Failure("ファイルを確認できません　\(path)")
                }
                let last = index + 1 == components.count
                let relative = components.prefix(index + 1).joined(separator: "/")
                let indexed = tracked.contains(Data(relative.utf8))
                if info.st_mode & S_IFMT == S_IFDIR {
                    if !last {
                        guard !indexed, !FileManager.default.fileExists(atPath: current + "/.git") else {
                            throw GitSync.Failure("別の作業ツリーの中身を保護するため hard を中止しました　\(relative)")
                        }
                        continue
                    }
                    throw GitSync.Failure("フォルダの中身を保護するため hard を中止しました　\(path)")
                }
                if indexed {
                    if last { break }
                    throw GitSync.Failure("ファイルとフォルダが入れ替わるため hard を中止しました　\(path)")
                }
                // 大文字小文字を区別しないボリュームで改名前のパスに今の追跡ファイルが見える。
                // 同じinodeだけで判定すると、未追跡のハードリンクも通してしまう。
                if last, trackedAlias(info, candidates: aliases[path.lowercased()] ?? []) { break }
                throw GitSync.Failure("未追跡ファイルを保護するため hard を中止しました　\(path)")
            }
        }
    }

    private func trackedAlias(_ info: stat, candidates: [Data]) -> Bool {
        guard info.st_nlink == 1 else { return false }
        for raw in candidates {
            let candidate = String(decoding: raw, as: UTF8.self)
            guard raw.elementsEqual(candidate.utf8),
                  let other = GitStaging.Stamp(root: root, path: candidate, submodule: false) else { continue }
            if info.st_dev == other.device, info.st_ino == other.inode { return true }
        }
        return false
    }
}
