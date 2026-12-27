import AppKit
import Quartz
import Testing
@testable import TsuzuraCore
@testable import Tsuzura

@MainActor func tabMouse(_ type: NSEvent.EventType, _ bar: TabBar, x: CGFloat, y: CGFloat = 13) throws {
    let window = try #require(bar.window)
    let point = bar.convert(NSPoint(x: x, y: y), to: nil)
    window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    bar.layoutSubtreeIfNeeded()
}

private extension TabBar {
    var tabViews: [NSView] { accessibilityTabs() as? [NSView] ?? [] }

    func update(titles: [String], selectedIndex: Int, gitTabs: Set<Int> = []) {
        update(titles.enumerated().map { Item(title: $1, isGitView: gitTabs.contains($0)) }, selectedIndex: selectedIndex)
    }
}

@MainActor private func closeButton(_ bar: TabBar, at index: Int) throws -> NSButton {
    bar.layoutSubtreeIfNeeded()
    let tabs = try #require(bar.accessibilityTabs() as? [NSView])
    try #require(tabs.indices.contains(index))
    return try #require(tabs[index].subviews.compactMap { $0 as? NSButton }.first)
}

@MainActor private func clickClose(_ bar: TabBar, at index: Int) throws {
    let button = try closeButton(bar, at: index)
    let x = button.convert(button.bounds, to: bar).midX
    try tabMouse(.leftMouseDown, bar, x: x)
    try tabMouse(.leftMouseUp, bar, x: x)
}

@Test @MainActor func tabBarUsesEqualWidthsWhenNoFolderNameFits() throws {
    let bar = TabBar(frame: NSRect(x: 0, y: 0, width: 420, height: 26))
    let long = String(repeating: "フォルダ", count: 20)
    bar.update(titles: [long, long, long], selectedIndex: 1)
    bar.layoutSubtreeIfNeeded()
    let labels = bar.subviews.compactMap { $0.subviews.first as? NSTextField }
    try #require(labels.count == 3)
    #expect(bar.tabViews.map { $0.frame.minX } == [0, 130, 260])
    let add = try #require(bar.subviews.last as? NSButton)
    #expect(add.frame == NSRect(x: 390, y: 0, width: 30, height: 26))
    #expect(labels.allSatisfy { $0.frame.minX == 14 })
    #expect(labels.map { $0.frame.width } == [80, 80, 80])
    #expect(labels[1].lineBreakMode == .byTruncatingTail)
    bar.frame.size.width = 300
    bar.layoutSubtreeIfNeeded()
    #expect(labels.map { $0.frame.width } == [40, 40, 40])
    #expect(add.frame == NSRect(x: 270, y: 0, width: 30, height: 26))
    for (index, label) in labels.enumerated() {
        let button = try closeButton(bar, at: index)
        #expect(button.frame.size == NSSize(width: 16, height: 16))
        #expect(button.frame.maxX == 76 && label.frame.maxX < button.frame.minX)
        #expect(button.contentTintColor == label.textColor)
        #expect(button.image != nil)
    }
}

@Test @MainActor func tabBarGivesUnusedWidthOfShortNamesToLongNames() throws {
    let bar = TabBar(frame: NSRect(x: 0, y: 0, width: 4000, height: 26))
    let long = String(repeating: "フォルダ", count: 20)
    func widths(selected: Int = 1) -> [CGFloat] {
        bar.update(titles: ["~", long, "scripts", long], selectedIndex: selected)
        bar.layoutSubtreeIfNeeded()
        return bar.tabViews.map { $0.frame.width }
    }
    let roomy = widths()
    #expect(roomy[0] == 132 && roomy[2] == 132 && roomy[1] == roomy[3] && roomy[1] > 1000)
    // 短いタブは132 ptより縮めて名前を全文残し、残りを長いタブで等分する。
    bar.frame.size.width = 730
    let tight = widths()
    let labels = bar.subviews.compactMap { $0.subviews.first as? NSTextField }
    #expect(tight.reduce(0, +) == 700 && tight[0] < tight[2] && tight[2] < 132)
    #expect(abs(tight[1] - tight[3]) <= 1 && tight[1] > 250)
    #expect(try labels.map(isTruncated) == [false, true, false, true])
    // 選択で太字に変わっても、どのタブの幅も動かない。
    for selected in 0..<4 { #expect(widths(selected: selected) == tight) }
    // 全文がちょうど入る幅の前後で、どのタブの幅も飛ばない。
    let whole = tight[0] + tight[2] + 2 * roomy[1]
    for (extra, truncated) in [(CGFloat(-2), true), (-1, true), (0, false), (1, false), (40, false)] {
        bar.frame.size.width = whole + extra + 30
        let near = widths()
        #expect(near.reduce(0, +) == whole + extra)
        #expect(zip(near, [tight[0], roomy[1], tight[2], roomy[3]]).allSatisfy { abs($0 - $1) <= max(1, extra) })
        #expect(try labels.contains(where: isTruncated) == truncated, "\(extra)")
    }
}

@Test(arguments: [false, true]) @MainActor
func draggingAWideTabToTheEdgeOfTheRowPassesAShortTab(wideFirst: Bool) throws {
    let bar = TabBar(frame: NSRect(x: 0, y: 0, width: 700, height: 26))
    let window = NSWindow(contentRect: bar.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = bar
    let long = String(repeating: "フォルダ", count: 20)
    let original = wideFirst ? [long, "~"] : ["~", long]
    var titles = original
    var selected = wideFirst ? 0 : 1
    bar.select = { [weak bar] in selected = $0; bar?.update(titles: titles, selectedIndex: selected) }
    bar.moveSelected = { [weak bar] in
        titles.insert(titles.remove(at: selected), at: $0)
        selected = $0
        bar?.update(titles: titles, selectedIndex: selected)
    }
    bar.update(titles: titles, selectedIndex: selected)
    bar.layoutSubtreeIfNeeded()
    // 端に近い位置をつかむと、行の中だけの移動では中心が短いタブの中心に届かない。
    let (start, near, edge): (CGFloat, CGFloat, CGFloat) = wideFirst
        ? (bar.subviews[0].frame.maxX - 40, 690, 699) : (bar.subviews[1].frame.minX + 20, 10, 0)
    // 非表示のNSWindowはイベントをビューへ配らないので、BrowserWindowと同じく直接渡す。
    func mouse(_ type: NSEvent.EventType, x: CGFloat) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 13), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: bar.mouseDown(with: event)
        case .leftMouseDragged: bar.mouseDragged(with: event)
        default: bar.mouseUp(with: event)
        }
        bar.layoutSubtreeIfNeeded()
    }
    for cancel in [true, false] {
        try mouse(.leftMouseDown, x: start)
        try mouse(.leftMouseDragged, x: near)
        #expect(titles == original)
        try mouse(.leftMouseDragged, x: edge)
        #expect(titles == original.reversed())
        // 端から少し戻しても、元の順番へ跳ね返らない。
        try mouse(.leftMouseDragged, x: near)
        #expect(titles == original.reversed())
        if cancel {
            bar.cancelPress()
            bar.layoutSubtreeIfNeeded()
            #expect(titles == original)
        }
        try mouse(.leftMouseUp, x: near)
    }
    #expect(titles == original.reversed())
    let frames = bar.tabViews.map(\.frame).sorted { $0.minX < $1.minX }
    #expect(frames[0].minX == 0 && frames[0].maxX == frames[1].minX && frames[1].maxX == 670)
    #expect((frames[0].width > frames[1].width) == !wideFirst)
}

@MainActor private func isTruncated(_ label: NSTextField) throws -> Bool {
    try #require(label.cell).expansionFrame(withFrame: label.bounds, in: label) != .zero
}

@Test(arguments: [0, 1, 2]) @MainActor func tabBarShowsWholeNamesWhenTheyFit(selected: Int) throws {
    let bar = TabBar(frame: NSRect(x: 0, y: 0, width: 1000, height: 26))
    let titles = ["tadashi-aikawa", "obsidian-another-quick-switcher", "日本語のフォルダ名がここにある"]
    bar.update(titles: titles, selectedIndex: selected, gitTabs: [1])
    bar.layoutSubtreeIfNeeded()
    for tab in bar.tabViews {
        let label = try #require(tab.subviews.first as? NSTextField)
        #expect(try !isTruncated(label), "\(label.stringValue)")
    }
}

@MainActor func texts(_ tab: NSView) -> [NSTextField] {
    tab.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
}

