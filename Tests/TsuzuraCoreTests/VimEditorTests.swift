import Foundation
import Testing
@testable import TsuzuraCore

@Test func editorKeymapNeedsPlainNormalMode() {
    let editor = VimEditor("abc")
    editor.type("lx")
    let cursor = editor.cursor
    let selection = editor.selection
    #expect(editor.type("g?") == .keymap)
    #expect(editor.pending.isEmpty && editor.mode == .normal)
    #expect(editor.cursor == cursor && editor.selection == selection)
    editor.type("u")
    #expect(editor.text == "abc")
    #expect(editor.type("g?") == .keymap)
    editor.type("\u{12}")
    #expect(editor.text == "ac")
    for prefix in ["i", "v", "V", "d", "c", "y", "gu", "2", ":"] {
        let other = VimEditor("abc")
        other.type(prefix)
        let mode = other.mode
        #expect(other.type("g?") == nil)
        #expect(other.mode == mode)
        #expect(other.text == (prefix == "i" ? "g?abc" : "abc"))
    }
}

@Test func editorCyclesThroughNonOverlappingMatchesInBothDirections() {
    let editor = VimEditor("aaaaa")
    editor.type("/aa\r")
    #expect(editor.cursor == 2 && !editor.searchWrapped)
    editor.type("9999999999999999999999n")
    #expect(editor.cursor == 0 && editor.searchWrapped)
    editor.type("?aa\r")
    #expect(editor.cursor == 2 && editor.searchWrapped)
    editor.type("N")
    #expect(editor.cursor == 0 && editor.searchWrapped)
    editor.type("/aaaaa\rnN")
    #expect(editor.cursor == 0)
}

private extension VimEditor {
    @discardableResult func type(_ keys: String) -> Action? {
        var result: Action?
        for key in keys { result = self.key(key) }
        return result
    }
}

@Test func sharedEditorsKeepPositionsInsideMultilineChanges() {
    let writer = VimEditor((1...100).map { "line \($0)" }.joined(separator: "\n"))
    let reader = VimEditor(sharing: writer)
    reader.type("50Gll")
    writer.type("ggVG>")
    #expect(reader.row == 49 && reader.column == 2)
    writer.type("u")
    #expect(reader.row == 49 && reader.column == 2)
    writer.type("gggUG")
    #expect(reader.row == 49 && reader.column == 2)
    writer.type("ggVGd")
    #expect(reader.cursor == 0)
    writer.type("u")
    #expect(reader.row == 49 && reader.column == 2)
}

@Test(arguments: [("2GOx\u{1b}", 2), ("1Gyyp", 2), ("2GyyP", 2), ("1Gddu", 1),
                  ("2Gox\u{1b}", 1), ("2Gix\u{1b}", 1)])
func sharedEditorsKeepTheOriginalEmptyLine(_ keys: String, _ expected: Int) {
    let writer = VimEditor("one\n\nthree")
    let reader = VimEditor(sharing: writer)
    reader.type("j")
    writer.type(keys)
    #expect(reader.row == expected)
}

@Test func sharedEditorsDistinguishRestoringLinesAboveAndBelowAnEmptyLine() throws {
    let writer = VimEditor("a\n\nb\n")
    let reader = VimEditor(sharing: writer)
    reader.type("j")
    writer.type("3GdGu")
    #expect(reader.row == 1)

    let changed = VimEditor("a\n\nc")
    let peer = VimEditor(sharing: changed)
    peer.type("j")
    changed.type("j")
    let base = try EditorGitBase(Data("a\nx\ny\n\nc".utf8))
    changed.revertGitHunk(base.diff(text: changed.text, finalNewline: false), base: base)
    #expect(peer.text == "a\nx\ny\n\nc" && peer.row == 3)
}

@Test func sharedEditorsAdjustJumpsWhenJoiningLines() {
    let writer = VimEditor("one\ntwo\nthree")
    let reader = VimEditor(sharing: writer)
    reader.type("jG")
    writer.type("J")
    reader.type("\u{0f}")
    #expect(reader.row == 0 && reader.column == 4)
}

@Test func editorDisplayLineMotionsUseCountsAndKeepLogicalMotionsSeparate() {
    let editor = VimEditor("abcdefghijkl\nnext")
    var steps = [Int]()
    func type(_ keys: String) {
        for key in keys {
            editor.key(key, displayLineTarget: { step, operating in
                #expect(!operating)
                steps.append(step)
                let offset = editor.cursor + step * 4
                return (0..<12).contains(offset) ? offset : nil
            })
        }
    }
    type("2gj")
    #expect(editor.cursor == 8 && editor.row == 0)
    type("gk")
    #expect(editor.cursor == 4)
    type("g\u{1b}j")
    #expect(editor.row == 1)
    type("k")
    #expect(editor.cursor == 4)
    type("vgj")
    #expect(editor.selection == NSRange(location: 4, length: 5))
    type("\u{1b}gg")
    #expect(editor.row == 0 && !editor.dirty)
    #expect(steps == [2, -1, 1])
}

@Test func editorDisplayLineOperatorsAreExclusiveAndRepeatAtTheNewPosition() {
    let editor = VimEditor("abcdefghijkl")
    func type(_ keys: String) {
        for key in keys {
            editor.key(key, displayLineTarget: { step, operating in
                #expect(operating)
                let offset = editor.cursor + step * 3
                return (0..<editor.text.utf16.count).contains(offset) ? offset : nil
            })
        }
    }
    type("dgk")
    #expect(!editor.dirty)
    type("y2gj")
    #expect(editor.register.text == "abcdef" && !editor.register.linewise)
    type("dgj")
    #expect(editor.text == "defghijkl")
    type(".")
    #expect(editor.text == "ghijkl")
    type("2u")
    #expect(editor.text == "abcdefghijkl")
}

@Test func editorDisplayLineOperatorsAdjustExclusiveLineStarts() {
    let editor = VimEditor("abcde\nfghij")
    editor.type("yg")
    editor.key("j", displayLineTarget: { _, _ in 6 })
    #expect(editor.register.linewise && editor.register.text == "abcde\n")
    editor.type("2ldg")
    editor.key("j", displayLineTarget: { _, _ in 6 })
    #expect(editor.text == "ab\nfghij")
}

@Test func editorTogglesCaseByCharacterAndStopsAtLineEnd() {
    let editor = VimEditor("a🐈Bかe\u{301}！z\n\nNext")
    editor.type("~")
    #expect(editor.text == "A🐈Bかe\u{301}！z\n\nNext" && editor.cursor == 1)
    editor.type("4~")
    #expect(editor.text == "A🐈bかE\u{301}！z\n\nNext" && editor.column == 5)
    editor.type("999999999999999999999~")
    #expect(editor.text == "A🐈bかE\u{301}！Z\n\nNext" && editor.column == 6)
    editor.type("j~")
    #expect(editor.row == 1 && editor.column == 0)
    editor.type("3u")
    #expect(!editor.dirty && editor.cursor == 0)
    editor.type("2.")
    #expect(editor.text == "A🐈Bかe\u{301}！z\n\nNext" && editor.column == 2)
}

@Test func editorRepeatsCaseOperatorsAndCancelsPendingInput() {
    let editor = VimEditor("a b c d e f\nGH iJ")
    editor.type("gU")
    #expect(editor.pending == "gU" && !editor.dirty)
    editor.type("\u{1b}guq")
    #expect(editor.pending.isEmpty && !editor.dirty)
    editor.type("2gU2w")
    #expect(editor.text == "A B C D e f\nGH iJ")
    editor.type("4w2.")
    #expect(editor.text == "A B C D E F\nGH iJ")
    editor.type("j0guiww.")
    #expect(editor.text == "A B C D E F\ngh ij")
}

@Test func editorRepeatsVisualCaseBySelectionShape() {
    let editor = VimEditor("ab\ncdef\nxyz\nfoo")
    editor.type("vjlU")
    #expect(editor.text == "AB\nCDef\nxyz\nfoo")
    editor.type("jj.")
    #expect(editor.text == "AB\nCDef\nXYZ\nFOo")
    editor.type("ggVjujj.")
    #expect(!editor.dirty)
}

