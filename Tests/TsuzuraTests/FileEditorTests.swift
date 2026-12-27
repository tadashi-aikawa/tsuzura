import AppKit
import Quartz
import Testing
import TsuzuraCore
import WebKit
@testable import Tsuzura

@MainActor func sendEditorKeys(_ keys: String, in window: NSWindow) throws {
    for key in keys {
        // テキスト入力で配列が切り替わった場合も、ウィンドウと同じ時点の配列でイベントを作る。
        let layout = try #require(ASCIIKeyboardLayout())
        let plain = layout.keyCode(for: String(key))
        let code = try #require(plain ?? (0..<128).first { layout.key(for: $0, shifted: true) == String(key) })
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: plain == nil ? .shift : [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: String(key), charactersIgnoringModifiers: String(key), isARepeat: false, keyCode: code))
        window.sendEvent(event)
    }
}

@MainActor func editorKeyEvent(_ key: String, _ modifiers: NSEvent.ModifierFlags, _ characters: String,
                               isARepeat: Bool = false, in window: NSWindow) throws -> NSEvent {
    let layout = try #require(ASCIIKeyboardLayout())
    let code = try #require(layout.keyCode(for: key))
    return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: key, isARepeat: isARepeat, keyCode: code))
}

@Test @MainActor func fileEditorChangesCaseAndSavesMixedLineEndings() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(preview: PreviewController { nil }, pasteboard: board) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("aBc DeF\r\nGH 猫\niJ\r".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let changeCount = board.changeCount
        try sendEditorKeys("~", in: window)
        #expect(editor.textView.string == "ABc DeF\nGH 猫\niJ" && editor.model.cursor == 1)
        try sendEditorKeys("gUiwwguw", in: window)
        #expect(editor.textView.string == "ABC def\nGH 猫\niJ")
        try sendEditorKeys("j0Vj~", in: window)
        #expect(editor.textView.string == "ABC def\ngh 猫\nIj")
        #expect(editor.textView.selectedRange() == editor.model.selection)
        #expect(board.changeCount == changeCount)
        try sendEditorKeys(":wq\r", in: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(try String(contentsOf: file, encoding: .utf8) == "ABC def\r\ngh 猫\nIj\r")
    }
}

@Test @MainActor func fileEditorVisualPutUsesThePasteboardRegister() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(preview: PreviewController { nil }, pasteboard: board) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("src dst end".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("yiwW", in: window)
        let changeCount = board.changeCount
        try sendEditorKeys("viwP", in: window)
        #expect(editor.model.text == "src src end")
        #expect(board.string(forType: .string) == "src" && board.changeCount == changeCount)
        try sendEditorKeys("Wviwp", in: window)
        #expect(editor.model.text == "src src src")
        #expect(board.string(forType: .string) == "end")
    }
}

@Test @MainActor func fileEditorOpensInPlaceAndWritesCommittedJapaneseInput() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        #expect(window.firstResponder === editor.textView)
        let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        let original = path.stringValue
        #expect(original.hasSuffix(file.lastPathComponent))
        try sendEditorKeys("i", in: window)
        editor.textView.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0),
                                      replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.textView.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(path.stringValue == original + "  ●" && path.toolTip == file.path)
        try sendEditorKeys("\u{1b}:q\r", in: window)
        #expect(pane.fileEditor === editor)
        #expect(editor.model.text == "日本text")
        #expect(try String(contentsOf: file, encoding: .utf8) == "text")
        try sendEditorKeys(":w\r", in: window)
        try await waitFor { !pane.savingEditor && !pane.isLoading }
        #expect(try String(contentsOf: file, encoding: .utf8) == "日本text")
        #expect(!pane.editorDirty)
        #expect(path.stringValue == original)
        try sendEditorKeys("u", in: window)
        #expect(editor.model.text == "text")
        #expect(pane.editorDirty)
        #expect(path.stringValue == original + "  ●")
        _ = pane.handle(key: KeyStroke("r", modifiers: .control))
        #expect(!pane.editorDirty)
        #expect(path.stringValue == original)
        try sendEditorKeys(":q\r", in: window)
        #expect(pane.fileEditor == nil)
        #expect(window.firstResponder === pane.table)
        #expect(pane.previewEntry?.url == file)
    }
}

@MainActor private extension NSLayoutManager {
    func syntaxInk(at offset: Int) -> NSColor? {
        var range = NSRange(location: 0, length: textStorage?.length ?? 0)
        return delegate?.layoutManager?(self, shouldUseTemporaryAttributes: [:], forDrawingToScreen: true,
            atCharacterIndex: offset, effectiveRange: &range)?[.foregroundColor] as? NSColor
    }
}

@Test @MainActor func fileEditorKeepsSyntaxOnFollowingLinesWhileAnalysisIsPending() async throws {
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("// 🦉\nlet value = 2\n// end".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let layout = try #require(editor.textView.layoutManager)
        await editor.syntaxDrawing.pending?.value
        let keyword = try #require(layout.syntaxInk(at: editor.model.start(of: 1)))
        let comment = try #require(layout.syntaxInk(at: editor.model.start(of: 2)))
        #expect(keyword != comment)

        // このブロックの同期操作の間、MainActorへ解析結果は届かない。
        try sendEditorKeys("o", in: window)
        #expect(editor.model.lineCount == 4)
        #expect(layout.syntaxInk(at: editor.model.start(of: 2)) == keyword)
        #expect(layout.syntaxInk(at: editor.model.start(of: 3)) == comment)
        editor.textView.insertText("日本🦉\n\n", replacementRange: editor.textView.selectedRange())
        #expect(layout.syntaxInk(at: editor.model.start(of: 4)) == keyword)
        try sendEditorKeys("\u{1b}u", in: window)
        #expect(editor.model.lineCount == 3)
        #expect(layout.syntaxInk(at: editor.model.start(of: 1)) == keyword)
        #expect(layout.syntaxInk(at: editor.model.start(of: 2)) == comment)
    }
}

@Test @MainActor func fileEditorDrawsSyntaxAroundIMEAndSelection() async throws {
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("    let 絵 = 42\nlet b = 2".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let text = editor.textView
        let layout = try #require(text.layoutManager)
        await editor.syntaxDrawing.pending?.value
        let light = try #require(layout.syntaxInk(at: 4))
        #expect(layout.syntaxInk(at: 4) != layout.syntaxInk(at: 12))
        // 非表示ウィンドウのビットマップでもキーワードの赤い画素が見える。
        window.contentView?.layoutSubtreeIfNeeded()
        let bounds = text.visibleRect
        let bitmap = try #require(text.bitmapImageRepForCachingDisplay(in: bounds))
        text.cacheDisplay(in: bounds, to: bitmap)
        let red = (0..<min(200, bitmap.pixelsWide)).contains { x in
            (0..<min(50, bitmap.pixelsHigh)).contains { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.redComponent > color.greenComponent + 0.25 && color.redComponent > color.blueComponent + 0.25
            }
        }
        #expect(red)
        window.appearance = NSAppearance(named: .darkAqua)
        window.displayIfNeeded()
        await editor.syntaxDrawing.pending?.value
        let dark = try #require(layout.syntaxInk(at: 4))
        #expect(dark != light)
        try sendEditorKeys("i", in: window)
        let selection = NSRange(location: NSNotFound, length: 0)
        text.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: selection)
        await editor.syntaxDrawing.pending?.value
        #expect(text.hasMarkedText() && layout.syntaxInk(at: 0) == nil)
        text.insertText("/*", replacementRange: selection)
        try sendEditorKeys("\u{1b}", in: window)
        await editor.syntaxDrawing.pending?.value
        let comment = try #require(layout.syntaxInk(at: editor.model.start(of: 1)))
        #expect(comment != dark)
        try sendEditorKeys(":w\r", in: window)
        try await waitFor { !pane.savingEditor && !pane.isLoading }
        #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("/*"))
        try sendEditorKeys("u", in: window)
        await editor.syntaxDrawing.pending?.value
        #expect(layout.syntaxInk(at: editor.model.start(of: 1)) == dark)
        _ = pane.handle(key: KeyStroke("r", modifiers: .control))
        await editor.syntaxDrawing.pending?.value
        #expect(layout.syntaxInk(at: editor.model.start(of: 1)) == comment)
        try sendEditorKeys("ggV", in: window)
        #expect(layout.syntaxInk(at: 4) == nil)
        #expect(text.textStorage?.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor != comment)
        let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
        try Data("    let x = 1".utf8).write(to: file)
        editor.reload(try fs.readEditorFile(file))
        await editor.syntaxDrawing.pending?.value
        #expect(layout.syntaxInk(at: 4) == dark)
    }
}

@Test @MainActor func fileEditorColorsUpToOneMiBAndClearsColorsWhenTypingPastIt() async throws {
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let limit = 1024 * 1024
        let line = "// 日本語" + String(repeating: "a", count: 1024) + "\n"
        var source = "let start = 1\n" + String(repeating: line, count: limit / line.utf8.count - 1)
        let tail = "\nlet end = 2"
        source += String(repeating: " ", count: limit - source.utf8.count - tail.utf8.count) + tail
        try Data(source.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let layout = try #require(editor.textView.layoutManager)
        await editor.syntaxDrawing.pending?.value
        let keyword = try #require(layout.syntaxInk(at: 0))
        #expect(layout.syntaxInk(at: editor.model.start(of: editor.model.lineCount - 1)) == keyword)
        #expect(layout.syntaxInk(at: editor.model.start(of: 1)) != keyword)

        // ディスクから開ける上限を、挿入中は超えられる。UTF-16長ではまだ上限内。
        try sendEditorKeys("i", in: window)
        editor.textView.insertText("x", replacementRange: editor.textView.selectedRange())
        #expect(editor.model.text.utf8.count == limit + 1)
        #expect(layout.delegate == nil && editor.syntaxDrawing.pending == nil)
        try sendEditorKeys("\u{1b}u", in: window)
        await editor.syntaxDrawing.pending?.value
        #expect(layout.syntaxInk(at: 0) == keyword)
    }
}

@Test(arguments: [":q\r", "ZZ", "ZQ", ":wq\r"]) @MainActor
func fileEditorHidesPreviewAndRestoresItsWidthOnQuit(_ keys: String) async throws {
    let defaults = MemoryDefaults()
    var previewTargets: [URL] = []
    let preview = PreviewController(readFolder: FolderPreviewRead.load, resolveContentType: { entry in
        previewTargets.append(entry.url)
        return entry.contentType
    }, makeQuickLook: { nil })
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    try await withBrowser(preview: preview, defaults: defaults, startupVisibleFrame: visibleFrame) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let split = try #require(preview.view.superview as? NSSplitView)
        split.setPosition(split.bounds.width - split.dividerThickness - 300, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        let width = preview.view.frame.width
        try await waitFor { !preview.isUpdating }
        let previewCount = previewTargets.count
        try #require(abs(width - 300) <= 1 && previewTargets.last == file)

        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil && !preview.isUpdating }
        split.layoutSubtreeIfNeeded()
        #expect(preview.view.superview == nil)
        #expect(split.arrangedSubviews.count == 1)
        #expect(pane.view.frame.width == split.bounds.width)
        pane.reload()
        try await waitFor { !pane.isLoading && !preview.isUpdating }
        #expect(previewTargets.count == previewCount)
        browser.saveWindowState()
        #expect(defaults.storedFlag(forKey: "previewHidden") == nil)

        let writes = keys == ":wq\r"
        if writes {
            try sendEditorKeys("ix\u{1b}", in: window)
            try #require(pane.editorDirty)
        }
        try sendEditorKeys(keys, in: window)
        if !writes { #expect(!preview.isUpdating) }
        try await waitFor { pane.fileEditor == nil && !preview.isUpdating }
        if writes { #expect(try String(contentsOf: file, encoding: .utf8) == "xtext") }
        #expect(window.firstResponder === pane.table)
        #expect(preview.view.superview === split)
        #expect(preview.view.frame.width == width)
        let restoredTargets = previewTargets.dropFirst(previewCount)
        #expect(!restoredTargets.isEmpty && restoredTargets.allSatisfy { $0 == file })
        #expect(defaults.storedFlag(forKey: "previewHidden") == nil)
    }
}

@MainActor private func clickPreview(_ view: NSView, in window: NSWindow) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    try #require(window.makeFirstResponder(nil))
    let point = view.convert(NSPoint(x: 5, y: 5), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }
}