@Test @MainActor func tabBarKeepsTheUnsavedMarkAndDropsTheFolderFirstWhenShort() throws {
    let bar = TabBar(frame: NSRect(x: 0, y: 0, width: 1000, height: 26))
    func update(unsaved: Bool = true, selected: Int = 1) {
        bar.update([TabBar.Item(title: "CLAUDE.md", folder: "tsuzura", hasEditor: true, isUnsaved: unsaved),
                    TabBar.Item(title: "CLAUDE.md", folder: "parliament", hasEditor: true)], selectedIndex: selected)
        bar.layoutSubtreeIfNeeded()
    }
    update()
    let tab = bar.subviews[0]
    #expect(texts(tab).map(\.stringValue) == ["CLAUDE.md", "tsuzura", "●"])
    #expect(texts(bar.subviews[1]).map(\.stringValue) == ["CLAUDE.md", "parliament"])
    #expect(try texts(tab).allSatisfy { try !isTruncated($0) })
    #expect(tab.accessibilityLabel() == "CLAUDE.md　tsuzura　未保存の変更あり")
    // 保存しても選択が移っても、タブの幅は動かない。
    let frames = bar.subviews.map(\.frame)
    update(unsaved: false)
    #expect(bar.subviews.map(\.frame) == frames && texts(tab).map(\.stringValue) == ["CLAUDE.md", "tsuzura"])
    update(selected: 0)
    #expect(bar.subviews.map(\.frame) == frames)
    #expect(try texts(tab).allSatisfy { try !isTruncated($0) })
    for width in stride(from: CGFloat(500), through: 134, by: -1) {
        bar.frame.size.width = width + 30
        bar.layoutSubtreeIfNeeded()
        let shown = texts(tab)
        let button = try closeButton(bar, at: 0)
        #expect(shown.first?.stringValue == "CLAUDE.md" && shown.last?.stringValue == "●", "\(width)")
        #expect(shown.last?.frame.width == shown.last.map { ceil($0.attributedStringValue.size().width) + 4 }, "\(width)")
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX }, "\(width)")
        #expect(try #require(shown.last).frame.maxX <= button.frame.minX, "\(width)")
        // 名前が切れるのは、親フォルダ名を消したあとだけ。
        #expect(try shown.count == 2 || !isTruncated(shown[0]), "\(width)")
    }
    #expect(texts(tab).count == 2)
    // 印も入らない幅では、閉じるボタンの場所に印を出す。広げると元に戻る。
    for width in stride(from: CGFloat(133), through: 72, by: -1) {
        bar.frame.size.width = width + 30
        bar.layoutSubtreeIfNeeded()
        let mark = try #require(texts(tab).last)
        let button = try closeButton(bar, at: 0)
        #expect(mark.stringValue == "●" && tab.bounds.contains(mark.frame), "\(width)")
        #expect(try !isTruncated(mark), "\(width)")
        #expect(button.isHidden || mark.frame.maxX <= button.frame.minX, "\(width)")
        #expect(try !closeButton(bar, at: 1).isHidden, "\(width)")
    }
    #expect(try closeButton(bar, at: 0).isHidden)
    update(unsaved: false)
    #expect(try !closeButton(bar, at: 0).isHidden)
    bar.frame.size.width = 1000
    update()
    #expect(try !closeButton(bar, at: 0).isHidden)
    #expect(bar.subviews.map(\.frame) == frames && texts(tab).map(\.stringValue) == ["CLAUDE.md", "tsuzura", "●"])
}

@Test(arguments: [("obsidian-another-quick-switcher", "o…", 2), ("obsidian-another-quick-switcher", "o…", 1234),
                  ("日本語の長いリポジトリの名前", "日…", 2)]) @MainActor
func tabBarShowsTheUnpushedCountWhileTheNameIsReadable(name: String, shortest: String, count: Int) throws {
    let bar = TabBar(frame: NSRect(x: 0, y: 0, width: 1000, height: 26))
    func update(_ count: Int) {
        bar.update([TabBar.Item(title: name, isGitView: true, unpushedCount: count),
                    TabBar.Item(title: "tsuzura", isGitView: true)], selectedIndex: 1)
        bar.layoutSubtreeIfNeeded()
    }
    update(count)
    let tab = bar.subviews[0]
    #expect(texts(tab).map(\.stringValue) == [name, "↑\(count)"])
    #expect(texts(bar.subviews[1]).map(\.stringValue) == ["tsuzura"])
    #expect(try texts(tab).allSatisfy { try !isTruncated($0) })
    #expect(tab.accessibilityLabel() == "Gitビュー　\(name)　未pushのコミット\(count)件")
    // 名前を先頭の1文字と省略記号まで縮めて件数を残し、それも入らない幅で件数を消す。消したあとは狭めても戻らない。
    var hidden = false
    var narrowest = CGFloat.infinity
    for width in stride(from: CGFloat(600), through: 72, by: -1) {
        bar.frame.size.width = width
        bar.layoutSubtreeIfNeeded()
        let shown = texts(tab)
        let button = try closeButton(bar, at: 0)
        #expect(!button.isHidden, "\(width)")
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX }, "\(width)")
        if shown.count == 2 {
            #expect(!hidden, "\(width)")
            narrowest = shown[0].frame.width
            #expect(shown[1].frame.maxX <= button.frame.minX, "\(width)")
            #expect(try !isTruncated(shown[1]), "\(width)")
        } else {
            hidden = true
            #expect(shown.first?.stringValue == name, "\(width)")
        }
    }
    #expect(hidden)
    let limit = ceil((shortest as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) + 4
    #expect(narrowest >= limit && narrowest <= limit + 1)
    bar.frame.size.width = 1000
    update(0)
    #expect(texts(tab).map(\.stringValue) == [name])
    #expect(tab.accessibilityLabel() == "Gitビュー　\(name)")
}

@Test @MainActor func savingBeforeQuitClearsTheTabMarkWhileCandidatesAreOpen() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let pane = browser.activePane
        pane.open(path: pane.directoryPath + "/1.txt", edit: true)
        try await waitFor { pane.fileEditor != nil }
        try sendEditorKeys(":tabnew\r", in: window)
        try sendEditorKeys("gTx", in: window)
        let tab = browser.tabBar.subviews[0]
        try #require(browser.activePane === pane && texts(tab).map(\.stringValue) == ["1.txt", "●"])
        window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
        try sendEditorKeys("r", in: window)
        try #require(pane.isChoosingLocation)
        #expect(await pane.saveBeforeQuit())
        #expect(pane.isChoosingLocation && texts(tab).map(\.stringValue) == ["1.txt"])
    }
}

@Test @MainActor func tabsShowTheFileOpenInTheEditorAndItsUnsavedMark() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        let folder = URL(filePath: first.directoryPath).appending(component: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("text".utf8).write(to: folder.appending(component: "1.txt"))
        let bar = browser.tabBar
        @MainActor func shown() -> [[String]] { bar.layoutSubtreeIfNeeded(); return bar.tabViews.map { texts($0).map(\.stringValue) } }

        first.open(path: first.directoryPath + "/1.txt", edit: true)
        try await waitFor { first.fileEditor != nil }
        #expect(window.title == "1.txt")
        try sendEditorKeys(":tabnew\r", in: window)
        let second = browser.activePane
        #expect(shown() == [["1.txt"], ["~"]] && window.title == "~")
        second.open(path: folder.path + "/1.txt", edit: true)
        try await waitFor { second.fileEditor != nil }
        #expect(shown() == [["1.txt", "~"], ["1.txt", "docs"]] && window.title == "1.txt")
        try sendEditorKeys("x", in: window)
        #expect(shown() == [["1.txt", "~"], ["1.txt", "docs", "●"]])
        // 裏のタブと、分割して操作中でなくなったペインの未保存も示す。
        try sendEditorKeys("gT", in: window)
        #expect(shown() == [["1.txt", "~"], ["1.txt", "docs", "●"]])
        try sendEditorKeys("gt", in: window)
        let list = try #require(browser.workspace.openSplitPane(.columns))
        try #require(list !== second)
        #expect(shown() == [["1.txt"], ["docs", "●"]] && window.title == "docs")
        try command("h", code: 4, in: window)
        try #require(browser.activePane === second)
        #expect(shown() == [["1.txt", "~"], ["1.txt", "docs", "●"]])
        try sendEditorKeys(":w\r", in: window)
        try command("l", code: 37, in: window)
        try await waitFor { !second.savingEditor && !second.editorDirty }
        #expect(shown() == [["1.txt"], ["docs"]])
        try command("h", code: 4, in: window)
        try sendEditorKeys(":q\r", in: window)
        #expect(second.fileEditor == nil && window.title == "docs")
        #expect(shown() == [["1.txt"], ["docs"]])
    }
}

@Test @MainActor func accessibleTabsSelectTheCorrespondingWorkspace() async throws {
    try await withBrowser { browser, window in
        #expect(window.tabbingMode == .disallowed)
        let original = browser.activePane
        try sendEditorKeys("t", in: window)
        let content = try #require(window.contentView)
        let bar = try #require(content.subviews.compactMap { $0 as? TabBar }.first)
        #expect(bar.accessibilityRole() == .tabGroup)
        let tabs = try #require(bar.accessibilityTabs() as? [NSView])
        try #require(tabs.count == 2)
        #expect(tabs[0].isAccessibilityElement())
        #expect(tabs[0].accessibilityRole() == .radioButton)
        #expect(tabs[0].accessibilitySubrole() == .tabButtonSubrole)
        #expect(tabs[0].accessibilityLabel() == "~")
        #expect(tabs[0].accessibilityValue() as? Bool == false)
        #expect(!tabs[0].isAccessibilitySelected() && tabs[1].isAccessibilitySelected())
        #expect(tabs[0].accessibilityPerformPress())
        #expect(browser.activePane === original && window.firstResponder === original.table)
        #expect(tabs[0].isAccessibilitySelected() && !tabs[1].isAccessibilitySelected())
        #expect(tabs[0].accessibilityValue() as? Bool == true)
        let button = try closeButton(bar, at: 1)
        #expect((tabs[1].accessibilityChildren() as? [NSView])?.contains(button) == true)
        #expect(button.isAccessibilityElement())
        #expect(button.accessibilityRole() == .button)
        #expect(button.accessibilityLabel() == "~を閉じる")
        #expect(button.accessibilityPerformPress())
        try await waitFor { bar.tabViews.count == 1 }
        #expect(!bar.isHidden)
        #expect(browser.activePane === original)
    }
}

