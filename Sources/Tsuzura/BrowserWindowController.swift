import AppKit
import ImageIO
import TsuzuraCore

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    fileprivate let workspace: PaneWorkspace
    var panes: [PaneController] { workspace.panes }
    var activePane: PaneController { workspace.activePane }
    var hideApplication: (() -> Void)?
    let preview: PreviewController
    fileprivate let keyWindowCheck: ((NSWindow) -> Bool)?
    fileprivate let defaults: UserDefaults
    static let lastDirectoryKey = "lastDirectoryPath"
    static let windowSizeKey = "windowSize"
    private let hiddenKey = "previewHidden"
    private let split = NSSplitView()
    private var previewFraction: CGFloat = 0.4
    private var userWindowSize: NSSize?
    private var liveResizeStartSize: NSSize?

    init(pane: PaneController, defaults: UserDefaults = .standard, preview: PreviewController = PreviewController(),
         keyWindowCheck: ((NSWindow) -> Bool)? = nil, window: BrowserWindow = BrowserWindow(),
         startupVisibleFrame: NSRect? = nil) {
        self.preview = preview
        self.defaults = defaults
        self.keyWindowCheck = keyWindowCheck
        workspace = PaneWorkspace(pane: pane)
        super.init(window: window)
        window.delegate = self
        window.title = "TSUZURA"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = PaneStyle.list
        window.contentMinSize = NSSize(width: 420, height: 200)
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        let content = window.contentView!
        split.frame = content.bounds
        split.autoresizingMask = [.width, .height]
        content.addSubview(split)
        let sparrow = WindowSparrow()
        sparrow.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sparrow)
        NSLayoutConstraint.activate([
            sparrow.widthAnchor.constraint(equalToConstant: 18),
            sparrow.heightAnchor.constraint(equalTo: sparrow.widthAnchor),
            sparrow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            sparrow.centerYAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        ])
        workspace.frame = split.bounds
        split.addArrangedSubview(workspace)
        workspace.updatePreview = { [weak self] immediately in self?.updatePreview(immediately: immediately) }
        workspace.togglePreview = { [weak self] in self?.togglePreview() }
        workspace.didChangeLayout = { [weak self] in self?.updateMinimumSize() }
        workspace.hideApplication = { [weak self] in self?.hideApplication?() }
        if !defaults.bool(forKey: hiddenKey) { showPreview() }
        let minimum = minimumFrameSize(of: window)
        if let data = defaults.data(forKey: Self.windowSizeKey),
           let saved = try? JSONDecoder().decode(NSSize.self, from: data),
           saved.width.isFinite, saved.height.isFinite,
           saved.width >= minimum.width, saved.height >= minimum.height {
            userWindowSize = saved
        }
        positionWindow(in: startupVisibleFrame ?? (NSScreen.main ?? window.screen)?.visibleFrame)
        window.initialFirstResponder = pane.table
        _ = window.makeFirstResponder(pane.table)
        updatePreview()
    }

    private func updatePreview(immediately: Bool = false) {
        let visible = split.arrangedSubviews.count == 2
        preview.update(visible ? activePane.previewEntry : nil, immediately: immediately, folderSource: activePane.previewFolderSource)
    }

    func focusActivePaneTable() {
        window?.makeFirstResponder(activePane.table)
    }

    func saveWindowState() {
        // 隠したまま強制終了しても、アクティブなペインのフォルダを次回の起動で開けるようにする。
        defaults.set(activePane.directoryPath, forKey: Self.lastDirectoryKey)
        guard let userWindowSize, let data = try? JSONEncoder().encode(userWindowSize) else { return }
        defaults.set(data, forKey: Self.windowSizeKey)
    }

    private func minimumFrameSize(of window: NSWindow) -> NSSize {
        window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
    }

    func positionWindow(in visibleFrame: NSRect?) {
        guard let window else { return }
        // ディスプレイに合わせたサイズはその場で計算し、利用者が選んだサイズは次の表示に使う。
        let preferred = userWindowSize ?? BrowserWindow.defaultFrameSize
        let available = visibleFrame?.size ?? preferred
        let minimum = minimumFrameSize(of: window)
        let width = max(minimum.width, min(preferred.width, available.width))
        let height = max(minimum.height, min(preferred.height, available.height))
        let placement = visibleFrame ?? window.frame
        window.setFrame(NSRect(x: placement.midX - width / 2, y: placement.midY - height / 2,
                               width: width, height: height), display: false)
        if visibleFrame == nil { window.center() }
    }

    private func showPreview() {
        preview.view.frame = split.bounds
        split.addArrangedSubview(preview.view)
        workspace.reservesSparrowSpace = false
        updateMinimumSize()
        split.setPosition(max(workspace.arrangement.minimum.width, split.bounds.width * (1 - previewFraction)), ofDividerAt: 0)
    }

    private func togglePreview() {
        let hide = split.arrangedSubviews.count == 2
        if hide {
            previewFraction = preview.view.frame.width / max(1, split.bounds.width)
            preview.view.removeFromSuperview()
            workspace.reservesSparrowSpace = true
            split.adjustSubviews()
            updateMinimumSize()
        } else {
            showPreview()
        }
        defaults.set(hide, forKey: hiddenKey)
        updatePreview()
    }

    private func updateMinimumSize() {
        guard let window else { return }
        let panes = workspace.arrangement.minimum
        let previewWidth: CGFloat = split.arrangedSubviews.count == 2 ? 140 + split.dividerThickness : 0
        let minimum = NSSize(width: max(420, panes.width + previewWidth), height: max(200, panes.height))
        window.contentMinSize = minimum
        if split.bounds.width < minimum.width || split.bounds.height < minimum.height {
            window.setContentSize(NSSize(width: max(minimum.width, split.bounds.width), height: max(minimum.height, split.bounds.height)))
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(220, workspace.arrangement.minimum.width)
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { splitView.bounds.width - 140 }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard splitView.arrangedSubviews.count == 2 else {
            workspace.frame = splitView.bounds
            return
        }
        let available = splitView.bounds.width - splitView.dividerThickness
        let oldAvailable = oldSize.width - splitView.dividerThickness
        let fraction = oldAvailable > 0 ? workspace.frame.width / oldAvailable : 1 - previewFraction
        let width = max(workspace.arrangement.minimum.width, min(available - 140, round(available * fraction)))
        workspace.frame = NSRect(x: 0, y: 0, width: width, height: splitView.bounds.height)
        preview.view.frame = NSRect(x: width + splitView.dividerThickness, y: 0,
                                    width: max(0, available - width), height: splitView.bounds.height)
    }

    func windowDidResignKey(_ notification: Notification) { activePane.cancelPendingKeys() }

    func windowWillStartLiveResize(_ notification: Notification) {
        liveResizeStartSize = window?.frame.size
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        defer { liveResizeStartSize = nil }
        guard let window, let liveResizeStartSize, window.frame.size != liveResizeStartSize,
              !window.isZoomed, !window.styleMask.contains(.fullScreen) else { return }
        userWindowSize = window.frame.size
    }

    func windowDidEnterFullScreen(_ notification: Notification) { workspace.reservesWindowButtonSpace = false }
    func windowDidExitFullScreen(_ notification: Notification) { workspace.reservesWindowButtonSpace = true }

    func windowWillClose(_ notification: Notification) {
        for pane in panes { pane.prepareForClose() }
        preview.update(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideApplication?()
        return false
    }
}

final class WindowSparrow: NSImageView {
    private static let artwork: NSImage? = {
        // swift run・swift testではアプリバンドルを組み立てない。
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/tsuzura.png")
        let url = Bundle.main.url(forResource: "tsuzura", withExtension: "png") ?? source
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(file, 0, nil),
              let crop = image.cropping(to: CGRect(x: 300, y: 330, width: 360, height: 360)) else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: 18, height: 18))
    }()

    init() {
        super.init(frame: .zero)
        image = Self.artwork
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}

