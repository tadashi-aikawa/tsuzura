import Foundation
import Testing
@testable import TsuzuraCore

/// `‸` の位置をカーソルにして読む。
private func wiki(_ marked: String) throws -> EditorWikiLink? {
    let cursor = try #require(marked.firstIndex(of: "‸"))
    var line = marked
    line.remove(at: cursor)
    return EditorWikiLink(in: line, at: cursor.utf16Offset(in: marked))
}

/// 一時フォルダをVaultにして、書いた相対パスのファイルを作る。
private func withVault(_ paths: [String], isVault: Bool = true, _ body: (URL) async throws -> Void) async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(component: UUID().uuidString).appending(component: "vault")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root.deletingLastPathComponent()) }
    if isVault { try fm.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false) }
    for path in paths {
        let file = root.appending(path: path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
    }
    try await body(root)
}

/// 見つかったファイルか候補を、Vaultのルートからの相対パスで表す。gF で読んだ行番号は後ろに付ける。
private func find(_ link: String, from path: String, in vault: URL, readsLine: Bool = false) async throws -> [String] {
    let link = try #require(EditorWikiLink(in: "[[\(link)]]", at: 2, readsLine: readsLine))
    switch await link.find(from: vault.appending(path: path), timeLimit: .seconds(30)) {
    case .source?: return ["source"]
    case .found(let matches)?:
        let paths = matches.candidates(matching: "").map(\.displayPath)
        #expect(matches.only?.path == (paths.count == 1 ? vault.appending(path: paths[0]).path : nil))
        return paths + (matches.line.map { ["line \($0)"] } ?? [])
    case .undecidedVault?: return ["undecided"]
    case .missing?: return ["missing"]
    case .outsideVault?: return ["outside"]
    case .incomplete?: return ["incomplete"]
    case nil: return ["no vault"]
    }
}

@Test(arguments: [
    ("[[ノ‸ート]]", "ノート", []),
    ("詳細: ‸[[ノート|別名]]", "ノート", []),
    ("[[ノート|別‸名]]", "ノート", []),
    ("[[ノート#見出し‸]]", "ノート", ["見出し"]),
    ("[[ノート#見出し|別名]‸]", "ノート", ["見出し"]),
    ("[[フォルダ/ノ‸ート]]", "フォルダ/ノート", []),
    ("![[埋め‸込み.webp|300]]", "埋め込み.webp", []),
    ("| [[ノート\\|別‸名]] |", "ノート", []),
    ("[[a]] [[ b ‸]] [[c]]", "b", []),
    ("[[ノート#親#子‸]]", "ノート", ["親", "子"]),
    ("[[#見出‸し]]", "", ["見出し"]),
    ("👩🏽‍💻 [[ノ‸ート]]", "ノート", []),
] as [(String, String, [String])])
func wikiLinksAreReadAroundTheCursor(_ marked: String, _ path: String, _ headings: [String]) throws {
    let link = try #require(try wiki(marked))
    #expect(link.path == path && link.headings == headings)
}

@Test(arguments: ["‸詳細: [[ノート]]", "[[ノート]]‸。", "‸![[a.webp]]", "[‸[ノート]", "[[‸]]", "[[ ‸ ]]", "[ノ‸ート](a.md)", "[[‸#]]"])
func wikiLinksAreNotReadOutsideTheBrackets(_ marked: String) throws {
    #expect(try wiki(marked) == nil)
}

@Test func onlyTheFKeysReadWikiLinks() throws {
    let editor = VimEditor("x [[a.md|b]] c.md")
    // `[[` の外では、これまでどおり同じ行の右にあるパスを使う。
    _ = editor.key("g")
    #expect(editor.key("f") == .openLink(.paths(["x"]), externally: false))
    for key in "ww" { _ = editor.key(key) }
    let link = try #require(try wiki("[[‸a.md|b]]"))
    let linkWithLine = try #require(EditorWikiLink(in: "[[a.md|b]]", at: 2, readsLine: true))
    for (key, link) in [("f", link), ("F", linkWithLine)] as [(Character, EditorWikiLink)] {
        _ = editor.key("g")
        #expect(editor.key(key) == .openLink(.wiki(link, otherwise: .paths(["a.md"])), externally: false))
    }
    _ = editor.key("g")
    #expect(editor.key("x") == .openLink(.paths(["a.md"]), externally: true))
    // 右クリックメニューは、カーソルの上だけを読む。`[` の上では、右にある `a.md` をパスとして使わない。
    #expect(editor.link(underCursorOnly: true, readsWiki: true) == .wiki(link, otherwise: .paths(["a.md"])))
    _ = editor.key("h")
    #expect(editor.link(underCursorOnly: true, readsWiki: true) == .wiki(link, otherwise: .paths([])))
    // 範囲選択では、選択した文字列をそのまま使う。
    for key in "vl" { _ = editor.key(key) }
    #expect(editor.link(readsWiki: true) == .paths(["[a"]))
}

