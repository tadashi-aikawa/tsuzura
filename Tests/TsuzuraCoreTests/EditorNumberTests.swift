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
