import AppKit
import Testing
import WebKit
import TsuzuraCore
@testable import Tsuzura

@MainActor func clickWebPreview(_ web: WebPreview, in window: NSWindow) throws {
    let point = web.convert(NSPoint(x: 8, y: 8), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        if type == .leftMouseDown { web.mouseDown(with: event) }
        else { web.mouseUp(with: event) }
    }
}

@Test(arguments: ["txt", "swift", "md"])
@MainActor func previewDragCopiesOnlySelectedTextAndKeepsListKeys(_ ext: String) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: ext, pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        window.contentView?.layoutSubtreeIfNeeded()
        // 「text」の中央の2文字を、実際の描画位置からドラッグする。
        let rect = try await web.callAsyncJavaScript("""
            await coloring;
            const node = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT).nextNode();
            const range = new Range();
            range.setStart(node, 1);
            range.setEnd(node, 3);
            const r = range.getBoundingClientRect();
            return [r.left, r.right, r.top + r.height / 2];
            """, in: nil, contentWorld: .defaultClient)
        let points = try #require(rect as? [Double])
        // 非表示ウィンドウではAppKitがマウスイベントを配送しないのでWebKitに直接渡す。
        for (index, type) in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].enumerated() {
            let y = web.isFlipped ? points[2] : web.bounds.height - points[2]
            let point = web.convert(NSPoint(x: points[index == 0 ? 0 : 1], y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: index + 1, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: web.mouseDown(with: event)
            case .leftMouseDragged: web.mouseDragged(with: event)
            default: web.mouseUp(with: event)
            }
        }
        try await waitFor { try await web.evaluateJavaScript("getSelection().toString()") as? String == "ex" }
        #expect(window.firstResponder === pane.table)
        let copy = try editorKeyEvent("c", .command, "c", in: window)
        #expect(window.performKeyEquivalent(with: copy))
        try await waitFor { board.string(forType: .string) == "ex" }
        let row = pane.table.selectedRow
        try sendEditorKeys("j", in: window)
        #expect(pane.table.selectedRow == row + 1)
    }
}

@Test(arguments: ["txt", "swift"])
@MainActor func previewCopyPreservesBlankLinesAndHonorsLaterCopies(_ ext: String) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: ext, pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        try FileManager.default.createDirectory(at: root.appending(component: ".git"), withIntermediateDirectories: false)
        let file = root.appending(component: "例.\(ext)")
        let source = "func f() {\n\n\n\tprint(\"日本語\")\n\n}\n"
        try Data(source.utf8).write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        #expect(try await previewSource(browser.preview) == source)
        let web = try #require(browser.preview.webPreview)
        try clickWebPreview(web, in: window)
        try await web.runScript("await coloring; getSelection().selectAllChildren(document.querySelector('pre.source'))", arguments: [:])
        let copy = try editorKeyEvent("c", .command, "c", in: window)
        try sendEditorKeys("yr", in: window)
        let first = try #require(pane.operations.pathCopyTask)
        #expect(window.performKeyEquivalent(with: copy))
        #expect(first.isCancelled)
        try await waitFor { board.string(forType: .string) == source }
        #expect(window.performKeyEquivalent(with: copy))
        try sendEditorKeys("yr", in: window)
        await pane.operations.pathCopyTask?.value
        try await web.runScript("return true", arguments: [:])
        #expect(board.string(forType: .string) == file.lastPathComponent)
    }
}

