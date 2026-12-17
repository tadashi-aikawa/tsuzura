import AppKit

/// Gitビューの初回の読み込み中に出す、つづらの中で雀が動く絵。
/// ロゴを奥・雀・手前の3枚に分けてあり(`scripts/make-loading.sh`)、雀だけを動かす。
/// 「視差効果を減らす」が有効なら止めたまま出す。
final class GitLoadingView: NSView {
    /// 絵の大きさ。層の画像は3倍の330×390 px。
    static let size = NSSize(width: 110, height: 130)
    /// 手前の縁の上端(元画像の585 px)の、絵の下端からの割合。雀はここを軸に伸び縮みする。
    /// 値は `scripts/make-loading.sh` の切り口と同じ。
    static let rim: CGFloat = 1 - (585 - 128) / 780

    nonisolated static func artworkURL(_ name: String) -> URL {
        // swift run・swift testではアプリバンドルを組み立てない。
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/\(name).webp")
        return Bundle.main.url(forResource: name, withExtension: "webp") ?? source
    }

    private nonisolated static func artwork(_ name: String) -> CGImage? {
        let url = artworkURL(name)
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(file, 0, nil)
    }

    static let layers = ["git-loading-back", "git-loading-sparrow", "git-loading-front"].map(artwork)
    static var hasArtwork: Bool { layers.allSatisfy { $0 != nil } }

    private let back = CALayer(), sparrow = CALayer(), front = CALayer()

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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // タブを開くときはウィンドウに入る前に読み込みが始まる。層のアニメーションは入ってから付ける。
        applyMotion()
    }

    private func applyMotion() {
        guard window != nil, !isHidden, alphaValue > 0 else { return }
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

    /// 読み込みの終わり際に一瞬だけ現れるのを避けるため、開始と同時に出す。
    func show() {
        alphaValue = 1
        isHidden = false
        applyMotion()
    }

    func dismiss() {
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
        guard alphaValue == 0 else { return }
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
