import Foundation

// 再検索中に表示する直前の一致。編集のたびに全件をコピーせず、編集前後の区間だけを分ける。
struct EditorSearchHighlights {
    private let matches: EditorSearchMatches
    private struct Section {
        let indices: Range<Int>
        let shift: Int

        func bounded(_ index: Int) -> Int { min(max(index, indices.lowerBound), indices.upperBound) }
    }
    private var sections: [Section]

    init(_ matches: EditorSearchMatches) {
        self.matches = matches
        sections = [Section(indices: matches.ranges.indices, shift: 0)]
    }

    var count: Int { sections.reduce(0) { $0 + $1.indices.count } }

    func ordinal(at cursor: Int) -> Int {
        sections.reduce(0) { total, section in
            let end = matches.firstIndex { $0.location + section.shift > cursor }
            return total + section.bounded(end) - section.indices.lowerBound
        }
    }

    mutating func adjust(replacing range: Range<Int>, inserted: Int) {
        let delta = inserted - range.count
        sections = sections.flatMap { section -> [Section] in
            let before = section.bounded(matches.firstIndex { NSMaxRange($0) + section.shift > range.lowerBound })
            let after = section.bounded(matches.firstIndex { $0.location + section.shift >= range.upperBound })
            var kept = [Section]()
            if before > section.indices.lowerBound {
                kept.append(Section(indices: section.indices.lowerBound..<before, shift: section.shift))
            }
            if after < section.indices.upperBound {
                kept.append(Section(indices: after..<section.indices.upperBound, shift: section.shift + delta))
            }
            return kept
        }
    }

    func intersecting(_ visible: NSRange) -> ArraySlice<NSRange> {
        if sections.count == 1, let only = sections.first, only.shift == 0, only.indices == matches.ranges.indices {
            return matches.intersecting(visible)
        }
        var result = [NSRange]()
        for section in sections {
            let start = section.bounded(matches.firstIndex { NSMaxRange($0) + section.shift > visible.location })
            let end = section.bounded(matches.firstIndex { $0.location + section.shift >= NSMaxRange(visible) })
            for index in start..<max(start, end) {
                let range = matches.ranges[index]
                result.append(NSRange(location: range.location + section.shift, length: range.length))
            }
        }
        return result[...]
    }
}
