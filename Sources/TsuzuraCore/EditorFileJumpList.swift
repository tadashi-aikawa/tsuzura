/// 同じペインのエディターで開いたファイルの並び。Ctrl+O・Ctrl+I は、ファイル内のジャンプリストを
/// 使い切ったあとに前後のファイルへ続く。本文は持たず、戻るときに読み直す。
package struct EditorFileJumpList<File> {
    package struct Visit {
        package let file: File
        package let place: VimEditor.Place

        package init(file: File, place: VimEditor.Place) {
            self.file = file
            self.place = place
        }
    }

    package struct Target {
        package let visit: Visit
        /// 開いたあと、そのファイルのジャンプリストで続けて移る回数。
        package let remaining: Int
        /// 今のファイルから数えて何件先か。隣のファイルが0。
        package let distance: Int
        fileprivate let index: Int
        fileprivate let forward: Bool
    }

    private let limit: Int
    // どちらの方向も、次に開くファイルを末尾に置く。
    private var back: [Visit] = []
    private var forward: [Visit] = []

    package init(limit: Int = 100) { self.limit = limit }

    /// 新しいファイルを開く前に、離れるファイルを記録する。
    package mutating func leave(_ visit: Visit) {
        forward = []
        back.append(visit)
        if back.count > limit { back.removeFirst() }
    }

    /// 今のファイルから `count` 回移った先。足りなければ nil。`current` は今のファイルの中で移れる回数。
    package func target(count: Int, forward isForward: Bool, current: Int) -> Target? {
        var remaining = count - current
        guard remaining > 0 else { return nil }
        let visits = isForward ? forward : back
        for index in visits.indices.reversed() {
            remaining -= 1
            let steps = visits[index].place.steps(forward: isForward)
            if remaining <= steps {
                return Target(visit: visits[index], remaining: remaining, distance: visits.count - 1 - index,
                              index: index, forward: isForward)
            }
            remaining -= steps
        }
        return nil
    }

    /// 今のファイルから `distance` 件先のファイル。通り過ぎるファイルも、開けるかを確かめるために使う。
    package func neighbor(_ distance: Int, forward isForward: Bool) -> Target? {
        let visits = isForward ? forward : back
        let index = visits.count - 1 - distance
        guard visits.indices.contains(index) else { return nil }
        return Target(visit: visits[index], remaining: 0, distance: distance, index: index, forward: isForward)
    }

    /// 開けなかったファイルを除く。
    package mutating func drop(_ target: Target) {
        if target.forward { forward.remove(at: target.index) } else { back.remove(at: target.index) }
    }

    /// 読み直した本文に合わせる。消えた行の移動は回数に数えない。
    package mutating func fit(_ target: Target, to file: EditorFile) {
        let visit = Visit(file: target.visit.file, place: target.visit.place.fitted(to: file.starts.count))
        if target.forward { forward[target.index] = visit } else { back[target.index] = visit }
    }

    /// `target` を今のファイルにし、離れるファイルと間のファイルを反対側へ移す。
    /// 1回ずつ移ったときと同じ順に進み直せるよう、どちらも中の移動を使い切った位置で記録する。
    package mutating func travel(to target: Target, leaving visit: Visit) {
        func exhausted(_ visit: Visit) -> Visit {
            Visit(file: visit.file, place: visit.place.exhausted(forward: target.forward))
        }
        let visit = exhausted(visit)
        var source = target.forward ? forward : back
        let passed = source[(target.index + 1)...].reversed().map(exhausted)
        source.removeSubrange(target.index...)
        if target.forward {
            forward = source
            back.append(visit)
            back.append(contentsOf: passed)
        } else {
            back = source
            forward.append(visit)
            forward.append(contentsOf: passed)
        }
    }
}
