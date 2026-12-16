import AppKit

/// Gitビューの初回の読み込み中に出す、つづらの中で雀が動く絵。
/// ロゴを奥・雀・手前の3枚に分けてあり(`scripts/make-loading.sh`)、雀だけを動かす。
/// 速い読み込みでちらつかないよう、少し待ってから出す。「視差効果を減らす」が有効なら止めたまま出す。
final class GitLoadingView: NSView {
    /// 出すまで待つ時間。これより早く読み込めたら出さない。テストでは長くして、待つ間に出ていないことを確かめる。
    var delay: Duration = .milliseconds(250)
    /// 絵の大きさ。層の画像は3倍の330×390 px。
    static let size = NSSize(width: 110, height: 130)
    /// 手前の縁の上端(元画像の585 px)の、絵の下端からの割合。雀はここを軸に伸び縮みする。
    /// 値は `scripts/make-loading.sh` の切り口と同じ。
    private static let rim: CGFloat = 1 - (585 - 128) / 780

    private nonisolated static func artwork(_ name: String) -> CGImage? {
        // swift run・swift testではアプリバンドルを組み立てない。
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/\(name).webp")
        let url = Bundle.main.url(forResource: name, withExtension: "webp") ?? source
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(file, 0, nil)
    }

    private static let layers = ["git-loading-back", "git-loading-sparrow", "git-loading-front"].map(artwork)
    static var hasArtwork: Bool { layers.allSatisfy { $0 != nil } }

    private let back = CALayer(), sparrow = CALayer(), front = CALayer()
    private var pending: Task<Void, Never>?

    /// 出しているか、出す時刻を待っているか。
    var isActive: Bool { pending != nil || !isHidden }
    /// 雀が動いているか。
    var isHopping: Bool { sparrow.animation(forKey: "hop") != nil }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        // 層を置くので、ビューが作る層ではなく自分で持つ層にする。
        layer = CALayer()
        wantsLayer = true
        isHidden = true
        for (layer, image) in zip([back, sparrow, front], Self.layers) {
            layer.contents = image
            layer.contentsGravity = .resizeAspect
            layer.contentsScale = 3
            self.layer?.addSublayer(layer)
        }
        sparrow.anchorPoint = CGPoint(x: 0.5, y: Self.rim)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("コミットを取得中")
        // 出している間に「視差効果を減らす」を切り替えたら、止めるか動かし直す。
        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyMotion() }
        }
    }

    isolated deinit {
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
    }

    private var motionObserver: NSObjectProtocol?

    /// 出しているなら、今の「視差効果を減らす」に合わせて動かすか止める。
    func applyMotion() {
        guard !isHidden, pending == nil, alphaValue > 0 else { return }
        if RowFeedbackStyle.reducesMotion {
            sparrow.removeAnimation(forKey: "hop")
        } else if !isHopping {
            sparrow.add(Self.hopping(height: bounds.height), forKey: "hop")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [back, sparrow, front] { layer.bounds = bounds }
        back.position = CGPoint(x: bounds.midX, y: bounds.midY)
        front.position = back.position
        sparrow.position = CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * Self.rim)
        CATransaction.commit()
    }

    /// 待ってから出す。出していれば何もしない。
    func schedule() {
        guard pending == nil else { return }
        // 消えている途中なら、そのまま残す。
        guard isHidden else {
            alphaValue = 1
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: self?.delay ?? .zero)
            guard !Task.isCancelled, let self else { return }
            pending = nil
            alphaValue = 1
            isHidden = false
            applyMotion()        }
    }

    /// 待っている分を取り消し、出していれば消す。
    func dismiss() {
        pending?.cancel()
        pending = nil
        guard !isHidden else { return }
        if RowFeedbackStyle.reducesMotion {
            alphaValue = 0
            hideAfterFading()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.hideAfterFading() } })
    }

    // 消えている途中でまた出したら、消さずに残す。
    private func hideAfterFading() {
        guard alphaValue == 0, pending == nil else { return }
        isHidden = true
        sparrow.removeAllAnimations()
    }

    /// つづらへ引っ込んでから顔を出し、小さく弾んで首をかしげる。1.8秒で繰り返す。
    private static func hopping(height: CGFloat) -> CAAnimation {
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        let dip = CAKeyframeAnimation(keyPath: "transform.translation.y")
        dip.values = [0, -0.08, -0.08, 0, -0.025, 0, 0].map { $0 * height }
        dip.keyTimes = [0, 0.16, 0.28, 0.38, 0.47, 0.56, 1]
        dip.timingFunctions = Array(repeating: ease, count: 6)
        let stretch = CAKeyframeAnimation(keyPath: "transform.scale.y")
        stretch.values = [1, 0.97, 1.05, 1, 1]
        stretch.keyTimes = [0, 0.28, 0.38, 0.47, 1]
        stretch.timingFunctions = Array(repeating: ease, count: 4)
        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        // 傾けると胴の切り口の片側が縁から浮くので、浮いた隙間が見えない角度に収める。
        // keyTimes は1で終える。終えないと指定が無視される。
        tilt.values = [0, 0, 0.05, 0.05, -0.04, 0, 0]
        tilt.keyTimes = [0, 0.6, 0.68, 0.8, 0.88, 0.96, 1]
        tilt.timingFunctions = Array(repeating: ease, count: 6)
        let group = CAAnimationGroup()
        group.animations = [dip, stretch, tilt]
        group.duration = 1.8
        group.repeatCount = .infinity
        return group
    }
}