@Test func wikiLinksFindFilesInTheVault() async throws {
    let files = ["index.md", "notes/日報.md", "notes/2026.07.md", "notes/Mixed Case.md", "projects/plan.md", "archive/projects/plan.md",
                 "archive/old/only.md", "images/face.webp", "same.md", "notes/same.md", "archive/same.md", "bare", ".hidden/secret.md",
                 "notes/ガイド.md"]
    let decomposed = "ガイド".decomposedStringWithCanonicalMapping
    try #require(Array(decomposed.utf8) != Array("ガイド".utf8))
    try await withVault(files) { vault in
        for (link, expected) in [
            ("日報", ["notes/日報.md"]),
            ("日報.md", ["notes/日報.md"]),
            // 正規化と大文字小文字の違いは同じ名前とみなす。
            ("ガイド", ["notes/ガイド.md"]),
            (decomposed, ["notes/ガイド.md"]),
            ("notes/" + decomposed, ["notes/ガイド.md"]),
            ("mixed case", ["notes/Mixed Case.md"]),
            ("2026.07", ["notes/2026.07.md"]),
            ("face.webp", ["images/face.webp"]),
            ("face", ["missing"]),
            ("bare", ["missing"]),
            ("secret", ["missing"]),
            ("old/only", ["archive/old/only.md"]),
            ("wrong/only", ["missing"]),
            // ルートからのパスがそのまま合えば、末尾だけが合うほかのファイルとは迷わない。
            ("projects/plan", ["projects/plan.md"]),
            ("plan", ["projects/plan.md", "archive/projects/plan.md"]),
            // 編集中のファイルに近くても、黙って選ばない。
            ("same", ["notes/same.md", "same.md", "archive/same.md"]),
            ("/same", ["same.md"]),
            ("./same", ["notes/same.md"]),
            ("../same", ["same.md"]),
            ("../archive/same", ["archive/same.md"]),
            ("../missing", ["missing"]),
            ("../../same", ["outside"]),
            ("../../vault/same", ["outside"]),
            ("a/../../same", ["outside"]),
            // `/` で始まれば、続きが `.` や `..` でもルートから数える。
            ("/./same", ["same.md"]),
            ("/notes/../same", ["same.md"]),
            ("/../same", ["outside"]),
        ] {
            let found = try await find(link, from: "notes/source.md", in: vault)
            #expect(found.map(\.precomposedStringWithCanonicalMapping) == expected, "\(link)")
        }
        #expect(try await find("#見出し", from: "notes/日報.md", in: vault) == ["source"])
    }
}

@Test func wikiLinksSplitLineNumbersOnlyWhenNoFileHasTheWholeName() async throws {
    let files = ["notes/a.md", "notes/b.txt", "notes/会議 10:30.md", "notes/会議 10.md", "one/same.md", "two/same.md"]
    try await withVault(files) { vault in
        // パスとして開けていた書き方。gf でも同じファイルを開き、行番号は gF だけが使う。
        for (link, path, line) in [
            ("a.md:12", ["notes/a.md"], 12), ("a.md:12:3", ["notes/a.md"], 12), ("a.md:12-20", ["notes/a.md"], 12),
            ("a.md:0", ["notes/a.md"], nil), ("./a.md:12", ["notes/a.md"], 12), ("notes/a.md:12", ["notes/a.md"], 12),
            ("/notes/a.md:12", ["notes/a.md"], 12), ("b.txt:3", ["notes/b.txt"], 3), ("a.md:12|別名", ["notes/a.md"], 12),
            ("a.md", ["notes/a.md"], nil), ("a:12", ["notes/a.md"], 12),
            // `:30` まで含む名前のノートがあれば、そちらを開く。
            ("会議 10:30", ["notes/会議 10:30.md"], nil),
            // 行番号を外しても、複数あれば選ばせ、Vaultの外へは出ない。
            ("same.md:5", ["one/same.md", "two/same.md"], 5),
            ("none.md:12", ["missing"], nil), ("../../a.md:12", ["outside"], nil),
        ] as [(String, [String], Int?)] {
            for readsLine in [false, true] {
                let found = try await find(link, from: "notes/source.md", in: vault, readsLine: readsLine)
                #expect(found.map(\.precomposedStringWithCanonicalMapping)
                    == path + (readsLine ? line.map { ["line \($0)"] } ?? [] : []), "\(link) \(readsLine)")
            }
        }
    }
}

