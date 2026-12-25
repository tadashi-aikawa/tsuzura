import CoreGraphics
import Foundation

/// 生の値はタブと分割の保存にそのまま使う。
public enum SplitAxis: String, Codable, Sendable { case columns, rows }
package enum PaneDirection { case left, down, up, right }
package enum LayoutCommand: Equatable {
    case split(SplitAxis), move(PaneDirection), next, close, closeOrHide, only, equalize
}

/// 分割の形。`fraction` は、境目を除いた長さのうち左か上の側が占める割合。
package indirect enum PaneTree<Pane> {
    case pane(Pane)
    case split(axis: SplitAxis, fraction: Double, first: PaneTree, second: PaneTree)

    package var panes: [Pane] {
        switch self {
        case .pane(let pane): [pane]
        case let .split(_, _, first, second): first.panes + second.panes
        }
    }

    /// 分割の入れ子の数。分割していなければ0。
    var depth: Int {
        switch self {
        case .pane: 0
        case let .split(_, _, first, second): 1 + max(first.depth, second.depth)
        }
    }

    /// どのペインも最小の大きさにしたときの幅と高さ。
    var minimum: CGSize {
        switch self {
        case .pane: PaneLayout.minimumPaneSize
        case let .split(axis, _, first, second): PaneLayout.minimum(axis, first.minimum, second.minimum)
        }
    }

    var hasValidFractions: Bool {
        switch self {
        case .pane: true
        case let .split(_, fraction, first, second):
            (0...1).contains(fraction) && first.hasValidFractions && second.hasValidFractions
        }
    }

    /// `panes` と同じ順に変換する。
    package func map<T>(_ transform: (Pane) -> T) -> PaneTree<T> {
        switch self {
        case .pane(let pane): return .pane(transform(pane))
        case let .split(axis, fraction, first, second):
            let a = first.map(transform)
            return .split(axis: axis, fraction: fraction, first: a, second: second.map(transform))
        }
    }
}

extension PaneTree: Encodable where Pane: Encodable {}
extension PaneTree: Decodable where Pane: Decodable {}
extension PaneTree: Equatable where Pane: Equatable {}
extension PaneTree: Sendable where Pane: Sendable {}

