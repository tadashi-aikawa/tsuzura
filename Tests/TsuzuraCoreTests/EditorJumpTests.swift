import Foundation
import Testing
@testable import TsuzuraCore

@Test func editorJumpLabelsInReadingOrderAndEntersForward() {
    let active = UUID(), other = UUID()
    var jump = EditorJump(lines: [
        .init(pane: active, offset: 5, text: "猫🐦foo Foo foo"),
        .init(pane: other, offset: 0, text: "Foo"),
    ], active: active, cursor: 12, op: nil, count: 1, source: "     猫🐦foo Foo foo")
    #expect(jump.input(KeyStroke("f")) == .update)
    #expect(jump.matches.map(\.range.location) == [8, 12, 16, 0])
    #expect(jump.matches.compactMap(\.label) == ["a", "s", "d", "f"])
    #expect(jump.input(KeyStroke("o")) == .update)
    #expect(jump.input(KeyStroke("\r")) == .move(.init(pane: active, offset: 16)))
    #expect(jump.input(KeyStroke("f")) == .move(.init(pane: other, offset: 0)))
}

@Test func editorJumpUsesSmartCaseAndAvoidsLabelsThatContinueAnyMatch() {
    let id = UUID()
    var jump = EditorJump(lines: [.init(pane: id, offset: 0, text: "xxxA XXs xxD")],
                          active: id, cursor: 10, op: nil, count: 1, source: "xxxA XXs xxD")
    #expect(jump.input(KeyStroke("x")) == .update)
    #expect(jump.input(KeyStroke("x")) == .update)
    #expect(jump.matches.map(\.range.location) == [0, 1, 5, 9])
    #expect(jump.matches.compactMap(\.label).allSatisfy { !"xasd".contains($0) })
    let label = jump.matches[1].label
    #expect(jump.input(KeyStroke("S")) == .update)
    #expect(jump.matches.isEmpty)
    #expect(jump.input(KeyStroke("\r")) == .update)
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(jump.matches[1].label == label)
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.matches.map(\.range) == [NSRange(location: 1, length: 3)])
    #expect(jump.input(KeyStroke("\r")) == .move(.init(pane: id, offset: 1)))
}

@Test func editorJumpKeepsUpperAndLowerCaseLabelsDistinct() {
    let id = UUID()
    var jump = EditorJump(lines: [.init(pane: id, offset: 8, text: String(repeating: "a ", count: 60))],
                          active: id, cursor: 8, op: nil, count: 2, source: ("        " + String(repeating: "a ", count: 60)) as NSString)
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.matches.compactMap(\.label).count == 52)
    #expect(jump.input(KeyStroke("\r")) == .move(.init(pane: id, offset: 12)))
    #expect(jump.input(KeyStroke("A")) == .move(.init(pane: id, offset: 60)))
    #expect(jump.input(KeyStroke("a")) == .move(.init(pane: id, offset: 8)))
}

@Test(arguments: [true, false])
func editorJumpDoesNotTurnAContinuationIntoALabelOnScroll(scrollBeforeTyping: Bool) {
    let id = UUID()
    var jump = EditorJump(lines: [.init(pane: id, offset: 0, text: "fast")],
                          active: id, cursor: 0, op: "d", count: 1, source: "fast\nfoo")
    if !scrollBeforeTyping { #expect(jump.input(KeyStroke("f")) == .update) }
    jump.refresh(lines: [.init(pane: id, offset: 5, text: "foo")])
    if scrollBeforeTyping { #expect(jump.input(KeyStroke("f")) == .update) }
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.query == "fa" && jump.matches.isEmpty)
}

@Test func editorJumpReservesTheRestOfAnOffscreenWord() {
    let id = UUID()
    var jump = EditorJump(lines: [.init(pane: id, offset: 0, text: "fast")],
                          active: id, cursor: 0, op: "d", count: 1, source: "fast\nfab fab",
                          otherSources: ["factor"])
    #expect(jump.input(KeyStroke("f")) == .update)
    jump.refresh(lines: [.init(pane: id, offset: 5, text: "fab fab")])
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.matches.allSatisfy { $0.label != "c" && $0.label != "s" })
    #expect(jump.input(KeyStroke("s")) == .update)
    #expect(jump.query == "fas" && jump.matches.isEmpty)
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(jump.input(KeyStroke("c")) == .update)
    #expect(jump.query == "fac")
}