class BrowserWindow: NSWindow {
    static let defaultFrameSize = NSSize(width: 1120, height: 700)
    private var headerPress: (event: NSEvent, path: PathField?, movesWindow: Bool)?
    private weak var clickedPath: PathField?

    convenience init() {
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let frame = NSRect(origin: .zero, size: Self.defaultFrameSize)
        self.init(contentRect: Self.contentRect(forFrameRect: frame, styleMask: style),
                  styleMask: style, backing: .buffered, defer: false)
    }

    private func cancelPathClick() {
        headerPress = nil
        clickedPath = nil
    }

    override func resignKey() {
        cancelPathClick()
        super.resignKey()
    }

    override func close() {
        cancelPathClick()
        super.close()
    }

    override func performClose(_ sender: Any?) {
        guard let browser = windowController as? BrowserWindowController else {
            super.performClose(sender)
            return
        }
        // performClose の既定動作では、デリゲートが閉じる操作を止めると警告音が鳴る。
        cancelPathClick()
        browser.hideApplication?()
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let browser = windowController as? BrowserWindowController, let target = responder as? NSView,
           browser.preview.isViewLoaded, target.isDescendant(of: browser.preview.view) { return false }
        return super.makeFirstResponder(responder)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRepeatingQuitKey(event) { return true }
        if event.type == .keyDown { cancelPathClick() }
        if event.type == .keyDown, let browser = windowController as? BrowserWindowController,
           browser.keyWindowCheck?(self) ?? isKeyWindow {
            let pane = browser.activePane
            let key = KeyStroke(event: event)
            if pane.awaitingPrefixKey { return pane.handle(key: key) }
            switch PaneKeys.interpret(key, after: [], mode: .navigation) {
            case .command(.enterPath), .command(.redo):
                if pane.handle(key: key) { return true }
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if isRepeatingQuitKey(event) { return }
        if event.type == .leftMouseDragged, let press = headerPress {
            headerPress = nil
            if press.movesWindow { performDrag(with: press.event) }
            return
        }
        if event.type == .leftMouseUp, let press = headerPress {
            headerPress = nil
            if let path = press.path, path.bounds.contains(path.convert(event.locationInWindow, from: nil)) {
                path.beginEditing?()
                if press.movesWindow && path.isEditable { clickedPath = path }
            }
            return
        }
        if event.type == .keyDown { cancelPathClick() }
        if event.type == .leftMouseDown, let browser = windowController as? BrowserWindowController {
            let firstClick = clickedPath
            cancelPathClick()
            // ペインの外に出た候補は、hitTestで入力中のペインを維持しても通常のクリック配送では行が選択されない。
            if browser.activePane.chooseOverlappingCandidate(at: event.locationInWindow) { return }
            browser.workspace.focusPane(at: event.locationInWindow)
            let pane = browser.activePane
            let atTop = pane.view.frame.minY == browser.workspace.bounds.minY
            // 文字の1打目で開いた入力欄だけ、2打目をタイトルバーに返す。
            if atTop, event.clickCount == 2, let path = firstClick, path.isDescendant(of: pane.view),
               path.isEditable, path.currentEditor() === firstResponder,
               path.ring.bounds.contains(path.ring.convert(event.locationInWindow, from: nil)) {
                pane.cancelInput()
                _ = makeFirstResponder(pane.table)
                titleBarDoubleClick(using: browser.defaults)
                return
            }
            // タイトルバーに重なるとAppKitがmouseDownを先に扱う。信号ボタンと入力中のフィールドエディタは通常の配送へ戻す。
            let hit = contentView?.superview?.hitTest(event.locationInWindow)
            let path = hit as? PathField
            if hit is PathHeader || path?.isEditable == false {
                if atTop && event.clickCount == 2 { titleBarDoubleClick(using: browser.defaults) }
                else { headerPress = (event, path, atTop) }
                return
            }
        }
        guard event.type == .keyDown, let browser = windowController as? BrowserWindowController else {
            super.sendEvent(event)
            return
        }
        let pane = browser.activePane
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            // ⌘L 以外はフィールドエディタの入力コンテキストへ元のイベントを渡す。
            if !handlePathKey(event, in: pane) { editor.keyDown(with: event) }
        } else if !pane.handle(key: KeyStroke(event: event)) {
            super.sendEvent(event)
        }
    }

    private func isRepeatingQuitKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.isARepeat,
              let browser = windowController as? BrowserWindowController,
              (firstResponder as? NSTextView)?.isFieldEditor != true else { return false }
        return PaneKeys.interpret(KeyStroke(event: event), after: [], mode: browser.activePane.inputMode)
            == .command(.closeOrHide)
    }

    private func titleBarDoubleClick(using defaults: UserDefaults) {
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: performZoom(nil)
        }
    }

    private func handlePathKey(_ event: NSEvent, in pane: PaneController) -> Bool {
        guard event.modifierFlags.contains(.command), let key = KeyStroke(event: event),
              PaneKeys.interpret(key, after: [], mode: .navigation) == .command(.enterPath) else { return false }
        return pane.handle(key: key)
    }
}
