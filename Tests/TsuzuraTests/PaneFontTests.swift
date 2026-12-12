import AppKit
import Testing
@testable import Tsuzura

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