@Test @MainActor func syntaxPreviewColorsMarkdownAndGrepAndTracksAppearance() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        // 固定の入力で色と書体を検証する。初回の正規表現コンパイルで行の解析が打ち切られないようにする。
        _ = try await web.callAsyncJavaScript("""
            const tokens = previewSyntax.tokens;
            previewSyntax = { ...previewSyntax, tokens: (source, lang) => tokens(source, lang, 0) };
            """, in: nil, contentWorld: .defaultClient)
        let pane = browser.activePane
        let directory = URL(filePath: pane.directoryPath)
        let markdown = directory.appending(component: "code.md")
        let body = "~~~markdown\n**bold** and *italic*\n~~~\n\n~~~swift\n@MainActor func f() {}\n~~~\n\n~~~unknown\n<raw>\n~~~\n\n~~~js\n"
            + String(repeating: "a", count: 17 * 1024) + "\n~~~"
        try Data(body.utf8).write(to: markdown)
        pane.open(path: markdown.path)
        try await waitFor { pane.previewEntry?.url == markdown }
        _ = try await previewSource(browser.preview)
        let markdownColors = try await web.callAsyncJavaScript("""
            await coloring;
            return [...document.querySelectorAll("pre code")].map(code => !!code.querySelector("[style]"));
            """, in: nil, contentWorld: .defaultClient)
        #expect(markdownColors as? [Bool] == [true, true, false, false])
        let emphasis = try await web.evaluateJavaScript("""
            [...document.querySelectorAll("pre code span")].some(t => t.textContent === "**bold**" && getComputedStyle(t).fontWeight === "700")
                && [...document.querySelectorAll("pre code span")].some(t => t.textContent === "*italic*" && getComputedStyle(t).fontStyle === "italic")
            """)
        #expect(emphasis as? Bool == true)

        let file = directory.appending(component: "test.tsx")
        let source = String(repeating: "// a line\n", count: 100) + "const link = <a />;\n"
        try Data(source.utf8).write(to: file)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        #expect(try await previewSource(browser.preview) == source)
        let coloredSource = try await web.callAsyncJavaScript("""
            await coloring;
            return !!document.querySelector(".source .line > [style]") && !document.querySelector(".match");
            """, in: nil, contentWorld: .defaultClient)
        #expect(coloredSource as? Bool == true)
        browser.preview.update(pane.previewEntry, immediately: true, folderSource: pane.previewFolderSource, grepOffset: 1006)
        #expect(try await previewSource(browser.preview) == source)
        let light = try await web.callAsyncJavaScript("""
            await coloring;
            const hit = document.querySelector(".match");
            const colors = [...hit.children].map(token => getComputedStyle(token).color);
            return new Set(colors).size > 2 && hit.textContent === "const link = <a />;"
                && getComputedStyle(hit).backgroundColor !== "rgba(0, 0, 0, 0)"
                && hit.getBoundingClientRect().top >= 0 && hit.getBoundingClientRect().top < innerHeight
                ? colors[0] : "";
            """, in: nil, contentWorld: .defaultClient)
        let original = try #require(light as? String)
        #expect(!original.isEmpty)
        window.appearance = NSAppearance(named: .darkAqua)
        let dark = try await web.callAsyncJavaScript("""
            const query = matchMedia("(prefers-color-scheme: dark)");
            if (!query.matches) await new Promise((resolve, reject) => {
                const timer = setTimeout(() => reject(Error("appearance change timed out")), 5000);
                query.addEventListener("change", () => { clearTimeout(timer); resolve(); }, { once: true });
            });
            return getComputedStyle(document.querySelector(".match span")).color;
            """, in: nil, contentWorld: .defaultClient)
        #expect(try #require(dark as? String) != original)
        #expect(!window.makeFirstResponder(web))
        let latest = try await web.callAsyncJavaScript("""
            renderSource("const old = 1", "typescript", null);
            const pending = coloring;
            renderSource("新しい本文", "", null);
            await pending;
            return document.body.textContent === "新しい本文" && !document.querySelector(".line [style]");
            """, in: nil, contentWorld: .defaultClient)
        #expect(latest as? Bool == true)
        let script = directory.appending(component: "run-tool")
        let scriptBody = "#!/usr/bin/env python3.12\nprint(42)\n"
        try Data(scriptBody.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        pane.open(path: script.path)
        try await waitFor { pane.previewEntry?.url == script }
        #expect(try await previewSource(browser.preview) == scriptBody)
        let coloredScript = try await web.callAsyncJavaScript("await coloring; return !!document.querySelector('.source [style]')",
                                                              in: nil, contentWorld: .defaultClient)
        #expect(coloredScript as? Bool == true)
    }
}

