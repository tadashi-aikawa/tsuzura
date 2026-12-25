import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

extension MenuWindow {
    func rightClick(at point: NSPoint, control: Bool = false) throws {
        lastMenu = nil
        let event = try #require(NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown,
            location: point, modifierFlags: control ? .control : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        sendEvent(event)
    }

    func clickedMenu() async throws -> NSMenu {
        try await waitFor { self.lastMenu != nil }
        return try #require(lastMenu as? ShortcutMenu)
    }

    func expectNoMenu(sourceLocation: SourceLocation = #_sourceLocation) async {
        await menuPreparation?.value
        // 表示を予約したブロックまで実行してから、メニューが出なかったことを確かめる。
        await withCheckedContinuation { continuation in
            RunLoop.main.perform { continuation.resume() }
        }
        #expect(lastMenu == nil && standardMenuEvents == 0, sourceLocation: sourceLocation)
    }

    func interruptMenu(at point: NSPoint, afterPreparation: Bool) async throws {
        let interrupt: @MainActor @Sendable () throws -> Task<Void, Never> = { [self] in
            try rightClick(at: point)
            let preparation = try #require(menuPreparation)
            if afterPreparation {
                // 準備中はTaskのキャンセルだけでも表示が止まる。menuRequestの照合を試すため、
                // RunLoopの.defaultに予約された表示を保留したまま準備を完了させる。
                var ready = false
                Task { @MainActor in await preparation.value; ready = true }
                let deadline = Date().addingTimeInterval(15)
                while !ready && Date() < deadline {
                    _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
                }
                try #require(ready && lastMenu == nil)
            }
            try sendEditorKeys("j", in: self)
            return preparation
        }
        let preparation: Task<Void, Never> = try await withCheckedThrowingContinuation { continuation in
            RunLoop.main.perform {
                MainActor.assumeIsolated { continuation.resume(with: Result { try interrupt() }) }
            }
        }
        await preparation.value
    }

    func checkMainQueueDuringMenu() {
        duringMenu = {
            var progressed = false
            Task { @MainActor in progressed = true }
            let deadline = Date().addingTimeInterval(1)
            while !progressed && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            #expect(progressed)
        }
    }

    func editorPoint(_ editor: FileEditorView, at index: Int) throws -> NSPoint {
        contentView?.layoutSubtreeIfNeeded()
        let view = editor.textView
        let layout = try #require(view.layoutManager)
        let glyph = layout.glyphIndexForCharacter(at: index)
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                       in: try #require(view.textContainer))
        return view.convert(NSPoint(x: view.textContainerOrigin.x + rect.minX + 1,
                                    y: view.textContainerOrigin.y + rect.midY), to: nil)
    }

    func menu(_ editor: FileEditorView, at index: Int = 0, control: Bool = false) async throws -> NSMenu {
        try rightClick(at: editorPoint(editor, at: index), control: control)
        let menu = try await clickedMenu()
        #expect(firstResponder === editor.textView)
        return menu
    }
}

extension NSMenu {
    var commandTitles: [String] { items.filter { !$0.isSeparatorItem }.map(\.title) }

    func choose(_ title: String) throws {
        let index = indexOfItem(withTitle: title)
        try #require(index >= 0 && items[index].isEnabled)
        performActionForItem(at: index)
    }
}

