import AppKit
import TsuzuraCore

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    // ペインが増えても、各ペインがウィンドウ全体のイベントを横取りしないよう届け先をここで選ぶ。
    private(set) var panes: [PaneController]
    private(set) var activePane: PaneController
    var canClose: Bool { !panes.contains(where: \.isOperating) }

    init(pane: PaneController) {
        panes = [pane]
        activePane = pane
        let window = BrowserWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.delegate = self
        window.title = "TSUZURA"
        window.contentMinSize = NSSize(width: 420, height: 200)
        window.contentViewController = pane
        // contentViewControllerを入れるとビューの初期サイズが採用されるため、外寸はここで決める。
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 780, height: 520)), display: false)
        window.center()
        window.initialFirstResponder = pane.table
        window.makeFirstResponder(pane.table)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose }
}

private final class BrowserWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           let browser = windowController as? BrowserWindowController,
           browser.activePane.handle(key: KeyStroke(event: event)) {
            return
        }
        super.sendEvent(event)
    }
}
