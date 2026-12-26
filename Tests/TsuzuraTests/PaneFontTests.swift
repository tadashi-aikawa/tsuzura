import AppKit
import Testing
@testable import TsuzuraCore
import WebKit
@testable import Tsuzura

@Test @MainActor func fontCascadeChoosesTheFirstAvailableFaceForEachCharacter() throws {
    defer { PaneFont.configure([:]) }
    let families = ["TSUZURA-Missing", "Menlo", "Hiragino Mincho ProN", "Hiragino Sans"]
    let errors = PaneFont.configure([
        .editor: .init(families: families, size: 16),
        .list: .init(families: families, size: 16),
        .preview: .init(families: families, size: 16),
    ])
    #expect(errors.count == 3 && errors.allSatisfy { $0.contains("TSUZURA-Missing") })
    for font in [PaneFont.editor, PaneFont.preview, PaneFont.list, PaneFont.listBold] {
        let string = NSAttributedString(string: "a日", attributes: [.font: font])
        let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(string)) as! [CTRun]
        let names = runs.compactMap { (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as? NSFont }
        #expect(names.map(\.familyName) == ["Menlo", "Hiragino Mincho ProN"])
        #expect(names.allSatisfy { $0.pointSize == 16 })
    }
    PaneFont.configure([.editor: .init(families: ["Menlo", "Hiragino Sans"], size: 16)])
    let japanese = CTFontCreateForString(PaneFont.editor, "日" as CFString, CFRange(location: 0, length: 1))
    #expect((japanese as NSFont).familyName == "Hiragino Sans")
}

@Test @MainActor func configuredFontsUpdateAnOpenListAndUnsavedEditor() async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("x", in: window)
        let text = editor.textView
        let selection = text.selectedRange()
        let errors = PaneFont.configure([
            .editor: .init(family: "Menlo", size: 32), .list: .init(family: "Helvetica", size: 24),
            .preview: .init(family: "TSUZURA-No-Such-Font", size: 16.5),
        ])
        #expect(errors.count == 1 && errors.first?.contains("preview.family") == true)
        #expect(PaneFont.preview.pointSize == 16.5 && PaneFont.preview.isFixedPitch)
        #expect(text.font?.familyName == "Menlo" && text.font?.pointSize == 32)
        #expect(text.defaultParagraphStyle?.defaultTabInterval == NSParagraphStyle.editorTabs(for: PaneFont.editor).defaultTabInterval)
        #expect(text.string == "ext" && text.selectedRange() == selection)
        #expect(PaneFont.lineNumber.pointSize > 24 && PaneFont.position.pointSize == 11)
        try sendEditorKeys(":q!\r", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        let table = pane.table
        let name = try #require(table.view(atColumn: table.indexOfColumn("name"), row: 0, makeIfNecessary: true) as? NSTextField)
        #expect(name.font?.familyName == "Helvetica" && name.font?.pointSize == 24)
        #expect(table.rowHeight > 26 && name.bounds.height >= name.intrinsicContentSize.height)
        #expect(PaneFont.fileMetadata.pointSize > 20)
    }
}

@Test @MainActor func configuredFontsRefreshJumpTargetsOnlyForChangedViews() async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        window.setContentSize(NSSize(width: 740, height: 340))
        window.contentView?.layoutSubtreeIfNeeded()
        pane.table.scrollRowToVisible(34)
        let origin = pane.table.visibleRect.origin
        #expect(origin.y > 0)
        PaneFont.configure([.markdown: .init(size: 18)])
        #expect(pane.table.visibleRect.origin == origin)
        let file = try #require(pane.previewEntry?.url)
        try Data(String(repeating: "word\n", count: 100).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("swo", in: window)
        let before = try #require(editor.textView.jumpMatches?.count)
        PaneFont.configure([.editor: .init(size: 32)])
        let after = try #require(editor.textView.jumpMatches?.count)
        #expect(after > 0 && after < before)
        #expect(try status(pane).contains("swo"))
    }
}

@Test @MainActor func configuredFontsPreserveMarkedTextAndNameInput() async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("c", in: window)
        let name = try #require(window.firstResponder as? NSTextView)
        let selection = name.selectedRange()
        PaneFont.configure([.list: .init(size: 32)])
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === name && name.selectedRange() == selection)
        #expect(name.string == "0.txt" && name.font?.pointSize == 32)
        try sendEditorKeys("\u{1b}", in: window)
        try await waitFor { !pane.isLoading }
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("i", in: window)
        let replacement = NSRange(location: NSNotFound, length: 0)
        editor.textView.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: replacement)
        PaneFont.configure([.editor: .init(family: "Menlo", size: 20)])
        #expect(editor.textView.hasMarkedText())
        editor.textView.insertText("日本", replacementRange: replacement)
        #expect(editor.model.text == "日本text")
    }
}

