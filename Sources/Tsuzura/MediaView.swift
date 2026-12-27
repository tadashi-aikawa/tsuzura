import AppKit
import AVKit
import QuickLookUI
import TsuzuraCore

/// 画像・動画・音声・3Dモデルを、ペインの一覧に重ねていっぱいに表示する。1つのファイルに1つ作り、使い回さない。
@MainActor
final class MediaView: NSView {
    let url: URL
    private let kind: MediaKind
    private let autoplay: Bool
    private let fileSystem: any FileSystem
    /// 入力途中のキー。`gx` と `gt` を一覧と同じ表で読む。
    var pendingKeys: [KeyStroke] = []
    /// 表示か再生に失敗した。
    var failed: (() -> Void)?
    /// 書き換えられたファイルを読み直す。前の表示の失敗は、もう当たらない。
    var willReload: (() -> Void)?
    private var player: AVPlayer?
    private var playerStatus: NSKeyValueObservation?
    private var quickLook: QLPreviewView?
    private var web: MediaWebView?
    private var shownVersion: Version?
    private var shownFile: FileReference?
    private var stopped = false

    private struct Version: Equatable {
        let modified: Date?
        let size: Int?

        init(_ url: URL) {
            // 同じURLの値はキャッシュされるので、作り直したURLから読む。
            let values = try? URL(filePath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            modified = values?.contentModificationDate
            size = values?.fileSize
        }
    }

    init(url: URL, kind: MediaKind, fileSystem: any FileSystem, autoplay: Bool = true) {
        self.autoplay = autoplay
        self.url = url
        self.kind = kind
        self.fileSystem = fileSystem
        super.init(frame: .zero)
        setAccessibilityLabel(url.lastPathComponent)
        NotificationCenter.default.addObserver(self, selector: #selector(pause), name: NSApplication.didHideNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.list.setFill()
        // macOSではdirtyRectがビューの外まで届くことがある。隣のペインやステータス行に重ねない。
        dirtyRect.intersection(bounds).fill()
    }

    /// 裏のタブでは鳴らし続けない。タブへ戻っても、再生は利用者が始める。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { pause() } else if shownVersion == nil { load(autoplay: autoplay) } else { reloadIfChanged() }
    }

    /// 表示中に書き換えられたファイルを読み直す。消えたファイルは、最後に読めた内容を残す。
    /// 裏のタブでは読み直さず、タブへ戻ったときに確かめる。止めていた動画と音声は、読み直しても鳴らさない。
    func reloadIfChanged() {
        guard window != nil, shownVersion != nil, Version(url) != shownVersion, fileSystem.isRegularFile(url) else { return }
        willReload?()
        load(autoplay: isPlaying)
    }

    /// 一覧の項目が、表示しているファイルそのものか。表示したときに調べられなかったファイルは、違うものとして扱う。
    /// ファイルIDを返さないボリュームでは、パスだけで決める。
    func shows(_ item: FileReference) -> Bool {
        guard let shownFile else { return false }
        guard let same = item.matchesFileIdentity(of: shownFile) else {
            return item.url.path.utf8.elementsEqual(url.path.utf8)
        }
        return same && item.url.path == url.path
    }

    private func load(autoplay: Bool) {
        guard !stopped else { return }
        unload()
        shownVersion = Version(url)
        shownFile = try? fileSystem.reference(at: url)
        switch kind {
        case .player:
            install(makePlayerView())
            if autoplay { player?.play() }
        case .quickLook:
            guard let view = QLPreviewView(frame: .zero, style: .normal) else { failed?(); return }
            view.shouldCloseWithWindow = false
            quickLook = view
            install(view)
            view.previewItem = url as NSURL
        case .webVideo, .webImage, .webModel:
            let content: MediaWebView.Content = kind == .webVideo ? .video : kind == .webImage ? .image : .model
            let view = MediaWebView(url: url, content: content, autoplay: autoplay, fileSystem: fileSystem)
            view.failed = { [weak self] in self?.failed?() }
            web = view
            install(view)
            view.start()
        }
    }

    private func makePlayerView() -> AVPlayerView {
        // ほかのアプリからも開けるので、動画のファイルから別のファイルや通信先をたどらせない。
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        playerStatus = item.observe(\.status) { [weak self, weak player] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                // 読み直す前の失敗が遅れて届いても、新しい表示の失敗にしない。
                guard let self, let player, self.player === player else { return }
                self.failed?()
            }
        }
        self.player = player
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    private func install(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor),
            child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.topAnchor.constraint(equalTo: topAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    var isPlaying: Bool { player.map { $0.rate != 0 } ?? false }

    /// 動画・音声・3Dモデルの動きを再生するか、一時停止する。画像では何もしない。
    func togglePlayback() {
        if let player {
            if player.rate != 0 { player.pause(); return }
            // 最後まで再生したあとは、先頭から再生する。
            if let item = player.currentItem, item.duration.isNumeric, item.currentTime() >= item.duration { player.seek(to: .zero) }
            player.play()
        }
        web?.togglePlayback()
    }

    @objc private func pause() {
        player?.pause()
        web?.pause()
    }

    private func unload() {
        playerStatus = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        quickLook?.close()
        quickLook = nil
        web?.stop()
        web = nil
        for view in subviews { view.removeFromSuperview() }
    }

    /// 表示を終える。このあとは読み直さない。
    func stop() {
        stopped = true
        failed = nil
        unload()
    }
}
