import AppKit
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
private func press(_ keys: String, in pane: PaneController) {
    for key in keys { _ = pane.handle(key: KeyStroke(String(key))) }
}

@MainActor
private func fileRow(named name: String, in pane: PaneController) throws -> FileRowView {
    let column = pane.table.indexOfColumn("name")
    for row in 0..<pane.table.numberOfRows {
        let rowView = try #require(pane.table.rowView(atRow: row, makeIfNecessary: true) as? FileRowView)
        if (rowView.view(atColumn: column) as? NSTextField)?.stringValue == name { return rowView }
    }
    Issue.record("\(name) の行がありません")
    throw CancellationError()
}

@MainActor
private func nameField(of row: FileRowView, in pane: PaneController) throws -> FileNameField {
    try #require(row.view(atColumn: pane.table.indexOfColumn("name")) as? FileNameField)
}

@Test func revealKeepsTheColorAndThenFadesOut() {
    let start = ContinuousClock.now
    let reveal = RowFeedback(kind: .reveal, items: [], started: start)
    #expect(reveal.level(at: start + .milliseconds(99)) == 1)
    let fading = reveal.level(at: start + .milliseconds(250)) ?? 0
    #expect(fading > 0 && fading < 1)
    #expect(reveal.level(at: start + .milliseconds(400)) == nil)
    let flash = RowFeedback(kind: .flash, items: [], started: start)
    #expect(flash.level(at: start + .milliseconds(149)) == 1)
    #expect(flash.level(at: start + .milliseconds(150)) == nil)
}

@Test @MainActor func copyFlashesTheCopiedRowAndTheNextKeyEndsIt() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash }
        let row = try fileRow(named: "0.txt", in: pane)
        #expect(row.feedbackKind == .flash && row.feedbackLevel == 1)
        // ライトのラベンダーを重ねている間は、カーソル行でも白い文字をやめる。
        #expect(try nameField(of: row, in: pane).textColor == .labelColor)
        press("j", in: pane)
        #expect(pane.rowFeedback == nil)
        #expect(row.feedbackKind == nil && row.feedbackLevel == 0)
    }
}

@Test @MainActor func cutDoesNotFlash() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("x", in: pane)
        try await waitFor { !pane.isOperating && pane.statusMessage.contains("切り取りました") }
        #expect(pane.rowFeedback == nil)
    }
}

@Test @MainActor func pasteRevealsTheNewRowOnceTheReloadArrives() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        let copy = URL(filePath: pane.directoryPath).appending(component: "0 2.txt").path
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash && !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .reveal }
        #expect(pane.rowFeedback?.items.map(\.url.path) == [copy])
        let row = try fileRow(named: "0 2.txt", in: pane)
        #expect(row.feedbackKind == .reveal && row.isSelected)
    }
}

@MainActor
private func ghosts(in pane: PaneController) -> [RowGhostView] { pane.table.subviews.compactMap { $0 as? RowGhostView } }

@Test @MainActor func pastedRowRisesInsideItsRowUntilTheNextKey() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash && !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .reveal }
        let row = try fileRow(named: "0 2.txt", in: pane)
        @MainActor func rising() -> Bool { row.subviews.contains { $0.layer?.animation(forKey: "tsuzura.rise") != nil } }
        // 「視差効果を減らす」が有効な環境では、色の演出だけになる。
        guard !RowFeedbackStyle.reducesMotion else { #expect(!rising()); return }
        #expect(rising())
        #expect(row.layer?.masksToBounds == true)
        #expect(!(try fileRow(named: "0.txt", in: pane)).subviews.contains { $0.layer?.animation(forKey: "tsuzura.rise") != nil })
        press("j", in: pane)
        #expect(!rising())
    }
}