@Test(arguments: ["md", "MARKDOWN", "alias"]) @MainActor
func fileEditorPreviewsSavedMarkdownAndKeepsScroll(_ ext: String) async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane, preview = browser.preview
        let root = URL(filePath: pane.directoryPath)
        let file = root.appending(component: "note.\(ext)")
        let target = ext == "alias" ? root.appending(component: "target.md") : file
        let paragraphs = String(repeating: "\n\n本文", count: 100)
        try Data(("# Title" + paragraphs).utf8).write(to: target)
        if file != target { try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target) }
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file && !preview.isUpdating }
        let web = try #require(preview.webPreview)
        let heading = "document.querySelector('h1').textContent"
        try #require(try await web.evaluateJavaScript(heading) as? String == "Title")
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try #require(preview.view.window === window && !web.isHidden)
        for view in [web, preview.view] {
            try clickPreview(view, in: window)
            let focused = window.firstResponder === editor.textView
            #expect(focused)
        }
        try #require(try await web.evaluateJavaScript("window.scrollTo(0, 120); window.scrollY") as? Int == 120)
        // 編集中の本文での描き直しを待たず、保存と再読み込みだけで更新されることを確かめる。
        preview.draftDelay = .seconds(60)
        try sendEditorKeys("Ax\u{1b}", in: window)
        try #require(pane.editorDirty)
        #expect(!preview.isUpdating)
        #expect(try await web.evaluateJavaScript(heading) as? String == "Title")
        try sendEditorKeys(":w\r", in: window)
        try await waitFor { !pane.savingEditor && !pane.isLoading && !preview.isUpdating }
        #expect(pane.fileEditor === editor && !pane.editorDirty && !web.isHidden)
        #expect(try await web.evaluateJavaScript(heading) as? String == "Titlex")
        #expect(try await web.evaluateJavaScript("window.scrollY") as? Int == 120)

        try sendEditorKeys("Ay\u{1b}", in: window)
        try Data("# External".utf8).write(to: target, options: .atomic)
        pane.applicationDidBecomeActive()
        try await waitFor { !pane.isLoading && !preview.isUpdating }
        // 保存していない変更がある間は、外部の変更ではなく編集中の本文を表示する。
        #expect(try await web.evaluateJavaScript(heading) as? String == "Titlexy")
        #expect(pane.editorDirty && editor.model.text == "# Titlexy" + paragraphs)
    }
}

@Test(arguments: ["html", "HTM", "svg"], [false, true]) @MainActor
func fileEditorRefreshesQuickLookOnSave(_ ext: String, throughLink: Bool) async throws {
    let preview = PreviewController { RecordingPreviewView(frame: .zero, style: .compact) }
    try await withBrowser(preview: preview, fixtureExtension: ext) { browser, window in
        let pane = browser.activePane
        let target = try #require(pane.previewEntry?.url)
        let file = throughLink ? target.deletingLastPathComponent().appending(component: "alias") : target
        if throughLink {
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
            pane.open(path: file.path)
        }
        try await waitFor { pane.previewEntry?.url == file && !preview.isUpdating }
        let quick = try #require(preview.view.subviews.compactMap { $0 as? RecordingPreviewView }.first)
        try #require(quick.previewItem?.previewItemURL == file)
        let count = quick.refreshCount
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try #require(quick.window === window && !quick.isHidden)
        try clickPreview(quick, in: window)
        let focused = window.firstResponder === editor.textView
        #expect(focused)
        try sendEditorKeys("ix\u{1b}", in: window)
        try #require(pane.editorDirty)
        #expect(!preview.isUpdating && quick.refreshCount == count)
        try sendEditorKeys(":w\r", in: window)
        try await waitFor { !pane.savingEditor && !pane.isLoading && !preview.isUpdating }
        #expect(pane.fileEditor === editor && !pane.editorDirty)
        #expect(try String(contentsOf: target, encoding: .utf8) == "xtext")
        #expect(quick.previewItem?.previewItemURL == file && quick.refreshCount == count + 1)
    }
}

@Test @MainActor func fileEditorPreviewFollowsRetargetedLinkOnActivation() async throws {
    try await withBrowser(fixtureExtension: "toml") { browser, _ in
        let pane = browser.activePane, preview = browser.preview
        let root = URL(filePath: pane.directoryPath)
        let config = try #require(pane.previewEntry?.url)
        let markdown = root.appending(component: "note.md")
        let link = root.appending(component: "alias")
        let manager = FileManager.default
        try Data("# Title".utf8).write(to: markdown)
        try manager.createSymbolicLink(at: link, withDestinationURL: markdown)
        pane.open(path: link.path, edit: true)
        try await waitFor { pane.fileEditor != nil && !preview.isUpdating }
        let editor = try #require(pane.fileEditor)
        try #require(!pane.editorDirty && preview.view.superview != nil && preview.webPreview?.isHidden == false)

        for target in [config, markdown] {
            try manager.removeItem(at: link)
            try manager.createSymbolicLink(at: link, withDestinationURL: target)
            pane.applicationDidBecomeActive()
            let resolved = target.resolvingSymlinksInPath()
            try await waitFor { editor.file.target == resolved && !pane.isLoading && !preview.isUpdating }
            #expect(pane.fileEditor === editor && !pane.editorDirty)
            #expect((preview.view.superview != nil) == (target == markdown))
        }
        let web = try #require(preview.webPreview)
        #expect(!web.isHidden)
        #expect(try await web.evaluateJavaScript("document.querySelector('h1').textContent") as? String == "Title")
    }
}

@Test @MainActor func fileEditorPreviewFollowsFocusAndFileTypeInTheSamePane() async throws {
    let defaults = MemoryDefaults()
    let preview = PreviewController { RecordingPreviewView(frame: .zero, style: .compact) }
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    try await withBrowser(preview: preview, fixtureExtension: "html", defaults: defaults,
                          startupVisibleFrame: visibleFrame) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let split = try #require(preview.view.superview as? NSSplitView)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil && !preview.isUpdating }
        let quick = try #require(preview.view.subviews.compactMap { $0 as? RecordingPreviewView }.first)
        try command("v", code: 9, in: window)
        try sendEditorKeys(" o", in: window)
        let list = browser.activePane
        try #require(list !== pane)
        try await waitFor { !list.isLoading }
        let minimum = window.contentMinSize
        #expect(minimum.width == 2 * PaneLayout.minimumPaneSize.width + PaneLayout.dividerWidth + 140 + split.dividerThickness)
        try sendEditorKeys("j", in: window)
        let other = try #require(list.previewEntry?.url)
        try #require(other != file)
        try await waitFor { quick.previewItem?.previewItemURL == other }
        try command("h", code: 4, in: window)
        #expect(quick.window === window && quick.previewItem?.previewItemURL == file)
        #expect(window.contentMinSize == minimum)

        // 一覧が別の行へ移っても、復活した編集中のパスを追う。
        try FileManager.default.removeItem(at: file)
        pane.reload()
        try await waitFor { !pane.isLoading && !preview.isUpdating }
        #expect(quick.previewItem == nil)
        try Data("<p>復元</p>".utf8).write(to: file)
        pane.reload()
        try await waitFor { !pane.isLoading && !preview.isUpdating }
        #expect(quick.previewItem?.previewItemURL == file)

        let config = file.deletingLastPathComponent().appending(component: "config.toml")
        try Data("enabled = true".utf8).write(to: config)
        pane.open(path: config.path, edit: true)
        try await waitFor { pane.fileEditor?.file.url == config }
        #expect(preview.view.superview == nil && window.contentMinSize == minimum)
        try command("l", code: 37, in: window)
        #expect(quick.window === window && quick.previewItem?.previewItemURL == other)
        try command("h", code: 4, in: window)
        #expect(preview.view.superview == nil)
        pane.open(path: file.path, edit: true)
        try await waitFor { pane.fileEditor?.file.url == file && !preview.isUpdating }
        #expect(quick.window === window && quick.previewItem?.previewItemURL == file)
        #expect(window.contentMinSize == minimum)
        #expect(defaults.storedFlag(forKey: "previewHidden") == nil)
    }
}

@Test @MainActor func fileEditorRestoresMarkdownPreviewRatioAfterFocusingAnotherEditor() async throws {
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    try await withBrowser(fixtureExtension: "md", startupVisibleFrame: visibleFrame) { browser, window in
        let markdown = browser.activePane, preview = browser.preview
        let split = try #require(preview.view.superview as? NSSplitView)
        try sendEditorKeys("\r", in: window)
        try await waitFor { markdown.fileEditor != nil && !preview.isUpdating }
        try command("v", code: 9, in: window)
        let other = browser.activePane
        try #require(other !== markdown)
        try await waitFor { !other.isLoading }
        let config = URL(filePath: other.directoryPath).appending(component: "config.toml")
        try Data("enabled = true".utf8).write(to: config)
        other.open(path: config.path, edit: true)
        try await waitFor { other.fileEditor?.file.url == config }

        try command("h", code: 4, in: window)
        try #require(browser.activePane === markdown && preview.view.superview === split)
        let originalWidth = preview.view.frame.width
        split.setPosition(760, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        try #require(preview.view.frame.width != originalWidth)
        let fraction = preview.view.frame.width / (split.bounds.width - split.dividerThickness)
        try command("l", code: 37, in: window)
        try #require(browser.activePane === other && preview.view.superview == nil)
        window.setContentSize(NSSize(width: 820, height: 500))
        try command("h", code: 4, in: window)
        #expect(browser.activePane === markdown && preview.view.superview === split)
        let available = split.bounds.width - split.dividerThickness
        #expect(preview.view.frame.width == (available * fraction).rounded())
    }
}

@Test @MainActor func fileEditorRestoresThePreviewRatioAfterWindowResize() async throws {
    let preview = PreviewController { nil }
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    try await withBrowser(preview: preview, startupVisibleFrame: visibleFrame) { browser, window in
        let pane = browser.activePane
        let split = try #require(preview.view.superview as? NSSplitView)
        try command("v", code: 9, in: window)
        let list = browser.activePane
        try #require(list !== pane)
        try await waitFor { !list.isLoading }
        let minimum = window.contentMinSize
        split.setPosition(650, ofDividerAt: 0)
        let fraction = preview.view.frame.width / (split.bounds.width - split.dividerThickness)
        try command("h", code: 4, in: window)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        #expect(preview.view.superview == nil)
        #expect(window.contentMinSize == minimum)

        let height = try #require(window.contentView?.bounds.height)
        window.setContentSize(NSSize(width: 820, height: height))
        let resizedFrame = window.frame
        let available = split.bounds.width - split.dividerThickness
        try command("l", code: 37, in: window)
        #expect(browser.activePane === list && preview.view.superview === split)
        #expect(preview.view.frame.width == (available * fraction).rounded())
        #expect(window.frame == resizedFrame)

        try command("h", code: 4, in: window)
        window.setContentSize(NSSize(width: minimum.width, height: height))
        let minimumFrame = window.frame
        try command("l", code: 37, in: window)
        #expect(browser.activePane === list && preview.view.superview === split)
        #expect(window.frame == minimumFrame && window.contentMinSize == minimum)
        #expect(preview.view.frame.width == 140)
    }
}

@Test(arguments: ["v", "s"]) @MainActor
func splittingKeepsTheEditingPositionAndFocus(_ key: String) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let file = try #require(first.previewEntry?.url)
        try Data(String(repeating: "行🐈 abcdef\n", count: 200).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let original = try #require(first.fileEditor)
        try sendEditorKeys("150Gllxzz", in: window)
        let cursor = original.model.cursor
        try #require(original.model.row == 149 && first.editorDirty)

        try command(key, code: key == "v" ? 9 : 1, in: window)
        let second = browser.activePane
        guard let editor = second.fileEditor else { Issue.record("分割先にエディターがない"); return }
        try #require(second !== first && editor !== original)
        #expect(window.firstResponder === editor.textView)
        #expect(editor.document === original.document && editor.model.cursor == cursor)
        #expect(editor.textView.string == original.textView.string && second.editorDirty)
        window.contentView?.layoutSubtreeIfNeeded()
        try expectVisibleCursor(editor)
        try expectVisibleCursor(original)
        try sendEditorKeys("gg", in: window)
        #expect(editor.model.row == 0 && original.model.cursor == cursor)
        try expectVisibleCursor(original)
        try sendEditorKeys(":q\r", in: window)
        #expect(browser.panes.count == 1 && browser.activePane === first && first.editorDirty)
        #expect(window.firstResponder === original.textView)
        try sendEditorKeys("u", in: window)
        #expect(!first.editorDirty)
    }
}

