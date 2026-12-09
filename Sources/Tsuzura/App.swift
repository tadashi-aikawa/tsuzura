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

    static func makeMainMenu(windowMenu: NSMenu = NSMenu(title: "ウィンドウ")) -> NSMenu {
        let mainMenu = NSMenu()
        let appMenu = NSMenu(title: "TSUZURA")
        appMenu.addItem(withTitle: "TSUZURAを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        appItem.submenu = appMenu

        let fileMenu = NSMenu(title: "ファイル")
        fileMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        fileItem.submenu = fileMenu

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

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        windowItem.submenu = windowMenu
        return mainMenu
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var browser: BrowserWindowController?
    private var globalHotKey: GlobalHotKeyController?
    private var visitedFolders: VisitedFolderStore?
    /// ウィンドウを作る前に届いたパス。作ったあとに操作中のペインで開く。
    private var pendingOpenPath: String?

    init(browser: BrowserWindowController? = nil, globalHotKey: GlobalHotKeyController? = nil) {
        self.browser = browser
        self.globalHotKey = globalHotKey
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let windowMenu = NSMenu(title: "ウィンドウ")
        NSApp.mainMenu = TsuzuraApp.makeMainMenu(windowMenu: windowMenu)
        NSApp.windowsMenu = windowMenu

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
            let pane = PaneController(state: PaneState(lastDirectoryPath: defaults.string(forKey: BrowserWindowController.lastDirectoryKey),
                                                       home: home, fileSystem: fileSystem),
                                      home: home, visitedFolders: visits)
            let browser = BrowserWindowController(pane: pane)
            self.browser = browser
            let globalHotKey = GlobalHotKeyController(browser: browser)
            self.globalHotKey = globalHotKey
            browser.showWindow(nil)
            NSApp.activate()
            if let path = pendingOpenPath {
                pendingOpenPath = nil
                browser.activePane.open(path: path)
            }

            let config = await FileIO.run {
                Result { () throws(TsuzuraConfig.LoadError) in
                    try TsuzuraConfig.load(from: TsuzuraConfig.fileURL(in: home), home: home)
                }
            }
            globalHotKey.configure(config.map(\.globalHotKey))
        }
    }

    /// `open -a TSUZURA <パス>` などで渡されたパスを、操作中のペインで開く。複数なら先頭の1件だけを使う。
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: \.isFileURL) else { return }
        let path = url.path(percentEncoded: false)
        guard let browser else {
            pendingOpenPath = path
            return
        }
        browser.activePane.open(path: path)
        globalHotKey?.showWindowIfNeeded()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let globalHotKey else { return true }
        globalHotKey.showWindowIfNeeded()
        return false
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
        let operations = browser?.activePane.operations ?? .shared
        guard !operations.isOperating else { return .terminateCancel }
        guard let visitedFolders else { return .terminateNow }
        Task {
            await visitedFolders.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        globalHotKey = nil
        browser?.saveWindowState()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