@Test @MainActor func newTabsStartInStandardOrderAndKeepEachPanesSortOrder() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let original = browser.activePane
        try sendEditorKeys("j", in: window)
        let file = try #require(original.previewEntry)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        original.reload()
        try await waitFor { !original.isLoading }
        try sendEditorKeys(",M", in: window)
        try #require(original.table.selectedRow == 34 && original.previewEntry?.path == file.path)

        try sendEditorKeys("t", in: window)
        let copy = browser.activePane
        try #require(copy !== original)
        try await waitFor { !copy.isLoading }
        #expect(copy.table.selectedRow == 1 && copy.previewEntry?.path == file.path)
        #expect(!(try status(copy)).contains("更新日時"))
        try sendEditorKeys(",mgT", in: window)
        #expect(browser.activePane === original && original.table.selectedRow == 34)
        #expect(try status(original).contains("更新日時の新しい順"))
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === copy && copy.table.selectedRow == 0)
        #expect(try status(copy).contains("更新日時の古い順"))
        try sendEditorKeys(",,", in: window)
        #expect(copy.table.selectedRow == 1 && original.table.selectedRow == 34)
    }
}

private let tabWindowFrame = NSRect(x: 0, y: 0, width: 1120, height: 700)

@MainActor private func checkTabFrames(_ browser: BrowserWindowController, in split: NSSplitView,
                                       divider: CGFloat?) throws {
    split.window?.contentView?.layoutSubtreeIfNeeded()
    let workspace = try #require(browser.activePane.workspace)
    let preview = browser.preview.view
    #expect(split.arrangedSubviews.first === workspace)
    guard let divider else {
        #expect(preview.superview == nil)
        #expect(workspace.frame == split.bounds)
        return
    }
    #expect(split.arrangedSubviews.last === preview)
    let x = divider + split.dividerThickness
    #expect(workspace.frame == NSRect(x: 0, y: 0, width: divider, height: split.bounds.height))
    #expect(preview.frame == NSRect(x: x, y: 0, width: split.bounds.width - x, height: split.bounds.height))
}

private enum TabPreviewWidth: CaseIterable {
    case standard, dragged, restored
}

@Test(arguments: TabPreviewWidth.allCases) @MainActor
private func tabFramesStayAlignedWhenOpeningSwitchingAndClosing(_ width: TabPreviewWidth) async throws {
    let defaults = MemoryDefaults()
    let saved = width == .restored ? 0.25 : nil
    if let saved { defaults.set(saved, forKey: BrowserWindowController.previewFractionKey) }
    try await withBrowser(defaults: defaults, startupVisibleFrame: tabWindowFrame) { browser, window in
        try #require(window.frame.size == tabWindowFrame.size)
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        if width == .dragged { split.setPosition(810.5, ofDividerAt: 0) }
        let available = split.bounds.width - split.dividerThickness
        let divider = split.arrangedSubviews[0].frame.width
        let expectedDivider = width == .dragged ? 810.5 : available * (1 - CGFloat(saved ?? 0.4))
        try #require(abs(divider - expectedDivider) <= 0.5)
        let height = split.frame.height
        for count in 1...4 {
            if count > 1 { try sendEditorKeys("t", in: window) }
            try #require(browser.panes.count == count)
            try checkTabFrames(browser, in: split, divider: divider)
            #expect(split.frame.height == height)
            try await waitFor { !browser.activePane.isLoading }
            try checkTabFrames(browser, in: split, divider: divider)
        }
        for pane in browser.panes {
            try sendEditorKeys("gt", in: window)
            #expect(browser.activePane === pane)
            try checkTabFrames(browser, in: split, divider: divider)
        }
        for count in (1...3).reversed() {
            try sendEditorKeys(":tabc\r", in: window)
            #expect(browser.panes.count == count)
            try checkTabFrames(browser, in: split, divider: divider)
            #expect(split.frame.height == height)
        }
        // 起動時の値を消し、終了時に丸める前の比率が書き戻されることを確かめる。
        defaults.set(nil, forKey: BrowserWindowController.previewFractionKey)
        let delegate = AppDelegate(browser: browser)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        let expected = width == .dragged ? Double((available - divider) / available) : saved
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) as? Double == expected)
    }
}

@Test @MainActor func tabsShareThePreviewFractionAndVisibility() async throws {
    try await withBrowser { browser, window in
        let preview = browser.preview.view
        let split = try #require(preview.superview as? NSSplitView)
        split.setPosition(0.7 * split.bounds.width, ofDividerAt: 0)
        let width = preview.frame.width
        try sendEditorKeys("t", in: window)
        #expect(abs(preview.frame.width - width) <= 1)
        try sendEditorKeys("Pgt", in: window)
        #expect(preview.window == nil && browser.activePane.workspace?.frame.width == split.bounds.width)
        try sendEditorKeys("Pgtq", in: window)
        #expect(preview.window === window && abs(preview.frame.width - width) <= 1)
    }
}

@Test @MainActor func tabFramesWhenPreviewIsHiddenByKey() async throws {
    try await withBrowser(startupVisibleFrame: tabWindowFrame) { browser, window in
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        split.setPosition(810, ofDividerAt: 0)
        for keys in ["P", "t", "t", "gt"] {
            try sendEditorKeys(keys, in: window)
            try checkTabFrames(browser, in: split, divider: nil)
        }
        #expect(browser.panes.count == 3 && browser.activePane === browser.panes.first)
        for keys in ["P", "gt", "q"] {
            try sendEditorKeys(keys, in: window)
            try checkTabFrames(browser, in: split, divider: 810)
        }
    }
}

@Test @MainActor func tabFramesWhenOnlyTheEditorHidesPreview() async throws {
    try await withBrowser(fixtureExtension: "txt", startupVisibleFrame: tabWindowFrame) { browser, window in
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        split.setPosition(810, ofDividerAt: 0)
        let editorPane = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { editorPane.fileEditor != nil }
        try checkTabFrames(browser, in: split, divider: nil)
        try sendEditorKeys(":tabnew\r", in: window)
        try checkTabFrames(browser, in: split, divider: 810)
        try sendEditorKeys("t", in: window)
        try #require(browser.panes.count == 3)
        let third = browser.activePane
        try checkTabFrames(browser, in: split, divider: 810)
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === editorPane)
        try checkTabFrames(browser, in: split, divider: nil)
        try sendEditorKeys("gT", in: window)
        #expect(browser.activePane === third)
        try checkTabFrames(browser, in: split, divider: 810)
    }
}

@Test @MainActor func tabFramesRespectPaneMinimumsWithoutChangingTheSharedFraction() async throws {
    let defaults = MemoryDefaults()
    try await withBrowser(defaults: defaults, startupVisibleFrame: tabWindowFrame) { browser, window in
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        try command("v", code: 9, in: window)
        let pair = try #require(browser.activePane.workspace)
        try #require(pair.panes.count == 2)
        try sendEditorKeys("t", in: window)
        let single = browser.activePane
        split.setPosition(560, ofDividerAt: 0)
        let available = split.bounds.width - split.dividerThickness
        let fraction = (available - 560) / available
        for width: CGFloat in [1120, 700, 1030, 1120] {
            resizeWindowAsUser(browser, window: window, to: NSRect(x: 0, y: 0, width: width, height: 580))
            let divider = ((width - split.dividerThickness) * (1 - fraction)).rounded()
            try checkTabFrames(browser, in: split, divider: divider)
            try sendEditorKeys("gT", in: window)
            #expect(browser.activePane.workspace === pair)
            try checkTabFrames(browser, in: split, divider: max(pair.arrangement.minimum.width, divider))
            try sendEditorKeys("gt", in: window)
            #expect(browser.activePane === single)
            try checkTabFrames(browser, in: split, divider: divider)
        }
        browser.saveWindowState()
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) as? Double == Double(fraction))
    }
}

