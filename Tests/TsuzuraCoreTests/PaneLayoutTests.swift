import CoreGraphics
import Foundation
import Testing
@testable import TsuzuraCore

private let bounds = CGRect(x: 0, y: 0, width: 1300, height: 800)

@Test func nestedSplitsFollowTheirEdgesAndRememberPreviousFocus() throws {
    let right = UUID(), bottom = UUID(), top = UUID(), upperRight = UUID()
    let layout = PaneLayout(first: right)
    #expect(layout.split(.columns, new: bottom, in: bounds))
    #expect(layout.active == bottom)
    #expect(layout.split(.rows, new: top, in: bounds))
    #expect(layout.panes == [top, bottom, right])
    let positions = layout.frames(in: bounds).panes
    let a = try #require(positions[top]), b = try #require(positions[bottom]), c = try #require(positions[right])
    #expect(a.minX == b.minX && a.maxY < b.minY)
    #expect(b.maxX < c.minX && c.height == bounds.height)
    layout.move(.down, in: bounds)
    #expect(layout.active == bottom)
    layout.move(.right, in: bounds)
    #expect(layout.active == right)
    layout.move(.left, in: bounds)
    #expect(layout.active == bottom)
    layout.move(.up, in: bounds)
    #expect(layout.active == top)
    layout.move(.left, in: bounds)
    #expect(layout.active == top)
    layout.focus(right)
    #expect(layout.split(.rows, new: upperRight, in: bounds))
    layout.focus(right)
    let divider = try #require(layout.frames(in: bounds).dividers.values.first {
        $0.axis == .rows && $0.bounds.minX > 0
    })
    divider.move(to: 200)
    // 右下からは左側の上下両方に隣接する。直前の右上は候補外なので左上へ移る。
    layout.move(.left, in: bounds)
    #expect(layout.active == top)
}

@Test func cycleCloseAndKeepOnlyPreserveTreeOrder() {
    let a = UUID(), b = UUID(), c = UUID()
    let layout = PaneLayout(first: a)
    #expect(!layout.close())
    #expect(layout.split(.rows, new: b, in: bounds))
    #expect(layout.split(.columns, new: c, in: bounds))
    for id in [b, a, c] {
        layout.next()
        #expect(layout.active == id)
    }
    #expect(layout.close())
    #expect(layout.active == a && layout.panes == [b, a])
    #expect(layout.frames(in: bounds).panes[b]?.width == bounds.width)
    layout.closeOthers()
    #expect(layout.panes == [a])
    #expect(layout.frames(in: bounds).panes[a] == bounds)
    #expect(!layout.close())
}

@Test(arguments: [SplitAxis.columns, .rows])
func equalizeSizesTheLeavesAndDraggingRespectsTheMinimum(axis: SplitAxis) throws {
    let a = UUID(), b = UUID(), c = UUID()
    let layout = PaneLayout(first: a)
    #expect(layout.split(axis, new: b, in: bounds))
    #expect(layout.split(axis, new: c, in: bounds))
    let handle = try #require(layout.frames(in: bounds).dividers.values.first)
    handle.move(to: 0)
    let extent: KeyPath<CGRect, CGFloat> = axis == .columns ? \.width : \.height
    let minimum = axis == .columns ? PaneLayout.minimumPaneSize.width : PaneLayout.minimumPaneSize.height
    let sizes = layout.frames(in: bounds).panes.values.map { $0[keyPath: extent] }
    #expect(sizes.min() == minimum)
    layout.equalize(in: bounds)
    let equal = layout.frames(in: bounds).panes.values.map { $0[keyPath: extent] }
    #expect(try #require(equal.max()) - #require(equal.min()) <= 1)
    let small = CGRect(origin: .zero, size: PaneLayout.minimumPaneSize)
    #expect(!layout.split(axis, new: UUID(), in: small))
    #expect(layout.panes == [c, b, a])
}

@Test func layoutPrefixConsumesExactlyOneKey() {
    let commands: [String: LayoutCommand] = [
        "v": .split(.columns), "s": .split(.rows), "h": .move(.left), "j": .move(.down),
        "k": .move(.up), "l": .move(.right), "w": .next, "c": .close, "o": .only, "=": .equalize,
    ]
    let prefix = KeyStroke("w", modifiers: .control)
    var keys = PaneLayoutKeys()
    for (key, command) in commands {
        for modifiers: KeyStroke.Modifiers in [[], .control] {
            #expect(keys.interpret(prefix, mode: .navigation) == .consumed)
            #expect(keys.interpret(KeyStroke(key, modifiers: modifiers), mode: .navigation) == .command(command))
            #expect(!keys.pending)
        }
    }
    for key in [KeyStroke("\u{1b}"), KeyStroke("q"), KeyStroke("i"), KeyStroke("i", modifiers: .control),
                KeyStroke("l", modifiers: .command), nil] {
        #expect(keys.interpret(prefix, mode: .navigation) == .consumed)
        #expect(keys.interpret(key, mode: .navigation) == .consumed)
        #expect(keys.interpret(KeyStroke("v"), mode: .navigation) == .pass)
    }
    #expect(keys.interpret(prefix, mode: .textEntry) == .pass)
}
