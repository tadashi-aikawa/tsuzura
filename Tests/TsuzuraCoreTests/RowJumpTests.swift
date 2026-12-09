import Foundation
import Testing
@testable import TsuzuraCore

private func makeJump(_ names: [String], cursor: Int = 0) -> (RowJump, [RowJump.Target]) {
    let pane = UUID()
    let rows = names.enumerated().map { RowJump.Row(pane: pane, row: $0.offset, name: $0.element) }
    return (RowJump(rows: rows, active: pane, cursor: cursor), rows.map(\.target))
}

@Test func jumpMatchesLikePaneSearchAndHighlightsOnlyTheFirstOccurrence() {
    var (jump, targets) = makeJump(["名e\u{301} / É", "xÉtage", "else"])
    #expect(jump.input(KeyStroke("é")) == .update)
    #expect(jump.matches[targets[0]]?.range == NSRange(location: 1, length: 2))
    #expect(jump.matches[targets[1]]?.range == NSRange(location: 1, length: 1))
    #expect(jump.matches[targets[2]] == nil)
}

@Test func jumpAvoidsContinuationsOfRepeatedAndOverlappingMatches() throws {
    var (jump, targets) = makeJump(["XXxAS", "xxD", "xxF"])
    #expect(jump.input(KeyStroke("x")) == .update)
    #expect(jump.input(KeyStroke("x")) == .update)
    let labels = targets.compactMap { jump.matches[$0]?.label }
    #expect(labels == ["s", "g", "h"])
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.matches.count == 1)
    let label = try #require(jump.matches[targets[0]]?.label)
    #expect(jump.input(KeyStroke(String(label))) == .move(targets[0]))
}

@Test func jumpKeepsSurvivingLabelsAndOnlyLabelsTheNearestRows() throws {
    let other = UUID(), active = UUID()
    let rows = [RowJump.Row(pane: other, row: 0, name: "read")] + (0..<35).map {
        RowJump.Row(pane: active, row: $0, name: $0.isMultiple(of: 2) ? "read" : "rest")
    }
    var jump = RowJump(rows: rows, active: active, cursor: 18)
    #expect(jump.input(KeyStroke("r")) == .update)
    let before = jump.matches
    #expect(before.count == 36)
    #expect(before.values.compactMap(\.label).count == 25)
    #expect(before[rows[19].target]?.label == "a")
    #expect(before[rows[18].target]?.label == "s")
    #expect(before[rows[0].target]?.label == nil)
    #expect(jump.input(KeyStroke("e")) == .update)
    let afterE = jump.matches
    #expect(jump.input(KeyStroke("a")) == .update)
    for (target, match) in jump.matches {
        #expect(match.label != nil)
        if let label = afterE[target]?.label, label != "d" {
            #expect(match.label == label)
        }
    }
    let target = rows[0].target
    let label = try #require(jump.matches[target]?.label)
    #expect(jump.input(KeyStroke(String(label))) == .move(target))
}

@Test func jumpMarksTheEnterTargetAndKeepsTheOnlyMatchUntilConfirmed() throws {
    var (jump, targets) = makeJump(["apple", "ample", "banana"], cursor: 1)
    #expect(jump.matches.isEmpty)
    #expect(jump.input(KeyStroke("\r")) == .move(targets[1]))
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.matches[targets[0]]?.isEnterTarget == false)
    #expect(jump.matches[targets[1]]?.isEnterTarget == true)
    #expect(jump.matches[targets[2]]?.isEnterTarget == false)
    #expect(jump.input(KeyStroke("\r")) == .move(targets[1]))
    #expect(jump.input(KeyStroke("p")) == .update)
    #expect(jump.matches.count == 1 && jump.matches[targets[0]]?.isEnterTarget == true)
    let label = try #require(jump.matches[targets[0]]?.label)
    #expect(jump.input(KeyStroke(String(label))) == .move(targets[0]))
    #expect(jump.input(KeyStroke("\r")) == .move(targets[0]))
}

@Test func jumpKeepsInputWithoutMatchesAndBackspaceRestoresCandidates() {
    var (jump, targets) = makeJump(["ab", "ac"])
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.input(KeyStroke("!")) == .update)
    #expect(jump.hasNoMatches && jump.matches.isEmpty)
    #expect(jump.input(KeyStroke("\r")) == .update)
    #expect(jump.query == "a!")
    #expect(jump.input(KeyStroke("\u{1b}")) == .cancel)
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(!jump.hasNoMatches && jump.matches.count == 2)
    #expect(jump.matches[targets[0]]?.isEnterTarget == true)
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(jump.query.isEmpty && jump.matches.isEmpty)
    #expect(jump.input(KeyStroke("\u{7f}")) == .cancel)
}

@Test func jumpRestoresLabelsAfterBackspacingThroughNoMatches() {
    var (jump, targets) = makeJump(["ba", "ab"])
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.matches[targets[1]]?.label == "s")
    #expect(jump.input(KeyStroke("b")) == .update)
    #expect(jump.matches[targets[1]]?.label == "s")
    #expect(jump.input(KeyStroke("!")) == .update)
    #expect(jump.matches.isEmpty)
    #expect(jump.input(KeyStroke("s")) == .update)
    #expect(jump.query == "ab!s")
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(jump.matches[targets[1]]?.label == "s")
    #expect(jump.input(KeyStroke("s")) == .move(targets[1]))
}

@Test func jumpShowsNoMatchesOnlyAfterTypingInAnEmptyList() {
    var (jump, _) = makeJump([])
    #expect(!jump.hasNoMatches)
    #expect(jump.input(KeyStroke("\r")) == .update)
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.hasNoMatches)
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(!jump.hasNoMatches)
}
