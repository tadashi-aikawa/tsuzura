import Foundation
import Testing
@testable import TsuzuraCore

private func compare(_ head: String, _ text: String, finalNewline: Bool = true) throws -> EditorGitDiff {
    try EditorGitBase(Data(head.utf8)).diff(text: text, finalNewline: finalNewline)
}

@Test func editorGitDiffGroupsHunksOnCurrentRows() throws {
    let diff = try compare("top\nA\nB\nC\nD\nE\nF\nG\nend\n",
                           "top\na\nextra\nB\nD\ne\nG\nend")
    #expect(Array(diff.modified) == [1, 5])
    #expect(Array(diff.added) == [2])
    #expect(Array(diff.deleted) == [4, 6])
    #expect(diff.hunk(at: 1, lineCount: 8) == .init(old: 1..<2, new: 1..<3))
    #expect(diff.hunk(atDeletion: 4) == .init(old: 3..<4, new: 4..<4))
    #expect(diff.hunk(atDeletion: 6) == .init(old: 5..<7, new: 5..<6))
    #expect(diff.hunk(at: 5, lineCount: 8) == diff.hunk(atDeletion: 6))
    #expect(diff.hunk(at: 3, lineCount: 8) == nil)
}

@Test func editorGitDiffKeepsBothEdgesAndEmptyLines() throws {
    let edges = try compare("a\nb\nc\n", "b")
    #expect(Array(edges.deleted) == [0, 1])
    let empty = try compare("a\nb\n", "", finalNewline: false)
    #expect(empty.modified.isEmpty && empty.added.isEmpty)
    #expect(Array(empty.deleted) == [0])
    #expect(Array(try compare("", "").added) == [0])
    #expect(Array(try compare("", "a\n\nb").added) == [0, 1, 2])
    #expect(try compare("", "", finalNewline: false) == EditorGitDiff())
    #expect(Array(try compare("a\n", "a", finalNewline: false).modified) == [0])
    #expect(Array(try compare("a", "a").modified) == [0])
}

@Test func editorGitDiffUsesEditorNewlinesAndLiteralUTF8() throws {
    #expect(try compare("\u{feff}朝\r\n昼\r夜\n", "朝\n昼\n夜") == EditorGitDiff())
    #expect(Array(try compare("が\n", "か\u{3099}").modified) == [0])
    #expect(throws: GitViewError.invalidOutput) { try EditorGitBase(Data([0])) }
}

@Test func editorGitDiffKeepsDistantChangesSeparate() throws {
    let middle = (0..<4000).map(String.init).joined(separator: "\n")
    let diff = try compare("first\n\(middle)\nlast\n", "new\n\(middle)\nchanged\nextra")
    #expect(Array(diff.modified) == [0, 4001])
    #expect(Array(diff.added) == [4002])
    #expect(diff.deleted.isEmpty)
    let rewrite = try compare(String(repeating: "a\n", count: 5000), String(repeating: "b\n", count: 4999))
    #expect(rewrite.modified.count == 5000)
}

@Test func editorGitDiffDoesNotSplitOnUnrelatedRepeatedLines() throws {
    let middle = (0..<1200).map { "func f\($0)() {\n}\n\n" }.joined()
    let additions = String(repeating: "追加\n", count: 17)
    let diff = try compare("first\nkeep\n\(middle)last\n", "new\nkeep\n\(additions)\(middle)changed")
    #expect(Array(diff.modified) == [0, 3619])
    #expect(Array(diff.added) == Array(2..<19))
    #expect(diff.hunk(at: 3619, lineCount: 3620) == .init(old: 3602..<3603, new: 3619..<3620))
    #expect(diff.deleted.isEmpty)
}

@Test func editorGitDiffComparesLongPrefixesOncePerLine() throws {
    let prefix = String(repeating: "x", count: 1000)
    let old = (0..<1000).map { "\(prefix)\($0)" }.joined(separator: "\n")
    let new = (0..<1000).map { "\(prefix)-\($0)" }.joined(separator: "\n")
    let diff = try compare(old, new, finalNewline: false)
    #expect(diff.modified.count == 1000)
}

@Test func editorGitJumpsSkipCurrentHunkAndStopAtEdges() throws {
    let diff = try compare("gone\nkeep\nold\nsame\nend\ngone\n", "keep\nnew\nextra\nsame\nadded\nend")
    func next(_ row: Int) -> Int? { diff.jumpTarget(from: row, forward: true, lineCount: 6) }
    func previous(_ row: Int) -> Int? { diff.jumpTarget(from: row, forward: false, lineCount: 6) }
    #expect(previous(0) == nil)
    #expect(next(0) == 1)
    #expect(previous(2) == 0)
    #expect(next(2) == 4)
    #expect(previous(3) == 1)
    #expect(diff.hunk(at: 4, lineCount: 6) == nil)
    #expect(next(4) == 5)
    #expect(previous(5) == 4)
    #expect(next(5) == nil)
}