@Test @MainActor func selectionShowsLatestTextWhileWebKitWarmsUp() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let preview = browser.preview, pane = browser.activePane
        _ = try await previewSource(preview)
        let web = try #require(preview.webPreview)
        _ = try await web.callAsyncJavaScript("""
            globalThis.entered = new Promise(resolve => globalThis.started = resolve);
            globalThis.gate = new Promise(resolve => globalThis.release = resolve);
            previewSyntax = { ...previewSyntax, async tokens() { started(); await gate; return []; } };
            """, in: nil, contentWorld: .defaultClient)
        let warm = Task { try await preview.warmUpAfterWindowDisplay() }
        _ = try await web.callAsyncJavaScript("await entered", in: nil, contentWorld: .defaultClient)
        for name in ["first.txt", "last.txt"] {
            let file = URL(filePath: pane.directoryPath).appending(component: name)
            try Data(name.utf8).write(to: file)
            preview.update(FileEntry(url: file, isDirectory: false, values: nil), immediately: true, folderSource: pane.previewFolderSource)
            await preview.textRead?.value
            let fallback = preview.view.subviews.compactMap { $0 as? NSScrollView }.first { !$0.isHidden }
            let text = try #require(fallback?.documentView as? NSTextView)
            #expect(text.string == name && text.isSelectable && !text.isEditable)
            #expect(text.selectedRange().length == 0)
            text.setSelectedRange(NSRange(location: 0, length: 3))
            let copy = try editorKeyEvent("c", .command, "c", in: window)
            #expect(window.performKeyEquivalent(with: copy))
            #expect(board.string(forType: .string) == String(name.prefix(3)))
        }
        _ = try await web.callAsyncJavaScript("release()", in: nil, contentWorld: .defaultClient)
        try await warm.value
        #expect(try await previewSource(preview) == "last.txt")
    }
}

@Test @MainActor func markdownLinkReloadedDuringWarmUpFinishesRendering() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane, preview = browser.preview
        _ = try await previewSource(preview)
        let web = try #require(preview.webPreview)
        _ = try await web.callAsyncJavaScript("""
            const tokens = previewSyntax.tokens;
            globalThis.entered = new Promise(resolve => globalThis.started = resolve);
            globalThis.gate = new Promise(resolve => globalThis.release = resolve);
            previewSyntax = { ...previewSyntax, async tokens(...args) {
                started(); await gate; return tokens(...args);
            }};
            """, in: nil, contentWorld: .defaultClient)
        let warm = Task { try await preview.warmUpAfterWindowDisplay() }
        _ = try await web.callAsyncJavaScript("await entered", in: nil, contentWorld: .defaultClient)
        let root = URL(filePath: pane.directoryPath)
        let file = root.appending(component: "target.md"), alias = root.appending(component: "alias")
        try Data("# 最新\n\n~~~swift\nlet n = 1\n~~~".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        pane.open(path: alias.path)
        try await waitFor { pane.previewEntry?.url == alias }
        _ = try await previewSource(preview)
        pane.reload()
        try await waitFor { !pane.isLoading }
        _ = try await previewSource(preview)
        #expect(web.isHidden)
        #expect(!preview.view.subviews.contains { $0 is NSScrollView && !$0.isHidden })
        _ = try await web.callAsyncJavaScript("release()", in: nil, contentWorld: .defaultClient)
        try await warm.value
        #expect(!web.isHidden)
        let colored = try await web.callAsyncJavaScript("""
            await coloring;
            return document.querySelector("h1")?.textContent === "最新" && !!document.querySelector("pre code [style]");
            """, in: nil, contentWorld: .defaultClient)
        #expect(colored as? Bool == true)
    }
}

