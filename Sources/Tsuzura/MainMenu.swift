import AppKit
import TsuzuraCore

/// ウィンドウが処理しなかったキーにだけ使う。クリック用のVim操作を⌘の打鍵で呼ばない。
final class MainMenu: NSMenu {
    let responderActions = NSMenu()
    var settingsAction: (@MainActor () -> MenuAction)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // AppKitはメインスレッドで同期的に問い合わせる。NSMenuの宣言にはMainActorが付いていない。
        let code = event.keyCode, flags = event.modifierFlags
        let key = MainActor.assumeIsolated { KeyStroke(keyCode: code, flags: flags) }
        // AppKitは無効な項目のキーも消費する。初めてメニューを開く前も同じ条件で判定する。
        if key == KeyStroke(",", modifiers: .command), let settingsAction {
            if event.isARepeat { return true }
            return MainActor.assumeIsolated {
                let action = settingsAction()
                guard action.enabled else { return false }
                action.run()
                return true
            }
        }
        if key?.modifiers == .command, let key, ["a", "c", "x", "v", "z", "w"].contains(key.key) {
            return responderActions.performKeyEquivalent(with: event)
        }
        // 一覧とタブのキーはBrowserWindowが先に判定する。対象外なら入力欄やkeyDownへ残す。
        if TabCommand.shortcut(key) != nil { return false }
        if case .command = PaneKeys.interpret(key, after: [], mode: .navigation) { return false }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor struct MenuAction {
    let keys: ListShortcut
    let enabled: Bool
    let checked: Bool
    let target: PaneController.MenuTarget?
    let selector: Selector?
    let run: @MainActor () -> Void

    init(_ keys: ListShortcut = .none, enabled: Bool = true, checked: Bool = false,
         selector: Selector? = nil, target: PaneController.MenuTarget? = nil, run: @escaping @MainActor () -> Void = {}) {
        self.keys = keys
        self.enabled = enabled
        self.checked = checked
        self.target = target
        self.selector = selector
        self.run = run
    }

    static var unavailable: Self { Self(enabled: false) }
}

extension TsuzuraApp {
    static func makeMainMenu(windowMenu: ShortcutMenu = ShortcutMenu(title: "ウィンドウ"),
                             help: ShortcutMenu = ShortcutMenu(title: "ヘルプ"),
                             browser: @escaping @MainActor () -> BrowserWindowController? = {
                                 NSApp.keyWindow?.windowController as? BrowserWindowController
                             },
                             applicationBrowser: (@MainActor () -> BrowserWindowController?)? = nil,
                             openGuide: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) -> MainMenu {
        let main = MainMenu()
        let app = ShortcutMenu(title: "TSUZURA")
        let file = ShortcutMenu(title: "ファイル")
        let edit = ShortcutMenu(title: "編集")
        let view = ShortcutMenu(title: "表示")
        let move = ShortcutMenu(title: "移動")
        for menu in [app, file, edit, view, move, windowMenu, help] {
            menu.autoenablesItems = true
            main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
        }

        func add(_ menu: ShortcutMenu, _ title: String, standard: MenuAction? = nil,
                 action: @escaping @MainActor (BrowserWindowController) -> MenuAction) {
            if let standard, let selector = standard.selector {
                main.responderActions.addItem(withTitle: title, action: selector, keyEquivalent: standard.keys.key)
            }
            let current = { @MainActor in
                guard let browser = browser() else { return standard ?? MenuAction.unavailable }
                guard browser.canUseMainMenu else { return MenuAction.unavailable }
                return action(browser)
            }
            menu.addDynamicCommand(title, current: current)
        }

        app.addItem(withTitle: "TSUZURAについて", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                    keyEquivalent: "")
        app.addItem(.separator())
        let settings = { @MainActor () -> MenuAction in
            guard let browser = browser(), browser.canUseMainMenu, browser.activePane.canOpenSettings else {
                return .unavailable
            }
            return MenuAction(ListShortcut("", ",")) { browser.activePane.openSettings() }
        }
        main.settingsAction = settings
        app.addDynamicCommand("設定ファイルを開く", current: settings)
        app.addItem(.separator())
        app.addCommand("TSUZURAを隠す", keyEquivalent: "h") {
            if let hide = (applicationBrowser ?? browser)()?.hideApplication { hide() }
            else { NSApp.hide(nil) }
        }
        app.addItem(withTitle: "ほかを隠す", action: #selector(NSApplication.hideOtherApplications(_:)),
                    keyEquivalent: "h").keyEquivalentModifierMask = [.option, .command]
        app.addItem(withTitle: "すべてを表示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "TSUZURAを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        func listing(_ menu: ShortcutMenu, _ title: String, _ keys: ListShortcut, _ command: PaneCommand) {
            add(menu, title) { $0.listAction(keys, command) }
        }
        add(file, "新しいタブ") { $0.tabAction(.new) }
        add(file, "閉じたタブを開き直す") { $0.tabAction(.reopen) }
        listing(file, "新規作成", .create, .create)
        listing(file, "新規フォルダ", .folder, .createFolder)
        file.addItem(.separator())
        listing(file, "開く", .open, .open)
        listing(file, "右に開く", .right, .openInSplit(.columns))
        listing(file, "下に開く", .down, .openInSplit(.rows))
        listing(file, "既定のアプリで開く", .external, .openExternally)
        file.addItem(.separator())
        listing(file, "名前を変更", .rename, .rename)
        listing(file, "ゴミ箱に入れる", .trash, .trash)
        file.addItem(.separator())
        add(file, EditorMenuCommand.save.rawValue) { $0.editorAction(.save) }
        add(file, "閉じる", standard: MenuAction(ListShortcut("", TabShortcut.closeEquivalent),
                                               selector: #selector(NSWindow.performClose(_:)))) { $0.tabAction(.close) }

        // WebKitの応答が来るまでコピーを無効にする。別の文書や前回のメニューの応答は使わない。
        var request = 0
        weak var selectedView: GitView?
        var selectedDocument: Int?
        edit.beforeUpdate = { menu in
            request += 1
            selectedView = nil
            guard let browser = browser(), browser.canUseMainMenu, browser.acceptsPaneMenu,
                  let git = browser.activePane.gitView, git.acceptsMenu else { return }
            let document = git.state.document
            _ = git.readSelection { [weak menu, weak git, expected = request] _ in
                guard let git, request == expected, git.state.document == document else { return }
                selectedView = git
                selectedDocument = document
                if let menu, let copy = menu.item(withTitle: EditorMenuCommand.copy.rawValue) {
                    copy.isEnabled = menu.validateMenuItem(copy)
                }
            }
        }
        func editing(_ title: String, _ keys: ListShortcut, _ command: PaneCommand, _ selector: Selector?,
                     _ editorCommand: EditorMenuCommand?) {
            let standard = selector.map { MenuAction(ListShortcut("", keys.key), selector: $0) }
            add(edit, title, standard: standard) { browser in
                let pane = browser.activePane
                if (browser.window?.firstResponder as? NSTextView)?.isFieldEditor == true || pane.commitPanel != nil {
                    if command == .redo { return MenuAction(selector: Selector(("redo:"))) }
                    return standard ?? .unavailable
                }
                if pane.fileEditor?.model.mode == .insert {
                    guard browser.acceptsPaneMenu, !pane.savingEditor,
                          command != .undo, command != .redo else { return .unavailable }
                    return standard ?? .unavailable
                }
                if pane.fileEditor != nil { return editorCommand.map(browser.editorAction) ?? .unavailable }
                if let git = pane.gitView, command == .copy, browser.acceptsPaneMenu,
                   !pane.hasPendingMenuKeys, git.acceptsMenu {
                    let selected = selectedView === git && selectedDocument == git.state.document
                    return MenuAction(ListShortcut("", GitShortcut.copy), enabled: git.canCopyDiffSelection(selected)) {
                        git.performClick(.copySelection)
                    }
                }
                return browser.listAction(keys, command)
            }
        }
        editing("取り消し", .undo, .undo, Selector(("undo:")), .undo)
        editing("やり直し", .redo, .redo, nil, .redo)
        edit.addItem(.separator())
        editing("切り取り", .cut, .cut, #selector(NSText.cut(_:)), .cut)
        editing("コピー", .copy, .copy, #selector(NSText.copy(_:)), .copy)
        editing("貼り付け", .paste, .paste, #selector(NSText.paste(_:)), .paste)
        editing("すべてを選択", .selectAll, .selectAll, #selector(NSText.selectAll(_:)), nil)

        listing(view, "プレビューを表示", .preview, .togglePreview)
        listing(view, "隠しファイルを表示", .hidden, .toggleHidden)
        let sort = ShortcutMenu(title: "並べ替え")
        view.addCommand(sort.title, enabledWhen: {
            browser().map { $0.canUseMainMenu && $0.listAction(.standard, .sort(.standard)).enabled } ?? false
        }) {}.submenu = sort
        listing(sort, "標準", .standard, .sort(.standard))
        listing(sort, "更新の新しい順", .newest, .sort(.newestFirst))
        listing(sort, "更新の古い順", .oldest, .sort(.oldestFirst))
        view.addItem(.separator())
        add(view, "右に分割") { $0.layoutAction(LayoutShortcut.right, axis: .columns) }
        add(view, "下に分割") { $0.layoutAction(LayoutShortcut.down, axis: .rows) }
        add(view, "ペインを閉じる") { $0.layoutAction(LayoutShortcut.close, axis: nil) }
        view.addItem(.separator())
        listing(view, "Gitビュー", .git, .gitView)

        listing(move, "戻る", .back, .back)
        listing(move, "進む", .forward, .forward)
        listing(move, "親フォルダ", .parent, .parent)
        listing(move, "Gitのルート", .root, .gitRoot)
        move.addItem(.separator())
        listing(move, "パスを入力", .path, .enterPath)
        listing(move, "配下の名前を検索", .find, .findDescendants)
        listing(move, "全文を検索", .grep, .grep)
        listing(move, "以前のフォルダ", .visited, .visitFolder)
        listing(move, "最近開いたファイル", .history, .editorHistory)

        add(windowMenu, "次のタブ") { $0.tabAction(.next) }
        add(windowMenu, "前のタブ") { $0.tabAction(.previous) }
        add(help, EditorMenuCommand.keymap.rawValue) { $0.listAction(ListShortcut(EditorShortcut.keymap), .keymap) }
        help.addCommand("操作ガイド") {
            openGuide(URL(string: "https://github.com/tadashi-aikawa/tsuzura#操作ガイド")!)
        }
        for menu in [app, file, edit, view, sort, move, windowMenu, help] {
            for item in menu.items where !item.isSeparatorItem { item.image = nil }
        }
        return main
    }
}

private extension BrowserWindowController {
    var canUseMainMenu: Bool {
        guard let window = window as? BrowserWindow, window.keymap == nil, window.attachedSheet == nil,
              !NSApp.isHidden, !tabBar.isTrackingPress, activePane.operations.pasteDestination == nil else { return false }
        if let panel = activePane.commitPanel { return panel.acceptsEditorMenu }
        return activePane.acceptsGitMenu && activePane.pushPanel == nil
    }

    var acceptsPaneMenu: Bool {
        activePane.commitPanel == nil && !workspace.isJumping && !activePane.awaitingPrefixKey
            && activePane.inputMode == .navigation && !activePane.isChoosingLocation
            && (window?.firstResponder as? NSTextView)?.isFieldEditor != true
    }

    func tabAction(_ command: TabCommand) -> MenuAction {
        guard activePane.commitPanel == nil else { return .unavailable }
        let enabled = switch command {
        case .new: true
        case .reopen: canReopenTab
        case .close: canCloseCurrentTab
        default: hasOtherTabs
        }
        return MenuAction(tabShortcut(command), enabled: enabled) {
            if command == .close { self.window?.performClose(nil) }
            else { self.handleTab(command) }
        }
    }

    func layoutAction(_ key: String, axis: SplitAxis?) -> MenuAction {
        guard acceptsPaneMenu, activePane.gitView == nil else { return .unavailable }
        let reason = axis.map { workspace.splitRefusal($0) } ?? workspace.closeRefusal
        return MenuAction(ListShortcut(LayoutShortcut.hint(key)), enabled: reason == nil) {
            self.activePane.performMenuKeys([KeyStroke("w", modifiers: .control), KeyStroke(key)])
        }
    }

    func editorAction(_ command: EditorMenuCommand) -> MenuAction {
        guard acceptsPaneMenu, let editor = activePane.fileEditor, !activePane.savingEditor,
              editor.model.pending.isEmpty, !editor.textView.hasMarkedText(),
              let hint = command.shortcut(in: editor) else { return .unavailable }
        return MenuAction(hint, enabled: command.enabled(in: editor)) {
            command.perform(in: self.activePane, editor: editor)
        }
    }

    func listAction(_ keys: ListShortcut, _ command: PaneCommand) -> MenuAction {
        let pane = activePane
        guard acceptsPaneMenu, !pane.hasPendingMenuKeys else { return .unavailable }
        if let editor = pane.fileEditor {
            guard editor.model.mode == .normal, !pane.savingEditor else { return .unavailable }
            switch command {
            case .keymap: return editorAction(.keymap)
            case .back, .forward:
                return MenuAction(keys, enabled: pane.canTravelEditor(forward: command == .forward)) {
                    pane.performMenuKeys([KeyStroke(keys.key, modifiers: .command)])
                }
            case .findDescendants, .visitFolder, .editorHistory:
                let prefix = EditorShortcut.quickSwitch
                return MenuAction(ListShortcut("⌘" + prefix.uppercased() + " " + keys.vim)) {
                    pane.performMenuKeys([KeyStroke(prefix, modifiers: .command), KeyStroke(keys.vim)])
                }
            default: return .unavailable
            }
        }
        if let git = pane.gitView {
            guard git.acceptsMenu else { return .unavailable }
            let action: GitViewKeys.Command
            if command == .keymap { action = .keymap }
            else if let picker = QuickSwitch(KeyStroke(keys.vim)) { action = .quickSwitch(picker) }
            else { return .unavailable }
            let hint = command == .keymap ? keys : ListShortcut("⌘J " + keys.vim)
            return MenuAction(hint, enabled: pane.allowsGitCommand(action)) { git.performClick(action) }
        }
        // 読み取りエラーで表が隠れていても、履歴移動やパス入力などはキーと同じく受け付ける。
        guard pane.mediaView != nil || pane.acceptsListCommands else { return .unavailable }
        if pane.mediaView != nil && (command == .open || command == .togglePreview) { return .unavailable }
        var hint = keys
        if pane.isSelectingFiles {
            if command == .copy { hint = .copySelected }
            if command == .trash { hint = .trashSelected }
            if command == .gitView { hint = .none }
        }
        let checked = switch command {
        case .togglePreview: isPreviewVisible
        case .toggleHidden: pane.showsHiddenFiles
        case .sort(let order): pane.sortOrder == order
        default: false
        }
        let target: PaneController.MenuTarget? = switch command {
        case .open, .openInSplit, .openExternally, .rename, .trash, .copy, .cut: pane.menuTarget(includingRow: true)
        case .paste, .create, .createFolder: pane.menuTarget(includingRow: false)
        default: nil
        }
        return MenuAction(hint, enabled: pane.canChoose(command), checked: checked, target: target) {
            pane.performMenuCommand(command, preview: self.preview)
        }
    }
}

private extension PaneController {
    func performMenuKeys(_ keys: [KeyStroke]) {
        lastKeyWasRepeat = false
        defer { holdsLastKey = false }
        for key in keys { _ = handle(key: key) }
    }
}
