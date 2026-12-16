import Foundation

package struct GitCommitGraph: Sendable, Encodable, Equatable {
    package struct Commit: Sendable, Encodable, Equatable {
        package let hash: String
        package let parents: [String]
        package let at: String
        package let author: String
        package let subject: String
    }

    package struct Ref: Sendable, Encodable, Equatable {
        package let ref: String
        package let hash: String
        package var upstream: String?
        package var remote: String?
        package var ahead: Int?
        package var behind: Int?
        /// ローカルブランチの先端が既定ブランチから辿れるか。既定ブランチが無いか、調べられなければ nil。
        /// ブランチとタグの一覧が「取り込み済み」に畳む(parliamentの `mergedIntoDefault`)。
        package var merged: Bool?

        var local: Bool { ref.hasPrefix("refs/heads/") }
    }

    package let head: String?
    package let branch: String?
    package let defaultBranch: String?
    package let commits: [Commit]
    package let hasMore: Bool
    package let refs: [Ref]
    package let remoteRefsTruncated: Bool
    // 同じコミットを複数のブランチが含んでも、長いブランチ名を行ごとにWebKitへ送らない。
    package struct UnpushedMark: Sendable, Encodable, Equatable {
        package enum Kind: String, Sendable, Encodable { case tracked, noUpstream, detached }
        package let name: String
        package let kind: Kind
        package let commitIndices: [Int]
    }
    package let unpushed: [UnpushedMark]
    package let tags: [Ref]
    package let tagsTruncated: Bool
    package let tagsUnavailable: Bool
    // nil は状態の取得失敗。クリーンと断定せず、未コミット変更を選べるようにする。
    package let dirtyCount: Int?

    package var rows: [GitViewSelection] {
        (dirtyCount == 0 ? [] : [.uncommitted]) + commits.map { .commit($0.hash) }
    }

    package var initialSelection: GitViewSelection? {
        if let dirtyCount, dirtyCount > 0 { return .uncommitted }
        return head.map(GitViewSelection.commit) ?? rows.first
    }

    /// 取得した範囲の中で `starts` からたどれるコミット(`starts` 自身を含む)。
    /// --date-order は子が親より先。表示範囲内の祖先だけを順にたどれば別の枝の行が混ざらない。
    /// 範囲の外の子から範囲の中の親へ戻る道は無い。parliamentの `visibleAncestors` と同じ。
    static func visibleAncestors(_ commits: [Commit], from starts: Set<String>) -> Set<String> {
        var pending = starts
        var visible = Set<String>()
        for commit in commits where pending.contains(commit.hash) {
            visible.insert(commit.hash)
            pending.formUnion(commit.parents)
        }
        return visible
    }
}

/// グラフで選んだ2つのコミットの間の差分。比べ方はparliamentの `commitGraphRange` と同じ。
///
/// - 表示順で上のコミットを終点 `to` にする
/// - 下のコミットが上の祖先なら、その変更も含めるため第1親を比較元 `from` にする。下がルートなら空のツリー(`nil`)
/// - 下のコミットが祖先でなければ、下のコミット自身を `from` にし、`from` と `to` の共通の祖先から `to` までを比べる
/// - 祖先かは取得したグラフの中でたどって決める。グラフの外へは問い合わせない
package struct GitCommitRange: Equatable, Sendable {
    /// 最初に選んだ行。範囲を動かす間は固定する
    package let anchor: String
    /// 動かす端。グラフで今いる行
    package let edge: String
    /// 表示順で上のコミット。差分の新しい側
    package let to: String
    /// 表示順で下のコミット
    package let start: String
    /// 比較元。nil は空のツリー
    package let from: String?

    /// 下のコミットの変更も差分に含むか。含まないときは下のコミットが比較元になる
    package var inclusive: Bool { from != start }

    /// 2つの行が同じか、グラフに無いときは nil。
    package init?(anchor: String, edge: String, commits: [GitCommitGraph.Commit]) {
        guard anchor != edge, let a = commits.firstIndex(where: { $0.hash == anchor }),
              let b = commits.firstIndex(where: { $0.hash == edge }) else { return nil }
        let older = commits[max(a, b)]
        self.anchor = anchor
        self.edge = edge
        to = commits[min(a, b)].hash
        start = older.hash
        let ancestor = GitCommitGraph.visibleAncestors(commits, from: [to]).contains(older.hash)
        from = ancestor ? older.parents.first : older.hash
    }

    /// 差分に含まれる行。`to` からたどれて `from` からたどれないコミット。
    /// マージの第2親の側に下の端を置くと、選んだ区間の外の行も含まれることがある。
    package func rows(in commits: [GitCommitGraph.Commit]) -> Set<String> {
        var included = GitCommitGraph.visibleAncestors(commits, from: [to])
        if let from { included.subtract(GitCommitGraph.visibleAncestors(commits, from: [from])) }
        return included
    }
}