@Test(arguments: [false, true]) @MainActor
func configuredFontsKeepOpenSearchCompletionsInsideTheEditor(secondTab: Bool) async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser { browser, window in
        if secondTab {
            try sendEditorKeys("t", in: window)
            try await waitFor { !browser.activePane.isLoading }
        }
        window.setContentSize(NSSize(width: 740, height: 250))
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        try Data("here wordA wordB wordC wordD wordE wordF".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("/word\t", in: window)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first { !$0.isHidden })
        #expect(list.words.count == 6)
        PaneFont.configure([.list: .init(size: 32)])
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(list.bounds.height <= editor.bounds.height)
        #expect(list.selectedRow == 0)
    }
}

@Test @MainActor func configuredFontsSeparateTextFromMarkdownInOneWebView() async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        PaneFont.configure([.preview: .init(families: ["Menlo", "Hiragino Sans"], size: 17.5),
                            .markdown: .init(families: ["Helvetica", "Hiragino Mincho ProN"], size: 21)])
        try await waitFor {
            try await web.runScriptApplied("""
                const font = getComputedStyle(document.querySelector(".source code"));
                return font.fontSize === "17.5px" && /Menlo.*Hiragino Sans/.test(font.fontFamily);
                """, arguments: [:])
        }
        let pane = browser.activePane
        let url = URL(filePath: pane.directoryPath).appending(component: "fonts.md")
        try Data("本文".utf8).write(to: url)
        pane.open(path: url.path)
        try await waitFor { pane.previewEntry?.url == url }
        _ = try await previewSource(browser.preview)
        let applied = try await web.runScriptApplied("""
            const font = getComputedStyle(document.querySelector("p"));
            if (font.fontSize !== "21px" || !/Helvetica.*Hiragino Mincho ProN/.test(font.fontFamily)) return false;
            // 日本語の字形は、先頭の書体だけを指定したときと区別できる明朝体で確かめる。
            const pixels = (family, text) => {
                const ctx = document.createElement("canvas").getContext("2d");
                ctx.font = "24px " + family;
                ctx.fillText(text, 0, 32);
                return ctx.getImageData(0, 0, 120, 48).data.join(",");
            };
            const japanese = pixels(font.fontFamily, "日本語");
            return pixels(font.fontFamily, "ABC") === pixels("Helvetica", "ABC")
                && japanese === pixels("Hiragino Mincho ProN", "日本語")
                && japanese !== pixels("Helvetica", "日本語");
            """, arguments: [:])
        #expect(applied)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
@MainActor func configuredFontsSeparateGraphSidebarAndSourceDiff() async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let root = try repository(browser.activePane)
        try Data("変更".utf8).write(to: root.appending(component: "0.txt"))
        PaneFont.configure([.gitGraph: .init(families: ["Helvetica", "Hiragino Sans"], size: 19.5),
                            .gitSidebar: .init(families: ["Menlo", "Hiragino Sans"], size: 16),
                            .gitDiff: .init(families: ["Monaco", "Hiragino Mincho ProN"], size: 17)])
        let graph = try await openGraph(browser, window)
        await graph.diffLoading?.value
        let rows = try await graph.web.runScriptApplied("""
            const row = document.querySelector(".history-row");
            const height = row.getBoundingClientRect().height;
            return /Helvetica.*Hiragino Sans/.test(getComputedStyle(row).fontFamily) && Math.abs(height - 42) < 1
                && Math.abs(row.querySelector(".lanes").getBoundingClientRect().height - height) < 1;
            """, arguments: [:])
        #expect(rows)
        let diff = try await graph.diff.runScriptApplied("""
            const file = getComputedStyle(document.querySelector(".file.on"));
            const body = getComputedStyle(document.querySelector(".diff-line-content, .diff-line-new-content"));
            return file.fontSize === "16px" && /Menlo.*Hiragino Sans/.test(file.fontFamily) &&
                body.fontSize === "17px" && /Monaco.*Hiragino Mincho ProN/.test(body.fontFamily);
            """, arguments: [:])
        #expect(diff)
    }
}