package final class PaneLayout {
    package static let minimumPaneSize = CGSize(width: 210, height: 140)
    package static let dividerWidth: CGFloat = 5

    fileprivate static func minimum(_ axis: SplitAxis, _ a: CGSize, _ b: CGSize) -> CGSize {
        if axis == .columns { return CGSize(width: a.width + dividerWidth + b.width, height: max(a.height, b.height)) }
        return CGSize(width: max(a.width, b.width), height: a.height + dividerWidth + b.height)
    }

    private indirect enum Node {
        case pane(UUID)
        case split(Divider, Node, Node)

        init(_ tree: PaneTree<UUID>) {
            switch tree {
            case .pane(let id): self = .pane(id)
            case let .split(axis, fraction, first, second):
                let divider = Divider(axis)
                divider.fraction = fraction
                self = .split(divider, Node(first), Node(second))
            }
        }

        var tree: PaneTree<UUID> {
            switch self {
            case .pane(let id): .pane(id)
            case let .split(divider, first, second):
                .split(axis: divider.axis, fraction: divider.fraction, first: first.tree, second: second.tree)
            }
        }

        var panes: [UUID] {
            switch self {
            case .pane(let id): [id]
            case let .split(_, first, second): first.panes + second.panes
            }
        }

        func replacing(_ target: UUID, with replacement: Node?) -> Node? {
            switch self {
            case .pane(let id): return id == target ? replacement : self
            case let .split(divider, first, second):
                let a = first.replacing(target, with: replacement)
                let b = second.replacing(target, with: replacement)
                if let a, let b { return .split(divider, a, b) }
                return a ?? b
            }
        }

        var minimum: CGSize {
            switch self {
            case .pane: return PaneLayout.minimumPaneSize
            case let .split(divider, first, second): return PaneLayout.minimum(divider.axis, first.minimum, second.minimum)
            }
        }

        func arrange(in bounds: CGRect, equalizing: Bool, result: inout Frames) {
            switch self {
            case .pane(let id): result.panes[id] = bounds
            case let .split(divider, first, second):
                let columns = divider.axis == .columns
                let edge: CGRectEdge = columns ? .minXEdge : .minYEdge
                let extent = columns ? bounds.width : bounds.height
                let gap = PaneLayout.dividerWidth
                let available = max(0, extent - gap)
                let a = columns ? first.minimum.width : first.minimum.height
                let b = columns ? second.minimum.width : second.minimum.height
                if equalizing {
                    // 子ツリーに含まれる列数・行数に応じて境目を配分する。
                    let size = (extent + gap) * (a + gap) / (a + b + 2 * gap) - gap
                    divider.fraction = size / max(1, available)
                }
                let size = max(0, min(max(a, round(available * divider.fraction)), available - b))
                let (firstFrame, rest) = bounds.divided(atDistance: size, from: edge)
                let (handle, secondFrame) = rest.divided(atDistance: gap, from: edge)
                result.dividers[divider.id] = DividerFrame(bounds: handle, parent: bounds, divider: divider)
                first.arrange(in: firstFrame, equalizing: equalizing, result: &result)
                second.arrange(in: secondFrame, equalizing: equalizing, result: &result)
            }
        }
    }

    fileprivate final class Divider {
        let id = UUID()
        let axis: SplitAxis
        var fraction: CGFloat = 0.5
        init(_ axis: SplitAxis) { self.axis = axis }
    }

    package struct DividerFrame {
        package let bounds: CGRect
        fileprivate let parent: CGRect
        fileprivate let divider: Divider
        package var axis: SplitAxis { divider.axis }

        package func move(to coordinate: CGFloat) {
            let columns = axis == .columns
            let origin = columns ? parent.minX : parent.minY
            let available = (columns ? parent.width : parent.height) - PaneLayout.dividerWidth
            divider.fraction = min(1, max(0, (coordinate - origin) / max(1, available)))
        }
    }

    package struct Frames {
        package fileprivate(set) var panes: [UUID: CGRect] = [:]
        package fileprivate(set) var dividers: [UUID: DividerFrame] = [:]
    }

    private var root: Node
    private var history: [UUID] = []
    package private(set) var active: UUID
    package var panes: [UUID] { root.panes }
    package var minimum: CGSize { root.minimum }

    package init(first: UUID) {
        root = .pane(first)
        active = first
    }

    package init(tree: PaneTree<UUID>, active: UUID) {
        root = Node(tree)
        self.active = active
    }

    package var tree: PaneTree<UUID> { root.tree }

    package func frames(in bounds: CGRect) -> Frames {
        var result = Frames()
        root.arrange(in: bounds, equalizing: false, result: &result)
        return result
    }

    package func focus(_ id: UUID) {
        guard id != active, panes.contains(id) else { return }
        history.removeAll { $0 == active || $0 == id }
        history.append(active)
        active = id
    }

    package func canSplit(_ axis: SplitAxis, in bounds: CGRect) -> Bool {
        guard let frame = frames(in: bounds).panes[active] else { return false }
        let minimum = Node.split(Divider(axis), .pane(active), .pane(active)).minimum
        return frame.width >= minimum.width && frame.height >= minimum.height
    }

    @discardableResult
    package func split(_ axis: SplitAxis, new id: UUID, in bounds: CGRect) -> Bool {
        let replacement = Node.split(Divider(axis), .pane(active), .pane(id))
        guard canSplit(axis, in: bounds), let next = root.replacing(active, with: replacement) else { return false }
        root = next
        focus(id)
        return true
    }

    package func next() {
        let order = panes
        if let index = order.firstIndex(of: active) { focus(order[(index + 1) % order.count]) }
    }

    package func move(_ direction: PaneDirection, in bounds: CGRect) {
        let positions = frames(in: bounds).panes
        guard let from = positions[active] else { return }
        let horizontal = direction == .left || direction == .right
        let neighbors = positions.filter { _, to in
            let distance: CGFloat
            switch direction {
            case .left: distance = from.minX - to.maxX
            case .right: distance = to.minX - from.maxX
            case .up: distance = from.minY - to.maxY
            case .down: distance = to.minY - from.maxY
            }
            guard abs(distance - Self.dividerWidth) < 0.01 else { return false }
            return horizontal ? min(from.maxY, to.maxY) > max(from.minY, to.minY)
                              : min(from.maxX, to.maxX) > max(from.minX, to.minX)
        }
        if let previous = history.last, neighbors[previous] != nil { focus(previous) }
        else if let first = neighbors.min(by: { horizontal ? $0.value.minY < $1.value.minY : $0.value.minX < $1.value.minX }) {
            focus(first.key)
        }
    }

    @discardableResult
    package func close(_ id: UUID? = nil) -> Bool {
        let order = panes, closing = id ?? active
        guard order.count > 1, let index = order.firstIndex(of: closing), let remaining = root.replacing(closing, with: nil) else { return false }
        root = remaining
        guard closing == active else {
            history.removeAll { $0 == closing }
            return true
        }
        active = history.popLast() ?? order[index > 0 ? index - 1 : 1]
        return true
    }

    package func closeOthers() {
        root = .pane(active)
        history.removeAll()
    }

    package func equalize(in bounds: CGRect) {
        var result = Frames()
        root.arrange(in: bounds, equalizing: true, result: &result)
    }
}
