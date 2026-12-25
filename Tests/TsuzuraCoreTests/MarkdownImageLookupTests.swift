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
    // エディターの gf と違い、パスで直接書いた隠しファイルも表示し、`.obsidian` という通常ファイルもルートの印にする。
    let hidden = root.appending(path: ".hidden/b.svg")
    try fm.createDirectory(at: hidden.deletingLastPathComponent(), withIntermediateDirectories: false)
    try Data().write(to: hidden)
    #expect(await lookup.resolve(notes.appending(path: ".hidden/b.svg"), as: .wiki).path == hidden.path)
    try Data().write(to: notes.appending(component: ".obsidian"))
    #expect(MarkdownImageLookup.searchRoot(from: notes, through: root)?.path == notes.path)
}

@Test func wikiImageIndexStopsAtEntryAndTimeLimitsAndSkipsSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    for name in ["a.svg", "b.svg"] { try Data().write(to: root.appending(component: name)) }
    #expect(MarkdownImageLookup.index(in: root, near: root, limit: 1).names.count == 1)
    #expect(MarkdownImageLookup.searchTimeLimit == .milliseconds(300))
    #expect(MarkdownImageLookup.index(in: root, near: root, deadline: .now).names.isEmpty)
    try fm.createSymbolicLink(at: root.appending(component: "linked.svg"), withDestinationURL: root.appending(component: "a.svg"))
    #expect(Set(MarkdownImageLookup.index(in: root, near: root).names.keys) == ["a.svg", "b.svg"])
    // 打ち切ったかどうかを、すべて列挙できたときと区別する。
    #expect(MarkdownImageLookup.index(in: root, near: root, deadline: .now + .seconds(30)).isComplete)
    #expect(!MarkdownImageLookup.index(in: root, near: root, limit: 1).isComplete)
    #expect(!MarkdownImageLookup.index(in: root, near: root, deadline: .now).isComplete)
    #expect(!MarkdownImageLookup.index(in: root, near: root, isCancelled: { true }).isComplete)
    for index in 0..<5000 { try Data().write(to: root.appending(component: "\(index).svg")) }
    // 既定の件数上限だけを検証する。実行マシンの列挙速度で時間切れにならないようにする。
    try fm.removeItem(at: root.appending(component: "linked.svg"))
    #expect(MarkdownImageLookup.index(in: root, near: root, deadline: .now + .seconds(30)).names.count == 5000)
}

/// `FileManager` で列挙した見本。索引に入る項目と距離を、`getattrlistbulk` の列挙と照らす。
private func fileManagerIndex(in root: URL, near directory: URL, limit: Int = .max) -> [String] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isVolumeKey]
    let from = directory.pathComponents.dropFirst(root.pathComponents.count)
    var folders = [(url: root, depth: 0)], next = 0, remaining = limit, found: [String] = []
    while next < folders.count, remaining > 0 {
        let folder = folders[next]
        next += 1
        guard let entries = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: Array(keys),
                                                           options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { continue }
        while remaining > 0, let url = entries.nextObject() as? URL {
            remaining -= 1
            guard let flags = try? url.resourceValues(forKeys: keys), flags.isVolume == false, flags.isSymbolicLink == false else { continue }
            if flags.isDirectory == true && flags.isPackage == false {
                folders.append((url, folder.depth + 1))
            } else if flags.isRegularFile == true {
                let path = url.pathComponents.suffix(folder.depth + 1)
                let common = zip(from, path.dropLast()).prefix(while: ==).count
                found.append("\(from.count + folder.depth - 2 * common) \(path.joined(separator: "/"))")
            }
        }
    }
    return found.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
}

/// 正規化の違いも区別できるよう、パスはバイトで比べる。
private func bytes(_ lines: [String]) -> [[UInt8]] { lines.map { Array($0.utf8) } }

private func indexedPaths(in root: URL, near directory: URL, limit: Int = .max) -> [String] {
    MarkdownImageLookup.index(in: root, near: directory, limit: limit, deadline: .now + .seconds(30)).names.values.joined()
        .map { "\($0.distance) \($0.relativePath.joined(separator: "/"))" }
        .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
}

