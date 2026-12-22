import Foundation
import os

package struct GitCommitGraph: Sendable, Encodable, Equatable {
    package struct Commit: Sendable, Encodable, Equatable {
        package let hash: String
        package let parents: [String]
        package let at: String
        package let author: String
        package let subject: String
        /// 作者のメールアドレス。作者の画像を引くためだけに使い、ページへは送らない。
        package var email = ""
        /// 作者の画像の番号(`GitAuthorFaces.sources` の添字)。設定に当たる作者がいなければ nil。
        package var face: Int?

        private enum CodingKeys: String, CodingKey {
            case hash, parents, at, author, subject, face
        }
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
    package var commits: [Commit]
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
    package var dirtyCount: Int?
    package var hasRemote = false

    /// 同じリポジトリのworktree。parliamentの `GraphWorktree`。このGitビューの作業ツリー(`current`)も含む。
    /// 並びは未コミット変更の行の順で、`GitCommitGraph.ordered` が決める。ページはこの順のまま行にする。
    package struct Worktree: Sendable, Encodable, Equatable {
        /// 作業ツリーのルート。`git worktree list` が返したパス
        package let root: String
        package let head: String?
        /// `refs/heads/main` のような完全な名前。detached HEADなら nil
        package let branch: String?
        /// 主のworktree。`git worktree list` の先頭
        package let primary: Bool
        /// このGitビューの作業ツリー
        package let current: Bool
        /// nil は状態の取得失敗。クリーンと断定せず、行を出す
        package fileprivate(set) var dirtyCount: Int?
        /// 一覧で照らした所属。読み手を開くときも同じ所属かを照らす。ページへは送らない。
        package var identity: GitWorktreeIdentity.Key?
        var syncLocation: GitSync.Location?

        package var selection: GitViewSelection { current ? .uncommitted : .worktree(root) }

        private enum CodingKeys: String, CodingKey {
            case root, head, branch, primary, current, dirtyCount
        }
    }

    /// 空ならこのGitビューの作業ツリーだけを `dirtyCount` と `head` で出す。
    package var worktrees: [Worktree] = []
    var worktreesUnavailable = false
    /// 消えたか、一覧に載せられなかったworktreeのブランチ。取り込み済みに畳まず、移動先にも使わない。
    package var unresolvedCheckoutRefs: [String] = []

    /// 今のブランチが追跡先より先行しているコミットの数。ブランチ一覧の `↑` の件数と同じで、分岐していても数える。
    /// 追跡先が無いか、detached HEADなら nil。`unpushed` の印と違い、ほかのブランチと推定の分は含めない。
    package var aheadCount: Int? {
        guard let branch else { return nil }
        return refs.first { $0.ref.utf8.elementsEqual(branch.utf8) }?.ahead
    }

    /// 未コミット変更の行。グラフの上から順。変更の無い作業ツリーは出さない。
    package var worktreeRows: [GitViewSelection] {
        if worktrees.isEmpty { return dirtyCount == 0 ? [] : [.uncommitted] }
        return worktrees.filter { $0.dirtyCount != 0 }.map(\.selection)
    }

    package var rows: [GitViewSelection] {
        worktreeRows + commits.map { .commit($0.hash) }
    }

    /// 出ている未コミット変更の行の件数だけを替え、ページで行を引くルートを返す。同じ件数なら nil。
    /// 行の出入りは扱わないので、0件は渡さない。
    package mutating func updateDirtyCount(_ count: Int, for selection: GitViewSelection) -> String? {
        precondition(count > 0)
        let index = worktrees.firstIndex { $0.selection == selection }
        guard index.map({ worktrees[$0].dirtyCount }) ?? dirtyCount != count else { return nil }
        if selection == .uncommitted { dirtyCount = count }
        guard let index else { return "" }
        worktrees[index].dirtyCount = count
        return worktrees[index].root
    }

    /// 一覧への移動、ファイル編集、絶対パスのコピーで使う。差分の読み手は切り替えない。
    package enum WorktreeSource: Equatable, Sendable {
        case row
        case current(String, identity: GitWorktreeIdentity.Key?)
        case other(String, root: String, identity: GitWorktreeIdentity.Key)
        case unavailable(String)
    }

    package func worktreeSource(for selection: GitViewSelection, pin: GitGraphPin?) -> WorktreeSource {
        let hash: String
        switch selection {
        case .uncommitted, .worktree: return .row
        case .commit(let commit): hash = commit
        case .range(let range): hash = range.to
        }

        // 固定はほかのブランチの行へ移っても残る。固定した履歴から外れたら固定なしと同じ判定にする。
        let candidates: [Worktree]
        if case .branch(let ref) = pin, ref.hasPrefix("refs/heads/"),
           let tip = refs.first(where: { $0.ref.utf8.elementsEqual(ref.utf8) })?.hash,
           tip == hash || Self.visibleAncestors(commits, from: [tip]).contains(hash) {
            if branch?.utf8.elementsEqual(ref.utf8) == true {
                return .current(ref, identity: worktrees.first(where: \.current)?.identity)
            }
            guard !worktreesUnavailable, !unresolvedCheckoutRefs.contains(ref) else { return .unavailable(ref) }
            // 固定ブランチにworktreeが無くても、同じ先端の別ブランチへは移らない。
            candidates = worktrees.filter { $0.branch?.utf8.elementsEqual(ref.utf8) == true }
        } else {
            guard hash != head else { return .row }
            let tips = worktrees.filter { $0.head == hash && $0.branch != nil }
            let unresolved = Set(unresolvedCheckoutRefs)
            let unresolvedTips = Set(refs.lazy.filter { unresolved.contains($0.ref) }.map(\.hash))
            guard !unresolvedTips.contains(hash) else { return .row }
            if !tips.isEmpty {
                candidates = tips
            } else {
                // --date-order の逆順なら親が先。マージの第2親以降も含め、選んだコミットから子孫を拾う。
                var descendants: Set<String> = [hash]
                for commit in commits.reversed() where commit.parents.contains(where: descendants.contains) {
                    descendants.insert(commit.hash)
                }
                // detached HEADも同じ履歴なら、ブランチ付きのworktreeだけに絞ると行き先を取り違える。
                guard head.map(descendants.contains) != true, unresolvedTips.isDisjoint(with: descendants) else { return .row }
                candidates = worktrees.filter { $0.head.map(descendants.contains) == true }
            }
        }
        guard candidates.count == 1, let tree = candidates.first, let ref = tree.branch else { return .row }
        guard let identity = tree.identity else { return .unavailable(ref) }
        return .other(ref, root: tree.root, identity: identity)
    }

    /// parliamentの `graphWorktreeRows` と同じく、HEADが遠い親の行ほど上に置く。
    /// HEADが取得範囲の外か無ければ先頭、同じ位置では `git worktree list` の順を保つ。
    static func ordered(_ worktrees: [Worktree], commits: [Commit]) -> [Worktree] {
        var positions: [String: Int] = [:]
        for (i, commit) in commits.enumerated() { positions[commit.hash] = i }
        let position = { (tree: Worktree) in tree.head.flatMap { positions[$0] } ?? commits.count }
        return worktrees.enumerated()
            .sorted { a, b in
                let (x, y) = (position(a.element), position(b.element))
                return x != y ? x > y : a.offset < b.offset
            }
            .map(\.element)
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
            let location = GitSync.Location(root: worktree.root)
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
            // ほかのworktreeのdetached HEADも履歴に載せる。読めなければこの作業ツリーだけで描く。
            let found = try? read.detail().worktrees(limit: Self.worktreeLimit)
            let listed = found?.trees ?? []
            // ブランチのあるworktreeの先端は、ラベルと同じく for-each-ref の時点にそろえる。detached HEADだけ一覧のhashを使う。
            // for-each-ref のあとにできたブランチは先端が分からない。一覧のhashで代えず、HEADが無いものとする(parliamentと同じ)。
            let headOf = { (tree: ListedWorktree) -> String? in
                if let branch = tree.branch { return tips[branch] }
                return tree.head
            }
            var hashes = Set<String>()
            var starts = refs.map(\.hash)
            if let head { starts.append(head) }
            starts += listed.compactMap(headOf)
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
            var detached: [(head: String, name: String)] = []
            if branch == nil, let head { detached.append((head, root.lastPathComponent)) }
            for tree in listed where !tree.current && tree.branch == nil {
                if let head = tree.head { detached.append((head, URL(filePath: tree.root).lastPathComponent)) }
            }
            let unpushed = try read.unpushed(commits: commits, refs: &refs, tips: tips,
                                             detached: detached, truncated: truncated)
            let dirty = try? read.detail().dirtyCount()
            // ほかのworktreeの状態は、parliamentと同じく一覧の先頭から8件(この作業ツリーを含む)までを2件ずつ調べる。
            // 期限はグラフ全体の手前で切り、間に合わなかったworktreeは「未計測」の行にする。
            let statusEnd = read.worktreeStatusDeadline
            let measured = Array(listed.filter { !$0.current }.prefix(Self.measuredWorktrees - 1))
            let counts = OSAllocatedUnfairLock(initialState: [String: Int]())
            for start in stride(from: 0, to: measured.count, by: 2) {
                let pair = measured[start..<min(start + 2, measured.count)].map { tree in
                    (root: tree.root, count: read.dirtyCount(in: tree, until: statusEnd))
                }
                DispatchQueue.concurrentPerform(iterations: pair.count) { i in
                    guard let count = pair[i].count() else { return }
                    counts.withLock { $0[pair[i].root] = count }
                }
            }
            let measuredCounts = counts.withLock { $0 }
            // このGitビューの作業ツリーは、上のHEADと状態にそろえる。一覧と食い違うと行と差分がずれる。
            let trees = listed.contains(where: \.current) ? listed.map { tree in
                tree.current ? GitCommitGraph.Worktree(root: tree.root, head: head, branch: branch, primary: tree.primary,
                                                       current: true, dirtyCount: dirty, identity: tree.identity, syncLocation: location)
                    : GitCommitGraph.Worktree(root: tree.root, head: headOf(tree), branch: tree.branch, primary: tree.primary,
                                              current: false, dirtyCount: measuredCounts[tree.root], identity: tree.identity)
            } : []
            let tags = try? read.detail().tags(limit: limits.refs)
            let primary = ["refs/heads/main", "refs/heads/master"].first { tips[$0] != nil }
            if let primary, let base = tips[primary] {
                try read.markMerged(&refs, into: base, commits: commits)
            }
            var graph = GitCommitGraph(head: head, branch: branch, defaultBranch: primary, commits: commits,
                                       hasMore: hasMore, refs: refs, remoteRefsTruncated: truncated, unpushed: unpushed,
                                       tags: tags?.refs ?? [], tagsTruncated: tags?.truncated ?? false,
                                       tagsUnavailable: tags == nil, dirtyCount: dirty)
            graph.worktrees = GitCommitGraph.ordered(trees, commits: commits)
            graph.worktreesUnavailable = found == nil
            graph.unresolvedCheckoutRefs = found?.unresolved ?? []
            // サブモジュールなどで主のパスが管理フォルダを指すと、今の作業ツリーを含む一覧を作れない。
            // その場合も、一覧に出せなかったブランチとworktreeの無いブランチを区別する。
            if trees.isEmpty { graph.unresolvedCheckoutRefs += listed.compactMap(\.branch) }
            graph.hasRemote = (try? read.detail().git(["remote"]).isEmpty) != true
            return graph
        }
    }

    /// 調べるworktreeの数。超えたら主とこの作業ツリーを残して後ろを捨てる。状態の問い合わせが1つずつ期限を持つため。
    static let worktreeLimit = 32
    /// 変更の件数を調べるworktreeの数。この作業ツリーを含む。parliamentと同じ。
    static let measuredWorktrees = 8

    /// ほかのworktreeを読む読み手。未コミット変更の差分と画像、エディターで開くファイルに使う。
    /// `root` が作業ツリーのルートでないか、このリポジトリのworktreeと照合できなければ nil。
    /// グラフの読み込みのたびに開き直す。照合したあとで同じパスが別のリポジトリに替わっても、次の読み込みで外れる。
    /// `expected` は一覧で照らした所属。一覧のあとで同じパスへ別のworktreeが移ってきたら、古い行に新しい読み手を付けない。
    package func opening(worktree root: String, expected: GitWorktreeIdentity.Key? = nil) async -> GitViewReader? {
        try? await Self.background { [worktree] cancelled in
            guard let common = GitWorktreeIdentity.commonDirectory(of: worktree.root),
                  let tree = GitWorktree(containing: URL(filePath: root, directoryHint: .isDirectory), onlyRoot: true,
                                         isCancelled: cancelled),
                  let identity = GitWorktreeIdentity.key(of: tree.root), identity.common == common,
                  expected.map({ $0 == identity }) != false else { return nil }
            return GitViewReader(root: tree.root, worktree: tree, executable: executable,
                                 configurationHome: configurationHome, limits: limits, expectedIdentity: identity)
        }
    }
}

