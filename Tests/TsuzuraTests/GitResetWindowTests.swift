import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitResetWindowTests {
    private func capture(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TSUZURA_RESET_CAPTURE"] else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = try #require(bitmap.representation(using: .tiff, properties: [:]))
        try image.write(to: URL(fileURLWithPath: path).appending(component: name + ".tiff"))
    }

    @Test(arguments: GitReset.Mode.allCases)
    func resetFromGraph(_ mode: GitReset.Mode) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "new.txt")
            try Data("追加".utf8).write(to: file)
            try git(root, "add", "new.txt")
            try git(root, "commit", "-qm", "追加")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try sendEditorKeys("r", in: window)
            try await waitFor { !pane.isOperating }
            #expect(pane.resetPanel == nil)
            try sendEditorKeys("Jvr", in: window)
            #expect(pane.resetPanel == nil)
            try sendEditorKeys("\u{1b}", in: window)
            let menu = view.commitMenu()
            let item = try #require(menu.item(withTitle: "ここへリセット…"))
            try #require(item.isEnabled)
            menu.performActionForItem(at: menu.index(of: item))
            try await waitFor { pane.resetPanel != nil }
            try sendEditorKeys("\u{1b}", in: window)
            #expect(pane.resetPanel == nil && !pane.isOperating)
            try sendEditorKeys("r", in: window)
            try await waitFor { pane.resetPanel != nil }
            let panel = try #require(pane.resetPanel)
            #expect(panel.mode == .mixed && panel.approve.keyboardFocus)
            let hash = panel.plan.target.hash
            if mode == .mixed { try capture(panel, name: "mixed") }
            if mode == .soft { try sendEditorKeys("j", in: window) }
            if mode == .hard {
                try sendEditorKeys("jj\r", in: window)
                let warning = try #require(panel.confirmation)
                try capture(panel, name: "hard-clean")
                #expect(warning.warning != nil && warning.cancel.keyboardFocus)
                #expect(warning.notes.contains { $0.stringValue.contains("変更はありません") })
                window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
                let doubleClick = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 2, pressure: 1))
                warning.restore.mouseDown(with: doubleClick)
                #expect(panel.confirmation === warning)
                try sendEditorKeys("\u{1b}", in: window)
                #expect(panel.confirmation == nil && panel.approve.keyboardFocus)
                try sendEditorKeys("\r\r", in: window)
                #expect(panel.confirmation == nil && panel.approve.keyboardFocus)
                try sendEditorKeys("\r", in: window)
                #expect(panel.confirmation?.cancel.keyboardFocus == true)
                try sendEditorKeys("\t", in: window)
            }
            #expect(panel.mode == mode)
            try sendEditorKeys("\r", in: window)
            try await waitFor { !pane.isOperating && view.graph?.head == hash }
            #expect(pane.resetPanel == nil)
            #expect(view.state.selection == (mode == .hard ? .commit(hash) : .uncommitted))
            #expect(FileManager.default.fileExists(atPath: file.path) == (mode != .hard))
        }
    }

    @Test func resetEnterConfirmsModeAndTabOnlySwitchesHardConfirmation() async throws {
        let window = TabHoverWindow()
        try await withBrowser(window: window) { browser, _ in
            window.simulatedKey = true
            let root = try repository(browser.activePane)
            let subject = "feat: Markdownプレビューのリンクをクリックで開く"
            try git(root, "commit", "--allow-empty", "-qm", subject)
            try git(root, "commit", "--allow-empty", "-qm", "チェックを表示")
            _ = try await openGraph(browser, window)
            let pane = browser.activePane
            try sendEditorKeys("Jr", in: window)
            try await waitFor { pane.resetPanel != nil }
            let panel = try #require(pane.resetPanel)
            panel.layoutSubtreeIfNeeded()
            #expect(panel.subject.stringValue == subject && panel.subject.toolTip == subject)
            #expect(panel.counts.stringValue == "外れるコミット 1件")
            #expect(panel.cancel.title == "キャンセル")
            #expect(panel.choices.map(\.selectedFill) == [PaneStyle.fileSelection, nil, nil])
            #expect(panel.choices.map { $0.accessibilityValue() as? Bool } == [true, false, false])
            #expect(panel.choices[0].attributedTitle.string.contains("✓"))
            #expect(panel.cancel.background == PaneStyle.button && panel.approve.background == PaneStyle.cursor)
            try capture(panel, name: "choices")

            // 方式選択ではホバーでもTabでもEnterの対象は変わらない。
            window.pointer = panel.cancel.convert(NSPoint(x: 12, y: 12), to: nil)
            panel.cancel.updateHover()
            #expect(panel.cancel.hovered && panel.cancel.background == PaneStyle.buttonHover)
            try sendEditorKeys("\t", in: window)
            #expect(!panel.cancel.keyboardFocus && panel.approve.background == PaneStyle.cursor)
            #expect(panel.approve.contentTintColor == .white)
            window.pointer = .zero
            panel.cancel.updateHover()
            panel.choices[1].performClick(nil)
            #expect(panel.mode == .soft && panel.approve.keyboardFocus)
            try capture(panel, name: "soft")
            #expect(panel.choices.map(\.selectedFill) == [nil, PaneStyle.fileSelection, nil])
            #expect(panel.choices.map { $0.accessibilityValue() as? Bool } == [false, true, false])
            panel.appearance = NSAppearance(named: .darkAqua)
            try sendEditorKeys("j", in: window)
            #expect(panel.approve.title == "確認へ進む")
            #expect(panel.choices.map { $0.accessibilityValue() as? Bool } == [false, false, true])
            try capture(panel, name: "choices-dark")
            try sendEditorKeys("\r", in: window)
            let warning = try #require(panel.confirmation)
            #expect(warning.cancel.title == "キャンセル" && warning.cancel.background == .labelColor)
            #expect(warning.restore.background == PaneStyle.discardAllCancel)
            try sendEditorKeys("\t", in: window)
            #expect(warning.cancel.background == PaneStyle.discardAllCancel)
            #expect(warning.restore.keyboardFocus && warning.restore.background != PaneStyle.discardAllCancel)
            #expect(warning.restore.contentTintColor == .white)
            try capture(panel, name: "hard-tab-dark")
            try sendEditorKeys("\u{1b}", in: window)
            #expect(panel.mode == .hard && !panel.cancel.keyboardFocus && panel.approve.keyboardFocus)
            try sendEditorKeys("\r", in: window)
            #expect(panel.confirmation?.cancel.keyboardFocus == true)
            try sendEditorKeys("\u{1b}", in: window)
            panel.frame.size = NSSize(width: 420, height: 200)
            panel.layoutSubtreeIfNeeded()
            #expect(panel.subject.frame.maxX < panel.counts.frame.minX)
            #expect(panel.counts.frame.width >= panel.counts.intrinsicContentSize.width + 8)
            #expect(panel.choices[2].frame.minY > panel.approve.frame.maxY)
            try capture(panel, name: "compact")
            try sendEditorKeys("\u{1b}", in: window)
        }
    }

    @Test func hardRefusesAnEditorInAnotherTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let list = browser.activePane
            let root = try repository(list)
            let file = root.appending(path: "0.txt")
            try Data("開く内容".utf8).write(to: file)
            try git(root, "commit", "-qam", "変更")
            let view = try await openGraph(browser, window)
            let head = view.graph?.head
            let pane = browser.activePane
            var failure: NSAlert?
            pane.showSyncFailure = { alert, _ in failure = alert }
            try sendEditorKeys("gt\r", in: window)
            try await waitFor { list.fileEditor != nil }
            window.sendEvent(try editorKeyEvent("\t", .control, "\t", in: window))
            try #require(browser.activePane === pane)
            await view.loading?.value
            try sendEditorKeys("Jr", in: window)
            try await waitFor { pane.resetPanel != nil }
            try sendEditorKeys("jj\r\t\r", in: window)
            try await waitFor { !pane.isOperating && failure != nil }
            let text = try #require((failure?.accessoryView as? NSScrollView)?.documentView as? NSTextView)
            #expect(text.string.contains("エディターを閉じてください"))
            #expect(view.graph?.head == head)
            #expect(try String(contentsOf: file, encoding: .utf8) == "開く内容")
        }
    }

    @Test(arguments: [GitReset.Mode.soft, .hard])
    func stageChangeKeepsSelectedResetMode(_ mode: GitReset.Mode) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let head = view.graph?.head
            try sendEditorKeys("Jr", in: window)
            try await waitFor { pane.resetPanel != nil }
            let panel = try #require(pane.resetPanel)
            try sendEditorKeys(mode == .soft ? "j" : "jj\r", in: window)
            let file = root.appending(path: "new.txt")
            try Data("追加".utf8).write(to: file)
            try git(root, "add", "new.txt")
            try sendEditorKeys(mode == .soft ? "\r" : "\t\r", in: window)
            try await waitFor { pane.resetPanel != nil && pane.resetPanel !== panel }
            let changed = try #require(pane.resetPanel)
            #expect(view.graph?.head == head && changed.mode == mode)
            #expect(changed.confirmation == nil && changed.approve.keyboardFocus)
            try sendEditorKeys("\r", in: window)
            if mode == .hard {
                let warning = try #require(changed.confirmation)
                #expect(warning.cancel.keyboardFocus && changed.plan.paths == ["new.txt"])
                try sendEditorKeys("\u{1b}\u{1b}", in: window)
                #expect(view.graph?.head == head && pane.resetPanel == nil)
            } else {
                try await waitFor { !pane.isOperating && view.graph?.head == panel.plan.target.hash }
            }
            try git(root, "ls-files", "--error-unmatch", "new.txt")
        }
    }

    @Test func stageChangesBeforeConfirmation() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let head = view.graph?.head
            try sendEditorKeys("Jr", in: window)
            try await waitFor { pane.resetPanel != nil }
            let panel = try #require(pane.resetPanel)
            let file = root.appending(path: "new.txt")
            try Data("ステージ".utf8).write(to: file)
            try git(root, "add", "new.txt")
            try Data("作業中".utf8).write(to: file)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.resetPanel != nil && pane.resetPanel !== panel }
            let changed = try #require(pane.resetPanel)
            try capture(changed, name: "blocked")
            #expect(!changed.approve.isEnabled && changed.mode == .mixed)
            #expect(changed.plan.unsafeMixed == ["new.txt"])
            #expect(!changed.approve.keyboardFocus && !changed.cancel.keyboardFocus)
            try sendEditorKeys("\r", in: window)
            #expect(pane.resetPanel === changed && !pane.isOperating)
            try sendEditorKeys("jj\r", in: window)
            let warning = try #require(changed.confirmation)
            try capture(changed, name: "hard")
            #expect(warning.notes.contains { $0.stringValue.contains("ゴミ箱に移さず削除") })
            try sendEditorKeys("\t", in: window)
            try capture(changed, name: "hard-tab")
            warning.cancel.performClick(nil)
            try sendEditorKeys("\u{1b}", in: window)
            #expect(view.graph?.head == head && pane.resetPanel == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == "作業中")
        }
    }
}
