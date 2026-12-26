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
        try await waitFor { browser.activePane.mediaView != nil }
        let pane = browser.activePane
        var opened = 0
        pane.openExternally = { _ in opened += 1 }
        try sendEditorKeys("g", in: window)
        #expect(pane.mediaView?.pendingKeys.isEmpty == false)
        AppDelegate(browser: browser).applicationDidResignActive(
            Notification(name: NSApplication.didResignActiveNotification, object: NSApp))
        try sendEditorKeys("x", in: window)
        #expect(opened == 0)
        // 表示中に使わないキーは待たないので、続く q で終わる。
        try sendEditorKeys("dq", in: window)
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
        // 背後の一覧のカーソルと項目は、一覧のキーで変わらない。
        try sendEditorKeys("jddox", in: window)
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
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = pane.directoryPath, folder = root + "/media"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        for name in ["a.wav", "z.wav"] { try silence(seconds: 30).write(to: URL(filePath: folder + "/" + name)) }
        browser.open(.reveal(folder))
        try await waitFor { pane.directoryPath == folder && pane.table.numberOfRows == 2 && !pane.isLoading }
        try sendEditorKeys("G\r", in: window)
        try await waitFor { pane.mediaView != nil }
        let row = pane.cursorIndex
        // 表示の先は無いので、進んでも変わらない。
        try send("i", code: 34, modifiers: .command, to: window)
        #expect(pane.mediaView != nil)
        // 長押ししても、一覧の前のフォルダまでは戻らない。
        try send("o", code: 31, modifiers: .command, to: window)
        try send("o", code: 31, modifiers: .command, isARepeat: true, to: window)
        #expect(pane.mediaView == nil && pane.cursorIndex == row && pane.directoryPath == folder && !pane.isLoading)
        #expect(window.firstResponder === pane.table && browser.activePane === pane)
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
        pane.invalidateFeedback()
        try await Task.sleep(for: .milliseconds(200))
        #expect(pane.mediaView == nil)
        // Escで戻っても進める。消えたファイルは表示せず、理由を示す。
        try send("i", code: 34, modifiers: .command, to: window)
        try await waitFor { pane.mediaView != nil }
        try sendEditorKeys("\u{1b}", in: window)
        #expect(pane.mediaView == nil && browser.panes.count == 1)
        try FileManager.default.removeItem(atPath: folder + "/z.wav")
        try send("i", code: 34, modifiers: .command, to: window)
        try await waitFor { pane.statusMessage == "z.wav を表示できません" }
        #expect(pane.mediaView == nil)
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