@Test func editorCaseChangesUseSingleUnicodeScalars() {
    let editor = VimEditor("ßİﬃée\u{301}🐈あıǅΣ")
    editor.type("2~")
    #expect(editor.text == "ẞiﬃée\u{301}🐈あıǅΣ" && editor.cursor == 2)
    editor.type("g~$")
    #expect(editor.text == "ẞiﬃÉE\u{301}🐈あIǄσ")
    editor.type("guu")
    #expect(editor.text == "ßiﬃée\u{301}🐈あiǆσ")
    let greek = VimEditor("ᾳᾼ")
    greek.type("g~~")
    #expect(greek.text == "ᾼᾳ")
}

@Test func editorCasePreservesOriginalVisualSizeAcrossShortRepeats() {
    let editor = VimEditor("abcde\nfg\nhijkl")
    editor.type("v4lUu")
    #expect(editor.cursor == 0 && !editor.dirty)
    editor.type(".j0.j0.")
    #expect(editor.text == "ABCDE\nFG\nHIJKL")
    let lines = VimEditor("a\nb\nc\nd\ne")
    lines.type("VjUG.3G.")
    #expect(lines.text == "A\nB\nC\nD\nE")
}

@Test func editorCaseFailedBackwardMotionPreservesDotAndParagraphKeepsIndent() {
    let editor = VimEditor("abc\ndef\n    Hi\n\nend")
    editor.type("~0gubj0.")
    #expect(editor.text.hasPrefix("Abc\nDef"))
    editor.type("j^gu}")
    #expect(editor.text == "Abc\nDef\n    hi\n\nend")
    #expect(editor.row == 2 && editor.column == 4)
}

@Test func editorCaseRepeatsUnchangedRangesButNotFailedMotions() {
    let editor = VimEditor("1ab\nABC\nxyz")
    editor.type("~.")
    #expect(editor.text == "1Ab\nABC\nxyz" && editor.cursor == 2)
    editor.type("jgUUguf!j.")
    #expect(editor.text == "1Ab\nABC\nXYZ")
    editor.type("uu")
    #expect(!editor.dirty)
}

@Test func editorCaseHonorsSearchAndLineMotionCursors() {
    let editor = VimEditor("  ab\n  cd\nef")
    editor.type("lgUU")
    #expect(editor.cursor == 1 && editor.text == "  AB\n  cd\nef")
    editor.type("j0gub")
    #expect(editor.cursor == 2 && !editor.dirty)
    editor.type("jlgUk")
    #expect(editor.cursor == 3 && editor.text == "  AB\n  CD\nef")
    editor.type("gu/ef\r")
    #expect(editor.cursor == 3 && editor.text == "  Ab\n  cd\nef")
    editor.type("0v$gUj")
    #expect(editor.row == 1 && editor.column == 0)
}

@Test func editorRejectsCaseGrowthAtomicallyAndKeepsPreviousChange() {
    let text = "aȺb" + String(repeating: " ", count: EditorFile.limit - 4)
    let editor = VimEditor(text)
    editor.type("~vlu")
    #expect(editor.message.contains("1 MiB") && editor.mode == .normal)
    #expect(editor.text.hasPrefix("AȺb"))
    editor.type("0.")
    #expect(!editor.dirty && editor.cursor == 1)
    let oversized = VimEditor(text + "!")
    oversized.type("~")
    #expect(oversized.text.hasPrefix("AȺb") && oversized.message.isEmpty)
}

@Test(arguments: [
    ("gUiw", "  ABC DEf\n  xyZ", 2), ("gu$", "  abc def\n  xyZ", 3),
    ("g~w", "  abC DEf\n  xyZ", 3), ("gUj", "  ABC DEF\n  XYZ", 3),
    ("gUU", "  ABC DEF\n  xyZ", 2), ("guu", "  abc def\n  xyZ", 2),
    ("g~~", "  AbC deF\n  xyZ", 2), ("g~g~", "  AbC deF\n  xyZ", 2),
    ("gUgU", "  ABC DEF\n  xyZ", 2), ("gugu", "  abc def\n  xyZ", 2),
    ("vhu", "  abc DEf\n  xyZ", 2), ("vlU", "  aBC DEf\n  xyZ", 3),
    ("vl~", "  abC DEf\n  xyZ", 3), ("vlg~", "  abC DEf\n  xyZ", 3),
    ("Vgu", "  abc def\n  xyZ", 0), ("VjgU", "  ABC DEF\n  XYZ", 0),
])
func editorChangesCaseWithoutWritingRegister(_ keys: String, _ expected: String, _ cursor: Int) {
    let editor = VimEditor("  aBc DEf\n  xyZ")
    editor.type("yy3l" + keys)
    #expect(editor.mode == .normal && editor.pending.isEmpty)
    #expect(editor.text == expected && editor.cursor == cursor)
    #expect(editor.register == .init("  aBc DEf\n", linewise: true))
    editor.type("u")
    #expect(!editor.dirty)
    editor.type("\u{12}")
    #expect(editor.text == expected)
}

private func commentEditor(_ text: String, extension ext: String = "swift") throws -> VimEditor {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString + "." + ext)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(text.utf8).write(to: url)
    return VimEditor(file: try LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }.readEditorFile(url))
}

@Test func editorCommentsParagraphWithoutJoiningTheNextOne() throws {
    let text = "  一\n    // 二\n \t\n三"
    let editor = try commentEditor(text)
    editor.type("yyjgcap")
    #expect(editor.text == "  // 一\n  //   // 二\n \t\n三")
    #expect(editor.cursor == 2 && editor.register == .init("  一\n", linewise: true))
    editor.type("u")
    #expect(editor.text == text && !editor.dirty)
    editor.type("\u{12}gcap")
    #expect(editor.text == text && !editor.dirty)
}

@Test func editorCommentsVisualRowsAndRepeatsByHeight() throws {
    let editor = try commentEditor("\t🐈\n  二\n三\n四\n五")
    editor.type("jvkgc")
    #expect(editor.mode == .normal && editor.text == "// \t🐈\n//   二\n三\n四\n五")
    editor.type("jj.")
    #expect(editor.text == "// \t🐈\n//   二\n// 三\n// 四\n五")
    editor.type("Vjgcgg.")
    #expect(!editor.dirty)
}

@Test func editorCommentsWithCountsMotionsAndCancellation() throws {
    let editor = try commentEditor("a\nb\nc\nd\ne")
    editor.type("gc")
    #expect(editor.pending == "gc" && !editor.dirty)
    editor.type("\u{1b}gcag")
    #expect(editor.pending.isEmpty && !editor.dirty)
    editor.type("2gc2c")
    #expect(editor.text == "// a\n// b\n// c\n// d\ne")
    editor.type("u2.")
    #expect(editor.text == "// a\n// b\nc\nd\ne")
    editor.type("gcjGgcgg")
    #expect(editor.text == "// a\n// b\n// c\n// d\n// e")
    editor.type("gcGgc/d\r")
    #expect(editor.text == "// a\n// b\n// c\nd\ne")
}

@Test(arguments: [
    ("py", "# 猫"), ("ts", "// 猫"), ("lua", "-- 猫"), ("sql", "-- 猫"), ("ini", "; 猫"),
    ("md", "<!-- 猫 -->"), ("css", "/* 猫 */"), ("jsonc", "// 猫"),
])
func editorCommentUsesFileSyntax(_ ext: String, _ expected: String) throws {
    let editor = try commentEditor("\t猫", extension: ext)
    editor.type("gcc")
    #expect(editor.text == "\t" + expected)
    editor.type("gcc")
    #expect(!editor.dirty)
}

