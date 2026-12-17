import Foundation
import Testing
@testable import TsuzuraCore

@Test func configReadsGitAuthorsAndSkipsOnlyBrokenEntries() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        let toml = """
        [hotkey]
        global = "ctrl+f"

        [[git.authors]]
        email = "tadashi@example.com"
        image = "https://github.com/tadashi-aikawa.png"

        [[git.authors]]
        name = "迅雷"
        image = "~/faces/jinrai.webp"

        [[git.authors]]
        name = "ネオ"
        email = "neo@owlery.local"
        image = "/faces/neo.webp"

        [[git.authors]]
        name = "みみこ"
        image = "faces/mimiko.webp"

        [[git.authors]]
        name = "ミネルヴァ"
        image = "ftp://example.com/minerva.png"

        [[git.authors]]
        email = ""
        image = "/faces/empty.webp"

        [[git.authors]]
        name = "オブシディア"

        [[git.authors]]
        name = "クロディーヌ"
        image = "/faces/claudine.webp"
        unknown = true
        """
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.globalHotKey != nil)
        #expect(config.gitAuthors == [
            .init(key: .email("tadashi@example.com"), image: .url(URL(string: "https://github.com/tadashi-aikawa.png")!)),
            .init(key: .name("迅雷"), image: .file(root.path + "/faces/jinrai.webp")),
            .init(key: .name("クロディーヌ"), image: .file("/faces/claudine.webp")),
        ])
        let reasons = config.errors.map(\.localizedDescription)
        #expect(reasons.count == 5)
        #expect(reasons[0].hasSuffix("[[git.authors]] の3件目: email か name のどちらか1つを指定してください"))
        #expect(reasons[1].hasSuffix("[[git.authors]] の4件目: image には / か ~/ で始まるパスか、https:// で始まるURLを指定してください"))
        #expect(reasons[2].contains("の5件目: image には"))
        #expect(reasons[3].hasSuffix("の6件目: email には空でない文字列を指定してください"))
        #expect(reasons[4].contains("の7件目: image には"))
        #expect(reasons.allSatisfy { $0.hasPrefix("設定ファイルを読めません: ~/config.toml: ") })
    }
}

@Test(arguments: [
    ("git = 1", "[git] がテーブルではありません"),
    ("[git]\nauthors = \"迅雷\"", "[[git.authors]] が配列ではありません"),
    ("[git]\nauthors = [1]", "[[git.authors]] の1件目: テーブルではありません"),
])
func configRejectsMalformedGitAuthors(_ toml: String, _ reason: String) async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data((toml + "\n[grep]\ncommand = \"/bin/rg\"").utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.gitAuthors.isEmpty)
        // ほかの節の有効な設定は使える
        #expect(config.grepCommand == "/bin/rg")
        #expect(config.errors.map(\.localizedDescription) == ["設定ファイルを読めません: ~/config.toml: \(reason)"])
    }
}

@Test func authorFacesPreferEmailAndMatchNamesExactly() {
    let jinrai = GitAuthorFaces.Source.file("/faces/jinrai.webp")
    let neo = GitAuthorFaces.Source.file("/faces/neo.webp")
    let tadashi = GitAuthorFaces.Source.url(URL(string: "https://github.com/tadashi-aikawa.png")!)
    let faces = GitAuthorFaces([
        .init(key: .name("迅雷"), image: jinrai),
        .init(key: .email("Tadashi@Example.com"), image: tadashi),
        .init(key: .name("ネオ"), image: neo),
        // 同じ作者を2回書いたら先の行を使う
        .init(key: .name("迅雷"), image: neo),
        // 同じ画像を書いた作者どうしは1つを共有する
        .init(key: .email("jinrai@owlery.local"), image: jinrai),
    ])
    #expect(faces.sources == [jinrai, tadashi, neo])
    #expect(faces.face(email: "x@example.com", name: "迅雷") == 0)
    // メールアドレスは大文字小文字を区別せず、名前より優先する
    #expect(faces.face(email: "tadashi@example.COM", name: "ネオ") == 1)
    #expect(faces.face(email: "jinrai@owlery.local", name: "") == 0)
    // 名前は大文字小文字も含めて完全に一致したものだけ
    #expect(faces.face(email: "", name: "ネオ ") == nil)
    #expect(faces.face(email: "", name: "迅") == nil)
    let latin = GitAuthorFaces([.init(key: .name("tadashi-aikawa"), image: tadashi)])
    #expect(latin.face(email: "", name: "Tadashi-Aikawa") == nil)
    #expect(latin.face(email: "", name: "tadashi-aikawa") == 0)
    // 使わない後の行の画像は読まない
    let unused = GitAuthorFaces([.init(key: .name("迅雷"), image: jinrai), .init(key: .name("迅雷"), image: tadashi),
                                 .init(key: .email("a@b"), image: neo), .init(key: .email("A@B"), image: tadashi)])
    #expect(unused.sources == [jinrai, neo])
    #expect(GitAuthorFaces().isEmpty && GitAuthorFaces().face(email: "a@b", name: "迅雷") == nil)
}

@Test(arguments: [
    ("/a/b.png", GitAuthorFaces.Source.file("/a/b.png")),
    ("~/b.png", .file("/home/me/b.png")),
    ("https://example.com/a.png", .url(URL(string: "https://example.com/a.png")!)),
    ("HTTPS://example.com/a.png", .url(URL(string: "HTTPS://example.com/a.png")!)),
    // http はApp Transport Securityに拒まれるので、設定の時点で断る
    ("http://example.com/a.png", nil),
    ("b.png", nil), ("~b.png", nil), ("", nil), ("file:///a.png", nil), ("https:///a.png", nil),
    ("data:image/png;base64,AAAA", nil), ("javascript:alert(1)", nil),
] as [(String, GitAuthorFaces.Source?)])
func authorImageSourceAcceptsPathsAndWebURLsOnly(_ value: String, _ expected: GitAuthorFaces.Source?) {
    #expect(GitAuthorFaces.source(value, home: URL(filePath: "/home/me", directoryHint: .isDirectory)) == expected)
}
