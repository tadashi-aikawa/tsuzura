import AppKit

/// つづらの縁で切れた雀の絵を、縁を軸に伸び縮みさせる。座標は下からの高さ。
final class GitPushArtwork: NSView {
    private let stage = CALayer()
    private let bird = CALayer()
    private let ball = CALayer()
    private let check = CAShapeLayer()
    private let ring = CALayer()
    private var motionObserver: NSObjectProtocol?
    private(set) var succeeded = false
    var drawingCheck: Bool { check.animation(forKey: "strokeEnd") != nil }

    init() {
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.addSublayer(stage)
        stage.bounds = CGRect(x: 0, y: 0, width: 110, height: 220)
        for (index, image) in GitLoadingView.layers.enumerated() {
            let part = index == 1 ? bird : CALayer()
            part.contents = image
            part.contentsScale = 3
            if part === bird { part.anchorPoint = CGPoint(x: 0.5, y: GitLoadingView.rim) }
            part.frame = CGRect(origin: .zero, size: GitLoadingView.size)
            stage.addSublayer(part)
        }
        for shape in [ball, ring] {
            shape.bounds = CGRect(x: 0, y: 0, width: 52, height: 52)
            shape.position = CGPoint(x: 55, y: 180)
            shape.cornerRadius = 26
            stage.addSublayer(shape)
        }
        ring.borderWidth = 2
        ring.opacity = 0
        check.frame = ball.bounds
        let tick = CGMutablePath()
        tick.move(to: CGPoint(x: 15, y: 25))
        tick.addLine(to: CGPoint(x: 23, y: 17))
        tick.addLine(to: CGPoint(x: 37, y: 33))
        check.path = tick
        check.strokeColor = NSColor.white.cgColor
        check.fillColor = nil
        check.lineWidth = 4
        check.lineCap = .round
        check.lineJoin = .round
        ball.addSublayer(check)
        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }

    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
        stage.setAffineTransform(CGAffineTransform(scaleX: bounds.height / 220, y: bounds.height / 220))
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() { update(celebrate: succeeded) }
    override func viewDidChangeEffectiveAppearance() { updateColors() }

    func start() {
        isHidden = false
        update()
    }

    func complete() {
        succeeded = true
        update(celebrate: true)
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ball.backgroundColor = (succeeded ? PaneStyle.cursor : PaneStyle.mode).cgColor
            ring.borderColor = PaneStyle.mode.cgColor
        }
    }

    private func update(celebrate: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for part in [bird, ball, check, ring] { part.removeAllAnimations() }
        check.isHidden = !succeeded
        updateColors()
        let size = succeeded ? 1.0 : 0.30
        ball.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
        guard window != nil, !isHidden, !RowFeedbackStyle.reducesMotion else { return }

        func animate(_ layer: CALayer, _ key: String, _ values: [Double], _ times: [NSNumber], _ duration: Double) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.keyTimes = times
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut),
                                               count: times.count - 1)
            animation.duration = duration
            if !succeeded { animation.repeatCount = .infinity }
            layer.add(animation, forKey: key)
        }
        if !succeeded {
            let beat: [NSNumber] = [0, 0.25, 0.35, 0.43, 0.55, 1]
            animate(bird, "transform.translation.y", [0, -20, -20, 0, 0, 0], beat, 1.2)
            animate(bird, "transform.scale.y", [1, 0.97, 0.97, 1.08, 1, 1], beat, 1.2)
            animate(ball, "position.y", [118, 118, 188, 196, 196], [0, 0.38, 0.70, 0.82, 1], 1.2)
            animate(ball, "opacity", [0, 0, 1, 1, 0, 0], [0, 0.38, 0.41, 0.70, 0.82, 1], 1.2)
        } else if celebrate {
            animate(bird, "transform.translation.y", [0, -20, 0, 0], [0, 0.2, 0.5, 1], 0.6)
            animate(bird, "transform.scale.y", [1, 0.97, 1.08, 1], [0, 0.2, 0.5, 1], 0.6)
            animate(ball, "position.y", [124, 124, 184, 180], [0, 0.25, 0.75, 1], 0.84)
            animate(ball, "transform.scale", [0.2, 0.2, 1.06, 1], [0, 0.25, 0.75, 1], 0.84)
            animate(ball, "opacity", [0, 0, 1], [0, 0.74, 1], 0.28)
            animate(check, "strokeEnd", [0, 0, 1], [0, 0.63, 1], 0.84)
            animate(ring, "transform.scale", [0.9, 0.9, 1.6], [0, 0.43, 1], 1.45)
            animate(ring, "opacity", [0, 0, 0.5, 0], [0, 0.43, 0.48, 1], 1.45)
        }
    }
}
