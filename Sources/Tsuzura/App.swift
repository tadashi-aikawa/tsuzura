import AppKit
import TsuzuraCore

@main
@MainActor
enum TsuzuraApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var browser: BrowserWindowController?
    private let lastDirectoryKey = "lastDirectoryPath"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mainMenu = NSMenu()
        let appMenu = NSMenu(title: "TSUZURA")
        appMenu.addItem(withTitle: "TSUZURAを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        appItem.submenu = appMenu
        NSApp.mainMenu = mainMenu

        let pane = PaneController(state: PaneState(
            lastDirectoryPath: UserDefaults.standard.string(forKey: lastDirectoryKey),
            home: FileManager.default.homeDirectoryForCurrentUser, fileSystem: LocalFileSystem { url in
                // Finderの「戻す」で元の場所へ戻せるよう、Finderと同じゴミ箱操作を使う。
                let moved = try await NSWorkspace.shared.recycle([url])
                guard let destination = moved.values.first else { throw CocoaError(.fileWriteUnknown) }
                return destination
            }
        ))
        browser = BrowserWindowController(pane: pane)
        browser?.showWindow(nil)
        NSApp.activate()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        browser?.panes.forEach { $0.applicationDidBecomeActive() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        PaneOperations.shared.isOperating ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 終了時点のアクティブな場所を復元する。遅れて終わった別ペインの読み込みでは上書きしない。
        if let pane = browser?.activePane {
            UserDefaults.standard.set(pane.directoryPath, forKey: lastDirectoryKey)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
