import AppKit
import TsuzuraCore

extension FileReference {
    /// 演出の対象の行か。パスはUTF-8のバイトで比べる。
    /// 操作の結果がファイルIDを持つなら、行の側でも同じIDを確かめられた場合だけ対象にする。
    /// パスが同じなのでボリュームも同じとみなし、ボリュームのUUIDを取れない場合もファイルIDで決める。
    func isFeedbackTarget(_ entry: FileEntry) -> Bool {
        guard url.path.utf8.elementsEqual(entry.path.utf8) else { return false }
        guard hasFileID else { return true }
        return entry.reference.hasFileID && matchesFileIdentity(of: entry.reference) != false
    }
}

/// 演出の対象を、パスのUTF-8のバイト列で引けるようにまとめたもの。行の数だけ照合しても、比べるのは同じパスの項目だけにする。
struct FeedbackTargets {
    private var byPath: [Data: [FileReference]] = [:]
    let items: [FileReference]

    init(_ items: [FileReference]) {
        self.items = items
        for item in items { byPath[Data(item.url.path.utf8), default: []].append(item) }
    }

    func contains(_ entry: FileEntry) -> Bool {
        byPath[Data(entry.path.utf8)]?.contains { $0.isFeedbackTarget(entry) } == true
    }

    /// `entries` のうち対象と照合できた行に当たる、操作の結果の項目。操作時のファイルIDを保つ。
    func matched(in entries: [FileEntry]) -> [FileReference] {
        entries.flatMap { entry in byPath[Data(entry.path.utf8)]?.filter { $0.isFeedbackTarget(entry) } ?? [] }
    }
}

/// 一覧の操作が成功・不発したことを、目線の先の行で示す短い演出。
/// 演出は描画だけで、一覧・カーソル・選択は先に確定している。次の打鍵で必ず打ち切る。
struct RowFeedback {
    enum Kind: Equatable {
        /// コピーできた行が光る。
        case flash
        /// 貼り付けや取り消しで現れた行の色が引く。
        case reveal
        /// 理由を出して断ったキー。視差効果を減らす設定で、揺れの代わりに色を変える。
        case refused
    }

    static let shakeDuration: Duration = .milliseconds(180)

    let kind: Kind
    /// 対象の項目。操作の結果のファイルIDで、同じパスに置き換わった別の項目と区別する。
    let targets: FeedbackTargets
    var items: [FileReference] { targets.items }
    let started: ContinuousClock.Instant
    /// 色を保つ時間と、そのあと引かせる時間。
    let hold: Duration
    let fade: Duration

    /// `scale` はテストで演出を長くするための倍率。
    init(kind: Kind, items: [FileReference], started: ContinuousClock.Instant = .now, scale: Double = 1) {
        self.kind = kind
        targets = FeedbackTargets(items)
        self.started = started
        switch kind {
        case .reveal:
            hold = .milliseconds(100) * scale
            fade = .milliseconds(300) * scale
        case .flash, .refused:
            hold = .milliseconds(150) * scale
            fade = .zero
        }
    }

    /// 経過時間に対する色の濃さ。終わっていれば nil。
    func level(at now: ContinuousClock.Instant) -> CGFloat? {
        let elapsed = now - started
        if elapsed < hold { return 1 }
        guard fade > .zero, elapsed < hold + fade else { return nil }
        // ease-out で引く。濃さは (1 - t)^2。
        let remaining = 1 - (elapsed - hold) / fade
        return CGFloat(remaining * remaining)
    }

    func contains(_ entry: FileEntry) -> Bool { targets.contains(entry) }
}

/// `yf`・`yp`・`yr` でコピー元の文字を光らせる対象。
struct CopiedTextHighlight {
    /// 名前を光らせる項目。
    let targets: FeedbackTargets
    /// ペイン上端のパスのうち光らせる範囲。表示と対応しなければ nil。
    let pathRange: NSRange?
    let started: ContinuousClock.Instant
    let duration: Duration

    init(items: [FileReference], pathRange: NSRange?, started: ContinuousClock.Instant = .now, scale: Double = 1) {
        targets = FeedbackTargets(items)
        self.pathRange = pathRange
        self.started = started
        duration = .milliseconds(150) * scale
    }

    func isVisible(at now: ContinuousClock.Instant) -> Bool { now - started < duration }

    func contains(_ entry: FileEntry) -> Bool { targets.contains(entry) }
}

enum RowFeedbackStyle {
    @MainActor static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 揺れの横の移動量。左右に3ptずつ2往復する。
    static let shakeOffsets: [CGFloat] = [0, -3, 3, -3, 3, 0]
}
