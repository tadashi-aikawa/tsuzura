import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

/// 空のファイルは消えたファイルと同じ扱いになる。すべて省略した設定は、コメントだけのファイルで渡す。
private let defaults = "# 既定\n"

@MainActor
private final class HotKeys {
    /// 新しい登録を受け付けるか。一度外したキーの登録し直しも、同じく失敗させる。
    var accepting = true
    private(set) var active: [GlobalHotKey] = []

    func register(_ binding: GlobalHotKey, action: @escaping @MainActor () -> Void) -> (() -> Void)? {
        guard accepting else { return nil }
        active.append(binding)
        return { self.active.removeAll { $0 == binding } }
    }
}

@MainActor
private struct ConfigFixture {
    let browser: BrowserWindowController
    let window: NSWindow
    let url: URL
    let hotKeys: HotKeys
    let reloader: ConfigReloader

    func save(_ toml: String, atomically: Bool = true) throws {
        try Data(toml.utf8).write(to: url, options: atomically ? .atomic : [])
    }
}

/// 一時フォルダの設定ファイルを監視しながらウィンドウを操作する。
@MainActor
private func withConfig(_ toml: String?, fixtureExtension: String = "txt", authors: GitAuthorImages = .shared,
                        system: ConfigWatcher.System = ConfigWatcher.System(),
                        _ test: @MainActor (ConfigFixture) async throws -> Void) async throws {
    let appearance = NSApplication.shared.appearance
    defer {
        PaneFont.configure([:])
        GitAuthorImages.shared.launch(with: GitAuthorFaces())
        NSApp.appearance = appearance
    }
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let url = TsuzuraConfig.fileURL(in: home)
    try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: home) }
    if let toml { try Data(toml.utf8).write(to: url) }
    try await withBrowser(fixtureExtension: fixtureExtension) { browser, window in
        let hotKeys = HotKeys()
        let controller = GlobalHotKeyController(browser: browser, register: hotKeys.register)
        let reloader = ConfigReloader(url: url, home: home, browser: browser, globalHotKey: controller,
                                      authors: authors, delay: .milliseconds(50), system: system)
        try await waitFor {
            browser.activePane.operations.autoFetchFolders != nil || !browser.activePane.statusMessage.isEmpty
        }
        try await test(ConfigFixture(browser: browser, window: window, url: url, hotKeys: hotKeys, reloader: reloader))
        withExtendedLifetime(reloader) {}
    }
}

/// カーソルのある表示行の、表示範囲の上端からの高さ。
@MainActor
private func cursorY(in editor: FileEditorView) throws -> CGFloat {
    let line = try #require(editor.textView.lineFragment(at: editor.model.cursor))
    return line.minY - editor.scrollView.contentView.bounds.minY
}

