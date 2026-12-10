import Foundation

struct EditorSearchPattern: Equatable, Sendable {
    let text: String
    var wholeWord = false

    func accepts(_ range: NSRange, in source: NSString) -> Bool {
        guard wholeWord else { return true }
        func kind(at offset: Int) -> EditorBuffer.WordKind {
            let cluster = source.rangeOfComposedCharacterSequence(at: offset)
            return EditorBuffer.wordKind(of: source.substring(with: cluster))
        }
        let start = range.location, end = NSMaxRange(range)
        return (start == 0 || kind(at: start - 1) != kind(at: start))
            && (end == source.length || kind(at: end - 1) != kind(at: end))
    }
}

package final class EditorSearchScan: Sendable {
    let pattern: EditorSearchPattern
    let text: String
    init(pattern: EditorSearchPattern, text: String) {
        self.pattern = pattern
        self.text = text
    }

    @concurrent package func run() async -> EditorSearchMatches? {
        let matches = EditorSearchMatches(pattern, in: text as NSString, cancelled: { Task.isCancelled })
        return Task.isCancelled ? nil : matches
    }
}

package struct EditorSearchMatches: Sendable {
    let ranges: [NSRange]

    init(_ pattern: EditorSearchPattern, in source: NSString, cancelled: () -> Bool = { false }) {
        var found = [NSRange]()
        var offset = 0
        let end = source.length
        while offset < end && !pattern.text.isEmpty {
            if cancelled() { break }
            let range = source.range(of: pattern.text, options: .caseInsensitive, range: NSRange(offset..<end))
            guard range.location != NSNotFound, range.length > 0 else { break }
            if pattern.accepts(range, in: source) {
                // 結合した絵文字の内部にも文字列は一致する。エディターが止まれる単位にそろえる。
                let characters = source.rangeOfComposedCharacterSequences(for: range)
                found.append(characters)
                offset = NSMaxRange(characters)
            } else {
                offset = NSMaxRange(source.rangeOfComposedCharacterSequence(at: range.location))
            }
        }
        ranges = found
    }

    func intersecting(_ visible: NSRange) -> ArraySlice<NSRange> {
        let first = firstIndex { NSMaxRange($0) > visible.location }
        let end = firstIndex { $0.location >= NSMaxRange(visible) }
        return ranges[first..<max(first, end)]
    }

    func firstIndex(whereAfter predicate: (NSRange) -> Bool) -> Int {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if predicate(ranges[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    func destination(from cursor: Int, forward: Bool, count: Int) -> (position: Int, wrapped: Bool)? {
        let total = ranges.count
        guard total > 0 else { return nil }
        let index: Int, wrapped: Bool
        if forward {
            let next = firstIndex { $0.location > cursor }
            wrapped = count > total - next
            index = (next + (count - 1) % total) % total
        } else {
            let next = firstIndex { $0.location >= cursor }
            wrapped = count > next
            index = (next + total - count % total) % total
        }
        return (ranges[index].location, wrapped)
    }
}
