import AppKit
import Testing
@testable import TsuzuraCore
@testable import Tsuzura

/// 無音のWAV。先頭にNULが入るので、エディターでは開けない。
private func silence(seconds: Double) -> Data {
    func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    let samples = Data(count: Int(8000 * seconds) * 2)
    var data = Data("RIFF".utf8) + bytes(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
    data += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(8000)) + bytes(UInt32(16000))
    data += bytes(UInt16(2)) + bytes(UInt16(16)) + Data("data".utf8) + bytes(UInt32(samples.count))
    return data + samples
}

@MainActor private func addMedia(_ names: [String], in browser: BrowserWindowController) async throws -> [URL] {
    let pane = browser.activePane
    let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
    let files = names.map { root.appending(component: $0, directoryHint: .notDirectory) }
    let rows = pane.table.numberOfRows
    for file in files { try silence(seconds: 30).write(to: file) }
    pane.reload()
    try await waitFor { pane.table.numberOfRows == rows + names.count }
    return files
}

@MainActor private func title(_ browser: BrowserWindowController) -> String { browser.window?.title ?? "" }

@Test @MainActor func reopenClosedMediaTabShowsTheFileAgain() async throws {
    try await withBrowser { browser, window in
        let files = try await addMedia(["a.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        try sendEditorKeys("q", in: window)
        try #require(browser.panes.count == 1)
        browser.handleTab(.reopen)
        try await waitFor { browser.activePane.mediaView?.url == files[0] }
        #expect(browser.activePane.mediaView?.isPlaying == false)
        #expect(window.firstResponder === browser.activePane.mediaView)
        try sendEditorKeys("\u{1b}", in: window)
        #expect(browser.panes.count == 1)
    }
}

@Test @MainActor func viewURLsShowMediaInANewTabAndReuseIt() async throws {
    try await withBrowser { browser, window in
        let origin = browser.activePane
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        let cursor = origin.cursorIndex
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView?.url == files[0] }
        let pane = browser.activePane
        #expect(pane !== origin && browser.panes.count == 2)
        #expect(title(browser) == "a.wav" && window.firstResponder === pane.mediaView)
        #expect(browser.preview.view.window == nil)
        #expect(origin.mediaView == nil && origin.cursorIndex == cursor && origin.directoryPath == pane.directoryPath)
        window.sendEvent(try editorKeyEvent("1", .command, "1", in: window))
        #expect(browser.activePane === origin)
        window.sendEvent(try editorKeyEvent("9", .command, "9", in: window))
        #expect(browser.activePane === pane && window.firstResponder === pane.mediaView)

        // 続けて渡したファイルは、同じタブで替わる。
        browser.open(.view(files[1].path))
        try await waitFor { pane.mediaView?.url == files[1] }
        #expect(browser.activePane === pane && browser.panes.count == 2 && title(browser) == "b.wav")

        // 閉じると元のタブへ戻る。q の長押しで元のタブを閉じない。
        try sendEditorKeys("q", in: window)
        window.sendEvent(try editorKeyEvent("q", [], "q", isARepeat: true, in: window))
        #expect(browser.activePane === origin && browser.panes.count == 1)
        #expect(window.firstResponder === origin.table)
    }
}

@Test @MainActor func viewURLsMoveTheMediaTabNextToTheCurrentTab() async throws {
    try await withBrowser { browser, window in
        let first = browser.activePane
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        let media = browser.activePane
        // メディアのタブの右に一覧のタブを開き、そこから次のファイルを渡す。
        try sendEditorKeys("t", in: window)
        let last = browser.activePane
        try await waitFor { !last.isLoading }
        #expect(browser.panes.map(ObjectIdentifier.init) == [first, media, last].map(ObjectIdentifier.init))
        #expect(media.mediaView?.isPlaying == false)
        browser.open(.view(files[1].path))
        try await waitFor { media.mediaView?.url == files[1] }
        #expect(browser.panes.map(ObjectIdentifier.init) == [first, last, media].map(ObjectIdentifier.init))
        try sendEditorKeys(":q\r", in: window)
        #expect(browser.activePane === last)
    }
}

@Test @MainActor func viewURLsDuringATabDragUseTheRestoredOrder() async throws {
    try await withBrowser { browser, window in
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        let origin = browser.activePane
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        let media = browser.activePane
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === origin)
        // 元のタブを、メディアのタブの右までドラッグしている間に届く。
        try tabMouse(.leftMouseDown, browser.tabBar, x: 20)
        try tabMouse(.leftMouseDragged, browser.tabBar, x: 200)
        #expect(browser.panes.first === media)
        browser.open(.view(files[1].path))
        try await waitFor { media.mediaView?.url == files[1] }
        #expect(origin.mediaView == nil && browser.activePane === media)
        #expect(browser.panes.map(ObjectIdentifier.init) == [origin, media].map(ObjectIdentifier.init))
    }
}

