import Testing
@testable import TsuzuraCore

// vim --clean で同じ桁から Ctrl+A / Ctrl+X を入力した結果。
@Test(arguments: [
    ("123", 1, "\u{01}", "124"),
    ("0", 0, "\u{18}", "-1"),
    ("-1", 1, "\u{01}", "0"),
    ("-009", 0, "12\u{01}", "003"),
    ("0077", 2, "\u{01}", "0078"),
    ("009", 2, "\u{01}", "010"),
    ("100", 0, "\u{18}", "99"),
    ("0b100", 1, "\u{18}", "0b011"),
    ("10b11", 2, "\u{01}", "10b100"),
    ("1920x1089", 4, "\u{01}", "1920x108a"),
    ("1920x1089", 8, "\u{01}", "1920x108a"),
    ("0B11", 3, "\u{01}", "0B100"),
    ("0x00ff", 4, "\u{01}", "0x0100"),
    ("0X9", 2, "\u{01}", "0XA"),
    ("0xaF9", 2, "\u{01}", "0xAFA"),
    ("0x0b11", 4, "\u{01}", "0x0b12"),
    ("-0x1", 0, "\u{01}", "-0x2"),
    ("0x0", 0, "\u{18}", "0xffffffffffffffff"),
    ("0xffffffffffffffff", 0, "\u{01}", "0x0000000000000000"),
    ("18446744073709551615", 0, "\u{01}", "-18446744073709551615"),
    ("18446744073709551616", 0, "\u{18}", "18446744073709551615"),
])
func editorAdjustsNumber(_ token: String, _ position: Int, _ keys: String, _ expected: String) {
    let editor = VimEditor(token + " 45")
    editor.placeCursor(position)
    for key in keys { editor.key(key) }
    #expect(editor.text == expected + " 45")
    #expect(editor.cursor == expected.utf16.count - 1)
}

@Test func editorAdjustsOnlyTheNumberUnderOrToTheRightOfTheCursor() {
    let prefix = "先頭\n1 🐦 １２３ "
    let editor = VimEditor(prefix + "99 回 3\n42")
    editor.placeCursor(4)
    editor.key("\u{01}")
    #expect(editor.text == prefix + "100 回 3\n42")
    #expect(editor.cursor == prefix.utf16.count + 2)
    editor.key("\u{18}")
    #expect(editor.text == prefix + "99 回 3\n42")
    #expect(editor.cursor == prefix.utf16.count + 1)
    #expect(!editor.dirty)
}

@Test func editorRepeatsNumberChangesWithoutReplacingTheRegisterOrRecordingMisses() {
    let editor = VimEditor("a 9\n1 end\n-3")
    let register = VimEditor.Register("keep", linewise: false)
    editor.register = register
    for key in "5\u{01}j$2\u{18}" { editor.key(key) }
    #expect(editor.text == "a 14\n1 end\n-3")
    #expect(editor.row == 1 && editor.column == 4 && editor.pending.isEmpty)
    editor.key("u")
    #expect(!editor.dirty && editor.cursor == 0)
    for key in "\u{12}G.3." { editor.key(key) }
    #expect(editor.text == "a 14\n1 end\n5")
    #expect(editor.register == register)
}

@Test(arguments: ["r", "2f", "g", "z", "d", "d2", "ci"])
func editorNumberShortcutCancelsIncompleteCommands(_ keys: String) {
    let editor = VimEditor("a 9")
    for key in keys { editor.key(key) }
    editor.key("\u{01}")
    #expect(!editor.dirty && editor.pending.isEmpty && editor.cursor == 0)
    editor.key("\u{18}")
    #expect(editor.text == "a 8")
}

@Test func editorNumberStopsAtTheLastDigitInItsBase() {
    let editor = VimEditor("1920x1089 0b102")
    editor.placeCursor(3)
    editor.key("\u{01}")
    #expect(editor.text == "1921x1089 0b102" && editor.cursor == 3)
    editor.key("$")
    editor.key("\u{01}")
    #expect(editor.text == "1921x1089 0b112" && editor.cursor == 13)
}

