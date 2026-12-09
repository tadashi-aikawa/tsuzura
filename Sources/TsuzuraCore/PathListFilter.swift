import Foundation

package struct PathCandidate: Sendable {
    package let path: String
    package let displayPath: String
    package let matches: [NSRange]
    package let modificationDate: Date?
}

struct PathListFilter {
    private enum MatchPriority {
        case name
        case ancestor
        case fuzzy
    }

    private let words: [PathQueryWord]

    init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace).map(PathQueryWord.init)
    }

    func candidates(in rankedEntries: some Sequence<(path: String, modificationDate: Date?)>,
                    home: String? = nil) -> [PathCandidate] {
        let limit = 50
        var names: [PathCandidate] = []
        var ancestors: [PathCandidate] = []
        var fuzzy: [PathCandidate] = []
        for entry in rankedEntries {
            let display = home.map { displayPath(entry.path, home: $0) } ?? entry.path
            let fuzzyLimit = limit - names.count - ancestors.count
            guard let (priority, ranges) = match(in: display, includingFuzzy: fuzzyLimit > 0) else { continue }
            func candidate() -> PathCandidate {
                PathCandidate(path: entry.path, displayPath: display, matches: ranges.map { NSRange($0, in: display) },
                              modificationDate: entry.modificationDate)
            }
            switch priority {
            case .name:
                names.append(candidate())
            case .ancestor:
                if ancestors.count < limit { ancestors.append(candidate()) }
            case .fuzzy:
                let index = fuzzy.firstIndex { $0.matches.count > ranges.count } ?? fuzzy.count
                guard index < fuzzyLimit else { continue }
                fuzzy.insert(candidate(), at: index)
                if fuzzy.count > fuzzyLimit { fuzzy.removeLast(fuzzy.count - fuzzyLimit) }
            }
            // 末尾の名前に一致する候補だけで枠が埋まれば、残りを調べる必要はない。
            if names.count == limit { break }
        }
        return Array((names + ancestors + fuzzy).prefix(limit))
    }

    private func match(in path: String, includingFuzzy: Bool) -> (MatchPriority, [Range<String.Index>])? {
        var start = path.startIndex
        var ranges: [Range<String.Index>] = []
        for index in words.indices {
            let options: String.CompareOptions = index == words.count - 1 ? [.caseInsensitive, .backwards] : .caseInsensitive
            guard let match = path.range(of: words[index].text, options: options, range: start..<path.endIndex) else {
                guard includingFuzzy,
                      let fuzzy = PathFuzzyMatch.ranges(in: path, startingAt: start, for: words[index...], after: ranges)
                else { return nil }
                return (.fuzzy, fuzzy)
            }
            ranges.append(match)
            start = match.upperBound
        }
        if !ranges.isEmpty, let slash = path.utf8.lastIndex(of: 0x2F), start <= path.utf8.index(after: slash) {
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
