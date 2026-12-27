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
        let copy = URL(filePath: pane.directoryPath).appending(component: "0_2.txt").path
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash && !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .reveal }
        #expect(pane.rowFeedback?.items.map(\.url.path) == [copy])
        let row = try fileRow(named: "0_2.txt", in: pane)
        #expect(row.feedbackKind == .reveal && row.isSelected)
        #expect(row.showsPasteMark)
        let icon = try #require(row.view(atColumn: pane.table.indexOfColumn("icon")) as? FileIconView)
        icon.layoutSubtreeIfNeeded()
        let mark = try #require(icon.subviews.first { $0 is PasteMarkView } as? PasteMarkView)
        #expect(mark.rim == .white)
        #expect(mark.frame.midX == icon.bounds.maxX - 1)
        #expect(mark.frame.midY == (icon.isFlipped ? icon.bounds.minY + 1 : icon.bounds.maxY - 1))
        press("j", in: pane)
        #expect(row.feedbackKind == nil && row.showsPasteMark)
        #expect(mark.rim == PaneStyle.list)
        #expect(try !fileRow(named: "0.txt", in: pane).showsPasteMark)
    }
}

@Test(arguments: [false, true]) @MainActor
func pasteMarkDrawsAcrossTheIconCorner(dark: Bool) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let pane = browser.activePane
        try send("y", code: 16, to: window)
        try send("y", code: 16, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        try send("p", code: 35, to: window)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.previewEntry?.name == "0_2.txt" }
        let frame = try #require(window.contentView?.superview)
        let row = try fileRow(named: "0_2.txt", in: pane)
        let icon = try #require(row.view(atColumn: pane.table.indexOfColumn("icon")) as? FileIconView)
        for onCursor in [true, false] {
            if !onCursor { try send("j", code: 38, to: window) }
            let bitmap = try captureWindow(frame)
            let rect = icon.convert(icon.bounds, to: frame)
            let top = frame.isFlipped ? rect.minY : rect.maxY
            // アイコンの枠で丸の右や上が切れないことも、ウィンドウ全体の描画で確かめる。
            let corner = NSRect(x: rect.maxX - 4, y: top - 4, width: 8, height: 8)
            let purple = pixels(in: corner, frame: frame, bitmap: bitmap).filter {
                $0.blueComponent > $0.redComponent + 0.2 && $0.redComponent > $0.greenComponent + 0.05
            }
            let scale = CGFloat(bitmap.pixelsWide) / frame.bounds.width
            #expect(CGFloat(purple.count) >= 18 * scale * scale)
        }
    }
}