extension GitViewReader {
    package func graph(limit: Int? = nil) async throws -> GitCommitGraph {
        let count = min(max(1, limit ?? 300), 2_000)
        return try await read(bytes: limits.graphBytes) { read in
            let (selected, truncated) = try read.branches(limit: limits.refs)
            var refs = selected
            var tips: [String: String] = [:]
            for ref in refs { tips[ref.ref] = ref.hash }
            let branch: String?
            let head: String?
            do {
                let name = try read.line(["symbolic-ref", "--quiet", "HEAD"])
                branch = name
                // ブランチが動いても、ラベルとログは for-each-ref 時点の先端にそろえる。
                head = tips[name]
            } catch GitViewError.failed {
                branch = nil
                head = try read.line(["rev-parse", "--verify", "HEAD^{commit}"])
            }
            var hashes = Set<String>()
            var starts = refs.map(\.hash)
            if let head { starts.append(head) }
            starts = starts.filter { hashes.insert($0).inserted }
            var commits = try read.history(starts: starts, count: count + 1)
            var hasMore = commits.count > count
            if hasMore { commits.removeLast() }
            // ほかのブランチだけで初回分が埋まることがある。起点を変えずに HEAD まで広げる。
            if limit == nil, hasMore, let head, !commits.contains(where: { $0.hash == head }) {
                commits = try read.history(starts: starts, count: 2_001)
                hasMore = commits.count > 2_000
                if hasMore { commits.removeLast() }
            }
            let unpushed = try read.unpushed(commits: commits, refs: &refs, tips: tips,
                                             detached: branch == nil ? head : nil, rootName: root.lastPathComponent,
                                             truncated: truncated)
            let dirty = try? read.detail().dirtyCount()
            let tags = try? read.detail().tags(limit: limits.refs)
            let primary = ["refs/heads/main", "refs/heads/master"].first { tips[$0] != nil }
            if let primary, let base = tips[primary] {
                try read.markMerged(&refs, into: base, commits: commits)
            }
            return GitCommitGraph(head: head, branch: branch, defaultBranch: primary, commits: commits,
                                  hasMore: hasMore, refs: refs, remoteRefsTruncated: truncated, unpushed: unpushed,
                                  tags: tags?.refs ?? [], tagsTruncated: tags?.truncated ?? false,
                                  tagsUnavailable: tags == nil, dirtyCount: dirty)
        }
    }
}

private extension GitViewRead {
    typealias Ref = GitCommitGraph.Ref
    typealias Commit = GitCommitGraph.Commit

    func branches(limit: Int) throws -> ([Ref], Bool) {
        let data = try git(["for-each-ref", "--sort=refname", "--sort=-committerdate",
                            "--format=%(refname)%00%(objectname)%00%(upstream)%00%(symref)%00%(upstream:remotename)",
                            "refs/heads", "refs/remotes"])
        var refs: [Ref] = []
        var aliases = Set<String>()
        for record in try Self.records(data, separator: 10) {
            let fields = record.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 5, Self.isHash(fields[1]) else { throw GitViewError.invalidOutput }
            let name = fields[0]
            if !fields[3].isEmpty, name.hasSuffix("/HEAD"), name.split(separator: "/").count == 4 {
                aliases.insert(name)
            }
            refs.append(Ref(ref: name, hash: fields[1], upstream: fields[2].isEmpty ? nil : fields[2],
                            remote: fields[4].isEmpty ? nil : fields[4]))
        }
        let locals = refs.filter(\.local)
        guard locals.count <= limit else { throw GitViewError.outputLimit }
        let upstreams = Set(locals.compactMap(\.upstream))
        var remote = 0
        // 上限で追跡先を落とすと、未pushの印を正しく付けられない。
        let selected = refs.filter {
            if $0.local || upstreams.contains($0.ref) || aliases.contains($0.ref) { return true }
            remote += 1
            return remote <= limit
        }
        return (selected, remote > limit)
    }

