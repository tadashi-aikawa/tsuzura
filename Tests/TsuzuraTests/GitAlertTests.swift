import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
struct GitAlertTests {
    // シートを開くとAppKitが親ウィンドウも表示するため、ディスプレイの外で試す。
    private func prepareForSheet(_ window: NSWindow) {
        let bottom = NSScreen.screens.map { $0.frame.minY }.min() ?? 0
        window.setFrameOrigin(NSPoint(x: 0, y: bottom - window.frame.height - 100))
        window.alphaValue = 0
    }

    @Test(.enabled(if: GitWorktree.executable() != nil), arguments: [false, true])
    func discardColors(dark: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let root = try repository(browser.activePane)
            let folder = root.appending(path: "Sources")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("元".utf8).write(to: folder.appending(path: "GitView.swift"))
            try git(root, "add", "Sources")
            try git(root, "commit", "-qm", "元")
            try Data("編集".utf8).write(to: folder.appending(path: "GitView.swift"))
            try Data("新規".utf8).write(to: folder.appending(path: "PaneStyle.swift"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            for key in ["d", "ggd", "D"] {
                try sendEditorKeys(key, in: window)
                let panel = try #require(browser.activePane.discardPanel)
                window.contentView?.layoutSubtreeIfNeeded()
                let bounds = panel.panel.insetBy(dx: -8, dy: -8)
                let bitmap = try #require(panel.bitmapImageRepForCachingDisplay(in: bounds))
                @MainActor func draw(_ name: String) throws {
                    panel.cacheDisplay(in: bounds, to: bitmap)
                    guard let path = ProcessInfo.processInfo.environment["TSUZURA_DISCARD_CAPTURE"] else { return }
                    let data = try #require(bitmap.representation(using: .tiff, properties: [:]))
                    let file = "\(dark ? "dark" : "light")-\(name).tiff"
                    try data.write(to: URL(fileURLWithPath: path).appending(component: file))
                }
                try draw(key == "D" ? "all" : key)
                @MainActor func redAmount(_ point: NSPoint) throws -> CGFloat {
                    let x = Int((point.x - bounds.minX) / bounds.width * CGFloat(bitmap.pixelsWide))
                    let y = Int((bounds.maxY - point.y) / bounds.height * CGFloat(bitmap.pixelsHigh))
                    let color = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    return color.redComponent - max(color.greenComponent, color.blueComponent)
                }
                let button = NSPoint(x: panel.restore.frame.minX + 6, y: panel.restore.frame.midY)
                #expect((try redAmount(button) > 0.4) == (key != "D"))
                let background = try redAmount(NSPoint(x: panel.panel.minX + 8, y: panel.panel.midY))
                #expect((background > 0.05) == (key == "D"))
                #expect((panel.warning?.image != nil) == (key == "D"))
                if key == "D" {
                    #expect(panel.cancel.background == .labelColor)
                    try sendEditorKeys("\t", in: window)
                    try draw("all-tab")
                    #expect(try redAmount(button) > 0.4)
                    #expect(panel.cancel.background == PaneStyle.discardAllCancel)
                }
                try sendEditorKeys("\u{1b}", in: window)
            }
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func discardPanelAcceptsImmediateEnterAndEscape() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "0.txt")
            try Data("変更".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            view.reload(automatically: true)
            try sendEditorKeys("d\r", in: window)
            #expect(pane.discardPanel == nil && pane.fileRead == nil)
            #expect(pane.statusMessage.contains("一覧の更新後"))
            try sendEditorKeys("D\t\r", in: window)
            #expect(pane.discardPanel == nil && pane.fileRead == nil)
            #expect(pane.statusMessage.contains("一覧の更新後にもう一度Shift+D"))
            await view.loading?.value
            await view.diffLoading?.value
            try sendEditorKeys("d", in: window)
            let panel = try #require(pane.discardPanel)
            #expect(window.attachedSheet == nil && window.firstResponder === panel)
            #expect(panel.target.stringValue == "0.txt")
            #expect(panel.title.stringValue.contains("このファイル"))
            #expect(panel.cancel.title == "キャンセル" && panel.restore.title == "変更を戻す")
            window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
            try sendEditorKeys(" j", in: window)
            #expect(pane.discardPanel === panel && !pane.isOperating)
            try sendEditorKeys("\u{1b}", in: window)
            #expect(pane.discardPanel == nil && window.firstResponder === view)
            #expect(try String(contentsOf: file, encoding: .utf8) == "変更")
            try sendEditorKeys("D", in: window)
            let all = try #require(pane.discardPanel)
            #expect(all.title.stringValue.contains("作業ツリー全体"))
            #expect(all.cancel.title == "キャンセル" && all.restore.title == "全1件を戻す")
            #expect(all.cancel.keyboardFocus && !all.restore.keyboardFocus)
            try sendEditorKeys("\r", in: window)
            #expect(pane.discardPanel == nil && !pane.isOperating && window.firstResponder === view)
            #expect(try String(contentsOf: file, encoding: .utf8) == "変更")
            try sendEditorKeys("d\r", in: window)
            #expect(pane.discardPanel == nil && pane.isOperating)
            try await waitFor { !pane.isOperating }
            #expect(try String(contentsOf: file, encoding: .utf8) == "text")
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func discardPanelSeparatesTrashFromIrreversibleChanges() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "0.txt")
            try Data("ステージ".utf8).write(to: file)
            try git(root, "add", "0.txt")
            try Data("追記".utf8).write(to: file)
            let folder = root.appending(path: "docs")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for n in 1...6 { try Data("新規".utf8).write(to: folder.appending(path: "draft-\(n).md")) }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try sendEditorKeys("d", in: window)
            let single = try #require(pane.discardPanel)
            #expect(single.restore.title == "ゴミ箱へ移す")
            try sendEditorKeys("\u{1b}ggd", in: window)
            let group = try #require(pane.discardPanel)
            #expect(group.restore.title == "6件をゴミ箱へ移す")
            #expect(!group.notes.contains { $0.stringValue.contains("元に戻せません") })
            try sendEditorKeys("\u{1b}D", in: window)
            let all = try #require(pane.discardPanel)
            #expect(all.restore.title == "全7件を戻す")
            #expect(all.notes.map(\.stringValue) == [
                "1件の変更を破棄します。元に戻せません。",
                "新規ファイル6件をゴミ箱へ移します。",
                "ステージ済みの変更は残ります。"
            ])
            window.contentView?.layoutSubtreeIfNeeded()
            let labels = all.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
            #expect(labels.contains("ほか2件"))
            #expect(labels.filter { $0.hasPrefix("docs/") }.count == 5)
            window.setContentSize(window.contentMinSize)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(all.bounds.contains(all.panel))
            #expect(all.title.intrinsicContentSize.width <= all.title.frame.width)
            #expect(all.notes.allSatisfy { $0.frame.minY >= all.restore.frame.maxY })
            #expect(all.panel.contains(all.cancel.frame) && all.panel.contains(all.restore.frame))
            try sendEditorKeys("\u{1b}", in: window)
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func discardNewFileWithSeparateStagedChangeInSmallWindow() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try Data("ステージ".utf8).write(to: root.appending(path: "0.txt"))
            try git(root, "add", "0.txt")
            try Data("新規".utf8).write(to: root.appending(path: "new.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            window.setContentSize(window.contentMinSize)
            try sendEditorKeys("D", in: window)
            let all = try #require(browser.activePane.discardPanel)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(all.title.stringValue == "作業ツリー全体の新規ファイルをゴミ箱へ移しますか？")
            let warning = try #require(all.warning)
            #expect(all.panel.contains(warning.frame))
            #expect(warning.frame.maxY <= all.target.frame.minY && warning.frame.minY >= all.restore.frame.maxY)
            #expect(all.restore.title == "全1件をゴミ箱へ移す")
            #expect(all.notes.last?.stringValue == "ステージ済みの変更は残ります。")
            #expect(all.bounds.contains(all.panel))
            #expect(all.title.intrinsicContentSize.width <= all.title.frame.width)
            #expect(all.panel.contains(all.cancel.frame) && all.panel.contains(all.restore.frame))
            try sendEditorKeys("\t", in: window)
            #expect(all.restore.keyboardFocus && !all.cancel.keyboardFocus)
            window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
            #expect(browser.activePane.discardPanel === all)
            try sendEditorKeys("\t\r", in: window)
            #expect(browser.activePane.discardPanel == nil && !browser.activePane.isOperating)
            #expect(try String(contentsOf: root.appending(path: "new.txt"), encoding: .utf8) == "新規")
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil), arguments: ["d", "D", "D\t"])
    func rejectedDiscardDuringStagingConsumesOnlyNextEnter(_ keys: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            try Data("変更".utf8).write(to: root.appending(path: "0.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try sendEditorKeys(" " + keys, in: window)
            #expect(pane.isOperating && pane.discardPanel == nil)
            try await waitFor { !pane.isOperating }
            try sendEditorKeys("\r", in: window)
            #expect(pane.fileRead == nil && pane.fileEditor == nil)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
        }
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func discardPanelCancelsOnTabChangeAndRejectsLaterEdits() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "0.rtf")
            try Data("変更".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            try sendEditorKeys("d", in: window)
            let old = try #require(pane.discardPanel)
            window.sendEvent(try editorKeyEvent("\t", .control, "\t", in: window))
            #expect(browser.activePane !== pane && pane.discardPanel == nil)
            try sendEditorKeys("gt", in: window)
            await view.loading?.value
            await view.diffLoading?.value
            try sendEditorKeys("d", in: window)
            let current = try #require(pane.discardPanel)
            old.restore.performClick(nil)
            #expect(pane.discardPanel === current)
            try Data("あとから変更".utf8).write(to: file)
            current.restore.performClick(nil)
            try await waitFor { !pane.isOperating }
            #expect(pane.discardPanel == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == "あとから変更")
        }
    }

    @Test func syncFailurePresentsSheet() async throws {
        try await withBrowser { browser, window in
            prepareForSheet(window)
            defer { window.orderOut(nil) }
            let alert = GitSyncAlert.failure("fetchできませんでした", detail: "失敗")
            let presentation = Task { await browser.activePane.showSyncFailure(alert, window) }
            try await waitFor { window.attachedSheet === alert.window }
            window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
            await presentation.value
        }
    }
}