@Test func editorCommentKeepsDirectivesAndRecognizesCompactComments() throws {
    let script = VimEditor("#!/usr/bin/env python3\nprint(1)")
    script.type("gcG")
    #expect(script.text == "# #!/usr/bin/env python3\n# print(1)")
    script.type("gcG")
    #expect(!script.dirty)
    let editor = try commentEditor("  //猫\n\t//  a  \n\n  //")
    editor.type("gcG")
    #expect(editor.text == "  猫\n\t a  \n\n")
    let css = try commentEditor(" /**/ \n/*a*/  \n/* b  */", extension: "css")
    css.type("gcG")
    #expect(css.text == "\na  \nb ")
    let doc = try commentEditor("/// 説明")
    doc.type("gcc")
    #expect(doc.text == "// /// 説明")
    doc.type("gcc")
    #expect(!doc.dirty)
}

@Test func editorCommentOnBlankRowsReplacesPreviousDotCommand() throws {
    let editor = try commentEditor("x\n\nb\nc")
    editor.type("ddgccj.")
    #expect(editor.text == "\n// b\nc")
    let visual = try commentEditor("a\nb\n\n\nc\nd")
    visual.type("Vjgcjj.")
    #expect(visual.row == 2 && visual.mode == .normal)
    visual.type("jj.")
    #expect(visual.text == "// a\n// b\n\n\n// c\n// d")
}

@Test func editorCommentRestoresCursorAfterAbortedVisualRepeat() throws {
    let editor = try commentEditor("a\nb\ncat\n/*/\ne", extension: "css")
    editor.type("Vjgcjjl.")
    #expect(editor.row == 2 && editor.column == 1 && editor.mode == .normal)
    #expect(editor.text == "/* a */\n/* b */\ncat\n/*/\ne")
}

@Test(arguments: ["md", "html"])
func editorCommentsDoubleHyphensOutsideXML(_ ext: String) throws {
    let editor = try commentEditor("npm run --watch\n| --- |", extension: ext)
    editor.type("gcap")
    #expect(editor.text == "<!-- npm run --watch -->\n<!-- | --- | -->")
    editor.type("gcap")
    #expect(!editor.dirty)
}

@Test(arguments: [("css", "/*/"), ("css", "/* a */ b /* c */"), ("md", "a --> b"), ("html", "--!>"), ("xml", "a -- b")])
func editorCommentRejectsDelimiterCollisionsAtomically(_ ext: String, _ line: String) throws {
    let editor = try commentEditor("a\n" + line, extension: ext)
    editor.type("gccuggVjgc")
    #expect(!editor.dirty && !editor.message.isEmpty && editor.mode == .normal)
    editor.type("gg.")
    #expect(editor.dirty)
}

@Test func editorCommentRejectsUnknownLanguagesAndOversizedEdits() throws {
    let unknown = try commentEditor("{}", extension: "json")
    unknown.type("gcc")
    #expect(!unknown.dirty && !unknown.message.isEmpty)
    let blank = try commentEditor(" \t\n\nx")
    blank.type("gcj")
    #expect(!blank.dirty)
    let full = try commentEditor("猫\n" + String(repeating: "a", count: EditorFile.limit - 9))
    full.type("gcG")
    #expect(!full.dirty && full.message.contains("1 MiB"))
}

@Test func editorShiftsCountedLinesWithoutChangingTheRegister() {
    let editor = VimEditor("一\n   二\n\n  \n五")
    editor.type("yy2>2>")
    #expect(editor.text == "    一\n       二\n\n      \n五")
    #expect(editor.cursor == 4 && editor.register == .init("一\n", linewise: true))
    editor.type("u")
    #expect(!editor.dirty)
    editor.type("\u{12}G<gg")
    #expect(editor.text == "一\n   二\n\n  \n五")
    #expect(editor.cursor == 0 && !editor.dirty)
    editor.type("G99>>")
    #expect(editor.text.hasSuffix("\n    五"))
}

@Test func editorShiftsRowsCoveredByMotionsAndObjects() {
    let editor = VimEditor("{\n猫🐈\n魚\n}\n\n外")
    editor.type(">i{")
    #expect(editor.text == "{\n    猫🐈\n    魚\n}\n\n外" && editor.cursor == 6)
    editor.type("u>%")
    #expect(editor.text == "    {\n    猫🐈\n    魚\n    }\n\n外")
    editor.type("<ip>/}\r")
    #expect(editor.text == "    {\n    猫🐈\n    魚\n}\n\n外")
    editor.type("u>w")
    #expect(editor.text == "    {\n猫🐈\n魚\n}\n\n外")
    editor.type("uj>b")
    #expect(editor.text == "    {\n猫🐈\n魚\n}\n\n外")
}

@Test func editorShiftsVisualRowsAndRepeatsByLineCount() {
    let editor = VimEditor("abcdef\nb\nc\nd\ne")
    editor.type("jvk2>")
    #expect(editor.mode == .normal && editor.cursor == 8)
    editor.type("jj.")
    #expect(editor.text == "        abcdef\n        b\n        c\n        d\ne")
    editor.type("Vj2<")
    #expect(editor.text == "        abcdef\n        b\nc\nd\ne")
    editor.type("gg.")
    #expect(!editor.dirty)
}

@Test func editorIgnoresBackwardWordShiftsAtTheStartOfTheBuffer() {
    let editor = VimEditor("a\nb")
    editor.type(">b>B")
    #expect(!editor.dirty)
    editor.type(">>0<b<Bj.")
    #expect(editor.text == "    a\n    b")
}

@Test func editorRepeatsShiftsAndCancelsUnfinishedMotions() {
    let editor = VimEditor("a\nb\nc\nd")
    editor.type(">j2j2.")
    #expect(editor.text == "    a\n    b\n    c\n    d")
    editor.type("u<\u{1b}>fz")
    #expect(editor.pending.isEmpty && editor.text == "    a\n    b\nc\nd")
    editor.type("<<gg.")
    #expect(editor.text == "a\n    b\nc\nd")
}

@Test func editorPreservesIndentTabsThatFitAndClampsAtColumnZero() {
    let editor = VimEditor("\t\tx\n  \ty\n  z\n\tw")
    editor.type(">G")
    #expect(editor.text == "\t\t    x\n  \t    y\n      z\n\t    w")
    editor.type("<G")
    #expect(!editor.dirty)
    editor.type("<G")
    #expect(editor.text == "\t    x\n    y\nz\n    w")
    editor.type("VG99999999999999999999999<")
    #expect(editor.text == "x\ny\nz\nw")
}

@Test func editorRejectsOversizedIndentShiftsAtomically() {
    let editor = VimEditor("a\nb")
    editor.type("VG99999999999999999999999>")
    #expect(!editor.dirty && editor.message.contains("1 MiB"))
    let full = VimEditor("\tx\n" + String(repeating: "a", count: EditorFile.limit - 6) + "猫")
    full.type("<<")
    #expect(!full.dirty && full.message.contains("1 MiB"))
    full.type(">G")
    #expect(!full.dirty && full.message.contains("1 MiB"))
}

@Test func editorCompletesDistinctBufferWordsInSearchOrder() throws {
    let text = "CompOne compTwo compone compThree"
    let editor = VimEditor(text)
    editor.placeCursor(9)
    editor.key("?")
    let reverse = try #require(editor.wordCompletion(for: "a comp"))
    #expect(reverse.leadingText == "a ")
    #expect(reverse.candidates() == ["compTwo", "CompOne", "compThree"])
    editor.type("\u{1b}/")
    #expect(editor.wordCompletion(for: "comp")?.candidates() == ["compTwo", "compone", "compThree"])
    #expect(editor.wordCompletion(for: "comp!") == nil)
    #expect(editor.wordCompletion(for: "") == nil)
    #expect(editor.wordCompletion(for: "zzz")?.candidates().isEmpty == true)
    let many = VimEditor((0..<55).map { "w\($0)" }.joined(separator: " "))
    many.key("/")
    #expect(many.wordCompletion(for: "w")?.candidates() == (0..<50).map { "w\($0)" })
}