@Test @MainActor func tabBarTracksTheActiveFolderAndKeepsSplitViewsAndSelection() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let content = try #require(window.contentView)
        let bar = try #require(content.subviews.compactMap { $0 as? TabBar }.first)
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        let minHeight = window.contentMinSize.height
        let height = split.frame.height
        try #require(!bar.isHidden && bar.tabViews.count == 1 && split.frame.maxY == bar.frame.minY)
        let left = browser.activePane
        let folder = URL(filePath: left.directoryPath).appending(component: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try command("v", code: 9, in: window)
        let right = browser.activePane
        let first = try #require(right.workspace)
        try await waitFor { !right.isLoading }
        try sendEditorKeys("vj", in: window)
        let cursor = right.previewEntry?.path
        let divider = try #require(first.arrangement.frames(in: first.bounds).dividers.values.first)
        divider.move(to: 245)
        first.needsLayout = true
        first.layoutSubtreeIfNeeded()
        let leftWidth = left.view.frame.width
        try sendEditorKeys("t", in: window)
        let copy = browser.activePane
        try #require(copy !== right && copy.workspace?.panes.count == 1)
        try await waitFor { !copy.isLoading }
        content.layoutSubtreeIfNeeded()
        #expect(copy.previewEntry?.path == cursor && first.window == nil)
        #expect(window.firstResponder === copy.table && !right.isActivePane)
        #expect(!bar.isHidden && bar.frame.height == 26 && bar.frame.minY == split.frame.maxY)
        #expect(window.contentMinSize.height == minHeight)
        #expect(split.frame.height == height)
        #expect(browser.preview.view.frame.height == split.bounds.height)
        copy.open(path: folder.path)
        try await waitFor { !copy.isLoading && copy.directoryPath == folder.path }
        content.layoutSubtreeIfNeeded()
        #expect(window.title == "docs")
        #expect(bar.tabViews.map { $0.accessibilityLabel() } == ["~", "docs"])
        try tabMouse(.leftMouseDown, bar, x: 20)
        try tabMouse(.leftMouseDragged, bar, x: 23)
        #expect(browser.activePane === copy)
        try tabMouse(.leftMouseUp, bar, x: 23)
        content.layoutSubtreeIfNeeded()
        try #require(browser.activePane === right && window.firstResponder === right.table)
        #expect(first.window === window && copy.view.window == nil && window.title == "~")
        #expect(left.view.frame.width == leftWidth && right.previewEntry?.path == cursor)
        #expect(try status(right).contains("選択モード　2件"))
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === copy && window.title == "docs")
        try send("o", code: 31, modifiers: .control, to: window)
        try await waitFor { !copy.isLoading && copy.directoryPath == left.directoryPath }
        try sendEditorKeys(":q\r", in: window)
        #expect(browser.activePane === right && bar.tabViews.count == 1 && split.frame.height == height)
        #expect(window.contentMinSize.height == minHeight)
    }
}

@Test @MainActor func tabAddButtonFollowsTheLastTabAndInsertsAfterTheActiveOne() async throws {
    let window = TabHoverWindow()
    try await withBrowser(window: window) { browser, _ in
        let bar = browser.tabBar
        let first = browser.activePane
        bar.layoutSubtreeIfNeeded()
        let add = try #require(bar.subviews.last as? NSButton)
        #expect(add.frame == NSRect(x: 132, y: 0, width: 30, height: 26))
        #expect(add.toolTip == "新しいタブ (⌘T)" && add.accessibilityLabel() == "新しいタブ")
        #expect(add.image != nil && !add.isBordered && add.contentTintColor == .secondaryLabelColor)
        window.simulatedKey = true
        window.pointer = bar.convert(NSPoint(x: 147, y: 13), to: nil)
        bar.updateButtonHover()
        #expect(add.contentTintColor == .labelColor)
        try tabMouse(.leftMouseDown, bar, x: 147)
        try tabMouse(.leftMouseUp, bar, x: 147)
        let second = browser.activePane
        try #require(browser.panes == [first, second] && second !== first)
        #expect(add.frame.minX == 264 && add.contentTintColor == .secondaryLabelColor)
        try tabMouse(.leftMouseDown, bar, x: 279)
        try tabMouse(.leftMouseDragged, bar, x: 10)
        try tabMouse(.leftMouseUp, bar, x: 10)
        #expect(browser.panes == [first, second] && browser.activePane === second)
        try sendEditorKeys("gt", in: window)
        #expect(add.accessibilityPerformPress())
        #expect(browser.panes == [first, browser.activePane, second] && bar.tabViews.count == 3)
    }
}

// NSEvent.mouseEvent では .otherMouseDown でもボタン番号が0になる。
private final class TabMouseEvent: NSEvent {
    var kind = NSEvent.EventType.otherMouseDown
    var point = NSPoint.zero
    var button = 2
    override var type: NSEvent.EventType { kind }
    override var locationInWindow: NSPoint { point }
    override var buttonNumber: Int { button }
}

@MainActor private func middleClick(_ bar: TabBar, x: CGFloat, releaseAt: CGFloat? = nil, button: Int = 2) throws {
    let window = try #require(bar.window)
    for kind in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
        let event = TabMouseEvent()
        event.kind = kind
        event.button = button
        event.point = bar.convert(NSPoint(x: kind == .otherMouseDown ? x : releaseAt ?? x, y: 13), to: nil)
        window.sendEvent(event)
    }
}

@Test @MainActor func middleClickClosesOnlyThePressedTabAndHidesTheLast() async throws {
    var hides = 0
    try await withBrowser(hide: { hides += 1 }) { browser, window in
        let bar = browser.tabBar
        let first = browser.activePane
        try sendEditorKeys("tt", in: window)
        let last = browser.activePane
        try middleClick(bar, x: 20, releaseAt: 150)
        try middleClick(bar, x: 20, releaseAt: 600)
        try middleClick(bar, x: 20, button: 3)
        try middleClick(bar, x: 410)
        #expect(browser.panes.count == 3 && browser.activePane === last)
        try middleClick(bar, x: 150, releaseAt: 210)
        #expect(browser.panes == [first, last] && browser.activePane === last)
        try middleClick(bar, x: 150)
        #expect(browser.panes == [first] && hides == 0)
        try middleClick(bar, x: 20)
        try clickClose(bar, at: 0)
        #expect(hides == 2 && browser.panes == [first])
    }
}