@Test(arguments: [false, true]) @MainActor
func firstWindowDrawStartsPreviewForTheLatestVisibleSelection(editorIsActive: Bool) async throws {
    var reads: [String] = []
    let preview = PreviewController(readFolder: FolderPreviewRead.load, readText: { fs, url in
        await MainActor.run { reads.append(url.lastPathComponent) }
        return await FileIO.run { try? fs.readTextPreview(url) }
    }, makeQuickLook: { nil })
    try await withBrowser(preview: preview, fixtureExtension: "txt", deferTitleBarDrawing: true) { browser, window in
        let pane = browser.activePane
        _ = pane.handle(key: KeyStroke("j"))
        let file = try #require(pane.previewEntry?.url)
        try #require(file.lastPathComponent == "1.txt")
        if editorIsActive {
            try send("\r", code: 36, to: window)
            try await waitFor { pane.fileEditor != nil }
        }
        #expect(preview.pending == nil && reads.isEmpty && preview.webPreview == nil)
        let content = try #require(window.contentView)
        let titleBar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        titleBar.isHidden = false
        window.display()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        if editorIsActive {
            #expect(preview.view.superview == nil && reads.isEmpty && preview.webPreview == nil)
            pane.layoutCommand?(.split(.columns))
            #expect(browser.activePane.fileEditor?.document === pane.fileEditor?.document)
            #expect(browser.warmUpTask == nil && preview.view.superview == nil)
            try sendEditorKeys(" o", in: window)
        }
        try await waitFor { browser.warmUpTask != nil }
        await browser.warmUpTask?.value
        #expect(try await previewSource(preview) == "text")
        #expect(reads == [file.lastPathComponent])
    }
}

private enum RetryScenario: CaseIterable {
    case visible, editor, failsAfterRetry
}

@Test(arguments: RetryScenario.allCases) @MainActor
private func webRetryResumesOnlyTheVisibleSelectionAndResetsFailures(_ scenario: RetryScenario) async throws {
    var attempts = 0
    var resume: CheckedContinuation<Void, Never>?
    let preview = PreviewController(readFolder: FolderPreviewRead.load, waitForWebRetry: {
        await withCheckedContinuation { resume = $0 }
    }, makeWebPreview: {
        attempts += 1
        let web = WebPreview()
        if attempts <= 2 || (attempts == 3 && scenario == .failsAfterRetry) { web.responseTimeout = .zero }
        return web
    }, makeQuickLook: { nil })
    try await withBrowser(preview: preview, fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        _ = try await previewSource(preview)
        _ = pane.handle(key: KeyStroke("j"))
        _ = try await previewSource(preview)
        try await waitFor { resume != nil }
        let retry = try #require(preview.webRetry)
        let latest = URL(filePath: pane.directoryPath).appending(component: "latest.swift")
        try Data("let current = 1".utf8).write(to: latest)
        pane.open(path: latest.path)
        try await waitFor { pane.previewEntry?.url == latest }
        _ = try await previewSource(preview)
        #expect(attempts == 2)
        if scenario == .editor {
            try send("\r", code: 36, to: window)
            try await waitFor { pane.fileEditor != nil }
        }
        resume?.resume()
        await retry.value
        switch scenario {
        case .editor:
            #expect(attempts == 2 && preview.webPreview == nil && !preview.isUpdating)
        case .visible:
            #expect(try await previewSource(preview) == "let current = 1")
            #expect(attempts == 3)
        case .failsAfterRetry:
            _ = try await previewSource(preview)
            try #require(attempts == 3 && preview.webRetry == nil)
            _ = pane.handle(key: KeyStroke("k"))
            #expect(try await previewSource(preview) == "text")
            #expect(attempts == 4)
        }
    }
}

