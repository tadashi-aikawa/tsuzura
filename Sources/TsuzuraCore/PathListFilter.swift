import Foundation

package struct PathCandidate: Sendable {
    package let path: String
    package let displayPath: String
    package let matches: [NSRange]
    package let modificationDate: Date?
    package let isDirectory: Bool?
    package let gitStatus: GitItemStatus?
    package let isGitRoot: Bool

    package init(path: String, displayPath: String, matches: [NSRange], modificationDate: Date?,
                 isDirectory: Bool? = nil, gitStatus: GitItemStatus? = nil, isGitRoot: Bool = false) {
        self.path = path
        self.displayPath = displayPath
        self.matches = matches
        self.modificationDate = modificationDate
        self.isDirectory = isDirectory
        self.gitStatus = gitStatus
        self.isGitRoot = isGitRoot
    }
}

struct PathListFilter {
    private enum MatchPriority {
        case name
        case ancestor
        case fuzzy
    }

    private let words: [PathQueryWord]
    private let isASCII: Bool

    init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace).map(PathQueryWord.init)
        isASCII = words.allSatisfy(\.isASCII)
    }

    func candidates(in rankedEntries: some Sequence<(path: String, modificationDate: Date?)>,
                    home: String? = nil) -> [PathCandidate] {
        candidates(in: rankedEntries, display: { entry in
            home.map { displayPath(entry.path, home: $0) } ?? entry.path
        }, candidate: { entry, display, matches in
            PathCandidate(path: entry.path, displayPath: display, matches: matches, modificationDate: entry.modificationDate)
        })
    }

    func candidates<Entry>(in rankedEntries: some Sequence<Entry>, display: (Entry) -> String,
                           candidate: (Entry, String, [NSRange]) -> PathCandidate) -> [PathCandidate] {
        let limit = 50
        var names: [PathCandidate] = []
        var ancestors: [PathCandidate] = []
        var fuzzy: [PathCandidate] = []
        for entry in rankedEntries {
            let path = display(entry)
            let fuzzyLimit = limit - names.count - ancestors.count
            // 同数なら、すでに枠を使っている候補の方が元の順位は上。
            let chunkLimit = if fuzzyLimit <= 0 {
                0
            } else if fuzzy.count >= fuzzyLimit {
                fuzzy[fuzzyLimit - 1].matches.count
            } else {
                Int.max
            }
            guard let (priority, ranges) = match(in: path, fuzzyChunkLimit: chunkLimit) else { continue }
            func makeCandidate() -> PathCandidate {
                candidate(entry, path, ranges.map { NSRange($0, in: path) })
            }
            switch priority {
            case .name:
                names.append(makeCandidate())
            case .ancestor:
                if ancestors.count < limit { ancestors.append(makeCandidate()) }
            case .fuzzy:
                let index = fuzzy.firstIndex { $0.matches.count > ranges.count } ?? fuzzy.count
                guard index < fuzzyLimit else { continue }
                fuzzy.insert(makeCandidate(), at: index)
                if fuzzy.count > fuzzyLimit { fuzzy.removeLast(fuzzy.count - fuzzyLimit) }
            }
            // 末尾の名前に一致する候補だけで枠が埋まれば、残りを調べる必要はない。
            if names.count == limit { break }
        }
        return Array((names + ancestors + fuzzy).prefix(limit))
    }

    private func match(in path: String, fuzzyChunkLimit: Int) -> (MatchPriority, [Range<String.Index>])? {
        var start = path.startIndex
        var ranges: [Range<String.Index>] = []
        for index in words.indices {
            let options: String.CompareOptions = index == words.count - 1 ? [.caseInsensitive, .backwards] : .caseInsensitive
            guard let match = path.range(of: words[index].text, options: options, range: start..<path.endIndex) else {
                guard fuzzyChunkLimit > 1 else { return nil }
                // ASCIIの先頭の語が連続一致しない場合、1かたまりの割り当ては無い。
                // パスもASCIIなら、各語の最初の連続一致は検索を先へ進めすぎないので、途中の語からでも同じ。
                if fuzzyChunkLimit == 2, isASCII, index == 0 || path.utf8.allSatisfy({ $0 < 128 }) { return nil }
                guard let fuzzy = PathFuzzyMatch.ranges(in: path, for: words, firstFuzzy: index,
                                                        startingAt: start, chunkLimit: fuzzyChunkLimit)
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