@Test(arguments: [false, true]) @MainActor
func selectionMarksFollowTheSelectionAndKeepTheIconAndNameInPlace(dark: Bool) async throws {
    let defaults = MemoryDefaults()
    defaults.set(true, forKey: "previewHidden")
    try await withBrowser(defaults: defaults) { browser, window in
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath).appending(component: "TSUZURA")
        for folder in ["docs", "Resources", "Sources", "Tests"] {
            try FileManager.default.createDirectory(at: root.appending(component: folder), withIntermediateDirectories: true)
        }
        for file in ["Package.swift", "README.md"] { try Data("text".utf8).write(to: root.appending(component: file)) }
        pane.open(path: root.path)
        try await waitFor { !pane.isLoading && pane.directoryTitle == "TSUZURA" }
        let frame = try #require(window.contentView?.superview)
        window.setFrame(NSRect(x: 0, y: 0, width: 520, height: 360), display: false)
        frame.layoutSubtreeIfNeeded()
        let table = pane.table
        @MainActor func icon(_ index: Int) throws -> FileIconView {
            try #require(table.view(atColumn: table.indexOfColumn("icon"), row: index, makeIfNecessary: true) as? FileIconView)
        }
        @MainActor func mark(_ index: Int) throws -> SelectionMarkView? {
            try icon(index).subviews.compactMap { $0 as? SelectionMarkView }.first
        }
        let name = try #require(table.view(atColumn: table.indexOfColumn("name"), row: 0, makeIfNecessary: true))
        let nameFrame = name.frame, iconFrame = try icon(0).frame
        #expect(try mark(0) == nil)
        for index in [0, 5, 2] { try #require(pane.selectClickedRow(index, extending: false)) }
        let bitmap = try captureWindow(frame)
        #expect(name.frame == nameFrame)
        #expect(try icon(0).frame == iconFrame)
        for index in 0..<6 {
            guard [0, 2, 5].contains(index) else { #expect(try mark(index) == nil); continue }
            let badge = try #require(try mark(index))
            let image = try icon(index)
            #expect(badge.onCursor == (index == 2))
            #expect(badge.frame.midX == image.bounds.maxX - 2)
            #expect(badge.frame.midY == (image.isFlipped ? image.bounds.maxY - 2 : image.bounds.minY + 2))
            #expect(badge.hitTest(badge.frame.origin) == nil)
            let rect = badge.convert(badge.bounds, to: frame)
            let colors = pixels(in: rect.insetBy(dx: 2, dy: 2), frame: frame, bitmap: bitmap)
            let circle = colors.filter { color in
                index == 2 ? color.redComponent > 0.95 && color.blueComponent > 0.95
                    : color.greenComponent > 0.4 && color.greenComponent - color.redComponent > 0.15
            }
            #expect(circle.count > colors.count / 2 && circle.count < colors.count * 9 / 10)
        }
        if let path = ProcessInfo.processInfo.environment["TSUZURA_SELECTION_SHOTS"] {
            let file = URL(filePath: path).appending(component: dark ? "dark.tiff" : "light.tiff")
            try #require(bitmap.tiffRepresentation).write(to: file)
        }
        press("j", in: pane)
        #expect(try mark(2)?.onCursor == false)
        #expect(try mark(3) == nil)
        try send("\u{1b}", code: 53, to: window)
        for index in 0..<6 { #expect(try mark(index) == nil) }
    }
}

@Test @MainActor func selectionMarkLeavesRoomForPasteAndClearsOnReuse() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        press("yy", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.previewEntry?.name == "0_2.txt" }
        press("vjv", in: pane)
        let row = try fileRow(named: "0_2.txt", in: pane)
        let icon = try #require(row.view(atColumn: pane.table.indexOfColumn("icon")) as? FileIconView)
        icon.layoutSubtreeIfNeeded()
        let paste = try #require(icon.subviews.compactMap { $0 as? PasteMarkView }.first)
        let selected = try #require(icon.subviews.compactMap { $0 as? SelectionMarkView }.first)
        #expect(abs(paste.frame.midY - selected.frame.midY) == 13)
        #expect(paste.rim == PaneStyle.fileSelection)
        pane.table.scrollRowToVisible(35)
        window.layoutIfNeeded()
        let last = try fileRow(named: "34.txt", in: pane)
        let reused = try #require(last.view(atColumn: pane.table.indexOfColumn("icon")) as? FileIconView)
        #expect(!reused.subviews.contains { $0 is SelectionMarkView })
        pane.table.scrollRowToVisible(0)
        window.layoutIfNeeded()
        let restored = try fileRow(named: "0_2.txt", in: pane)
        let first = try #require(restored.view(atColumn: pane.table.indexOfColumn("icon")) as? FileIconView)
        #expect(first.subviews.contains { $0 is SelectionMarkView })
    }
}

@Test @MainActor func pasteMarksSurviveScrollingAndReloadUntilTheNextSuccessfulPaste() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
        let pane = browser.activePane
        press("vjy", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 37 }
        press("j", in: pane)
        for name in ["0_2.txt", "1_2.txt"] {
            #expect(try fileRow(named: name, in: pane).showsPasteMark)
        }
        pane.table.scrollRowToVisible(36)
        window.layoutIfNeeded()
        #expect(try !fileRow(named: "34.txt", in: pane).showsPasteMark)
        pane.table.scrollRowToVisible(0)
        window.layoutIfNeeded()
        #expect(try fileRow(named: "0_2.txt", in: pane).showsPasteMark)
        pane.reload()
        try await waitFor { !pane.isLoading }
        board.clearContents()
        press("p", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        #expect(try fileRow(named: "1_2.txt", in: pane).showsPasteMark)
        let source = URL(filePath: pane.directoryPath).appending(component: "2.txt")
        try #require(board.writeObjects([source as NSURL]))
        press("p", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 38 }
        #expect(try fileRow(named: "2_2.txt", in: pane).showsPasteMark)
        #expect(try !fileRow(named: "0_2.txt", in: pane).showsPasteMark)
        #expect(try !fileRow(named: "1_2.txt", in: pane).showsPasteMark)
    }
}