    /// ローカルブランチの先端が `base` から辿れるかを `merged` に書く。どちらも最初の for-each-ref の時点のhashで比べる。
    /// - 先端が取得した範囲にあれば、範囲の中で辿る(parliamentの `git-graph.ts` と同じ)。範囲の外へは道が無い
    /// - 範囲の外の先端だけGitに聞く。Gitの答えは今の先端についてなので、先端が動いたブランチは nil にして畳まない
    /// - Gitが断ったら範囲の外の先端は nil のまま
    func markMerged(_ refs: inout [Ref], into base: String, commits: [Commit]) throws {
        guard Self.isHash(base) else { throw GitViewError.invalidOutput }
        let loaded = Set(commits.map(\.hash))
        let reachable = GitCommitGraph.visibleAncestors(commits, from: [base])
        var outside = false
        for i in refs.indices where refs[i].local {
            if loaded.contains(refs[i].hash) {
                refs[i].merged = reachable.contains(refs[i].hash)
            } else {
                outside = true
            }
        }
        // --date-order は子が親より先なので、`base` が範囲の外なら範囲の中の先端は `base` の祖先になりえない。
        guard outside else { return }
        let data: Data
        do { data = try git(["for-each-ref", "--merged=\(base)", "--format=%(refname)%00%(objectname)", "refs/heads"]) }
        catch GitViewError.failed { return }
        var merged: [String: String] = [:]
        for record in try Self.records(data, separator: 10) {
            let fields = record.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 2, Self.isHash(fields[1]) else { throw GitViewError.invalidOutput }
            merged[fields[0]] = fields[1]
        }
        for i in refs.indices where refs[i].local && !loaded.contains(refs[i].hash) {
            // 載っていなければ今の先端は辿れない。先端が動いていても、畳まない側に倒れるだけ。
            guard let hash = merged[refs[i].ref] else { refs[i].merged = false; continue }
            refs[i].merged = hash == refs[i].hash ? true : nil
        }
    }

    func history(starts: [String], count: Int) throws -> [Commit] {
        guard !starts.isEmpty else { return [] }
        guard starts.allSatisfy(Self.isHash) else { throw GitViewError.invalidOutput }
        let data = try git(["log", "--date-order", "--no-show-signature", "--no-notes", "--no-decorate",
                            "--color=never", "-z", "--format=%H%x00%P%x00%aI%x00%an%x00%s", "-n\(count)", "--stdin", "--"],
                           input: Data((starts.joined(separator: "\n") + "\n").utf8))
        let fields = try Self.records(data)
        guard fields.count.isMultiple(of: 5) else { throw GitViewError.invalidOutput }
        return try stride(from: 0, to: fields.count, by: 5).map { i in
            let parts = fields[i..<(i + 5)].map { String(decoding: $0, as: UTF8.self) }
            let parents = parts[1].split(separator: " ").map(String.init)
            guard Self.isHash(parts[0]), parents.allSatisfy(Self.isHash) else { throw GitViewError.invalidOutput }
            return Commit(hash: parts[0], parents: parents, at: parts[2], author: parts[3], subject: parts[4])
        }
    }

    func trackingCounts(_ refs: [Ref], tips: [String: String]) throws -> [String: (Int, Int)] {
        var targets: [String: Set<String>] = [:]
        for ref in refs where ref.local {
            if let upstream = ref.upstream, let base = tips[upstream], ref.hash != base {
                targets[base, default: []].insert(ref.hash)
            }
        }
        // 追跡先ごとにプロセスを起こすとブランチの多いリポジトリで取得期限を使い切る。
        // 先端が移った組と ahead-behind 未対応の Git だけ、固定した hash で個別に比較する。
        let bases = Array(targets.keys)
        var counts: [String: (Int, Int)] = [:]
        for start in stride(from: 0, to: bases.count, by: 16) {
            let batch = bases[start...].prefix(16)
            let format = (["%(objectname)"] + batch.map { "%(ahead-behind:\($0))" }).joined(separator: " ")
            let data: Data
            do { data = try git(["for-each-ref", "--format=\(format)", "refs/heads"]) }
            catch GitViewError.failed { break }
            for record in try Self.records(data, separator: 10) {
                let fields = String(decoding: record, as: UTF8.self).split(separator: " ")
                guard fields.count == batch.count * 2 + 1 else { throw GitViewError.invalidOutput }
                let hash = String(fields[0])
                for (i, base) in batch.enumerated() where targets[base]?.contains(hash) == true {
                    guard let ahead = Int(fields[i * 2 + 1]), let behind = Int(fields[i * 2 + 2]) else {
                        throw GitViewError.invalidOutput
                    }
                    counts["\(hash)...\(base)"] = (ahead, behind)
                }
            }
        }
        return counts
    }