@Test @MainActor func splittingTheMediaTabKeepsItFromBeingReplaced() async throws {
    try await withBrowser { browser, window in
        let files = try await addMedia(["a.wav", "b.wav", "c.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        let first = browser.activePane
        try command("v", code: 9, in: window)
        try await waitFor { browser.activePane !== first && !browser.activePane.isLoading }
        browser.open(.view(files[1].path))
        try await waitFor { browser.activePane.mediaView?.url == files[1] }
        let second = browser.activePane
        #expect(second.workspace !== first.workspace && first.mediaView?.url == files[0])
        // 分割したタブのメディアへ戻ってから渡しても、あとから開いたタブで替わる。
        try sendEditorKeys("gT", in: window)
        first.workspace?.focusPane(at: first.view.convert(NSPoint(x: 5, y: 5), to: nil))
        #expect(browser.activePane === first)
        browser.open(.view(files[2].path))
        try await waitFor { second.mediaView?.url == files[2] }
        #expect(browser.activePane === second && first.mediaView?.url == files[0])
    }
}

@Test @MainActor func unsplittingTheMediaTabDoesNotMakeItReusableAgain() async throws {
    try await withBrowser { browser, window in
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        let first = browser.activePane
        try command("v", code: 9, in: window)
        try await waitFor { browser.activePane !== first && !browser.activePane.isLoading }
        try sendEditorKeys(":q\r", in: window)
        #expect(browser.activePane === first && first.workspace?.panes.count == 1)
        browser.open(.view(files[1].path))
        try await waitFor { browser.activePane.mediaView?.url == files[1] }
        #expect(browser.activePane !== first && first.mediaView?.url == files[0])
    }
}

@Test @MainActor func reusingTheMediaTabClearsThePreviousFailure() async throws {
    try await withBrowser { browser, window in
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        try Data("broken\0".utf8).write(to: files[0])
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.statusMessage.hasPrefix("表示できません") }
        let media = browser.activePane
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane !== media)
        browser.open(.view(files[1].path))
        try await waitFor { media.mediaView?.url == files[1] }
        #expect(browser.activePane === media && media.statusMessage.isEmpty)
    }
}

@Test @MainActor func rewrittenMediaIsReloadedWithoutPlayingBehindOtherTabs() async throws {
    try await withBrowser { browser, window in
        let file = try #require(try await addMedia(["a.wav"], in: browser).first)
        try Data("broken\0".utf8).write(to: file)
        browser.open(.view(file.path))
        try await waitFor { browser.activePane.statusMessage.hasPrefix("表示できません") }
        let pane = browser.activePane
        let media = try #require(pane.mediaView)
        #expect(media.isPlaying == false || media.window != nil)

        // 直したファイルを読み直すと、前の失敗を消す。
        try sendEditorKeys(" ", in: window)
        try silence(seconds: 30).write(to: file)
        pane.applicationDidBecomeActive()
        #expect(pane.statusMessage.isEmpty)
        if !media.isPlaying { try sendEditorKeys(" ", in: window) }
        try await waitFor { media.isPlaying }

        // 裏のタブでは読み直さず、戻って読み直しても鳴らさない。
        try sendEditorKeys("t", in: window)
        #expect(!media.isPlaying)
        try silence(seconds: 20).write(to: file)
        pane.applicationDidBecomeActive()
        #expect(!media.isPlaying)
        try sendEditorKeys("gT", in: window)
        #expect(browser.activePane === pane && !media.isPlaying)
        #expect(pane.mediaView === media && pane.statusMessage.isEmpty)
    }
}

@Test @MainActor func mediaKeysDoNotSurviveLeavingTheTab() async throws {
    try await withBrowser { browser, window in
        let file = try #require(try await addMedia(["a.wav"], in: browser).first)
        browser.open(.view(file.path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        var opened = 0
        pane.openExternally = { _ in opened += 1 }
        try sendEditorKeys("g", in: window)
        #expect(pane.mediaView?.pendingKeys.isEmpty == false)
        AppDelegate(browser: browser).applicationDidResignActive(
            Notification(name: NSApplication.didResignActiveNotification, object: NSApp))
        try sendEditorKeys("x", in: window)
        #expect(opened == 0 && pane.isOperating)
        // 切り取りの途中は閉じられない。表示と閉じ方は変えずに、理由を示す。
        try sendEditorKeys("q", in: window)
        #expect(pane.mediaView != nil && pane.showsExternalMedia && browser.activePane === pane)
        #expect(pane.statusMessage == "ファイル操作中のペインは閉じられません")
        try await waitFor { !pane.isOperating && !pane.isLoading }
        // 一覧と同じく、入力途中の q は取り消しだけに使う。
        try sendEditorKeys("dq", in: window)
        #expect(pane.mediaView != nil && browser.activePane === pane)
        try sendEditorKeys("q", in: window)
        #expect(browser.panes.count == 1 && browser.activePane !== pane)
    }
}

@Test @MainActor func viewURLsKeepTheCurrentTabWhenTheFileCannotBeShown() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        // 名前だけがメディアの、FIFOとリンク切れも開かない。
        let fifo = pane.directoryPath + "/pipe.svg", broken = pane.directoryPath + "/broken.png"
        #expect(mkfifo(fifo, 0o600) == 0)
        try FileManager.default.createSymbolicLink(atPath: broken, withDestinationPath: pane.directoryPath + "/none.png")
        for path in [pane.directoryPath + "/3.txt", pane.directoryPath, pane.directoryPath + "/missing.png", fifo, broken] {
            browser.open(.view(path))
            try await waitFor { !pane.statusMessage.isEmpty }
            #expect(browser.activePane === pane && browser.panes.count == 1 && pane.mediaView == nil && pane.fileEditor == nil)
            #expect(pane.cursorIndex == 0)
            pane.setStatus("")
        }
        for path in [fifo, broken] { try FileManager.default.removeItem(atPath: path) }
        // 未保存の本文も残す。
        let files = try await addMedia(["a.wav"], in: browser)
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys("x", in: window)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        #expect(pane.editorDirty && browser.activePane !== pane)
        try sendEditorKeys("q", in: window)
        #expect(browser.activePane === pane && window.firstResponder === pane.fileEditor?.textView)
    }
}

