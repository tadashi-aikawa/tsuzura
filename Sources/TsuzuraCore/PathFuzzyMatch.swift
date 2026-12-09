import Foundation

struct PathQueryWord {
    let text: Substring
    fileprivate let characters: [FoldedCharacter]
    fileprivate let ascii: [UInt8]?

    init(_ text: Substring) {
        self.text = text
        characters = text.map(FoldedCharacter.init)
        ascii = text.utf8.allSatisfy { $0 < 128 } ? text.utf8.map(lowercaseASCII) : nil
    }
}

struct PathFuzzyMatch {
    private struct Score {
        var chunks: Int
        var lastMatch: Int

        static let unmatched = Score(chunks: .max, lastMatch: -1)
        static let empty = Score(chunks: 0, lastMatch: -1)

        func startingChunk() -> Self {
            chunks == .max ? self : Score(chunks: chunks + 1, lastMatch: lastMatch)
        }

        func precedes(_ other: Self) -> Bool {
            chunks != .max && (chunks < other.chunks || (chunks == other.chunks && lastMatch > other.lastMatch))
        }

        func ties(_ other: Self) -> Bool {
            chunks != .max && chunks == other.chunks && lastMatch == other.lastMatch
        }
    }

    private struct CursorScores {
        var afterGap: Score
        var adjacent: Score

        static let unmatched = CursorScores(afterGap: .unmatched, adjacent: .unmatched)
    }

    private struct WordPlan {
        static let takeAfterGap: UInt8 = 1
        static let takeAdjacent: UInt8 = 2

        let exact: [(range: Range<String.Index>, next: Int)]
        let steps: [UInt8]
        let wordLength: Int
    }

    private let path: String
    private let indices: [String.Index]
    private let characters: [FoldedCharacter]

    private init(_ path: String, startingAt start: String.Index) {
        self.path = path
        let suffix = path[start...]
        indices = Array(suffix.indices) + [path.endIndex]
        characters = suffix.map(FoldedCharacter.init)
    }

    static func ranges(in path: String, startingAt start: String.Index, for words: ArraySlice<PathQueryWord>,
                       after prefix: [Range<String.Index>]) -> [Range<String.Index>]? {
        guard let first = words.first, first.characters.count > 1 else { return nil }
        if let ascii = first.ascii, !asciiMayMatch(ascii, in: path.utf8[start...]) { return nil }
        let match = Self(path, startingAt: start)
        // 最初に連続一致しなかった語は、文字が順に現れなければ候補から外せる。
        guard match.containsInOrder(first.characters) else { return nil }
        return match.align(words, after: prefix)
    }

    private static func asciiMayMatch(_ word: [UInt8], in path: String.UTF8View.SubSequence) -> Bool {
        var matched = 0
        for byte in path {
            // 非ASCIIを含むパスは、書記素単位の照合に委ねる。
            if byte >= 128 { return true }
            if lowercaseASCII(byte) == word[matched] {
                matched += 1
                if matched == word.count { return true }
            }
        }
        return false
    }

    private func align(_ words: ArraySlice<PathQueryWord>, after prefix: [Range<String.Index>]) -> [Range<String.Index>]? {
        var following = Array(repeating: CursorScores(afterGap: .empty, adjacent: .empty), count: indices.count)
        var plans: [WordPlan] = []
        for index in words.indices.reversed() {
            let (plan, scores) = align(words[index], before: following, needsFuzzy: index == words.startIndex,
                                       isLast: index == words.endIndex - 1)
            plans.append(plan)
            following = scores
        }
        var adjacent = !prefix.isEmpty
        guard (adjacent ? following[0].adjacent : following[0].afterGap).chunks != .max else { return nil }

        var ranges: [Range<String.Index>] = []
        for range in prefix { append(range, to: &ranges) }
        var offset = 0
        for plan in plans.reversed() {
            if offset < plan.exact.count {
                let (range, next) = plan.exact[offset]
                append(range, to: &ranges)
                offset = next
                adjacent = indices[offset] == range.upperBound
                continue
            }
            for letter in 0..<plan.wordLength {
                let row = letter * characters.count
                var flag = adjacent ? WordPlan.takeAdjacent : WordPlan.takeAfterGap
                while plan.steps[row + offset] & flag == 0 {
                    offset += 1
                    flag = WordPlan.takeAfterGap
                }
                append(indices[offset]..<indices[offset + 1], to: &ranges)
                offset += 1
                adjacent = true
            }
        }
        return ranges
    }