@Test @MainActor func failedCutPasteKeepsThePreviousMark() async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board) { browser, window in
        let destination = browser.activePane
        let folder = URL(filePath: destination.directoryPath).appending(component: "source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([7]).write(to: folder.appending(component: "0.txt"))
        press("yy", in: destination)
        try await waitFor { !destination.isOperating && !destination.isLoading }
        press("p", in: destination)
        try await waitFor { !destination.isOperating && !destination.isLoading && destination.previewEntry?.name == "0_2.txt" }
        try command("v", code: 9, in: window)
        let source = browser.activePane
        source.open(path: folder.path)
        try await waitFor { !source.isLoading && source.previewEntry?.name == "0.txt" }
        press("x", in: source)
        try await waitFor { !source.isOperating && !source.isLoading }
        press("p", in: destination)
        try await waitFor { !destination.isOperating && !destination.isLoading }
        #expect(destination.statusMessage.contains("同じ名前の項目があります"))
        #expect(try fileRow(named: "0_2.txt", in: destination).showsPasteMark)
        #expect(try !fileRow(named: "0.txt", in: destination).showsPasteMark)
    }
}

@Test @MainActor func pasteMarksFollowFileIdentityAndClearOnDirectoryChange() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        press("vjy", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 37 }
        try Data([42]).write(to: root.appending(component: "0_2.txt"), options: .atomic)
        let folder = root.appending(component: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        pane.reload()
        try await waitFor { !pane.isLoading }
        #expect(try !fileRow(named: "0_2.txt", in: pane).showsPasteMark)
        #expect(try fileRow(named: "1_2.txt", in: pane).showsPasteMark)
        pane.open(path: folder.path)
        try await waitFor { pane.directoryPath == folder.path && !pane.isLoading }
        press("h", in: pane)
        try await waitFor { pane.directoryPath == root.path && !pane.isLoading }
        #expect(try !fileRow(named: "1_2.txt", in: pane).showsPasteMark)
    }
}

@MainActor
private func ghosts(in pane: PaneController) -> [RowGhostView] { pane.table.subviews.compactMap { $0 as? RowGhostView } }

@MainActor
private func slideOffset(of rowView: NSTableRowView) -> CGFloat? {
    (rowView.layer?.animation(forKey: "tsuzura.slide") as? CABasicAnimation)?.fromValue as? CGFloat
}

private func slidePlan(_ old: String, _ new: String, originDelta: CGFloat = 0) -> RowSlidePlan {
    RowSlidePlan(old: old.map { Data(String($0).utf8) }, new: new.map { Data(String($0).utf8) },
                 originDelta: originDelta, pitch: 26)
}

private func offsets(_ plan: RowSlidePlan, rows: Int) -> [CGFloat] { (0..<rows).map { plan.startOffset(ofRow: $0) } }

@Test func slidePlanPullsUpTheRowsBelowEachClosedRow() {
    // A B C D E から B と D が消えた。C は1行分、E は2行分下から滑る。
    let plan = slidePlan("ABCDE", "ACE")
    #expect(offsets(plan, rows: 3) == [0, 26, 52])
    #expect(plan.isGone(oldRow: 1) && plan.isGone(oldRow: 3) && !plan.isGone(oldRow: 2))
    #expect(plan.closeTop(ofOldRow: 1) == 26)
    #expect(plan.closeTop(ofOldRow: 3) == 52)
    // 先頭が消えた行は、一覧の上端で閉じる。
    #expect(slidePlan("AB", "B").closeTop(ofOldRow: 0) == 0)
}

@Test func slidePlanOpensNewRowsBelowThePreviousRow() {
    // A C の間に B が現れた。B は A の下端から開き、C は1行分上から滑る。
    let plan = slidePlan("AC", "ABC")
    #expect(plan.isAppeared(1) && !plan.isAppeared(2))
    #expect(plan.startTop(ofRow: 1) == 26)
    #expect(offsets(plan, rows: 3) == [0, 0, -26])
    // 続けて現れた行は、同じ位置から一緒に開く。
    let pasted = slidePlan("AD", "ABCD")
    #expect(pasted.startTop(ofRow: 1) == 26 && pasted.startTop(ofRow: 2) == 26)
    #expect(pasted.startOffset(ofRow: 3) == -52)
}

