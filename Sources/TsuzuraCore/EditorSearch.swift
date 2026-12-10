import Foundation

struct EditorSearchPattern: Equatable {
    let text: String
}

struct EditorSearchMatches {
    let ranges: [NSRange]

    init(_ pattern: EditorSearchPattern, in buffer: EditorBuffer) {
        var found = [NSRange]()
        var offset = 0
        while offset < buffer.end && !pattern.text.isEmpty {
            let range = buffer.string.range(of: pattern.text, options: .caseInsensitive,
                                            range: NSRange(offset..<buffer.end))
            guard range.location != NSNotFound, range.length > 0 else { break }
            found.append(range)
            offset = NSMaxRange(range)
        }
        ranges = found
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
