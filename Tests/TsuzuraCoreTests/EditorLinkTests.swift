import Foundation
import Testing
@testable import TsuzuraCore

/// `|` の位置をカーソルにして対象を取り出す。
private func link(_ marked: String) throws -> EditorLink {
    let cursor = try #require(marked.firstIndex(of: "|"))
    var line = marked
    line.remove(at: cursor)
    return EditorLink(text: line as NSString, row: 0..<line.utf16.count, cursor: cursor.utf16Offset(in: marked))
}

@Test(arguments: [
    ("see do|cs/a.md, then", ["docs/a.md"]),
    ("|  (docs/a.md)", ["docs/a.md"]),
    ("Sources/App.sw|ift:12:3", ["Sources/App.swift"]),
    ("cd .|.", [".."]),
    ("~/work/|a.md.", ["~/work/a.md"]),
    ("`owlery Vault|のルール.md` を読む", ["owlery Vaultのルール.md", "Vaultのルール.md", ".md"]),
    ("open(\"My Fi|le.txt\")", ["My File.txt", "File.txt"]),
    ("詳細は「docs/|設計.md」を参照", ["詳細は「docs/設計.md」を参照", "docs/設計.md", ".md"]),
    ("docs/a|.mdを開く", ["docs/a.mdを開く", "docs/a.md"]),
    ("- [一覧の|説明](files.md#タブを閉じる)", ["files.md#タブを閉じる", "files.md"]),
    ("詳|細は README.md を参照", ["詳細は", "README.md"]),
    ("![|x](<img/a b.png>)", ["img/a b.png"]),
    ("[|x](My%20File.md \"題(1)\")", ["My%20File.md", "My File.md"]),
    ("[|x](a_(b).md)", ["a_(b).md"]),
    ("[説|明]( docs/a.md )", ["docs/a.md"]),
    ("[手|順](手順書) https://example.com", ["手順書"]),
    ("[説|明]((draft).md)", ["(draft).md"]),
    ("[資|料](file://server/tmp/a.pdf)", []),
    ("file://tmp/re|port.pdf を見る", []),
    ("[資|料](file://localhost/tmp/a.pdf)", ["/tmp/a.pdf"]),
    ("items[|0]()", ["0"]),
    ("|// docs/a.md", []),
    ("|", []),
    ("👩🏽‍💻 a|.md", ["a.md"]),
    ("docs/a|.mdとhttps://example.com", ["docs/a.mdとhttps", "docs/a.md"]),
    ("|file:///tmp/a%20b.txt", ["/tmp/a b.txt"]),
    ("READ|ME.md", ["README.md"]),
] as [(String, [String])])
func editorFindsPathCandidates(_ marked: String, _ paths: [String]) throws {
    #expect(try link(marked) == .paths(paths))
}

@Test(arguments: [
    ("htt|ps://example.com/a?b=c#d", "https://example.com/a?b=c#d"),
    ("|見てhttps://example.comを開く", "https://example.com"),
    ("詳|細は https://example.com を参照", "https://example.com"),
    ("url=|https://example.com.", "https://example.com"),
    ("|url=https://example.com", "https://example.com"),
    ("(https://en.wikipedia.org/wiki/A_|(b))", "https://en.wikipedia.org/wiki/A_(b)"),
    ("`http://local|host:3000/`,", "http://localhost:3000/"),
    ("\"https://exam|ple.com/x\",", "https://example.com/x"),
    ("[サイ|ト](https://example.com/日本語)", "https://example.com/%E6%97%A5%E6%9C%AC%E8%AA%9E"),
    ("[README|.md](https://example.com)", "https://example.com"),
    ("https://ja.wikipedia.org/wiki/日|本語", "https://ja.wikipedia.org/wiki/%E6%97%A5%E6%9C%AC%E8%AA%9E"),
    ("obsid|ian://open?vault=a", "obsidian://open?vault=a"),
    ("https://a.com/x、https://|b.com/y。", "https://b.com/y"),
    ("mail|to:a@example.com", "mailto:a@example.com"),
] as [(String, String)])
func editorFindsURLs(_ marked: String, _ url: String) throws {
    #expect(try link(marked) == .url(try #require(URL(string: url))))
}

@Test func editorReturnsLinkActionsFromBothModes() {
    let editor = VimEditor("a b.md\nx https://example.com y")
    #expect(editor.key("g") == nil)
    #expect(editor.key("f") == .openLink(.paths(["a"]), externally: false))
    for key in "wgx".dropLast() { _ = editor.key(key) }
    #expect(editor.key("x") == .openLink(.paths(["b.md"]), externally: true))

    for key in "0v$g" { _ = editor.key(key) }
    #expect(editor.key("f") == .openLink(.paths(["a b.md"]), externally: false))
    #expect(editor.mode == .normal && editor.text.hasPrefix("a b.md\n") && !editor.dirty)
    for key in "jVg" { _ = editor.key(key) }
    #expect(editor.key("x") == .openLink(.paths(["x https://example.com y"]), externally: true))

    // 回数とオペレーターを付けたときは何もしない。
    for keys in ["2gf", "dgf", "2gx", "dgx"] {
        for key in keys { #expect(editor.key(key) == nil) }
        #expect(editor.pending.isEmpty && !editor.dirty)
    }

    // ドットで繰り返す変更を置き換えない。
    for key in "gg0xgf." { _ = editor.key(key) }
    #expect(editor.text.hasPrefix("b.md\n"))
}

@Test func editorLinkHandlesEmptyRows() {
    let editor = VimEditor("docs/a.md\n\ndocs/b.md\n\n")
    for row in ["2", "4"] {
        for key in row + "Gg" { _ = editor.key(key) }
        #expect(editor.key("f") == .openLink(.paths([]), externally: false))
    }
}

@Test func editorLinkStaysNearTheCursorInAHugeLine() {
    let filler = String(repeating: "漢 ", count: 300_000)
    let line = "x\n" + filler + "docs/a.md " + filler as NSString
    let start = filler.utf16.count + 2
    #expect(EditorLink(text: line, row: 2..<line.length, cursor: start) == .paths(["docs/a.md"]))
    #expect(EditorLink(selection: filler) == .paths([]))
    #expect(EditorLink(selection: "file://server/tmp/a.pdf") == .paths([]))
}

@Test func editorLinkUsesTheFirstExistingPathInFolderOrder() async throws {
    let base = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = base.appending(component: "docs"), other = base.appending(component: "other")
    for directory in [folder, other] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    for file in [folder.appending(component: "both.md"), other.appending(component: "both.md"),
                 other.appending(component: "root.md"), base.appending(component: "home.md")] {
        try Data().write(to: file)
    }
    let fs = LocalFileSystem(recycle: { $0 })
    func find(_ paths: String...) async -> String? {
        switch await EditorLink.destination(of: paths, from: [folder, other], home: base, in: fs) {
        case .file(let url), .directory(let url): String(url.path.dropFirst(base.path.count))
        case nil: nil
        }
    }
    #expect(await find("both.md") == "/docs/both.md")
    #expect(await find("root.md", "both.md") == "/other/root.md")
    #expect(await find("missing.md", "~/home.md") == "/home.md")
    #expect(await find("../other/") == "/other")
    #expect(await find("missing.md") == nil)
}