@Test func wikiLinksDoNotOpenHiddenFilesWrittenByPath() async throws {
    try await withVault([".hidden/secret.md", ".secret.md", "notes/.draft.md", "flagged/a.md", "notes/flagged.md"]) { vault in
        try Data("{}".utf8).write(to: vault.appending(path: ".obsidian/app.json"))
        for name in ["flagged", "notes/flagged.md"] { try #require(chflags(vault.appending(path: name).path, UInt32(UF_HIDDEN)) == 0) }
        for link in [".hidden/secret", ".hidden/secret.md:1", "/.hidden/secret", "./../.hidden/secret", ".obsidian/app.json", ".secret", "/.secret",
                     "notes/.draft", "./.draft", "flagged/a", "/flagged/a", "notes/flagged", "./flagged"] {
            #expect(try await find(link, from: "notes/source.md", in: vault, readsLine: true) == ["missing"], "\(link)")
        }
    }
}

@Test func wikiLinkChoicesAreFilteredByTheirVaultPath() async throws {
    try await withVault(["a/same.md", "b/same.md"]) { vault in
        let link = try #require(EditorWikiLink(in: "[[same]]", at: 2))
        guard case .found(let matches) = await link.find(from: vault.appending(path: "a/x.md"), timeLimit: .seconds(30)) else {
            Issue.record("候補が返らない")
            return
        }
        #expect(matches.count == 2 && matches.only == nil)
        #expect(matches.candidates(matching: "b/").map(\.path) == [vault.appending(path: "b/same.md").path])
    }
}

@Test func wikiLinkMatchesAreCheckedAgainBeforeOpening() async throws {
    let fm = FileManager.default
    try await withVault(["a/b/note.md", "a/other.md"]) { vault in
        let outside = vault.deletingLastPathComponent().appending(component: "outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data().write(to: outside.appending(component: "note.md"))
        // Vaultのルートより上のシンボリックリンクは、利用者が開いた場所なので問わない。
        let alias = vault.deletingLastPathComponent().appending(component: "alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: vault.deletingLastPathComponent())
        let link = try #require(EditorWikiLink(in: "[[note]]", at: 2))
        for root in [vault, alias.appending(component: "vault")] {
            guard case .found(let matches) = await link.find(from: root.appending(path: "a/x.md"), timeLimit: .seconds(30)),
                  let file = matches.only else { Issue.record("見つからない"); return }
            #expect(await matches.stillContains(file))
            // 途中のフォルダか、ファイル自身が替わったとき。Vaultの中を指すリンクも、列挙と同じく除く。
            for (path, target) in [("a/b", outside), ("a/b/note.md", outside.appending(component: "note.md")),
                                   ("a/b/note.md", vault.appending(path: "a/other.md"))] {
                let item = vault.appending(path: path), saved = vault.appending(component: "saved")
                try fm.moveItem(at: item, to: saved)
                #expect(await !matches.stillContains(file), "消えた \(path)")
                try fm.createSymbolicLink(at: item, withDestinationURL: target)
                #expect(await !matches.stillContains(file), "\(path)")
                try fm.removeItem(at: item)
                try fm.moveItem(at: saved, to: item)
            }
            #expect(await matches.stillContains(file))
        }
    }
}

@Test func wikiLinkMatchesNoticeAReplacedVault() async throws {
    let fm = FileManager.default
    try await withVault(["note.md"]) { vault in
        let parent = vault.deletingLastPathComponent()
        let outside = parent.appending(component: "outside"), saved = parent.appending(component: "saved")
        try fm.createDirectory(at: outside.appending(component: ".obsidian"), withIntermediateDirectories: true)
        try Data().write(to: outside.appending(component: "note.md"))
        // 利用者がシンボリックリンクの場所で開いたVaultは、リンク先が替わったときだけ断る。
        let alias = parent.appending(component: "alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: vault)
        let link = try #require(EditorWikiLink(in: "[[/note]]", at: 2))
        @Sendable func found(in root: URL) async throws -> (EditorWikiLink.Matches, URL) {
            guard case .found(let matches) = await link.find(from: root.appending(path: "x.md"), timeLimit: .seconds(30)) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return (matches, try #require(matches.only))
        }
        let (matches, file) = try await found(in: vault)
        let (aliased, aliasedFile) = try await found(in: alias)
        #expect(await matches.stillContains(file))
        #expect(await aliased.stillContains(aliasedFile))

        try fm.moveItem(at: vault, to: saved)
        #expect(await !matches.stillContains(file))
        // 外のフォルダへのリンク、改名した元のVaultへのリンク、別の実体のフォルダ。
        for target in [outside, saved] {
            try fm.createSymbolicLink(at: vault, withDestinationURL: target)
            #expect(await !matches.stillContains(file), "\(target.lastPathComponent)")
            try fm.removeItem(at: vault)
        }
        try fm.moveItem(at: outside, to: vault)
        #expect(await !matches.stillContains(file))
        #expect(await !aliased.stillContains(aliasedFile))
        try fm.moveItem(at: vault, to: outside)

        try fm.moveItem(at: saved, to: vault)
        #expect(await matches.stillContains(file))
        #expect(await aliased.stillContains(aliasedFile))
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: outside)
        #expect(await !aliased.stillContains(aliasedFile))
    }
}

@Test func wikiLinksNeedAVaultAndACompleteSearch() async throws {
    try await withVault(["a.md", "b.md"], isVault: false) { folder in
        // Gitの作業ツリーだけではVaultとみなさない。
        try FileManager.default.createDirectory(at: folder.appending(component: ".git"), withIntermediateDirectories: false)
        #expect(try await find("a", from: "b.md", in: folder) == ["no vault"])
        // `.obsidian` という名前のファイルも同じ。
        try Data().write(to: folder.appending(component: ".obsidian"))
        #expect(try await find("a", from: "b.md", in: folder) == ["no vault"])
    }
    try await withVault(["a.md", "b.md"]) { vault in
        let link = try #require(EditorWikiLink(in: "[[a]]", at: 2))
        let limited = await link.find(from: vault.appending(path: "b.md"), limit: 1, timeLimit: .seconds(30))
        if case .incomplete = limited {} else { Issue.record("件数の打ち切りを区別しない: \(String(describing: limited))") }
        // ルートを探す間の時間切れは、Vaultの外と区別する。
        let late = await link.find(from: vault.appending(path: "b.md"), timeLimit: .zero)
        if case .undecidedVault = late {} else { Issue.record("時間切れを区別しない: \(String(describing: late))") }
        // `.obsidian` という通常ファイルでは止まらず、上のVaultを使う。Vaultの外へも出ない。
        let notes = vault.appending(component: "notes")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: false)
        try Data().write(to: notes.appending(component: ".obsidian"))
        try Data().write(to: vault.deletingLastPathComponent().appending(component: "外.md"))
        #expect(try await find("a", from: "notes/x.md", in: vault) == ["a.md"])
        #expect(try await find("../../外.md", from: "notes/x.md", in: vault) == ["outside"])
        // 内側のVaultを優先する。
        let inner = vault.appending(path: "inner")
        try FileManager.default.createDirectory(at: inner.appending(component: ".obsidian"), withIntermediateDirectories: true)
        #expect(try await find("a", from: "x.md", in: inner) == ["missing"])
        // リンクをたどってVaultの外へ出るファイルは開かない。
        let outside = vault.deletingLastPathComponent().appending(component: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data().write(to: outside.appending(component: "c.md"))
        try FileManager.default.createSymbolicLink(at: vault.appending(component: "linked"), withDestinationURL: outside)
        #expect(try await find("linked/c", from: "b.md", in: vault) == ["missing"])
    }
}

@Test(arguments: [
    // リンクに書けない記号は、Obsidianと同じく空白とみなして照合する。
    ("見出し", 3), ("JINRAI の話", 4), ("コード c の書き方", 5), ("太字 と 記号", 6), ("last", 15),
    // 親を書けば、同じ名前の見出しを区別できる。
    ("設定", 8), ("A#設定", 8), ("B#設定", 14), ("B#A", nil),
    ("コメント", nil), ("タグ", nil), ("^id", nil), ("無い", nil),
] as [(String, Int?)])
func wikiLinkHeadingsAreFoundInTheText(_ heading: String, _ line: Int?) throws {
    let text = """
        前文 # 見出し
        #タグ
        # 見出し
        ## [[JINRAI]]の話
        ### コード: `c#` の書き方 ###
        ##  **太字** と [記号]
        # A
        ## 設定
        ~~~~sh
        # コメント
        ~~~
        ~~~~
        # B
        ## 設定
        ## LAST
        ## id
        """
    let link = try #require(EditorWikiLink(in: "[[a#\(heading)]]", at: 0))
    #expect(link.headingLine(in: text) == line)
}