@Test(.enabled(if: GitWorktree.executable() != nil))
@MainActor func configuredFontsSeparateSidebarMarkdownAndSourceDiff() async throws {
    defer { PaneFont.configure([:]) }
    try await withBrowser { browser, window in
        let root = try repository(browser.activePane)
        try Data("# 見出し\n\n本文[^1]\n\n[^1]: 脚注".utf8).write(to: root.appending(path: "doc.md"))
        PaneFont.configure([.markdown: .init(size: 16)])
        let graph = try await openGraph(browser, window)
        try await waitFor { graph.state.outline == .hidden }
        let initialSize = try await graph.diff.runScriptApplied("""
            return getComputedStyle(document.querySelector(".mdd")).fontSize === "16px";
            """, arguments: [:])
        #expect(initialSize)
        try sendEditorKeys("\t", in: window)
        let script = """
            const node = document.querySelector(".outline-list button");
            if (!node || !node.getClientRects().length) return false;
            const font = getComputedStyle(node);
            const body = document.querySelector(".mdd-body.is-added");
            const note = document.querySelector(".msg-footnote-content");
            if (!body || !note) return false;
            const markdown = getComputedStyle(body);
            return font.fontSize === "23px" && font.fontFamily.includes("Menlo")
                && Math.abs(parseFloat(getComputedStyle(note).fontSize) - 21 * 12 / 13) < 0.1
                && markdown.fontSize === "21px" && /Helvetica.*Hiragino Sans/.test(markdown.fontFamily);
            """
        PaneFont.configure([.gitSidebar: .init(family: "Menlo", size: 26),
                            .markdown: .init(families: ["Helvetica", "Hiragino Sans"], size: 21),
                            .gitDiff: .init(family: "Monaco", size: 18)])
        try await waitFor { try await graph.diff.runScriptApplied(script, arguments: [:]) }
        try sendEditorKeys("t", in: window)
        try await waitFor {
            try await graph.diff.runScriptApplied("""
                const node = document.querySelector(".diff-line-content, .diff-line-new-content");
                if (!node) return false;
                const source = getComputedStyle(node);
                return source.fontSize === "18px" && source.fontFamily.includes("Monaco");
                """, arguments: [:])
        }
        try sendEditorKeys("t", in: window)
        try await waitFor { graph.state.outline == .hidden }
        try sendEditorKeys("\t", in: window)
        try await waitFor { try await graph.diff.runScriptApplied(script, arguments: [:]) }
        PaneFont.configure([:])
        try await waitFor {
            try await graph.diff.runScriptApplied("""
                const body = getComputedStyle(document.querySelector(".mdd"));
                return body.fontSize === "13px" && !body.fontFamily.includes("Helvetica");
                """, arguments: [:])
        }
    }
}

@Test @MainActor func paneFontsMatchSystemFonts() {
    for (font, size, weight, digitsOnly): (NSFont, CGFloat, NSFont.Weight, Bool) in [
        (PaneFont.gitStatus, 11, .medium, false),
        (PaneFont.jumpLabel, 13, .bold, false),
        (PaneFont.editor, 13, .regular, false),
        (PaneFont.preview, 12, .regular, false),
        (PaneFont.lineNumber, 11, .regular, true),
        (PaneFont.fileMetadata, 12, .regular, true),
    ] {
        let original: NSFont? = digitsOnly
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        guard let original else { continue }
        #expect(font.fontName == original.fontName)
        for text: NSString in ["iW M", "111", "888", "2026-12-12 12:34"] {
            #expect(text.size(withAttributes: [.font: font]).width == text.size(withAttributes: [.font: original]).width)
        }
    }
}

@Test func monospacedFontCallsStayInPaneFont() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appending(component: "Sources")
    let paths = try FileManager.default.subpathsOfDirectory(atPath: sources.path)
    let directCall = /(?:^|\W)monospaced(?:Digit)?SystemFont\s*\(/
    for path in paths where path.hasSuffix(".swift") && path != "Tsuzura/PaneFont.swift" {
        let source = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
        let usesDirectCall = source.contains(directCall)
        #expect(!usesDirectCall, "Sources/\(path) ではPaneFontを使ってください")
    }
}

@Test @MainActor func missingMonospacedFontKeepsColumnsAndDrawsText() throws {
    _ = NSApplication.shared
    for (size, weight, digitsOnly): (CGFloat, NSFont.Weight, Bool) in [
        (13, .regular, false), (13, .bold, false), (11, .regular, true),
    ] {
        let font = PaneFont.monospaced(ofSize: size, weight: weight, digitsOnly: digitsOnly) { _, _ in nil }
        #expect(font.pointSize == size)
        #expect(font.isFixedPitch)
        let text = NSAttributedString(string: "iW0189ab", attributes: [.font: font])
        #expect(text.size().width == NSParagraphStyle.editorTabs(for: font).defaultTabInterval)

        let label = NSTextField(labelWithAttributedString: text)
        label.sizeToFit()
        let bitmap = try #require(label.bitmapImageRepForCachingDisplay(in: label.bounds))
        label.cacheDisplay(in: label.bounds, to: bitmap)
        let hasInk = (0..<bitmap.pixelsHigh).contains { y in
            (0..<bitmap.pixelsWide).contains { x in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
            }
        }
        #expect(hasInk)
    }
}

@Test @MainActor func paneFontsKeepTextAndNumberColumnsAligned() {
    for font in [PaneFont.editor, PaneFont.preview, PaneFont.jumpLabel, PaneFont.gitStatus] {
        #expect(font.isFixedPitch)
    }
    for font in [PaneFont.lineNumber, PaneFont.fileMetadata] {
        let widths = (0...9).map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
        #expect(Set(widths).count == 1)
    }
}