@Test func markdownIndexMatchesTheFileManagerEnumeration() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString)
    let locked = root.appending(path: "locked"), listOnly = root.appending(path: "listOnly")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        for folder in [locked, listOnly] { chmod(folder.path, 0o755) }
        try? fm.removeItem(at: root)
    }
    let composed = "が.png", decomposed = composed.decomposedStringWithCanonicalMapping
    try #require(Array(composed.utf8) != Array(decomposed.utf8))
    let paths = [
        "notes/sub/a.png", "notes/a.png", "other/A.PNG", "other/deep/a.png",
        ".dot.png", ".dotFolder/a.png", "flagged.png", "flaggedFolder/a.png", "invisible.png",
        "Sample.app/Contents/a.png", "Sample.bundle/a.png", "SampleBit/a.png", "plain.folder/a.png", "locked/a.png", "listOnly/a.png",
        "composed/" + composed, "decomposed/" + decomposed, decomposed.replacingOccurrences(of: ".png", with: "") + "/a.png",
        "a b/#%25?.png", "colon:name.png", "空/絵文字👩🏽‍💻.png",
    ]
    for path in paths {
        let file = root.appending(path: path, directoryHint: .notDirectory)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
    }
    for name in ["flagged.png", "flaggedFolder"] { try #require(chflags(root.appending(path: name).path, UInt32(UF_HIDDEN)) == 0) }
    // Finderの「不可視」の印と、拡張子の無いフォルダをパッケージにする「バンドル」の印。
    for (name, flag) in [("invisible.png", UInt8(0x40)), ("SampleBit", 0x20)] {
        var finderInfo = [UInt8](repeating: 0, count: 32)
        finderInfo[8] = flag
        try #require(setxattr(root.appending(path: name).path, "com.apple.FinderInfo", finderInfo, 32, 0, 0) == 0)
    }
    try fm.createSymbolicLink(at: root.appending(path: "linked.png"), withDestinationURL: root.appending(path: "notes/a.png"))
    try fm.createSymbolicLink(at: root.appending(path: "linkedFolder"), withDestinationURL: root.appending(path: "notes"))
    try fm.createSymbolicLink(at: root.appending(path: "broken.png"), withDestinationURL: root.appending(path: "none"))
    try #require(mkfifo(root.appending(path: "pipe.png").path, 0o600) == 0)
    try #require(chmod(locked.path, 0) == 0 && chmod(listOnly.path, 0o444) == 0)

    let notes = root.appending(path: "notes/sub")
    let expected = fileManagerIndex(in: root, near: notes)
    #expect(bytes(indexedPaths(in: root, near: notes)) == bytes(expected))
    // 見本そのものが、除くべき項目を除き、残すべき項目を残している。
    #expect(expected.contains("0 notes/sub/a.png") && expected.contains("1 notes/a.png") && expected.contains("4 other/deep/a.png"))
    #expect(expected.contains("3 plain.folder/a.png") && expected.contains("3 other/A.PNG"))
    for name in ["dot", "flagged", "invisible", "Sample", "linked", "broken", "pipe", "locked"] {
        #expect(!expected.contains { $0.contains(name) }, "\(name)")
    }
    // 途中で打ち切るときに拾う項目も同じ。
    for limit in 1...30 {
        #expect(bytes(indexedPaths(in: root, near: notes, limit: limit)) == bytes(fileManagerIndex(in: root, near: notes, limit: limit)),
                "\(limit)")
    }
    // ルート自身がシンボリックリンクのときと、読めないとき。
    let alias = root.appending(path: "linkedFolder")
    #expect(bytes(indexedPaths(in: alias, near: alias)) == bytes(fileManagerIndex(in: alias, near: alias)))
    #expect(indexedPaths(in: locked, near: locked).isEmpty && fileManagerIndex(in: locked, near: locked).isEmpty)

    // プレビューの画像として引く。名前の正規化の違いは同じ、大文字と小文字は別の名前として扱う。
    try fm.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
    let lookup = MarkdownImageLookup(directory: root.appending(path: "空"))
    func resolved(_ name: String) async -> String {
        await lookup.resolve(root.appending(path: "空/" + name), as: .wiki).resolvingSymlinksInPath().path
    }
    let folder = root.resolvingSymlinksInPath().path
    #expect(await resolved(composed) == folder + "/composed/" + composed)
    #expect(await resolved(decomposed) == folder + "/composed/" + composed)
    #expect(await resolved("A.PNG") == folder + "/other/A.PNG")
    #expect(await resolved("a.PNG") == folder + "/空/a.PNG")
    #expect(await resolved("flagged.png") == folder + "/flagged.png")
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