@MainActor private final class WarmUpProbe: NSObject, WKScriptMessageHandler {
    var onStart: (() -> Void)?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        onStart?()
        onStart = nil
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_PREVIEW_BENCHMARK"] == "1"))
@MainActor func syntaxPreviewMeasures16KiBInWebKit() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        let preview = browser.preview
        _ = try await previewSource(preview)
        let web = try #require(preview.webPreview)
        let probe = WarmUpProbe()
        let scripts = web.configuration.userContentController
        scripts.add(probe, contentWorld: .defaultClient, name: "warmUpProbe")
        defer { scripts.removeScriptMessageHandler(forName: "warmUpProbe", contentWorld: .defaultClient) }
        let during = URL(filePath: pane.directoryPath).appending(component: "1.txt")
        var selectedDuringWarmUp: Task<Void, Never>?
        probe.onStart = {
            let start = ContinuousClock.now
            preview.update(FileEntry(url: during, isDirectory: false, values: nil), folderSource: pane.previewFolderSource)
            selectedDuringWarmUp = Task {
                while let task = preview.pending ?? preview.textRead { await task.value }
                let fallback = preview.view.subviews.compactMap { $0 as? NSScrollView }.first { !$0.isHidden }
                #expect((fallback?.documentView as? NSTextView)?.string == "text")
                print("WKWebView 事前準備中の選択から本文表示 \(start.duration(to: .now))")
            }
        }
        _ = try await web.callAsyncJavaScript("""
            const tokens = previewSyntax.tokens;
            globalThis.warmCosts = [];
            previewSyntax = { ...previewSyntax, async tokens(source, lang, limit) {
                const start = performance.now();
                if (!warmCosts.length) webkit.messageHandlers.warmUpProbe.postMessage(lang);
                const result = await tokens(source, lang, limit);
                warmCosts.push(lang + "=" + Math.round(performance.now() - start));
                return result;
            }};
            """, in: nil, contentWorld: .defaultClient)
        let preparation = ContinuousClock.now
        try await preview.warmUpAfterWindowDisplay()
        await (try #require(selectedDuringWarmUp)).value
        print("WKWebView 9言語の事前準備 \(preparation.duration(to: .now))")
        let chunks = try await web.callAsyncJavaScript("return warmCosts.join(' ')", in: nil, contentWorld: .defaultClient)
        print("WKWebView 事前準備の処理単位 (ms) \(try #require(chunks as? String))")
        _ = try await web.callAsyncJavaScript("""
            const originalColor = colorCode;
            colorCode = async (...args) => {
                const start = performance.now();
                await originalColor(...args);
                globalThis.colorDuration = Math.round(performance.now() - start);
            };
            const original = renderSource;
            renderSource = (...args) => {
                const start = performance.now();
                original(...args);
                globalThis.renderDuration = coloring.then(() => Math.round(performance.now() - start));
            };
            """, in: nil, contentWorld: .defaultClient)
        for (language, line) in [
            ("tsx", "const Item = ({ name }: Props) => <li className=\"item\">{name}</li>;\n"),
            ("swift", "@MainActor func label(_ value: Int) -> String { return String(value + 1) }\n"),
        ] {
            let source = String(String(repeating: line, count: 16384 / line.utf8.count + 1).prefix(16384))
            let file = URL(filePath: pane.directoryPath).appending(component: "sample." + language)
            try Data(source.utf8).write(to: file)
            let entry = FileEntry(url: file, isDirectory: false, values: try file.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey]))
            let selected = ContinuousClock.now
            preview.update(entry, folderSource: pane.previewFolderSource)
            while let task = preview.pending ?? preview.textRead { await task.value }
            let result = try await web.callAsyncJavaScript("""
                const duration = await renderDuration;
                const code = document.querySelector(".source code");
                if (code.textContent !== source || !code.querySelector("[style]")) throw Error("missing tokens");
                return [colorDuration, duration];
                """, arguments: ["source": source], in: nil, contentWorld: .defaultClient)
            let times = try #require(result as? [Int])
            print("WKWebView 16 KiB \(language) 初回の色付け \(times[0]) ms、本文表示から \(times[1]) ms、選択から \(selected.duration(to: .now))")
        }
    }
}