@Test func slidePlanKeepsTheRowsInPlaceForARenameInPlace() {
    // B を同じ位置に並ぶ X へ改名した。下の行は動かない。
    // X は B の下端から開き、上へ閉じる B の下端を追う。重ならず、間も空かない。
    let plan = slidePlan("ABCD", "AXCD")
    #expect(offsets(plan, rows: 4) == [0, 26, 0, 0])
    #expect(plan.startTop(ofRow: 1) == 52)
    #expect(plan.closeTop(ofOldRow: 1) == 26)
}

@Test func slidePlanMovesEachRowFromWhereItWasWhenRowsCloseAndOpenTogether() {
    // 改名の取り消しで D が A に戻った。B C は1行分上から滑り、E は動かない。
    let plan = slidePlan("BCDE", "ABCE")
    #expect(offsets(plan, rows: 4) == [0, -26, -26, 0])
    #expect(plan.closeTop(ofOldRow: 2) == 78)
}

@Test func slidePlanAddsTheScrollOfTheReload() {
    // 末尾を消して一覧が1行分上へスクロールした。上の行は1行分上から滑る。
    let plan = slidePlan("ABC", "AB", originDelta: -26)
    #expect(offsets(plan, rows: 2) == [-26, -26])
    #expect(plan.closeTop(ofOldRow: 2) == 52)
}

@Test @MainActor func pastedRowOpensAndPushesTheRowsBelowUntilTheNextKey() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash && !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .reveal }
        let row = try fileRow(named: "0_2.txt", in: pane)
        let index = pane.table.row(for: row)
        let below = try #require(pane.table.rowView(atRow: index + 1, makeIfNecessary: false))
        let above = try #require(pane.table.rowView(atRow: max(index - 1, 0), makeIfNecessary: false))
        // 「視差効果を減らす」が有効な環境では、色の演出だけになる。
        guard !RowFeedbackStyle.reducesMotion else { #expect(ghosts(in: pane).isEmpty); return }
        // 現れた行は、本物を隠して色を付けた姿を高さ0から広げる。下の行は1行分上から滑ってくる。
        #expect(row.layer?.animation(forKey: "tsuzura.slide.hide") != nil)
        let ghost = try #require(ghosts(in: pane).first)
        #expect(ghosts(in: pane).count == 1)
        #expect(ghost.frame == row.frame)
        #expect(slideOffset(of: below) == -row.frame.height)
        if index > 0 { #expect(slideOffset(of: above) == nil) }
        press("j", in: pane)
        #expect(ghosts(in: pane).isEmpty)
        #expect(row.layer?.animation(forKey: "tsuzura.slide.hide") == nil)
        #expect(slideOffset(of: below) == nil)
    }
}

@Test(arguments: [false, true]) @MainActor
func trashedRowClosesAndPullsTheRowsBelowUntilTheNextKey(usesCommand: Bool) async throws {
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = try fileRow(named: "0.txt", in: pane).frame
        if usesCommand { try send("\u{7f}", code: 51, modifiers: .command, to: window) }
        else { press("dd", in: pane) }
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { #expect(ghosts(in: pane).isEmpty); return }
        // 消えた行の姿は、詰まった位置で高さ0まで閉じる。下の行は1行分下から滑ってくる。
        let ghost = try #require(ghosts(in: pane).first)
        #expect(ghosts(in: pane).count == 1)
        #expect(ghost.frame == NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 0))
        #expect(ghost.hitTest(NSPoint(x: frame.midX, y: frame.midY)) == nil)
        let next = try #require(pane.table.rowView(atRow: 0, makeIfNecessary: false))
        #expect(slideOffset(of: next) == frame.height)
        press("j", in: pane)
        #expect(ghosts(in: pane).isEmpty)
        #expect(slideOffset(of: next) == nil)
    }
}

@Test @MainActor func openingRowShowsItselfWhenTheOverlayEnds() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 8
        press("yy", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .flash && !pane.isOperating && !pane.isLoading }
        press("p", in: pane)
        try await waitFor { pane.rowFeedback?.kind == .reveal }
        guard !RowFeedbackStyle.reducesMotion else { return }
        let row = try fileRow(named: "0_2.txt", in: pane)
        #expect(row.layer?.animation(forKey: "tsuzura.slide.hide") != nil)
        // 次の入力がなくても、開き終えたら重ねた姿を外し、本物の行を見せる。
        try await waitFor { ghosts(in: pane).isEmpty }
        #expect(row.layer?.animation(forKey: "tsuzura.slide.hide") == nil)
    }
}