@Test func editorNumberChangeRespectsBufferLimit() {
    let editor = VimEditor("9\n" + String(repeating: "a", count: EditorFile.limit - 2))
    editor.key("\u{01}")
    #expect(!editor.dirty && editor.message == "数値を変更すると本文が1 MiBを超えます" && editor.cursor == 0)
    editor.key("\u{18}")
    #expect(editor.text.first == "8")
}

@Test(arguments: [
    ("123", "lv\u{01}", "133", 1),
    ("123", "2lvh\u{18}", "122", 1),
    ("-19", "vl\u{01}", "09", 0),
    ("-19", "lvl\u{01}", "-20", 1),
    ("0x19", "lv2l\u{01}", "0x20", 1),
    ("0x19", "v2l\u{01}", "0x29", 0),
    ("0x19", "v3l\u{01}", "0x1a", 0),
    ("a 12", "v2l\u{01}", "a 22", 0),
    ("a 12", "vl\u{01}", "a 12", 0),
    ("🦉 9\n99 8", "vj\u{01}", "🦉 10\n109 8", 0),
    ("1 2\n3 4\n5 6", "2lv2j0\u{18}", "1 1\n2 4\n4 6", 2),
    ("1 2\n3 4\n5 6", "Gv2k2l\u{18}", "1 1\n2 4\n4 6", 2),
    ("1 2\n3 4\n5 6", "2lV2j3\u{01}", "4 2\n6 4\n8 6", 0),
    ("  89 a 6\n  none\n0x19 test\n  -90\n5 0b11", "V4j2g\u{18}",
     "  87 a 6\n  none\n0x15 test\n  -96\n-3 0b11", 0),
    ("0\n\nnote\n0\n0", "GVggg\u{01}", "1\n\nnote\n2\n3", 0),
])
func editorVisualNumbers(_ text: String, _ keys: String, _ expected: String, _ cursor: Int) {
    let editor = VimEditor(text)
    for key in keys { editor.key(key) }
    #expect(editor.text == expected)
    #expect(editor.mode == .normal && editor.cursor == cursor && editor.pending.isEmpty)
    #expect(editor.dirty == (expected != text))
    editor.key("u")
    #expect(editor.text == text && !editor.dirty)
    editor.key("\u{12}")
    #expect(editor.text == expected)
}

@Test(arguments: [
    ("abc\n1", "v\u{01}j0.", "abc\n2"),
    ("\na5", "v\u{01}j.", "\na5"),
    ("x\n\nx\na5", "vj\u{01}jj.", "x\n\nx\na5"),
    ("x\n\nx\na5", "v$j\u{01}jj.", "x\n\nx\na6"),
    ("9\n99", "v\u{01}j.", "10\n109"),
    ("9\n99", "v$\u{01}j.", "10\n100"),
    ("1 abc 123\n  93\n66\n4   55", "vjl\u{01}j.", "2 abc 123\n  94\n67\n4   55"),
    ("1\n2\n3", "Vj2g\u{01}j3.", "3\n8\n7"),
])
func editorRepeatsVisualNumberChanges(_ text: String, _ keys: String, _ expected: String) {
    let editor = VimEditor(text)
    for key in keys { editor.key(key) }
    #expect(editor.text == expected)
    #expect(editor.mode == .normal)
}

@Test func editorVisualNumbersRejectOversizedChangesAsOneEdit() {
    let editor = VimEditor("1\n9\n" + String(repeating: "あ", count: (EditorFile.limit - 4) / 3))
    for key in "Vj\u{01}" { editor.key(key) }
    #expect(editor.mode == .visualLine && !editor.dirty && !editor.message.isEmpty)
    editor.key("\u{18}")
    #expect(editor.text.hasPrefix("0\n8\n") && editor.mode == .normal)
}

@Test func editorRepeatingOversizedNumberChangeLeavesNoSelection() {
    let editor = VimEditor("a1\na9\n" + String(repeating: "x", count: EditorFile.limit - 6))
    for key in "vl\u{01}j." { editor.key(key) }
    #expect(editor.mode == .normal && editor.cursor == 3)
    #expect(editor.text.hasPrefix("a2\na9\n") && !editor.message.isEmpty)
    editor.key("u")
    #expect(!editor.dirty)
}