@MainActor struct EditorContextMenuTests {
    private func open(_ browser: BrowserWindowController, text: String = "abc def") async throws -> FileEditorView {
        let pane = browser.activePane
        try Data(text.utf8).write(to: #require(pane.previewEntry?.url))
        _ = pane.handle(key: KeyStroke("l"))
        try await waitFor { pane.fileEditor != nil }
        return try #require(pane.fileEditor)
    }

    @Test(arguments: [false, true])
    func keyBeforeEditorMenuCancelsDisplay(afterPreparation: Bool) async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, _ in
            let editor = try await open(browser, text: "abc\ndef")
            try await host.interruptMenu(at: host.editorPoint(editor, at: 0), afterPreparation: afterPreparation)
            await host.expectNoMenu()
            #expect(editor.model.row == 1)
        }
    }

    @Test func normalMenuCancelsPendingKeysAndGuardsFocus() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let editor = try await open(browser)
            try sendEditorKeys("2d", in: window)
            let key = try editorKeyEvent("x", [], "x", in: window)
            host.duringMenu = {
                window.sendEvent(key)
                #expect(window.performKeyEquivalent(with: key))
            }
            let menu = try await host.menu(editor, at: 2, control: true)
            #expect(editor.model.pending.isEmpty && editor.model.cursor == 2 && editor.model.text == "abc def")
            #expect(menu.commandTitles == ["取り消し", "やり直し", "切り取り", "コピー", "貼り付け", "リンクを開く",
                                           "ファイルを開く", "保存", "保存して閉じる", "閉じる", "キーマップ"])
            #expect(menu.items.filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title) == ["保存して閉じる", "閉じる", "キーマップ"])
            #expect(menu.items.filter { !$0.keyEquivalent.isEmpty }.map(\.keyEquivalent) == ["r"])
            #expect(menu.item(withTitle: "やり直し")?.attributedTitle?.string == "やり直し\t⌃R")
            try menu.choose("キーマップ")
            #expect(host.keymap != nil)
        }
    }

    @Test(arguments: [false, true])
    func keymapActivatesOnlyWhenChosenInBackground(active: Bool) async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let editor = try await open(browser)
            var activations = 0
            host.onActivateForInput = { [weak host, weak browser] in
                #expect(host?.keymap != nil)
                activations += 1
                browser?.panes.forEach { $0.applicationDidBecomeActive() }
            }
            for close in ["\u{1b}", "q"] {
                host.active = !active
                let menu = try await host.menu(editor)
                host.active = active
                try menu.choose("キーマップ")
                #expect(host.keymap != nil)
                try sendEditorKeys(close, in: window)
                #expect(host.keymap == nil && window.firstResponder === editor.textView)
            }
            #expect(activations == (active ? 0 : 2))
        }
    }

    private struct State: Equatable {
        let text: String, mode: VimEditor.Mode, cursor: Int, register: VimEditor.Register
        let clipboard: String?, undo: Bool, redo: Bool
    }

    private func sequence(menu: Bool) async throws -> [State] {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        var states = [State]()
        try await withBrowser(window: host, pasteboard: board) { browser, window in
            let editor = try await open(browser, text: "abc def\nxyz")
            let model = editor.model
            @MainActor func record() {
                states.append(State(text: model.text, mode: model.mode, cursor: model.cursor, register: model.register,
                                    clipboard: board.string(forType: .string), undo: model.canUndo, redo: model.canRedo))
            }
            @MainActor func perform(_ title: String, _ keys: String) async throws {
                record()
                if menu {
                    let popup = try await host.menu(editor, at: model.selection.location)
                    if model.visual {
                        #expect(popup.commandTitles == ["切り取り", "コピー", "貼り付け", "リンクを開く", "ファイルを開く"])
                    }
                    try popup.choose(title)
                } else if keys == "Ctrl+R" {
                    window.sendEvent(try editorKeyEvent("r", .control, "\u{12}", in: window))
                } else {
                    try sendEditorKeys(keys, in: window)
                }
                record()
            }
            try sendEditorKeys("vll", in: window)
            try await perform("コピー", "y")
            try sendEditorKeys("wve", in: window)
            try await perform("貼り付け", "p")
            try await perform("取り消し", "u")
            try await perform("やり直し", "Ctrl+R")
            try sendEditorKeys("V", in: window)
            try await perform("切り取り", "d")
            try await perform("貼り付け", "p")
            try sendEditorKeys(".uuuuu", in: window)
            record()
            #expect(model.text == "abc def\nxyz" && !model.canUndo)
        }
        return states
    }

    @Test func menuAndKeysMatchIncludingHistoryDotAndRegister() async throws {
        let keys = try await sequence(menu: false)
        let menu = try await sequence(menu: true)
        #expect(keys == menu)
    }

    @Test func insertPasteStaysInOneChangeAndGuardsComposition() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(window: host, pasteboard: board) { browser, window in
            let editor = try await open(browser)
            try sendEditorKeys("i", in: window)
            let view = editor.textView
            view.setMarkedText("あ", selectedRange: NSRange(1..<1), replacementRange: view.selectedRange())
            try host.rightClick(at: host.editorPoint(editor, at: 0))
            await host.expectNoMenu()
            #expect(view.hasMarkedText())
            view.insertText("亜", replacementRange: view.markedRange())
            board.setString("猫\r\n犬", forType: .string)
            let menu = try await host.menu(editor, at: 1)
            #expect(menu.commandTitles == ["切り取り", "コピー", "貼り付け", "ノーマルモードに戻る"])
            #expect(menu.items.map(\.keyEquivalent) == ["x", "c", "v", ""])
            #expect(!menu.items[0].isEnabled && !menu.items[1].isEnabled)
            try menu.choose("貼り付け")
            #expect(editor.model.mode == .insert && editor.model.text == "亜猫\n犬abc def")
            try await host.menu(editor, at: 4).choose("ノーマルモードに戻る")
            try sendEditorKeys("u", in: window)
            #expect(editor.model.mode == .normal && editor.model.text == "abc def" && !editor.model.canUndo)
        }
    }

    @Test func insertionMenuCopiesAndCutsOnlyTheOriginalSelection() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(window: host, pasteboard: board) { browser, window in
            let editor = try await open(browser)
            try sendEditorKeys("i", in: window)
            let view = editor.textView
            view.setSelectedRange(NSRange(0..<3))
            let menu = try await host.menu(editor, at: 1)
            try withMenuPasteboard(board) {
                try menu.choose("コピー")
                #expect(board.string(forType: .string) == "abc" && editor.model.text == "abc def")
                board.clearContents()
                view.setSelectedRange(NSRange(1..<2))
                try menu.choose("切り取り")
                #expect(board.string(forType: .string) == nil && editor.model.text == "abc def")
            }
            let cut = try await host.menu(editor, at: 1)
            try withMenuPasteboard(board) { try cut.choose("切り取り") }
            #expect(board.string(forType: .string) == "b" && editor.model.text == "ac def")
            try sendEditorKeys("\u{1b}u", in: window)
            #expect(editor.model.text == "abc def")
        }
    }

    @Test func emptyLastLineCanBeCutWithoutThePreviousLine() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let editor = try await open(browser, text: "abc\ndef\n\n")
            let view = editor.textView
            window.contentView?.layoutSubtreeIfNeeded()
            let last = try #require(view.lineFragment(at: 8))
            let point = view.convert(NSPoint(x: last.minX + 12, y: last.midY), to: nil)
            try host.rightClick(at: point)
            _ = try await host.clickedMenu()
            #expect(editor.model.row == 2 && editor.model.cursor == 8)
            try sendEditorKeys("GV", in: window)
            try host.rightClick(at: point)
            let menu = try await host.clickedMenu()
            #expect(editor.model.selection == NSRange(location: 8, length: 0))
            try menu.choose("切り取り")
            #expect(editor.model.text == "abc\ndef")
        }
    }

    @Test func insertionMenuRespectsTheSelectedTextAndRejectsAChangedRange() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(window: host, pasteboard: board) { browser, window in
            let editor = try await open(browser)
            try sendEditorKeys("i", in: window)
            let view = editor.textView
            board.setString("猫", forType: .string)
            view.setSelectedRange(NSRange(0..<3))
            let old = try await host.menu(editor, at: 1)
            #expect(view.selectedRange() == NSRange(0..<3))
            view.setSelectedRange(NSRange(0..<2))
            try old.choose("貼り付け")
            #expect(editor.model.text == "abc def")
            try await host.menu(editor, at: 1).choose("貼り付け")
            #expect(editor.model.text == "猫c def" && editor.model.mode == .insert)
            try sendEditorKeys("\u{1b}u", in: window)
            #expect(editor.model.text == "abc def")
        }
    }

    @Test func pageDownUsesTheClickedColumnAfterWrapping() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let editor = try await open(browser, text: String(repeating: "x", count: 20000))
            window.contentView?.layoutSubtreeIfNeeded()
            let down = try editorKeyEvent("d", .control, "\u{04}", in: window)
            window.sendEvent(down)
            let offset = editor.model.cursor + 12
            host.checkMainQueueDuringMenu()
            _ = try await host.menu(editor, at: offset)
            let point = try host.editorPoint(editor, at: offset)
            window.sendEvent(down)
            let moved = try host.editorPoint(editor, at: editor.model.cursor)
            #expect(editor.model.cursor > offset && abs(point.x - moved.x) < 1)
        }
    }

    @Test func staleMenusCannotPasteAfterReloadSharedEditOrTabClose() async throws {
        let host = MenuWindow(), board = NSPasteboard.withUniqueName()
        try await withBrowser(fixtureExtension: "txt", window: host, pasteboard: board) { browser, window in
            try sendEditorKeys("t", in: window)
            try await waitFor { !browser.activePane.isLoading }
            let editor = try await open(browser)
            board.setString("猫", forType: .string)
            let beforeReload = try await host.menu(editor)
            editor.reload(editor.file)
            try beforeReload.choose("貼り付け")
            #expect(editor.model.text == "abc def")

            try command("v", code: 9, in: window)
            try await waitFor { !browser.activePane.isLoading }
            try sendEditorKeys("l", in: window)
            let other = try #require(browser.activePane.fileEditor)
            try command("h", code: 4, in: window)
            let beforeEdit = try await host.menu(editor)
            _ = other.key("A")
            _ = other.key("!")
            _ = other.key("\u{1b}")
            try beforeEdit.choose("貼り付け")
            #expect(editor.model.text == "abc def!" && editor.model.cursor == 0)
            try sendEditorKeys("u", in: window)
            let beforeClose = try await host.menu(editor)
            try sendEditorKeys(":tabc\r", in: window)
            try #require(browser.panes.count == 1 && editor.window == nil)
            try beforeClose.choose("貼り付け")
            #expect(editor.model.text == "abc def" && browser.activePane.fileEditor == nil)
        }
    }

    @Test func inputFieldsKeepFocusWithoutStandardMenus() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let editor = try await open(browser)
            try sendEditorKeys(":w", in: window)
            try host.rightClick(at: host.editorPoint(editor, at: 0))
            await host.expectNoMenu()
            #expect(editor.model.pending == ":w")
            try sendEditorKeys("\u{1b}/", in: window)
            let field = try #require(window.firstResponder as? NSTextView)
            try host.rightClick(at: field.convert(NSPoint.zero, to: nil))
            await host.expectNoMenu()
            #expect(window.firstResponder === field && field.isFieldEditor)
            try sendEditorKeys("\u{1b}", in: window)
            window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
            try sendEditorKeys("f", in: window)
            let pane = browser.activePane
            try await waitFor { pane.selectedLocationPreview != nil }
            let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
            let input = window.firstResponder
            try host.rightClick(at: list.convert(NSPoint(x: 8, y: 8), to: nil), control: true)
            await host.expectNoMenu()
            #expect(pane.isChoosingLocation && window.firstResponder === input)
        }
    }

    @Test func fileItemFollowsWikiLinksLikeGf() async throws {
        let host = MenuWindow()
        try await withBrowser(fixtureExtension: "md", window: host) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let folder = root.appending(component: "sub")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for file in ["sub/20.md", "sub/only.md"] { try Data("a\n# 見出し".utf8).write(to: root.appending(path: file)) }
            let text = "[[only#見出し|別名]]\n[[20#見出し]]\n[[無い]]\n[[ https://example.invalid ]]\n21.md\n[[.hidden/secret]]\n[[only.md:2]]"
            let editor = try await open(browser, text: text)
            let source = editor.displayURL.path
            @MainActor func menu(on word: String) async throws -> NSMenu {
                try await host.menu(editor, at: (text as NSString).range(of: word).location)
            }
            @MainActor func enabled(on word: String) async throws -> [Bool?] {
                let menu = try await menu(on: word)
                return ["リンクを開く", "ファイルを開く"].map { menu.item(withTitle: $0)?.isEnabled }
            }
            // Vaultの外では、`[[…]]` の中もパスとして探す。
            #expect(try await enabled(on: "only") == [false, false])
            try FileManager.default.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
            #expect(try await enabled(on: "別名") == [false, true])
            #expect(try await enabled(on: "20") == [false, true])
            #expect(try await enabled(on: "無い") == [false, false])
            #expect(try await enabled(on: "example") == [true, false])
            #expect(try await enabled(on: "21.md") == [false, true])
            let hidden = root.appending(component: ".hidden")
            try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: false)
            try Data().write(to: hidden.appending(component: "secret.md"))
            #expect(try await enabled(on: "secret") == [false, false])
            #expect(try await enabled(on: "only.md:2") == [false, true])

            try await menu(on: "20").choose("ファイルを開く")
            try await waitFor { pane.isChoosingLocation }
            #expect(try status(pane).contains("20 に当たるファイルが 2 件あります"))
            try sendEditorKeys("\u{1b}", in: window)
            try await waitFor { !pane.isChoosingLocation && !pane.isLoading }
            #expect(pane.fileEditor?.displayURL.path == source)

            try await menu(on: "別名").choose("ファイルを開く")
            try await waitFor { pane.fileJumpTask == nil && pane.fileEditor?.displayURL.lastPathComponent == "only.md" }
            #expect(pane.fileEditor?.model.row == 1)

            // 候補の Ctrl+Enter は、右の新しいペインで見出しの行を開く。
            window.sendEvent(try editorKeyEvent("o", .control, "\u{0f}", in: window))
            try await waitFor { pane.fileJumpTask == nil && pane.fileEditor?.displayURL.path == source }
            try sendEditorKeys("2Gllgf", in: window)
            try await waitFor { pane.isChoosingLocation }
            let input = try #require(window.firstResponder as? NSTextView)
            input.insertText("sub", replacementRange: input.selectedRange())
            try await waitFor { pane.selectedLocationPreview?.entry.path == folder.appending(component: "20.md").path }
            window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
            try await waitFor { browser.activePane !== pane && browser.activePane.fileEditor?.model.row == 1 }
            #expect(browser.panes.count == 2 && pane.fileEditor?.displayURL.path == source)
        }
    }

    @Test func linksSaveAndQuitUseEditorCommands() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let pane = browser.activePane
            let editor = try await open(browser, text: "1.rtf https://example.invalid")
            var opened: URL?
            pane.openExternally = { opened = $0 }
            let file = try await host.menu(editor)
            #expect(file.item(withTitle: "ファイルを開く")?.isEnabled == true)
            try await host.menu(editor, at: 7).choose("リンクを開く")
            #expect(opened?.host() == "example.invalid")
            try sendEditorKeys("0x", in: window)
            try await host.menu(editor).choose("閉じる")
            #expect(pane.fileEditor === editor && editor.model.dirty)
            try await host.menu(editor).choose("保存")
            try await waitFor { !pane.savingEditor }
            #expect(!editor.model.dirty)
            try sendEditorKeys("x", in: window)
            try await host.menu(editor).choose("保存して閉じる")
            try await waitFor { pane.fileEditor == nil }
            #expect(try String(contentsOf: editor.displayURL, encoding: .utf8) == "rtf https://example.invalid")
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil)) func commitMessageOnlyOffersEditing() async throws {
        let host = MenuWindow()
        try await withBrowser(window: host) { browser, window in
            let root = try repository(browser.activePane)
            try Data("text".utf8).write(to: root.appending(path: "a.txt"))
            try git(root, "add", "a.txt")
            let gitView = try await openGraph(browser, window)
            await gitView.diffLoading?.value
            try sendEditorKeys("c", in: window)
            let editor = try #require(browser.activePane.commitPanel?.editor)
            editor.textView.insertText("件名", replacementRange: editor.textView.selectedRange())
            try sendEditorKeys("\u{1b}", in: window)
            let menu = try await host.menu(editor)
            #expect(menu.commandTitles == ["取り消し", "やり直し", "切り取り", "コピー", "貼り付け"])
            #expect(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
            try menu.choose("取り消し")
            #expect(editor.model.text.isEmpty && editor.model.canRedo)
        }
    }
}