@Test(arguments: ["c", "o"]) @MainActor
func splittingAndRemovingPeersKeepsTheEditorPreviewHidden(_ removalKey: String) async throws {
    let preview = PreviewController { nil }
    try await withBrowser(preview: preview) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        #expect(preview.view.superview == nil)

        try command("v", code: 9, in: window)
        let peer = browser.activePane
        try #require(peer !== pane && browser.panes.count == 2)
        #expect(preview.view.superview == nil)
        #expect(window.firstResponder === peer.fileEditor?.textView)

        if removalKey == "o" { try command("h", code: 4, in: window) }
        try command(removalKey, code: removalKey == "c" ? 8 : 31, in: window)
        #expect(browser.panes.count == 1 && browser.activePane === pane)
        #expect(preview.view.superview == nil)
        #expect(window.firstResponder === editor.textView && pane.fileEditor === editor)
        try sendEditorKeys(":q\r", in: window)
        #expect(preview.view.superview != nil && window.firstResponder === pane.table)
    }
}

@Test(arguments: [CGFloat(425), 550, 566, 650], ["swift", "md"]) @MainActor
func splittingFromTheEditorReservesOnlyTheRequiredPreviewWidth(_ width: CGFloat, _ ext: String) async throws {
    let preview = PreviewController { nil }
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    try await withBrowser(preview: preview, fixtureExtension: ext, startupVisibleFrame: visibleFrame) { browser, window in
        let pane = browser.activePane
        window.setContentSize(NSSize(width: width, height: 500))
        let frame = window.frame
        try command("v", code: 9, in: window)
        try #require(browser.panes.count == 1 && preview.view.superview != nil)
        try #require(status(pane).contains("左右に分割する幅が足りません"))

        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        try command("v", code: 9, in: window)
        if ext == "md" || width < 566 {
            #expect(browser.panes.count == 1 && browser.activePane === pane)
            #expect(try status(pane).contains("左右に分割する幅が足りません"))
            try command("s", code: 1, in: window)
        }
        #expect(browser.panes.count == 2 && browser.activePane !== pane)
        #expect(browser.activePane.fileEditor?.document === pane.fileEditor?.document)
        #expect(window.frame == frame)
        #expect((preview.view.superview != nil) == (ext == "md"))
    }
}

@Test(arguments: ["rtf", "md", "html", "svg"]) @MainActor
func fileEditorKeepsTheSavedHiddenPreviewSetting(_ ext: String) async throws {
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    let preview = PreviewController { nil }
    try await withBrowser(preview: preview, fixtureExtension: ext, defaults: defaults) { browser, window in
        let pane = browser.activePane
        #expect(!preview.isViewLoaded)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        #expect(!preview.isViewLoaded)
        browser.saveWindowState()
        #expect(defaults.storedFlag(forKey: "previewHidden") == true)
        try sendEditorKeys(":q\r", in: window)
        #expect(pane.fileEditor == nil && !preview.isViewLoaded)
        #expect(defaults.storedFlag(forKey: "previewHidden") == true)
        try sendEditorKeys("P", in: window)
        #expect(preview.view.superview != nil && !defaults.bool(forKey: "previewHidden"))
        try sendEditorKeys("P", in: window)
        #expect(preview.view.superview == nil && defaults.bool(forKey: "previewHidden"))
    }
}

@Test @MainActor func fileEditorClipsScrolledTextAboveTheStatusLineAfterWindowResize() async throws {
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(preview: PreviewController { nil }, defaults: defaults, startupVisibleFrame: visibleFrame) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = (1...92).map { row in
            "\(row) " + String(repeating: "折り返して表示する日本語の長い行。", count: 8)
        }.joined(separator: "\n")
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        editor.scrollView.scrollerStyle = .legacy
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let originalSize = editor.frame.size
        resizeWindowAsUser(browser, window: window,
                           to: NSRect(origin: window.frame.origin, size: NSSize(width: 910, height: 555)))
        content.layoutSubtreeIfNeeded()
        try sendEditorKeys("42G$", in: window)

        let clip = editor.scrollView.contentView
        let text = editor.textView
        let status = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let visibleText = text.convert(text.visibleRect, to: editor)
        #expect(editor.frame.width < originalSize.width && editor.frame.height < originalSize.height)
        #expect(clip.bounds.minX == 0 && clip.bounds.minY > 0)
        #expect(text.frame.width == clip.bounds.width)
        try expectVisibleCursor(editor)
        #expect(editor.clipsToBounds)
        #expect(editor.scrollView.bounds.contains(clip.frame))
        #expect(!visibleText.isEmpty && editor.bounds.contains(visibleText))
        #expect(!editor.convert(visibleText, to: pane.view).intersects(status.frame))
    }
}

@Test @MainActor func fileEditorKeepsPanePathLayoutAndUpdatesTitleAcrossExternalOpen() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let child = file.deletingLastPathComponent().appending(component: "原稿", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let content = try #require(window.contentView)
        let bar = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        let path = try #require(pane.view.subviews.compactMap { $0 as? PathField }.first)
        content.layoutSubtreeIfNeeded()
        let originalHeight = path.ring.frame.height
        let previewWidth = browser.preview.view.frame.width
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        content.layoutSubtreeIfNeeded()
        #expect(path.ring.frame.minX == 18 && path.ring.frame.height == originalHeight && originalHeight == 28)
        #expect(pane.view.bounds.maxX - path.ring.frame.maxX == 18)
        #expect(browser.preview.view.superview == nil)
        #expect(path.toolTip == file.path)
        let name = file.lastPathComponent
        #expect(bar.label.stringValue == name && window.title == name)

        try sendEditorKeys("x", in: window)
        pane.open(path: child.path)
        await pane.externalOpenTask?.value
        #expect(pane.editorDirty && pane.directoryPath == file.deletingLastPathComponent().path)
        #expect(browser.preview.view.superview == nil)
        try sendEditorKeys("u", in: window)
        pane.open(path: child.path)
        try await waitFor { pane.fileEditor == nil && pane.directoryPath == child.path && !pane.isLoading }
        #expect(browser.preview.view.superview != nil && browser.preview.view.frame.width == previewWidth)
        #expect(window.firstResponder === pane.table)
        #expect(bar.label.stringValue == "原稿" && window.title == "原稿")
    }
}

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) @MainActor
func fileEditorDrawsYanksAndClearsThemOnInputOrTimeout(_ appearance: NSAppearance.Name) async throws {
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        window.appearance = NSAppearance(named: appearance)
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("one two\n\nlast".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        await editor.syntaxDrawing.pending?.value
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()

        try sendEditorKeys("2yy", in: window)
        #expect(editor.textView.yankHighlight == .lines(0...1))
        let text = editor.textView
        let point = text.convert(NSPoint(x: 100, y: text.textContainerOrigin.y + text.lineHeight * 1.5), to: content)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let pixel = try #require(bitmap.colorAt(x: Int(point.x * CGFloat(bitmap.pixelsWide) / content.bounds.width),
            y: Int((content.bounds.maxY - point.y) * CGFloat(bitmap.pixelsHigh) / content.bounds.height))?.usingColorSpace(.sRGB))
        #expect(pixel.blueComponent > pixel.greenComponent + 0.06)

        try sendEditorKeys("l", in: window)
        #expect(editor.textView.yankHighlight == nil)
        #expect(editor.model.cursor == 1)
        try sendEditorKeys("yw", in: window)
        #expect(editor.textView.yankHighlight == .characters(NSRange(location: 1, length: 3)))
        try await waitFor { editor.textView.yankHighlight == nil }
        #expect(editor.model.text == "one two\n\nlast" && !editor.model.dirty)
        try sendEditorKeys("x", in: window)
        #expect(editor.textView.yankHighlight == nil)
    }
}

@Test @MainActor func fileEditorPutsParagraphAndLeavesCursorOnFollowingLine() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(preview: PreviewController { nil }, pasteboard: board) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let paragraph = "一行目\n二行目\n\n"
        let original = paragraph + "  次の段落"
        try Data(original.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("yapgP", in: window)
        #expect(editor.model.text == paragraph + original)
        #expect(editor.model.cursor == paragraph.utf16.count)
        #expect(board.string(forType: .string) == paragraph)
        try sendEditorKeys("u}gp", in: window)
        #expect(editor.model.text == paragraph + original)
        #expect(editor.model.cursor == 2 * paragraph.utf16.count)
    }
}

@Test @MainActor func fileEditorUsesLinewisePasteOnlyWhileItOwnsTheClipboard() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(preview: PreviewController { nil }, pasteboard: board) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("yyp", in: window)
        #expect(editor.model.text == "text\ntext")
        #expect(board.string(forType: .string) == "text\n")
        try sendEditorKeys("u", in: window)
        board.clearContents()
        board.setString("text\n", forType: .string)
        try sendEditorKeys("p", in: window)
        #expect(editor.model.text == "ttext\next")
    }
}

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) @MainActor
func fileEditorPaintsCurrentAndOtherSearchMatches(_ appearance: NSAppearance.Name) async throws {
    try await withBrowser(fixtureExtension: "swift") { browser, window in
        window.appearance = NSAppearance(named: appearance)
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        try Data("word word".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        await editor.syntaxDrawing.pending?.value
        try sendEditorKeys("/word", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        let text = editor.textView
        let layout = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        let rect = text.visibleRect
        let bitmap = try #require(text.bitmapImageRepForCachingDisplay(in: rect))
        text.cacheDisplay(in: rect, to: bitmap)
        @MainActor func background(at offset: Int) throws -> NSColor {
            let glyph = layout.glyphIndexForCharacter(at: offset)
            let box = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let x = box.midX + text.textContainerOrigin.x - rect.minX
            let y = box.minY + text.textContainerOrigin.y + 1 - rect.minY
            return try #require(bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide) / rect.width),
                                               y: Int(y * CGFloat(bitmap.pixelsHigh) / rect.height))?.usingColorSpace(.sRGB))
        }
        let originalBackground = try background(at: 4)
        let other = try background(at: 2), current = try background(at: 7)
        #expect(other.blueComponent > other.redComponent + 0.05)
        #expect(current.redComponent > current.blueComponent + 0.1)
        try sendEditorKeys("\r\u{1b}", in: window)
        text.cacheDisplay(in: rect, to: bitmap)
        #expect(try background(at: 2) == originalBackground)
        #expect(try background(at: 7) == originalBackground)
        let range = NSRange(location: 0, length: 9)
        #expect(editor.model.searchHighlights(in: range).isEmpty)
        try sendEditorKeys("n", in: window)
        #expect(editor.model.searchHighlights(in: range).count == 2)
    }
}

