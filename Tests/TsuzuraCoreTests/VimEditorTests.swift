import Foundation
import Testing
@testable import TsuzuraCore

private extension VimEditor {
    @discardableResult func type(_ keys: String) -> Action? {
        var result: Action?
        for key in keys { result = self.key(key) }
        return result
    }
}

@Test(arguments: [
    ["  abc xyz\nlast", "w", "2"], ["  abc xyz\nlast", "2w", "6"],
    ["  abc xyz\nlast", "we", "4"], ["  abc xyz\nlast", "$b", "6"],
    ["  abc xyz\nlast", "$0", "0"], ["  abc xyz\nlast", "^", "2"],
    ["  abc xyz\nlast", "2ljk", "2"], ["  abc xyz\nlast", "2l2h", "0"],
    ["aa\n bb\nccc", "G", "7"], ["aa\n bb\nccc", "Ggg", "0"],
    ["aa\n bb\nccc", "2G", "3"], ["aa\n bb\nccc", "2gg", "3"],
    ["abcd\nあいう\na\nxxxx", "3lj", "6"], ["abcd\nあいう\na\nxxxx", "3l3j", "14"],
    ["abcdefghi\n\tx", "7lj", "10"], ["abcdefghi\n\tx", "8lj", "11"],
    ["abcd\na\n日本語", "$jj", "9"], ["abcd\na\n日本語", "G$kk", "3"],
    ["abcd\n  日本語", "2l:2\r", "7"], ["abcd\n  日本語", "\r", "7"],
    ["abcd\n  日本語", "3lGgg", "3"], ["日\n\n本", "Gb", "2"],
    ["\tabc\n0123456789", "j", "12"], ["abc\nz\nabcdef", "$j:3\r", "11"],
    ["日本語のテキストです", "w", "3"], ["日本語のテキストです", "$b", "8"],
    ["日本語のテキストです", "we", "7"], ["あ😀、日", "3w", "4"],
    ["日本語\n次", "v$\u{1b}", "2"],
    ["日本語", "\u{f703}\u{f703}\u{7f}", "1"],
    ["a\nb", "\u{f701}\u{f700}", "0"], ["ab", "l\u{f702}", "0"],
    ["axbxcxd", "fx;", "3"], ["axbxcxd", "2fx,", "1"],
    ["axbxcxd", "$Fx", "5"], ["axbxcxd", "tx;", "2"], ["axbxcxd", "$Tx;", "4"],
    ["aa\nBB\naa", "/bb\r", "3"], ["aa\nBB\naa", "?AA\r", "6"],
    ["aa\nBB\naa", "/aa\rn", "0"], ["aa\nBB\naa", "/aa\rnN", "6"],
    ["Axb A.B a.b", "/a.b\r", "4"], ["Axb A.B a.b", "?A.B\r", "8"],
    ["a\nb\nc\nd", "2\u{04}\u{15}", "0"],
]) func editorMotion(_ args: [String]) {
    let editor = VimEditor(args[0])
    editor.type(args[1])
    #expect(editor.cursor == Int(args[2]))
    #expect(!editor.dirty)
}

