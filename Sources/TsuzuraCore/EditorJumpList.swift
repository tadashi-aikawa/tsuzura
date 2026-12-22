struct EditorJumpList {
    struct Position {
        var row: Int
        var column: Int
    }

    struct LineEdit {
        let start: Int
        let removed: Int
        let inserted: Int

        var inverse: Self { Self(start: start, removed: inserted, inserted: removed) }
    }

    private static let capacity = 100
    private var positions: [Position] = []
    private var index = 0

    mutating func record(_ position: Position) {
        if positions.count == Self.capacity { positions.removeFirst() }
        positions.append(position)
        index = positions.count
    }

    /// `travel` で移れる回数。前後のファイルへ続けて移るときに、このファイルの分を数える。
    func steps(from position: Position, forward: Bool) -> Int {
        var list = self
        list.normalize(at: position)
        if forward { return max(0, list.positions.count - list.index - 1) }
        // 上限まで埋まっていると、戻るときに今の位置を記録した分だけ最も古い記録が消える。
        let drops = list.index == list.positions.count && list.positions.count == Self.capacity
        return drops ? list.index - 1 : list.index
    }

    private mutating func normalize(at position: Position) {
        // 同じ行では最後の記録を残す。削除で同じ行へ集まった記録にも適用する。
        var seen: Set<Int> = []
        let kept = positions.indices.reversed().filter { seen.insert(positions[$0].row).inserted }
        retain(kept.reversed())
        if index == positions.count, positions.last?.row == position.row {
            positions.removeLast()
            index -= 1
        }
    }

    mutating func travel(from position: Position, by count: Int, forward: Bool) -> Position? {
        normalize(at: position)
        if forward {
            guard count < positions.count - index else { return nil }
            index += count
        } else {
            guard count <= index else { return nil }
            if index == positions.count {
                // 最初に戻るときの位置を、進み直すために記録する。
                record(position)
                index -= 1
                guard count <= index else { return nil }
            }
            index -= count
        }
        return positions[index]
    }

    mutating func adjust(_ edit: LineEdit) {
        let end = edit.start + edit.removed
        for i in positions.indices where positions[i].row >= edit.start {
            if positions[i].row < end { positions[i].row = edit.start }
            else { positions[i].row += edit.inserted - edit.removed }
        }
    }

    mutating func join(row: Int, into target: Int, columnOffset: Int) {
        for i in positions.indices where positions[i].row == row {
            positions[i].row = target
            positions[i].column = max(0, positions[i].column + columnOffset)
        }
    }

    mutating func keepRows(through last: Int) {
        retain(positions.indices.filter { positions[$0].row <= last })
    }

    private mutating func retain(_ indices: some Sequence<Int>) {
        var kept: [Position] = []
        var next = 0
        for i in indices {
            if i < index { next += 1 }
            kept.append(positions[i])
        }
        positions = kept
        index = next
    }
}
