import CoreGraphics
import Foundation
import Testing
@testable import TsuzuraCore

private let bounds = CGRect(x: 0, y: 0, width: 1300, height: 800)

@Test func nestedSplitsFollowTheirEdgesAndRememberPreviousFocus() throws {
    let left = UUID(), upperRight = UUID(), lowerRight = UUID(), lowerLeft = UUID()
    let layout = PaneLayout(first: left)
    #expect(layout.split(.columns, new: upperRight, in: bounds))
    #expect(layout.active == upperRight)
    #expect(layout.split(.rows, new: lowerRight, in: bounds))
    #expect(layout.active == lowerRight)
    #expect(layout.panes == [left, upperRight, lowerRight])
    let positions = layout.frames(in: bounds).panes
    let a = try #require(positions[left]), b = try #require(positions[upperRight]), c = try #require(positions[lowerRight])
    #expect(b.minX == c.minX && b.maxY < c.minY)
    #expect(a.maxX < b.minX && a.height == bounds.height)
    #expect(abs(a.width - b.width) <= 1 && abs(b.height - c.height) <= 1)
    layout.move(.left, in: bounds)
    #expect(layout.active == left)
    layout.move(.right, in: bounds)
    #expect(layout.active == lowerRight)
    layout.move(.up, in: bounds)
    #expect(layout.active == upperRight)
    layout.move(.down, in: bounds)
    #expect(layout.active == lowerRight)
    layout.move(.right, in: bounds)
    #expect(layout.active == lowerRight)
    layout.focus(left)
    #expect(layout.split(.rows, new: lowerLeft, in: bounds))
    let divider = try #require(layout.frames(in: bounds).dividers.values.first {
        $0.axis == .rows && $0.bounds.minX == bounds.minX
    })
    divider.move(to: 200)
    // 左下からは右側の上下両方に隣接する。直前の左上は候補外なので右上へ移る。
    layout.move(.right, in: bounds)
    #expect(layout.active == upperRight)
}

@Test func cycleCloseAndKeepOnlyPreserveTreeOrder() {
    let a = UUID(), b = UUID(), c = UUID()
    let layout = PaneLayout(first: a)
    #expect(!layout.close())
    #expect(layout.split(.rows, new: b, in: bounds))
    #expect(layout.split(.columns, new: c, in: bounds))
    for id in [a, b, c] {
        layout.next()
        #expect(layout.active == id)
    }
    #expect(layout.close())
    #expect(layout.active == b && layout.panes == [a, b])
    #expect(layout.frames(in: bounds).panes[b]?.width == bounds.width)
    layout.closeOthers()
    #expect(layout.panes == [b])
    #expect(layout.frames(in: bounds).panes[b] == bounds)
    #expect(!layout.close())
}

@Test func closingAnotherPaneKeepsTheActiveOneAndForgetsItsFocus() {
    let a = UUID(), b = UUID(), c = UUID()
    let layout = PaneLayout(first: a)
    #expect(layout.split(.columns, new: b, in: bounds))
    #expect(layout.split(.rows, new: c, in: bounds))
    #expect(layout.close(b))
    #expect(layout.active == c && layout.panes == [a, c])
    #expect(!layout.close(b))
    // 直前に操作していた b は消えたので、その前の a へ戻る。
    #expect(layout.close())
    #expect(layout.active == a)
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
    #expect(layout.panes == [a, b, c])
}

@Test func layoutPrefixConsumesExactlyOneKey() {
    let commands: [String: LayoutCommand] = [
        "v": .split(.columns), "s": .split(.rows), "h": .move(.left), "j": .move(.down),
        "k": .move(.up), "l": .move(.right), "w": .next, "c": .close, "o": .only, "=": .equalize,
    ]
    let prefix = KeyStroke("w", modifiers: .control)
    var keys = PanePrefixKeys()
    for (key, command) in commands {
        for modifiers: KeyStroke.Modifiers in [[], .control] {
            #expect(keys.interpret(prefix, mode: .navigation) == .consumed)
            #expect(keys.interpret(KeyStroke(key, modifiers: modifiers), mode: .navigation) == .command(command))
            #expect(!keys.isPending)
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

@Test func commandLineRequiresEnterAndConsumesCancellationKeys() {
    let colon = KeyStroke(":"), quit = KeyStroke("q"), enter = KeyStroke("\r"), escape = KeyStroke("\u{1b}")
    var keys = PanePrefixKeys()
    #expect(keys.interpret(colon, mode: .textEntry) == .pass)
    #expect(!keys.isPending && keys.commandLine == nil)
    #expect(keys.interpret(colon, mode: .navigation) == .consumed)
    #expect(keys.isPending && keys.commandLine == ":")
    #expect(keys.interpret(quit, mode: .navigation) == .consumed)
    #expect(keys.isPending && keys.commandLine == ":q")
    #expect(keys.interpret(enter, mode: .navigation) == .paneCommand(.closeOrHide))
    #expect(!keys.isPending && keys.commandLine == nil)

    for invalid in [escape, KeyStroke("l"), KeyStroke("l", modifiers: .command), KeyStroke("w", modifiers: .control), nil] {
        for afterQuit in [false, true] {
            #expect(keys.interpret(colon, mode: .navigation) == .consumed)
            if afterQuit { #expect(keys.interpret(quit, mode: .navigation) == .consumed) }
            #expect(keys.interpret(invalid, mode: .navigation) == .consumed)
            #expect(!keys.isPending && keys.commandLine == nil)
            #expect(keys.interpret(enter, mode: .navigation) == .pass)
        }
    }
}
