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
    #expect(diff.deleted.isEmpty)
}

@Test func editorGitDiffComparesLongPrefixesOncePerLine() throws {
    let prefix = String(repeating: "x", count: 1000)
    let old = (0..<1000).map { "\(prefix)\($0)" }.joined(separator: "\n")
    let new = (0..<1000).map { "\(prefix)-\($0)" }.joined(separator: "\n")
    let diff = try compare(old, new, finalNewline: false)
    #expect(diff.modified.count == 1000)
}
