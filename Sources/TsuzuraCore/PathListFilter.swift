import Foundation

struct PathListFilter {
    private let words: [Substring]

    init(_ query: String) {
        words = query.split(whereSeparator: \.isWhitespace)
    }

    func matches(_ path: String) -> Bool {
        guard let last = words.last else { return true }
        var start = path.startIndex
        for word in words.dropLast() {
            guard let match = path.range(of: word, options: .caseInsensitive, range: start..<path.endIndex) else { return false }
            start = match.upperBound
        }
        guard let match = path.range(of: last, options: [.caseInsensitive, .backwards], range: start..<path.endIndex) else {
            return false
        }
        guard let slash = path.utf8.lastIndex(of: 0x2F) else { return true }
        return match.upperBound > path.utf8.index(after: slash)
    }
}

package func displayPath(_ path: String, home: String) -> String {
    if path.utf8.elementsEqual(home.utf8) { return "~" }
    let prefix = home.hasSuffix("/") ? home : home + "/"
    guard path.utf8.starts(with: prefix.utf8) else { return path }
    return "~/" + String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
}