@Test @MainActor func enterShowsMediaInThePaneAndReturnsToTheList() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        var opened: [URL] = []
        pane.openExternally = { opened.append($0) }
        let file = try #require(try await addMedia(["z.wav"], in: browser).first)
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView?.url.lastPathComponent == "z.wav" }
        let media = try #require(pane.mediaView)
        let row = pane.cursorIndex
        #expect(browser.panes.count == 1 && title(browser) == "z.wav" && opened.isEmpty)
        try await waitFor { media.isPlaying }
        try sendEditorKeys(" ", in: window)
        #expect(!media.isPlaying)
        // 背後の一覧のカーソルは動かない。取り消せる操作が無ければ、u でも一覧へ戻らない。
        try sendEditorKeys("jkggGlu", in: window)
        #expect(pane.statusMessage == "取り消せる操作がありません")
        #expect(pane.cursorIndex == row && pane.mediaView === media && FileManager.default.fileExists(atPath: file.path))
        try sendEditorKeys("gx", in: window)
        #expect(opened.map(\.lastPathComponent) == ["z.wav"] && pane.mediaView === media)
        try sendEditorKeys("\u{1b}", in: window)
        #expect(pane.mediaView == nil && window.firstResponder === pane.table && pane.cursorIndex == row)
        #expect(title(browser) == "~")
        #expect(browser.preview.view.window === window)
        // 一覧の gx は、表示せずに既定のアプリで開く。
        try sendEditorKeys("gx", in: window)
        #expect(opened.count == 2 && pane.mediaView == nil)
    }
}

@Test @MainActor func backAndForwardTravelBetweenTheListAndMedia() async throws {
    let window = ListClickWindow()
    try await withBrowser(window: window) { browser, _ in
        let pane = browser.activePane
        let root = pane.directoryPath, folder = root + "/media"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        for name in ["a.wav", "z.wav"] { try silence(seconds: 30).write(to: URL(filePath: folder + "/" + name)) }
        browser.open(.reveal(folder))
        try await waitFor { pane.directoryPath == folder && pane.table.numberOfRows == 2 && !pane.isLoading }
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView != nil }
        let row = pane.cursorIndex
        let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
        try #require(buttons.map(\.isEnabled) == [true, false, true])
        #expect(buttons.allSatisfy { !$0.isHidden })
        // 表示の先は無いので、進んでも変わらない。
        try send("i", code: 34, modifiers: .command, to: window)
        #expect(pane.mediaView != nil && pane.statusMessage == "次のフォルダがありません")
        // 長押ししても、一覧の前のフォルダまでは戻らない。
        try send("o", code: 31, modifiers: .command, to: window)
        try send("o", code: 31, modifiers: .command, isARepeat: true, to: window)
        #expect(pane.mediaView == nil && pane.cursorIndex == row && pane.directoryPath == folder && !pane.isLoading)
        #expect(window.firstResponder === pane.table && browser.activePane === pane)
        let forward = try #require(buttons.first { $0.key == KeyStroke("i", modifiers: .command) })
        try #require(forward.isEnabled && !forward.isHidden)
        forward.performClick(nil)
        try await waitFor { pane.mediaView?.url.lastPathComponent == "z.wav" }
        #expect(!forward.isEnabled)
        buttons[2].performClick(nil)
        #expect(pane.mediaView == nil && pane.directoryPath == folder && !pane.holdsLastKey)
        // カーソルを動かしてから進んでも、同じファイルを表示する。
        try sendEditorKeys("gg", in: window)
        try send("i", code: 34, modifiers: .control, to: window)
        try await waitFor { pane.mediaView?.url.lastPathComponent == "z.wav" }
        #expect(pane.cursorIndex == row)
        // 前のフォルダまで戻ると、続けて2回進んで同じファイルを表示する。
        for _ in 0..<2 { try send("o", code: 31, modifiers: .command, to: window) }
        try await waitFor { pane.directoryPath == root && !pane.isLoading }
        for _ in 0..<2 { try send("i", code: 34, modifiers: .command, to: window) }
        try await waitFor { pane.mediaView != nil }
        #expect(pane.directoryPath == folder)
        // フォルダを読む間に別のキーを打つと、フォルダへは移るが、ファイルは表示しない。
        for _ in 0..<2 { try send("o", code: 31, modifiers: .command, to: window) }
        try await waitFor { pane.directoryPath == root && !pane.isLoading }
        for _ in 0..<2 { try send("i", code: 34, modifiers: .command, to: window) }
        try sendEditorKeys("\u{1b}", in: window)
        try await waitFor { pane.directoryPath == folder && !pane.isLoading }
        try await Task.sleep(for: .milliseconds(200))
        #expect(pane.mediaView == nil)
        // ファイルを確かめる間のクリックでもやめる。
        try send("i", code: 34, modifiers: .command, to: window)
        #expect(!forward.isEnabled)
        pane.invalidateFeedback()
        await pane.fileRead?.value
        #expect(pane.mediaView == nil && forward.isEnabled)
        // Escで戻っても進める。消えたファイルは表示せず、理由を示す。
        try send("i", code: 34, modifiers: .command, to: window)
        try await waitFor { pane.mediaView != nil }
        try sendEditorKeys("\u{1b}", in: window)
        #expect(pane.mediaView == nil && browser.panes.count == 1)
        try FileManager.default.removeItem(atPath: folder + "/z.wav")
        try #require(forward.isEnabled)
        forward.performClick(nil)
        try await waitFor { pane.statusMessage == "z.wav を表示できません" }
        #expect(pane.mediaView == nil && !forward.isEnabled)
    }
}