@Test @MainActor func scrolledRowViewsSlideForTheirOwnRow() async throws {
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        press("dd", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { return }
        // 動きの間にスクロールして行のビューを使い回しても、新しく見えた行には、その行の分の動きを付け直す。
        var before = Set<Int>()
        pane.table.enumerateAvailableRowViews { _, row in before.insert(row) }
        pane.table.scrollRowToVisible(33)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        var shown = 0
        pane.table.enumerateAvailableRowViews { rowView, row in
            guard !before.contains(row) else { return }
            let animation = rowView.layer?.animation(forKey: "tsuzura.slide")
            #expect(animation?.value(forKey: "tsuzura.slide.row") as? Int == row)
            #expect(slideOffset(of: rowView) == rowView.frame.height)
            shown += 1
        }
        #expect(shown > 0)
    }
}

@Test @MainActor func closingRowStaysInFrontOfTheNewCursorRowAndEndsByItself() async throws {
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 8
        press("dd", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { return }
        // 非表示のウィンドウでも、追加したビューのレイヤーが接続されてから重なり順を調べる。
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let ghost = try #require(ghosts(in: pane).first)
        let cursorRow = try #require(pane.table.rowView(atRow: pane.table.selectedRow, makeIfNecessary: false))
        let layers = try #require(ghost.layer?.superlayer?.sublayers)
        let ghostIndex = try #require(layers.firstIndex { $0 === ghost.layer })
        let cursorIndex = try #require(layers.firstIndex { $0 === cursorRow.layer })
        let ghostZ = try #require(ghost.layer?.zPosition), cursorZ = try #require(cursorRow.layer?.zPosition)
        #expect(ghostZ > cursorZ || (ghostZ == cursorZ && ghostIndex > cursorIndex))
        // 次の入力がなくても、閉じ終えたら姿と行の動きを外す。
        try await waitFor { ghosts(in: pane).isEmpty }
        #expect(slideOffset(of: cursorRow) == nil)
    }
}

@Test @MainActor func closingLastRowSlidesTheRowsAboveAfterTheListScrolls() async throws {
    try await withTrashBrowser { browser, window, _ in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        _ = pane.handle(key: KeyStroke("g", modifiers: .shift))
        let last = pane.table.numberOfRows - 1
        #expect(pane.table.selectedRow == last)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        #expect(pane.table.visibleRect.minY > 0)
        let height = try #require(pane.table.rowView(atRow: last, makeIfNecessary: false)).frame.height
        let originBefore = pane.table.visibleRect.minY
        press("dd", in: pane)
        try await waitFor { !pane.isOperating && !pane.isLoading && pane.table.numberOfRows == 34 }
        guard !RowFeedbackStyle.reducesMotion else { return }
        // 一覧が1行分スクロールしたので、上の行は見えていた位置から1行分下へ滑る。消えた行は末尾で閉じる。
        #expect(pane.table.visibleRect.minY == originBefore - height)
        let above = try #require(pane.table.rowView(atRow: last - 1, makeIfNecessary: false))
        #expect(slideOffset(of: above) == -height)
        let ghost = try #require(ghosts(in: pane).first)
        #expect(ghost.frame.minY == CGFloat(last) * height && ghost.frame.height == 0)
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
        #expect(try fileRow(named: "0_2.txt", in: pane).showsPasteMark)
    }
}

@Test(arguments: [false, true]) @MainActor func pasteWithoutFilesIsRefused(usesCommand: Bool) async throws {
    let board = NSPasteboard.withUniqueName()
    try await withBrowser(fixtureExtension: "txt", pasteboard: board, keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        pane.feedbackTimeScale = 100
        try #require(board.setString("text", forType: .string))
        // refuse() は表示中の行だけを揺らす。非表示ウィンドウでも入力前に行の配置を確定する。
        window.layoutIfNeeded()
        window.displayIfNeeded()
        try #require(pane.table.rowView(atRow: 0, makeIfNecessary: false) != nil)
        if usesCommand {
            let paste = try editorKeyEvent("v", .command, "v", in: window)
            try #require(window.performKeyEquivalent(with: paste))
        } else {
            press("p", in: pane)
        }
        try await waitFor { !pane.isOperating && !pane.isLoading }
        window.layoutIfNeeded()
        window.displayIfNeeded()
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
