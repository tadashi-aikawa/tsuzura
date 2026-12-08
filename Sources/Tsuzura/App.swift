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

    static func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appMenu = NSMenu(title: "TSUZURA")
        appMenu.addItem(withTitle: "TSUZURAを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        appItem.submenu = appMenu

        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消し", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "切り取り", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "貼り付け", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        editItem.submenu = editMenu
        return mainMenu
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var browser: BrowserWindowController?
    private var globalHotKey: GlobalHotKeyController?
    private var visitedFolders: VisitedFolderStore?
    private let lastDirectoryKey = "lastDirectoryPath"

    init(browser: BrowserWindowController? = nil) {
        self.browser = browser
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = TsuzuraApp.makeMainMenu()

        Task {
            let defaults = UserDefaults.standard
            let visits = await VisitedFolderStore.load(defaults: defaults)
            visitedFolders = visits
            let home = FileManager.default.homeDirectoryForCurrentUser
            let fileSystem = LocalFileSystem { url in
                // Finderの「戻す」で元の場所へ戻せるよう、Finderと同じゴミ箱操作を使う。
                let moved = try await NSWorkspace.shared.recycle([url])
                guard let destination = moved.values.first else { throw CocoaError(.fileWriteUnknown) }
                return destination
            }
            let pane = PaneController(state: PaneState(lastDirectoryPath: defaults.string(forKey: lastDirectoryKey),
                                                       home: home, fileSystem: fileSystem),
                                      home: home, visitedFolders: visits, terminate: { NSApp.terminate(nil) })
            let browser = BrowserWindowController(pane: pane)
            self.browser = browser
            browser.showWindow(nil)
            NSApp.activate()

            let config = await FileIO.run {
                Result { () throws(TsuzuraConfig.LoadError) in
                    try TsuzuraConfig.load(from: TsuzuraConfig.fileURL(in: home), home: home)
                }
            }
            globalHotKey = GlobalHotKeyController(browser: browser, configuration: config.map(\.globalHotKey))
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        globalHotKey?.applicationDidBecomeActive()
        browser?.panes.forEach { $0.applicationDidBecomeActive() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        browser?.panes.forEach { $0.cancelPendingKeys() }
        globalHotKey?.applicationDidResignActive()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !PaneOperations.shared.isOperating else { return .terminateCancel }
        guard let visitedFolders else { return .terminateNow }
        Task {
            await visitedFolders.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        globalHotKey = nil
        // 終了時点のアクティブな場所を復元する。遅れて終わった別ペインの読み込みでは上書きしない。
        if let pane = browser?.activePane {
            UserDefaults.standard.set(pane.directoryPath, forKey: lastDirectoryKey)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