// NSButtonの同期トラッキングを省き、マウスを離すまでの間に履歴の読み込みを完了させる。
@MainActor private final class HeldBackWindow: BrowserWindow {
    var pressed: FolderNavigationButton?

    override func sendAppKitEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            pressed = contentView?.superview?.hitTest(event.locationInWindow) as? FolderNavigationButton
        } else {
            super.sendAppKitEvent(event)
        }
    }
}

@Test @MainActor func holdingBackDuringHistoryReadAndMediaCheckStopsAtImageFolder() async throws {
    let window = HeldBackWindow()
    try await withBrowser(window: window) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "images", directoryHint: .isDirectory)
        let image = folder.appending(component: "image.webp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: GitLoadingView.artworkURL("git-loading-sparrow"), to: image)
        pane.open(path: folder.path)
        try await waitFor { !pane.isLoading && pane.previewEntry?.name == image.lastPathComponent }
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.mediaView?.url == image }
        pane.open(path: root.path)
        try await waitFor { !pane.isLoading && pane.directoryPath == root.path }
        let back = try #require(pane.view.subviews.compactMap { $0 as? FolderNavigationButton }.first)
        for readingFolder in [true, false] {
            if readingFolder {
                back.performClick(nil)
            } else {
                // 一覧から画像へ進むときはフォルダの読み込みがなく、すぐにファイルの確認に入る。
                try send("i", code: 34, modifiers: .command, to: window)
            }
            try #require(pane.isLoading == readingFolder && pane.mediaView == nil && back.isEnabled)
            window.contentView?.layoutSubtreeIfNeeded()
            let rect = back.convert(back.bounds, to: nil)
            window.sendEvent(try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: rect.midX, y: rect.midY),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 2, pressure: 1)))
            try #require(window.pressed === back)
            try await waitFor { pane.mediaView?.url == image }
            window.pressed?.performClick(nil)
            window.pressed = nil
            try #require(pane.mediaView == nil && !pane.isLoading && pane.directoryPath == folder.path)
            #expect(pane.saved.cursorPath == image.path && back.isEnabled)
        }
    }
}

private enum HistoryInput: CaseIterable { case keyboard, pathButtons, sideButtons }

@Test(arguments: HistoryInput.allCases) @MainActor
private func historyThroughImageKeepsButtonsInPlace(_ input: HistoryInput) async throws {
    let window = ListClickWindow()
    try await withBrowser(window: window) { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let image = root.appending(component: "z.webp")
        let other = root.appending(component: "other", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: GitLoadingView.artworkURL("git-loading-sparrow"), to: image)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading }
        let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
        try #require(buttons.count == 3)
        @MainActor func frames() -> [NSRect] {
            window.contentView?.layoutSubtreeIfNeeded()
            return buttons.map { $0.convert($0.bounds, to: nil) }
        }
        let positions = frames()
        @MainActor func navigate(forward: Bool, count: Int) throws {
            switch input {
            case .keyboard:
                try send(forward ? "i" : "o", code: forward ? 34 : 31, modifiers: .command, to: window)
            case .pathButtons:
                // 一覧での位置を使い続ける。2回目がパスの入力に変わらないことも確かめる。
                let rect = positions[forward ? 1 : 0]
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: rect.midX, y: rect.midY),
                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        eventNumber: count, clickCount: count, pressure: 1))
                    window.sendEvent(event)
                }
            case .sideButtons:
                let point = pane.view.convert(NSPoint(x: 60, y: 70), to: nil)
                try window.sendSideButton(forward ? 4 : 3, at: point)
            }
            #expect(!pane.isChoosingLocation && !pane.holdsLastKey)
        }
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView?.url == image }
        #expect(buttons.map(\.isEnabled) == [true, false, true])
        pane.open(path: other.path)
        try await waitFor { pane.directoryPath == other.path && !pane.isLoading }
        #expect(frames() == positions)
        try navigate(forward: false, count: 1)
        try await waitFor { pane.mediaView?.url == image }
        #expect(frames() == positions)
        #expect(buttons.allSatisfy { !$0.isHidden && $0.isEnabled })
        try navigate(forward: false, count: 2)
        try #require(pane.mediaView == nil && pane.directoryPath == root.path && window.firstResponder === pane.table)
        #expect(pane.saved.cursorPath == image.path && buttons.map(\.isEnabled) == [false, true, true])
        let row = try #require(pane.cursorIndex)
        try send("k", code: 40, to: window)
        try send("k", code: 40, isARepeat: true, to: window)
        #expect(pane.cursorIndex == row - 2)
        try navigate(forward: true, count: 1)
        try await waitFor { pane.mediaView?.url == image }
        try navigate(forward: true, count: 2)
        try await waitFor { pane.directoryPath == other.path && !pane.isLoading }
        #expect(pane.mediaView == nil && !buttons[1].isEnabled)
    }
}

