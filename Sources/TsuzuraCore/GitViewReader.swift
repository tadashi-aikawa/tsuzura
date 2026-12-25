import Foundation
import os

package enum GitViewError: Error, Equatable {
    case failed(String)
    case noWorktree, unavailable, invalidOutput, timedOut, outputLimit, cancelled
}

package struct GitViewReader: Sendable {
    // 上限の出典は parliament の docs/commit-graph.md と packages/server/src/commit-diff.ts（23bdd6d93e6134d804b59e83720d1c36f6947d08）。
    struct Limits: Sendable {
        var timeout: Duration = .seconds(10)
        var graphBytes = 16 * 1024 * 1024
        var commandBytes = 8 * 1024 * 1024
        var detailTimeout: Duration = .milliseconds(750)
        var detailBytes = 1024 * 1024
        var refs = 512
        var blobBytes = 512 * 1024
        var diffBytes = 8 * 1024 * 1024
        /// 画像の並置で1枚を読む上限。parliamentの `IMAGE_BYTES_LIMIT` と同じ4 MiB。
        /// 本文の512 KiBは差分の計算に載せる線で、見比べる画像に当てると立ち絵すら断る。
        var imageBytes = 4 * 1024 * 1024
    }

    package var imageBytes: Int { limits.imageBytes }

    package let root: URL
    package var worktreeRoot: URL { worktree.root }
    let worktree: GitWorktree
    let executable: URL
    let configurationHome: URL?
    var limits = Limits()
    /// ほかのworktreeの読み手が開いたときの所属(共通と固有の管理フォルダ)。読むたびに照らし、同じパスが
    /// 別のリポジトリか別のworktreeに替わっていたら読まない(`opening(worktree:)`)。Gitビューを開いた作業ツリーの読み手では nil。
    var expectedIdentity: GitWorktreeIdentity.Key?
    /// ブランチから移動先を決めたときだけ保持する。グラフや差分の読み手には設定しない。
    package private(set) var expectedBranch: String?

    /// 同じworktreeを読む読み手か。ルートのパスと所属の両方で照らす。同じパスへ別のworktreeが移ってきたあとに
    /// 開き直した読み手とは別のものとして扱う(Enterの待ちの間に読み手が替わったときに開かない)。
    package func sameWorktree(as other: GitViewReader) -> Bool {
        worktree.root.path.utf8.elementsEqual(other.worktree.root.path.utf8) && expectedIdentity == other.expectedIdentity
            && expectedBranch == other.expectedBranch
    }

    /// 開いたときと同じworktreeか。替わっていたら、本文・画像・エディターの読み込みも保存もさせない。
    package func checkIdentity() throws {
        guard let expectedIdentity else { return }
        guard GitWorktreeIdentity.key(of: worktree.root) == expectedIdentity else { throw GitViewError.noWorktree }
    }

    /// git switch では管理フォルダも、両ブランチで同じ内容のファイルの更新日時も変わらない。
    package func checkTarget() throws {
        try checkIdentity()
        guard let expectedBranch else { return }
        let read = GitViewRead(self, deadline: .now + limits.detailTimeout, bytes: limits.detailBytes, cancelled: { false })
        let ref = try? read.line(["symbolic-ref", "--quiet", "HEAD"])
        guard ref?.utf8.elementsEqual(expectedBranch.utf8) == true else { throw GitViewError.noWorktree }
    }

    /// キー入力時に決めたworktreeを開く。未コミット変更のないworktreeはここで初めて読み手を作る。
    package func withWorktree<T: Sendable>(
        _ source: GitCommitGraph.WorktreeSource, _ work: @escaping @Sendable (Self) throws -> T
    ) async -> Result<T, Error> {
        var reader = self
        switch source {
        case .row: break
        case .current(let ref, let identity):
            reader.expectedBranch = ref
            reader.expectedIdentity = identity
        case .other(let ref, let root, let identity):
            guard let other = await opening(worktree: root, expected: identity) else { return .failure(GitViewError.noWorktree) }
            reader = other
            reader.expectedBranch = ref
        case .unavailable: return .failure(GitViewError.noWorktree)
        }
        guard !Task.isCancelled else { return .failure(GitViewError.cancelled) }
        return await FileIO.run { [reader] in
            Result {
                var target = reader
                if target.expectedBranch != nil, target.expectedIdentity == nil {
                    // サブモジュールなどでworktree一覧に今の作業ツリーが無い場合も、保存時に照合できるようにする。
                    guard let key = GitWorktreeIdentity.key(of: target.worktree.root) else { throw GitViewError.noWorktree }
                    target.expectedIdentity = key
                }
                try target.checkTarget()
                return try work(target)
            }
        }
    }

    package static func open(in directory: URL) async throws -> Self {
        try await background { cancelled in
            // gs と同じく、Git には実体を、タブとファイル移動には利用者のパスを使う。
            guard let tree = GitWorktree(containing: directory, isCancelled: cancelled),
                  tree.relativeDirectory != nil else { throw GitViewError.noWorktree }
            guard let git = GitWorktree.executable() else { throw GitViewError.unavailable }
            return Self(root: tree.rootForNavigation(from: directory, isCancelled: cancelled),
                        worktree: tree, executable: git, configurationHome: nil)
        }
    }

    static func background<T: Sendable>(
        _ work: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result = await withTaskCancellationHandler {
            await FileIO.run { Result { try work { cancelled.withLock { $0 } } } }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    func read<T: Sendable>(bytes: Int, _ work: @escaping @Sendable (GitViewRead) throws -> T) async throws -> T {
        try await Self.background { cancelled in
            try checkIdentity()
            let read = GitViewRead(self, deadline: .now + limits.timeout, bytes: bytes, cancelled: cancelled)
            let result = try work(read)
            try read.check()
            return result
        }
    }
}

// 読み込み1回につき1つ。複数の Git とフィルターの再試行で期限と出力量を共有する。
final class GitViewRead {
    private let reader: GitViewReader
    private let deadline: ContinuousClock.Instant
    private var remaining: Int
    private let cancelled: @Sendable () -> Bool
    /// 最後に `GitViewError.failed` を投げたGitの終了コード。「無い」と「調べられない」を分けるために使う。
    private(set) var failedStatus: Int32?

    init(_ reader: GitViewReader, deadline: ContinuousClock.Instant, bytes: Int,
         cancelled: @escaping @Sendable () -> Bool) {
        self.reader = reader
        self.deadline = deadline
        self.remaining = bytes
        self.cancelled = cancelled
    }

    // タグと作業ツリーの状態は個別に打ち切れる。グラフ全体の期限は延ばさない。
    func detail() -> GitViewRead {
        GitViewRead(reader, deadline: min(deadline, .now + reader.limits.detailTimeout),
                    bytes: reader.limits.detailBytes, cancelled: cancelled)
    }

    /// このGitビューの作業ツリーのルート。シンボリックリンクを解決したもの。
    var worktreeRoot: URL { reader.worktree.root }

    /// ほかのworktreeで動かす `detail()` の材料。並べて調べるため、スレッドをまたげる値で渡す。
    /// 期限は調べ始めたときの `detail()` と `until` の短いほう。出力の上限は `detail()` と同じ。
    /// 一覧で照らした所属を持ち、調べる直前に照らし直す。間に同じパスが替わっていたら調べない。
    struct OtherDetail: Sendable {
        let reader: GitViewReader
        let parent: ContinuousClock.Instant
        let end: ContinuousClock.Instant
        let cancelled: @Sendable () -> Bool

        func read() throws -> GitViewRead {
            try reader.checkIdentity()
            return GitViewRead(reader, deadline: min(parent, end, .now + reader.limits.detailTimeout),
                               bytes: reader.limits.detailBytes, cancelled: cancelled)
        }
    }

    func detail(in tree: GitWorktree, identity: GitWorktreeIdentity.Key,
                until end: ContinuousClock.Instant) -> OtherDetail {
        let other = GitViewReader(root: tree.root, worktree: tree, executable: reader.executable,
                                  configurationHome: reader.configurationHome, limits: reader.limits,
                                  expectedIdentity: identity)
        return OtherDetail(reader: other, parent: deadline, end: end, cancelled: cancelled)
    }

    /// ほかのworktreeの状態を調べ終える期限。グラフ全体の期限を使い切らないよう、その手前で止める。
    /// parliamentは8件を2件ずつ750ミリ秒で調べる。最長の3秒に合わせる。
    var worktreeStatusDeadline: ContinuousClock.Instant {
        min(deadline - reader.limits.detailTimeout * 2, .now + .seconds(3))
    }

    /// `git worktree list` のパスから作業ツリーを開く。消えたworktreeとルートでないパスは nil。
    func openWorktree(_ path: String) -> GitWorktree? {
        GitWorktree(containing: URL(filePath: path, directoryHint: .isDirectory), onlyRoot: true, isCancelled: cancelled)
    }

    func check() throws {
        if cancelled() { throw GitViewError.cancelled }
        if ContinuousClock.now >= deadline { throw GitViewError.timedOut }
    }

    func git(_ arguments: [String], input: Data = Data()) throws -> Data {
        try git(arguments, input: input, keepsPartial: false).data
    }

    /// 出力の上限で打ち切られても、それまでに受け取った出力を返す。打ち切ったら `truncated` が true。
    /// レコードの途中で切れうるので、呼び出し側は最後の完全なレコードまでを使う。
    func gitPrefix(_ arguments: [String]) throws -> (data: Data, truncated: Bool) {
        try git(arguments, input: Data(), keepsPartial: true)
    }

    private func git(_ arguments: [String], input: Data, keepsPartial: Bool) throws -> (data: Data, truncated: Bool) {
        let filters = GitFilterRetry()
        repeat {
            var data = Data()
            let budget = min(remaining, reader.limits.commandBytes)
            var left = budget
            var diagnostic: [UInt8] = []
            let end = reader.worktree.run(filters.overrides + arguments, input: input, executable: reader.executable,
                                         configurationHome: reader.configurationHome, mode: .status,
                                         deadline: deadline, isCancelled: cancelled, remainingBytes: &left,
                                         receiveError: { bytes in
                filters.receive(bytes)
                // 再試行の判定は末尾を見る。利用者には最後の試行の先頭行だけを返す。
                if diagnostic.count < 1024 {
                    diagnostic.append(contentsOf: bytes.prefix(1024 - diagnostic.count))
                }
            }) { bytes, _ in
                data.append(contentsOf: bytes)
                return true
            }
            remaining -= budget - left
            // 一覧と違い、最後のレコードが完全でも、その後に変更がないとは言えない。
            switch end {
            case .finished: return (data, false)
            case .outputLimit:
                if keepsPartial { return (data, true) }
                throw GitViewError.outputLimit
            case .timedOut: throw GitViewError.timedOut
            case .stopped: throw GitViewError.cancelled
            case .unavailable: throw GitViewError.unavailable
            case .failed(let code):
                guard filters.retry() else {
                    failedStatus = code
                    let text = String(decoding: diagnostic, as: UTF8.self)
                    throw GitViewError.failed(String(text.prefix { !$0.isNewline }))
                }
            }
        } while true
    }

    func line(_ arguments: [String]) throws -> String {
        let data = try git(arguments)
        guard data.last == 10, let text = String(data: data.dropLast(), encoding: .utf8),
              !text.isEmpty, !text.contains("\n") else { throw GitViewError.invalidOutput }
        return text
    }

    static func isHash(_ hash: String) -> Bool {
        (hash.utf8.count == 40 || hash.utf8.count == 64) && hash.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    static func records(_ data: Data, separator: UInt8 = 0) throws -> [Data] {
        if data.isEmpty { return [] }
        guard data.last == separator else { throw GitViewError.invalidOutput }
        return data.dropLast().split(separator: separator, omittingEmptySubsequences: false)
    }
}