@Test @MainActor func trashedRowSinksWhereItWasUntilTheNextKey() async throws {
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        let frame = try fileRow(named: "0.txt", in: pane).frame
        press("dd", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { #expect(ghosts(in: pane).isEmpty); return }
        let ghost = try #require(ghosts(in: pane).first)
        #expect(ghosts(in: pane).count == 1)
        #expect(ghost.frame == frame)
        #expect(ghost.hitTest(NSPoint(x: frame.midX, y: frame.midY)) == nil)
        press("j", in: pane)
        #expect(ghosts(in: pane).isEmpty)
    }
}

@Test @MainActor func sinkingRowStaysInFrontOfTheNewCursorRowAndEndsByItself() async throws {
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 20
        press("dd", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { return }
        let ghost = try #require(ghosts(in: pane).first)
        let cursorRow = try #require(pane.table.rowView(atRow: pane.table.selectedRow, makeIfNecessary: false))
        let layers = try #require(ghost.layer?.superlayer?.sublayers)
        let ghostIndex = try #require(layers.firstIndex { $0 === ghost.layer })
        let cursorIndex = try #require(layers.firstIndex { $0 === cursorRow.layer })
        let ghostZ = try #require(ghost.layer?.zPosition), cursorZ = try #require(cursorRow.layer?.zPosition)
        #expect(ghostZ > cursorZ || (ghostZ == cursorZ && ghostIndex > cursorIndex))
        // 次の入力がなくても、沈み終えたら残像を外す。
        try await waitFor { ghosts(in: pane).isEmpty }
    }
}

@Test @MainActor func sinkingLastRowStaysWhereItWasAfterTheListScrolls() async throws {
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        _ = pane.handle(key: KeyStroke("g", modifiers: .shift))
        let last = pane.table.numberOfRows - 1
        #expect(pane.table.selectedRow == last)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        #expect(pane.table.visibleRect.minY > 0)
        let row = try #require(pane.table.rowView(atRow: last, makeIfNecessary: false))
        let before = row.convert(row.bounds, to: nil)
        press("dd", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { return }
        let ghost = try #require(ghosts(in: pane).first)
        #expect(ghost.convert(ghost.bounds, to: nil) == before)
    }
}

@Test @MainActor func aKeyDuringTheTrashCancelsTheSink() async throws {
    try await withTrashBrowser { browser, _, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("ddj", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        #expect(ghosts(in: pane).isEmpty)
    }
}

@Test @MainActor func aKeyDuringThePasteCancelsTheReveal() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash && !pane.isOperating && !pane.isLoading }
        press("pj", in: pane)
        // 行が届いた同じ処理の中で演出を始めるので、行数が変わった時点で判定できる。
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 36 }
        #expect(pane.rowFeedback == nil)
    }
}

@Test @MainActor func pasteWithoutFilesIsRefused() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        try #require(board.setString("text", forType: .string))
        press("p", in: pane)
        try await waitFor { !pane.isOperating }
        let row = try fileRow(named: "0.txt", in: pane)
        #expect(pane.statusMessage == "クリップボードにファイルがありません")
        #expect(row.layer?.animation(forKey: "tsuzura.refused") != nil || pane.rowFeedback?.kind == .refused)
    }
}

@Test @MainActor func pathCopyHighlightsTheCopiedText() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("yf", in: pane)
        let row = try fileRow(named: "0.txt", in: pane)
        #expect(try nameField(of: row, in: pane).showsCopiedText)
        #expect(pane.copiedText?.pathRange == nil)
        press("yp", in: pane)
        #expect(try nameField(of: row, in: pane).showsCopiedText)
        #expect(pane.copiedText?.pathRange?.location == 0)
        press("j", in: pane)
        #expect(pane.copiedText == nil)
        #expect(try !nameField(of: row, in: pane).showsCopiedText)
    }
}

@Test @MainActor func refusedKeyShakesTheCursorRowOnlyOnTheFirstPress() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        let row = try fileRow(named: "0.txt", in: pane)
        @MainActor func refused() -> Bool {
            row.layer?.animation(forKey: "tsuzura.refused") != nil || pane.rowFeedback?.kind == .refused
        }
        pane.lastKeyWasRepeat = true
        press("u", in: pane)
        #expect(pane.statusMessage == "取り消せる操作がありません")
        #expect(!refused())
        pane.lastKeyWasRepeat = false
        press("u", in: pane)
        #expect(refused())
        // 次のキーで揺れも打ち切る。
        press("j", in: pane)
        #expect(!refused())
    }
}