@Test @MainActor func fileEditorRepeatsChangeOnTheNextSearchMatch() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(pasteboard: board) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("a foo b foo\nfoo".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("/foo\rcgn", in: window)
        #expect(editor.model.mode == .insert)
        editor.textView.insertText("置換", replacementRange: NSRange(location: NSNotFound, length: 0))
        try sendEditorKeys("\u{1b}..", in: window)
        #expect(editor.textView.string == "a 置換 b 置換\n置換")
        try sendEditorKeys("u", in: window)
        #expect(editor.textView.string == "a 置換 b 置換\nfoo")
    }
}

@Test @MainActor func fileEditorClipsDenseSearchHighlightsAndReindexesReloadedText() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        let line = String(repeating: "x ", count: 2048)
        try Data(Array(repeating: line, count: 5).joined(separator: "\n").utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("/x", in: window)
        try await waitFor {
            editor.model.cursor == 2 && editor.model.searchHighlights(in: NSRange(location: 0, length: 20_484)).count == 10_240
        }
        try sendEditorKeys("\r", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        let rect = NSRect(x: 5, y: 5, width: 100, height: 50)
        var boxes = [NSRect]()
        editor.textView.enumerateSearchHighlights(in: rect) { box, _ in boxes.append(box) }
        #expect((10..<45).contains(boxes.count))
        #expect(boxes.allSatisfy(rect.contains))
        try Data("new xx".utf8).write(to: url)
        pane.applicationDidBecomeActive()
        try await waitFor { editor.model.text == "new xx" }
        #expect(Array(editor.model.searchHighlights(in: NSRange(location: 0, length: 6))).map(\.location) == [4, 5])
        try sendEditorKeys("n", in: window)
        #expect(editor.model.column == 4)
    }
}

@Test @MainActor func fileEditorRevealsMatchesOnWrappedLinesAcrossSearchBoundaries() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        let body = "hit-only\n" + String(repeating: "line\n", count: 120) + String(repeating: "z", count: 300) + "hit"
        try Data(body.utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let clip = editor.scrollView.contentView
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("G$/hit", in: window)
        #expect(editor.model.cursor == 0 && clip.bounds.origin == .zero)
        try sendEditorKeys("\rN", in: window)
        #expect(editor.model.searchWrapped && editor.model.row == 121)
        #expect(clip.bounds.minX == 0 && clip.bounds.minY > 0)
        try expectVisibleCursor(editor)
        try sendEditorKeys("n", in: window)
        #expect(editor.model.searchWrapped && editor.model.cursor == 0 && clip.bounds.origin == .zero)
        // 1件だけの一致が現在のカーソル位置でも、手動スクロールで見えなくなった行を表示する。
        clip.scroll(to: NSPoint(x: 0, y: 500))
        #expect(clip.bounds.minY > 0)
        try sendEditorKeys("/hit-", in: window)
        #expect(editor.model.cursor == 0 && clip.bounds.minY == 0)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.searchWrapped && clip.bounds.minY == 0)
    }
}

@Test @MainActor func fileEditorKeepsShiftedHighlightsUntilTheNewScanArrives() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        try Data(("find fine\n" + String(repeating: "padding\n", count: 3_000)).utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("/fin", in: window)
        let firstLine = NSRange(location: 0, length: 12)
        try await waitFor { editor.model.searchHighlights(in: firstLine).count == 2 }
        // MainActorを明け渡す前に、旧検索語の2件が残っていることを確かめる。
        try sendEditorKeys("d", in: window)
        #expect(editor.model.searchHighlights(in: firstLine).map(\.location) == [0, 5])
        #expect(editor.model.searchStatus == "[2/2]")
        try await waitFor { editor.model.searchHighlights(in: firstLine).count == 1 }
        try sendEditorKeys("\ri", in: window)
        editor.textView.insertText("あ", replacementRange: editor.textView.selectedRange())
        #expect(editor.model.searchHighlights(in: firstLine).map(\.location) == [1])
        #expect(editor.model.searchStatus == "[1/1]")
        try await waitFor { editor.model.searchScan == nil }
        editor.textView.insertText("日", replacementRange: NSRange(location: 0, length: 0))
        #expect(editor.model.searchHighlights(in: firstLine).map(\.location) == [2])
        var painted = false
        editor.textView.enumerateSearchHighlights(in: editor.textView.visibleRect) { _, _ in painted = true }
        #expect(painted)
    }
}

@MainActor func expectVisibleCursor(_ editor: FileEditorView) throws {
    let view = editor.textView
    let cursor = try #require(view.lineFragment(at: editor.model.cursor))
    #expect(cursor.minY >= view.visibleRect.minY - 1)
    #expect(cursor.maxY <= view.visibleRect.maxY + 1)
    #expect(view.visibleRect.minX == 0)
}

@Test(arguments: [NSScroller.Style.legacy, .overlay]) @MainActor
func fileEditorWrapsLongLinesToTheClipWidth(_ scrollerStyle: NSScroller.Style) async throws {
    let defaults = MemoryDefaults()
    defaults.set(try JSONEncoder().encode(NSSize(width: 1280, height: 740)), forKey: BrowserWindowController.windowSizeKey)
    let visibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
    try await withBrowser(preview: PreviewController { nil }, defaults: defaults, startupVisibleFrame: visibleFrame) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let longLine = String(repeating: "長い行を表示する。", count: 20)
        let body = "# TSUZURA\n\n" + String(repeating: longLine + "\n\n", count: 130)
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let scroll = editor.scrollView
        let clip = scroll.contentView
        #expect(clip.bounds.minX == 0)
        scroll.scrollerStyle = scrollerStyle
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(editor.textView.frame.width == clip.bounds.width)
        let start = editor.model.start(of: 2)
        let first = try #require(editor.textView.lineFragment(at: start))
        let last = try #require(editor.textView.lineFragment(at: start + longLine.utf16.count - 1))
        #expect(last.minY > first.minY)
        #expect(editor.model.cursor == 0)
        #expect(clip.bounds.minX == 0)
        #expect(editor.textView.visibleRect.minX == 0)
        #expect(!scroll.hasHorizontalScroller)
        #expect(scroll.frame.minX > editor.bounds.minX)
    }
}

@Test @MainActor func fileEditorReloadsWithTheWrappedCursorVisible() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let line = String(repeating: "0123456789", count: 1000)
        try Data((line + "\nbefore").utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let scroll = editor.scrollView
        let clip = scroll.contentView
        window.contentView?.layoutSubtreeIfNeeded()

        try sendEditorKeys("25l", in: window)
        try expectVisibleCursor(editor)
        let updated = line + "\nupdated"
        try Data(updated.utf8).write(to: file, options: .atomic)
        pane.applicationDidBecomeActive()
        try await waitFor { editor.model.text == updated }
        #expect(editor.model.cursor == 25)
        #expect(clip.bounds.minX == 0)

        try sendEditorKeys("$", in: window)
        #expect(clip.bounds.minY > 0)
        try expectVisibleCursor(editor)
        let updatedAgain = line + "\nupdated again"
        try Data(updatedAgain.utf8).write(to: file, options: .atomic)
        pane.applicationDidBecomeActive()
        try await waitFor { editor.model.text == updatedAgain }
        #expect(editor.model.cursor == line.utf16.count - 1)
        try expectVisibleCursor(editor)
    }
}

@Test @MainActor func fileEditorReflowsLongLinesOnResizeWithoutEditingTheFile() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = String(repeating: "あいう🐦", count: 500)
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("$", in: window)
        let view = editor.textView
        let end = try #require(view.lineFragment(at: editor.model.cursor))
        try expectVisibleCursor(editor)
        let size = window.frame.size
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: size.width * 0.6, height: size.height)), display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        let narrow = try #require(view.lineFragment(at: editor.model.cursor))
        #expect(narrow.minY > end.minY)
        try expectVisibleCursor(editor)
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try #require(view.lineFragment(at: editor.model.cursor)).minY == end.minY)
        #expect(view.string == body && editor.model.lineCount == 1 && !editor.model.dirty)
        try sendEditorKeys("A", in: window)
        view.insertText("追記", replacementRange: view.selectedRange())
        try expectVisibleCursor(editor)
        try sendEditorKeys("\u{1b}:wq\r", in: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(try Data(contentsOf: file) == Data((body + "追記").utf8))
    }
}

@Test @MainActor func fileEditorHalfPageRevealsTheCursorOnShortAndWrappedLines() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        var lines = Array(repeating: String(repeating: "x", count: 300), count: 40) + Array(repeating: "x", count: 60)
        lines[41] = String(repeating: "x", count: 35)
        lines[43] = String(repeating: "x", count: 300)
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let source = try #require(pane.fileEditor)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = FileEditorView(file: source.file, board: board)
        editor.scrollView.scrollerStyle = .overlay
        let shortWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: editor.textView.lineHeight * 20 + 2),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        shortWindow.contentView = editor
        editor.layoutSubtreeIfNeeded()
        let clip = editor.scrollView.contentView
        try #require(Int(clip.bounds.height / editor.textView.lineHeight) == 20)

        for key in "20G$zz" { _ = editor.key(key) }
        try expectVisibleCursor(editor)
        let initial = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        let height = editor.textView.lineHeight
        for _ in 0..<3 {
            let before = try #require(editor.textView.lineFragment(at: editor.model.cursor))
            _ = editor.key("\u{04}")
            let moved = try #require(editor.textView.lineFragment(at: editor.model.cursor))
            #expect(abs(moved.minY - before.minY - 10 * height) < height / 2)
            try expectVisibleCursor(editor)
        }
        for _ in 0..<3 { _ = editor.key("\u{15}") }
        let back = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        #expect(abs(back.minY - initial.minY) < height / 2)
        for key in "20G$1\u{04}" { _ = editor.key(key) }
        let next = try #require(editor.textView.lineFragment(at: editor.model.start(of: 20)))
        let arrived = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        #expect(arrived.minY == next.minY)
        for key in "40G$1\u{15}" { _ = editor.key(key) }
        let saved = editor.model.cursor
        for key in "2\u{04}" { _ = editor.key(key) }
        #expect(editor.model.row == 40)
        _ = editor.key("\u{15}")
        #expect(editor.model.cursor == saved)
        for key in "40G$1\u{15}0\u{04}" { _ = editor.key(key) }
        let second = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        let firstColumn = try #require(editor.textView.characterIndex(atY: second.midY))
        #expect(editor.model.cursor == firstColumn)
        for key in "40G$5h1\u{04}" { _ = editor.key(key) }
        #expect(editor.model.row == 40 && editor.model.column == 0)
        _ = editor.key("\u{04}")
        #expect(editor.model.row == 41 && editor.model.column > 0)
        for key in "42G019l1\u{04}\u{04}" { _ = editor.key(key) }
        #expect(editor.model.row == 43 && editor.model.column == 19)
        for key in "41Gzz" { _ = editor.key(key) }
        _ = editor.key("\u{15}")
        #expect(editor.model.row < 40)
        try expectVisibleCursor(editor)
        #expect(!shortWindow.isVisible)
    }
}

@Test @MainActor func fileEditorAlignsCursorLineInTheViewport() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(String(repeating: "line of text\n", count: 160).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("80G3l", in: window)
        let cursor = editor.model.cursor
        let row = editor.model.row
        let clip = editor.scrollView.contentView
        let rows = Int(clip.bounds.height / editor.textView.lineHeight)
        let middle = (rows - 1) / 2
        for (keys, offset) in [("zt", -5), ("zz", -middle), ("zb", 5 - rows + 1)] {
            try sendEditorKeys(keys, in: window)
            let fragment = try #require(editor.textView.lineFragment(at: editor.model.start(of: row + offset)))
            #expect(abs(clip.bounds.minY - fragment.minY) <= 1)
            #expect(editor.model.cursor == cursor)
        }

        try sendEditorKeys("Gzt", in: window)
        let lastContext = try #require(editor.textView.lineFragment(at: editor.model.start(of: editor.model.row - 5)))
        #expect(abs(clip.bounds.minY - lastContext.minY) <= 1)
        try sendEditorKeys("ggzt", in: window)
        #expect(clip.bounds.minY == 0 && editor.model.row == 0)
    }
}

