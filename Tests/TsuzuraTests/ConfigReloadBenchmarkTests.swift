import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

private func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
}

/// ペイン20個(エディター10個・一覧8個・Gitビュー2個)でフォントを変え、反映の時間とキーの待ちを測る。
@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_CONFIG_BENCHMARK"] == "1"), arguments: [200, 1000])
@MainActor func configReloadMeasuresFontsInTwentyPanes(kilobytes: Int) async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        // 分割の途中で最小の幅を下回らない大きさにする。
        window.setContentSize(NSSize(width: 4400, height: 1200))
        let first = browser.activePane
        let root = try repository(first)
        let source = try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/Tsuzura/PaneController.swift"))
        var text = Data()
        while text.count < kilobytes * 1000 { text.append(source) }
        text = text.prefix(kilobytes * 1000)
        while text.last != 10 { text.removeLast() }
        for i in 0..<10 { try text.write(to: root.appending(component: "\(i).swift")) }
        try git(root, "commit", "-qam", "本文")
        try Data(String(repeating: "let changed = 1\n", count: 1500).utf8).write(to: root.appending(component: "20.swift"))

        let main = browser.activePane
        var graphs: [GitView] = []
        for _ in 0..<2 {
            let graph = try await openGraph(browser, window)
            await graph.diffLoading?.value
            graphs.append(graph)
            try sendEditorKeys("gT", in: window)
            try await waitFor { browser.activePane === main }
        }
        for column in 1..<6 {
            try command("v", code: 9, in: window)
            try sendControlW("=", in: window)
            window.contentView?.layoutSubtreeIfNeeded()
            try #require(browser.panes.count == 3 + column)
        }
        for _ in 0..<6 {
            for _ in 0..<2 { try command("s", code: 1, in: window) }
            try command("w", code: 13, in: window)
        }
        try sendControlW("=", in: window)
        try #require(browser.panes.count == 20, "\(browser.panes.count)")
        window.contentView?.layoutSubtreeIfNeeded()

        for i in 0..<10 {
            let pane = browser.activePane
            try await waitFor { !pane.isLoading }
            pane.open(path: root.appending(component: "\(i).swift").path, edit: true)
            try await waitFor { pane.fileEditor != nil }
            try #require(pane.fileEditor?.file.url.lastPathComponent == "\(i).swift")
            // カーソルを末尾に置き、TextKitが本文の全体を並べ直す場合を測る。
            _ = pane.fileEditor?.key("G")
            await pane.fileEditor?.syntaxDrawing.pending?.value
            if i < 9 { try command("w", code: 13, in: window) }
        }
        let active = browser.activePane
        try #require(browser.panes.filter { $0.fileEditor != nil }.count == 10)
        let content = try #require(window.contentView)
        @MainActor func draw() throws {
            content.layoutSubtreeIfNeeded()
            let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
        }
        try draw()

        // 作業ツリーの一覧に設定ファイルを出さないよう、`.git` の中へ置く。
        let home = root.appending(component: ".git", directoryHint: .isDirectory)
        let url = TsuzuraConfig.fileURL(in: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        func config(size: Int, comment: String = "") -> String {
            let fonts = TsuzuraConfig.FontTarget.allCases.map {
                "\($0.rawValue) = { family = ['Menlo', 'Hiragino Sans'], size = \(size) }\n"
            }
            let authors = (0..<20).map { "[[git.authors]]\nname = '作者\($0)'\nimage = '/faces/\($0).png'\n" }
            return "# \(comment)\n[grep]\ncommand = '/bin/rg'\n[fonts]\n" + fonts.joined() + authors.joined()
        }
        try Data(config(size: 13).utf8).write(to: url)
        let controller = GlobalHotKeyController(browser: browser, register: { _, _ in {} })
        let reloader = ConfigReloader(url: url, home: home, browser: browser, globalHotKey: controller,
                                      authors: GitAuthorImages(fetch: { _ in nil }))
        var received: (reflect: Duration, key: Duration, draw: Duration)?
        reloader.didReceive = { reflect in
            // 反映と同時に届いたキーと描画は、反映が済んでから処理される。
            let clock = ContinuousClock()
            let start = clock.now
            _ = active.fileEditor?.key("k")
            let key = start.duration(to: clock.now)
            try? draw()
            received = (reflect, reflect + key, reflect + start.duration(to: clock.now))
        }
        try await waitFor { received != nil }
        try await Task.sleep(for: .seconds(1))

        // 中身の変わらない保存を5回。続けて、大きさを変える保存を4回。
        for (i, size) in [13, 13, 13, 13, 13, 16, 13, 20, 14].enumerated() {
            let clock = ContinuousClock()
            var longest = Duration.zero
            let heartbeat = Task { @MainActor in
                while !Task.isCancelled {
                    let slept = clock.now
                    try? await Task.sleep(for: .milliseconds(2))
                    longest = max(longest, slept.duration(to: clock.now))
                }
            }
            try await Task.sleep(for: .milliseconds(50))
            received = nil
            let start = clock.now
            try Data(config(size: size, comment: "\(i)").utf8).write(to: url, options: .atomic)
            try await waitFor { received != nil }
            let times = try #require(received)
            for graph in graphs {
                // 負荷が高いとWebKitの返事が時間切れになるので、聞き直す。
                try await waitFor {
                    let web = try? await graph.web.runScriptApplied(
                        "return document.documentElement.style.getPropertyValue('--git_graph-size') === size",
                        arguments: ["size": "\(size)px"])
                    let diff = try? await graph.diff.runScriptApplied(
                        "return document.documentElement.style.getPropertyValue('--git_diff-size') === size",
                        arguments: ["size": "\(size)px"])
                    return web == true && diff == true
                }
            }
            let saved = start.duration(to: clock.now)
            try await Task.sleep(for: .milliseconds(300))
            heartbeat.cancel()
            print("config \(kilobytes) KB \(i < 5 ? "unchanged" : "size=\(size)") reflect=\(milliseconds(times.reflect)) ms "
                + "key=\(milliseconds(times.key)) ms draw=\(milliseconds(times.draw)) ms "
                + "saved=\(milliseconds(saved)) ms longestStall=\(milliseconds(longest)) ms")
            #expect(longest < .seconds(1))
        }
        withExtendedLifetime(reloader) {}
    }
}