@Test @MainActor func closeButtonTracksOnlyItsOwnTabAndKeepsBackgroundFocus() async throws {
    try await withBrowser { browser, window in
        let bar = browser.tabBar
        let first = browser.activePane
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        let height = split.frame.height
        let minimum = window.contentMinSize.height
        try sendEditorKeys("t", in: window)
        let second = browser.activePane
        try sendEditorKeys("t", in: window)
        let third = browser.activePane
        let button = try closeButton(bar, at: 0)
        let x = button.convert(button.bounds, to: bar).midX
        try tabMouse(.leftMouseDown, bar, x: x)
        try tabMouse(.leftMouseDragged, bar, x: x + 250)
        try tabMouse(.leftMouseUp, bar, x: x + 250)
        #expect(browser.panes == [first, second, third] && browser.activePane === third)
        try clickClose(bar, at: 2)
        #expect(browser.panes == [first, second] && browser.activePane === second)
        try sendEditorKeys("iabc", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        try clickClose(bar, at: 0)
        #expect(browser.activePane === second && bar.tabViews.count == 1)
        #expect(window.firstResponder === field && field.string == "abc")
        #expect(split.frame.height == height && window.contentMinSize.height == minimum)
    }
}

@Test @MainActor func closingALeftTabKeepsSelectionAndNavigationInSync() async throws {
    try await withBrowser { browser, window in
        try sendEditorKeys("tttgT", in: window)
        let bar = browser.tabBar
        let panes = browser.panes
        try #require(panes.count == 4 && browser.activePane === panes[2])
        try clickClose(bar, at: 0)
        let tabs = try #require(bar.accessibilityTabs() as? [NSView])
        try #require(tabs.count == 3)
        @MainActor func checkSelection(_ index: Int) throws {
            #expect(browser.activePane === panes[index + 1])
            #expect(bar.accessibilityValue() as? NSView === tabs[index])
            for (i, tab) in tabs.enumerated() {
                let label = try #require(tab.subviews.first as? NSTextField)
                #expect(tab.isAccessibilitySelected() == (i == index))
                #expect(label.textColor == (i == index ? NSColor.labelColor : .secondaryLabelColor))
            }
        }
        try checkSelection(1)
        try sendEditorKeys("gt", in: window)
        try checkSelection(2)
        try sendEditorKeys("gTgT", in: window)
        try checkSelection(0)
    }
}

@MainActor final class TabHoverWindow: BrowserWindow {
    var pointer: NSPoint = .zero
    var simulatedKey = false
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    override var isKeyWindow: Bool { simulatedKey }
}

@Test @MainActor func tabCloseHoverFollowsPointerOnReuseLayoutHideAndKeyWindowLoss() async throws {
    let window = TabHoverWindow()
    try await withBrowser(window: window) { browser, _ in
        window.simulatedKey = true
        try sendEditorKeys("tt", in: window)
        let bar = browser.tabBar
        let button = try closeButton(bar, at: 0)
        let center = button.convert(NSPoint(x: 8, y: 8), to: nil)
        window.pointer = center
        let entered = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: center,
            modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        button.mouseEntered(with: entered)
        #expect(button.contentTintColor == .labelColor)
        try clickClose(bar, at: 0)
        #expect(try closeButton(bar, at: 0) === button)
        #expect(button.contentTintColor == .labelColor)

        window.pointer = NSPoint(x: center.x - 10, y: center.y)
        bar.update(titles: ["docs", "~"], selectedIndex: 1)
        #expect(button.contentTintColor == .secondaryLabelColor)
        window.pointer = center
        bar.update(titles: ["src", "~"], selectedIndex: 1)
        #expect(button.contentTintColor == .labelColor)

        // マウスは動かさず、名前の長さだけでボタンがマウスの下から外れ、元に戻る。
        bar.update(titles: [String(repeating: "フォルダ", count: 8), "~"], selectedIndex: 1)
        bar.layoutSubtreeIfNeeded()
        #expect(!button.bounds.contains(button.convert(center, from: nil)))
        #expect(button.contentTintColor == .secondaryLabelColor)
        bar.update(titles: ["~", "~"], selectedIndex: 1)
        bar.layoutSubtreeIfNeeded()
        #expect(button.contentTintColor == .labelColor)

        window.simulatedKey = false
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        #expect(button.contentTintColor == .secondaryLabelColor)
        bar.update(titles: ["~", "~"], selectedIndex: 1)
        bar.layoutSubtreeIfNeeded()
        #expect(button.contentTintColor == .secondaryLabelColor)
        window.simulatedKey = true
        browser.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        #expect(button.contentTintColor == .labelColor)
        bar.isHidden = true
        bar.needsLayout = true
        bar.layoutSubtreeIfNeeded()
        #expect(button.contentTintColor == .secondaryLabelColor)
    }
}

@Test @MainActor func draggingTabsCrossesCentersAndPreservesTheWorkspace() async throws {
    try await withBrowser(startupVisibleFrame: tabWindowFrame) { browser, window in
        let bar = browser.tabBar
        let split = try #require(browser.preview.view.superview as? NSSplitView)
        split.setPosition(810, ofDividerAt: 0)
        let left = browser.activePane
        try command("v", code: 9, in: window)
        let right = browser.activePane
        let pair = try #require(right.workspace)
        try await waitFor { !right.isLoading }
        try sendEditorKeys("vj", in: window)
        let cursor = right.previewEntry?.path
        let divider = try #require(pair.arrangement.frames(in: pair.bounds).dividers.values.first)
        divider.move(to: 260)
        pair.needsLayout = true
        pair.layoutSubtreeIfNeeded()
        let width = left.view.frame.width
        try sendEditorKeys("t", in: window)
        let second = browser.activePane
        try sendEditorKeys("t", in: window)
        let third = browser.activePane
        let grabbed = try #require(bar.subviews.first)
        try tabMouse(.leftMouseDown, bar, x: 20)
        try tabMouse(.leftMouseDragged, bar, x: 24)
        #expect(browser.activePane === right && grabbed.frame.minX == 4)
        try tabMouse(.leftMouseDragged, bar, x: 152)
        #expect(browser.panes.first?.workspace === pair)
        try tabMouse(.leftMouseDragged, bar, x: 153)
        #expect(browser.panes.first === second && grabbed.frame.minX == 133)
        try tabMouse(.leftMouseDragged, bar, x: 1300, y: -90)
        #expect(grabbed.frame.maxX == 396 && grabbed.frame.minY == 0)
        #expect(bar.subviews.last?.frame.minX == grabbed.frame.maxX)
        try tabMouse(.leftMouseUp, bar, x: 1300, y: -90)
        #expect(grabbed.frame.minX == 264 && browser.activePane === right)
        #expect(right.workspace === pair && left.view.frame.width == width && right.previewEntry?.path == cursor)
        #expect(try status(right).contains("選択モード　2件"))
        try checkTabFrames(browser, in: split, divider: 810)
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === second)
        try sendEditorKeys("gTgT", in: window)
        #expect(browser.activePane === third)
    }
}

@Test(arguments: [false, true]) @MainActor
func cancellingTabDragRestoresOrderAndIgnoresMouseUp(deactivate: Bool) async throws {
    try await withBrowser { browser, window in
        try sendEditorKeys("tt", in: window)
        let bar = browser.tabBar
        let order = browser.panes
        try tabMouse(.leftMouseDown, bar, x: 284)
        try tabMouse(.leftMouseDragged, bar, x: -10)
        #expect(browser.panes.first === order.last)
        if deactivate {
            AppDelegate(browser: browser).applicationDidResignActive(
                Notification(name: NSApplication.didResignActiveNotification, object: NSApp))
        } else {
            try send("\u{1b}", code: 53, to: window)
        }
        try tabMouse(.leftMouseUp, bar, x: 10)
        #expect(browser.panes == order && browser.activePane === order.last)
        #expect(bar.tabViews.map { $0.frame.minX } == [0, 132, 264])
    }
}

@Test @MainActor func escapingActiveTabDragPreservesSelectionAndPathInput() async throws {
    try await withBrowser { browser, window in
        try sendEditorKeys("tgt", in: window)
        let bar = browser.tabBar
        let order = browser.panes
        let pane = browser.activePane
        try #require(order.count == 2 && pane === order[0])
        @MainActor func dragAndCancel() throws {
            try tabMouse(.leftMouseDown, bar, x: 20)
            try tabMouse(.leftMouseDragged, bar, x: 180)
            #expect(browser.panes.last === pane)
            try send("\u{1b}", code: 53, to: window)
            try tabMouse(.leftMouseUp, bar, x: 180)
            #expect(browser.panes == order && browser.activePane === pane)
        }
        try sendEditorKeys("vj", in: window)
        let cursor = pane.previewEntry?.path
        try dragAndCancel()
        #expect(pane.previewEntry?.path == cursor)
        #expect(try status(pane).contains("選択モード　2件"))
        try sendEditorKeys("j", in: window)
        #expect(try status(pane).contains("選択モード　3件"))
        try sendEditorKeys("\u{1b}iabc", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(field.isFieldEditor && field.string == "abc")
        try dragAndCancel()
        #expect(window.firstResponder === field && pane.inputMode == .textEntry && field.string == "abc")
    }
}

@Test @MainActor func controlTabWrapsDuringLoadingAndSelection() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("vt", in: window)
        let second = browser.activePane
        try sendEditorKeys("t", in: window)
        let third = browser.activePane
        try #require(third.isLoading)
        let next = try editorKeyEvent("\t", .control, "\t", in: window)
        let previous = try editorKeyEvent("\t", [.control, .shift], "\u{19}", in: window)
        #expect(window.performKeyEquivalent(with: next))
        try #require(browser.activePane === first)
        try #require(try status(first).contains("選択モード　1件"))
        window.sendEvent(previous)
        #expect(browser.activePane === third)
        try send("\u{19}", code: 48, modifiers: [.control, .shift], isARepeat: true, to: window)
        #expect(browser.activePane === second)
        window.sendEvent(next)
        #expect(browser.activePane === third)
        for extra in [NSEvent.ModifierFlags.option, .command, .function] {
            try send("\t", code: 48, modifiers: [.control, extra], to: window)
            #expect(browser.activePane === third)
            try send("\u{19}", code: 48, modifiers: [.control, .shift, extra], to: window)
            #expect(browser.activePane === third)
        }
        for (key, character) in [("h", "\u{08}"), ("l", "\u{0c}")] {
            window.sendEvent(try editorKeyEvent(key, .control, character, in: window))
            #expect(browser.activePane === third)
        }
    }
}

@Test @MainActor func controlTabCancelsPanePrefixJumpAndListCommands() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        let next = try editorKeyEvent("\t", .control, "\t", in: window)
        let previous = try editorKeyEvent("\t", [.control, .shift], "\u{19}", in: window)
        try send("w", code: 13, modifiers: .control, to: window)
        try #require(second.awaitingPrefixKey)
        #expect(window.performKeyEquivalent(with: next))
        #expect(browser.activePane === first && !second.awaitingPrefixKey)
        try sendEditorKeys(":ta", in: window)
        try #require(first.awaitingPrefixKey)
        window.sendEvent(previous)
        #expect(browser.activePane === second && !first.awaitingPrefixKey)
        try sendEditorKeys("s", in: window)
        try #require(second.workspace?.isJumping == true)
        #expect(window.performKeyEquivalent(with: next))
        #expect(browser.activePane === first && second.workspace?.isJumping == false)
    }
}

@Test @MainActor func controlTabMovesFromNormalAndVisualModesAndClearsPendingKeys() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        try sendEditorKeys("\r", in: window)
        try await waitFor { second.fileEditor != nil }
        let editor = try #require(second.fileEditor)
        let next = try editorKeyEvent("\t", .control, "\t", in: window)
        let previous = try editorKeyEvent("\t", [.control, .shift], "\u{19}", in: window)
        try sendEditorKeys("g", in: window)
        try #require(editor.model.pending == "g")
        window.sendEvent(previous)
        #expect(browser.activePane === first && editor.model.pending.isEmpty)
        window.sendEvent(next)
        for (keys, mode) in [("vl", VimEditor.Mode.visual), ("V", .visualLine)] {
            try sendEditorKeys(keys, in: window)
            let selection = editor.model.selection
            let cursor = editor.model.cursor
            try #require(editor.model.mode == mode && selection.length > 1)
            window.sendEvent(next)
            #expect(browser.activePane === first)
            window.sendEvent(previous)
            #expect(browser.activePane === second && window.firstResponder === editor.textView)
            #expect(editor.model.mode == mode && editor.model.cursor == cursor)
            #expect(editor.model.selection == selection && editor.textView.selectedRange() == selection)
            try sendEditorKeys("\u{1b}", in: window)
        }
        try command("v", code: 9, in: window)
        let right = browser.activePane
        try #require(right !== second)
        try command("h", code: 4, in: window, control: true)
        #expect(browser.activePane === second)
        try command("l", code: 37, in: window, control: true)
        #expect(browser.activePane === right)
    }
}

