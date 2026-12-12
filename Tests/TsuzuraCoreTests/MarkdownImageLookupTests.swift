import Foundation
import Testing
@testable import TsuzuraCore

@Test func wikiImageLookupUsesRelativeThenVaultPathsThenTheNearestName() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
    let notes = root.appending(path: "notes/sub")
    let local = notes.appending(path: "assets/a.svg")
    let vault = root.appending(path: "assets/a.svg")
    let near = notes.appending(path: "pictures/a.svg")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    for file in [local, vault, near, root.appending(path: "distant/folder/a.svg")] {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
    }
    #expect(MarkdownImageLookup.searchRoot(from: notes, through: root) == nil)
    let missing = notes.appending(component: "a.svg")
    #expect(await MarkdownImageLookup(directory: notes).resolve(missing, as: .wiki).path == missing.path)
    try fm.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
    try Data().write(to: notes.appending(component: ".git"))
    // マウントポイント自身もVaultになりうる。中にGitの作業ツリーがあってもVault相対で解決する。
    #expect(MarkdownImageLookup.searchRoot(from: notes, through: root)?.path == root.path)
    #expect(MarkdownImageLookup.searchRoot(from: notes, through: root, deadline: .now) == nil)
    let lookup = MarkdownImageLookup(directory: notes)
    #expect(await lookup.resolve(local, as: .wiki).path == local.path)
    try fm.removeItem(at: local)
    #expect(await lookup.resolve(local, as: .wiki).path == vault.path)
    try fm.removeItem(at: vault)
    let nearest = await lookup.resolve(local, as: .wiki)
    #expect(nearest.resolvingSymlinksInPath().path == near.resolvingSymlinksInPath().path)
}

@Test func wikiImageIndexStopsAtEntryAndTimeLimitsAndSkipsSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    for name in ["a.svg", "b.svg"] { try Data().write(to: root.appending(component: name)) }
    #expect(MarkdownImageLookup.index(in: root, near: root, limit: 1).count == 1)
    #expect(MarkdownImageLookup.searchTimeLimit == .milliseconds(300))
    #expect(MarkdownImageLookup.index(in: root, near: root, deadline: .now).isEmpty)
    try fm.createSymbolicLink(at: root.appending(component: "linked.svg"), withDestinationURL: root.appending(component: "a.svg"))
    #expect(Set(MarkdownImageLookup.index(in: root, near: root).keys) == ["a.svg", "b.svg"])
    for index in 0..<5000 { try Data().write(to: root.appending(component: "\(index).svg")) }
    // 既定の件数上限だけを検証する。実行マシンの列挙速度で時間切れにならないようにする。
    try fm.removeItem(at: root.appending(component: "linked.svg"))
    #expect(MarkdownImageLookup.index(in: root, near: root, deadline: .now + .seconds(30)).count == 5000)
}

@Test func siteImageLookupRanksBySuffixThenDistanceThenUTF8Path() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
    let notes = root.appending(path: "docs/notes")
    let near = notes.appending(component: "a.svg")
    let winner = root.appending(path: "docs/A/diagrams/a.svg")
    let candidates = [near, winner, root.appending(path: "docs/B/diagrams/a.svg"),
                      root.appending(path: "C/deeper/diagrams/a.svg")]
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try Data().write(to: root.appending(component: ".git"))
    for url in candidates {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }
    let lookup = MarkdownImageLookup(directory: notes)
    let linked = notes.appending(path: "diagrams/a.svg")
    try fm.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: linked, withDestinationURL: near)
    let site = URL(filePath: "/site/diagrams/a.svg")
    #expect(await lookup.resolve(site, as: .site).resolvingSymlinksInPath() == winner.resolvingSymlinksInPath())
    #expect(await lookup.resolve(URL(filePath: "/site/a.svg"), as: .site).resolvingSymlinksInPath() == near.resolvingSymlinksInPath())
    #expect(await lookup.resolve(candidates[2], as: .site) == candidates[2])
    // 新しく列挙すれば見つかるファイルも、同じ描画では拾わない。
    try Data().write(to: notes.appending(component: "later.svg"))
    let missing = URL(filePath: "/site/later.svg")
    #expect(await lookup.resolve(missing, as: .site) == missing)
}
