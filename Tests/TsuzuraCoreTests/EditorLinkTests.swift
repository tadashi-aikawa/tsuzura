import Foundation
import Testing
@testable import TsuzuraCore

extension EditorLink.Candidate: ExpressibleByStringLiteral {
    public init(stringLiteral path: String) { self.init(path) }
}

/// `|` の位置をカーソルにして対象を取り出す。
private func link(_ marked: String, readsLine: Bool = false) throws -> EditorLink {
    let cursor = try #require(marked.firstIndex(of: "|"))
    var line = marked
    line.remove(at: cursor)
    return EditorLink(text: line as NSString, row: 0..<line.utf16.count, cursor: cursor.utf16Offset(in: marked), readsLine: readsLine)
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
    #expect(try link(marked) == .paths(paths.map { .init($0) }))
}

@Test(arguments: [
    ("Sources/App.sw|ift:12", [.init("Sources/App.swift", line: 12)]),
    ("Sources/App.sw|ift:12:3 を見る", [.init("Sources/App.swift", line: 12)]),
    ("see |  docs/a.md:12.", [.init("docs/a.md", line: 12)]),
    // カーソルが `:`・行・桁の上にあっても、前のパスを使う。
    ("a.md|:12:3", [.init("a.md", line: 12)]),
    ("a.md:1|2:3", [.init("a.md", line: 12)]),
    ("a.md:12:|3", [.init("a.md", line: 12)]),
    ("👩🏽‍💻.md:1|2を直す", [.init("👩🏽‍💻.md", line: 12), .init(".md", line: 12)]),
    // Neovimと同じく、数字の後ろは読まない。
    ("a|.md:12-20", [.init("a.md", line: 12)]),
    ("a.md:12-2|0", [.init("a.md", line: 12)]),
    ("a|.md:99999999999999999999", [.init("a.md", line: .max)]),
    // 行の指定が無ければ gf と同じ。
    ("a|.md", ["a.md"]),
    ("a|.md:0", ["a.md"]),
    ("a|.md:x", ["a.md"]),
    ("a|.md: 12", ["a.md"]),
    ("key:1|2.md", ["12.md"]),
    ("|", []),
    // 引用符の中とリンク先では、`:12` まで含む名前を先に試す。
    ("`my no|te.md:12` を見る", ["my note.md:12", .init("my note.md", line: 12), .init("note.md", line: 12)]),
    ("`my note.md:1|2:3`", ["my note.md:12:3", .init("my note.md", line: 12), .init("note.md", line: 12)]),
    ("[説|明](docs/a.md:12)", ["docs/a.md:12", .init("docs/a.md", line: 12)]),
    ("[説|明](a%20b.md:12)", ["a%20b.md:12", "a b.md:12", .init("a%20b.md", line: 12), .init("a b.md", line: 12)]),
    // `#` から後ろを外した名前は、`#` を含む名前をすべて試したあとにする。
    ("`a#|b:2`", ["a#b:2", .init("a#b", line: 2), .init("a", line: 2)]),
    ("[説|明](a.md#b:2)", ["a.md#b:2", .init("a.md#b", line: 2), .init("a.md", line: 2)]),
    ("a#|b:2", [.init("a#b", line: 2), .init("a", line: 2)]),
    ("|file:///tmp/a.md:12", ["/tmp/a.md:12", .init("/tmp/a.md", line: 12)]),
    ("詳細はdocs/|a.md:12を参照", [.init("詳細はdocs/a.md", line: 12), .init("docs/a.md", line: 12)]),
] as [(String, [EditorLink.Candidate])])
func editorFindsLineNumbers(_ marked: String, _ paths: [EditorLink.Candidate]) throws {
    #expect(try link(marked, readsLine: true) == .paths(paths))
}

