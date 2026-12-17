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
    static let milliseconds = 150.0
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
        duration = .milliseconds(Self.milliseconds * scale)
    }

    func isVisible(at now: ContinuousClock.Instant) -> Bool { now - started < duration }

    func contains(_ entry: FileEntry) -> Bool { targets.contains(entry) }
}

enum RowFeedbackStyle {
    @MainActor static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 揺れの横の移動量。左右に3ptずつ2往復する。
    static let shakeOffsets: [CGFloat] = [0, -3, 3, -3, 3, 0]

    /// 行が開く・閉じる時間。
    static let slideDuration: Duration = .milliseconds(150)
    static var slideTiming: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1) }
    /// 滑らせる行数の上限。これより大きくずれる行は、元の位置の行のビューがなく、一覧が空いて見えるので滑らせない。
    static let slideLimitRows: CGFloat = 4
}

/// 再読み込みの前後の一覧を、パスのUTF-8のバイト列で対応させる。
/// 位置はどれも確定した一覧の座標で、下向きを正とする。
struct RowSlidePlan {
    private let old: [Data]
    private let new: [Data]
    private let oldIndex: [Data: Int]
    private let newIndex: [Data: Int]
    /// 再読み込みで表示範囲の原点が下へ動いた量。
    let originDelta: CGFloat
    /// 行の送り幅。
    let pitch: CGFloat

    init(old: [Data], new: [Data], originDelta: CGFloat, pitch: CGFloat) {
        self.old = old
        self.new = new
        oldIndex = Dictionary(old.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        newIndex = Dictionary(new.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        self.originDelta = originDelta
        self.pitch = pitch
    }

    /// 前の一覧になかった行か。
    func isAppeared(_ row: Int) -> Bool { oldIndex[new[row]] == nil }

    /// 確定した一覧になくなった、前の一覧の行か。
    func isGone(oldRow row: Int) -> Bool { newIndex[old[row]] == nil }

    /// 確定した行が見えていた位置の上端。
    /// 現れた行は、直前に残った行のあとで消えた行の下端から開く。同じ位置での改名では、閉じる旧名の下端を追って開く。
    func startTop(ofRow row: Int) -> CGFloat {
        if let index = oldIndex[new[row]] { return CGFloat(index) * pitch + originDelta }
        var previous = -1
        for candidate in stride(from: row - 1, through: 0, by: -1) {
            if let index = oldIndex[new[candidate]] { previous = index; break }
        }
        var next = previous + 1
        while next < old.count, newIndex[old[next]] == nil { next += 1 }
        return CGFloat(next) * pitch + originDelta
    }

    /// 行が見えていた位置から確定した位置までの縦のずれ。
    func startOffset(ofRow row: Int) -> CGFloat { startTop(ofRow: row) - CGFloat(row) * pitch }

    /// 消えた行が閉じる先の上端。直前に残った行の下端で閉じる。
    func closeTop(ofOldRow row: Int) -> CGFloat {
        for previous in stride(from: row - 1, through: 0, by: -1) {
            if let index = newIndex[old[previous]] { return CGFloat(index + 1) * pitch }
        }
        return 0
    }
}

/// 行が開く・閉じる動きの最中の状態。一覧は先に確定しており、見えている行を見えていた位置から確定した位置へ滑らせる。
struct RowSlide {
    /// 確定した一覧の行ごとの、見えていた位置からのずれ。載っていない行は動かさない。
    let offsets: [Int: CGFloat]
    /// 重ねた姿が開き終えるまで隠す行。
    let hidden: Set<Int>
    let until: ContinuousClock.Instant
    let duration: Duration
}

/// 行が開く・閉じる間に重ねる、行の姿。当たり判定を持たない。
/// 中身は上端に留め、高さを縮めると下から切れ、広げると上から見えてくる。
final class RowGhostView: NSView {
    init(image: NSImage, frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizesSubviews = false
        let content = NSImageView(image: image)
        content.frame = NSRect(origin: .zero, size: image.size)
        content.imageScaling = .scaleAxesIndependently
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
