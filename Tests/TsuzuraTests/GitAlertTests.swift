import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
struct GitAlertTests {
    // シートを開くとAppKitが親ウィンドウも表示するため、ディスプレイの外で試す。
    private func prepareForSheet(_ window: NSWindow) {
        let bottom = NSScreen.screens.map { $0.frame.minY }.min() ?? 0
        window.setFrameOrigin(NSPoint(x: 0, y: bottom - window.frame.height - 100))
        window.alphaValue = 0
    }

    @Test(.enabled(if: GitWorktree.executable() != nil))
    func discardPresentsSheetBeforeRestoringFile() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            prepareForSheet(window)
            defer { window.orderOut(nil) }
            let root = try repository(browser.activePane)
            let file = root.appending(path: "0.txt")
            try Data("変更".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let pane = browser.activePane
            for response in [NSApplication.ModalResponse.alertFirstButtonReturn, .alertSecondButtonReturn] {
                try sendEditorKeys("d", in: window)
                try await waitFor { window.attachedSheet != nil }
                let sheet = try #require(window.attachedSheet)
                #expect(try String(contentsOf: file, encoding: .utf8) == "変更")
                window.endSheet(sheet, returnCode: response)
                try await waitFor { !pane.isOperating && window.attachedSheet == nil }
            }
            #expect(try String(contentsOf: file, encoding: .utf8) == "text")
        }
    }

    @Test func syncFailurePresentsSheet() async throws {
        try await withBrowser { browser, window in
            prepareForSheet(window)
            defer { window.orderOut(nil) }
            let alert = GitSyncAlert.failure("fetchできませんでした", detail: "失敗")
            let presentation = Task { await browser.activePane.showSyncFailure(alert, window) }
            try await waitFor { window.attachedSheet === alert.window }
            window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
            await presentation.value
        }
    }
}
