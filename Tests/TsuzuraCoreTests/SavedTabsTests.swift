import CoreGraphics
import Foundation
import Testing
@testable import TsuzuraCore

private let home = URL(filePath: "/Users/test", directoryHint: .isDirectory)

private func pane(_ path: String) -> PaneTree<SavedTabs.Pane> { .pane(.init(path: path)) }

private let nested = PaneTree.split(
    axis: .columns, fraction: 0.1 + 0.2,
    first: .pane(SavedTabs.Pane(path: "/左", cursorPath: "/左/e\u{0301}.txt", sortOrder: .oldestFirst, showsHiddenFiles: false)),
    second: .split(axis: .rows, fraction: 0.875, first: pane("/右上"),
                   second: .split(axis: .columns, fraction: 1.0 / 3, first: pane("/右下/1"), second: pane("/右下/2"))))

private let saved = SavedTabs(tabs: [
    .init(layout: pane("/"), activePane: 0), .init(layout: nested, activePane: 2), .init(layout: pane("/tmp"), activePane: 0),
], selectedTab: 1)

@Test func tabsAndNestedSplitsSurviveARoundTrip() throws {
    guard case .tabs(let restored) = SavedTabs.read(try #require(saved.encoded())) else { Issue.record("読めない"); return }
    #expect(restored == saved)
    let path = try #require(restored.tabs[1].layout.panes[0].cursorPath)
    #expect(path.utf8.elementsEqual("/左/e\u{0301}.txt".utf8))

    let ids = nested.map { _ in UUID() }
    let layout = PaneLayout(tree: ids, active: ids.panes[2])
    #expect(layout.tree == ids && layout.panes == ids.panes && layout.active == ids.panes[2])
    let bounds = CGRect(x: 0, y: 0, width: 1605, height: 1005)
    let frames = layout.frames(in: bounds).panes
    #expect(frames[ids.panes[0]]?.width == 480)
    // 片寄った比率は、最小の高さで止めて表示しても、元の値を保つ。
    #expect(frames[ids.panes[2]]?.height == 140 && layout.tree == ids)
}

@Test func damagedSavesAreToldApartFromNewerOnes() throws {
    let valid = String(decoding: try #require(saved.encoded()), as: UTF8.self)
    func replacing(_ old: String, _ new: String) throws -> Data {
        try #require(valid.contains(old), "\(old)")
        return Data(valid.replacingOccurrences(of: old, with: new).utf8)
    }
    let deep = String(repeating: "[", count: 100_000)
    let broken = [
        Data(), Data("tabs".utf8), Data(valid.utf8.dropLast(10)), Data(deep.utf8), Data("{\"version\":1,\"tabs\":[],\"selectedTab\":0}".utf8),
        try replacing("\"version\":1", "\"version\":0"), try replacing("\"version\":1", "\"format\":1"),
        try replacing("\"selectedTab\":1", "\"selectedTab\":3"), try replacing("\"selectedTab\":1", "\"selectedTab\":-1"),
        try replacing("\"activePane\":2", "\"activePane\":4"), try replacing("\"fraction\":0.875", "\"fraction\":1.5"),
        try replacing("\"fraction\":0.875", "\"fraction\":-0.5"), try replacing("\"fraction\":0.875", "\"fraction\":1e999"),
        try replacing("rows", "diagonal"), try replacing("oldestFirst", "largestFirst"),
        try replacing("\\/tmp", "tmp"), try replacing("\\/tmp", "\\/tmp\\u0000"),
    ]
    for data in broken {
        #expect(SavedTabs.read(data) == .unreadable, "\(String(decoding: data.prefix(200), as: UTF8.self))")
    }
    // 新しい版は、いまの形で読めなくても見分ける。
    for newer in [try replacing("\"version\":1", "\"version\":2"), Data("{\"version\":99,\"windows\":{}}".utf8)] {
        #expect(SavedTabs.read(newer) == .newerVersion)
    }
}

@Test func savesOverTheLimitsAreNeitherWrittenNorRead() throws {
    func tabs(_ count: Int, _ layout: PaneTree<SavedTabs.Pane>) -> SavedTabs {
        SavedTabs(tabs: Array(repeating: .init(layout: layout, activePane: 0), count: count), selectedTab: 0)
    }
    func deep(_ depth: Int) -> PaneTree<SavedTabs.Pane> {
        (0..<depth).reduce(pane("/")) { tree, index in
            .split(axis: index % 5 < 2 ? .columns : .rows, fraction: 0.5, first: pane("/"), second: tree)
        }
    }
    func line(_ axis: SplitAxis, _ count: Int) -> PaneTree<SavedTabs.Pane> {
        (1..<count).reduce(pane("/")) { tree, _ in .split(axis: axis, fraction: 0.5, first: pane("/"), second: tree) }
    }
    let half = PaneTree.split(axis: .rows, fraction: 0.5, first: pane("/"), second: pane("/"))
    // 1つのタブの分割は、最小の大きさで並べて幅も高さも10,000 ptまで。
    for allowed in [tabs(500, half), tabs(1, deep(100)), tabs(1, line(.columns, 46)), tabs(1, line(.rows, 69))] {
        #expect(SavedTabs.read(try #require(allowed.encoded())) == .tabs(allowed))
    }
    let refused = [tabs(501, pane("/")), tabs(334, deep(2)), tabs(1, deep(101)), tabs(1, deep(200)),
                   tabs(1, line(.columns, 47)), tabs(1, line(.rows, 70))]
    for refused in refused {
        #expect(refused.encoded() == nil)
        #expect(SavedTabs.read(try JSONEncoder().encode(refused)) == .unreadable)
    }
    // 大きすぎる保存は、新しい版かどうかを見分けられないので、壊れた保存と区別する。
    let long = tabs(1, pane("/" + String(repeating: "a", count: 4 << 20)))
    #expect(long.encoded() == nil)
    #expect(SavedTabs.read(try JSONEncoder().encode(long)) != .unreadable)

    // 必須の項目がそろった深い分割でも、JSONを読む再帰で落ちない。
    func json(depth: Int) -> Data {
        let leaf = "{\"pane\":{\"_0\":{\"path\":\"/\",\"sortOrder\":\"standard\",\"showsHiddenFiles\":true}}}"
        let node = "{\"split\":{\"axis\":\"rows\",\"fraction\":0.5,\"first\":" + leaf + ",\"second\":"
        return Data(("{\"version\":1,\"selectedTab\":0,\"tabs\":[{\"activePane\":0,\"layout\":" + String(repeating: node, count: depth)
            + leaf + String(repeating: "}}", count: depth) + "}]}").utf8)
    }
    #expect(SavedTabs.read(json(depth: 3)) == .tabs(tabs(1, line(.rows, 4))))
    let deepest = json(depth: 20_000)
    #expect(deepest.count < 4 << 20 && SavedTabs.read(deepest) == .unreadable)
}

@Test(arguments: [(nil, "/Users/test"), ("relative", "/Users/test"), ("", "/Users/test"), ("/work", "/work")])
func theLastDirectoryOpensAsASinglePane(path: String?, expected: String) {
    let restored = SavedTabs.single(lastDirectoryPath: path, home: home)
    #expect(restored == SavedTabs(tabs: [.init(layout: pane(expected), activePane: 0)], selectedTab: 0))
}
