import AppKit
import Quartz
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_QUICK_LOOK_HTTP_TEST"] == "1"))
@MainActor func quickLookHTMLDrawsWithoutRemoteRequests() async throws {
    let probe = try PreviewHTTPProbe()
    defer { probe.stop() }
    let url = try await probe.url()
    let (_, control) = try await URLSession.shared.data(from: url)
    try #require((control as? HTTPURLResponse)?.statusCode == 204 && probe.requests == 1)
    let preview = PreviewController()
    try await withBrowser(preview: preview, fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "render.html")
        let html = """
        <!doctype html><meta charset="utf-8">
        <link rel="stylesheet" href="\(url)/stylesheet">
        <img src="\(url)/image" alt="">
        <script>document.body.style.backgroundColor = 'blue'; new Image().src = '\(url)/script';</script>
        <style>html { background: lime url('\(url)/background') }
        body { margin: 0 0 0 50vw; height: 100vh; background: red }</style>
        """
        try html.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        try await waitFor {
            preview.view.subviews.compactMap { $0 as? QLPreviewView }.first?.previewItem?.previewItemURL == file
        }
        let quick = try #require(preview.view.subviews.compactMap { $0 as? QLPreviewView }.first)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView?.layoutSubtreeIfNeeded()
        window.display()
        var scriptRan = false
        try await waitFor(comment: "HTML本文の左半分が緑、右半分が赤になるのを待っています") {
            if probe.requests > 1 { return true }
            guard let bitmap = quick.bitmapImageRepForCachingDisplay(in: quick.bounds) else { return false }
            quick.cacheDisplay(in: quick.bounds, to: bitmap)
            guard let left = bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB),
                  let right = bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB),
                  left.greenComponent > max(left.redComponent, left.blueComponent) + 0.25 else { return false }
            scriptRan = right.blueComponent > max(right.redComponent, right.greenComponent) + 0.25
            return scriptRan || right.redComponent > max(right.greenComponent, right.blueComponent) + 0.25
        }
        print("QLPreviewView HTTP: \(probe.requests - 1), \(probe.requestLines)")
        #expect(probe.requests == 1)
        #expect(!scriptRan)
        #expect(!window.isVisible)
    }
}

@Test @MainActor func descendantPickerSelectsHTMLAndSVGForQuickLook() async throws {
    let preview = PreviewController()
    try await withBrowser(preview: preview) { browser, window in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let html = root.appending(component: "drawing.html")
        let svg = root.appending(component: "drawing.svg")
        try Data("<p>本文</p>".utf8).write(to: html)
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8).write(to: svg)
        let cursor = try #require(pane.previewEntry?.url)
        _ = pane.handle(key: KeyStroke("f"))
        let input = try #require(window.firstResponder as? NSTextView)
        input.insertText("drawing", replacementRange: input.selectedRange())
        @MainActor func displayed() -> URL? {
            preview.view.subviews.compactMap { $0 as? QLPreviewView }.first { !$0.isHidden }?.previewItem?.previewItemURL
        }
        try await waitFor { displayed() == html }
        input.doCommand(by: #selector(NSResponder.moveDown(_:)))
        try await waitFor { displayed() == svg }
        #expect(pane.previewEntry?.url == cursor)
        #expect(window.makeFirstResponder(pane.table))
        try await waitFor { displayed() == cursor }
    }
}