@Test @MainActor func fileEditorKeepsFiveContextLinesWhenMovingOneLine() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data(String(repeating: "line of text\n", count: 160).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let clip = editor.scrollView.contentView
        let text = editor.textView

        try sendEditorKeys("80Gzb", in: window)
        for _ in 0..<8 {
            let before = clip.bounds.minY
            try sendEditorKeys("j", in: window)
            #expect(abs(clip.bounds.minY - before - text.lineHeight) <= 1)
            let context = try #require(text.lineFragment(at: editor.model.start(of: editor.model.row + 5)))
            #expect(context.maxY <= clip.bounds.maxY + 1)
        }

        try sendEditorKeys("zt", in: window)
        for _ in 0..<8 {
            let before = clip.bounds.minY
            try sendEditorKeys("k", in: window)
            #expect(abs(clip.bounds.minY - before + text.lineHeight) <= 1)
            let context = try #require(text.lineFragment(at: editor.model.start(of: editor.model.row - 5)))
            #expect(context.minY >= clip.bounds.minY - 1)
        }

        try sendEditorKeys("zb", in: window)
        let beforeInsert = clip.bounds.minY
        try sendEditorKeys("o", in: window)
        #expect(abs(clip.bounds.minY - beforeInsert - text.lineHeight) <= 1)
        let beforeInput = clip.bounds.minY
        text.insertText("\n日本", replacementRange: text.selectedRange())
        #expect(abs(clip.bounds.minY - beforeInput - text.lineHeight) <= 1)
        try sendEditorKeys("\u{1b}u", in: window)
    }
}

@Test @MainActor func fileEditorCentersFarJumpsAndUsesBothMiddleRowsInAShortViewport() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        let lines = (1...199).map { $0 == 150 ? "needle" : "line \($0)" }
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let clip = editor.scrollView.contentView
        let rows = Int(clip.bounds.height / editor.textView.lineHeight)
        let center = (rows - 1) / 2

        try sendEditorKeys("40Gzt", in: window)
        let near = 34 + rows
        try sendEditorKeys("\(near + 1)G", in: window)
        let nearContext = try #require(editor.textView.lineFragment(at: editor.model.start(of: near + 5)))
        #expect(clip.bounds.maxY - nearContext.maxY >= -1)
        #expect(clip.bounds.maxY - nearContext.maxY < editor.textView.lineHeight)
        let originalOrigin = clip.bounds.origin
        try sendEditorKeys("/needle", in: window)
        #expect(editor.model.row == 149)
        #expect(clip.bounds.minY > originalOrigin.y)
        try sendEditorKeys("x", in: window)
        #expect(editor.model.row == near)
        #expect(clip.bounds.origin == originalOrigin)
        try sendEditorKeys("\u{1b}/needle\u{1b}", in: window)
        #expect(editor.model.row == near)
        #expect(clip.bounds.origin == originalOrigin)
        try sendEditorKeys("/needle\r", in: window)
        #expect(editor.model.row == 149)
        let searchTop = try #require(editor.textView.lineFragment(at: editor.model.start(of: 149 - center)))
        #expect(abs(clip.bounds.minY - searchTop.minY) <= 1)
        window.sendEvent(try editorKeyEvent("o", .control, "\u{0f}", in: window))
        #expect(editor.model.row == near)
        let jumpTop = try #require(editor.textView.lineFragment(at: editor.model.start(of: near - center)))
        #expect(abs(clip.bounds.minY - jumpTop.minY) <= 1)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let short = FileEditorView(file: editor.file, board: board)
        let size = NSSize(width: 420, height: short.textView.lineHeight * 10 + 2)
        let shortWindow = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                   backing: .buffered, defer: false)
        shortWindow.contentView = short
        short.layoutSubtreeIfNeeded()
        try #require(Int(short.scrollView.contentView.bounds.height / short.textView.lineHeight) == 10)
        for key in "80Gzt" { _ = short.key(key) }
        let top = short.scrollView.contentView.bounds.minY
        _ = short.key("j")
        #expect(short.scrollView.contentView.bounds.minY == top)
        _ = short.key("j")
        #expect(abs(short.scrollView.contentView.bounds.minY - top - short.textView.lineHeight) <= 1)
        _ = short.key("k")
        #expect(abs(short.scrollView.contentView.bounds.minY - top - short.textView.lineHeight) <= 1)
        _ = short.key("k")
        #expect(abs(short.scrollView.contentView.bounds.minY - top) <= 1)
        for key in "Gzz" { _ = short.key(key) }
        let centeredEnd = try #require(short.textView.lineFragment(at: short.model.start(of: 194)))
        #expect(abs(short.scrollView.contentView.bounds.minY - centeredEnd.minY) <= 1)
        for key in "Gzt" { _ = short.key(key) }
        let endContext = try #require(short.textView.lineFragment(at: short.model.start(of: short.model.row - 5)))
        #expect(abs(short.scrollView.contentView.bounds.minY - endContext.minY) <= 1)
        shortWindow.setContentSize(NSSize(width: size.width, height: short.textView.lineHeight * 8 + 2))
        short.layoutSubtreeIfNeeded()
        try #require(Int(short.scrollView.contentView.bounds.height / short.textView.lineHeight) == 8)
        for key in "80Gzt" { _ = short.key(key) }
        let eightRowTop = short.scrollView.contentView.bounds.minY
        _ = short.key("j")
        #expect(abs(short.scrollView.contentView.bounds.minY - eightRowTop - short.textView.lineHeight) <= 1)
        shortWindow.setContentSize(NSSize(width: size.width, height: short.textView.lineHeight * 6 + 2))
        short.layoutSubtreeIfNeeded()
        try #require(Int(short.scrollView.contentView.bounds.height / short.textView.lineHeight) == 6)
        for key in "80Gzb" { _ = short.key(key) }
        let bottomTop = try #require(short.textView.lineFragment(at: short.model.start(of: 76)))
        #expect(abs(short.scrollView.contentView.bounds.minY - bottomTop.minY) <= 1)
        for key in "ggjjj" { _ = short.key(key) }
        #expect(short.scrollView.contentView.bounds.minY == 0 && short.model.row == 3)
        _ = short.key("j")
        let nextTop = try #require(short.textView.lineFragment(at: short.model.start(of: 1)))
        #expect(abs(short.scrollView.contentView.bounds.minY - nextTop.minY) <= 1)
        #expect(!shortWindow.isVisible)
    }
}

@Test @MainActor func fileEditorControlAEFollowLogicalLineBoundariesInNormalMode() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let line = "    42 " + String(repeating: "あ", count: 300) + "🐦"
        try Data("前\n\(line)\n\n次".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        let start = editor.model.start(of: 1)
        let end = start + line.dropLast().utf16.count
        let first = try #require(editor.textView.lineFragment(at: start))
        let last = try #require(editor.textView.lineFragment(at: end))
        try #require(first.minY < last.minY)
        let controlA = try editorKeyEvent("a", .control, "\u{01}", in: window)
        let controlE = try editorKeyEvent("e", .control, "\u{05}", in: window)

        try sendEditorKeys("j^", in: window)
        window.sendEvent(controlA)
        #expect(editor.model.cursor == start)
        window.sendEvent(controlE)
        #expect(editor.model.cursor == end)
        #expect(editor.textView.selectedRange() == editor.model.selection)
        try sendEditorKeys("j", in: window)
        window.sendEvent(controlA)
        window.sendEvent(controlE)
        #expect(editor.model.cursor == editor.model.start(of: 2))
        #expect(editor.model.mode == .normal && !editor.model.dirty)
    }
}

@Test @MainActor func fileEditorControlAEDoNotCompletePendingCommandsOrExtendSelections() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("abc".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let model = try #require(pane.fileEditor?.model)
        try sendEditorKeys("l", in: window)
        for prefix in ["d", "r", "2", ":", "v"] {
            try sendEditorKeys(prefix, in: window)
            let pending = model.pending
            let selection = model.selection
            window.sendEvent(try editorKeyEvent("a", .control, "\u{01}", in: window))
            window.sendEvent(try editorKeyEvent("e", .control, "\u{05}", in: window))
            #expect(model.pending == pending && model.selection == selection)
            #expect(model.cursor == 1 && !model.dirty)
            try sendEditorKeys("\u{1b}", in: window)
        }
        try sendEditorKeys("i", in: window)
        #expect(!pane.handle(key: KeyStroke("a", modifiers: .control)))
        #expect(!pane.handle(key: KeyStroke("e", modifiers: .control)))
        #expect(model.mode == .insert && model.cursor == 1 && !model.dirty)
    }
}

@Test(arguments: [NSEvent.ModifierFlags.command, .control]) @MainActor
func fileEditorHalfPageKeysKeepTheCursorAtTheSameViewportHeight(_ modifiers: NSEvent.ModifierFlags) async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let line = "line 日本語 🐦\n"
        let body = String(repeating: "ASCII line\n", count: 84) + String(repeating: line, count: 120)
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("80G3lzz", in: window)
        let clip = editor.scrollView.contentView
        let start = editor.model.row
        let fragment = try #require(editor.textView.lineFragment(at: editor.model.start(of: start)))
        let relativeY = fragment.minY - clip.bounds.minY
        let halfPage = max(1, Int(clip.bounds.height / editor.textView.lineHeight) / 2)
        let down = try editorKeyEvent("d", modifiers, modifiers == .command ? "d" : "\u{04}", in: window)
        let up = try editorKeyEvent("u", modifiers, modifiers == .command ? "u" : "\u{15}", in: window)
        @MainActor func sendHalfPage(_ event: NSEvent) {
            if modifiers == .command { #expect(window.performKeyEquivalent(with: event)) }
            else { window.sendEvent(event) }
        }

        sendHalfPage(down)
        #expect(editor.model.row == start + halfPage && editor.model.column == 3)
        let moved = try #require(editor.textView.lineFragment(at: editor.model.start(of: editor.model.row)))
        #expect(abs(moved.minY - clip.bounds.minY - relativeY) <= 1)
        sendHalfPage(up)
        #expect(editor.model.row == start && editor.model.column == 3)
        #expect(abs(fragment.minY - clip.bounds.minY - relativeY) <= 1)

        try sendEditorKeys("v3", in: window)
        let selection = editor.model.selection
        sendHalfPage(down)
        #expect(editor.model.row == start + 3 && editor.model.mode == .visual)
        #expect(editor.model.selection.location == selection.location && editor.model.selection.length > selection.length)
        sendHalfPage(up)
        #expect(editor.model.row == start && editor.model.column == 3 && editor.model.selection == selection)
        try sendEditorKeys("\u{1b}", in: window)

        let farBelow = try #require(editor.textView.lineFragment(at: editor.model.start(of: 140)))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: farBelow.minY))
        editor.scrollView.reflectScrolledClipView(clip)
        #expect(clip.bounds.minY > fragment.maxY)
        sendHalfPage(down)
        let visible = try #require(editor.textView.lineFragment(at: editor.model.start(of: editor.model.row)))
        #expect(visible.minY >= clip.bounds.minY - 1 && visible.maxY <= clip.bounds.maxY + 1)
    }
}