    func unpushed(commits: [Commit], refs: inout [Ref], tips: [String: String],
                  detached: String?, rootName: String, truncated: Bool) throws -> [GitCommitGraph.UnpushedMark] {
        func reachable(_ starts: Set<String>) -> Set<String> {
            GitCommitGraph.visibleAncestors(commits, from: starts)
        }

        var result: [GitCommitGraph.UnpushedMark] = []
        func mark(_ name: String, _ kind: GitCommitGraph.UnpushedMark.Kind, _ hashes: Set<String>) {
            guard !hashes.isEmpty else { return }
            let indices = commits.indices.filter { hashes.contains(commits[$0].hash) }
            result.append(.init(name: name, kind: kind, commitIndices: indices))
        }
        // 追跡先なしと detached HEAD は全リモートの履歴を確認できたときだけ推定する。
        let remote = Set(refs.filter { !$0.local && !$0.ref.hasSuffix("/HEAD") }.map(\.hash))
        let canInfer = !truncated && !remote.isEmpty
        let published = reachable(remote)
        var counts = try trackingCounts(refs, tips: tips)
        for i in refs.indices where refs[i].local {
            try check()
            let hash = refs[i].hash
            let name = String(refs[i].ref.dropFirst("refs/heads/".count))
            guard let upstream = refs[i].upstream else {
                if canInfer { mark(name, .noUpstream, reachable([hash]).subtracting(published)) }
                continue
            }
            guard let base = tips[upstream] else { continue }
            let range = "\(hash)...\(base)"
            if hash == base { counts[range] = (0, 0) }
            if counts[range] == nil {
                let line = try self.line(["rev-list", "--left-right", "--count", range, "--"])
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count == 2, let ahead = Int(parts[0]), let behind = Int(parts[1]) else {
                    throw GitViewError.invalidOutput
                }
                counts[range] = (ahead, behind)
            }
            refs[i].ahead = counts[range]?.0
            refs[i].behind = counts[range]?.1
            if let ahead = refs[i].ahead, ahead > 0 {
                mark(name, .tracked, reachable([hash]).subtracting(reachable([base])))
            }
        }
        if canInfer, let detached {
            mark(rootName, .detached, reachable([detached]).subtracting(published))
        }
        return result
    }

    func dirtyCount() throws -> Int {
        // 一覧の Git 表示と同じ dirty を使う。parliament の none はサブモジュールを調べる子プロセスが
        // サンドボックスに拒否され、cannot fork() で status ごと失敗する。内部だけの編集は件数に含めない。
        let data = try git(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=dirty"])
        var records = try Self.records(data).makeIterator()
        var count = 0
        while let record = records.next() {
            guard record.count > 3 else { throw GitViewError.invalidOutput }
            if record.prefix(2).contains(where: { $0 == 82 || $0 == 67 }), records.next() == nil {
                throw GitViewError.invalidOutput
            }
            count += 1
        }
        return count
    }

    func tags(limit: Int) throws -> (refs: [Ref], truncated: Bool) {
        let data = try git(["for-each-ref", "--sort=refname", "--sort=-creatordate", "--count=\(limit + 1)",
                            "--format=%(refname)%00%(objectname)%00%(objecttype)%00%(*objectname)%00%(*objecttype)",
                            "refs/tags"])
        let records = try Self.records(data, separator: 10)
        var tags: [Ref] = []
        for record in records.prefix(limit) {
            let parts = record.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard parts.count == 5 else { throw GitViewError.invalidOutput }
            let index = parts[2] == "tag" ? 3 : 1
            var hash = parts[index]
            guard Self.isHash(hash) else { throw GitViewError.invalidOutput }
            switch parts[index + 1] {
            case "commit": break
            case "tag":
                do { hash = try line(["rev-parse", "--verify", "\(hash)^{commit}"]) }
                catch GitViewError.failed { continue }
            default: continue
            }
            tags.append(Ref(ref: parts[0], hash: hash))
        }
        return (tags, records.count > limit)
    }
}