@Test(arguments: [
    ["abc", "ix\u{1b}", "xabc"], ["abc", "ax\u{1b}", "axbc"],
    ["  abc", "Ix\u{1b}", "  xabc"], ["abc", "Ax\u{1b}", "abcx"],
    ["a\nb", "ox\u{1b}", "a\nx\nb"], ["a\nb", "Ox\u{1b}", "x\na\nb"],
    ["  a\nb", "2ox\u{1b}", "  a\n  x\n  x\nb"], ["  a", "O\u{1b}", "\n  a"],
    ["  a\nb", "cc中\u{1b}", "  中\nb"], ["  a", "A\rx\u{1b}", "  a\n  x"],
    ["abc", "2x", "c"], ["abc", "2rZ", "ZZc"],
    ["one two three", "dw", "two three"], ["one two", "cwA\u{1b}", "A two"],
    ["one two", "yw$p", "one twoone "], ["abc", "lD", "a"], ["abc", "lCx\u{1b}", "ax"],
    ["a\nb\nc", "2dd", "c"], ["a\nb\nc", "Gdd", "a\nb"],
    ["a\nb\nc", "2ccx\u{1b}", "x\nc"], ["a\nb", "yyGp", "a\nb\na"],
    ["a\nb", "GyyggP", "b\na\nb"], ["a\nb\n", "2dd", ""],
    ["one\n  two", "J", "one two"], ["a b c d", "2d2w", ""],
    ["abcde", "2x.", "e"], ["abc", "3iz\u{1b}", "zzzabc"],
    ["a b", "cw中\u{1b}w.", "中 中"], ["abc", "vlc界\u{1b}", "界c"],
    ["a\nb\nc", "Vjd", "c"], ["abc", "vly$p", "abcab"],
    ["👩🏽‍💻e\u{301}木", "lx", "👩🏽‍💻木"], ["👩🏽‍💻e\u{301}木", "2x", "木"],
    ["first second", "wdiw", "first "], ["first second", "daw", "second"],
    ["first second", "2diw", "second"], ["one two three", "3ldaw", "one three"],
    ["one two three", "2daw", "three"], ["one two three", "d/three\r", "three"],
    ["one two", "c/two\r中\u{1b}", "中two"],
    ["a \"b c\" d", "di\"", "a \"\" d"], ["a 'b' c", "da'", "a c"],
    ["a 'b' c", "2di'", "a  c"], ["a (b) c", "di(", "a () c"],
    ["木a\n👩🏽‍💻", "A\u{7f}\u{1b}j.", "木\n"],
    ["a(b(c)d)e", "3ldi(", "a(b()d)e"], ["<[[x]]>", "3lda[", "<[]>"],
    ["a{b}c", "2lci{界\u{1b}", "a{界}c"], ["a 'b' c", "vi'y$p", "a 'b' cb"],
    ["日本語のテキストです", "dw", "のテキストです"], ["日本語のテキストです", "wdiw", "日本語テキストです"],
    ["日本語のテキストです", "2wdaw", "日本語のです"], ["😀。漢字", "dw", "。漢字"],
    ["\"a\" x \"b\"", "4ldi\"", "\"a\"\"b\""], ["「日本」 \"本\" 次", "da\"", "「日本」 次"],
    ["日本(本)語", "da(", "日本語"], ["[[日本]]", "2ldi[", "[[]]"], ["a{中}b", "da{", "ab"],
    ["関数(\n  引数\n  )", "di(", "関数(\n  )"], ["関数(値\n  引数\n  )", "di(", "関数(\n  )"],
    ["関数(\n  値)", "di(", "関数(\n)"],
    ["日本.語.末", "$dF.", "日本.語末"], ["日本.語.末", "$dT本", "日本末"],
    ["a b c d e f g", "d3w2.", "f g"], ["a b c d e f g", "d3w.", "g"],
    ["a b c d e f g", "2d2w1.", "f g"], ["一\n二\n三", "Vjc界\u{1b}", "界\n三"],
]) func editorEdits(_ args: [String]) {
    let editor = VimEditor(args[0])
    editor.type(args[1])
    #expect(editor.text == args[2])
    #expect(editor.mode == .normal)
}

@Test func editorHistoryTracksSavedContentAndInsertTransactions() {
    let editor = VimEditor("元日本語")
    editor.type("Ax\u{1b}")
    #expect(editor.dirty)
    editor.type("u")
    #expect(!editor.dirty)
    editor.type("\u{12}")
    #expect(editor.text == "元日本語x")
    #expect(editor.dirty)
    editor.type("u0x")
    editor.type("\u{12}")
    #expect(editor.text == "日本語")
}

@Test func editorCommands() {
    let editor = VimEditor("a\nb\nc")
    editor.type(":2\r")
    #expect(editor.row == 1)
    #expect(editor.type("q") == nil)
    #expect(editor.type(":w\r") == .save(force: false, close: false))
    #expect(editor.type(":w!\r") == .save(force: true, close: false))
    #expect(editor.type(":wq\r") == .save(force: false, close: true))
    #expect(editor.type(":q\r") == .close(force: false))
    #expect(editor.type(":q!\r") == .close(force: true))
    #expect(editor.type(":x\r") == .close(force: false))
    editor.type("x")
    #expect(editor.type(":x\r") == .save(force: false, close: true))
}

@Test func editorYanksLinesWithoutMovingTheCursor() {
    let editor = VimEditor("one two\nthree")
    editor.type("wyy")
    #expect(editor.cursor == 4)
    #expect(editor.register == .init("one two\n", linewise: true))
    editor.type("Gyy")
    #expect(editor.register == .init("three\n", linewise: true))
}

@Test func editorYankMotions() {
    let editor = VimEditor("日本語\n三文字")
    editor.type("jllyk")
    #expect(editor.cursor == 2)
    #expect(editor.register == .init("日本語\n三文字\n", linewise: true))
    editor.type("v$y")
    #expect(editor.register == .init("語\n", linewise: false))
    editor.type("ggVjy")
    #expect(editor.register == .init("日本語\n三文字\n", linewise: true))
    editor.type("0yf本")
    #expect(editor.register == .init("日本", linewise: false))
}

@Test func editorUncountedHalfPageUsesViewportHeight() {
    let editor = VimEditor("一\n二\n三\n四\n五")
    editor.halfPage = 3
    editor.type("\u{04}")
    #expect(editor.row == 3)
    editor.type("\u{15}")
    #expect(editor.row == 0)
}

@Test func editorDeleteLineKeepsDisplayColumn() {
    let editor = VimEditor("abcd\n  日本語")
    editor.type("3ldd")
    #expect(editor.cursor == 2)
    editor.type("uG$dd")
    #expect(editor.cursor == 3)
}