@Test(arguments: ["h", "-", "Ctrl+O"]) @MainActor
func folderKeysShowTheListInTheExternalMediaTab(key: String) async throws {
    try await withBrowser { browser, window in
        let origin = browser.activePane
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        if key == "Ctrl+O" {
            try send("o", code: 31, modifiers: .control, to: window)
        } else {
            try sendEditorKeys(key, in: window)
            window.sendEvent(try editorKeyEvent(key, [], key, isARepeat: true, in: window))
        }
        #expect(browser.activePane === pane && browser.panes.count == 2 && pane.mediaView == nil)
        #expect(pane.directoryPath == origin.directoryPath && pane.saved.cursorPath == files[0].path)
        #expect(window.firstResponder === pane.table && !pane.isLoading)
        // 開いたばかりのタブなので、戻る先は無い。
        try send("o", code: 31, modifiers: .command, to: window)
        #expect(pane.statusMessage == "戻る先のフォルダがありません" && !pane.isLoading)
        // 一覧へ移ったタブは利用者が使い始めているので、次のファイルは新しいタブで開く。
        browser.open(.view(files[1].path))
        try await waitFor { browser.activePane.mediaView?.url == files[1] }
        #expect(browser.activePane !== pane && browser.panes.count == 3)
    }
}

@Test(arguments: ["\u{1b}", "h"]) @MainActor
func splitMediaClosesWithEscapeAndShowsItsFolderWithH(key: String) async throws {
    try await withBrowser { browser, window in
        let origin = browser.activePane
        _ = try await addMedia(["z.wav"], in: browser)
        try sendEditorKeys("G", in: window)
        try send("\r", code: 36, modifiers: .command, to: window)
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        #expect(pane !== origin && origin.workspace?.panes.count == 2)
        try sendEditorKeys(key, in: window)
        if key == "h" {
            #expect(browser.activePane === pane && pane.mediaView == nil && pane.cursorIndex == origin.cursorIndex)
            try send("o", code: 31, modifiers: .command, to: window)
            #expect(pane.statusMessage == "戻る先のフォルダがありません" && !pane.isLoading)
        } else {
            #expect(browser.activePane === origin && origin.workspace?.panes.count == 1)
        }
    }
}

/// 描く範囲がビューの外まで届いても、隣のペインを塗りつぶさない。
@Test @MainActor func mediaBackgroundStaysInsideItsPane() throws {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let view = MediaView(url: URL(filePath: "/none.png"), kind: .quickLook, fileSystem: LocalFileSystem(recycle: { $0 }))
    view.frame = NSRect(x: 0, y: 0, width: 20, height: 40)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    view.draw(NSRect(x: -20, y: -20, width: 80, height: 80))
    NSGraphicsContext.restoreGraphicsState()
    #expect(bitmap.colorAt(x: 10, y: 20)?.alphaComponent == 1)
    #expect(bitmap.colorAt(x: 30, y: 20)?.alphaComponent == 0)
}