@Test func editorReadsLineNumbersOnlyWithCapitalF() throws {
    #expect(try link("http://localhost:30|00/", readsLine: true) == .url(try #require(URL(string: "http://localhost:3000/"))))
    let editor = VimEditor("a b.md:12:3\n:4")
    for key in "wg" { _ = editor.key(key) }
    #expect(editor.key("f") == .openLink(.paths(["b.md"]), externally: false))
    _ = editor.key("g")
    #expect(editor.key("F") == .openLink(.paths([.init("b.md", line: 12)]), externally: false))
    // 選択の直後の行番号も読む。次の行へは続けない。
    for key in "0vf.eg" { _ = editor.key(key) }
    #expect(editor.key("F") == .openLink(.paths(["a b.md:12", .init("a b.md", line: 12)]), externally: false))
    #expect(editor.mode == .normal)
    for key in "0vf.eg" { _ = editor.key(key) }
    #expect(editor.key("f") == .openLink(.paths(["a b.md"]), externally: false))
    for key in "0Vg" { _ = editor.key(key) }
    #expect(editor.key("F") == .openLink(.paths(["a b.md:12:3", .init("a b.md", line: 12)]), externally: false))
    for keys in ["2gF", "dgF"] {
        for key in keys { #expect(editor.key(key) == nil) }
        #expect(editor.pending.isEmpty && !editor.dirty)
    }
}

@Test func editorGoesToALineWithoutChangingTheText() {
    let editor = VimEditor("one\ntwo\n  three\n")
    editor.go(toLine: 3, recordingJump: true)
    #expect(editor.row == 2 && editor.column == 0)
    _ = editor.key("\u{0f}")
    #expect(editor.row == 0)
    editor.go(toLine: .max, recordingJump: false)
    #expect(editor.row == editor.lineCount - 1)

    // 選択と入力途中のキーは終える。
    for key in "ggvj" { _ = editor.key(key) }
    editor.go(toLine: 1, recordingJump: true)
    #expect(editor.mode == .normal && editor.row == 0)
    _ = editor.key("d")
    editor.go(toLine: 2, recordingJump: true)
    #expect(editor.key("d") == nil && editor.pending == "d" && !editor.dirty)
    _ = editor.key("\u{1b}")

    // 数付き挿入の途中では、入力した分を繰り返さずにカーソルだけを移す。
    for key in "gg3iX" { _ = editor.key(key) }
    editor.go(toLine: 2, recordingJump: true)
    #expect(editor.mode == .insert && editor.row == 1)
    _ = editor.key("\u{1b}")
    #expect(editor.text == "Xone\ntwo\n  three\n")
}

/// 移る先が今のカーソルの位置と同じでも、数付き挿入の残りの回数を取り消す。
@Test(arguments: [("3i", 1, "Yone\ntwo\n"), ("3O", 1, "Y\none\ntwo\n"), ("3o", 2, "one\nY\ntwo\n")])
func editorCancelsTheInsertCountWithoutMoving(_ keys: String, _ line: Int, _ text: String) {
    let editor = VimEditor("one\ntwo\n")
    for key in keys { _ = editor.key(key) }
    let cursor = editor.cursor
    editor.go(toLine: line, recordingJump: true)
    #expect(editor.cursor == cursor && editor.mode == .insert)
    for key in "Y\u{1b}" { _ = editor.key(key) }
    #expect(editor.text == text)
    // ドットでの繰り返しにも、取り消した回数を使わない。
    _ = editor.key("u")
    #expect(editor.text == "one\ntwo\n")
    for key in "gg." { _ = editor.key(key) }
    #expect(editor.text.count(where: { $0 == "Y" }) == 1)
}

@Test(arguments: [(1, 0), (2, 1), (3, 2)])
func editorStaysOnTheLineAfterAnAutomaticIndent(_ line: Int, _ row: Int) {
    let editor = VimEditor("  one\ntwo\n")
    _ = editor.key("o")
    editor.go(toLine: line, recordingJump: true)
    #expect(editor.text == "  one\n  \ntwo\n" && editor.row == row && editor.column == 0)
    // Escは自動インデントだけを消し、移った行に残る。
    _ = editor.key("\u{1b}")
    #expect(editor.text == "  one\n\ntwo\n" && editor.row == row && editor.column == 0)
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
        switch await EditorLink.destination(of: paths.map { .init($0) }, from: [folder, other], home: base, in: fs)?.destination {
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
