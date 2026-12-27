import AppKit
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test @MainActor func rowJumpConsumesHeldKeysAcrossBothWindowEventPaths() async throws {
    try await withBrowser(preview: PreviewController { nil }, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        @MainActor func event(_ type: NSEvent.EventType, _ key: String, _ code: UInt16, repeat repeats: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: repeats, keyCode: code))
        }
        for (key, code): (String, UInt16) in [("\r", 36), ("e", 14), ("i", 34), ("\u{1b}", 53)] {
            try send("s", code: 1, to: window)
            if key != "i" {
                try send(".", code: 47, to: window)
                try send(".", code: 47, isARepeat: true, to: window)
                try #require(try status(pane) == "s.")
            }
            if key == "\r" || key == "i" {
                try #require(window.performKeyEquivalent(with: event(.keyDown, key, code)))
            } else {
                try send(key, code: code, to: window)
            }
            if key == "i" {
                try #require(try status(pane) == "si　一致なし")
                try send("\u{1b}", code: 53, to: window)
            }
            try #require(try status(pane).isEmpty)
            if key == "e" { #expect(pane.table.selectedRow > 0) }
            if key == "\u{1b}" { try send("v", code: 9, to: window) }
            let repeatEvent = try event(.keyDown, key, code, repeat: true)
            #expect(window.performKeyEquivalent(with: repeatEvent))
            window.sendEvent(repeatEvent)
            #expect(pane.fileRead == nil && pane.inputMode == .navigation && window.firstResponder === pane.table)
            if key == "\u{1b}" { #expect(try status(pane).contains("選択モード")) }
            window.sendEvent(try event(.keyUp, key, code))
            #expect(!window.performKeyEquivalent(with: repeatEvent))
        }
        try send("\u{1b}", code: 53, to: window)
        try send("\r", code: 36, to: window)
        try await waitFor { pane.fileEditor != nil }
        #expect(window.firstResponder === pane.fileEditor?.textView)
    }
}

@Test(arguments: [false, true]) @MainActor
func rowJumpRespectsTheDestinationSelectionAnchorAndRecordsFocusHistory(retainsSelection: Bool) async throws {
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt") { browser, window in
        let left = browser.activePane
        try send("v", code: 9, to: window)
        if retainsSelection { try send("v", code: 9, to: window) }
        try send("s", code: 1, to: window)
        #expect(try status(left) == "選択モード　1件")
        try command("v", code: 9, in: window)
        try command("s", code: 1, in: window)
        let lowerRight = browser.activePane
        try await waitFor { browser.panes.allSatisfy { !$0.isLoading } }
        window.contentView?.layoutSubtreeIfNeeded()
        try send("s", code: 1, to: window)
        try send("1", code: 18, to: window)
        let target = try #require(left.table.view(atColumn: left.table.indexOfColumn("name"), row: 10, makeIfNecessary: true) as? FileNameField)
        let label = String(try #require(target.jumpMatch?.label))
        try send(label, code: #require(ASCIIKeyboardLayout()?.keyCode(for: label)), to: window)
        try #require(browser.activePane === left && left.previewEntry?.name == "10.txt")
        #expect(try status(left) == (retainsSelection ? "選択モード　1件" : "選択モード　11件"))
        left.table.selectRowIndexes(IndexSet(integer: 11), byExtendingSelection: false)
        #expect(left.previewEntry?.name == "11.txt")
        #expect(try status(left) == (retainsSelection ? "選択モード　1件" : "選択モード　12件"))
        try command("l", code: 37, in: window)
        #expect(browser.activePane === lowerRight && window.firstResponder === lowerRight.table)
    }
}

@Test @MainActor func rowJumpCancelsOnScrollClickAndWindowResize() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let pane = browser.activePane
        let clip = try #require(pane.table.enclosingScrollView?.contentView)
        @MainActor func begin() throws {
            try send("s", code: 1, to: window)
            try send("1", code: 18, to: window)
            try #require(try status(pane) == "s1")
        }
        try begin()
        clip.scroll(to: NSPoint(x: 0, y: pane.table.rowHeight))
        #expect(try status(pane).isEmpty)
        try begin()
        let content = try #require(window.contentView)
        let title = try #require(content.subviews.compactMap { $0 as? WindowTitleBar }.first)
        let point = title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(click)
        #expect(try status(pane).isEmpty)
        try begin()
        window.setFrame(window.frame.insetBy(dx: 30, dy: 20), display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try status(pane).isEmpty)
        #expect(pane.table.selectedRow == 0 && window.firstResponder === pane.table)
    }
}

