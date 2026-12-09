import Testing
@testable import TsuzuraCore

private let back = "\u{0f}"
private let forward = "\t"
private let body = "first one\ntwo needle\n\nfour\nfive seven\n\nseven needle\neight\n\nten needle\neleven\nlast"

private struct JumpScenario: Sendable {
    let steps: [(keys: String, row: Int, column: Int)]
    init(_ steps: [(String, Int, Int)]) { self.steps = steps }
}

// Neovim 0.12.7を設定なしで起動して得た、各キー操作後の行番号と列。
private let jumpScenarios: [JumpScenario] = [
    .init([(back, 1, 0), (forward, 1, 0), ("j", 2, 0), ("w", 2, 4), (back, 2, 4)]),
    .init([("$", 1, 8), (back, 1, 8), ("j", 2, 9), ("j", 3, 0), ("j", 4, 3)]),
    .init([("$", 1, 8), (forward, 1, 8), ("j", 2, 9), ("j", 3, 0), ("j", 4, 3)]),
    .init([("G", 12, 0), (back, 1, 0), ("$", 1, 8), (back, 1, 8), ("j", 2, 9)]),
    .init([("G", 12, 0), (back, 1, 0), ("$", 1, 8), (forward, 12, 0), ("k", 11, 0)]),
    .init([("4G", 4, 0), ("7G", 7, 0), ("G", 12, 0), ("3" + back, 1, 0),
           ("2" + forward, 7, 0), (forward, 12, 0), (forward, 12, 0), ("9" + back, 12, 0)]),
    .init([("4G", 4, 0), ("7G", 7, 0), ("G", 12, 0), ("9" + back, 12, 0),
           (forward, 12, 0), (back, 7, 0), ("9" + forward, 7, 0), (forward, 12, 0)]),
    .init([("4G", 4, 0), ("7G", 7, 0), ("G", 12, 0), ("2" + back, 4, 0),
           ("5G", 5, 0), (forward, 5, 0), (back, 4, 0), (back, 12, 0), (back, 7, 0)]),
    .init([("4G", 4, 0), ("2l", 4, 2), ("7G", 7, 2), ("4gg", 4, 2), ("0", 4, 0),
           ("G", 12, 0), (back, 4, 0), (back, 7, 2), (back, 1, 0)]),
    .init([("/needle\r", 2, 4), ("n", 7, 6), ("N", 2, 4), ("?first\r", 1, 0), ("5G", 5, 0),
           ("{", 3, 0), ("}", 6, 0), (back, 3, 0), (back, 5, 0), ("2" + forward, 6, 0)]),
    .init([("/missing\r", 1, 0), ("n", 1, 0), (back, 1, 0), ("5G", 5, 0), ("/missing\r", 5, 0), (back, 1, 0)]),
    .init([("4G", 4, 0), ("8G", 8, 0), ("2G", 2, 0), ("oNEW\u{1b}", 3, 2), (back, 9, 0), (back, 5, 0)]),
    .init([("4G", 4, 0), ("8G", 8, 0), ("2G", 2, 0), ("dd", 2, 0), (back, 7, 0), (back, 3, 0)]),
    .init([("4G", 4, 0), ("8G", 8, 0), ("4G", 4, 0), ("dd", 4, 0), ("u", 4, 0), (back, 5, 0), (back, 8, 0)]),
    .init([("5G", 5, 0), ("4l", 5, 4), ("7G", 7, 4), ("5G", 5, 4), ("Onew\u{1b}", 5, 2),
           (back, 8, 4), (back, 6, 4)]),
    .init([("G", 12, 0), ("4l", 12, 3), ("gg", 1, 3), ("11j", 12, 3), ("dd", 11, 3),
           (back, 11, 3), (back, 1, 0), (forward, 1, 0)]),
    .init([(":5\r", 5, 0), (back, 5, 0), ("G", 12, 0), (back, 5, 0), (back, 5, 0), (forward, 12, 0)]),
    .init([("3G", 3, 0), (":5\r", 5, 0), (back, 1, 0), (forward, 5, 0)]),
]

private func type(_ keys: String, in editor: VimEditor) {
    for key in keys { editor.key(key) }
}

@Test(arguments: jumpScenarios)
private func editorJumpListMatchesNeovim(_ scenario: JumpScenario) {
    let editor = VimEditor(body)
    for step in scenario.steps {
        type(step.keys, in: editor)
        #expect(editor.row + 1 == step.row && editor.column == step.column, "\(step.keys.debugDescription)")
    }
}

@Test(arguments: ["ggdG", "Gdgg", "ggVGd", "gg10dd", "G$vgg0d"])
func editorJumpListAfterUndoingWholeBufferDeletionMatchesNeovim(_ delete: String) {
    let body = (1...10).map { "line \($0)" }.joined(separator: "\n")
    let editor = VimEditor(body)
    type("5G" + delete, in: editor)
    #expect(editor.text.isEmpty)
    type("u", in: editor)
    #expect(editor.text == body && editor.row == 0)
    type(back, in: editor)
    #expect(editor.row == 0)
    type(forward, in: editor)
    #expect(editor.row == 0)

    let moved = VimEditor(body)
    type("5G" + delete + "u2j" + back, in: moved)
    #expect(moved.row == 0)
    type(forward, in: moved)
    #expect(moved.row == 2)
}

@Test func editorJumpListKeepsAtMost100Positions() {
    let editor = VimEditor((1...106).map(String.init).joined(separator: "\n"))
    for line in 2...106 { type("\(line)G", in: editor) }
    type("99" + back, in: editor)
    #expect(editor.row + 1 == 7)
    type(back, in: editor)
    #expect(editor.row + 1 == 7)
    type("99" + forward, in: editor)
    #expect(editor.row + 1 == 106)
}

@Test func editorJumpListDismissesAnUnfinishedZCommand() {
    let editor = VimEditor(body)
    type("5GZ" + back, in: editor)
    #expect(editor.row + 1 == 5 && editor.pending.isEmpty)
    type(back, in: editor)
    #expect(editor.row + 1 == 1)
    type("v" + forward, in: editor)
    #expect(editor.mode == .visual && editor.row + 1 == 1)
    type("\u{1b}" + forward, in: editor)
    #expect(editor.row + 1 == 5)
}

@Test func editorJumpListSurvivesReloadForRowsThatStillExist() {
    let editor = VimEditor(body)
    type("2G5G3G", in: editor)
    let reloaded = VimEditor("first one\ntwo needle\nnew third row\nfour")
    reloaded.copyJumpList(from: editor)
    reloaded.placeCursor(reloaded.start(of: 2))
    type(back, in: reloaded)
    #expect(reloaded.row + 1 == 2)
    type(forward, in: reloaded)
    #expect(reloaded.row + 1 == 3)
}
