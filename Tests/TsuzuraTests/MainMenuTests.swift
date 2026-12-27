import AppKit
import ObjectiveC
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor private extension NSMenu {
    func opened(_ title: String) throws -> NSMenu {
        let menu = try #require(items.compactMap(\.submenu).first { $0.title == title })
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu
    }

    func command(_ title: String) throws -> NSMenuItem {
        try #require(item(withTitle: title))
    }
}

@MainActor private func installedMenu(_ browser: BrowserWindowController,
                                      _ test: @MainActor (MainMenu) async throws -> Void) async throws {
    let old = NSApp.mainMenu
    defer { NSApp.mainMenu = old }
    let menu = TsuzuraApp.makeMainMenu(browser: { [weak browser] in browser })
    NSApp.mainMenu = menu
    try await test(menu)
}

// NSTextViewの標準アクションが使うペーストボードだけを、同期処理の間だけ差し替える。
@MainActor func withMenuPasteboard(_ board: NSPasteboard, _ test: () throws -> Void) throws {
    let getter = try #require(class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)))
    let block: @convention(block) (AnyObject) -> NSPasteboard = { _ in board }
    let replacement = imp_implementationWithBlock(block)
    let original = method_setImplementation(getter, replacement)
    defer {
        method_setImplementation(getter, original)
        imp_removeBlock(replacement)
    }
    try #require(NSPasteboard.general === board)
    try test()
}

@MainActor private final class MenuResponder: NSObject {
    var received: String?
    @objc func performClose(_ sender: Any?) { received = "w" }
    @objc func undo(_ sender: Any?) { received = "z" }
    @objc func cut(_ sender: Any?) { received = "x" }
    @objc func copy(_ sender: Any?) { received = "c" }
    @objc func paste(_ sender: Any?) { received = "v" }
    @objc func selectAll(_ sender: Any?) { received = "a" }
    @objc func applicationCommand(_ sender: NSMenuItem) { received = sender.title }
}

@MainActor struct MainMenuTests {
    @Test func reopenTabFromFileMenuOnlyWithHistory() async throws {
        try await withBrowser { browser, window in
            try await installedMenu(browser) { main in
                let title = "閉じたタブを開き直す"
                #expect(try !main.opened("ファイル").command(title).isEnabled)
                try sendEditorKeys("tq", in: window)
                let menu = try main.opened("ファイル")
                let item = try menu.command(title)
                #expect(item.isEnabled && item.keyEquivalent == "t" && item.keyEquivalentModifierMask == [.command, .shift])
                menu.performActionForItem(at: menu.index(of: item))
                #expect(browser.panes.count == 2)
                #expect(try !main.opened("ファイル").command(title).isEnabled)
            }
        }
    }

    private let staleMenuMessage = "一覧の更新後にもう一度選んでください"