@Test func editorGitJumpKeysOnlyStartInNormalMode() {
    let editor = VimEditor("a b\nc")
    for key in "jJkK" {
        #expect(editor.key(" ") == nil)
        #expect(editor.key(key) == .moveGitDiff(forward: key == "j" || key == "J"))
        #expect(editor.pending.isEmpty)
    }
    for key in " \u{1b}f " { editor.key(key) }
    #expect(editor.column == 1)
    for key in "v j" { #expect(editor.key(key) == nil) }
    #expect(editor.row == 1)
    for key in "\u{1b}0i j" { editor.key(key) }
    #expect(editor.text == "a b\n jc")
}

@Test func editorGitPreviewOnlyUsesSpaceDInNormalMode() {
    let editor = VimEditor("one\ntwo")
    #expect(editor.key(" ") == nil)
    #expect(editor.key("d") == .showGitDiff)
    #expect(editor.pending.isEmpty && editor.cursor == 0 && !editor.dirty)
    for keys in ["gd", "2 d", "d d", " \u{1b}d"] {
        for key in keys { #expect(editor.key(key) != .showGitDiff) }
        editor.key("\u{1b}")
        #expect(editor.text == "one\ntwo")
    }
    for key in "i d" { editor.key(key) }
    #expect(editor.text == " done\ntwo")
    let visual = VimEditor("one")
    for key in "v d" { #expect(visual.key(key) != .showGitDiff) }
    #expect(visual.text == "ne")
}

@Test func editorGitRevertKeysOnlyStartInNormalMode() {
    let editor = VimEditor("one")
    for key in "uU" {
        #expect(editor.key(" ") == nil)
        #expect(editor.key(key) == .revertGitHunk)
        #expect(editor.pending.isEmpty)
    }
    for keys in ["2 u", "v u", "i u"] {
        for key in keys { #expect(editor.key(key) != .revertGitHunk) }
        editor.key("\u{1b}")
    }
    #expect(editor.text == " uone")
}

@Test(arguments: [
    ("一\n二\n三\n", "", 0, "一\n二\n三\n"),
    ("", "追加\n", 0, ""),
    ("一\n二\n三", "一\n", 0, "一\n二\n三"),
    ("一\n", "一\n二\n三", 2, "一\n"),
    ("一\n", "一", 0, "一\n"),
    ("一", "一\n", 0, "一"),
    ("一\n二\n三\n", "一\n三\n", 1, "一\n二\n三\n"),
    ("旧\n間\n末\n", "新\n間\n追加\n末\n", 2, "新\n間\n末\n"),
    ("一\n二\n", "一\r\n二\r追加\n", 2, "一\r\n二\r"),
    ("一\n二\n三\n", "一\r\n二\r", 1, "一\r\n二\r三\r\n"),
    ("が\n", "か\u{3099}\n", 0, "が\n")
])
func editorGitRevertPreservesFileFormatAndHistory(_ head: String, _ current: String, _ row: Int, _ expected: String) throws {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(current.utf8).write(to: url)
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    let file = try fs.readEditorFile(url)
    let editor = VimEditor(file: file)
    let base = try EditorGitBase(Data(head.utf8))
    editor.placeCursor(editor.start(of: row))
    let cursor = editor.cursor
    editor.revertGitHunk(base.diff(text: editor.text, finalNewline: editor.hasFinalNewline), base: base)
    #expect(editor.dirty)
    editor.key("u")
    #expect(!editor.dirty && editor.cursor == cursor)
    editor.key("\u{12}")
    let result = try fs.saveEditorFile(file.applyingFormat(of: editor), text: editor.text, force: false)
    editor.markSaved(result)
    #expect(!editor.dirty)
    #expect(try Data(contentsOf: url) == Data(expected.utf8))
    editor.key("u")
    #expect(editor.dirty)
    _ = try fs.saveEditorFile(result.applyingFormat(of: editor), text: editor.text, force: false)
    #expect(try Data(contentsOf: url) == Data(current.utf8))
}

@Test func editorGitRevertHandlesAnEmptyLastEditingLine() throws {
    let editor = VimEditor("a\n")
    let base = try EditorGitBase(Data("a\nb".utf8))
    editor.key("G")
    editor.revertGitHunk(base.diff(text: editor.text, finalNewline: false), base: base)
    #expect(editor.text == "a\nb" && !editor.hasFinalNewline)
    editor.key("u")
    #expect(editor.text == "a\n" && !editor.dirty)
}

@Test func editorGitRevertRefusesAnOversizedResult() throws {
    let first = String(repeating: "a", count: EditorFile.limit / 2)
    let editor = VimEditor("keep\n" + first)
    let base = try EditorGitBase(Data((first + "\nkeep\n").utf8))
    editor.revertGitHunk(base.diff(text: editor.text, finalNewline: false), base: base)
    #expect(!editor.dirty && editor.message.contains("1 MiB"))
}