@Test(arguments: ["d", "u"]) @MainActor
func fileEditorCommandHalfPageKeysCancelTheLayoutPrefixAndLeaveTextInputToAppKit(_ key: String) async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        let event = try editorKeyEvent(key, .command, key, in: window)
        let menu = TsuzuraApp.makeMainMenu()
        #expect(!menu.performKeyEquivalent(with: event))
        #expect(!window.performKeyEquivalent(with: event))

        let file = try #require(pane.previewEntry?.url)
        try Data(String(repeating: "line\n", count: 100).utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("50G", in: window)
        let row = editor.model.row
        window.sendEvent(try editorKeyEvent("w", .control, "\u{17}", in: window))
        try #require(pane.awaitingPrefixKey)
        #expect(window.performKeyEquivalent(with: event))
        #expect(!pane.awaitingPrefixKey && editor.model.row == row && browser.panes.count == 1)

        for input in ["i", ":2", "/line"] {
            try sendEditorKeys(input, in: window)
            let responder = window.firstResponder
            let cursor = editor.model.cursor
            let pending = editor.model.pending
            let text = editor.model.text
            #expect(!window.performKeyEquivalent(with: event))
            #expect(window.firstResponder === responder && editor.model.cursor == cursor)
            #expect(editor.model.pending == pending && editor.model.text == text)
            try sendEditorKeys("\u{1b}", in: window)
        }
    }
}

@Test @MainActor func fileEditorDoesNotScrollHorizontallyWhenItsLinesFit() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = String(repeating: "短い行\n", count: 110)
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let scroll = editor.scrollView
        scroll.scrollerStyle = .legacy
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("G", in: window)
        let clip = scroll.contentView
        #expect(clip.bounds.minY > 0)
        #expect(editor.textView.frame.width <= clip.bounds.width)
        #expect(!scroll.hasHorizontalScroller)
    }
}

@Test @MainActor func fileEditorCanGrowAndSaveAFileOpenedAtTheLimit() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let line = String(repeating: "a", count: 127) + "\n"
        let original = String(repeating: line, count: EditorFile.limit / 128)
        try Data(original.utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys("GAq\u{1b}:wq\r", in: window)
        try await waitFor { pane.fileEditor == nil && !pane.isLoading }
        #expect(try Data(contentsOf: file) == Data((original.dropLast() + "q\n").utf8))
    }
}

@Test @MainActor func fileEditorOpensBinaryExternallyAndLeavesSelectionOpenBehaviorIntact() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        var opened: [URL] = []
        pane.openExternally = { opened.append($0) }
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("v\r", in: window)
        #expect(opened == [file])
        try sendEditorKeys("\u{1b}", in: window)
        try Data([0xff, 0]).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { opened.count == 2 }
        #expect(opened.last == file)
        #expect(pane.fileEditor == nil)
    }
}

@Test(arguments: ["c", "o"]) @MainActor
func splittingDuringInsertCommitsOnceAndLetsOneEditorClose(_ key: String) async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let original = try #require(first.fileEditor)
        try sendEditorKeys("3i", in: window)
        original.textView.insertText("猫", replacementRange: original.textView.selectedRange())
        if key == "c" {
            window.sendEvent(try editorKeyEvent("w", .control, "\u{17}", in: window))
            #expect(window.performKeyEquivalent(with: try editorKeyEvent("v", .control, "\u{16}", in: window)))
        } else {
            try command("v", code: 9, in: window)
        }
        #expect(!first.holdsLastKey)
        let peer = try #require(browser.activePane.fileEditor)
        try #require(peer !== original && peer.model.mode == .normal)
        #expect(peer.model.text == "猫猫猫text" && peer.model.cursor == original.model.cursor)
        window.sendEvent(try editorKeyEvent("v", [], "v", isARepeat: true, in: window))
        #expect(peer.model.mode == .normal)
        try command(key, code: key == "c" ? 8 : 31, in: window)
        try #require(browser.panes.count == 1 && browser.activePane.editorDirty)
        #expect(browser.activePane.fileEditor === (key == "c" ? original : peer))
        try sendEditorKeys(":q\r", in: window)
        #expect(browser.activePane.editorDirty)
        try sendEditorKeys("u", in: window)
        #expect(browser.activePane.fileEditor?.model.text == "text")
    }
}

@Test @MainActor func fileEditorSplitSharesUnsavedTextAndProtectsDirtyPane() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys("x", in: window)
        _ = pane.handle(key: KeyStroke("w", modifiers: .control))
        _ = pane.handle(key: KeyStroke("v"))
        let second = browser.activePane
        try #require(second !== pane)
        try await waitFor { !second.isLoading }
        #expect(second.previewEntry?.url == pane.fileEditor?.file.url)
        let left = try #require(pane.fileEditor)
        let right = try #require(second.fileEditor)
        #expect(browser.activePane === second && window.firstResponder === right.textView)
        #expect(left !== right && right.textView.string == "ext" && second.editorDirty)
        try sendEditorKeys("li", in: window)
        #expect(left.model.cursor == 0)
        right.textView.insertText("猫", replacementRange: right.textView.selectedRange())
        #expect(left.textView.string == "e猫xt")
        try sendEditorKeys("\u{1b}:q!\r", in: window)
        #expect(second.fileEditor == nil && left.model.text == "e猫xt" && pane.editorDirty)
        try #require(browser.panes.count == 1 && browser.activePane === pane)
        _ = browser.workspace.openSplitPane(.columns)
        try command("o", code: 31, in: window)
        #expect(browser.panes.count == 2)
        try command("h", code: 4, in: window)
        try command("c", code: 8, in: window)
        #expect(browser.panes.count == 2 && pane.editorDirty)
        try sendEditorKeys(":q!\r", in: window)
        #expect(pane.fileEditor == nil)
    }
}

@Test @MainActor func sharedEditorsKeepTheirCursorsAcrossUndoSaveAndReload() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let url = try #require(first.previewEntry?.url)
        try Data("abc\r\n🐈def\n".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let left = try #require(first.fileEditor)
        try sendEditorKeys("jl", in: window)
        try command("v", code: 9, in: window)
        let second = browser.activePane
        let right = try #require(second.fileEditor)
        #expect(left.model.cursor == 6 && right.model.cursor == 6)
        try sendEditorKeys("gg0", in: window)
        #expect(left.model.cursor == 6 && right.model.cursor == 0)
        try sendEditorKeys("x", in: window)
        #expect(left.textView.string == "bc\n🐈def" && left.model.cursor == 5)
        #expect(left.textView.selectedRange() == left.model.selection)
        try command("h", code: 4, in: window)
        try sendEditorKeys("u", in: window)
        #expect(right.textView.string == "abc\n🐈def" && !first.editorDirty && !second.editorDirty)
        try sendEditorKeys("A!\u{1b}:w\r", in: window)
        #expect(first.savingEditor && second.savingEditor)
        try await waitFor { !first.savingEditor }
        #expect(try Data(contentsOf: url) == Data("abc!\r\n🐈def\n".utf8))
        #expect(!second.editorDirty && !second.savingEditor)
        try command("l", code: 37, in: window)
        #expect(right.model.cursor == 1)
        try sendEditorKeys("0x:w\r", in: window)
        try await waitFor { !second.savingEditor }
        #expect(try Data(contentsOf: url) == Data("bc!\r\n🐈def\n".utf8))
        #expect(!first.editorDirty && left.textView.string == "bc!\n🐈def")
        try Data("短".utf8).write(to: url, options: .atomic)
        first.applicationDidBecomeActive()
        try await waitFor { left.textView.string == "短" }
        #expect(right.textView.string == "短" && left.model.cursor == 0)
        try sendEditorKeys("x", in: window)
        #expect(left.textView.string.isEmpty && first.editorDirty)
        try sendEditorKeys(":q\r", in: window)
        #expect(second.fileEditor == nil && first.editorDirty)
        #expect(browser.panes.count == 1 && browser.activePane === first)
        try sendEditorKeys(":q\r", in: window)
        #expect(first.fileEditor === left && first.editorDirty)
    }
}

@Test(arguments: [false, true]) @MainActor
func sharedEditorsKeepVisibleLinesAndCommitMarkedTextWhenSwitching(inAnotherTab: Bool) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let file = try #require(first.previewEntry?.url)
        try Data((1...200).map { "line \($0)" }.joined(separator: "\n").utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let left = try #require(first.fileEditor)
        if inAnotherTab { try sendEditorKeys(":tabnew\r", in: window) }
        else { try command("v", code: 9, in: window) }
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        if inAnotherTab { try sendEditorKeys("\r", in: window) }
        let right = try #require(second.fileEditor)
        window.contentView?.layoutSubtreeIfNeeded()
        try sendEditorKeys("100Gzz", in: window)
        @MainActor func cursorY() throws -> CGFloat {
            try #require(right.textView.lineFragment(at: right.model.cursor)).minY - right.scrollView.contentView.bounds.minY
        }
        let before = try cursorY()
        if inAnotherTab { try sendEditorKeys("gT", in: window) }
        else { try command("h", code: 4, in: window) }
        try sendEditorKeys("i", in: window)
        left.textView.insertText(String(repeating: "new\n", count: 20), replacementRange: left.textView.selectedRange())
        #expect(right.model.row == 119)
        left.textView.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                    replacementRange: NSRange(location: NSNotFound, length: 0))
        if inAnotherTab { try send("\t", code: 48, modifiers: .control, to: window) }
        else { try command("l", code: 37, in: window) }
        try #require(browser.activePane === second)
        let after = try cursorY()
        #expect(abs(after - before) < 2, "before=\(before) after=\(after)")
        #expect(!left.textView.hasMarkedText() && left.model.mode == .normal)
        #expect(right.textView.string == left.textView.string && right.model.text.contains("かなline 1"))
    }
}

@Test(arguments: [false, true]) @MainActor
func sharedEditorsRestoreHiddenTabAfterSavingAndExternalReload(fromListing: Bool) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let file = try #require(first.previewEntry?.url)
        let suffix = fromListing ? String(repeating: " 折り返す行", count: 28) : ""
        try Data((1...200).map { "line \($0)" + suffix }.joined(separator: "\n").utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let left = try #require(first.fileEditor)
        try sendEditorKeys(":tabnew\r", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        try sendEditorKeys("\rgT100Gzz", in: window)
        let right = try #require(second.fileEditor)
        @MainActor func cursorY() throws -> CGFloat {
            try #require(left.textView.lineFragment(at: left.model.cursor)).minY - left.scrollView.contentView.bounds.minY
        }
        let before = try cursorY()
        try sendEditorKeys("gti", in: window)
        right.textView.insertText(String(repeating: "new\n", count: 20), replacementRange: right.textView.selectedRange())
        try sendEditorKeys("\u{1b}:w\r", in: window)
        try await waitFor { !second.savingEditor && !second.editorDirty }
        try Data((right.model.text + "end").utf8).write(to: file, options: .atomic)
        second.applicationDidBecomeActive()
        try await waitFor { left.model.text.hasSuffix("end") }
        if fromListing {
            try sendEditorKeys(":q\r", in: window)
            #expect(browser.preview.view.window === window)
        }
        try sendEditorKeys("gT", in: window)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(browser.preview.view.window == nil)
        #expect(left.model.row == 119 && browser.activePane === first)
        #expect(abs(try cursorY() - before) < 2)
    }
}

