import Foundation

package final class EditorSearchHistory {
    private var entries: [String] = []
    private(set) var last: (pattern: EditorSearchPattern, forward: Bool)?

    package init() {}

    func record(_ pattern: EditorSearchPattern, forward: Bool) {
        let input = pattern.input
        guard !input.isEmpty else { return }
        last = (pattern, forward)
        entries.removeAll { $0 == input }
        entries.append(input)
        if entries.count > 100 { entries.removeFirst() }
    }

    func browsing(prefix: String) -> Browse {
        Browse(entries: entries.reversed().filter { $0.hasPrefix(prefix) }, draft: prefix)
    }

    struct Browse {
        let entries: [String]
        let draft: String
        var index = -1

        mutating func move(older: Bool) -> String? {
            let next = index + (older ? 1 : -1)
            guard next >= -1, next < entries.count else { return nil }
            index = next
            return index == -1 ? draft : entries[index]
        }
    }
}

struct EditorSearchPattern: Equatable, Sendable {
    let text: String
    var requiresWordStart = false
    var requiresWordEnd = false
    var input: String {
        (requiresWordStart ? #"\<"# : "") + text + (requiresWordEnd ? #"\>"# : "")
    }

    static func parse(_ input: String) -> Self {
        let start = input.hasPrefix(#"\<"#), end = input.hasSuffix(#"\>"#)
        return .init(text: String(input.dropFirst(start ? 2 : 0).dropLast(end ? 2 : 0)),
                     requiresWordStart: start, requiresWordEnd: end)
    }

    func accepts(_ range: NSRange, in source: NSString) -> Bool {
        func kind(at offset: Int) -> EditorBuffer.WordKind {
            guard offset >= 0, offset < source.length else { return .space }
            let cluster = source.rangeOfComposedCharacterSequence(at: offset)
            return EditorBuffer.wordKind(of: source.substring(with: cluster))
        }
        let start = range.location, end = NSMaxRange(range)
        return (!requiresWordStart || Self.isWordEdge(inside: kind(at: start), outside: kind(at: start - 1)))
            && (!requiresWordEnd || Self.isWordEdge(inside: kind(at: end - 1), outside: kind(at: end)))
    }

    private static func isWordEdge(inside: EditorBuffer.WordKind, outside: EditorBuffer.WordKind) -> Bool {
        inside.isSearchWord && inside != outside
    }

    // 境界だけの検索では、その位置でノーマルモードのカーソルが載る文字を表示する。
    func boundaryMatches(in source: NSString, cancelled: () -> Bool) -> [NSRange] {
        guard requiresWordStart || requiresWordEnd else { return [] }
        var found = [NSRange]()
        var previousKind = EditorBuffer.WordKind.space
        var previous = NSRange(location: 0, length: 0)
        var offset = 0
        while offset <= source.length {
            if cancelled() { break }
            let atEnd = offset == source.length
            let current = atEnd ? NSRange(location: offset, length: 0) : source.rangeOfComposedCharacterSequence(at: offset)
            let kind = atEnd ? .space : EditorBuffer.wordKind(of: source.substring(with: current))
            if (!requiresWordStart || Self.isWordEdge(inside: kind, outside: previousKind)),
               (!requiresWordEnd || Self.isWordEdge(inside: previousKind, outside: kind)) {
                let cell = atEnd || source.character(at: offset) == 10 ? previous : current
                if found.last != cell { found.append(cell) }
            }
            if atEnd { break }
            previousKind = kind
            previous = current
            offset = NSMaxRange(current)
        }
        return found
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
        if pattern.text.isEmpty {
            ranges = pattern.boundaryMatches(in: source, cancelled: cancelled)
            return
        }
        var found = [NSRange]()
        var offset = 0
        let end = source.length
        while offset < end {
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

    func destination(from cursor: Int, forward: Bool, count: Int,
                     includingCurrent: Bool = false) -> (range: NSRange, wrapped: Bool)? {
        let total = ranges.count
        guard total > 0 else { return nil }
        let index: Int, wrapped: Bool
        if forward {
            let next = firstIndex { (includingCurrent ? NSMaxRange($0) : $0.location) > cursor }
            wrapped = count > total - next
            index = (next + (count - 1) % total) % total
        } else {
            let next = firstIndex { includingCurrent ? $0.location > cursor : $0.location >= cursor }
            wrapped = count > next
            index = (next + total - count % total) % total
        }
        return (ranges[index], wrapped)
    }
}
