import Foundation

package struct EditorWordCompletion: Sendable {
    package let leadingText: String
    let prefix: String
    let source: String
    let origin: Int
    let forward: Bool

    init?(input: String, source: String, origin: Int, forward: Bool) {
        guard let last = input.last else { return nil }
        let kind = EditorBuffer.wordKind(of: last)
        guard kind.isSearchWord else { return nil }
        let start = input.lastIndex { EditorBuffer.wordKind(of: $0) != kind }.map(input.index(after:)) ?? input.startIndex
        leadingText = String(input[..<start])
        prefix = String(input[start...])
        self.source = source
        self.origin = origin
        self.forward = forward
    }

    package var usesBackgroundScan: Bool { source.utf8.count >= 16 * 1024 }
    @concurrent package func backgroundCandidates() async -> [String] { candidates() }

    package func candidates() -> [String] {
        var words = [String](), seen = Set<String>()
        var pivot = String.Index(utf16Offset: origin, in: source)
        // カーソルが語の途中なら、その語を最初の候補にできる境界からたどる。
        if pivot < source.endIndex, EditorBuffer.wordKind(of: source[pivot]).isSearchWord {
            let kind = EditorBuffer.wordKind(of: source[pivot])
            if forward {
                while pivot > source.startIndex, EditorBuffer.wordKind(of: source[source.index(before: pivot)]) == kind {
                    if Task.isCancelled { return [] }
                    source.formIndex(before: &pivot)
                }
            } else {
                while pivot < source.endIndex, EditorBuffer.wordKind(of: source[pivot]) == kind {
                    if Task.isCancelled { return [] }
                    source.formIndex(after: &pivot)
                }
            }
        }
        let sections = forward ? [pivot..<source.endIndex, source.startIndex..<pivot]
                               : [source.startIndex..<pivot, pivot..<source.endIndex]
        for section in sections {
            var cursor = forward ? section.lowerBound : section.upperBound
            let end = forward ? section.upperBound : section.lowerBound
            while cursor != end {
                let start = cursor
                func character() -> Character { source[forward ? cursor : source.index(before: cursor)] }
                let kind = EditorBuffer.wordKind(of: character())
                repeat {
                    if Task.isCancelled { return [] }
                    cursor = forward ? source.index(after: cursor) : source.index(before: cursor)
                } while cursor != end && EditorBuffer.wordKind(of: character()) == kind
                guard kind.isSearchWord else { continue }
                let word = source[min(start, cursor)..<max(start, cursor)]
                guard word.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil,
                      seen.insert(word.folding(options: .caseInsensitive, locale: nil)).inserted else { continue }
                words.append(String(word))
                if words.count == 50 { return words }
            }
        }
        return words
    }
}