@Test @MainActor func sharedEditorsKeepAliasInListingAndCloseSearchOnReload() async throws {
    try await withBrowser(fixtureExtension: "md") { browser, window in
        let first = browser.activePane
        let file = try #require(first.previewEntry?.url)
        let folder = file.deletingLastPathComponent().appending(component: "links", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let alias = folder.appending(component: "alias.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        try sendEditorKeys(":tabnew\r", in: window)
        let second = browser.activePane
        second.open(path: alias.path)
        try await waitFor { !second.isLoading && second.previewEntry?.path == alias.path }
        try sendEditorKeys("\r", in: window)
        try await waitFor { second.fileEditor != nil }
        #expect(second.tabTitle == "alias.md" && second.previewEntry?.path == alias.path)
        try command("s", code: 1, in: window)
        let split = browser.activePane
        try #require(split !== second && split.fileEditor?.document === first.fileEditor?.document)
        #expect(split.tabTitle == "alias.md" && split.fileEditor?.displayURL == alias)
        try sendEditorKeys(":q\r", in: window)
        try sendEditorKeys("/text", in: window)
        try Data("new".utf8).write(to: file, options: .atomic)
        first.applicationDidBecomeActive()
        try await waitFor { second.fileEditor?.model.text == "new" }
        #expect(window.firstResponder === second.fileEditor?.textView)
        try sendEditorKeys("x:wq\r", in: window)
        try await waitFor { second.fileEditor == nil && !second.isLoading }
        #expect(second.previewEntry?.path == alias.path && first.fileEditor?.model.text == "ew")
        #expect(try String(contentsOf: alias, encoding: .utf8) == "ew")
    }
}

@Test @MainActor func copyingFromAnotherPaneKeepsUnsavedEditsOutOfTheCopy() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("Ax\u{1b}", in: window)
        let cursor = editor.model.cursor
        try #require(pane.editorDirty && editor.model.text == "textx")
        let peer = try #require(browser.workspace.openSplitPane(.columns))
        try #require(peer !== pane)
        try await waitFor { !peer.isLoading && peer.previewEntry?.url == editor.file.url }
        try sendEditorKeys("yy", in: window)
        try await waitFor { !peer.isOperating && !peer.isLoading }
        try sendEditorKeys("p", in: window)
        try await waitFor { peer.table.numberOfRows == 36 && !pane.isLoading }
        let copy = try #require(peer.previewEntry?.url)
        #expect(copy == editor.file.url.deletingLastPathComponent().appending(component: "0_2.txt"))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "text")
        #expect(try String(contentsOf: editor.file.url, encoding: .utf8) == "text")
        #expect(pane.fileEditor === editor && pane.editorDirty)
        #expect(editor.model.text == "textx" && editor.model.cursor == cursor)
    }
}

@Test @MainActor func fileEditorReloadsCleanFileAndRejectsConflictingSave() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let file = editor.file.url
        try Data("外部".utf8).write(to: file, options: .atomic)
        pane.applicationDidBecomeActive()
        try await waitFor { editor.model.text == "外部" }
        try sendEditorKeys("x", in: window)
        try Data("別".utf8).write(to: file, options: .atomic)
        pane.applicationDidBecomeActive()
        try sendEditorKeys(":wq\r", in: window)
        try await waitFor { !pane.savingEditor }
        #expect(pane.editorDirty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "別")
        try sendEditorKeys(":w!\r", in: window)
        try await waitFor { !pane.savingEditor }
        #expect(try String(contentsOf: file, encoding: .utf8) == "部")
    }
}

@Test @MainActor func fileEditorReceivesTypingAndSearchThroughWindowResponders() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("Aq", in: window)
        #expect(editor.model.text == "textq")
        editor.textView.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        try sendEditorKeys("\u{1b}0/", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(field.isFieldEditor)
        field.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        try sendEditorKeys("\r", in: window)
        #expect(window.firstResponder === editor.textView)
        #expect(editor.model.column == 5)
    }
}

@Test @MainActor func fileEditorCancelsPrefixesWithCommandW() async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let layout = try #require(ASCIIKeyboardLayout())
        let code = try #require(layout.keyCode(for: "w"))
        let commandW = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "w",
            charactersIgnoringModifiers: "w", isARepeat: false, keyCode: code))
        _ = pane.handle(key: KeyStroke("w", modifiers: .control))
        try #require(pane.awaitingPrefixKey)
        #expect(window.performKeyEquivalent(with: commandW))
        #expect(!pane.awaitingPrefixKey)
        try sendEditorKeys(":w", in: window)
        #expect(window.performKeyEquivalent(with: commandW))
        #expect(editor.model.pending.isEmpty)
        #expect(pane.fileEditor === editor)
        #expect(browser.panes.count == 1)
    }
}

@Test @MainActor func fileEditorRecallsHistoryWithFunctionFlagArrowEvents() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let url = try #require(pane.previewEntry?.url)
        try Data("histtoken A histtoken".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys("/histtoken\r?histt", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        for (code, chars, value) in [(126, "\u{f700}", "histtoken"), (125, "\u{f701}", "histt")] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code)))
            window.sendEvent(event)
            #expect(field.string == value)
        }
    }
}

@Test @MainActor func fileEditorCyclesSearchCompletionAboveTheField() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        try sendEditorKeys("t", in: window)
        let pane = browser.activePane
        try await waitFor { !pane.isLoading }
        try #require(browser.panes.count == 2)
        let url = try #require(pane.previewEntry?.url)
        try Data("here components composables".utf8).write(to: url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("/comp\t", in: window)
        let input = try #require(window.firstResponder as? NSTextView)
        let list = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first { !$0.isHidden })
        #expect(list.words == ["components", "composables"])
        #expect(list.selectedRow == 0 && input.string == "components")
        #expect(editor.model.column == 5 && editor.model.searchStatus == "[1/1]")
        window.contentView?.layoutSubtreeIfNeeded()
        let field = try #require(input.delegate as? NSTextField)
        #expect(list.convert(list.bounds, to: nil).minY >= field.convert(field.bounds, to: nil).maxY)
        window.sendEvent(try editorKeyEvent("i", .control, "\t", in: window))
        #expect(list.selectedRow == 1 && input.string == "composables" && editor.model.column == 16)
        let backtab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{19}",
            charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48))
        window.sendEvent(backtab)
        #expect(browser.activePane === pane && window.firstResponder === input)
        #expect(list.selectedRow == 0 && input.string == "components")
        try sendEditorKeys("x", in: window)
        #expect(list.isHidden)
        window.sendEvent(try editorKeyEvent("i", .control, "\t", in: window))
        #expect(list.isHidden && input.string == "componentsx")
        try sendEditorKeys("\u{1b}", in: window)
        #expect(editor.model.cursor == 0 && list.superview == nil)
        try sendEditorKeys("/comp\t", in: window)
        let reopened = try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first { !$0.isHidden })
        let delete = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        window.sendEvent(delete)
        #expect(reopened.isHidden && input.string == "component")
        try sendEditorKeys("\u{1b}", in: window)
        try sendEditorKeys("/comp\t\t\r", in: window)
        #expect(window.firstResponder === editor.textView && editor.model.column == 16)
    }
}

@Test(arguments: [NSEvent.ModifierFlags.command, .control]) @MainActor
func fileEditorRedoShortcutsHonorCountsAndCancelTheLayoutPrefix(_ modifiers: NSEvent.ModifierFlags) async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let redo = try editorKeyEvent("r", modifiers, modifiers == .control ? "\u{12}" : "r", in: window)

        try sendEditorKeys("xxx3u", in: window)
        #expect(editor.model.text == "text")
        #expect(window.performKeyEquivalent(with: redo))
        #expect(editor.model.text == "ext")
        try sendEditorKeys("u3", in: window)
        if modifiers == .command {
            #expect(window.performKeyEquivalent(with: redo))
        } else {
            window.sendEvent(redo)
        }
        #expect(editor.model.text == "t")

        try sendEditorKeys("3u", in: window)
        window.sendEvent(try editorKeyEvent("w", .control, "\u{17}", in: window))
        try #require(pane.awaitingPrefixKey)
        #expect(window.performKeyEquivalent(with: redo))
        #expect(!pane.awaitingPrefixKey)
        #expect(editor.model.text == "text")
        window.sendEvent(redo)
        #expect(editor.model.text == "ext")
    }
}

@Test @MainActor func fileEditorCommandRMatchesControlRDuringTextInput() async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let commandR = try editorKeyEvent("r", .command, "r", in: window)
        let controlR = try editorKeyEvent("r", .control, "\u{12}", in: window)

        try sendEditorKeys("xu:2", in: window)
        window.sendEvent(controlR)
        let controlCommand = editor.model.pending
        try sendEditorKeys("\u{1b}:2", in: window)
        #expect(window.performKeyEquivalent(with: commandR))
        #expect(editor.model.pending == controlCommand)
        #expect(editor.model.text == "text")

        try sendEditorKeys("\u{1b}i", in: window)
        window.sendEvent(controlR)
        #expect(editor.model.mode == .insert && editor.model.text == "text")
        #expect(window.performKeyEquivalent(with: commandR))
        #expect(editor.model.mode == .insert && editor.model.text == "text")
        #expect(window.firstResponder === editor.textView)

        try sendEditorKeys("\u{1b}/", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(field.isFieldEditor)
        try sendEditorKeys("ex", in: window)
        window.sendEvent(controlR)
        #expect(field.string == "ex" && window.firstResponder === field)
        #expect(window.performKeyEquivalent(with: commandR))
        #expect(field.string == "ex" && window.firstResponder === field)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.column == 1 && editor.model.text == "text")
    }
}

@Test(arguments: [false, true]) @MainActor
func fileEditorIgnoresShiftArrowsInNormalAndVisualModes(right: Bool) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let model = try #require(pane.fileEditor?.model)
        @MainActor func shiftArrow() throws {
            try send(right ? "\u{f703}" : "\u{f702}", code: right ? 124 : 123,
                     modifiers: [.shift, .function, .numericPad], to: window)
        }
        try sendEditorKeys("l", in: window)
        try #require(model.cursor == 1)
        try shiftArrow()
        #expect(model.mode == .normal && model.cursor == 1)
        try sendEditorKeys("v", in: window)
        let selection = model.selection
        try shiftArrow()
        #expect(model.mode == .visual && model.selection == selection && model.cursor == 1)
        try sendEditorKeys("\u{1b}d", in: window)
        try #require(model.pending == "d")
        try shiftArrow()
        #expect(model.text == "text" && !model.dirty)
    }
}

@Test @MainActor func fileEditorRoutesSpecialKeysInNormalAndInsertModes() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("abc\n  日本".utf8).write(to: file)
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        @MainActor func send(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        try send(124, "\u{f703}", .function)
        #expect(editor.model.cursor == 1)
        try send(125, "\u{f701}", .function)
        #expect(editor.model.cursor == 5)
        try send(126, "\u{f700}", .function)
        try send(123, "\u{f702}", .function)
        #expect(editor.model.cursor == 0)
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.cursor == 6)
        try send(51, "\u{7f}")
        #expect(editor.model.cursor == 5)
        try sendEditorKeys("i", in: window)
        try send(124, "\u{f703}", .function)
        #expect(editor.textView.selectedRange().location == 6)
        let layout = try #require(ASCIIKeyboardLayout())
        let bracket = try #require(layout.keyCode(for: "["))
        try send(bracket, "[", .control)
        #expect(editor.model.mode == .normal)
        try sendEditorKeys("/", in: window)
        try send(bracket, "[", .control)
        #expect(editor.model.searchInput == nil)
        #expect(window.firstResponder === editor.textView)
        #expect(editor.model.text == "abc\n  日本")
        try sendEditorKeys(":2", in: window)
        try send(123, "\u{f702}", .function)
        try send(125, "\u{f701}", .function)
        #expect(editor.model.pending == ":2")
        try sendEditorKeys("\r", in: window)
        #expect(editor.model.row == 1)
    }
}

@Test @MainActor func fileEditorTogglesCommentsAndSavesMixedLineEndings() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(fixtureExtension: "swift", pasteboard: board) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("  一\r\n    二\n\r\n三\r\n".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let changeCount = board.changeCount
        try sendEditorKeys("gcc", in: window)
        #expect(editor.textView.string == "  // 一\n    二\n\n三")
        try sendEditorKeys("gccjVkgc", in: window)
        #expect(editor.textView.string == "  // 一\n  //   二\n\n三")
        #expect(editor.textView.selectedRange() == NSRange(location: 2, length: 0))
        try sendEditorKeys("gcap", in: window)
        #expect(!pane.editorDirty && board.changeCount == changeCount)
        try sendEditorKeys("gcap:wq\r", in: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(try String(contentsOf: file, encoding: .utf8) == "  // 一\r\n  //   二\n\r\n三\r\n")
    }
}