    // ウィンドウが処理しなかった場合を全組み合わせで再現する。実際の終了や他アプリの非表示は行わない。
    @Test(arguments: ["一覧", "ノーマル", "挿入", "ビジュアル", "コマンドライン", "Gitビュー",
                      "全面表示", "名前", "パス", "検索", "候補", "コミットメッセージ"])
    func menuLeavesWindowShortcutsAlone(_ scene: String) async throws {
        let responder = MenuResponder()
        try await withBrowser(keyWindowCheck: { _ in true }, hide: { responder.received = "hide" }) { browser, window in
            try await installedMenu(browser) { main in
                let pane = browser.activePane
                switch scene {
                case "ノーマル", "挿入", "ビジュアル", "コマンドライン":
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { pane.fileEditor != nil }
                    if scene == "挿入" { try sendEditorKeys("i", in: window) }
                    if scene == "ビジュアル" { try sendEditorKeys("v", in: window) }
                    if scene == "コマンドライン" { try sendEditorKeys(":", in: window) }
                case "Gitビュー", "コミットメッセージ":
                    let root = try repository(pane)
                    if scene == "コミットメッセージ" {
                        try Data("change".utf8).write(to: root.appending(path: "file.txt"))
                        try git(root, "add", "file.txt")
                    }
                    let gitView = try await openGraph(browser, window)
                    if scene == "コミットメッセージ" {
                        await gitView.diffLoading?.value
                        try sendEditorKeys("c", in: window)
                        try await waitFor { browser.activePane.commitPanel != nil }
                    }
                case "全面表示":
                    let url = try #require(pane.previewEntry?.url)
                    pane.showMedia(url, .webImage)
                case "名前", "パス", "検索":
                    try sendEditorKeys(scene == "名前" ? "c" : scene == "パス" ? "a" : "/", in: window)
                    try #require((window.firstResponder as? NSTextView)?.isFieldEditor == true)
                case "候補":
                    try sendEditorKeys("f", in: window)
                    try #require(pane.isChoosingLocation)
                default: break
                }
                for menu in main.items.compactMap(\.submenu) { _ = try main.opened(menu.title) }
                for item in main.responderActions.items { item.target = responder }
                let app = try main.opened("TSUZURA")
                let comma = try editorKeyEvent(",", .command, ",", in: window)
                #expect(!window.performKeyEquivalent(with: comma))
                let typing = ["名前", "パス", "検索", "候補", "コマンドライン", "コミットメッセージ"].contains(scene)
                #expect(try app.command("設定ファイルを開く").isEnabled == !typing)
                if typing {
                    #expect(try app.command("設定ファイルを開く").keyEquivalent.isEmpty)
                    #expect(!main.performKeyEquivalent(with: comma))
                }
                for name in ["TSUZURAを終了", "ほかを隠す"] {
                    let item = try app.command(name)
                    item.target = responder
                    item.action = #selector(MenuResponder.applicationCommand(_:))
                }
                @MainActor func expectDelivery(_ key: String, _ flags: NSEvent.ModifierFlags, _ expected: String?,
                                               code: UInt16? = nil) throws {
                    responder.received = nil
                    let layout = try #require(ASCIIKeyboardLayout())
                    let physical = try #require(code ?? layout.keyCode(for: key))
                    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                        charactersIgnoringModifiers: key, isARepeat: false, keyCode: physical))
                    #expect(main.performKeyEquivalent(with: event) == (expected != nil), "\(scene) \(key)")
                    #expect(responder.received == expected, "\(scene) \(key)")
                }
                for key in ["w", "z", "x", "c", "v", "a"] { try expectDelivery(key, .command, key) }
                for key in ["t", "s", "o", "i", "l", "j", "r", "d", "u"] { try expectDelivery(key, .command, nil) }
                for key in ["n", "z", "]", "["] { try expectDelivery(key, [.command, .shift], nil) }
                try expectDelivery("\r", [], nil, code: 36)
                try expectDelivery("\r", .command, nil, code: 36)
                try expectDelivery("\u{7f}", .command, nil, code: 51)
                try expectDelivery("\u{f705}", .function, nil, code: 120)
                try expectDelivery("h", .command, "hide")
                try expectDelivery("h", [.command, .option], "ほかを隠す")
                try expectDelivery("q", .command, "TSUZURAを終了")
                let file = try main.opened("ファイル")
                let edit = try main.opened("編集")
                let move = try main.opened("移動")
                switch scene {
                case "一覧":
                    #expect(window.performKeyEquivalent(with: try editorKeyEvent("s", .command, "s", in: window)))
                    try await waitFor { browser.panes.count == 2 && browser.activePane.fileEditor != nil }
                case "ノーマル":
                    #expect(window.performKeyEquivalent(with: try editorKeyEvent("j", .command, "j", in: window)))
                    #expect(pane.awaitingQuickSwitch)
                    #expect(try !main.opened("ファイル").command("保存").isEnabled)
                case "挿入":
                    #expect(try !move.command("戻る").isEnabled && !edit.command("取り消し").isEnabled)
                case "ビジュアル":
                    #expect(try edit.command("切り取り").attributedTitle?.string == "切り取り\td")
                    #expect(try edit.command("コピー").keyEquivalent.isEmpty)
                case "コマンドライン":
                    #expect(try file.command("閉じる").keyEquivalent.isEmpty)
                    #expect(try !edit.command("貼り付け").isEnabled)
                case "コミットメッセージ":
                    #expect(try edit.command("貼り付け").action == #selector(NSText.paste(_:)))
                    try sendEditorKeys("\u{1b}:q!\r", in: window)
                case "候補":
                    #expect(try !file.command("開く").isEnabled)
                    #expect(try edit.command("コピー").action == #selector(NSText.copy(_:)))
                case "Gitビュー":
                    #expect(try !file.command("開く").isEnabled && !file.command("名前を変更").isEnabled)
                    #expect(try !move.command("全文を検索").isEnabled)
                    #expect(try !edit.command("コピー").isEnabled)
                    for key in ["d", "u", "c"] {
                        #expect(window.performKeyEquivalent(with: try editorKeyEvent(key, .command, key, in: window)))
                    }
                    try main.opened("ヘルプ").choose("キーマップ")
                    #expect((window as? BrowserWindow)?.keymap != nil)
                case "全面表示":
                    #expect(try !file.command("開く").isEnabled)
                    try move.choose("戻る")
                    #expect(pane.mediaView == nil)
                case "名前", "パス", "検索":
                    let field = try #require(window.firstResponder as? NSTextView)
                    if field.string.isEmpty { field.insertText("text", replacementRange: field.selectedRange()) }
                    #expect(try !file.command("新規作成").isEnabled)
                    #expect(try edit.command("切り取り").action == #selector(NSText.cut(_:)))
                    let item = try #require(main.responderActions.items.first { $0.keyEquivalent == "a" })
                    item.target = field
                    field.setSelectedRange(NSRange(location: 0, length: 0))
                    let event = try editorKeyEvent("a", .command, "a", in: window)
                    #expect(window.performKeyEquivalent(with: event) || main.performKeyEquivalent(with: event))
                    #expect(field.selectedRange().length == field.string.utf16.count)
                default: break
                }
            }
        }
    }

    @Test(arguments: ["名前", "挿入"])
    func standardEditingUsesFirstResponder(_ scene: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            try await installedMenu(browser) { main in
                let pane = browser.activePane
                if scene == "挿入" {
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { pane.fileEditor != nil }
                    try sendEditorKeys("i", in: window)
                } else {
                    try sendEditorKeys("c", in: window)
                }
                let text = try #require(window.firstResponder as? NSTextView)
                try #require(scene == "挿入" ? text === pane.fileEditor?.textView : text.isFieldEditor)
                let original = text.string
                try withMenuPasteboard(board) {
                    let edit = try main.opened("編集")
                    // 非表示ウィンドウにはキーウィンドウが無いので、本物のファーストレスポンダーを明示する。
                    for menu in [edit, main.responderActions] {
                        for item in menu.items where ["a", "c", "x", "v"].contains(item.keyEquivalent) {
                            item.target = text
                        }
                    }
                    for keyboard in [false, true] {
                        @MainActor func perform(_ title: String, _ key: String) throws {
                            edit.update()
                            let item = try edit.command(title)
                            try #require(item.keyEquivalent == key && item.keyEquivalentModifierMask == .command)
                            if keyboard {
                                let event = try editorKeyEvent(key, .command, key, in: window)
                                try #require(window.performKeyEquivalent(with: event) || main.performKeyEquivalent(with: event))
                            } else {
                                try edit.choose(title)
                            }
                        }
                        text.setSelectedRange(NSRange(0..<0))
                        try perform("すべてを選択", "a")
                        #expect(text.selectedRange() == NSRange(0..<original.utf16.count))
                        board.clearContents()
                        try perform("コピー", "c")
                        #expect(board.string(forType: .string) == original && text.string == original)
                        board.clearContents()
                        try perform("切り取り", "x")
                        #expect(board.string(forType: .string) == original && text.string.isEmpty)
                        try perform("貼り付け", "v")
                        #expect(text.string == original)
                    }
                    if scene == "挿入" {
                        #expect(!text.allowsUndo && pane.fileEditor?.model.text == original)
                        for title in ["取り消し", "やり直し"] {
                            let item = try edit.command(title)
                            #expect(!item.isEnabled && item.keyEquivalent.isEmpty)
                        }
                        text.insertText("a", replacementRange: text.selectedRange())
                        let afterInsert = text.string
                        let undo = try #require(main.responderActions.item(withTitle: "取り消し"))
                        undo.target = window
                        for flags: NSEvent.ModifierFlags in [.command, [.command, .shift]] {
                            let event = try editorKeyEvent("z", flags, "z", in: window)
                            if !window.performKeyEquivalent(with: event) { _ = main.performKeyEquivalent(with: event) }
                            #expect(text.string == afterInsert)
                        }
                    }
                }
            }
        }
    }

    @Test(arguments: ["c", "d", "P"])
    func gitPanelsBlockStaleActionsAndOnlyCommitAllowsEditing(_ key: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
            let root = try repository(browser.activePane)
            if key == "P" {
                try git(root, "remote", "add", "origin", "git@fixture.invalid:repo")
                try git(root, "update-ref", "refs/remotes/origin/main", "HEAD~1")
                try git(root, "branch", "-q", "--set-upstream-to=origin/main")
            } else {
                try Data("changed\n".utf8).write(to: root.appending(path: "0.txt"))
                if key == "c" { try git(root, "add", "0.txt") }
            }
            let graph = try await openGraph(browser, window)
            await graph.diffLoading?.value
            let pane = browser.activePane
            try await installedMenu(browser) { main in
                if key == "d" {
                    try await graph.diff.runScript("""
                        const cells = document.querySelectorAll('.diff-line-content-raw, .diff-line-syntax-raw')
                        getSelection().selectAllChildren([...cells].find(cell => cell.textContent.trim() === 'changed'))
                        """, arguments: [:])
                    let edit = try main.opened("編集")
                    let copy = try edit.command("コピー")
                    try await waitFor { copy.isEnabled }
                    try edit.choose("コピー")
                    try await waitFor { board.string(forType: .string) == "changed" }
                }
                let file = try main.opened("ファイル")
                let newTab = try file.command("新しいタブ")
                try #require(newTab.isEnabled)
                try sendEditorKeys(key, in: window)
                try await waitFor { pane.commitPanel != nil || pane.confirmPanel != nil || pane.pushPanel?.phase == .confirming }
                file.performActionForItem(at: file.index(of: newTab))
                #expect(browser.activePane === pane)
                #expect(try !main.opened("ファイル").command("新しいタブ").isEnabled)
                #expect(try !main.opened("TSUZURA").command("設定ファイルを開く").isEnabled)
                #expect(try !main.opened("ヘルプ").command("キーマップ").isEnabled)
                let edit = try main.opened("編集")
                if key == "c" {
                    #expect(try edit.command("コピー").action == #selector(NSText.copy(_:)))
                    try sendEditorKeys("\u{1b}:q!\r", in: window)
                } else {
                    #expect(try !edit.command("コピー").isEnabled)
                    try sendEditorKeys("\u{1b}", in: window)
                }
            }
        }
    }

    @Test func equivalentsMatchPhysicalKeysAndCommands() async throws {
        try await withBrowser { browser, window in
            try await installedMenu(browser) { main in
                let layout = try #require(ASCIIKeyboardLayout())
                @MainActor func check(_ menu: NSMenu, _ title: String, _ char: String, _ command: PaneCommand? = nil,
                           glyph: Int? = nil, code: UInt16? = nil, flags: Int = 0) throws {
                    let item = try menu.command(title)
                    func ax(_ key: String) -> Any? {
                        item.accessibilityAttributeValue(.init(rawValue: "AXMenuItemCmd" + key))
                    }
                    #expect(ax("Glyph") as? Int == glyph, "\(title)")
                    #expect(ax("VirtualKey") as? UInt16 == code, "\(title)")
                    #expect(ax("Modifiers") as? Int == flags, "\(title)")
                    #expect(ax("Char") as? String == char, "\(title)")
                    let physical = try #require(code ?? layout.keyCode(for: char.lowercased()))
                    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: item.keyEquivalentModifierMask, timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: physical))
                    let key = KeyStroke(event: event)
                    if let command {
                        #expect(PaneKeys.interpret(key, after: [], mode: .navigation) == .command(command))
                    }
                    if title == "新しいタブ" { #expect(TabCommand.shortcut(key) == .new) }
                    if title == "次のタブ" { #expect(TabCommand.shortcut(key) == .next) }
                    if title == "前のタブ" { #expect(TabCommand.shortcut(key) == .previous) }
                }
                let app = try main.opened("TSUZURA")
                try check(app, "設定ファイルを開く", ",")
                try check(app, "TSUZURAを隠す", "H")
                try check(app, "ほかを隠す", "H", flags: 2)
                try check(app, "TSUZURAを終了", "Q")
                let file = try main.opened("ファイル")
                try check(file, "新しいタブ", "T")
                try check(file, "新規フォルダ", "N", .createFolder, flags: 1)
                let open = try file.command("開く")
                #expect(open.keyEquivalent.isEmpty && open.attributedTitle?.string == "開く\tl\t↩")
                try check(file, "右に開く", "\r", .openInSplit(.columns), glyph: 11, code: 36)
                try check(file, "下に開く", "S", .openInSplit(.rows))
                try check(file, "名前を変更", "\u{f705}", .rename, glyph: 112, code: 120, flags: 8)
                try check(file, "ゴミ箱に入れる", "\u{8}", .trash, glyph: 23, code: 51)
                try check(file, "閉じる", "W")
                let edit = try main.opened("編集")
                try check(edit, "取り消し", "Z", .undo)
                try check(edit, "やり直し", "Z", .redo, flags: 1)
                try check(edit, "切り取り", "X", .cut)
                try check(edit, "コピー", "C", .copy)
                try check(edit, "貼り付け", "V", .paste)
                try check(edit, "すべてを選択", "A", .selectAll)
                let move = try main.opened("移動")
                try check(move, "戻る", "O", .back)
                try check(move, "進む", "I", .forward)
                try check(move, "パスを入力", "L", .enterPath)
                let tabs = try main.opened("ウィンドウ")
                try check(tabs, "次のタブ", "]", flags: 1)
                try check(tabs, "前のタブ", "[", flags: 1)
                try sendEditorKeys("\r", in: window)
                try await waitFor { browser.activePane.fileEditor != nil }
                try check(main.opened("編集"), "やり直し", "R")
            }
        }
    }

    @Test func listChecksValidationAndHistoryFollowKeys() async throws {
        try await withTrashBrowser { browser, window, trash in
            try await installedMenu(browser) { main in
                let pane = browser.activePane
                let view = try main.opened("表示")
                let preview = try view.command("プレビューを表示")
                #expect(preview.state == .on)
                try view.choose("プレビューを表示")
                #expect(try main.opened("表示").command("プレビューを表示").state == .off)
                let sort = try view.opened("並べ替え")
                #expect(try sort.command("標準").state == .on)
                try sort.choose("更新の新しい順")
                #expect(try view.opened("並べ替え").command("更新の新しい順").state == .on)
                try view.choose("隠しファイルを表示")
                try await waitFor { !pane.isLoading }
                #expect(try main.opened("表示").command("隠しファイルを表示").state == .off)
                try sendEditorKeys("ggvj", in: window)
                try #require(try status(pane).hasPrefix("選択モード　2件"))
                #expect(try main.opened("編集").command("コピー").attributedTitle?.string == "コピー\ty")
                #expect(try !main.opened("表示").command("Gitビュー").isEnabled)
                let file = try main.opened("ファイル")
                #expect(try file.command("ゴミ箱に入れる").attributedTitle?.string == "ゴミ箱に入れる\td")
                try file.choose("ゴミ箱に入れる")
                try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 33 }
                try main.opened("編集").choose("取り消し")
                try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 35 }
                try main.opened("編集").choose("やり直し")
                try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 33 }
                #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 2)
                let create = try main.opened("ファイル").command("新規作成")
                pane.operations.reservePaste(in: pane)
                file.performActionForItem(at: file.index(of: create))
                #expect(pane.inputMode == .navigation && pane.operations.pasteDestination === pane)
                #expect(try !main.opened("ファイル").command("新しいタブ").isEnabled)
                pane.operations.cancelPaste()
                pane.reload()
                #expect(try !main.opened("ファイル").command("名前を変更").isEnabled)
                try await waitFor { !pane.isLoading }
                try main.opened("表示").choose("右に分割")
                #expect(browser.panes.count == 2)
                try main.opened("表示").choose("ペインを閉じる")
                #expect(browser.panes.count == 1)
                try main.opened("ヘルプ").choose("キーマップ")
                #expect((window as? BrowserWindow)?.keymap != nil)
                #expect(try !main.opened("編集").command("切り取り").isEnabled)
            }
        }
    }

    @Test func splitMenuKeepsTheEditedFileInBothPanes() async throws {
        try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
            try await installedMenu(browser) { main in
                let first = browser.activePane
                try sendEditorKeys("\r", in: window)
                try await waitFor { first.fileEditor != nil }
                try sendEditorKeys("lx", in: window)
                for title in ["右に分割", "下に分割"] {
                    try main.opened("表示").choose(title)
                    let second = browser.activePane
                    try #require(second !== first && second.editorDirty)
                    #expect(second.fileEditor?.model.text == "txt" && second.fileEditor?.model.cursor == 1)
                    #expect(window.firstResponder === second.fileEditor?.textView)
                    try main.opened("表示").choose("ペインを閉じる")
                    #expect(browser.activePane === first && browser.panes.count == 1 && first.editorDirty)
                }
            }
        }
    }

    @Test func editorCommandsFollowModeAndDoNotAcquireCommandKeys() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
            try await installedMenu(browser) { main in
                let pane = browser.activePane
                let file = try #require(pane.previewEntry?.url)
                try Data("10 hello".utf8).write(to: file)
                try main.opened("ファイル").choose("開く")
                try await waitFor { pane.fileEditor != nil }
                let editor = try #require(pane.fileEditor)
                let fileMenu = try main.opened("ファイル")
                #expect(try !main.opened("表示").command("並べ替え").isEnabled)
                #expect(try fileMenu.command("新しいタブ").attributedTitle?.string == "新しいタブ\t:tabnew")
                #expect(try !fileMenu.command("下に開く").isEnabled)
                #expect(try fileMenu.command("下に開く").keyEquivalent.isEmpty)
                #expect(try !fileMenu.command("保存").isEnabled)
                for (key, result) in [("a", "11 hello"), ("x", "10 hello")] {
                    let event = try editorKeyEvent(key, .command, key, in: window)
                    #expect(window.performKeyEquivalent(with: event) || main.performKeyEquivalent(with: event))
                    #expect(editor.model.text == result)
                }
                try main.opened("編集").choose("取り消し")
                #expect(editor.model.text == "11 hello")
                try main.opened("編集").choose("やり直し")
                #expect(editor.model.text == "10 hello")
                try sendEditorKeys("0vl", in: window)
                let edit = try main.opened("編集")
                #expect(try edit.command("切り取り").keyEquivalent.isEmpty)
                #expect(try edit.command("すべてを選択").keyEquivalent.isEmpty)
                try edit.choose("切り取り")
                #expect(editor.model.text == " hello")
                try main.opened("ファイル").choose("保存")
                try await waitFor { !pane.savingEditor }
                #expect(try String(contentsOf: file, encoding: .utf8) == " hello")
                try sendEditorKeys("i", in: window)
                #expect(try main.opened("ファイル").command("新しいタブ").attributedTitle?.string.contains(":tabnew") != true)
                try withMenuPasteboard(board) {
                    let menu = try main.opened("編集")
                    try menu.command("貼り付け").target = editor.textView
                    menu.update()
                    try menu.choose("貼り付け")
                }
                #expect(editor.model.text == "10 hello")
                try sendEditorKeys("\u{1b}:", in: window)
                #expect(try main.opened("ファイル").command("閉じる").keyEquivalent.isEmpty)
                #expect(window.performKeyEquivalent(with: try editorKeyEvent("w", .command, "w", in: window)))
                #expect(pane.fileEditor === editor && editor.model.pending.isEmpty)
            }
        }
    }

    @Test func unreadableFolderStillOffersNavigationAndHelp() async throws {
        try await withBrowser { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let denied = root.appending(component: "denied", directoryHint: .isDirectory)
            let manager = FileManager.default
            try manager.createDirectory(at: denied, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o300])
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
            pane.open(path: denied.path)
            try await waitFor { pane.directoryPath == denied.path && !pane.isLoading && pane.table.isHiddenOrHasHiddenAncestor }
            try #require(window.makeFirstResponder(nil))
            try await installedMenu(browser) { main in
                let file = try main.opened("ファイル")
                for name in ["開く", "名前を変更", "ゴミ箱に入れる"] {
                    #expect(try !file.command(name).isEnabled)
                }
                let move = try main.opened("移動")
                for name in ["戻る", "親フォルダ", "パスを入力", "以前のフォルダ"] {
                    #expect(try move.command(name).isEnabled)
                }
                try main.opened("ヘルプ").choose("キーマップ")
                #expect((window as? BrowserWindow)?.keymap != nil)
                try sendEditorKeys("\u{1b}", in: window)
                try main.opened("移動").choose("戻る")
                try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
            }
        }
    }

    @Test(arguments: ["フォルダ移動", "再読み込み", "カーソル移動", "範囲選択"])
    func staleRowActionsCannotReachAnotherFile(_ change: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withTrashBrowser(pasteboard: board) { browser, window, trash in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let folder = root.appending(component: "folder", directoryHint: .isDirectory)
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            let other = folder.appending(component: "other.txt")
            try Data("other".utf8).write(to: other)
            try await installedMenu(browser) { main in
                let file = try main.opened("ファイル")
                let edit = try main.opened("編集")
                let commands = try ["開く", "右に開く", "下に開く", "既定のアプリで開く", "名前を変更", "ゴミ箱に入れる"]
                    .map { try file.command($0) } + [edit.command("切り取り"), edit.command("コピー")]
                try #require(commands.allSatisfy { $0.isEnabled })
                let count = board.changeCount
                switch change {
                case "フォルダ移動":
                    pane.open(path: folder.path)
                    try await waitFor { !pane.isLoading && pane.previewEntry?.url == other }
                case "再読み込み":
                    pane.reload()
                    try await waitFor { !pane.isLoading }
                case "カーソル移動": try sendEditorKeys("j", in: window)
                default: try sendEditorKeys("v", in: window)
                }
                for item in commands {
                    let menu = try #require(item.menu as? ShortcutMenu)
                    pane.setStatus("")
                    #expect(!menu.validateMenuItem(item), "\(item.title)")
                    #expect(pane.statusMessage.isEmpty)
                    menu.performActionForItem(at: menu.index(of: item))
                    #expect(try status(pane).contains(staleMenuMessage))
                    #expect(!pane.isOperating && pane.fileRead == nil && pane.inputMode == .navigation)
                }
                #expect(browser.panes.count == 1 && board.changeCount == count)
                #expect(try manager.contentsOfDirectory(atPath: trash.path).isEmpty)
                #expect(manager.fileExists(atPath: other.path))
                #expect(try main.opened("ファイル").command("ゴミ箱に入れる").isEnabled)
            }
        }
    }

    @Test(arguments: ["フォルダ移動", "同じフォルダの別ペイン", "再読み込みとカーソル移動"])
    func folderActionsCheckOnlyPaneAndDirectory(_ change: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
            let source = browser.activePane
            let root = URL(filePath: source.directoryPath, directoryHint: .isDirectory)
            let sub = root.appending(component: "sub", directoryHint: .isDirectory)
            let manager = FileManager.default
            try #require(board.writeObjects([root.appending(component: "3.txt") as NSURL]))
            try await installedMenu(browser) { main in
                let file = try main.opened("ファイル")
                let edit = try main.opened("編集")
                let items = try [file.command("新規作成"), file.command("新規フォルダ"), edit.command("貼り付け")]
                try #require(items.allSatisfy { $0.isEnabled })
                switch change {
                case "フォルダ移動":
                    try manager.createDirectory(at: sub, withIntermediateDirectories: false)
                    source.open(path: sub.path)
                    try await waitFor { !source.isLoading && source.directoryPath == sub.path }
                case "同じフォルダの別ペイン":
                    browser.handleTab(.new)
                    try await waitFor { browser.activePane !== source && !browser.activePane.isLoading }
                    try #require(browser.activePane.directoryPath == root.path)
                default:
                    source.reload()
                    try await waitFor { !source.isLoading }
                    try sendEditorKeys("j", in: window)
                    for name in ["新規作成", "新規フォルダ"] {
                        try file.choose(name)
                        try #require(source.inputMode == .textEntry)
                        try send("\u{1b}", code: 53, to: window)
                        try await waitFor { !source.isLoading }
                    }
                    try edit.choose("貼り付け")
                    try await waitFor { !source.isOperating && !source.isLoading && source.table.numberOfRows == 36 }
                    #expect(manager.fileExists(atPath: root.appending(component: "3_2.txt").path))
                    return
                }
                let pane = browser.activePane
                for item in items {
                    let menu = try #require(item.menu as? ShortcutMenu)
                    pane.setStatus("")
                    #expect(!menu.validateMenuItem(item))
                    #expect(pane.statusMessage.isEmpty)
                    menu.performActionForItem(at: menu.index(of: item))
                    #expect(try status(pane).contains(staleMenuMessage))
                    #expect(!pane.isOperating && pane.inputMode == .navigation && pane.operations.pasteDestination == nil)
                }
                #expect(!manager.fileExists(atPath: sub.appending(component: "3.txt").path))
                #expect(!manager.fileExists(atPath: root.appending(component: "3_2.txt").path))
                #expect(try main.opened("編集").command("貼り付け").isEnabled)
            }
        }
    }

    @Test func directMenuActionsRequireAMatchingTarget() async throws {
        try await withTrashBrowser { browser, window, trash in
            weak var active: BrowserWindowController?
            let main = TsuzuraApp.makeMainMenu(browser: { active })
            let file = try #require(main.items.compactMap(\.submenu).first { $0.title == "ファイル" } as? ShortcutMenu)
            let item = try file.command("ゴミ箱に入れる")
            active = browser
            let pane = browser.activePane
            // 起動直後で控えが無い。検証を経ずにアクションが届いても実行しない。
            #expect(!file.validateMenuItem(item))
            item.isEnabled = true
            file.performActionForItem(at: file.index(of: item))
            #expect(!pane.isOperating && pane.statusMessage == staleMenuMessage)
            _ = try main.opened("ファイル")
            file.menuDidClose(file)
            try sendEditorKeys("j", in: window)
            _ = try main.opened("ヘルプ")
            #expect(!file.validateMenuItem(item))
            try file.choose(item.title)
            #expect(!pane.isOperating && pane.statusMessage == staleMenuMessage)
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
            // 同じ行に戻り、一覧の更新も無ければ控えと一致する。
            try sendEditorKeys("k", in: window)
            try #require(file.validateMenuItem(item))
            try file.choose(item.title)
            try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["0.txt"])
        }
    }

    @Test(arguments: ["一覧", "エディター"])
    func standardTitlesSurviveFieldEditorValidation(_ destination: String) async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            try await installedMenu(browser) { main in
                let pane = browser.activePane
                let names = ["取り消し", "やり直し", "切り取り", "コピー", "貼り付け", "すべてを選択"]
                let edit = try main.opened("編集")
                let items = try names.map { try edit.command($0) }
                let close = try main.opened("ファイル").command("閉じる")
                try sendEditorKeys("c", in: window)
                let field = try #require(window.firstResponder as? NSTextView)
                let original = field.string
                field.insertText("after", replacementRange: field.selectedRange())
                let changed = field.string
                try #require(original != changed)
                try withMenuPasteboard(board) {
                    _ = try main.opened("編集")
                    // 非表示ウィンドウでもAppKitに入力欄の項目を検証させる。
                    for item in items.prefix(2) { item.target = window }
                    for item in items.dropFirst(2) { item.target = field }
                    edit.update()
                    #expect(items.map(\.title) == names)
                    #expect(items[0].attributedTitle == nil && items[1].attributedTitle == nil)
                    try edit.choose("取り消し")
                    #expect(field.string == original)
                    edit.update()
                    try edit.choose("やり直し")
                    #expect(field.string == changed)
                    // OSの言語や検証結果によらず、標準アクションの項目名を固定する。
                    for item in items + [close] { item.title = "変更後" }
                    #expect(items.map(\.title) == names)
                    #expect(close.title == "閉じる")
                }
                try send("\u{1b}", code: 53, to: window)
                try await waitFor { !pane.isLoading }
                if destination == "エディター" {
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { pane.fileEditor != nil }
                }
                _ = try main.opened("編集")
                #expect(items.map(\.title) == names)
                #expect(try edit.command("取り消し").attributedTitle?.string == "取り消し\tu")
                #expect(try edit.command("やり直し").attributedTitle?.string == "やり直し\t⌃R")
                #expect(try main.opened("ファイル").command("閉じる") === close)
            }
        }
    }

    @Test(arguments: ["一覧", "ウィンドウ"])
    func staleTextHistoryCannotUndoOrRedoFiles(_ receiver: String) async throws {
        try await withTrashBrowser(keyWindowCheck: { _ in true }) { browser, window, _ in
            try await installedMenu(browser) { main in
                let pane = browser.activePane
                let url = try #require(pane.previewEntry?.url)
                try sendEditorKeys("dd", in: window)
                try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
                for redo in [false, true] {
                    try sendEditorKeys("c", in: window)
                    let edit = try main.opened("編集")
                    let item = try edit.command(redo ? "やり直し" : "取り消し")
                    try #require(item.action == NSSelectorFromString(redo ? "redo:" : "undo:"))
                    try send("\u{1b}", code: 53, to: window)
                    try await waitFor { !pane.isLoading }
                    try #require(pane.canPerformListEdit(redo ? .redo : .undo))
                    if receiver == "ウィンドウ" { try #require(window.makeFirstResponder(nil)) }
                    else { try #require(window.firstResponder === pane.table) }
                    let responder = try #require(window.firstResponder)
                    let selector = try #require(item.action)
                    item.isEnabled = true
                    pane.setStatus("")
                    // 表が引き受けないredo: はレスポンダーチェーンでウィンドウに届く。
                    try #require(responder.tryToPerform(selector, with: item))
                    #expect(pane.statusMessage == staleMenuMessage)
                    try #require(!pane.isOperating && FileManager.default.fileExists(atPath: url.path) == redo)
                    let event = try editorKeyEvent("z", redo ? [.command, .shift] : .command, redo ? "Z" : "z", in: window)
                    try #require(window.performKeyEquivalent(with: event))
                    try await waitFor { !pane.isOperating && !pane.isLoading }
                    #expect(FileManager.default.fileExists(atPath: url.path) != redo)
                    try #require(window.makeFirstResponder(pane.table))
                }
                for redo in [false, true] {
                    try main.opened("編集").choose(redo ? "やり直し" : "取り消し")
                    try await waitFor { !pane.isOperating && !pane.isLoading }
                    #expect(FileManager.default.fileExists(atPath: url.path) != redo)
                }
            }
        }
    }

    @Test func staleTextActionsCannotEditFilesThroughTheResponderChain() async throws {
        let board = NSPasteboard.withUniqueName()
        try await withBrowser(pasteboard: board) { browser, window in
            let pane = browser.activePane
            let url = try #require(pane.previewEntry?.url)
            try #require(board.writeObjects([url as NSURL]))
            let count = board.changeCount
            try await installedMenu(browser) { main in
                try sendEditorKeys("c", in: window)
                let edit = try main.opened("編集")
                try send("\u{1b}", code: 53, to: window)
                try await waitFor { !pane.isLoading }
                try #require(window.firstResponder === pane.table)
                for name in ["切り取り", "コピー", "貼り付け"] {
                    let item = try edit.command(name)
                    // 非表示ウィンドウで、入力欄から戻ったあとの送り先を明示する。
                    item.target = pane.table
                    item.isEnabled = true
                    pane.setStatus("")
                    edit.performActionForItem(at: edit.index(of: item))
                    #expect(pane.statusMessage == staleMenuMessage)
                    #expect(!pane.isOperating && board.changeCount == count)
                }
            }
        }
    }

    @Test(arguments: ["一覧", "エディター", "Gitビュー"])
    func settingsShortcutOpensOnceOutsideComposition(_ scene: String) async throws {
        try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
            let home = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
            let url = TsuzuraConfig.fileURL(in: home)
            try await installedMenu(browser) { main in
                let comma = try editorKeyEvent(",", .command, ",", in: window)
                if scene == "エディター" {
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { browser.activePane.fileEditor != nil }
                    let editor = try #require(browser.activePane.fileEditor)
                    try sendEditorKeys("i", in: window)
                    let text = editor.textView
                    text.setMarkedText("にほんg", selectedRange: NSRange(4..<4), replacementRange: text.selectedRange())
                    #expect(try !main.opened("TSUZURA").command("設定ファイルを開く").isEnabled)
                    #expect(!main.performKeyEquivalent(with: comma))
                    #expect(text.hasMarkedText() && browser.activePane.externalOpenTask == nil)
                    #expect(!FileManager.default.fileExists(atPath: url.path))
                    text.insertText("日本語", replacementRange: text.markedRange())
                } else if scene == "Gitビュー" {
                    _ = try repository(browser.activePane)
                    _ = try await openGraph(browser, window)
                }
                let source = browser.activePane, count = browser.panes.count
                #expect(!window.performKeyEquivalent(with: comma))
                try #require(main.performKeyEquivalent(with: comma))
                await source.externalOpenTask?.value
                try #require(browser.panes.count == count + 1 && browser.activePane.fileEditor?.displayURL == url)
                let settings = browser.activePane
                let held = try editorKeyEvent(",", .command, ",", isARepeat: true, in: window)
                for _ in 0..<5 {
                    #expect(main.performKeyEquivalent(with: held))
                    #expect(settings.externalOpenTask == nil)
                }
                #expect(browser.activePane === settings && browser.panes.count == count + 1)
            }
        }
    }

    @Test func settingsUseTemporaryHomeAndGuideUsesInjectedBrowser() async throws {
        var hidden = 0
        try await withBrowser(keyWindowCheck: { _ in true }, hide: { hidden += 1 }) { browser, window in
            let original = browser.activePane
            let home = URL(filePath: original.directoryPath, directoryHint: .isDirectory)
            let url = TsuzuraConfig.fileURL(in: home)
            var guide: URL?
            weak var active: BrowserWindowController?
            let menu = TsuzuraApp.makeMainMenu(browser: { active }, openGuide: { guide = $0 })
            let old = NSApp.mainMenu
            defer { NSApp.mainMenu = old }
            NSApp.mainMenu = menu
            #expect(try !menu.opened("ファイル").command("新しいタブ").isEnabled)
            #expect(try !menu.opened("TSUZURA").command("設定ファイルを開く").isEnabled)
            active = browser
            try menu.opened("ヘルプ").choose("操作ガイド")
            #expect(guide?.fragment?.removingPercentEncoding == "操作ガイド")
            #expect(guide?.host == "github.com" && guide?.path == "/tadashi-aikawa/tsuzura")
            let comma = try editorKeyEvent(",", .command, ",", in: window)
            #expect(!window.performKeyEquivalent(with: comma))
            #expect(menu.performKeyEquivalent(with: comma))
            try await waitFor { browser.activePane.fileEditor != nil }
            #expect(browser.activePane.fileEditor?.displayURL == url)
            let editor = try #require(browser.activePane.fileEditor)
            try sendEditorKeys("i#local\u{1b}", in: window)
            #expect(browser.panes.count == 2 && original.fileEditor == nil)
            #expect(try TsuzuraConfig.loadIfPresent(from: url, home: home) == nil)
            let settings = "[appearance]\nmode = \"light\"\n"
            try Data(settings.utf8).write(to: url)
            try menu.opened("TSUZURA").choose("設定ファイルを開く")
            try await waitFor { browser.panes.count == 3 }
            #expect(try String(contentsOf: url, encoding: .utf8) == settings)
            #expect(browser.activePane.fileEditor?.document === editor.document)
            #expect(browser.activePane.fileEditor?.model.text == "#local")
            try menu.opened("TSUZURA").choose("TSUZURAを隠す")
            #expect(hidden == 1)
        }
    }
}