@Test func editorJumpFallsBackToThePreviousVisibleMatchBeforeWrapping() {
    let id = UUID()
    for (body, expected) in [("-\nx\nx\n-\n-", 2), ("x\nx\nx\n-\n-", 4), ("-\nx\nx\n-\nx", 4)] {
        var jump = EditorJump(lines: [.init(pane: id, offset: 2, text: "x"), .init(pane: id, offset: 4, text: "x")],
                              active: id, cursor: 6, op: "d", count: 1, source: body as NSString)
        #expect(jump.input(KeyStroke("x")) == .update)
        #expect(jump.input(KeyStroke("\r")) == .move(.init(pane: id, offset: expected)))
    }
}

@Test func editorJumpRespectsVimArgumentsAndOperatorRanges() {
    let editor = VimEditor("abc s\n123")
    editor.key("f")
    #expect(editor.key("s") == nil && editor.cursor == 4)
    editor.key("r")
    #expect(editor.key("s") == nil && editor.cursor == 4)
    editor.key("y")
    #expect(editor.key("s") == .jump(op: "y", count: 1))
    editor.jump(to: 1, op: "y")
    #expect(editor.register.text == "bc s")
    #expect(editor.mode == .normal && editor.cursor == 1)
    editor.key("g")
    editor.key("U")
    #expect(editor.key("s") == .jump(op: "gU", count: 1))
    editor.jump(to: 2, op: "gU")
    #expect(editor.text == "aBC s\n123")
    editor.key("u")
    #expect(editor.text == "abc s\n123")
    editor.key("0")
    editor.key("d")
    #expect(editor.key("s") == .jump(op: "d", count: 1))
    editor.jump(to: 1, op: "d")
    #expect(editor.text == "c s\n123")
    editor.key(".")
    #expect(editor.text == "s\n123")
    editor.key("i")
    editor.key("s")
    #expect(editor.text == "ss\n123")
}

@Test func editorJumpSupportsReplacingWithTheRegisterAndChangingText() {
    let editor = VimEditor("123456")
    editor.register = .init("ab", linewise: false)
    editor.key("_")
    #expect(editor.key("s") == .jump(op: "_", count: 1))
    editor.jump(to: 1, op: "_")
    #expect(editor.text == "ab3456")
    for key in "l3." { editor.key(key) }
    #expect(editor.text == "abab56")
    #expect(editor.mode == .normal)
    editor.key("c")
    #expect(editor.key("s") == .jump(op: "c", count: 1))
    editor.jump(to: 5, op: "c")
    #expect(editor.mode == .insert)
    for key in "猫\u{1b}" { editor.key(key) }
    #expect(editor.text == "aba猫")
    editor.key("u")
    #expect(editor.text == "abab56")
}

@Test func editorJumpPreservesSearchAndExtendsVisualSelection() {
    let editor = VimEditor("one\nfoo\nbar\nfoo")
    for key in "/foo\r" { editor.key(key) }
    #expect(editor.key("s") == .jump(op: nil, count: 1))
    editor.jump(to: 8, op: nil)
    editor.key("\u{0f}")
    #expect(editor.cursor == 4)
    editor.key("\t")
    #expect(editor.cursor == 8)
    editor.key("n")
    #expect(editor.cursor == 12)
    editor.key("V")
    editor.jump(to: 9, op: nil)
    #expect(editor.mode == .visualLine && editor.selection == NSRange(location: 8, length: 7))
    editor.key("v")
    editor.jump(to: 13, op: nil)
    #expect(editor.mode == .visual && editor.selection == NSRange(location: 12, length: 2))
}