/// 何も変わらない間に使ったCPU時間と、CPUを起こした回数。監視を始める前と後で比べる。
@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_CONFIG_BENCHMARK"] == "1"))
@MainActor func configReloadMeasuresIdleCPU() async throws {
    func usage() -> (cpu: Double, wakeups: UInt64) {
        var times = rusage()
        getrusage(RUSAGE_SELF, &times)
        func milliseconds(_ time: timeval) -> Double { Double(time.tv_sec) * 1000 + Double(time.tv_usec) / 1000 }
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return (milliseconds(times.ru_utime) + milliseconds(times.ru_stime), info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
    }
    func measure(_ label: String) async throws {
        let before = usage()
        try await Task.sleep(for: .seconds(15))
        let after = usage()
        print("config idle \(label) 15 s cpu=\(after.cpu - before.cpu) ms wakeups=\(after.wakeups - before.wakeups)")
    }
    try await withBrowser { browser, _ in
        let home = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        let url = TsuzuraConfig.fileURL(in: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[fonts]\neditor = { size = 14 }\n".utf8).write(to: url)
        try await Task.sleep(for: .seconds(3))
        try await measure("without")
        let controller = GlobalHotKeyController(browser: browser, register: { _, _ in {} })
        let reloader = ConfigReloader(url: url, home: home, browser: browser, globalHotKey: controller)
        defer { PaneFont.configure([:]) }
        try await waitFor { PaneFont.editor.pointSize == 14 }
        try await Task.sleep(for: .seconds(1))
        try await measure("with")
        withExtendedLifetime(reloader) {}
    }
}

@MainActor private func sendControlW(_ key: String, in window: NSWindow) throws {
    try send("w", code: 13, modifiers: .control, to: window)
    try sendEditorKeys(key, in: window)
}
