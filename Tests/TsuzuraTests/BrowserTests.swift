import AppKit
import Quartz
import Testing
@testable import Tsuzura
import TsuzuraCore

private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var flags: [String: Bool] = [:]
    override func bool(forKey key: String) -> Bool { flags[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { flags[key] = value }
}

@MainActor
private func withBrowser(preview: PreviewController = PreviewController(),
                         _ test: @MainActor (BrowserWindowController, NSWindow) async throws -> Void) async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    for number in 0..<35 { try Data("text".utf8).write(to: root.appending(component: "\(number).txt")) }
    let fs = LocalFileSystem(trashDirectory: { _ in throw CocoaError(.featureUnsupported) },
                             recycle: { _ in throw CocoaError(.featureUnsupported) })
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let pane = PaneController(state: PaneState(directory: root, fileSystem: fs), pasteboard: board)
    let browser = BrowserWindowController(pane: pane, defaults: MemoryDefaults(), preview: preview)
    let window = try #require(browser.window)
    try await waitFor { pane.table.numberOfRows == 35 }
    try await test(browser, window)
    #expect(!window.isVisible)
}

@MainActor
private func waitFor(_ ready: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while !ready(), clock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
    try #require(ready())
}

@Test @MainActor func columnsFitClipAfterWindowDividerAndPreviewChanges() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let table = pane.table
        let scroll = try #require(table.enclosingScrollView)
        let split = try #require(window.contentView as? NSSplitView)
        @MainActor func checkColumns() {
            split.layoutSubtreeIfNeeded()
            let width = scroll.contentView.bounds.width
            #expect(table.tableColumns.reduce(0) { $0 + $1.width } <= width)
            #expect(abs(table.rect(ofColumn: 3).maxX - width) <= 1)
            #expect(table.tableColumns.allSatisfy { $0.width > 0 })
            #expect(!scroll.hasHorizontalScroller)
        }
        checkColumns()
        window.setContentSize(NSSize(width: 900, height: 380))
        checkColumns()
        split.setPosition(250, ofDividerAt: 0)
        checkColumns()
        for _ in 0..<2 {
            _ = pane.handle(key: KeyStroke("p", modifiers: .shift))
            checkColumns()
        }
        scroll.scrollerStyle = .legacy
        checkColumns()
    }
}

private final class RecordingPreviewView: QLPreviewView {
    private(set) var refreshCount = 0

    override func refreshPreviewItem() {
        refreshCount += 1
        super.refreshPreviewItem()
    }
}

@Test @MainActor func reloadRefreshesChangedPreviewAndClickAllowsNavigation() async throws {
    let controller = PreviewController { RecordingPreviewView(frame: .zero, style: .compact) }
    try await withBrowser(preview: controller) { browser, window in
        let pane = browser.activePane
        let preview = browser.preview.view
        @MainActor func quickLook() -> RecordingPreviewView? { preview.subviews.compactMap { $0 as? RecordingPreviewView }.first }
        try await waitFor { quickLook()?.previewItem != nil }
        let quick = try #require(quickLook())
        let original = try #require(quick.previewItem)
        let count = quick.refreshCount
        let newFile = URL(filePath: pane.directoryPath).appending(component: "new.txt")
        try Data().write(to: newFile)
        pane.reload()
        #expect(quick.previewItem === original)
        try await waitFor { pane.table.numberOfRows == 36 }
        try await Task.sleep(for: .milliseconds(180))
        #expect(quick.previewItem === original)
        #expect(quick.refreshCount == count)

        let file = try #require(original.previewItemURL as URL?)
        let stamp = Date(timeIntervalSince1970: 60)
        let manager = FileManager.default
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        pane.reload()
        try await waitFor { quick.refreshCount == count + 1 }
        #expect(quick.previewItem === original)

        let writer = try FileHandle(forWritingTo: file)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data("追加".utf8))
        try writer.close()
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        pane.reload()
        try await waitFor { quick.refreshCount == count + 2 }
        #expect(quick.previewItem === original)
        window.contentView?.layoutSubtreeIfNeeded()
        let point = NSPoint(x: quick.bounds.midX, y: quick.bounds.midY)
        let target = try #require(preview.hitTest(quick.convert(point, to: preview.superview)))
        #expect(target.isDescendant(of: quick))
        #expect(!window.makeFirstResponder(target))
        let location = quick.convert(point, to: nil)
        @MainActor func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
        target.mouseDown(with: try mouse(.leftMouseDown))
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "j",
                                                 charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38))
        window.sendEvent(down)
        #expect(pane.table.selectedRow == 1)
    }
}