@Test @MainActor func fileEditorShiftsIndentAndSavesMixedLineEndings() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await withBrowser(preview: PreviewController { nil }, pasteboard: board) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("一\r\n二\n三\r\n".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let changeCount = board.changeCount
        try sendEditorKeys(">>", in: window)
        #expect(editor.textView.string == "    一\n二\n三")
        #expect(editor.textView.selectedRange().location == 4)
        try sendEditorKeys("<<>j", in: window)
        #expect(editor.textView.string == "    一\n    二\n三")
        try sendEditorKeys("j<k", in: window)
        #expect(!editor.model.dirty)
        #expect(board.changeCount == changeCount)
        try sendEditorKeys("u:wq\r", in: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(try String(contentsOf: file, encoding: .utf8) == "    一\r\n    二\n三\r\n")
    }
}

@Test @MainActor func fileEditorInsertsFourSpacesForTabAndPreservesLiteralTabs() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("ab\tc".utf8).write(to: file)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)

        try sendEditorKeys("a\t", in: window)
        #expect(editor.model.text == "a    b\tc")
        #expect(editor.textView.selectedRange() == NSRange(location: 5, length: 0))
        try sendEditorKeys("\u{1b}u", in: window)
        #expect(editor.model.text == "ab\tc")

        try sendEditorKeys("0i\t", in: window)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("\t", forType: .string)
        #expect(editor.textView.readSelection(from: board, type: .string))
        try sendEditorKeys("\u{1b}:wq\r", in: window)
        try await waitFor { pane.fileEditor == nil }
        #expect(try String(contentsOf: file, encoding: .utf8) == "    \tab\tc")
    }
}

@Test @MainActor func fileEditorRendersTabsAtTheSameColumnsAsVerticalMotions() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try Data("12345678X\n\tX".utf8).write(to: file)
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        let view = editor.textView
        let layout = try #require(view.layoutManager)
        layout.ensureLayout(for: try #require(view.textContainer))
        let first = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: 8)).x
        let second = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: 11)).x
        #expect(abs(first - second) < 1)
        try sendEditorKeys("8lj", in: window)
        #expect(editor.model.cursor == 11)
    }
}

@Test @MainActor func fileEditorQuitDialogSavesDiscardsOrCancels() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("x", in: window)
        let delegate = AppDelegate(browser: browser)
        var button = NSApplication.ModalResponse.alertThirdButtonReturn
        var prompts = 0
        delegate.runQuitAlert = { alert in
            prompts += 1
            #expect(alert.buttons.map(\.title) == ["保存", "破棄", "キャンセル"])
            #expect(alert.informativeText == editor.file.url.path)
            return button
        }
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel)
        #expect(editor.model.dirty)
        button = .alertSecondButtonReturn
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
        #expect(try Data(contentsOf: editor.file.url) == Data("text".utf8))
        button = .alertFirstButtonReturn
        var reply: Bool?
        #expect(delegate.terminationReply { reply = $0 } == .terminateLater)
        try await waitFor { reply != nil }
        #expect(reply == true)
        #expect(!editor.model.dirty)
        #expect(try Data(contentsOf: editor.file.url) == Data("ext".utf8))
        try sendEditorKeys("x", in: window)
        try Data("外部変更".utf8).write(to: editor.file.url)
        reply = nil
        #expect(delegate.terminationReply { reply = $0 } == .terminateLater)
        try await waitFor { reply != nil }
        #expect(reply == false)
        #expect(editor.model.dirty)
        #expect(prompts == 4)
    }
}

@Test @MainActor func fileEditorZZWritesAndZQDiscardsChanges() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys("xZZ", in: window)
        try await waitFor { pane.fileEditor == nil && !pane.isLoading }
        #expect(try String(contentsOf: file, encoding: .utf8) == "ext")

        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys("xZQ", in: window)
        #expect(pane.fileEditor == nil)
        #expect(window.firstResponder === pane.table)
        #expect(try String(contentsOf: file, encoding: .utf8) == "ext")
    }
}

@Test @MainActor func fileEditorJumpShortcutsReachTheEditorAndDistinguishControlIFromTab() async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let file = try #require(browser.activePane.previewEntry?.url)
        try Data("first\nsecond\nthird\nfourth\nfifth".utf8).write(to: file)
        _ = browser.activePane.handle(key: KeyStroke("w", modifiers: .control))
        try sendEditorKeys("v", in: window)
        let pane = browser.activePane
        try #require(browser.panes.count == 2)
        try await waitFor { !pane.isLoading && pane.previewEntry?.url == file }
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("3G5G", in: window)

        let commandO = try editorKeyEvent("o", .command, "o", in: window)
        #expect(window.performKeyEquivalent(with: commandO))
        #expect(editor.model.row == 2)
        window.sendEvent(try editorKeyEvent("\t", [], "\t", in: window))
        #expect(editor.model.row == 2)
        window.sendEvent(try editorKeyEvent("i", .control, "\t", in: window))
        #expect(editor.model.row == 4)

        window.sendEvent(try editorKeyEvent("w", .control, "\u{17}", in: window))
        window.sendEvent(try editorKeyEvent("o", .control, "\u{0f}", in: window))
        #expect(editor.model.row == 4 && !pane.awaitingPrefixKey)
        #expect(browser.panes.count == 1)
        #expect(browser.activePane === pane && pane.fileEditor === editor)
        window.sendEvent(try editorKeyEvent("o", .control, "\u{0f}", in: window))
        #expect(editor.model.row == 2)
        let commandI = try editorKeyEvent("i", .command, "i", in: window)
        #expect(window.performKeyEquivalent(with: commandI))
        #expect(editor.model.row == 4)

        let arrows: NSEvent.ModifierFlags = [.command, .function, .numericPad]
        try send("\u{f702}", code: 123, modifiers: arrows, to: window)
        #expect(editor.model.row == 2)
        try send("\u{f703}", code: 124, modifiers: arrows, to: window)
        #expect(editor.model.row == 4)
        let back = try editorKeyEvent("[", .command, "[", in: window)
        let forward = try editorKeyEvent("]", .command, "]", in: window)
        #expect(window.performKeyEquivalent(with: back))
        #expect(editor.model.row == 2)
        #expect(window.performKeyEquivalent(with: forward))
        #expect(editor.model.row == 4)
        try sendEditorKeys("i", in: window)
        #expect(!window.performKeyEquivalent(with: back))
        #expect(editor.model.row == 4)
    }
}

@Test @MainActor func fileEditorZZKeepsTheEditorOpenWhenTheFileChangedExternally() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        try Data("外部で書き換えた本文".utf8).write(to: file, options: .atomic)
        try sendEditorKeys("xZZ", in: window)
        try await waitFor { !pane.savingEditor }
        #expect(pane.editorDirty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "外部で書き換えた本文")
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.last)
        #expect(status.stringValue.contains("外部"))
        try sendEditorKeys("uZZ", in: window)
        #expect(pane.fileEditor == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "外部で書き換えた本文")
    }
}

@Test @MainActor func fileEditorRepeatsOnlyTheCommittedIMEText() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let file = try #require(pane.previewEntry?.url)
        let body = String(repeating: String(repeating: "a", count: 127) + "\n", count: 8188)
        try Data(body.utf8).write(to: file)
        try sendEditorKeys("l", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("64i", in: window)
        let selection = NSRange(location: NSNotFound, length: 0)
        for marked in ["に", "にほん"] {
            editor.textView.setMarkedText(marked, selectedRange: NSRange(location: marked.utf16.count, length: 0),
                                          replacementRange: selection)
        }
        editor.textView.insertText("日本", replacementRange: selection)
        try sendEditorKeys("\u{1b}", in: window)
        #expect(editor.model.text.prefix(128) == String(repeating: "日本", count: 64))
        #expect(editor.model.text.dropFirst(128) == body.dropLast())
        #expect(editor.textView.string == editor.model.text)
    }
}

@Test @MainActor func editURLOpensTheFileInTheEditorAndFileURLOnlyMovesTheCursor() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        var opened: [URL] = []
        pane.openExternally = { opened.append($0) }
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let folder = root.appending(component: "fixture", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let text = folder.appending(component: "a b.txt")
        let binary = folder.appending(component: "b.bin")
        let other = folder.appending(component: "c.txt")
        try Data("text".utf8).write(to: text)
        try Data([0xff, 0]).write(to: binary)
        try Data("other".utf8).write(to: other)
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        let delegate = AppDelegate(browser: browser)
        func editURL(_ url: URL) throws -> URL {
            var components = URLComponents()
            components.scheme = "tsuzura"
            components.host = "edit"
            components.queryItems = [URLQueryItem(name: "path", value: url.path)]
            return try #require(components.url)
        }

        // ファイルのURLは今までどおり、カーソルを合わせるだけで編集画面は開かない。
        delegate.application(NSApp, open: [other])
        try await waitFor { pane.directoryPath == folder.path && pane.previewEntry?.path == other.path && !pane.isLoading }
        try await Task.sleep(for: .milliseconds(100))
        #expect(pane.fileEditor == nil)

        delegate.application(NSApp, open: [try editURL(text)])
        try await waitFor { pane.fileEditor?.file.url.path == text.path }
        let editor = try #require(pane.fileEditor)
        #expect(window.firstResponder === editor.textView)

        // 同じファイルをもう一度渡しても、未保存の編集画面をそのまま使う。
        try sendEditorKeys("ix\u{1b}", in: window)
        #expect(pane.editorDirty)
        delegate.application(NSApp, open: [try editURL(text)])
        await (try #require(pane.externalOpenTask)).value
        #expect(pane.fileEditor === editor)
        #expect(pane.externalOpenTask == nil)

        // 未保存の別のファイルがあれば移らない。
        delegate.application(NSApp, open: [try editURL(other)])
        try await waitFor { status.stringValue.contains("編集中のファイルを先に保存してください") }
        #expect(pane.fileEditor === editor)
        try sendEditorKeys("u", in: window)
        #expect(!pane.editorDirty)

        // 編集できないファイルは既定のアプリで開かず、カーソルを合わせたままにする。
        delegate.application(NSApp, open: [try editURL(binary)])
        try await waitFor { pane.fileEditor == nil && pane.previewEntry?.path == binary.path && !pane.isLoading }
        try await Task.sleep(for: .milliseconds(100))
        #expect(pane.fileEditor == nil)
        #expect(opened.isEmpty)
    }
}

@Test @MainActor func movingToAnotherPaneCancelsTheExternalRequestStillPending() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, _ in
        let root = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        let first = root.appending(component: "first", directoryHint: .isDirectory)
        let second = root.appending(component: "second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        let delegate = AppDelegate(browser: browser)
        browser.activePane.layoutCommand?(.split(.columns))
        try #require(browser.panes.count == 2)
        let right = browser.activePane
        right.layoutCommand?(.move(.left))
        let left = browser.activePane
        try #require(right !== left)
        // パスを確かめ終える前に右のペインへ移り、次の依頼を受ける。
        delegate.application(NSApp, open: [first])
        left.layoutCommand?(.move(.right))
        try #require(browser.activePane === right)
        #expect(left.externalOpenTask == nil)
        delegate.application(NSApp, open: [second])
        try await waitFor { right.directoryPath == second.path && !right.isLoading }
        try await Task.sleep(for: .milliseconds(100))
        #expect(left.directoryPath == root.path)
        #expect(left.externalOpenTask == nil)
    }
}
