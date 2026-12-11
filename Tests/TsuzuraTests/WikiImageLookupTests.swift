import Foundation
import Testing
@testable import Tsuzura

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
    #expect(WikiImageLookup.searchRoot(from: notes, through: root) == nil)
    let missing = notes.appending(component: "a.svg")
    #expect(await WikiImageLookup(directory: notes).resolve(missing).path == missing.path)
    try fm.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
    try Data().write(to: notes.appending(component: ".git"))
    // マウントポイント自身もVaultになりうる。中にGitの作業ツリーがあってもVault相対で解決する。
    #expect(WikiImageLookup.searchRoot(from: notes, through: root)?.path == root.path)
    #expect(WikiImageLookup.searchRoot(from: notes, through: root, deadline: .now) == nil)
    let lookup = WikiImageLookup(directory: notes)
    #expect(await lookup.resolve(local).path == local.path)
    try fm.removeItem(at: local)
    #expect(await lookup.resolve(local).path == vault.path)
    try fm.removeItem(at: vault)
    let nearest = await lookup.resolve(local)
    #expect(nearest.resolvingSymlinksInPath().path == near.resolvingSymlinksInPath().path)
}

@Test func wikiImageIndexStopsAtEntryAndTimeLimitsAndSkipsSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    for name in ["a.svg", "b.svg"] { try Data().write(to: root.appending(component: name)) }
    #expect(WikiImageLookup.index(in: root, near: root, limit: 1).count == 1)
    #expect(WikiImageLookup.searchTimeLimit == .milliseconds(300))
    #expect(WikiImageLookup.index(in: root, near: root, deadline: .now).isEmpty)
    try fm.createSymbolicLink(at: root.appending(component: "linked.svg"), withDestinationURL: root.appending(component: "a.svg"))
    #expect(Set(WikiImageLookup.index(in: root, near: root).keys) == ["a.svg", "b.svg"])
    for index in 0..<5000 { try Data().write(to: root.appending(component: "\(index).svg")) }
    // 既定の件数上限だけを検証する。実行マシンの列挙速度で時間切れにならないようにする。
    try fm.removeItem(at: root.appending(component: "linked.svg"))
    #expect(WikiImageLookup.index(in: root, near: root, deadline: .now + .seconds(30)).count == 5000)
}
