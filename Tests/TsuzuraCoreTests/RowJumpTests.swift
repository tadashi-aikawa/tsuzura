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

@Test func jumpAvoidsContinuationsOfRepeatedAndOverlappingMatches() {
    var (jump, targets) = makeJump(["XXxAS", "xxD", "xxF"])
    #expect(jump.input(KeyStroke("x")) == .update)
    #expect(jump.input(KeyStroke("x")) == .update)
    let labels = targets.compactMap { jump.matches[$0]?.label }
    #expect(labels == ["s", "g", "h"])
    #expect(jump.input(KeyStroke("a")) == .move(targets[0]))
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

@Test func jumpEnterUniqueZeroBackspaceAndEscape() {
    var (jump, targets) = makeJump(["apple", "ample", "banana"], cursor: 1)
    #expect(jump.input(KeyStroke("\r")) == .move(targets[1]))
    #expect(jump.input(KeyStroke("a")) == .update)
    #expect(jump.input(KeyStroke("\r")) == .move(targets[1]))
    #expect(jump.input(KeyStroke("p")) == .move(targets[0]))
    #expect(jump.input(KeyStroke("\u{7f}")) == .update)
    #expect(jump.query == "a" && jump.matches.count == 3)
    #expect(jump.input(KeyStroke("\u{1b}")) == .cancel)
    #expect(jump.input(KeyStroke("!")) == .cancel)
    var (empty, _) = makeJump(["ab", "ac"])
    #expect(empty.input(KeyStroke("a")) == .update)
    #expect(empty.input(KeyStroke("\u{7f}")) == .update)
    #expect(empty.query.isEmpty && empty.matches.isEmpty)
    #expect(empty.input(KeyStroke("\u{7f}")) == .cancel)
}