@Test func editorInnerBlockKeepsBoundaryLinesAndYanksCompleteInteriorLines() {
    let editor = VimEditor("関数(\n  引数\n    )")
    editor.type("di(")
    #expect(editor.text == "関数(\n    )")
    #expect(editor.cursor == 8)
    #expect(editor.register == .init("  引数\n", linewise: true))
}

@Test func editorRepeatsCommittedTextAndBackspaceWithoutClippingTheCount() {
    let editor = VimEditor("元")
    editor.type("9999i")
    editor.insert("にほん", replacing: NSRange(location: 0, length: 0))
    editor.insert("日本", replacing: NSRange(location: 0, length: 3))
    editor.type("\u{1b}")
    #expect(editor.text == String(repeating: "日本", count: 9999) + "元")
    editor.type("u2.")
    #expect(editor.text == "日本日本元")

    let deleting = VimEditor(String(repeating: "本", count: 12))
    deleting.type("$64a\u{7f}\u{1b}")
    #expect(deleting.text.isEmpty)
}

@Test func editorUsesFullCountsForMotionsOperatorsAndInsert() {
    let rows = (1...400).map(String.init)
    let editor = VimEditor(rows.joined(separator: "\n"))
    editor.type("100j")
    #expect(editor.row == 100)
    editor.type("300G")
    #expect(editor.row == 299)
    editor.type("ggy100j")
    #expect(editor.register == .init(rows.prefix(101).joined(separator: "\n") + "\n", linewise: true))
    editor.type("100dd")
    #expect(editor.text == rows.dropFirst(100).joined(separator: "\n"))
    editor.type("u10d10d")
    #expect(editor.text == rows.dropFirst(100).joined(separator: "\n"))
    editor.type("u100J")
    #expect(editor.text == rows.prefix(100).joined(separator: " ") + "\n" + rows.dropFirst(100).joined(separator: "\n"))
    let insert = VimEditor("")
    insert.type("100ia\u{1b}")
    #expect(insert.text == String(repeating: "a", count: 100))
    insert.type("0100x")
    #expect(insert.text.isEmpty)
    insert.register = .init("界", linewise: false)
    insert.type("100p")
    #expect(insert.text == String(repeating: "界", count: 100))
}

@Test func editorRepeatSizeUsesTheResultingUTF8ByteCount() {
    let full = String(repeating: "x", count: EditorFile.limit - 6)
    let editor = VimEditor(full)
    editor.register = .init("日", linewise: false)
    editor.type("2P")
    #expect(editor.text.utf8.count == EditorFile.limit)
    editor.type("p")
    #expect(editor.text.utf8.count == EditorFile.limit)
    #expect(editor.message.contains("1 MiB"))
    editor.type("u3i日\u{1b}")
    #expect(editor.text.utf8.count == full.utf8.count + 3)
    #expect(editor.message.contains("1 MiB"))
    editor.type("3.")
    #expect(editor.text.utf8.count == full.utf8.count + 3)
    #expect(editor.message.contains("1 MiB"))
    editor.type("u")
    #expect(editor.text == full)
    let pastedLine = VimEditor(String(repeating: "x", count: EditorFile.limit - 3))
    pastedLine.register = .init("日\n", linewise: true)
    pastedLine.type("p")
    #expect(pastedLine.lineCount == 1)
    #expect(pastedLine.message.contains("1 MiB"))
}

@Test func editorBatchesCountedReplacementOnBothSidesOfTheCursor() {
    let editor = VimEditor("あいうえおかきく")
    editor.type("2l3i")
    editor.insert("字", replacing: NSRange(location: 1, length: 2))
    editor.type("\u{1b}")
    #expect(editor.text == "あ字かきく")
    editor.type("u")
    #expect(editor.text == "あいうえおかきく")
}

@Test func editorHugeCountsStopAtBufferBoundaries() {
    let editor = VimEditor("a\nb\nc")
    let huge = String(repeating: "9", count: 30)
    editor.type("j" + huge + "j")
    #expect(editor.row == 2)
    editor.type(huge + "b" + huge + "w")
    #expect(editor.row == 2)
    editor.type("gg" + huge + "d" + huge + "d")
    #expect(editor.text.isEmpty)
    editor.type(huge + "ix\u{1b}")
    #expect(editor.text == "x")
    #expect(editor.message.contains("1 MiB"))
}

@Test func editorMovingDuringCountedInsertPreservesInterveningText() {
    for movesCaret in [true, false] {
        let editor = VimEditor("一二三四")
        editor.type("100i")
        if movesCaret { editor.placeCursor(2) }
        editor.insert("字", replacing: NSRange(location: 2, length: 0))
        editor.type("\u{1b}")
        #expect(editor.text == "一二字三四")
    }
}

@Test func editorIgnoresArrowsWhileEnteringAColonCommand() {
    let editor = VimEditor("一\n二")
    editor.type(":\u{f700}2\u{f701}\u{f702}\u{f703}")
    #expect(editor.pending == ":2")
    editor.type("\r")
    #expect(editor.row == 1)
}