@Test(arguments: ["d", "3", ":ta"]) @MainActor
func controlTabClearsPendingEditorKeysWhenSwitchingTabs(_ keys: String) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        try sendEditorKeys("\r", in: window)
        try await waitFor { second.fileEditor != nil }
        let model = try #require(second.fileEditor?.model)
        try sendEditorKeys(keys, in: window)
        try #require(model.mode == .normal && model.pending == keys)
        try send("\t", code: 48, modifiers: .control, to: window)
        #expect(browser.activePane === first)
        #expect(model.pending.isEmpty && model.text == "text")
    }
}

@Test(arguments: ["i", "z", "e", "f", "F", "gs", "/", "o"]) @MainActor
func controlTabCancelsListTextInputBeforeTheFieldEditorHandlesTab(_ key: String) async throws {
    let loader = GitStatusLoader(read: { _ in nil }, readChanges: { root in
        .success(.gitChanges(in: root, files: [("0.rtf", .modified)], status: .finished))
    })
    try await withBrowser(keyWindowCheck: { _ in true }, gitStatusLoader: loader) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        let pane = browser.activePane
        try await waitFor { !pane.isLoading }
        pane.grepCommand = "/usr/bin/true"
        try sendEditorKeys(key, in: window)
        await pane.gitChangesTask?.value
        try sendEditorKeys("abc", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(field.isFieldEditor && field.string == "abc")
        if key == "i" {
            window.sendEvent(try editorKeyEvent("h", .control, "\u{08}", in: window))
            #expect(browser.activePane === pane && field.string == "ab" && window.firstResponder === field)
        }
        let next = try editorKeyEvent("\t", .control, "\t", in: window)
        #expect(window.performKeyEquivalent(with: next))
        #expect(browser.activePane === first && pane.inputMode == .navigation)
        #expect(window.firstResponder === first.table)
    }
}

@Test @MainActor func controlTabCancelsPendingGitChangesWhenSwitchingTabs() async throws {
    let loader = GitStatusLoader(read: { _ in nil }, readChanges: { _ in .failure(.noWorktree) })
    try await withBrowser(gitStatusLoader: loader) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("tgs", in: window)
        let task = try #require(browser.activePane.gitChangesTask)
        try send("\t", code: 48, modifiers: .control, to: window)
        #expect(browser.activePane === first && task.isCancelled)
    }
}

@Test @MainActor func controlTabSwitchesWhileInsertingAndSearchingInTheEditor() async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        let pane = browser.activePane
        try await waitFor { !pane.isLoading }
        try sendEditorKeys("\r", in: window)
        try await waitFor { pane.fileEditor != nil }
        let editor = try #require(pane.fileEditor)
        try sendEditorKeys("iabc", in: window)
        try #require(window.firstResponder === editor.textView && editor.model.mode == .insert)
        let next = try editorKeyEvent("\t", .control, "\t", in: window)
        #expect(window.performKeyEquivalent(with: next))
        #expect(browser.activePane === first && editor.model.text == "abctext")
        try send("\u{19}", code: 48, modifiers: [.control, .shift], to: window)
        try #require(browser.activePane === pane && window.firstResponder === editor.textView)
        try sendEditorKeys("\u{1b}/text", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(field.isFieldEditor && editor.model.pending == "/text")
        window.sendEvent(next)
        #expect(browser.activePane === first && editor.model.searchInput == nil)
        #expect(editor.model.pending.isEmpty && editor.model.text == "abctext")
    }
}

@Test @MainActor func switchingWithOneTabKeepsTheCurrentInput() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let pane = browser.activePane
        try sendEditorKeys("igt", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        #expect(window.firstResponder === field && field.string == "gt" && pane.inputMode == .textEntry)
        for event in try [
            editorKeyEvent("]", [.command, .shift], "}", in: window),
            editorKeyEvent("[", [.command, .shift], "{", in: window),
            editorKeyEvent("\t", .control, "\t", in: window),
            editorKeyEvent("\t", [.control, .shift], "\u{19}", in: window),
        ] {
            #expect(window.performKeyEquivalent(with: event))
            #expect(window.firstResponder === field && field.string == "gt" && pane.inputMode == .textEntry)
        }
        try send("\u{1b}", code: 53, to: window)
        try sendEditorKeys("g", in: window)
        try send("\t", code: 48, modifiers: .control, to: window)
        try send("\u{19}", code: 48, modifiers: [.control, .shift], to: window)
        try sendEditorKeys("tgT", in: window)
        #expect(browser.activePane === pane && browser.panes.count == 1)
    }
}

@Test @MainActor func holdingCommandWClosesOnlyOneTab() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        try sendEditorKeys("tt", in: window)
        try #require(browser.panes.count == 3)
        let menu = TsuzuraApp.makeMainMenu()
        let file = try #require(menu.items.compactMap(\.submenu).first { $0.title == "ファイル" })
        let close = try #require(file.item(withTitle: "閉じる"))
        close.target = window
        for repeated in [false, true, true] {
            let event = try editorKeyEvent("w", .command, "w", isARepeat: repeated, in: window)
            if !window.performKeyEquivalent(with: event) { #expect(file.performKeyEquivalent(with: event)) }
            #expect(browser.panes.count == 2)
        }
        try sendEditorKeys("i", in: window)
        let repeatEvent = try editorKeyEvent("w", .command, "w", isARepeat: true, in: window)
        #expect(window.performKeyEquivalent(with: repeatEvent))
        #expect(browser.activePane.inputMode == .textEntry)
    }
}

@Test @MainActor func reopenTabsRestoresSplitsAndOriginalPositionsNewestFirst() async throws {
    try await withBrowser(startupVisibleFrame: roomyVisibleFrame, keyWindowCheck: { _ in true }) { browser, window in
        let key = try editorKeyEvent("t", [.command, .shift], "T", in: window)
        try sendEditorKeys("jj,M", in: window)
        try command("v", code: 9, in: window)
        try await waitFor { !browser.activePane.isLoading }
        try sendEditorKeys("jj.", in: window)
        try await waitFor { !browser.activePane.isLoading }
        let split = browser.workspace.saved
        try #require(split.activePane == 1)
        try sendEditorKeys("t", in: window)
        try await waitFor { !browser.activePane.isLoading }
        let middle = browser.activePane
        try sendEditorKeys("t", in: window)
        try await waitFor { !browser.activePane.isLoading }
        try sendEditorKeys("j", in: window)
        let last = browser.workspace.saved
        try clickClose(browser.tabBar, at: 0)
        try sendEditorKeys(":tabc\r", in: window)
        try #require(browser.panes == [middle])
        #expect(window.performKeyEquivalent(with: key))
        try await waitFor { !browser.activePane.isLoading }
        #expect(browser.workspace.saved == last && browser.panes.first === middle)
        let held = try editorKeyEvent("t", [.command, .shift], "T", isARepeat: true, in: window)
        #expect(window.performKeyEquivalent(with: held))
        #expect(browser.panes.count == 2)
        window.sendEvent(key)
        try await waitFor { browser.panes.count == 4 && browser.panes.allSatisfy { !$0.isLoading } }
        #expect(browser.workspace.saved == split && browser.panes[2] === middle)
        #expect(browser.panes.map(\.isActivePane) == [false, true, false, false])
        #expect(window.firstResponder === browser.activePane.table)
        try sendEditorKeys("iabc", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        #expect(window.performKeyEquivalent(with: key))
        #expect(window.firstResponder === field && field.string == "abc" && !browser.canReopenTab)
    }
}

@Test @MainActor func reopenEditorReadsCurrentFileAndKeepsOtherPaneFocused() async throws {
    try await withBrowser(fixtureExtension: "txt", startupVisibleFrame: roomyVisibleFrame) { browser, window in
        try sendEditorKeys("t", in: window)
        try await waitFor { !browser.activePane.isLoading }
        try sendEditorKeys("\r", in: window)
        try await waitFor { browser.activePane.fileEditor != nil }
        let file = try #require(browser.activePane.fileEditor?.displayURL)
        try sendEditorKeys("lli!\u{1b}", in: window)
        browser.handleTab(.close)
        #expect(!browser.canReopenTab && browser.activePane.editorDirty)
        try sendEditorKeys("u", in: window)
        let cursor = try #require(browser.activePane.fileEditor?.model.cursor)
        try command("v", code: 9, in: window)
        try sendEditorKeys(" o", in: window)
        try #require(browser.workspace.panes.count == 2)
        browser.handleTab(.close)
        try Data("updated".utf8).write(to: file)
        browser.handleTab(.reopen)
        try await waitFor { browser.workspace.panes.first?.fileEditor != nil }
        let editor = try #require(browser.workspace.panes.first?.fileEditor)
        #expect(editor.model.text == "updated" && editor.model.cursor == cursor)
        #expect(window.firstResponder === browser.activePane.table && !editor.active)
    }
}

@Test @MainActor func reopenGitTabReloadsTheWorktree() async throws {
    try await withBrowser { browser, window in
        _ = try repository(browser.activePane)
        let git = try await openGraph(browser, window)
        try sendEditorKeys("q", in: window)
        try #require(!browser.hasOtherTabs)
        browser.handleTab(.reopen)
        let restored = try #require(browser.activePane.gitView)
        try await waitFor { restored.graph != nil }
        #expect(restored !== git && restored.reader.root == git.reader.root)
        #expect(window.firstResponder === restored)
    }
}

@Test @MainActor func reopenConsecutiveEditorsRevealsCursorOnFirstDisplay() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let root = URL(filePath: browser.activePane.directoryPath, directoryHint: .isDirectory)
        let long = root.appending(component: "0.txt")
        try Data(String(repeating: "line\n", count: 600).utf8).write(to: long)
        for row in [0, 1] {
            browser.handleTab(.new)
            try await waitFor { !browser.activePane.isLoading }
            try sendEditorKeys(row == 0 ? "gg\r" : "ggj\r", in: window)
            try await waitFor { browser.activePane.fileEditor != nil }
            try sendEditorKeys("G", in: window)
            browser.handleTab(.close)
        }
        browser.handleTab(.reopen)
        let short = browser.activePane
        browser.handleTab(.reopen)
        let visible = browser.activePane
        await short.fileRead?.value
        await visible.fileRead?.value
        try #require(short.fileEditor != nil)
        let editor = try #require(visible.fileEditor)
        #expect(editor.model.row == 599)
        #expect(try #require(editor.textView.lineFragment(at: editor.model.cursor)).intersects(editor.textView.visibleRect))
        browser.handleTab(.close)
        browser.handleTab(.reopen)
        let background = browser.activePane
        browser.handleTab(.next)
        await background.fileRead?.value
        browser.handleTab(.previous)
        let restored = try #require(background.fileEditor)
        #expect(restored.model.row == 599 && window.firstResponder === restored.textView)
        #expect(try #require(restored.textView.lineFragment(at: restored.model.cursor)).intersects(restored.textView.visibleRect))
        restored.go(toLine: 3, recordingJump: false)
        browser.handleTab(.close)
        browser.handleTab(.reopen)
        let nearStart = browser.activePane
        browser.handleTab(.next)
        await nearStart.fileRead?.value
        browser.handleTab(.previous)
        let top = try #require(nearStart.fileEditor)
        #expect(top.model.row == 2 && top.textView.visibleRect.minY == 0)
    }
}