@Test func editorSharesPrefixHistoryAndPreservesWholeWordSearches() {
    let history = EditorSearchHistory()
    let first = VimEditor("alpha alpha", searchHistory: history)
    for i in 0..<101 { first.type("/term\(i)\r") }
    first.type("/alpine\r/alpha\r/other\r#")
    let second = VimEditor("alpha alphabet alpha", searchHistory: history)
    #expect(second.searchStatus.isEmpty && !second.hasSearchHighlights)
    second.key("n")
    #expect(second.column == 15 && second.searchStatus == "W [2/2]")
    second.key("N")
    #expect(second.column == 0 && second.searchStatus == "W [1/2]")
    second.type("?al")
    #expect(second.recallSearch(older: true) == "alpha")
    #expect(second.searchStatus == "[3/3]")
    #expect(second.recallSearch(older: true) == "alpine")
    #expect(second.recallSearch(older: false) == "alpha")
    #expect(second.recallSearch(older: false) == "al")
    second.type("\u{1b}?\\<")
    #expect(second.recallSearch(older: true) == #"\<alpha\>"#)
    #expect(second.searchStatus == "[2/2]")
    second.key("\r")
    second.key("n")
    #expect(second.cursor == 0 && second.searchStatus == "[1/2]")
    let all = history.browsing(prefix: "").entries
    #expect(all.count == 100 && all.first == #"\<alpha\>"#)
    #expect(all.contains("alpha") && !all.contains("term0"))
    second.type(#"/\<alpha\>"# + "\r")
    #expect(second.column == 15 && second.searchStatus == "[2/2]")
}

@Test func editorPreviewsAndRecallsEachWordBoundaryIndependently() {
    let editor = VimEditor("xfoo foobar foo")
    editor.type(#"/\<fo"#)
    #expect(editor.cursor == 5 && editor.searchStatus == "[1/2]")
    editor.type(#"o\>"#)
    #expect(editor.cursor == 12 && editor.searchStatus == "[1/1]")
    editor.type("\r0/")
    #expect(editor.recallSearch(older: true) == #"\<foo\>"#)
    editor.type("\u{7f}\u{7f}")
    #expect(editor.cursor == 5 && editor.searchStatus == "[1/2]")
    editor.type("\rn")
    #expect(editor.cursor == 12)

    editor.type(#"0/foo\>"#)
    #expect(editor.cursor == 1 && editor.searchStatus == "[1/2]")
    editor.type("\rn")
    #expect(editor.cursor == 12)
    editor.type("?")
    #expect(editor.recallSearch(older: true) == #"foo\>"#)
    #expect(editor.cursor == 1)
    #expect(editor.recallSearch(older: true) == #"\<foo"#)
    #expect(editor.cursor == 5)
}

@Test func editorChangesSearchMatchesOneAtATimeAndUndoesEachChange() {
    let editor = VimEditor("foo a FOO!\nxxfoo")
    editor.type("/foo\rlcgn")
    #expect(editor.mode == .insert && editor.cursor == 6)
    #expect(editor.text == "foo a !\nxxfoo")
    #expect(editor.register == .init("FOO", linewise: false))
    editor.type("日本語です\u{1b}.")
    #expect(editor.text == "foo a 日本語です!\nxx日本語です")
    editor.key(".")
    #expect(editor.text == "日本語です a 日本語です!\nxx日本語です")
    editor.key(".")
    #expect(editor.mode == .normal && editor.pending.isEmpty)
    editor.key("u")
    #expect(editor.text == "foo a 日本語です!\nxx日本語です")
    editor.type("2u")
    #expect(editor.text == "foo a FOO!\nxxfoo" && !editor.dirty)
}

@Test func editorRepeatsSearchOperatorsWithTheLatestPatternAndCount() {
    let editor = VimEditor("foo foobar foo foo foo")
    editor.type("*c2gnX\u{1b}")
    #expect(editor.text == "foo foobar foo X foo")
    editor.type("1.")
    #expect(editor.text == "foo foobar foo X X")
    editor.type("/bar\r.")
    #expect(editor.text == "foo fooX foo X X")
    editor.type("/foo\rdgn.")
    #expect(editor.text == " fooX  X X")
}

@Test func editorSearchObjectsHaveFixedDirectionsAndRespectCharacterBoundaries() {
    let editor = VimEditor("a 👨‍👩‍👦 b 👩 c 👩")
    editor.type("?👩\r0cgnX\u{1b}")
    #expect(editor.text == "a X b 👩 c 👩")
    editor.type("n")
    #expect(editor.column == 10)
    editor.type("cgNY\u{1b}.")
    #expect(editor.text == "a X b Y c Y")
}

@Test func editorSelectsAndExtendsSearchMatches() {
    let editor = VimEditor("a foo b foo c foo")
    editor.type("/foo\r\u{1b}gn")
    #expect(editor.mode == .visual && editor.selection == NSRange(2..<5))
    #expect(editor.cursor == 4 && editor.hasSearchHighlights)
    editor.type("gn")
    #expect(editor.selection == NSRange(2..<11))
    editor.type("\u{1b}0gN")
    #expect(editor.selection == NSRange(14..<17) && editor.cursor == 14 && editor.searchWrapped)
    editor.type("gN")
    #expect(editor.selection == NSRange(8..<17))
}

@Test func editorSelectsToTheStartOfMatchesBeforeTheAnchor() {
    let editor = VimEditor("a foo b foo c foo")
    editor.type("/foo\r$v0gn")
    #expect(editor.selection == NSRange(2..<17))
    editor.type("\u{1b}nngngn")
    #expect(editor.selection == NSRange(2..<15) && editor.searchWrapped)
    editor.type("\u{1b}ngNgn")
    #expect(editor.selection == NSRange(10..<15) && editor.cursor == 14)
}

@Test func editorFailedSearchObjectsLeaveTheLastChangeAndRegisterIntact() {
    let editor = VimEditor("abc")
    editor.type("xcgn")
    #expect(editor.mode == .normal && editor.pending.isEmpty)
    editor.type("/missing\rcgndgn")
    #expect(editor.text == "bc" && editor.cursor == 0 && editor.mode == .normal)
    #expect(editor.register.text == "a")
    editor.key(".")
    #expect(editor.text == "c")
}

@Test func editorSearchesWordBoundariesWithoutLiteralText() {
    let editor = VimEditor("a b\ncd")
    editor.type(#"/\<"#)
    #expect(editor.cursor == 2 && editor.searchStatus == "[2/3]")
    editor.type("\rn")
    #expect(editor.cursor == 4)
    editor.type("gg0" + #"/\>"#)
    #expect(editor.cursor == 1 && editor.searchStatus == "[1/3]")
    editor.type("\rnn")
    #expect(editor.cursor == 5 && editor.searchStatus == "[3/3]")
    editor.type(#"/\<\>"#)
    #expect(editor.searchStatus == "一致する文字列がありません")
}

@Test func editorShowsSearchOrdinalInDocumentOrderUntilEscape() {
    let editor = VimEditor("abc abc abc")
    editor.type("?abc")
    #expect(editor.searchStatus == "[3/3]")
    editor.type("\rn")
    #expect(editor.searchStatus == "[2/3]")
    editor.key("#")
    #expect(editor.searchStatus == "[1/3]")
    editor.key("N")
    #expect(editor.searchStatus == "[2/3]")
    editor.type("/absent")
    #expect(editor.searchStatus == "一致する文字列がありません")
    editor.key("\u{1b}")
    #expect(editor.searchStatus == "[2/3]")
    editor.key("\u{1b}")
    #expect(editor.searchStatus.isEmpty)
    editor.type("3n")
    #expect(editor.searchStatus == "W [2/3]")
    editor.key("N")
    #expect(editor.searchStatus == "[3/3]")
    editor.key("*")
    #expect(editor.searchStatus == "W [1/3]")
    editor.key("#")
    #expect(editor.searchStatus == "W [3/3]")
    editor.type("/abc\r")
    #expect(editor.searchStatus == "W [1/3]")
}

@Test func editorSearchesNearestKeywordAndRecordsTheOriginalJump() {
    let editor = VimEditor(" -- ab\nabc AB\nab")
    editor.type("2*")
    #expect(editor.row == 2 && editor.column == 0)
    editor.key("\u{0f}")
    #expect(editor.cursor == 0)
    editor.key("#")
    #expect(editor.row == 2)
    editor.key("n")
    #expect(editor.row == 1 && editor.column == 4)
    editor.key("N")
    #expect(editor.row == 2)
    let symbol = VimEditor(" -- +---")
    symbol.key("*")
    #expect(symbol.cursor == 5)
    let japanese = VimEditor("漢字かな 漢字数 漢字のみ")
    japanese.key("*")
    #expect(japanese.column == 9)
    let blank = VimEditor(" \nword")
    blank.key("*")
    #expect(blank.cursor == 0)
    let emoji = VimEditor("👨‍👩‍👦 👩")
    emoji.type("/👩\r")
    #expect(emoji.column == 2)
    emoji.key("n")
    #expect(emoji.cursor == 0)
    emoji.key("n")
    #expect(emoji.column == 2)
}

@Test func editorSearchRejectsStaleScansAndSlicesDenseMatches() async throws {
    let editor = VimEditor(String(repeating: "x", count: 1024 * 1024))
    editor.key("/")
    editor.setSearchInput("x", deferringScan: true)
    let scan = try #require(editor.searchScan)
    let dense = try #require(await scan.run())
    editor.setSearchInput("xx", deferringScan: true)
    #expect(!editor.apply(dense, from: scan))
    editor.setSearchInput("x", deferringScan: true)
    let fresh = try #require(editor.searchScan)
    #expect(editor.apply(dense, from: fresh))
    editor.updateSearchCursor()
    #expect(editor.cursor == 1)
    editor.key("\r")
    let tail = NSRange(location: 1_048_572, length: 4)
    #expect(editor.searchHighlights(in: tail).count == 4)
    editor.type("x")
    let edited = try #require(editor.searchScan)
    #expect(editor.apply(try #require(await edited.run()), from: edited))
    #expect(editor.searchHighlights(in: tail).count == 3)
}

@Test func editorPreviewsFromOriginalCursorAndCommitsOperatorFromThere() {
    let editor = VimEditor("aaa\nab\nabc")
    editor.type("d/ab")
    #expect(editor.cursor == 4)
    editor.key("c")
    #expect(editor.cursor == 7)
    editor.key("z")
    #expect(editor.cursor == 0)
    editor.key("\u{1b}")
    #expect(editor.text == "aaa\nab\nabc")
    editor.type("d/abc\r")
    #expect(editor.text == "abc")
}

@Test(arguments: [
    ("diW", "  c.d e-f\nnext"), ("daW", "c.d e-f\nnext"), ("d2aW", "e-f\nnext"),
    ("d2iW", "c.d e-f\nnext"), ("d3iW", " e-f\nnext"), ("dE", "  c.d e-f\nnext"),
    ("d2W", "e-f\nnext"), ("2WldB", "a-b  c.d -f\nnext"),
    ("cWX\u{1b}", "X  c.d e-f\nnext"), ("viWd", "  c.d e-f\nnext"),
    ("vWd", ".d e-f\nnext"), ("2WdaW", "a-b  c.d\nnext"),
    ("viWiWd", "c.d e-f\nnext"), ("viWaWd", " e-f\nnext"),
    ("WvhaWd", ".d e-f\nnext"), ("WvhiWd", "a-b.d e-f\nnext"),
])
func editorSupportsWhitespaceDelimitedWords(_ keys: String, _ result: String) {
    let editor = VimEditor("a-b  c.d e-f\nnext")
    editor.type(keys)
    #expect(editor.text == result)
}

@Test(arguments: [
    ("a\n\nb", "jdaW", "a", "\nb\n", true),
    ("a\n\nb", "jyaW", "a\n\nb", "\nb", false),
    ("a\n\n\nb", "jdaW", "a\nb", "\n\n", true),
    ("a b\n  c d", "$d2aW", "a d", " b\n  c", false),
    ("a b\nc d", "$d2aW", "a d", "b\nc ", false),
    ("a  \n\n  b", "ld2aW", "a", "  \n\n  b", false),
])
func editorAroundWORDHandlesLineBreaks(
    _ original: String, _ keys: String, _ expected: String, _ register: String, _ linewise: Bool
) {
    let editor = VimEditor(original)
    editor.type(keys)
    #expect(editor.text == expected)
    #expect(editor.register == VimEditor.Register(register, linewise: linewise))
}

@Test func editorAroundWordHandlesLineBreaks() {
    let fromEmptyLine = VimEditor("a\n\nb")
    fromEmptyLine.type("jdaw")
    #expect(fromEmptyLine.text == "a")
    #expect(fromEmptyLine.register == .init("\nb\n", linewise: true))

    let counted = VimEditor("a b\n  c d")
    counted.type("$d2aw")
    #expect(counted.text == "a d")
    #expect(counted.register == .init(" b\n  c", linewise: false))
}

@Test(arguments: ["b", "B"])
func editorBackwardWordMotionFromLineStartKeepsTheNewline(_ motion: String) {
    let editor = VimEditor("ab cd\nef")
    editor.type("jd" + motion)
    #expect(editor.text == "ab \nef")
    #expect(editor.register == .init("cd", linewise: false))

    let counted = VimEditor("ab cd\nef")
    counted.type("j2d" + motion)
    #expect(counted.text == "ef")
    #expect(counted.register == .init("ab cd\n", linewise: true))
}

@Test(arguments: ["b", "B"])
func editorBackwardWordYankFromLineStartKeepsTheStartColumn(_ motion: String) {
    let text = "  ab\nef"
    let editor = VimEditor(text)
    editor.type("jy" + motion)
    #expect(editor.text == text)
    #expect(editor.register == .init("  ab\n", linewise: true))
    #expect(editor.row == 0 && editor.column == 2)
}

@Test(arguments: [
    ("src\n  ab\nef", "yiwjj_b", "src\n  srcab\nef"),
    ("src\n  ab\nef", "yiwjj_B", "src\n  srcab\nef"),
    ("src\nab\nef", "yiwjj_b", "src\nsrc\nef"),
    ("src\n ab cd\nef", "yiwjj_b", "src\n ab src\nef"),
    ("src\n  ab\n cd\nef", "yiwG_2b", "src\nsrc\nef"),
])
func editorReplacesBackwardWordFromLineStart(_ text: String, _ keys: String, _ expected: String) {
    let editor = VimEditor(text)
    editor.type(keys)
    #expect(editor.text == expected)
    #expect(editor.register == .init("src", linewise: false))
    editor.key("u")
    #expect(editor.text == text)
}

@Test(arguments: ["w", "W"])
func editorForwardWordMotionStopsOnAnEmptyLineAfterTrailingSpaces(_ motion: String) {
    let editor = VimEditor("a  \n\nb")
    editor.type("l" + motion)
    #expect(editor.row == 1 && editor.column == 0)
}

@Test(arguments: [
    ("foo bar baz", "wvawawd", "foo ", "bar baz"),
    ("x y z", "$vbawd", "", "x y z"),
    ("foo bar baz qux", "wvaw2awd", "foo ", "bar baz qux"),
    ("foo bar\n baz", "wvawawd", "foo", " bar\n baz"),
    ("a-b c-d e-f", "$vb2awd", "a-b c-", "d e-f"),
])
func editorAroundWordExtendsVisualSelection(
    _ original: String, _ keys: String, _ expected: String, _ register: String
) {
    let editor = VimEditor(original)
    editor.type(keys)
    #expect(editor.text == expected)
    #expect(editor.register == .init(register, linewise: false))
}

@Test(arguments: [
    ("src dst end", "yiwW_iwW.", "src src src", "src", false),
    ("src dst end", "yiwW_iwW_iw", "src src src", "src", false),
    ("  src\n  dst end", "yyj^_iw", "  src\n    src end", "  src\n", true),
    ("  src\nsecond\n  dst end", "2yy2j^_iw", "  src\nsecond\n    src\nsecond end", "  src\nsecond\n", true),
    ("src\n one\n two\nthree", "yiwj2__", "src\nsrc\nthree", "src", false),
    ("src\n one\n two\nthree", "yiwj_j", "src\nsrc\nthree", "src", false),
    ("  src\n  one", "yyj__", "  src\n  src", "  src\n", true),
    ("src\none\ntwo\nthree", "yiwj__j2.", "src\nsrc\nsrc", "src", false),
])
func editorReplacesWithRegister(_ text: String, _ keys: String, _ result: String, _ value: String, _ linewise: Bool) {
    let editor = VimEditor(text)
    editor.type(keys)
    #expect(editor.text == result)
    #expect(editor.register == VimEditor.Register(value, linewise: linewise))
    editor.type("u")
    #expect(editor.text != result)
    #expect(editor.register == VimEditor.Register(value, linewise: linewise))
}

@Test func editorRejectsOversizedRegisterReplacementBeforeEditing() {
    let editor = VimEditor("a-b")
    editor.register = .init(String(repeating: "木", count: EditorFile.limit / 3 + 1), linewise: false)
    editor.type("_iW")
    #expect(editor.text == "a-b" && !editor.dirty)
    #expect(editor.message.contains("1 MiB"))
}

@Test(arguments: [
    ("yapgP", "  abc\ndef\n\n    xyz", "  abc\ndef\n\n  abc\ndef\n\n    xyz", 3, 0),
    ("yip2gp", "  abc\ndef", "  abc\n  abc\ndef\n  abc\ndef\ndef", 5, 0),
    ("yipGgp", "  abc\ndef\n\nxyz", "  abc\ndef\n\nxyz\n  abc\ndef", 5, 0),
    ("ylj2gp", "🍎\nabc", "🍎\na🍎🍎bc", 1, 3),
    ("yljgP", "🍎\nabc", "🍎\n🍎abc", 1, 1),
    ("ylj$gp", "🍎\nabc", "🍎\nabc🍎", 1, 3),
    ("vjygggp", "abc\ndef", "aabc\ndbc\ndef", 1, 1),
])
func editorMovesPastPut(_ keys: String, _ text: String, _ expected: String, _ row: Int, _ column: Int) {
    let editor = VimEditor(text)
    editor.type(keys)
    #expect(editor.text == expected)
    #expect(editor.row == row && editor.column == column)
    editor.type("u")
    #expect(editor.text == text)
}

@Test func editorRepeatsGPutAndResetsThePreferredColumn() {
    let editor = VimEditor("one\n  two\nthree")
    editor.type("yy$gp")
    #expect(editor.row == 2 && editor.column == 0)
    editor.type("j.")
    #expect(editor.text == "one\none\n  two\nthree\none")
    #expect(editor.row == 4 && editor.column == 0)
    editor.type("u")
    #expect(editor.row == 3 && editor.column == 0)
}

@Test(arguments: [
    ("yiwjviwgp", "src\none two", "src\nsrc two", "one", false, 1, 3),
    ("yyjviwgP", "src\none two", "src\n\nsrc\n two", "one", false, 3, 0),
    ("yyjVgP", "src\none\n  last", "src\nsrc\n  last", "one\n", true, 2, 0),
    ("yiwjVgp", "src\none", "src\nsrc", "one\n", true, 1, 0),
    ("yiwjV2gp", "src\none\n  last", "src\nsrc\nsrc\n  last", "one\n", true, 3, 0),
    ("yiwWviwp", "src dst end", "src src end", "dst", false, 0, 6),
    ("yiwWviwP", "src dst end", "src src end", "src", false, 0, 6),
    ("yiwWviw2P", "src dst end", "src srcsrc end", "src", false, 0, 9),
    ("yiwWviwPw.", "src dst end", "src src src", "src", false, 0, 10),
    ("yyj^viwp", "  src\n  dst end", "  src\n  \n  src\n end", "dst", false, 2, 2),
    ("yyj^viwP", "  src\n  dst end", "  src\n  \n  src\n end", "  src\n", true, 2, 2),
    ("yyjvllP", "  src\none", "  src\n\n  src\n", "  src\n", true, 2, 2),
    ("yiwjVp", "src\n one\n two", "src\nsrc\n two", " one\n", true, 1, 0),
    ("yiwjVP", "src\n one", "src\nsrc", "src", false, 1, 0),
    ("yyjVp", " src\n one", " src\n src", " one\n", true, 1, 1),
])
func editorPutsOverVisualSelection(
    _ keys: String, _ text: String, _ result: String, _ value: String, _ linewise: Bool, _ row: Int, _ column: Int
) {
    let editor = VimEditor(text)
    editor.type(keys)
    #expect(editor.text == result)
    #expect(editor.register == VimEditor.Register(value, linewise: linewise))
    #expect(editor.mode == .normal)
    #expect(editor.row == row && editor.column == column)
}

@Test func editorVisualPutWritesRegisterOnlyAfterSizeCheck() {
    let editor = VimEditor("text")
    let register = VimEditor.Register(String(repeating: "木", count: EditorFile.limit / 3 + 1), linewise: false)
    editor.register = register
    var writes = 0
    editor.didWriteRegister = { _ in writes += 1 }
    editor.type("viwp")
    #expect(editor.text == "text" && !editor.dirty)
    #expect(editor.register == register && writes == 0)
    #expect(editor.mode == .visual && editor.message.contains("1 MiB"))
}

@Test(arguments: [
    ("abc def", "viwp", " def", "abc", false),
    ("abc def", "viwP", " def", "", false),
    ("src\ndst\nx", "jVp", "src\n\nx", "dst\n", true),
    ("src\ndst\nx", "jVjp", "src\n", "dst\nx\n", true),
    ("src\ndst\nx", "jVP", "src\n\nx", "", false),
    ("src\ndst\nx", "VGp", "", "src\ndst\nx\n", true),
    ("abc\ndef", "GVp", "abc\n", "def\n", true),
    ("abc\ndef", "GVP", "abc\n", "", false),
])
func editorPutsEmptyRegisterOverVisualSelection(
    _ original: String, _ keys: String, _ expected: String, _ register: String, _ linewise: Bool
) {
    let editor = VimEditor(original)
    editor.type(keys)
    #expect(editor.text == expected && editor.mode == .normal)
    #expect(editor.register == VimEditor.Register(register, linewise: linewise))
    editor.key("u")
    #expect(editor.text == original)
}

@Test func editorAlignsCurrentLineWithoutMovingCursorOrSelection() {
    let editor = VimEditor("first\nsecond\nthird")
    editor.type("jlv")
    let cursor = editor.cursor, selection = editor.selection
    editor.key("z")
    #expect(editor.pending == "z" && editor.scrollRequest == nil)
    editor.key("z")
    #expect(editor.scrollRequest == .center)
    editor.type("zt")
    #expect(editor.scrollRequest == .top)
    editor.type("zb")
    #expect(editor.scrollRequest == .bottom)
    #expect(editor.cursor == cursor && editor.selection == selection)
    editor.type("z\u{1b}")
    #expect(editor.pending.isEmpty && editor.scrollRequest == nil)
}

@Test(arguments: [
    ("before (a (b) c) after", "%", 0, 15),
    ("[one\n  [two]\n]\nlast", "%", 2, 0),
    ("[one\n  [two]\n]\nlast", "3G%", 0, 0),
    ("x [ (\n)", "%", 0, 0),
    ("x {y}\n", "l%", 0, 4),
    (#"( ")" )"#, "%", 0, 3),
    (#"( \) )"#, "%", 0, 3),
    ("( '(' )", "%", 0, 0),
    (#"("(")"#, "%", 0, 0),
    (#"a "(" b)"#, "%", 0, 7),
    ("12345\n  aaaaa\n     bbbb\n  c\n  d", "2l40%", 1, 2),
    ("(text)", "101%", 0, 0),
])
func editorMovesToMatchingBrackets(_ text: String, _ keys: String, _ row: Int, _ column: Int) {
    let editor = VimEditor(text)
    editor.type(keys)
    #expect(editor.row == row && editor.column == column)
}

@Test func editorUsesBracketMotionInOperatorsSelectionsAndJumpList() {
    let text = "x [{a}\nb] tail"
    let editor = VimEditor(text)
    editor.type("l%")
    #expect(editor.row == 1 && editor.column == 1)
    editor.key("\u{0f}")
    #expect(editor.row == 0 && editor.column == 1)
    editor.key("\t")
    #expect(editor.row == 1 && editor.column == 1)

    for keys in ["2ld%", "2lv%d", "2lv%od"] {
        let deleting = VimEditor(text)
        deleting.type(keys)
        #expect(deleting.text == "x  tail")
    }
}

@Test(arguments: [
    ("d%", "\nz", "  {\n    a\n  }"),
    ("^d%", "  \nz", "{\n    a\n  }"),
])
func editorDeletesBracketMotionCharacterwise(_ keys: String, _ text: String, _ register: String) {
    let editor = VimEditor("  {\n    a\n  }\nz")
    editor.type(keys)
    #expect(editor.text == text)
    #expect(editor.register == VimEditor.Register(register, linewise: false))
}

@Test(arguments: ["　", "\u{0c}"])
func editorIndentIncludesOnlyASCIISpacesAndTabs(_ nonIndent: String) {
    let text = " \t\(nonIndent)本文\n\nnext"
    let motion = VimEditor(text)
    motion.type("^")
    #expect(motion.column == 2)
    for keys in ["cc", "cip"] {
        let editor = VimEditor(text)
        editor.type(keys + "X\u{1b}")
        #expect(editor.text == " \tX\n\nnext")
    }
    let backward = VimEditor("prefix\n\n \t\(nonIndent)本文\nafter")
    backward.type("Gc{X\u{1b}")
    #expect(backward.text == "prefix\nX\nafter")
}

private let deleteUndoPositions: [(String, Int, Int)] = [
    ("j5lddu", 1, 5), ("2j2ldku", 1, 2), ("j5lVjdu", 1, 0), ("5j3ldapu", 4, 0),
]

@Test(arguments: deleteUndoPositions)
func editorRestoresNeovimCursorPositionWhenUndoingLineDeletes(_ keys: String, _ row: Int, _ column: Int) {
    let body = "  abc\n    def\nghi\n\n  jkl\n  mno\n\npqr"
    let editor = VimEditor(body)
    editor.type(keys)
    #expect(editor.text == body)
    #expect(editor.row == row)
    #expect(editor.column == column)
}

@Test func editorUsesColumnZeroAfterDeletingAVisualParagraphSelectedOnATab() {
    let editor = VimEditor("\t\n\nx y\n")
    editor.type("1j0Vkipd")
    #expect(editor.text == "x y\n")
    #expect(editor.row == 0 && editor.column == 0)
    editor.type("u")
    #expect(editor.text == "\t\n\nx y\n")
    #expect(editor.row == 0 && editor.column == 0)
}

// Neovim 0.12.7で閉じたかどうかと、BufWritePostが実行されたかを確認した結果。
private let closeCommands: [(String, VimEditor.Action?, String, VimEditor.Mode)] = [
    ("ZZ", .close(force: false), "text", .normal), ("2ZZ", .close(force: false), "text", .normal),
    ("xZZ", .save(force: false, close: true), "ext", .normal),
    ("ZQ", .close(force: true), "text", .normal), ("xZQ", .close(force: true), "ext", .normal),
    (":x\r", .close(force: false), "text", .normal), ("x:x\r", .save(force: false, close: true), "ext", .normal),
    (":wq\r", .save(force: false, close: true), "text", .normal), ("x:wq\r", .save(force: false, close: true), "ext", .normal),
    ("Zx", nil, "text", .normal), ("Z\u{1b}x", nil, "ext", .normal),
    ("vZZ", nil, "text", .visual), ("dZZ", nil, "text", .normal),
]

@Test(arguments: closeCommands)
func editorCloseActionsMatchNeovim(_ keys: String, _ action: VimEditor.Action?, _ text: String, _ mode: VimEditor.Mode) {
    let editor = VimEditor("text")
    #expect(editor.type(keys) == action)
    #expect(editor.text == text)
    #expect(editor.pending.isEmpty)
    #expect(editor.mode == mode)
}

@Test func editorWaitsForTheSecondZCommandKey() {
    let editor = VimEditor("text")
    #expect(editor.key("Z") == nil)
    #expect(editor.pending == "Z")
    #expect(editor.key("x") == nil)
    #expect(editor.pending.isEmpty)
    #expect(editor.text == "text")
    #expect(editor.key("x") == nil)
    #expect(editor.text == "ext")
}

private let yankRanges: [(String, VimEditor.YankedRange?)] = [
    ("yy", .lines(0...0)), ("2yy", .lines(0...1)), ("yw", .characters(NSRange(location: 0, length: 4))),
    ("yip", .lines(0...0)), ("vly", .characters(NSRange(location: 0, length: 2))),
    ("Vjy", .lines(0...1)), ("Gyip", .lines(2...3)), ("jyip", .lines(1...1)),
    ("y/two\r", .characters(NSRange(location: 0, length: 4))),
    ("d}", nil), ("dip", nil), ("cw", nil), ("x", nil), ("y{", nil),
]

@Test(arguments: yankRanges)
func editorReportsOnlyYankedRanges(_ keys: String, _ expected: VimEditor.YankedRange?) {
    let editor = VimEditor("one two\n\n木😀\nlast")
    var reported: [VimEditor.YankedRange] = []
    editor.didYank = { reported.append($0) }
    editor.type(keys)
    #expect(reported == (expected.map { [$0] } ?? []))
}

@Test func editorYankingPreservesTheUndoAndRedoHistory() {
    let editor = VimEditor("one two")
    editor.type("xuyy")
    #expect(editor.text == "one two" && !editor.dirty)
    editor.type("\u{12}")
    #expect(editor.text == "ne two" && editor.dirty)
}

// Neovim 0.12.7 の --headless -u NONE -i NONE で確認したカーソルと選択。
private let paragraphMovements: [ParagraphMovement] = [
    .init("}", 2), .init("2}", 7), .init("3}", 9, 3), .init("4}", 0),
    .init("3j0{", 0), .init("4j0{", 3), .init("G0{", 7), .init("2j0}", 7),
    .init("v}", 2, anchor: 0, mode: .visual), .init("vip", 1, anchor: 0, mode: .visualLine),
    .init("vap", 3, anchor: 0, mode: .visualLine), .init("vipip", 3, anchor: 0, mode: .visualLine),
    .init("v2ap", 5, anchor: 0, mode: .visualLine), .init("4j0vjip", 6, anchor: 4, mode: .visual),
    .init("4j0vkap", 0, anchor: 4, mode: .visual), .init("G0vap", 9, anchor: 7, mode: .visualLine),
    .init("G0v2ip", 9, anchor: 9, mode: .visual),
]

@Test(arguments: paragraphMovements)
private func editorParagraphMovements(_ test: ParagraphMovement) {
    let editor = VimEditor(paragraphSample)
    editor.type(test.keys)
    #expect(editor.row == test.row)
    #expect(editor.column == test.column)
    #expect(editor.mode == test.mode)
    if let anchor = test.anchor {
        let start = min(anchor, test.row), end = max(anchor, test.row)
        #expect(editor.selection.location == editor.start(of: start))
        if editor.mode == .visualLine {
            let upper = end + 1 == editor.lineCount ? editor.text.utf16.count : editor.start(of: end + 1)
            #expect(NSMaxRange(editor.selection) == upper)
        }
    }
}

private let paragraphSample = "  Axyz\nBxyz\n\n\nCxyz\n \t\nDxyz\n\n  Exyz\nFxyz"

private struct ParagraphMovement: Sendable {
    let keys: String
    let row: Int
    let column: Int
    let anchor: Int?
    let mode: VimEditor.Mode

    init(_ keys: String, _ row: Int, _ column: Int = 0, anchor: Int? = nil, mode: VimEditor.Mode = .normal) {
        self.keys = keys
        self.row = row
        self.column = column
        self.anchor = anchor
        self.mode = mode
    }
}

@Test(arguments: [
    ["^y}", "  Axyz\nBxyz\n", "V"], ["3ly}", "xyz\nBxyz", "v"],
    ["4j0y{", "\n", "V"], ["4j02ly{", "\nCx", "v"],
    ["G0y}", "Fxyz", "v"], ["8j0^y}", "Exyz\nFxyz", "v"],
    ["yip", "  Axyz\nBxyz\n", "V"], ["yap", "  Axyz\nBxyz\n\n\n", "V"],
    ["2yip", "  Axyz\nBxyz\n\n\n", "V"], ["2y2ip", "  Axyz\nBxyz\n\n\nCxyz\n \t\n", "V"],
    ["5j0yip", " \t\n", "V"], ["2j0yap", "\n\nCxyz\n", "V"],
    ["5j02yap", " \t\nDxyz\n\n  Exyz\nFxyz\n", "V"],
    ["Gyap", "\n  Exyz\nFxyz\n", "V"], ["Gy2ip", "", "v"], ["y9ap", "", "v"],
    ["vipipy", "  Axyz\nBxyz\n\n\n", "V"], ["v}y", "  Axyz\nBxyz\n\n", "v"],
    ["V}y", "  Axyz\nBxyz\n\n", "V"],
]) func editorParagraphYanks(_ test: [String]) {
    let editor = VimEditor(paragraphSample)
    editor.type(test[0])
    #expect(editor.register == VimEditor.Register(test[1], linewise: test[2] == "V"))
    #expect(!editor.dirty)
}

@Test(arguments: [
    [paragraphSample, "d}", "\n\nCxyz\n \t\nDxyz\n\n  Exyz\nFxyz"],
    [paragraphSample, "3ld}", "  A\n\n\nCxyz\n \t\nDxyz\n\n  Exyz\nFxyz"],
    [paragraphSample, "^c}X\u{1b}", "  X\n\n\nCxyz\n \t\nDxyz\n\n  Exyz\nFxyz"],
    [paragraphSample, "8j0^d}", "  Axyz\nBxyz\n\n\nCxyz\n \t\nDxyz\n"],
    [paragraphSample, "dap.", "Dxyz\n\n  Exyz\nFxyz"],
    [paragraphSample, "d}.", "\n  Exyz\nFxyz"],
    [paragraphSample, "vipd.", "Cxyz\n \t\nDxyz\n\n  Exyz\nFxyz"],
    ["  A\n\n  B\n\n    C\n\nD\n\n    E", "cipX\u{1b}}j.", "  X\n\n  X\n\n    C\n\nD\n\n    E"],
    ["A\nB\n\n", "Gdip", "A\nB"], ["A\nB\n\n", "Gdap", "A\nB\n\n"],
    ["", "cipX\u{1b}", "X"],
]) func editorParagraphEdits(_ test: [String]) {
    let editor = VimEditor(test[0])
    editor.type(test[1])
    #expect(editor.text == test[2])
}

@Test func editorParagraphDeletesKeepNeovimsColumnAndLinewiseRegister() {
    let backward = VimEditor("Axyz\n\n  Bxyz  \nCxyz  ")
    backward.type("2j0$d{")
    #expect(backward.text == "Axyz\nCxyz  ")
    #expect(backward.register == VimEditor.Register("\n  Bxyz  \n", linewise: true))
    #expect(backward.row == 1 && backward.column == 5)

    let around = VimEditor("Abcd\n\nBcde\n\n  Cxyz")
    around.type("2ldap")
    #expect(around.text == "Bcde\n\n  Cxyz")
    #expect(around.row == 0 && around.column == 2)
}

@Test func editorParagraphRepeatsADeletionAtTheBufferBoundary() {
    let beginning = VimEditor("one\n\ntwo")
    beginning.type("iX\u{1b}ud{.")
    #expect(beginning.text == "one\n\ntwo")

    let end = VimEditor("one")
    end.type("dip.")
    #expect(end.text.isEmpty)
    #expect(end.register == VimEditor.Register("one\n", linewise: true))

    let remainingBlankLine = VimEditor("\none\n\n")
    remainingBlankLine.type("jvapd.")
    #expect(remainingBlankLine.text.isEmpty)
    #expect(remainingBlankLine.register == VimEditor.Register("\n", linewise: true))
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
    ["a `b c` d", "di`", "a `` d"], ["a `b` c", "da`", "a c"], ["a `b` c", "2di`", "a  c"],
    ["a `b` c", "ci`中\u{1b}", "a `中` c"], ["a `b` c", "yi`$p", "a `b` cb"], ["a `b` c", "vi`y$p", "a `b` cb"],
    ["`a` x `b`", "4ldi`", "`a``b`"], ["a `b\nc` d", "di`", "a `b\nc` d"],
    ["a `b`", "3lva`d", "a"],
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
    editor.viewportRows = 6
    editor.type("\u{04}")
    #expect(editor.row == 3)
    #expect(editor.scrollRequest == .halfPage(topRow: nil))
    editor.type("\u{15}")
    #expect(editor.row == 0)
}

@Test func editorCountedHalfPageKeepsTheStepUntilTheViewportChanges() {
    let editor = VimEditor(String(repeating: "abc\n", count: 90) + "last")
    editor.viewportRows = 24
    editor.type("30G2l3\u{04}")
    #expect(editor.row == 32 && editor.column == 2)
    editor.type("\u{15}")
    #expect(editor.row == 29 && editor.column == 2)
    editor.viewportRows = 10
    editor.type("\u{04}")
    #expect(editor.row == 34 && editor.column == 2)
    editor.type("100\u{15}")
    #expect(editor.row == 24 && editor.column == 2)
    editor.type("d\u{04}")
    #expect(editor.row == 24 && !editor.dirty && editor.scrollRequest == nil)
    editor.type("G\u{04}")
    #expect(editor.row == 90 && editor.scrollRequest == nil)
}

@Test func editorHalfPageKeepsContextWhenLeavingABufferEdge() {
    let editor = VimEditor(String(repeating: "abc\n", count: 119) + "last")
    editor.viewportRows = 20
    editor.key("\u{04}", viewportTop: 0)
    #expect(editor.row == 15)
    #expect(editor.scrollRequest == .halfPage(topRow: 10))
    editor.key("G")
    editor.key("\u{15}", viewportTop: 100)
    #expect(editor.row == 104)
    #expect(editor.scrollRequest == .halfPage(topRow: 90))
}

@Test(arguments: ["", "v", "V"])
func editorHalfPageShortcutsShareTheCountAndPreserveTheSelection(_ selectionKey: String) throws {
    let editor = VimEditor(String(repeating: "abc\n", count: 100))
    editor.viewportRows = 20
    editor.type("40G2l" + selectionKey)
    let initialMode = editor.mode
    let initialSelection = editor.selection
    let down = try #require(KeyStroke("d", modifiers: .command).editorHalfPageCharacter)
    let up = try #require(KeyStroke("u", modifiers: .control).editorHalfPageCharacter)
    #expect(down == KeyStroke("d", modifiers: .control).editorHalfPageCharacter)
    #expect(up == KeyStroke("u", modifiers: .command).editorHalfPageCharacter)

    editor.key("3")
    editor.key(down, viewportTop: 30)
    #expect(editor.row == 42 && editor.column == 2 && editor.mode == initialMode)
    #expect(editor.scrollRequest == .halfPage(topRow: 33))
    if !selectionKey.isEmpty {
        #expect(editor.selection.location == initialSelection.location && editor.selection.length == initialSelection.length + 12)
    }
    editor.key(up, viewportTop: 33)
    #expect(editor.row == 39 && editor.column == 2 && editor.selection == initialSelection)
    #expect(editor.scrollRequest == .halfPage(topRow: 30))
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