@Test @MainActor func rowJumpMovesToALabeledRowInAnotherPaneAndIgnoresOffscreenRows() async throws {
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt") { browser, window in
        let left = browser.activePane
        try command("v", code: 9, in: window)
        let right = browser.activePane
        try await waitFor { !right.isLoading }
        window.contentView?.layoutSubtreeIfNeeded()
        let visible = left.table.rows(in: left.table.visibleRect)
        try #require(NSMaxRange(visible) < 34)
        try send("s", code: 1, to: window)
        try send("3", code: 20, to: window)
        try send("4", code: 21, to: window)
        #expect(try status(right) == "s34　一致なし")
        try send("\r", code: 36, to: window)
        #expect(try status(right) == "s34　一致なし")
        try send("q", code: 12, to: window)
        #expect(try status(right) == "s34q　一致なし")
        #expect(browser.activePane === right && right.table.selectedRow == 0)
        try send("\u{7f}", code: 51, to: window)
        try send("\u{7f}", code: 51, to: window)
        #expect(try status(right) == "s3")
        try send("\u{1b}", code: 53, to: window)

        try send("s", code: 1, to: window)
        try send("1", code: 18, to: window)
        try #require(try status(right) == "s1")
        let field = try #require(left.table.view(atColumn: left.table.indexOfColumn("name"), row: 1, makeIfNecessary: true) as? FileNameField)
        let label = try #require(field.jumpMatch?.label)
        let code = try #require(ASCIIKeyboardLayout()?.keyCode(for: String(label)))
        try send(String(label), code: code, to: window)
        #expect(browser.activePane === left && window.firstResponder === left.table)
        #expect(left.previewEntry?.name == "1.txt" && left.fileEditor == nil)
        #expect(right.table.selectedRow == 0 && field.jumpMatch == nil)
    }
}

@Test @MainActor func rowJumpRespectsTextSelectionEditorAndLayoutKeys() async throws {
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        for (key, code): (String, UInt16) in [("i", 34), ("/", 44), ("r", 15), ("c", 8)] {
            try send(key, code: code, to: window)
            let field = try #require(window.firstResponder as? NSTextView)
            try send("s", code: 1, to: window)
            #expect(field.string.contains("s") && window.firstResponder === field)
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { !pane.isLoading }
        }
        try send("v", code: 9, to: window)
        try send("s", code: 1, to: window)
        #expect(try status(pane).contains("選択モード"))
        try send("\u{1b}", code: 53, to: window)
        try send("l", code: 37, to: window)
        try await waitFor { pane.fileEditor != nil }
        try send("s", code: 1, to: window)
        #expect(try status(pane).contains("NORMAL"))
        #expect(window.firstResponder === pane.fileEditor?.textView)
        try command("s", code: 1, in: window)
        let split = browser.activePane
        try #require(split !== pane && split.view.frame.minY > pane.view.frame.minY)
        try sendEditorKeys(" o", in: window)
        try await waitFor { !split.isLoading }
        try send("s", code: 1, to: window)
        try send("3", code: 20, to: window)
        // 高さを半分にした一覧で「3」は1件。エディター側の一覧は候補に含まれない。
        #expect(try status(split) == "s3")
        #expect(split.previewEntry?.name == "0.txt")
        let target = try #require(split.table.view(atColumn: split.table.indexOfColumn("name"), row: 3, makeIfNecessary: true) as? FileNameField)
        #expect(target.jumpMatch?.isEnterTarget == true)
        let label = String(try #require(target.jumpMatch?.label))
        try send(label, code: #require(ASCIIKeyboardLayout()?.keyCode(for: label)), to: window)
        #expect(try status(split).isEmpty)
        #expect(split.previewEntry?.name == "3.txt")
        #expect(pane.fileEditor != nil && window.firstResponder === split.table)
    }
}

@Test @MainActor func rowJumpIncludesPartiallyVisibleRowsAndKeepsTheTargetThroughReload() async throws {
    try await withBrowser(preview: PreviewController { nil }, fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let table = pane.table
        let clip = try #require(table.enclosingScrollView?.contentView)
        window.contentView?.layoutSubtreeIfNeeded()
        let row = table.rect(ofRow: 8)
        clip.scroll(to: NSPoint(x: 0, y: row.midY))
        try #require(table.visibleRect.intersects(row) && !table.visibleRect.contains(row))
        pane.reload()
        try #require(pane.isLoading)
        try send("s", code: 1, to: window)
        try send("8", code: 28, to: window)
        #expect(try status(pane) == "s8" && table.selectedRow != 8)
        try send("\r", code: 36, to: window)
        #expect(table.selectedRow == 8)
        try await waitFor { !pane.isLoading }
        #expect(table.selectedRow == 8 && pane.previewEntry?.name == "8.txt")
        try send("s", code: 1, to: window)
        try send("1", code: 18, to: window)
        pane.reload()
        try await waitFor { !pane.isLoading }
        #expect(try status(pane) == "s1")
        try send("\u{1b}", code: 53, to: window)
        #expect(table.selectedRow == 8)
    }
}

@Test @MainActor func rowJumpCancelsOnListChangeAndDeactivation() async throws {
    try await withBrowser(preview: PreviewController { nil }) { browser, window in
        let left = browser.activePane
        try command("v", code: 9, in: window)
        let right = browser.activePane
        try await waitFor { !right.isLoading }
        let entry = try #require(left.previewEntry)
        try Data().write(to: entry.url.deletingLastPathComponent().appending(component: "新しい行"))
        left.reload()
        try send("s", code: 1, to: window)
        try send("1", code: 18, to: window)
        #expect(try status(right) == "s1")
        try await waitFor { !left.isLoading }
        #expect(try status(right).isEmpty)
        try send("s", code: 1, to: window)
        try send("1", code: 18, to: window)
        AppDelegate(browser: browser).applicationDidResignActive(.init(name: NSApplication.didResignActiveNotification))
        #expect(try status(right).isEmpty)
        #expect(right.table.selectedRow == 0 && browser.activePane === right)
    }
}

@MainActor
func captureWindow(_ frame: NSView) throws -> NSBitmapImageRep {
    frame.layoutSubtreeIfNeeded()
    let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: bitmap)
    return try #require(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
}

