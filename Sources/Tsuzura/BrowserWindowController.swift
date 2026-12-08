import AppKit
import TsuzuraCore

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    fileprivate let workspace: PaneWorkspace
    var panes: [PaneController] { workspace.panes }
    var activePane: PaneController { workspace.activePane }
    var canClose: Bool { !activePane.operations.isReplayingHistory && !panes.contains(where: \.isOperating) }
    let preview: PreviewController
    fileprivate let keyWindowCheck: ((NSWindow) -> Bool)?
    private let defaults: UserDefaults
    private let hiddenKey = "previewHidden"
    private let split = NSSplitView()
    private var previewFraction: CGFloat = 0.4

    init(pane: PaneController, defaults: UserDefaults = .standard, preview: PreviewController = PreviewController(),
         keyWindowCheck: ((NSWindow) -> Bool)? = nil) {
        self.preview = preview
        self.defaults = defaults
        self.keyWindowCheck = keyWindowCheck
        workspace = PaneWorkspace(pane: pane)
        let window = BrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 488),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.delegate = self
        window.title = "TSUZURA"
        window.contentMinSize = NSSize(width: 420, height: 200)
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        window.contentView = split
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 780, height: 520)), display: false)
        workspace.frame = split.bounds
        split.addArrangedSubview(workspace)
        workspace.updatePreview = { [weak self] immediately in self?.updatePreview(immediately: immediately) }
        workspace.togglePreview = { [weak self] in self?.togglePreview() }
        workspace.didChangeLayout = { [weak self] in self?.updateMinimumSize() }
        if !defaults.bool(forKey: hiddenKey) { showPreview() }
        window.center()
        window.initialFirstResponder = pane.table
        _ = window.makeFirstResponder(pane.table)
        updatePreview()
    }

    private func updatePreview(immediately: Bool = false) {
        preview.update(split.arrangedSubviews.count == 2 ? activePane.previewEntry : nil, immediately: immediately)
    }

    private func showPreview() {
        preview.view.frame = split.bounds
        split.addArrangedSubview(preview.view)
        updateMinimumSize()
        split.setPosition(max(workspace.arrangement.minimum.width, split.bounds.width * (1 - previewFraction)), ofDividerAt: 0)
    }

    private func togglePreview() {
        let hide = split.arrangedSubviews.count == 2
        if hide {
            previewFraction = preview.view.frame.width / max(1, split.bounds.width)
            preview.view.removeFromSuperview()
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

    func windowWillClose(_ notification: Notification) {
        for pane in panes { pane.prepareForClose() }
        preview.update(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose }
}

private final class BrowserWindow: NSWindow {
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let browser = windowController as? BrowserWindowController, let target = responder as? NSView,
           browser.preview.isViewLoaded, target.isDescendant(of: browser.preview.view) { return false }
        return super.makeFirstResponder(responder)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let browser = windowController as? BrowserWindowController,
           browser.keyWindowCheck?(self) ?? isKeyWindow {
            let pane = browser.activePane
            let key = KeyStroke(event: event)
            if pane.awaitingLayoutKey { return pane.handle(key: key) }
            switch PaneKeys.interpret(key, after: [], mode: .navigation) {
            case .command(.enterPath), .command(.redo):
                if pane.handle(key: key) { return true }
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let browser = windowController as? BrowserWindowController {
            // ペインの外に出た候補は、hitTestで入力中のペインを維持しても通常のクリック配送では行が選択されない。
            if browser.activePane.chooseOverlappingCandidate(at: event.locationInWindow) { return }
            browser.workspace.focusPane(at: event.locationInWindow)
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

    private func handlePathKey(_ event: NSEvent, in pane: PaneController) -> Bool {
        guard event.modifierFlags.contains(.command), let key = KeyStroke(event: event),
              PaneKeys.interpret(key, after: [], mode: .navigation) == .command(.enterPath) else { return false }
        return pane.handle(key: key)
    }
}