@Test @MainActor func reopenGitEditorSharesTheUnmodifiedListingDocument() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        _ = try repository(browser.activePane)
        let graph = try await openGraph(browser, window)
        let first = try #require(graph.graph?.commits.first { $0.parents.isEmpty }?.hash)
        try #require(graph.selectCommit(first, pin: .branch("refs/heads/main")))
        await graph.diffLoading?.value
        try sendEditorKeys("\r", in: window)
        await browser.activePane.fileRead?.value
        try #require(browser.activePane.fileEditor?.file.gitReader != nil)
        browser.handleTab(.close)
        try sendEditorKeys("\r", in: window)
        await browser.activePane.fileRead?.value
        let existing = try #require(browser.activePane.fileEditor)
        browser.handleTab(.reopen)
        await browser.activePane.fileRead?.value
        let editor = try #require(browser.activePane.fileEditor)
        #expect(editor.document === existing.document && editor.file.gitReader?.expectedBranch == "refs/heads/main")
    }
}

@Test @MainActor func reopenAfterEditorQuitFallsBackToListingForDeletedFile() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let root = try repository(browser.activePane)
        _ = try await openGraph(browser, window)
        let file = root.appending(component: "0.txt")
        browser.open(.edit(file.path, line: nil))
        try await waitFor { browser.activePane.fileEditor != nil }
        try sendEditorKeys(":q\r", in: window)
        try #require(browser.activePane.gitView != nil)
        browser.handleTab(.reopen)
        await browser.activePane.fileRead?.value
        #expect(browser.activePane.fileEditor?.displayURL.path == file.path)
        try sendEditorKeys(":q\r", in: window)
        try FileManager.default.removeItem(at: file)
        browser.handleTab(.reopen)
        await browser.activePane.fileRead?.value
        try await waitFor { !browser.activePane.isLoading }
        #expect(browser.activePane.fileEditor == nil && browser.activePane.directoryPath == root.path)
        #expect(browser.activePane.table.numberOfRows > 0)
    }
}

@Test @MainActor func reopenHistoryKeepsOnlyTwentyTabs() async throws {
    try await withBrowser { browser, _ in
        for _ in 0..<21 {
            browser.handleTab(.new)
            browser.handleTab(.close)
        }
        for _ in 0..<21 { browser.handleTab(.reopen) }
        #expect(browser.panes.count == 21 && !browser.canReopenTab)
    }
}

@Test @MainActor func closingATabReleasesItsWorkspaceAndPane() async throws {
    try await withBrowser { browser, window in
        try sendEditorKeys("t", in: window)
        try #require(browser.activePane.workspace != nil && browser.panes.count == 2)
        let released = { [weak pane = browser.activePane, weak workspace = browser.activePane.workspace] in
            pane == nil && workspace == nil
        }
        try sendEditorKeys(":tabc\r", in: window)
        try await waitFor(released)
    }
}

@Test @MainActor func backgroundReloadLeavesTheActiveTabAndPreviewAlone() async throws {
    let preview = PreviewController { RecordingPreviewView(frame: .zero, style: .compact) }
    try await withBrowser(preview: preview) { browser, window in
        let background = browser.activePane
        let root = URL(filePath: background.directoryPath, directoryHint: .isDirectory)
        try sendEditorKeys("t", in: window)
        let front = browser.activePane
        try await waitFor { !front.isLoading }
        try sendEditorKeys("j", in: window)
        try await waitFor { !preview.isUpdating }
        let quick = try #require(preview.view.subviews.compactMap { $0 as? RecordingPreviewView }.first)
        let item = try #require(quick.previewItem)
        try #require(item.previewItemURL?.lastPathComponent == "1.rtf")
        let count = quick.refreshCount
        try Data().write(to: root.appending(component: "new.rtf"))
        background.reload()
        try await waitFor { background.table.numberOfRows == 36 && !preview.isUpdating }
        #expect(background.previewEntry?.name == "0.rtf")
        #expect(browser.activePane === front && window.firstResponder === front.table)
        #expect(front.previewEntry?.name == "1.rtf" && front.table.numberOfRows == 35)
        #expect(quick.previewItem === item && quick.refreshCount == count)
    }
}

@Test @MainActor func numberedTabShortcutsKeepKeymapOpenUnlessSwitching() async throws {
    try await withBrowser(keyWindowCheck: { _ in true }) { browser, window in
        let host = try #require(window as? BrowserWindow)
        let first = browser.activePane
        try sendEditorKeys("t", in: window)
        try await waitFor { !browser.activePane.isLoading }
        try sendEditorKeys("g?", in: window)
        let keymap = try #require(host.keymap)
        for digit in ["2", "9", "5"] {
            #expect(window.performKeyEquivalent(with: try editorKeyEvent(digit, .command, digit, in: window)))
            #expect(host.keymap === keymap && browser.activePane !== first)
        }
        window.sendEvent(try editorKeyEvent("1", .command, "1", in: window))
        #expect(host.keymap == nil && browser.activePane === first)
    }
}

@Test @MainActor func numberedTabShortcutsLeaveInputAloneUnlessSwitching() async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let editor = try #require(first.fileEditor)
        try sendEditorKeys(":tabnew\r", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        try sendEditorKeys("iabc", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        for digit in ["2", "8", "9"] {
            #expect(window.performKeyEquivalent(with: try editorKeyEvent(digit, .command, digit, in: window)))
            #expect(window.firstResponder === field && field.string == "abc")
        }
        window.sendEvent(try editorKeyEvent("1", .command, "1", in: window))
        #expect(second.inputMode == .navigation && window.firstResponder === editor.textView)
        try sendEditorKeys("ix", in: window)
        #expect(window.performKeyEquivalent(with: try editorKeyEvent("9", .command, "9", in: window)))
        #expect(browser.activePane === second && first.editorDirty)
        try sendEditorKeys("tttttttt", in: window)
        try #require(browser.panes.count == 10)
        for number in 1...9 {
            window.sendEvent(try editorKeyEvent(String(number), .command, String(number), in: window))
            #expect(browser.activePane === browser.panes[number == 9 ? 9 : number - 1])
        }
    }
}