@Test @MainActor func listInputsOpenOverMediaAndLeadToAnotherFolder() async throws {
    try await withBrowser { browser, window in
        let origin = browser.activePane
        let folder = URL(filePath: origin.directoryPath + "/other", directoryHint: .isDirectory)
        let files = try await addMedia(["a.wav"], in: browser)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        let media = try #require(pane.mediaView)
        for key in ["f", "z", "e", "r", "i", "a"] {
            try sendEditorKeys(key, in: window)
            #expect(pane.isChoosingLocation && pane.mediaView === media, "\(key)")
            // 長押しの続きを入力欄へ渡さない。
            window.sendEvent(try editorKeyEvent(key, [], key, isARepeat: true, in: window))
            let editor = try #require(window.firstResponder as? NSTextView)
            #expect(editor.string == (key == "a" ? pane.directoryPath + "/" : ""), "\(key)")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            #expect(!pane.isChoosingLocation && pane.mediaView === media && window.firstResponder === media, "\(key)")
        }
        // 右のペインに開くと、表示は元のペインに残る。
        try send("l", code: 37, modifiers: .command, to: window)
        var editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(folder.path, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try send("\r", code: 36, modifiers: .command, to: window)
        try await waitFor { browser.activePane !== pane && browser.activePane.directoryPath == folder.path }
        #expect(pane.mediaView === media && browser.activePane.mediaView == nil)
        try sendEditorKeys("q", in: window)
        #expect(browser.activePane === pane && window.firstResponder === media)
        // 同じペインで開くと、表示を終えて移る。
        try send("l", code: 37, modifiers: .command, to: window)
        editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(folder.path, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == folder.path && !pane.isLoading }
        #expect(pane.mediaView == nil && window.firstResponder === pane.table && title(browser) == "other")
        // 戻ると、表示していたファイルをもう一度表示する。
        try send("o", code: 31, modifiers: .command, to: window)
        try await waitFor { pane.mediaView?.url == files[0] }
        #expect(pane.directoryPath == origin.directoryPath && pane.saved.cursorPath == files[0].path)
    }
}

@Test @MainActor func historyReturnsToMediaFromTheNextFolder() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(pasteboard: board) { browser, window in
        let pane = browser.activePane
        let root = pane.directoryPath, folder = URL(filePath: root + "/other", directoryHint: .isDirectory)
        _ = try await addMedia(["z.wav"], in: browser)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView != nil && !pane.isLoading }
        @MainActor func back() throws { try send("o", code: 31, modifiers: .command, to: window) }
        @MainActor func forward() throws { try send("i", code: 34, modifiers: .command, to: window) }
        @MainActor func isShown() -> Bool { pane.mediaView?.url.lastPathComponent == "z.wav" && window.firstResponder === pane.mediaView }
        @MainActor func isOther() -> Bool { pane.directoryPath == folder.path && !pane.isLoading && pane.mediaView == nil }
        try send("l", code: 37, modifiers: .command, to: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(folder.path, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor(isOther)

        // 表示と先のフォルダを行き来する。
        for _ in 0..<2 {
            try back()
            try await waitFor(isShown)
            try forward()
            #expect(isShown())
            try await waitFor(isOther)
            #expect(window.firstResponder === pane.table)
        }
        // 続けて2回戻ると、表示の下の一覧に留まる。そこから2回進むと、先のフォルダに着く。
        for _ in 0..<2 { try back() }
        try await waitFor { pane.directoryPath == root && !pane.isLoading }
        try await Task.sleep(for: .milliseconds(200))
        #expect(pane.mediaView == nil && window.firstResponder === pane.table)
        for _ in 0..<2 { try forward() }
        try await waitFor(isOther)
        // ファイルを確かめる間に戻っても、一覧に留まる。
        try back()
        try await waitFor(isShown)
        try back()
        try forward()
        try back()
        try await Task.sleep(for: .milliseconds(200))
        #expect(pane.mediaView == nil && pane.directoryPath == root && pane.statusMessage.isEmpty)
        // 先のフォルダを読む間にEscを打つと、表示を終えて一覧に留まる。戻ると、進んでから戻る。
        try forward()
        try await waitFor(isShown)
        try forward()
        try sendEditorKeys("\u{1b}", in: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(pane.mediaView == nil && pane.directoryPath == root && !pane.isLoading)
        try forward()
        try await waitFor(isShown)
        try forward()
        try back()
        try await waitFor { !pane.isLoading && isShown() }
        // yp の途中で先のフォルダへ替わると p だけの貼り付けになるので、別のキーを打ったら表示に留まる。
        try forward()
        try sendEditorKeys("y", in: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(isShown() && !pane.isLoading)
        try sendEditorKeys("p", in: window)
        #expect(isShown() && board.string(forType: .string) == root + "/z.wav")
        // 先のフォルダを読む間にほかのタブへ移っても、表示に留まる。
        try sendEditorKeys("tgT", in: window)
        #expect(browser.activePane === pane && isShown())
        @MainActor func leaveTabAndReturn() throws {
            for active in [false, true] {
                try send("\t", code: 48, modifiers: .control, to: window)
                #expect((browser.activePane === pane) == active)
            }
        }
        try forward()
        try leaveTabAndReturn()
        try await Task.sleep(for: .milliseconds(200))
        #expect(isShown() && !pane.isLoading)
        // ファイルを確かめる間に移ってもやめる。続けて進むと、先のフォルダへ飛ばさずに表示する。
        try back()
        try forward()
        try leaveTabAndReturn()
        #expect(pane.mediaView == nil)
        try forward()
        try await waitFor(isShown)
        // ファイルを経由して先のフォルダを読む間に移っても、戻るとファイルを表示する。
        try back()
        for _ in 0..<2 { try forward() }
        try leaveTabAndReturn()
        try await waitFor(isOther)
        try back()
        try await waitFor(isShown)
        // 戻った先のファイルが置き換わっていたら、選び直すまでゴミ箱へ移さない。
        try forward()
        try await waitFor(isOther)
        try FileManager.default.removeItem(atPath: root + "/z.wav")
        // 消した番号の使い回しを避けて、別のファイルIDにする。
        for name in ["tmp", "z.wav"] { try silence(seconds: 1).write(to: URL(filePath: root + "/" + name)) }
        try back()
        try await waitFor(isShown)
        try sendEditorKeys("dd", in: window)
        #expect(pane.mediaView == nil && !pane.isOperating && FileManager.default.fileExists(atPath: root + "/z.wav"))
        #expect(pane.statusMessage.contains("z.wav"))
        // 消えたファイルは表示せず、次は先のフォルダへ進む。
        try FileManager.default.removeItem(atPath: root + "/z.wav")
        try forward()
        try await waitFor { pane.statusMessage == "z.wav を表示できません" }
        let buttons = pane.view.subviews.compactMap { $0 as? FolderNavigationButton }
        #expect(buttons.map(\.isEnabled) == [false, true, true])
        try forward()
        try await waitFor(isOther)
    }
}

@Test @MainActor func replacedHiddenMediaFromHistoryNeedsReselection() async throws {
    try await withBrowser { browser, window in
        let root = browser.activePane.directoryPath
        let file = URL(filePath: root + "/.a.wav", directoryHint: .notDirectory)
        try silence(seconds: 30).write(to: file)
        browser.open(.view(file.path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        try send("l", code: 37, modifiers: .command, to: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("/", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitFor { pane.directoryPath == "/" && !pane.isLoading }
        try sendEditorKeys(".", in: window)
        try await waitFor { !pane.isLoading }
        try FileManager.default.removeItem(at: file)
        // 消した番号の使い回しを避けて、別のファイルIDにする。
        for name in ["tmp", ".a.wav"] { try silence(seconds: 1).write(to: URL(filePath: root + "/" + name)) }
        try send("o", code: 31, modifiers: .command, to: window)
        try await waitFor { pane.mediaView != nil && !pane.isLoading }
        #expect(pane.saved.cursorPath == file.path)
        try sendEditorKeys("dd", in: window)
        #expect(pane.mediaView == nil && !pane.isOperating && FileManager.default.fileExists(atPath: file.path))
        #expect(pane.statusMessage.contains(".a.wav"))
    }
}

@Test @MainActor func listCommandsUseTheShownMedia() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let origin = browser.activePane
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        let media = try #require(pane.mediaView)
        try sendEditorKeys("yf", in: window)
        try await waitFor { board.string(forType: .string) == "a.wav" }
        try sendEditorKeys("yy", in: window)
        try await waitFor { !pane.isOperating && board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) }
        #expect((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.lastPathComponent) == ["a.wav"])
        #expect(pane.mediaView === media && window.firstResponder === media)
        // 分割すると、両方のペインに表示する。
        try await waitFor { !pane.isLoading }
        try send("\r", code: 36, modifiers: .command, to: window)
        try await waitFor { browser.activePane !== pane && browser.activePane.mediaView?.url == files[0] }
        #expect(pane.mediaView === media)
        try sendEditorKeys("q", in: window)
        #expect(browser.activePane === pane && pane.mediaView === media)
        // ファイルを読む間に次のキーを打つと、あとから分割しない。メニューのキーとして届くCtrl+Enterも受ける。
        let controlEnter = try editorKeyEvent("\r", .control, "\r", in: window)
        window.contextMenuKeyDown(controlEnter)
        try await waitFor { browser.activePane !== pane && browser.activePane.mediaView?.url == files[0] }
        try sendEditorKeys("q", in: window)
        #expect(browser.activePane === pane)
        // パスをクリックして入力を始め、取り消したときも同じ。
        for clicksPath in [false, true] {
            let previous = pane.fileRead
            window.contextMenuKeyDown(controlEnter)
            let pending = try #require(pane.fileRead)
            #expect(pending != previous)
            if clicksPath {
                let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
                path.beginEditing?()
                #expect(pane.isChoosingLocation)
                (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                #expect(!pane.isChoosingLocation)
            } else {
                try sendEditorKeys("j", in: window)
            }
            await pending.value
            #expect(browser.activePane === pane && pane.workspace?.panes.count == 1)
        }
        // Ctrl+Wを取り消した⌘⌫の長押しで、ゴミ箱へ移さない。読み込み中はゴミ箱を受けないので、終わりを待つ。
        try await waitFor { !pane.isLoading }
        try send("w", code: 13, modifiers: .control, to: window)
        for isARepeat in [false, true] {
            let delete = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
                charactersIgnoringModifiers: "\u{7f}", isARepeat: isARepeat, keyCode: 51))
            #expect(window.performKeyEquivalent(with: delete))
        }
        #expect(pane.mediaView === media && !pane.isOperating)
        // 読み込み中に断った yp の長押しを、貼り付けにしない。
        pane.reload()
        try #require(pane.isLoading)
        try sendEditorKeys("yp", in: window)
        window.sendEvent(try editorKeyEvent("p", [], "p", isARepeat: true, in: window))
        #expect(pane.mediaView === media)
        // 前の読み込みに次の再読み込みがまとめられると、置き換える前の一覧が残る。
        try await waitFor { !pane.isLoading }
        // 同じパスへ置かれた別のファイルや、消えたファイルの代わりにカーソルの移った行を対象にしない。
        for replaces in [true, false] {
            try FileManager.default.removeItem(at: files[0])
            if replaces {
                // 消した番号の使い回しを避けて、別のファイルIDにする。
                try silence(seconds: 1).write(to: files[0].appendingPathExtension("tmp"))
                try silence(seconds: 1).write(to: files[0])
            }
            pane.reload()
            try await waitFor { !pane.isLoading }
            try sendEditorKeys("dd", in: window)
            #expect(pane.mediaView === media && !pane.isOperating)
            #expect(pane.statusMessage == "表示中のファイルが一覧と一致しません。一覧で選び直してください")
        }
        #expect(FileManager.default.fileExists(atPath: files[1].path) && origin.mediaView == nil)
    }
}

@Test @MainActor func createFolderFromMediaReturnsToListBeforeEditingName() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let files = try await addMedia(["a.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        let create = try editorKeyEvent("n", [.command, .shift], "N", in: window)
        try sendEditorKeys("g?", in: window)
        let browserWindow = try #require(window as? BrowserWindow)
        try #require(browserWindow.keymap != nil)
        _ = window.performKeyEquivalent(with: create)
        #expect(browserWindow.keymap != nil && pane.mediaView != nil && pane.inputMode == .navigation)
        try send("\u{1b}", code: 53, to: window)
        try #require(window.performKeyEquivalent(with: create))
        try #require(pane.mediaView == nil && pane.inputMode == .textEntry && browser.activePane === pane)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("新規", replacementRange: editor.selectedRange())
        try send("\r", code: 36, to: window)
        try await waitFor { !pane.isLoading && !pane.isOperating }
        #expect(pane.previewEntry?.name == "新規" && pane.previewEntry?.isDirectory == true)
    }
}

@Test(arguments: ["dd", "c", "o", "v", "/", "s", ".", ",m"]) @MainActor
func commandsThatNeedRowsReturnToTheListFirst(keys: String) async throws {
    try await withBrowser { browser, window in
        let origin = browser.activePane
        let files = try await addMedia(["a.wav", "b.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let pane = browser.activePane
        try sendEditorKeys(keys, in: window)
        #expect(pane.mediaView == nil && browser.activePane === pane && browser.panes.count == 2)
        switch keys {
        case "dd":
            // テストのゴミ箱は受け付けないので、項目は残り、理由を示す。
            try await waitFor { !pane.isOperating }
            #expect(pane.statusMessage.contains("a.wav") && FileManager.default.fileExists(atPath: files[0].path))
        case "c": #expect((window.firstResponder as? NSTextView)?.string == "a.wav")
        case "o", "/": #expect((window.firstResponder as? NSTextView)?.string == "")
        case "s": #expect(pane.workspace?.isJumping == true)
        case "v": #expect(pane.table.selectedRow == pane.cursorIndex && pane.saved.cursorPath == files[0].path)
        default:
            try await waitFor { !pane.isLoading }
            #expect(pane.saved.cursorPath == files[0].path && window.firstResponder === pane.table)
        }
        #expect(origin.mediaView == nil)
    }
}

@Test @MainActor func quitClosesTheMediaTabUnlessItIsTheLast() async throws {
    try await withBrowser { browser, window in
        let origin = browser.activePane
        _ = try await addMedia(["z.wav"], in: browser)
        try sendEditorKeys("t", in: window)
        let pane = browser.activePane
        try await waitFor { !pane.isLoading }
        // 一覧から開いた表示でも、q はタブを閉じる。
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView != nil }
        try sendEditorKeys("q", in: window)
        #expect(browser.activePane === origin && browser.panes.count == 1)
        // 最後のタブでは一覧へ戻る。長押しでアプリを隠さない。
        try sendEditorKeys("G\r", in: window)
        try await waitFor { origin.mediaView != nil }
        try sendEditorKeys("q", in: window)
        window.sendEvent(try editorKeyEvent("q", [], "q", isARepeat: true, in: window))
        #expect(origin.mediaView == nil && browser.activePane === origin && window.firstResponder === origin.table)
    }
}

@Test @MainActor func externalPathsLeaveTheMediaView() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let files = try await addMedia(["a.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil }
        let pane = browser.activePane
        browser.open(.edit(pane.directoryPath + "/3.txt"))
        try await waitFor { pane.fileEditor != nil }
        #expect(pane.mediaView == nil && browser.activePane === pane && title(browser) == "3.txt")
        #expect(window.firstResponder === pane.fileEditor?.textView)
    }
}

@Test @MainActor func mediaPanesAreRestoredAsLists() async throws {
    try await withBrowser { browser, _ in
        let files = try await addMedia(["a.wav"], in: browser)
        browser.open(.view(files[0].path))
        try await waitFor { browser.activePane.mediaView != nil && !browser.activePane.isLoading }
        let saved = browser.activePane.saved
        #expect(saved.path == browser.activePane.directoryPath && saved.cursorPath == files[0].path)
    }
}