@Test @MainActor func savedConfigUpdatesFontsAndAppearanceWithoutTouchingAnUnsavedEditor() async throws {
    try await withConfig("[fonts]\neditor = { size = 14 }\n") { fixture in
        let (browser, window) = (fixture.browser, fixture.window)
        let pane = browser.activePane
        #expect(PaneFont.editor.pointSize == 14)
        let file = try #require(pane.previewEntry?.url)
        try Data((1...300).map { "line \($0)\n" }.joined().utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("150Gzzxl", in: window)
        let (text, cursor, selection) = (editor.model.text, editor.model.cursor, editor.textView.selectedRange())
        let y = try cursorY(in: editor)
        #expect(y > 0)

        // 置き換えと上書きのどちらで保存しても、続けて反映する。
        for (size, mode, name) in [(18, "dark", NSAppearance.Name.darkAqua), (11, "light", .aqua), (20, "dark", .darkAqua)] {
            try fixture.save("[fonts]\neditor = { size = \(size) }\nlist = { size = \(size) }\n[appearance]\nmode = '\(mode)'\n",
                             atomically: size != 11)
            try await waitFor { editor.textView.font?.pointSize == CGFloat(size) }
            #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name)
            #expect(PaneFont.list.pointSize == CGFloat(size))
            #expect(editor.model.text == text && editor.textView.string == text && pane.editorDirty)
            #expect(editor.model.cursor == cursor && editor.textView.selectedRange() == selection)
            #expect(window.firstResponder === editor.textView)
            // カーソルのある行は同じ高さに残る。
            #expect(abs(try cursorY(in: editor) - y) < 1)
        }
        #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("line 1\n"))
        try sendEditorKeys("u", in: window)
        #expect(!pane.editorDirty)
        try fixture.save(defaults)
        try await waitFor { editor.textView.font?.pointSize == 13 }
        #expect(NSApp.appearance == nil)
    }
}

@Test @MainActor func invalidConfigKeepsThePreviousSettingsUntilItIsFixed() async throws {
    try await withConfig("[fonts]\neditor = { size = 16 }\n[appearance]\nmode = 'dark'\n") { fixture in
        let pane = fixture.browser.activePane
        for (invalid, reason) in [
            ("[fonts\n", "TOMLの1行目"),
            ("[fonts]\neditor = { size = 99 }\n[appearance]\nmode = 'light'\n", "editor.size に8〜32"),
            ("[fonts]\neditor = { family = 'TSUZURA-Missing', size = 20 }\n", "editor.family が見つかりません"),
            ("[appearance]\nmode = 'light'\n[hotkey]\nglobal = 'a'\n", "グローバルホットキーの指定を読めません"),
        ] {
            try fixture.save(invalid)
            try await waitFor { try status(pane).contains(reason) }
            #expect(PaneFont.editor.pointSize == 16 && NSApp.appearance?.name == .darkAqua)
        }
        try fixture.save("[fonts]\neditor = { size = 18 }\n")
        try await waitFor { PaneFont.editor.pointSize == 18 }
        #expect(NSApp.appearance == nil && pane.statusMessage.isEmpty)

        // 同じファイルに使えるフォントもあれば、起動時と同じく見つからないものだけを飛ばす。
        try fixture.save("[fonts]\neditor = { family = ['TSUZURA-Missing', 'Menlo'], size = 19 }\n")
        try await waitFor { PaneFont.editor.pointSize == 19 }
        #expect(PaneFont.editor.familyName == "Menlo")
        #expect(try status(pane).contains("TSUZURA-Missing"))

        // 利用者の操作で出た別の知らせは消さない。
        pane.setStatus("別の知らせ")
        try fixture.save("[fonts]\neditor = { size = 15 }\n")
        try await waitFor { PaneFont.editor.pointSize == 15 }
        #expect(pane.statusMessage == "別の知らせ")
    }
}

@Test @MainActor func removedConfigKeepsRunningAndIsReadAgainWhenRecreated() async throws {
    try await withConfig("[fonts]\neditor = { size = 16 }\n") { fixture in
        let pane = fixture.browser.activePane
        try fixture.save("[fonts\n")
        try await waitFor { !pane.statusMessage.isEmpty }
        try FileManager.default.removeItem(at: fixture.url)
        // 誤りのあったファイルごと消えたら、知らせも消す。
        try await waitFor { pane.statusMessage.isEmpty }
        #expect(PaneFont.editor.pointSize == 16)
        try fixture.save("[fonts]\neditor = { size = 17 }\n[hotkey]\nglobal = 'opt+g'\n")
        try await waitFor { PaneFont.editor.pointSize == 17 }
        // 上書きの保存で、空にしてから書くまでに間が空いても、既定へ戻さない。
        for empty in ["", "\n"] {
            try fixture.save(empty, atomically: false)
            try await Task.sleep(for: .milliseconds(300))
            #expect(PaneFont.editor.pointSize == 17 && fixture.hotKeys.active == [GlobalHotKey("opt+g")])
        }
        try fixture.save("[fonts]\neditor = { size = 18 }\n", atomically: false)
        try await waitFor { PaneFont.editor.pointSize == 18 }
    }
}

@Test @MainActor func configCreatedAfterLaunchIsReflected() async throws {
    try await withConfig(nil) { fixture in
        #expect(PaneFont.editor.pointSize == 13)
        try fixture.save("[fonts]\neditor = { size = 17 }\n")
        try await waitFor { PaneFont.editor.pointSize == 17 }
    }
}

@Test @MainActor func savedConfigReplacesHotKeyAndSearchSettingsButNotAutoFetch() async throws {
    try await withConfig("[hotkey]\nglobal = 'ctrl+f'\n") { fixture in
        let (browser, keys) = (fixture.browser, fixture.hotKeys)
        let pane = browser.activePane
        #expect(keys.active == [GlobalHotKey("ctrl+f")])
        try sendEditorKeys("t", in: fixture.window)
        try await waitFor { browser.panes.count == 2 }
        try fixture.save("""
            [hotkey]
            global = 'opt+g'
            [grep]
            command = '/bin/rg'
            [git]
            repository_parents = ['/tmp/projects']
            auto_fetch_folders = ['/tmp']
            """)
        try await waitFor { keys.active == [GlobalHotKey("opt+g")] }
        // 裏のタブにも届く。自動fetchを許すフォルダだけは、起動時のまま変えない。
        #expect(browser.panes.allSatisfy { $0.grepCommand == "/bin/rg" })
        #expect(pane.operations.gitRepositoryParents.map(\.path) == ["/tmp/projects"])
        #expect(pane.operations.autoFetchFolders == [])

        // 新しいキーを登録できなければ、前のキーに触れず、ほかの項目だけを反映して知らせる。
        // 一度でも前のキーを外すと、登録し直しも失敗して両方を失う。
        keys.accepting = false
        try fixture.save("[hotkey]\nglobal = 'opt+h'\n[fonts]\neditor = { size = 17 }\n")
        try await waitFor { try status(browser.activePane).contains("グローバルホットキーを登録できません") }
        #expect(keys.active == [GlobalHotKey("opt+g")] && PaneFont.editor.pointSize == 17)
        keys.accepting = true
        try fixture.save("[hotkey]\nglobal = 'opt+j'\n")
        try await waitFor { keys.active == [GlobalHotKey("opt+j")] }
        #expect(browser.activePane.statusMessage.isEmpty)
        try fixture.save(defaults)
        try await waitFor { keys.active.isEmpty }
        #expect(browser.activePane.statusMessage.isEmpty)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil), arguments: [false, true])
@MainActor func autoFetchFoldersAreFixedEvenWhenTheConfigIsUnreadableAtLaunch(broken: Bool) async throws {
    try await withBrowser { browser, window in
        let operations = browser.activePane.operations
        var count = 0
        operations.executeAutoFetch = { _ in
            count += 1
            throw GitViewError.failed("通信しない")
        }
        let root = try repository(browser.activePane)
        try git(root, "remote", "add", "origin", "git@example.com:x/y.git")
        let valid = "[git]\nauto_fetch_folders = ['\(root.path)']\n"
        let home = root.appending(component: ".git", directoryHint: .isDirectory)
        let url = TsuzuraConfig.fileURL(in: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((broken ? "[git\n" : valid).utf8).write(to: url)
        _ = try await openGraph(browser, window)
        defer { PaneFont.configure([:]) }
        let controller = GlobalHotKeyController(browser: browser, register: { _, _ in {} })
        let reloader = ConfigReloader(url: url, home: home, browser: browser, globalHotKey: controller,
                                      delay: .milliseconds(50))
        if broken {
            try await waitFor { !browser.activePane.statusMessage.isEmpty }
            try Data((valid + "[fonts]\neditor = { size = 17 }\n").utf8).write(to: url, options: .atomic)
            try await waitFor { PaneFont.editor.pointSize == 17 }
            try await Task.sleep(for: .milliseconds(500))
            #expect(count == 0 && operations.autoFetchFolders == [])
        } else {
            // 起動時に読めた設定なら、同じ手順で始まる。
            try await waitFor { count == 1 }
        }
        withExtendedLifetime(reloader) {}
    }
}

/// 起動時の読み込みと保存が重なる。読んでいる最中に変わる場合と、読んだ結果を受け取る前に次の結果で上書きされる場合。
@Test(arguments: ["reading", "waiting"])
@MainActor func aSaveDuringTheLaunchReadDoesNotWidenConnections(_ timing: String) async throws {
    let fetched = FetchedImages()
    let images = GitAuthorImages(fetch: fetched.fetch)
    defer { PaneFont.configure([:]) }
    try await withBrowser { browser, _ in
        let home = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        let url = TsuzuraConfig.fileURL(in: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(defaults.utf8).write(to: url)
        let wider = Data("""
            [git]
            auto_fetch_folders = ['\(home.path)']
            [[git.authors]]
            name = 'A'
            image = 'https://example.com/a.png'
            [fonts]
            editor = { size = 17 }
            """.utf8)
        var system = ConfigWatcher.System()
        if timing == "reading" {
            system.read = { [read = system.read] url, home in
                let load = read(url, home)
                // 起動時の1回だけ、読み終えた直後に保存する。
                if (try? load.get())?.fonts.isEmpty == true { try? wider.write(to: url, options: .atomic) }
                return load
            }
        }
        images.start()
        let controller = GlobalHotKeyController(browser: browser, register: { _, _ in {} })
        let reloader = ConfigReloader(url: url, home: home, browser: browser, globalHotKey: controller,
                                      authors: images, delay: .milliseconds(50), system: system)
        if timing == "waiting" {
            // メインスレッドを空けずに、起動時の結果の上へ保存後の結果を重ねる。
            usleep(200_000)
            try wider.write(to: url, options: .atomic)
            usleep(400_000)
        }
        // 通信と関係の無い項目は、保存した内容になる。
        try await waitFor { PaneFont.editor.pointSize == 17 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(browser.activePane.operations.autoFetchFolders == [])
        #expect(fetched.calls.isEmpty)
        #expect(images.faces.face(email: "", name: "A") == 0)
        withExtendedLifetime(reloader) {}
    }
}

@Test @MainActor func unchangedItemsAreNotReflectedAgain() async throws {
    let find = PaneFont.findFont
    var found: [String] = []
    PaneFont.findFont = { found.append($0); return find($0, $1) }
    defer { PaneFont.findFont = find }
    func config(_ size: Int, _ comment: String, editor: String = "Menlo") -> String {
        """
        # \(comment)
        [fonts]
        editor = { family = '\(editor)', size = \(size) }
        list = { family = ['Menlo', 'Hiragino Sans'] }
        [grep]
        command = '/bin/rg'
        [git]
        repository_parents = ['/tmp/projects']
        [[git.authors]]
        name = 'A'
        image = '/faces/a.png'
        """
    }
    let images = GitAuthorImages(fetch: { _ in nil })
    try await withConfig(config(14, "起動"), authors: images) { fixture in
        let pane = fixture.browser.activePane
        var received = 0
        fixture.reloader.didReceive = { _ in received += 1 }
        #expect(found.count == 3)
        // 目印の値へ替えておき、代入し直されないことを見る。
        pane.grepCommand = "目印"
        pane.operations.gitRepositoryParents = []
        images.configure(GitAuthorFaces())
        found = []
        try fixture.save(config(14, "保存"))
        try await waitFor { received == 1 }
        #expect(found.isEmpty && pane.grepCommand == "目印")
        #expect(pane.operations.gitRepositoryParents.isEmpty && images.faces.isEmpty)

        // フォントが変わった保存では、検証と反映で1回ずつ引かない。
        try fixture.save(config(15, "大きさ"))
        try await waitFor { received == 2 }
        #expect(PaneFont.editor.pointSize == 15 && found.count == 3 && pane.grepCommand == "目印")

        // 見つからないフォントは、あとから入れることがある。同じ設定の保存でも引き直す。
        PaneFont.findFont = { $0 == "Helvetica" ? nil : find($0, $1) }
        try fixture.save(config(16, "無い", editor: "Helvetica"))
        try await waitFor { received == 3 }
        #expect(PaneFont.editor.pointSize == 15 && !pane.statusMessage.isEmpty)
        PaneFont.findFont = find
        try fixture.save(config(16, "入れた", editor: "Helvetica"))
        try await waitFor { received == 4 }
        #expect(PaneFont.editor.familyName == "Helvetica" && pane.statusMessage.isEmpty)
    }
}

private final class FetchedImages: @unchecked Sendable {
    private let lock = NSLock()
    private var requested: [GitAuthorFaces.Source] = []
    var calls: [GitAuthorFaces.Source] { lock.withLock { requested } }

    func fetch(_ source: GitAuthorFaces.Source) async -> Data? {
        lock.withLock { requested.append(source) }
        return Data("image".utf8)
    }
}

@Test @MainActor func savedAuthorsConnectOnlyToURLsReadAtLaunch() async throws {
    let fetched = FetchedImages()
    let images = GitAuthorImages(fetch: fetched.fetch)
    let known = GitAuthorFaces.Source.url(try #require(URL(string: "https://example.com/a.png")))
    func author(_ name: String, _ image: String) -> String { "[[git.authors]]\nname = '\(name)'\nimage = '\(image)'\n" }
    let launch = author("A", "https://example.com/a.png")
    try await withConfig(launch, authors: images) { fixture in
        images.start()
        try await waitFor { images.urls.count == 1 }
        #expect(fetched.calls == [known])
        try fixture.save(author("新しい", "https://example.org/new.png") + launch + author("同じURL", "https://example.com/a.png")
            + author("ファイル", "/faces/local.png"))
        try await waitFor { images.urls.count == 2 }
        // 新しいURLは読まない。起動時に読んだURLも、保存のたびに読み直さない。
        images.refresh()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fetched.calls.filter { $0 == known }.count == 1)
        #expect(Set(fetched.calls) == [known, .file("/faces/local.png")])
        // 作者との対応は、新しいURLの作者も含めてすぐ替わる。
        #expect(images.faces.face(email: "", name: "同じURL") == images.faces.face(email: "", name: "A"))
        #expect(images.urls["\(try #require(images.faces.face(email: "", name: "新しい")))"] == nil)
    }
}

@Test(arguments: ["queue", "open", "register"])
@MainActor func watchFailureIsShownAfterReadingTheConfig(_ failing: String) async throws {
    var system = ConfigWatcher.System()
    switch failing {
    case "queue": system.makeQueue = { errno = EMFILE; return -1 }
    case "open": system.open = { _ in errno = EMFILE; return -1 }
    default: system.register = { _, _ in errno = ENOMEM; return -1 }
    }
    try await withConfig("[fonts]\neditor = { size = 17 }\n", system: system) { fixture in
        try await waitFor { try status(fixture.browser.activePane).contains("設定ファイルの変更を監視できません") }
        #expect(PaneFont.editor.pointSize == 17)
    }
}

@Test(arguments: ["v", "V"])
@MainActor func visualSelectionKeepsItsCursorVisibleWhenTheFontGrows(_ mode: String) async throws {
    try await withConfig("") { fixture in
        let window = fixture.window
        let pane = fixture.browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data((1...300).map { "line \($0)\n" }.joined().utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        // 表示範囲の上のほうから下のほうまで選ぶ。
        try sendEditorKeys("100Gzt\(mode)20j", in: window)
        let y = try cursorY(in: editor)
        let selection = editor.textView.selectedRange()
        try fixture.save("[fonts]\neditor = { size = 28 }\n")
        try await waitFor { editor.textView.font?.pointSize == 28 }
        let clip = editor.scrollView.contentView.bounds
        let line = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        #expect(line.minY >= clip.minY - 1 && line.maxY <= clip.maxY + 1)
        #expect(abs(try cursorY(in: editor) - min(y, clip.height - editor.textView.lineHeight)) < 1)
        #expect(editor.textView.selectedRange() == selection && editor.model.row == 119)
    }
}

@Test @MainActor func repositoryScanIsNotReusedAfterTheParentsChange() async throws {
    let operations = PaneOperations()
    var scans: [(parents: [URL], reply: CheckedContinuation<Void, Never>)] = []
    operations.loadRepositories = { history, folders, parents in
        await withCheckedContinuation { reply in scans.append((parents, reply)) }
        return try await GitRepositories.load(history: history, folders: folders, parents: parents)
    }
    // 無いフォルダは `unreadableParents` に入る。どちらの設定で探したかを、これで見分ける。
    let (old, new) = (URL(filePath: "/tsuzura-missing/old"), URL(filePath: "/tsuzura-missing/new"))
    operations.gitRepositoryParents = [old]
    let first = Task { await operations.scanRepositories(in: VisitedFolders()) }
    try await waitFor { scans.count == 1 }
    operations.gitRepositoryParents = [new]
    let second = Task { await operations.scanRepositories(in: VisitedFolders()) }
    try await waitFor { scans.count == 2 }
    // 前の探索があとから終わっても、今の探索は使い回せる。
    scans[0].reply.resume()
    _ = await first.value
    let third = Task { await operations.scanRepositories(in: VisitedFolders()) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(scans.map(\.parents) == [[old], [new]])
    scans[1].reply.resume()
    #expect(await second.value.unreadableParents == [new])
    #expect(await third.value.unreadableParents == [new])
}

@Test @MainActor func editorAtTheTopStaysThereWhileTheCursorFits() async throws {
    try await withConfig("") { fixture in
        let window = fixture.window
        let pane = fixture.browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data((1...300).map { "line \($0)\n" }.joined().utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let clip = editor.scrollView.contentView
        try sendEditorKeys("5G", in: window)
        try #require(clip.bounds.minY == 0)
        try fixture.save("[fonts]\neditor = { size = 20 }\n")
        try await waitFor { editor.textView.font?.pointSize == 20 }
        #expect(clip.bounds.minY == 0)
        // 大きくしてカーソルのある行が下へはみ出すなら、見える所まで送る。
        try fixture.save("[fonts]\neditor = { size = 9 }\n")
        try await waitFor { editor.textView.font?.pointSize == 9 }
        let rows = Int(clip.bounds.height / editor.textView.lineHeight)
        try sendEditorKeys("\(rows - 7)G", in: window)
        #expect(clip.bounds.minY == 0)
        try fixture.save("[fonts]\neditor = { size = 24 }\n")
        try await waitFor { editor.textView.font?.pointSize == 24 }
        let line = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        #expect(clip.bounds.minY > 0 && line.maxY <= clip.bounds.maxY + 1 && line.minY >= clip.bounds.minY)
    }
}

@Test @MainActor func markdownPreviewKeepsItsScrollPositionWhenTheFontChanges() async throws {
    try await withConfig("") { fixture in
        let pane = fixture.browser.activePane
        let url = URL(filePath: pane.directoryPath).appending(component: "long.md")
        try Data((1...200).map { "段落 \($0)\n\n" }.joined().utf8).write(to: url)
        pane.open(path: url.path)
        try await waitFor { pane.previewEntry?.url.lastPathComponent == "long.md" }
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor {
            guard let web = fixture.browser.preview.webPreview else { return false }
            return (try? await web.runScriptApplied("""
                scrollTo(0, 2000);
                return document.querySelectorAll("p").length === 200 && scrollY === 2000;
                """, arguments: [:])) == true
        }
        let web = try #require(fixture.browser.preview.webPreview)
        func top() async throws -> String? {
            try await web.runScriptString("""
                return Array.from(document.querySelectorAll("p")).find(p => p.getBoundingClientRect().bottom > 1).textContent;
                """, arguments: [:])
        }
        let first = try await top()
        for size in [20, 10] {
            try fixture.save("[fonts]\nmarkdown = { size = \(size) }\n")
            try await waitFor {
                try await web.runScriptApplied("""
                    return document.documentElement.style.getPropertyValue("--markdown-size") === size;
                    """, arguments: ["size": "\(size)px"])
            }
            #expect(try await top() == first, "\(size) pt")
        }
    }
}

@Test @MainActor func backgroundEditorKeepsItsCursorRowWhenTheFontChanges() async throws {
    try await withConfig("") { fixture in
        let (browser, window) = (fixture.browser, fixture.window)
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data((1...300).map { "line \($0)\n" }.joined().utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("200Gzz", in: window)
        let y = try cursorY(in: editor)
        try sendEditorKeys(":tabnew\r", in: window)
        try await waitFor { browser.activePane !== pane }
        // 裏にいる間に2回変わっても、表の位置を基準にする。
        for size in [18, 22] {
            try fixture.save("[fonts]\neditor = { size = \(size) }\n")
            try await waitFor { editor.textView.font?.pointSize == CGFloat(size) }
        }
        try sendEditorKeys("gT", in: window)
        try await waitFor { browser.activePane === pane }
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(try cursorY(in: editor) - y) < 1)
        #expect(editor.model.row == 199)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
@MainActor func savedConfigKeepsSelectionAndScrollInTheGitView() async throws {
    try await withConfig("") { fixture in
        let (browser, window) = (fixture.browser, fixture.window)
        window.setContentSize(NSSize(width: 1120, height: 700))
        let root = try repository(browser.activePane)
        for i in 0..<60 { try git(root, "commit", "--allow-empty", "-qm", "作業 \(i)") }
        // 先頭のファイルに長い差分を作る。残りはツリーを縦に長くする。
        for i in 0..<35 {
            try Data((1...(i == 0 ? 400 : 1)).map { "変更 \($0)\n" }.joined().utf8)
                .write(to: root.appending(component: "\(i).txt"))
        }
        let view = try await openGraph(browser, window)
        await view.diffLoading?.value
        try await waitFor { view.state.selection == .uncommitted && view.state.selectedPath == "0.txt" }
        _ = try await view.diff.evaluateJavaScript("""
            document.querySelector(".body").scrollTop = 3000;
            document.querySelector(".side-scroll").scrollTop = 300;
            """)
        // 選んだ行が見えていない一覧と本文では、先頭に見えている行を比べる。
        let topRow = """
            const panel = document.querySelector(selector);
            const top = panel.getBoundingClientRect().top;
            const row = Array.from(panel.querySelectorAll(rows)).find(r => r.getBoundingClientRect().bottom > top + 1);
            return row.textContent.trim() + "|" + panel.scrollTop;
            """
        func top(_ selector: String, _ rows: String) async throws -> [Substring] {
            let value = try await view.diff.runScriptString(topRow, arguments: ["selector": selector, "rows": rows])
            return try #require(value).split(separator: "|")
        }
        let body = try await top(".body", "tr.diff-line")
        let side = try await top(".side-scroll", ".file")
        try #require(Double(body[1])! > 2000 && Double(side[1])! > 100, "\(body) \(side)")
        // コミットグラフは、選んだ行の表示位置を比べる。
        func rowOffset() async throws -> Double {
            let value = try await view.web.runScriptString("""
                const row = document.querySelector(".history-row[aria-current=true]").getBoundingClientRect();
                const list = document.querySelector(".history-list").getBoundingClientRect();
                return row.bottom <= list.bottom + 1 ? String(row.top - list.top) : "hidden";
                """, arguments: [:])
            return try #require(value.flatMap(Double.init), "\(value ?? "nil")")
        }

        for size in [18, 11, 13] {
            try fixture.save("[fonts]\n" + ["git_graph", "git_diff", "git_sidebar", "markdown"]
                .map { "\($0) = { size = \(size) }\n" }.joined())
            try await waitFor {
                try await view.diff.runScriptApplied("""
                    return document.documentElement.style.getPropertyValue("--git_diff-size") === size;
                    """, arguments: ["size": "\(size)px"])
            }
            #expect(view.state.selection == .uncommitted && view.state.selectedPath == "0.txt")
            let newBody = try await top(".body", "tr.diff-line")
            let newSide = try await top(".side-scroll", ".file")
            #expect(newBody[0] == body[0], "\(size) pt: \(body) \(newBody)")
            #expect(newSide[0] == side[0], "\(size) pt: \(side) \(newSide)")
        }

        for _ in 0..<40 { view.move(by: 1) }
        await view.drawing?.value
        await view.diffLoading?.value
        let index = try #require(view.index)
        let offset = try await rowOffset()
        for size in [18, 11, 15] {
            try fixture.save("[fonts]\ngit_graph = { size = \(size) }\n")
            try await waitFor {
                try await view.web.runScriptApplied("""
                    return document.documentElement.style.getPropertyValue("--git_graph-size") === size;
                    """, arguments: ["size": "\(size)px"])
            }
            #expect(view.index == index)
            // 行が伸びて下端からはみ出す分だけは上へ寄せる。
            #expect(abs(try await rowOffset() - offset) < 14, "\(size) pt")
        }
    }
}
