import Foundation

package struct PathCandidate: Sendable {
    package let path: String
    package let displayPath: String
    package let matches: [NSRange]
    package let modificationDate: Date?
}

struct PathListFilter {
    private let words: [Substring]

    init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace)
    }

    func candidate(_ path: String, home: String, modificationDate: Date? = nil) -> PathCandidate? {
        guard let ranges = matches(in: path) else { return nil }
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

    private func matches(in path: String) -> [Range<String.Index>]? {
        guard let last = words.last else { return [] }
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
        if let slash = path.utf8.lastIndex(of: 0x2F), match.upperBound <= path.utf8.index(after: slash) { return nil }
        ranges.append(match)
        return ranges
    }
}

package func displayPath(_ path: String, home: String) -> String {
    if path.utf8.elementsEqual(home.utf8) { return "~" }
    let prefix = home.hasSuffix("/") ? home : home + "/"
    guard path.utf8.starts(with: prefix.utf8) else { return path }
    return "~/" + String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
}