@Test @MainActor func hiddenStatusSurvivesNextKeyUntilFilesAreShown() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        try Data().write(to: URL(filePath: pane.directoryPath).appending(component: ".hidden"))
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        _ = pane.handle(key: KeyStroke("."))
        try await waitFor { pane.table.numberOfRows == 35 }
        _ = pane.handle(key: KeyStroke("v"))
        #expect(status.stringValue.contains("隠しファイルを非表示") && status.stringValue.contains("選択モード"))
        _ = pane.handle(key: KeyStroke("."))
        try await waitFor { pane.table.numberOfRows == 36 }
        #expect(!status.stringValue.contains("隠しファイル"))
    }
}

@Test @MainActor func commandOReachesPaneAndReturnsToPreviousFolder() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { pane.table.numberOfRows == 36 }
        _ = pane.handle(key: KeyStroke("g"))
        _ = pane.handle(key: KeyStroke("g"))
        try #require(pane.previewEntry?.path == child.path)
        _ = pane.handle(key: KeyStroke("l"))
        try await waitFor { pane.directoryPath == child.path && pane.table.numberOfRows == 0 }
        let back = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "o", charactersIgnoringModifiers: "o", isARepeat: false,
                                                keyCode: 31))
        #expect(KeyStroke(event: back) == KeyStroke("o", modifiers: .command))
        window.sendEvent(back)
        try await waitFor { pane.directoryPath == root.path && pane.table.numberOfRows == 36 }
        #expect(pane.previewEntry?.path == child.path)

        let footer = try #require(pane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        window.sendEvent(back)
        #expect(pane.directoryPath == root.path)
        #expect(status.stringValue == "戻る先のフォルダがありません")
    }
}

@Test @MainActor func searchEmphasizesCursorAndDarkRangeTextIsLegible() async throws {
    try await withBrowser { browser, window in
        let pane = browser.activePane
        window.appearance = NSAppearance(named: .darkAqua)
        _ = pane.handle(key: KeyStroke("v"))
        _ = pane.handle(key: KeyStroke("j"))
        let row = try #require(pane.table.rowView(atRow: 0, makeIfNecessary: true))
        let label = try #require(pane.table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTextField)
        let textColor = try #require(label.textColor)
        #expect(!row.isSelected)
        var colors: [NSColor] = []
        row.effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = [pane.table.backgroundColor, row.backgroundColor, textColor].compactMap { $0.usingColorSpace(.sRGB) }
        }
        try #require(colors.count == 3)
        func rgb(_ color: NSColor) -> [CGFloat] { [color.redComponent, color.greenComponent, color.blueComponent] }
        func over(_ color: NSColor, _ background: [CGFloat]) -> [CGFloat] {
            zip(rgb(color), background).map { $0 * color.alphaComponent + $1 * (1 - color.alphaComponent) }
        }
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let background = over(colors[1], rgb(colors[0]))
        let contrast = (luminance(over(colors[2], background)) + 0.05) / (luminance(background) + 0.05)
        print("ダークの範囲選択行の文字コントラスト", String(format: "%.2f:1", contrast))
        #expect(contrast >= 4.5)
        _ = pane.handle(key: KeyStroke("/"))
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        #expect(field.accessibilityLabel() == "名前を検索")
        let cursor = try #require(pane.table.rowView(atRow: pane.table.selectedRow, makeIfNecessary: true))
        #expect(cursor.isEmphasized)
        editor.insertText("20.txt", replacementRange: editor.selectedRange())
        let match = try #require(pane.table.rowView(atRow: pane.table.selectedRow, makeIfNecessary: true))
        #expect(match.isEmphasized)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === pane.table)
    }
}