/// `git worktree list` の1件。状態はまだ調べていない。
struct ListedWorktree {
    let root: String
    let head: String?
    let branch: String?
    let primary: Bool
    let current: Bool
    let tree: GitWorktree
    /// 一覧で照らした所属。状態を調べる直前に照らし直す。
    let identity: GitWorktreeIdentity.Key
}

// worktreeの一覧はテストから上限を変えて呼ぶ。
extension GitViewRead {
    /// `git worktree list --porcelain -z`。bareは除く。
    /// prunable(ディレクトリが消えた)と、このリポジトリのものと照合できなかったworktreeは行にせず、
    /// ブランチ名だけを `unresolved` に返す。そのブランチを取り込み済みに畳まないため(parliamentの `unresolvedCheckoutRefs`)。
    /// 上限を超えたら、このGitビューの作業ツリーを残して後ろを捨てる。
    func worktrees(limit: Int) throws -> (trees: [ListedWorktree], unresolved: [String]) {
        // このGitビューの共通の管理フォルダが分からなければ、ほかのworktreeを照合できない。
        guard let common = GitWorktreeIdentity.commonDirectory(of: worktreeRoot) else { throw GitViewError.noWorktree }
        let data = try git(["worktree", "list", "--porcelain", "-z"])
        var blocks: [[String]] = [[]]
        for record in try Self.records(data) {
            if record.isEmpty { blocks.append([]); continue }
            blocks[blocks.count - 1].append(String(decoding: record, as: UTF8.self))
        }
        var result: [ListedWorktree] = []
        var unresolved: [String] = []
        for (index, block) in blocks.filter({ !$0.isEmpty }).enumerated() {
            try check()
            guard let first = block.first, first.hasPrefix("worktree "), !block.contains("bare") else { continue }
            let root = String(first.dropFirst("worktree ".count))
            // 最初のコミットの前は、全桁0のhashが来る。コミットが無いので、HEADが無いものとして扱う。
            let head = block.first { $0.hasPrefix("HEAD ") }.map { String($0.dropFirst("HEAD ".count)) }
                .flatMap { $0.allSatisfy { $0 == "0" } ? nil : $0 }
            let branch = block.first { $0.hasPrefix("branch ") }.map { String($0.dropFirst("branch ".count)) }
            guard head.map(Self.isHash) != false else { continue }
            // 消えたworktreeの跡に別のリポジトリが置かれても、そのフォルダを読まない。
            let prunable = block.contains { $0 == "prunable" || $0.hasPrefix("prunable ") }
            guard !prunable, let tree = openWorktree(root),
                  let identity = GitWorktreeIdentity.key(of: tree.root), identity.common == common else {
                if let branch { unresolved.append(branch) }
                continue
            }
            let current = tree.root.path.utf8.elementsEqual(worktreeRoot.path.utf8)
            // この作業ツリーをまだ見つけていなければ、その分の枠を空けておく。
            let reserved = result.contains(where: \.current) ? 0 : 1
            if result.count >= limit - reserved, !current {
                // 行にしなくても、使っているブランチは取り込み済みに畳ませない。
                if let branch { unresolved.append(branch) }
                continue
            }
            result.append(ListedWorktree(root: root, head: head, branch: branch, primary: index == 0,
                                         current: current, tree: tree, identity: identity))
        }
        return (result, unresolved)
    }