@Test @MainActor func tabShortcutsCancelInputAndCloseMenuLeavesTheLastTabIntact() async throws {
    var hides = 0
    try await withBrowser(keyWindowCheck: { _ in true }, hide: { hides += 1 }) { browser, window in
        let original = browser.activePane
        try sendEditorKeys("igt", in: window)
        let field = try #require(window.firstResponder as? NSTextView)
        #expect(field.string == "gt" && browser.panes.count == 1)
        let new = try editorKeyEvent("t", .command, "t", in: window)
        #expect(window.performKeyEquivalent(with: new))
        let second = browser.activePane
        #expect(second !== original && original.inputMode == .navigation)
        try sendEditorKeys("gT", in: window)
        #expect(browser.activePane === original)
        try sendEditorKeys("s", in: window)
        let next = try editorKeyEvent("]", [.command, .shift], "}", in: window)
        #expect(window.performKeyEquivalent(with: next))
        #expect(browser.activePane === second && original.workspace?.isJumping == false)
        let previous = try editorKeyEvent("[", [.command, .shift], "{", in: window)
        window.sendEvent(previous)
        #expect(browser.activePane === original)
        try #require(window.standardWindowButton(.closeButton)).performClick(nil)
        #expect(hides == 1 && browser.panes.count == 2)
        try command("s", code: 1, in: window)
        let close = try editorKeyEvent("w", .command, "w", in: window)
        try sendEditorKeys(":ta", in: window)
        #expect(window.performKeyEquivalent(with: close))
        #expect(!browser.activePane.awaitingPrefixKey && browser.panes.count == 3)
        let main = TsuzuraApp.makeMainMenu()
        let menu = try #require(main.items.compactMap(\.submenu).first { $0.title == "ファイル" })
        let item = try #require(menu.item(withTitle: "閉じる"))
        item.target = window
        #expect(!window.performKeyEquivalent(with: close))
        #expect(menu.performKeyEquivalent(with: close))
        #expect(browser.panes.count == 1 && browser.activePane === second && hides == 1)
        try sendEditorKeys(":tabc\r", in: window)
        #expect(hides == 1)
        menu.performActionForItem(at: menu.index(of: item))
        #expect(hides == 2 && browser.activePane === second)
    }
}

@Test(arguments: [false, true]) @MainActor
func editURLChecksUnsavedChangesAndNavigatesBeforeFocusingAnOpenEditor(inAnotherTab: Bool) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        try sendEditorKeys("j\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let editor = try #require(first.fileEditor)
        if inAnotherTab { try sendEditorKeys(":tabnew\r", in: window) }
        else { try command("v", code: 9, in: window) }
        let second = browser.activePane
        try #require(second !== first)
        let folder = URL(filePath: first.directoryPath).appending(component: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("other".utf8).write(to: folder.appending(component: "other.txt"))
        second.open(path: folder.path)
        try await waitFor { second.previewEntry?.name == "other.txt" && !second.isLoading }
        try sendEditorKeys("\r", in: window)
        try await waitFor { second.fileEditor != nil }
        try sendEditorKeys("x", in: window)
        try #require(second.editorDirty)

        let delegate = AppDelegate(browser: browser)
        var url = URLComponents(string: "tsuzura://edit")
        url?.queryItems = [URLQueryItem(name: "path", value: editor.file.url.path)]
        let request = try #require(url?.url)
        delegate.application(NSApp, open: [request])
        await second.externalOpenTask?.value
        #expect(browser.activePane === second && second.editorDirty && second.directoryPath == folder.path)
        #expect(try status(second).contains("編集中のファイルを先に保存してください"))

        try sendEditorKeys("ZQ", in: window)
        delegate.application(NSApp, open: [request])
        try await waitFor { browser.activePane === first }
        #expect(first.fileEditor === editor && window.firstResponder === editor.textView)
        #expect(second.directoryPath == first.directoryPath && second.previewEntry?.path == editor.file.url.path)
        #expect(second.fileEditor == nil)
    }
}

@Test @MainActor func tabsShareUnsavedEditorsFromTheListAndFocusThemFromEditURL() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, window in
        let first = browser.activePane
        try sendEditorKeys("j\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let editor = try #require(first.fileEditor)
        try sendEditorKeys("x:tabnew\r", in: window)
        let second = browser.activePane
        try #require(second !== first && first.editorDirty)
        try middleClick(browser.tabBar, x: 20)
        #expect(browser.activePane === second && browser.panes.count == 2 && first.editorDirty)
        #expect(try status(second).contains("ほかのペインに編集中のファイルがあります"))
        try sendEditorKeys(":ta", in: window)
        try clickClose(browser.tabBar, at: 0)
        #expect(browser.activePane === second && browser.panes.count == 2)
        #expect(try status(second).contains("ほかのペインに編集中のファイルがあります"))
        try await waitFor { !second.isLoading }
        #expect(second.previewEntry?.path == editor.file.url.path)
        #expect(browser.preview.view.window === window)
        try sendEditorKeys("\r", in: window)
        let other = try #require(second.fileEditor)
        #expect(browser.activePane === second && window.firstResponder === other.textView)
        #expect(other.textView.string == "ext" && second.editorDirty)
        let delegate = AppDelegate(browser: browser)
        delegate.runQuitAlert = { alert in
            #expect(alert.informativeText == editor.file.url.path)
            return .alertThirdButtonReturn
        }
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        try sendEditorKeys("u", in: window)
        #expect(editor.textView.string == "text" && !first.editorDirty && !second.editorDirty)
        try sendEditorKeys("x:q!\rgT", in: window)
        #expect(browser.activePane === first && window.firstResponder === editor.textView)
        #expect(browser.preview.view.window == nil && editor.model.text == "ext")
        try clickClose(browser.tabBar, at: 0)
        #expect(first.editorDirty && browser.panes.count == 2)
        #expect(try status(first).contains("編集中のファイルを先に保存してください"))
        try sendEditorKeys(":tabc\r", in: window)
        #expect(first.editorDirty && browser.panes.count == 2)
        #expect(try status(first).contains("編集中のファイルを先に保存してください"))
        try sendEditorKeys("gt", in: window)
        try #require(browser.activePane === second)
        var url = URLComponents(string: "tsuzura://edit")
        url?.queryItems = [URLQueryItem(name: "path", value: editor.file.url.path)]
        delegate.application(NSApp, open: [try #require(url?.url)])
        try await waitFor { browser.activePane === first }
        #expect(first.fileEditor === editor && window.firstResponder === editor.textView)
        let sibling = try #require(browser.workspace.openSplitPane(.columns))
        window.performClose(nil)
        #expect(browser.activePane === sibling && browser.panes.count == 3)
        #expect(try status(sibling).contains("ほかのペインに編集中のファイルがあります"))
        try sendEditorKeys("qgT", in: window)
        #expect(browser.activePane === second && browser.panes.count == 2)
        delegate.runQuitAlert = { _ in .alertThirdButtonReturn }
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        try sendEditorKeys("gtZQ:tabc\r", in: window)
        #expect(browser.panes.count == 1 && browser.activePane === second)
    }
}

@Test @MainActor func sharedEditorsFinishInsertBeforeEditingFromAnotherTab() async throws {
    try await withBrowser(fixtureExtension: "txt", keyWindowCheck: { _ in true }) { browser, window in
        let first = browser.activePane
        try sendEditorKeys("\r", in: window)
        try await waitFor { first.fileEditor != nil }
        let editor = try #require(first.fileEditor)
        try sendEditorKeys(":tabnew\r", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        try sendEditorKeys("gTiabc", in: window)
        try send("\t", code: 48, modifiers: .control, to: window)
        try sendEditorKeys("\r", in: window)
        let other = try #require(second.fileEditor)
        #expect(other.textView.string == "abctext" && editor.model.mode == .normal)
        try sendEditorKeys("A!", in: window)
        try send("\t", code: 48, modifiers: .control, to: window)
        #expect(browser.activePane === first && other.model.mode == .normal)
        #expect(editor.textView.string == "abctext!")
        try sendEditorKeys("u", in: window)
        #expect(other.textView.string == "abctext")
        try sendEditorKeys("u", in: window)
        #expect(other.textView.string == "text" && !first.editorDirty && !second.editorDirty)
    }
}

@Test @MainActor func tabsKeepOperatingPanesAndReloadTheOtherTab() async throws {
    try await withTrashBrowser { browser, window, _ in
        let original = browser.activePane
        try sendEditorKeys(":tabnew\r", in: window)
        let second = browser.activePane
        try await waitFor { !second.isLoading }
        try sendEditorKeys("ddq", in: window)
        try #require(second.isOperating && browser.activePane === second)
        try clickClose(browser.tabBar, at: 1)
        #expect(browser.activePane === second && browser.panes.count == 2)
        #expect(try status(second) == "ファイル操作中のペインは閉じられません")
        try sendEditorKeys(":tabc\r", in: window)
        window.performClose(nil)
        #expect(browser.panes.count == 2)
        try sendEditorKeys("gt", in: window)
        #expect(browser.activePane === original && original.operations.isOperating)
        try clickClose(browser.tabBar, at: 1)
        #expect(browser.activePane === original && browser.panes.count == 2)
        #expect(try status(original) == "ファイル操作中のペインは閉じられません")
        try await waitFor { original.table.numberOfRows == 34 && second.table.numberOfRows == 34 }
        try sendEditorKeys("u", in: window)
        try await waitFor { original.table.numberOfRows == 35 && second.table.numberOfRows == 35 }
        #expect(browser.activePane === original && window.firstResponder === original.table)
    }
}