@MainActor
func pixels(in rect: NSRect, frame: NSView, bitmap: NSBitmapImageRep) -> [NSColor] {
    let scale = CGFloat(bitmap.pixelsWide) / frame.bounds.width
    let top = frame.isFlipped ? rect.minY : frame.bounds.maxY - rect.maxY
    var colors: [NSColor] = []
    for y in Int(ceil(top * scale))..<Int(floor((top + rect.height) * scale)) {
        for x in Int(ceil(rect.minX * scale))..<Int(floor(rect.maxX * scale)) {
            // colorAt はビットマップの sRGB 成分を Generic RGB として返す。
            if let color = bitmap.colorAt(x: x, y: y) { colors.append(color) }
        }
    }
    return colors
}

@Test(arguments: [false, true], [false, true]) @MainActor
func rowJumpDrawsLabelsAndDimsNonmatchesAcrossTheWholeWindow(dark: Bool, onCursor: Bool) async throws {
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(preview: PreviewController { nil }, defaults: defaults,
                          startupVisibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)) { browser, window in
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let left = browser.activePane
        let root = URL(filePath: left.directoryPath, directoryHint: .isDirectory)
        let longName = "PaneWorkspaceWithMultipleVisibleFileListsAndAnExceptionallyLongName.swift"
        let sources = ["AppDelegate", "FileListView", "PaneActions", "PaneClipboard", "PaneController",
                       "PaneCursor", "PaneDivider", "PaneHistory", "PaneKeys", "PaneLayout", "PaneOperations",
                       "PaneSearch", "PaneSelection", "PaneState", "PaneWorkspace", "PreviewController"]
        let folders = [("Sources", sources.map { $0 + ".swift" } + [longName]),
                       ("Tests", ["FileListTests.swift", "PaneControllerTests.swift", "PaneKeysTests.swift",
                                  "PaneLayoutTests.swift", "PaneStateTests.swift", "PreviewTests.swift"])]
        for (folder, names) in folders {
            let url = root.appending(component: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            for name in names { try Data(name.utf8).write(to: url.appending(component: name)) }
        }
        left.open(path: root.appending(component: "Sources").path)
        try await waitFor { left.directoryTitle == "Sources" && !left.isLoading }
        try command("v", code: 9, in: window)
        let right = browser.activePane
        right.open(path: root.appending(component: "Tests").path)
        try await waitFor { right.directoryTitle == "Tests" && !right.isLoading }
        let enterRow = 1
        if onCursor { try send("j", code: 38, to: window) }
        try #require((right.table.selectedRow == enterRow) == onCursor)
        let frame = try #require(window.contentView?.superview)
        for narrow in [false, true] {
            if narrow { window.setFrame(NSRect(x: 0, y: 0, width: 700, height: 700), display: false) }
            try send("s", code: 1, to: window)
            let before = try captureWindow(frame)
            let longRow = try #require((0..<left.table.numberOfRows).first {
                (left.table.view(atColumn: left.table.indexOfColumn("name"), row: $0, makeIfNecessary: true) as? NSTextField)?.stringValue == longName
            })
            let longRect = left.table.convert(left.table.frameOfCell(atColumn: left.table.indexOfColumn("name"), row: longRow), to: frame)
            let dimRect = left.table.convert(left.table.frameOfCell(atColumn: left.table.indexOfColumn("name"), row: 0), to: frame)
            let enterRect = right.table.convert(right.table.frameOfCell(atColumn: right.table.indexOfColumn("name"), row: enterRow), to: frame)
            try send("p", code: 35, to: window)
            try send("a", code: 0, to: window)
            try #require(try status(right) == "spa")
            // 繰り返し描画には色の比較に使うsRGB変換済みの画像を流用しない。
            if ProcessInfo.processInfo.environment["TSUZURA_ROW_JUMP_STRESS"] == "1" {
                let repeated = try captureWindow(frame)
                let elapsed = ContinuousClock().measure {
                    for _ in 0..<1500 {
                        autoreleasepool {
                            frame.cacheDisplay(in: frame.bounds, to: repeated)
                        }
                    }
                }
                print("1500 redraws", elapsed)
            }
            let after = try captureWindow(frame)
            func isEnterFill(_ color: NSColor) -> Bool {
                if dark { return color.greenComponent > 0.9 && color.blueComponent - color.redComponent > 0.14 }
                return (0.25...0.55).contains(color.redComponent) && color.redComponent - color.greenComponent > 0.07
                    && color.greenComponent - color.blueComponent > 0.11
            }
            // 「Pa」の直後の文字を同じ領域で比較する。ベースラインと「Pa」の幅のどちらがずれても検出する。
            let suffix = NSRect(x: longRect.minX + 23, y: longRect.minY, width: 30, height: longRect.height)
            func glyphs(_ colors: [NSColor]) -> [Bool] {
                colors.map { dark ? $0.redComponent > 0.6 : $0.redComponent < 0.4 }
            }
            let original = glyphs(pixels(in: suffix, frame: frame, bitmap: before))
            let highlighted = glyphs(pixels(in: suffix, frame: frame, bitmap: after))
            #expect(original.filter { $0 }.count > 10)
            #expect(original.elementsEqual(highlighted))
            let prefix = NSRect(x: longRect.minX, y: longRect.minY, width: 18, height: longRect.height)
            let otherPrefix = pixels(in: prefix, frame: frame, bitmap: after)
            #expect(otherPrefix.contains { $0.blueComponent - $0.redComponent > 0.2 })
            #expect(!otherPrefix.contains(where: isEnterFill))
            let enterPrefix = NSRect(x: enterRect.minX, y: enterRect.minY, width: 18, height: enterRect.height)
            #expect(!pixels(in: enterPrefix, frame: frame, bitmap: before).contains(where: isEnterFill))
            #expect(pixels(in: enterPrefix, frame: frame, bitmap: after).filter(isEnterFill).count > 90)
            let enterSuffix = NSRect(x: enterRect.minX + 23, y: enterRect.minY, width: 30, height: enterRect.height)
            #expect(!pixels(in: enterSuffix, frame: frame, bitmap: after).contains(where: isEnterFill))
            let otherFill = pixels(in: longRect, frame: frame, bitmap: after).filter {
                $0.redComponent > 0.88 && $0.greenComponent > 0.65 && $0.blueComponent < 0.5
            }
            #expect(otherFill.count > 90)
            // 名前の「Pa」の強調を外し、ラベルの背景を測る。
            let labelArea = NSRect(x: enterRect.minX + 24, y: enterRect.minY,
                                   width: enterRect.width - 24, height: enterRect.height)
            let enterColors = pixels(in: labelArea, frame: frame, bitmap: after)
            let enterFill = enterColors.filter(isEnterFill)
            #expect(enterFill.count > 90)
            if dark {
                func luminance(_ color: NSColor) -> CGFloat {
                    let components = [color.redComponent, color.greenComponent, color.blueComponent]
                    let linear = components.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
                    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
                }
                let enterLuminance = try #require(enterFill.map(luminance).max())
                let otherLuminance = try #require(otherFill.map(luminance).max())
                let rowLuminance = luminance(try #require(enterColors.last))
                #expect((enterLuminance + 0.05) / (rowLuminance + 0.05) >= 4.5)
                #expect(enterLuminance > otherLuminance)
            }
            @MainActor func ink(_ bitmap: NSBitmapImageRep) throws -> CGFloat {
                let colors = pixels(in: dimRect, frame: frame, bitmap: bitmap)
                let background = try #require(colors.last).redComponent
                return colors.reduce(CGFloat.zero) { $0 + abs($1.redComponent - background) }
            }
            let originalInk = try ink(before)
            let dimInk = try ink(after)
            #expect(originalInk > 5 && dimInk > originalInk * 0.05 && dimInk < originalInk * 0.55)
            if !narrow, let path = ProcessInfo.processInfo.environment["TSUZURA_JUMP_SHOTS"] {
                let appearance = dark ? "dark" : "light"
                let row = onCursor ? "cursor" : "row"
                let file = URL(filePath: path).appending(component: "\(appearance)-\(row).tiff")
                let data = try #require(after.tiffRepresentation)
                try data.write(to: file)
            }
            try send("\u{1b}", code: 53, to: window)
        }
    }
}