    /// ほかのworktreeの変更の件数を調べる材料。調べられなければ nil、`until` を過ぎていれば調べない。
    func dirtyCount(in tree: ListedWorktree, until end: ContinuousClock.Instant) -> @Sendable () -> Int? {
        let detail = detail(in: tree.tree, identity: tree.identity, until: end)
        return {
            guard ContinuousClock.now < end else { return nil }
            return try? detail.read().dirtyCount()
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
                            "--color=never", "-z", "--format=%H%x00%P%x00%aI%x00%an%x00%s%x00%ae", "-n\(count)", "--stdin", "--"],
                           input: Data((starts.joined(separator: "\n") + "\n").utf8))
        let fields = try Self.records(data)
        guard fields.count.isMultiple(of: 6) else { throw GitViewError.invalidOutput }
        return try stride(from: 0, to: fields.count, by: 6).map { i in
            let parts = fields[i..<(i + 6)].map { String(decoding: $0, as: UTF8.self) }
            let parents = parts[1].split(separator: " ").map(String.init)
            guard Self.isHash(parts[0]), parents.allSatisfy(Self.isHash) else { throw GitViewError.invalidOutput }
            return Commit(hash: parts[0], parents: parents, at: parts[2], author: parts[3], subject: parts[4], email: parts[5])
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
                  detached: [(head: String, name: String)], truncated: Bool) throws -> [GitCommitGraph.UnpushedMark] {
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
        // worktreeごとのdetached HEAD。名前はworktreeのディレクトリ名(parliamentと同じ)。
        if canInfer {
            for (head, name) in detached { mark(name, .detached, reachable([head]).subtracting(published)) }
        }
        return result
    }
}

extension GitViewRead {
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
}

private extension GitViewRead {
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