    private func containsInOrder(_ word: [FoldedCharacter]) -> Bool {
        var matched = 0
        for character in characters where character == word[matched] {
            matched += 1
            if matched == word.count { return true }
        }
        return false
    }

    private func align(_ word: PathQueryWord, before following: [CursorScores], needsFuzzy: Bool,
                       isLast: Bool) -> (WordPlan, [CursorScores]) {
        let end = path.endIndex
        let lastExact = needsFuzzy ? nil : path.range(of: word.text, options: [.caseInsensitive, .backwards],
                                                      range: indices[0]..<end)
        let fuzzyStart = lastExact.flatMap { match in indices.firstIndex { $0 > match.lowerBound } } ?? 0
        var scores = Array(repeating: CursorScores.unmatched, count: indices.count)
        var exact: [(range: Range<String.Index>, next: Int)] = []

        if let lastExact {
            var match = isLast ? lastExact :
                path.range(of: word.text, options: .caseInsensitive, range: indices[0]..<end) ?? lastExact
            var next = 0
            for offset in 0..<fuzzyStart {
                let start = indices[offset]
                if match.lowerBound < start {
                    // lastExact が残っている間は、必ず次の連続一致が見つかる。
                    match = path.range(of: word.text, options: .caseInsensitive, range: start..<end) ?? lastExact
                }
                while indices[next] < match.upperBound { next += 1 }
                exact.append((match, next))
                let tail = indices[next] == match.upperBound ? following[next].adjacent : following[next].afterGap
                let bound = Score(chunks: tail.chunks, lastMatch: max(next - 1, tail.lastMatch))
                let afterGap = bound.startingChunk()
                scores[offset] = CursorScores(afterGap: afterGap, adjacent: match.lowerBound == start ? bound : afterGap)
            }
        }

        // 連続一致が残る開始位置では、ファジーの割り当てを使わない。
        let width = characters.count
        guard word.characters.count > 1, width - fuzzyStart >= word.characters.count else {
            return (WordPlan(exact: exact, steps: [], wordLength: word.characters.count), scores)
        }
        var steps = Array(repeating: UInt8(0), count: word.characters.count * width)
        var nextLetter = Array(repeating: Score.unmatched, count: indices.count)
        var currentLetter = nextLetter
        for letter in word.characters.indices.reversed() {
            var skip = Score.unmatched
            for offset in (fuzzyStart..<width).reversed() {
                var take = Score.unmatched
                if word.characters[letter] == characters[offset] {
                    if letter == word.characters.count - 1 {
                        let tail = following[offset + 1].adjacent
                        take = Score(chunks: tail.chunks, lastMatch: max(offset, tail.lastMatch))
                    } else {
                        take = nextLetter[offset + 1]
                    }
                }
                let afterGap = take.startingChunk()
                let step = letter * width + offset
                // 開始位置まで同じなら今のかたまりを伸ばす。かたまりの開始前は右側を優先する。
                let takeAdjacent = take.precedes(skip) || take.ties(skip)
                currentLetter[offset] = takeAdjacent ? take : skip
                if takeAdjacent { steps[step] = WordPlan.takeAdjacent }
                if afterGap.precedes(skip) {
                    skip = afterGap
                    steps[step] |= WordPlan.takeAfterGap
                }
                if letter == 0 {
                    scores[offset] = CursorScores(afterGap: skip, adjacent: currentLetter[offset])
                }
            }
            swap(&nextLetter, &currentLetter)
        }
        return (WordPlan(exact: exact, steps: steps, wordLength: word.characters.count), scores)
    }

    private func append(_ range: Range<String.Index>, to ranges: inout [Range<String.Index>]) {
        if let last = ranges.last, last.upperBound == range.lowerBound {
            ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
        } else {
            ranges.append(range)
        }
    }
}

fileprivate enum FoldedCharacter: Equatable {
    case ascii(UInt8)
    case unicode(String)

    init(_ character: Character) {
        if let ascii = character.asciiValue {
            self = .ascii(lowercaseASCII(ascii))
        } else {
            let folded = String(character).folding(options: .caseInsensitive, locale: nil)
            if folded.utf8.count == 1, let ascii = folded.utf8.first {
                self = .ascii(ascii)
            } else {
                self = .unicode(folded)
            }
        }
    }
}

private func lowercaseASCII(_ byte: UInt8) -> UInt8 {
    (65...90).contains(byte) ? byte + 32 : byte
}
