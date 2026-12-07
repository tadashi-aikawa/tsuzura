import AppKit
import TsuzuraCore

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    // ペインが増えても、各ペインがウィンドウ全体のイベントを横取りしないよう届け先をここで選ぶ。
    private(set) var panes: [PaneController]
    private(set) var activePane: PaneController
    var canClose: Bool { !activePane.operations.isUndoing && !panes.contains(where: \.isOperating) }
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
        panes = [pane]
        activePane = pane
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
        pane.view.frame = split.bounds
        split.addArrangedSubview(pane.view)
        if !defaults.bool(forKey: hiddenKey) { showPreview() }
        window.center()
        window.initialFirstResponder = pane.table
        _ = window.makeFirstResponder(pane.table)
        pane.cursorDidChange = { [weak self] in self?.updatePreview() }
        pane.togglePreview = { [weak self] in self?.togglePreview() }
        updatePreview()
    }

    private func updatePreview() {
        preview.update(split.arrangedSubviews.count == 2 ? activePane.previewEntry : nil)
    }

    private func showPreview() {
        preview.view.frame = split.bounds
        split.addArrangedSubview(preview.view)
        split.setPosition(split.bounds.width * (1 - previewFraction), ofDividerAt: 0)
    }

    private func togglePreview() {
        let hide = split.arrangedSubviews.count == 2
        if hide {
            previewFraction = preview.view.frame.width / max(1, split.bounds.width)
            preview.view.removeFromSuperview()
            split.adjustSubviews()
        } else {
            showPreview()
        }
        defaults.set(hide, forKey: hiddenKey)
        updatePreview()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 220 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { splitView.bounds.width - 140 }

    func windowWillClose(_ notification: Notification) {
        activePane.cursorDidChange = nil
        panes.forEach { $0.cancelRecentFileSearch() }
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
           browser.keyWindowCheck?(self) ?? isKeyWindow, handlePathKey(event, in: browser.activePane) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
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
