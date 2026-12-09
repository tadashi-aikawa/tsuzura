import Foundation

package struct PathCandidate: Sendable {
    package let path: String
    package let displayPath: String
    package let matches: [NSRange]
    package let modificationDate: Date?
}

struct PathListFilter {
    private enum MatchPriority: CaseIterable {
        case name
        case ancestor
    }

    private let words: [Substring]

    init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace)
    }

    func candidates(in rankedEntries: some Sequence<(path: String, modificationDate: Date?)>, home: String) -> [PathCandidate] {
        let limit = 50
        var candidatesByPriority: [MatchPriority: [PathCandidate]] = [:]
        for entry in rankedEntries {
            guard let (priority, ranges) = match(in: entry.path),
                  candidatesByPriority[priority, default: []].count < limit else { continue }
            candidatesByPriority[priority, default: []].append(
                candidate(entry.path, home: home, ranges: ranges, modificationDate: entry.modificationDate)
            )
            // 最優先の一致だけで表示枠が埋まれば、残りの候補を調べる必要はない。
            if candidatesByPriority[.name]?.count == limit { break }
        }
        return Array(MatchPriority.allCases.lazy.flatMap { candidatesByPriority[$0, default: []] }.prefix(limit))
    }

    private func candidate(_ path: String, home: String, ranges: [Range<String.Index>],
                           modificationDate: Date?) -> PathCandidate {
        let display = displayPath(path, home: home)
        // ホームに掛かった部分は ~ に、残りは表示パスのUTF-16位置へ写す。
        let matches = ranges.map { match in
            let range = NSRange(match, in: path)
            guard display.hasPrefix("~") else { return range }
            let shift = path.utf16.count - display.utf16.count
            let start = max(0, range.location - shift)
            let end = max(1, NSMaxRange(range) - shift)
            return NSRange(location: start, length: end - start)
        }
        return PathCandidate(path: path, displayPath: display, matches: matches, modificationDate: modificationDate)
    }

    private func match(in path: String) -> (MatchPriority, [Range<String.Index>])? {
        guard let last = words.last else { return (.name, []) }
        var start = path.startIndex
        var ranges: [Range<String.Index>] = []
        for word in words.dropLast() {
            guard let match = path.range(of: word, options: .caseInsensitive, range: start..<path.endIndex) else { return nil }
            ranges.append(match)
            start = match.upperBound
        }
        guard let match = path.range(of: last, options: [.caseInsensitive, .backwards], range: start..<path.endIndex) else {
            return nil
        }
        ranges.append(match)
        if let slash = path.utf8.lastIndex(of: 0x2F), match.upperBound <= path.utf8.index(after: slash) {
            return (.ancestor, ranges)
        }
        return (.name, ranges)
    }
}

package func displayPath(_ path: String, home: String) -> String {
    if path.utf8.elementsEqual(home.utf8) { return "~" }
    let prefix = home.hasSuffix("/") ? home : home + "/"
    guard path.utf8.starts(with: prefix.utf8) else { return path }
    return "~/" + String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
}
