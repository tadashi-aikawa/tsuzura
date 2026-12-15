import Foundation
import TsuzuraCore

/// 描画差分の画像の読み込み。1つの文書で読む画像の数と合計の大きさ、同時に読む数を決め、
/// 同じ版とパスの要求を1本にまとめる。
///
/// 文書はCoreの `GitViewState.document`。本文・行とファイル・描画かソースかが替わると `begin` で数え直し、
/// 待っている読み込みと読んでいる途中の読み込みを取り消す。画像の世代は文書の中で側ごとに持ち、
/// 同じ本文のまま片側の画像だけを読み直すときに `advance` で進める。進めた側だけを取り消して数え直し、
/// もう一方の側の大きさは引き継ぐ。
///
/// 合計の大きさは**読む前に**確保する。探して大きさを知ってから(`GitViewReader.locateImage`)、
/// 足りなければ読まない。読み終えて小さかったか読めなかった分は戻す。
@MainActor
final class GitImageLoader {
    /// 同時に読む数。コミットの画像は1件でGitを2回起動する(ls-tree と cat-file)。
    /// 画像の多い文書を開いても、Gitの同時起動を数本に抑え、グラフと一覧の取得を待たせない。
    static let concurrency = 4
    /// 1つの文書で読む画像の数。新旧を合わせ、同じ要求は1件と数える。
    /// Webも描く前に同じ数で数え、超えた画像は要求しない(`MARKDOWN_DIFF_IMAGES`)。ここはその保険。
    static let documentImages = 64
    /// 1つの文書で読む画像の合計の大きさ。片側の上限(512 KiB)の16枚分で、一覧と本文の出力の上限と同じ8 MiB。
    /// 読む前に確保し、超える画像は読まずに代替テキストで描かせる。
    static let documentBytes = 8 << 20

    private(set) var document = 0
    private var generations: [GitImageSide: Int] = [.old: 0, .new: 0]
    private var loads: [GitImageRequest: Task<Data?, Never>] = [:]
    /// 側ごとに確保した大きさ。合計が `documentBytes` を超えないように確保する。
    private var bytes: [GitImageSide: Int] = [.old: 0, .new: 0]
    private var running = 0
    private struct Waiter {
        let request: GitImageRequest
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var waiters: [Waiter] = []

    var reservedBytes: Int { bytes.values.reduce(0, +) }

    func generation(_ side: GitImageSide) -> Int { generations[side] ?? 0 }

    /// 今の文書と世代の要求か。待ちから戻ったときと、探し終えたとき、読み終えたときにも照らす。
    func isCurrent(_ request: GitImageRequest) -> Bool {
        request.document == document && request.generation == generation(request.side)
    }

    /// 文書が替わった。読み込みをすべて取り消し、数と大きさを0から数え、世代を0に戻す。
    func begin(_ document: Int) {
        guard document != self.document else { return }
        self.document = document
        generations = [.old: 0, .new: 0]
        bytes = [.old: 0, .new: 0]
        cancel { _ in true }
    }

    /// 同じ文書のまま、片側の画像だけを読み直す。その側の読み込みを取り消し、その側の大きさを0から数える。
    /// 進めた後の世代を返す。
    @discardableResult
    func advance(_ side: GitImageSide) -> Int {
        generations[side, default: 0] += 1
        bytes[side] = 0
        cancel { $0.side == side }
        return generation(side)
    }

    /// Gitビューを閉じた・差分を隠した。待っている読み込みと読んでいる途中の読み込みをすべて取り消す。
    /// 両側の世代を進めるので、取り消した読み込みが後から終わっても渡さず、確保した大きさも戻さない。
    /// 同じ文書を表示し直すときは、進めた世代のURLで要求させる。
    func stop() {
        advance(.old)
        advance(.new)
    }

    private func cancel(_ matches: (GitImageRequest) -> Bool) {
        for (request, load) in loads where matches(request) {
            load.cancel()
            loads[request] = nil
        }
        // 待っている読み込みは枠を持っていない。読まずに戻らせる。
        let stale = waiters.filter { matches($0.request) }
        waiters.removeAll { matches($0.request) }
        for waiter in stale { waiter.continuation.resume(returning: false) }
    }

    /// `request` の画像を読む。同じ文書で同じ要求なら、読み込みを1本にまとめて同じ結果を返す。
    /// `locate` で大きさを知り、確保できたときだけ `read` で読む。
    func load(_ request: GitImageRequest,
              locate: @escaping @MainActor () async -> GitImageLocation?,
              read: @escaping @MainActor (GitImageLocation) async -> Data?) async -> Data? {
        guard isCurrent(request) else { return nil }
        if let load = loads[request] { return await load.value }
        guard loads.count < Self.documentImages else { return nil }
        let load = Task { @MainActor [weak self] () -> Data? in
            guard let self, await acquire(request) else { return nil }
            defer { release() }
            // 順番を待つ間と探す間に、文書か世代が替わったら読まない。
            guard isCurrent(request), !Task.isCancelled, let location = await locate(),
                  isCurrent(request), !Task.isCancelled,
                  reservedBytes + location.size <= Self.documentBytes else { return nil }
            bytes[request.side, default: 0] += location.size
            let data = await read(location)
            // 確保した分のうち使わなかった分を戻す。世代が替わっていれば、その側は0から数え直している。
            guard isCurrent(request) else { return nil }
            bytes[request.side, default: 0] -= location.size - min(location.size, data?.count ?? 0)
            return Task.isCancelled ? nil : data
        }
        loads[request] = load
        return await load.value
    }

    /// 枠を得たら true。待つ間に取り消されたら false で、枠は持たない。
    private func acquire(_ request: GitImageRequest) async -> Bool {
        if running < Self.concurrency {
            running += 1
            return true
        }
        // 空いた枠は release が待っている読み込みへそのまま渡す。
        return await withCheckedContinuation { waiters.append(Waiter(request: request, continuation: $0)) }
    }

    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().continuation.resume(returning: true) }
    }
}
