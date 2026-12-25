import AppKit
import TsuzuraCore

@main
@MainActor
enum TsuzuraApp {
    static func main() {
        NSWindow.allowsAutomaticWindowTabbing = false
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    static func applyAppearance(_ mode: TsuzuraConfig.Appearance) {
        NSApp.appearance = switch mode {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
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
    private var pendingOpen: ExternalOpenRequest?
    var runQuitAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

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
            let recentFileSearch = SpotlightRecentFiles(), descendantSearch = DescendantSearch()
            let browser = BrowserWindowController(defaults: defaults, home: home, warmUpPreviewOnFirstDraw: true) { saved in
                PaneController(state: PaneState(restoring: saved, home: home, fileSystem: fileSystem),
                               home: home, visitedFolders: visits, recentFileSearch: recentFileSearch,
                               descendantSearch: descendantSearch)
            }
            self.browser = browser
            let globalHotKey = GlobalHotKeyController(browser: browser)
            self.globalHotKey = globalHotKey
            browser.showWindow(nil)
            NSApp.activate()
            if let request = pendingOpen {
                pendingOpen = nil
                browser.open(request)
            }

            let config = await FileIO.run {
                Result { () throws(TsuzuraConfig.LoadError) in
                    try TsuzuraConfig.load(from: TsuzuraConfig.fileURL(in: home), home: home)
                }
            }
            switch config {
            case .success(let settings):
                TsuzuraApp.applyAppearance(settings.appearance)
                for pane in browser.panes { pane.grepCommand = settings.grepCommand }
                browser.activePane.operations.configureAutoFetch(settings.autoFetchFolders)
                browser.activePane.operations.gitRepositoryParents = settings.gitRepositoryParents
                GitAuthorImages.shared.configure(GitAuthorFaces(settings.gitAuthors))
                let errors = settings.errors.map(\.localizedDescription) + PaneFont.configure(settings.fonts)
                if !errors.isEmpty {
                    browser.activePane.setStatus(errors.joined(separator: "　"))
                }
                globalHotKey.configure(.success(settings.globalHotKey))
            case .failure(let error):
                browser.activePane.setStatus(error.localizedDescription)
            }
        }
    }

    /// `open -a TSUZURA <パス>` や `tsuzura://edit?path=<絶対パス>` で渡されたパスを開く。
    /// 複数なら読める先頭の1件だけを使う。
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let request = urls.lazy.compactMap(ExternalOpenRequest.init(url:)).first else { return }
        guard let browser else {
            pendingOpen = request
            return
        }
        browser.open(request)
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
        GitAuthorImages.shared.refresh()
    }

    func applicationDidResignActive(_ notification: Notification) {
        browser?.tabBar.cancelPress()
        browser?.panes.forEach { $0.cancelPendingKeys() }
        globalHotKey?.applicationDidResignActive()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        terminationReply { sender.reply(toApplicationShouldTerminate: $0) }
    }

    func terminationReply(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        let operations = browser?.activePane.operations ?? .shared
        guard !operations.isOperating else { return .terminateCancel }
        if let browser {
            if let panel = browser.panes.compactMap(\.commitPanel).first {
                let notice = "コミットメッセージを保存して閉じるか、:q! で破棄してください"
                if browser.activePane.commitPanel === panel { panel.failed(notice) }
                else { browser.activePane.setStatus(notice) }
                return .terminateCancel
            }
            guard !browser.panes.contains(where: \.savingEditor) else { return .terminateCancel }
            var documents = Set<ObjectIdentifier>()
            let dirty = browser.panes.filter { pane in
                guard pane.editorDirty, let editor = pane.fileEditor else { return false }
                return documents.insert(ObjectIdentifier(editor.document)).inserted
            }
            if !dirty.isEmpty {
                let alert = NSAlert()
                alert.messageText = "変更を保存して終了しますか？"
                alert.informativeText = dirty.compactMap { $0.fileEditor?.file.url.path }.joined(separator: "\n")
                alert.addButton(withTitle: "保存")
                alert.addButton(withTitle: "破棄")
                alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
                switch runQuitAlert(alert) {
                case .alertFirstButtonReturn:
                    Task {
                        for pane in dirty {
                            if !(await pane.saveBeforeQuit()) { reply(false); return }
                        }
                        await visitedFolders?.flush()
                        if !operations.isOperating && !browser.panes.contains(where: \.editorDirty) {
                            await operations.stopAutoFetch()
                        }
                        reply(!operations.isOperating && !browser.panes.contains(where: \.editorDirty))
                    }
                    return .terminateLater
                case .alertSecondButtonReturn: break
                default: return .terminateCancel
                }
            }
        }
        guard visitedFolders != nil || operations.isAutoFetching else { return .terminateNow }
        Task {
            await operations.stopAutoFetch()
            await visitedFolders?.flush()
            reply(true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        globalHotKey = nil
        browser?.saveWindowState()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
