import Foundation

struct PathQueryWord {
    let text: Substring
    fileprivate let characters: [FoldedCharacter]
    fileprivate let ascii: [UInt8]?
    var isASCII: Bool { ascii != nil }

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

        func startingChunk(below limit: Int) -> Self {
            chunks < limit - 1 ? Score(chunks: chunks + 1, lastMatch: lastMatch) : .unmatched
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
        // 従来の連続一致の選び方で到達できるかを、最少かたまり数と並行して調べる。
        var wasReachable: Bool

        static let unmatched = CursorScores(afterGap: .unmatched, adjacent: .unmatched, wasReachable: false)
        static let empty = CursorScores(afterGap: .empty, adjacent: .empty, wasReachable: true)
    }

    private struct Occurrence {
        let range: Range<String.Index>
        let next: Int
    }

    private struct ExactChoices {
        var afterGap: Occurrence?
        var adjacent: Occurrence?
    }

    private struct WordPlan {
        static let takeAfterGap: UInt8 = 1
        static let takeAdjacent: UInt8 = 2

        let exact: [ExactChoices]
        let steps: [UInt8]
        let wordLength: Int
    }

    private let path: String
    private let indices: [String.Index]
    private let characters: [FoldedCharacter]
    private let originalStart: Int
    private let chunkLimit: Int

    private init(_ path: String, startingAt start: String.Index, chunkLimit: Int) {
        self.path = path
        self.chunkLimit = chunkLimit
        let prefix = path[..<start]
        let suffix = path[start...]
        let prefixIndices = Array(prefix.indices)
        originalStart = prefixIndices.count
        indices = prefixIndices + Array(suffix.indices) + [path.endIndex]
        characters = prefix.map(FoldedCharacter.init) + suffix.map(FoldedCharacter.init)
    }

    static func ranges(in path: String, for words: [PathQueryWord], firstFuzzy: Int,
                       startingAt start: String.Index, chunkLimit: Int) -> [Range<String.Index>]? {
        let word = words[firstFuzzy]
        guard word.characters.count > 1 else { return nil }
        if let ascii = word.ascii, !asciiMayMatch(ascii, in: path.utf8[start...]) { return nil }
        let match = Self(path, startingAt: start, chunkLimit: chunkLimit)
        // 最初に連続一致しなかった語は、文字が順に現れなければ候補から外せる。
        guard match.fuzzyWordCanCompete(word.characters, isOnlyWord: words.count == 1) else { return nil }
        return match.align(words, firstFuzzy: firstFuzzy)
    }

    private static func asciiMayMatch(_ word: [UInt8], in path: String.UTF8View.SubSequence) -> Bool {
        var matched = 0
        var bytes = path.makeIterator()
        while let byte = bytes.next() {
            let expected = word[matched]
            if byte < 128 {
                guard lowercaseASCII(byte) == expected else { continue }
            } else {
                // Unicodeのcase foldingでASCII一文字に対応する ſ と K だけを残す。
                guard (byte == 0xC5 && expected == 0x73 && bytes.next() == 0xBF) ||
                      (byte == 0xE2 && expected == 0x6B && bytes.next() == 0x84 && bytes.next() == 0xAA)
                else { continue }
            }
            matched += 1
            if matched == word.count { return true }
        }
        return false
    }

    private func align(_ words: [PathQueryWord], firstFuzzy: Int) -> [Range<String.Index>]? {
        var following = Array(repeating: CursorScores.empty, count: indices.count)
        var plans: [WordPlan] = []
        for index in words.indices.reversed() {
            let (plan, scores) = align(words[index], before: following, isLast: index == words.endIndex - 1)
            if index == firstFuzzy, !scores[originalStart].wasReachable { return nil }
            if !scores.contains(where: { $0.adjacent.chunks < chunkLimit }) { return nil }
            plans.append(plan)
            following = scores
        }
        guard following[0].afterGap.chunks < chunkLimit else { return nil }

        var ranges: [Range<String.Index>] = []
        var offset = 0
        var adjacent = false
        for plan in plans.reversed() {
            if offset < plan.exact.count {
                let choices = plan.exact[offset]
                guard let match = adjacent ? choices.adjacent : choices.afterGap else { return nil }
                append(match.range, to: &ranges)
                offset = match.next
                adjacent = indices[offset] == match.range.upperBound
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

    private func fuzzyWordCanCompete(_ word: [FoldedCharacter], isOnlyWord: Bool) -> Bool {
        let checkGaps = isOnlyWord && chunkLimit < Int.max
        var earliest: [Int] = []
        var matched = 0
        for offset in originalStart..<characters.count where characters[offset] == word[matched] {
            if checkGaps { earliest.append(offset) }
            matched += 1
            if matched == word.count { break }
        }
        guard matched == word.count else { return false }
        guard checkGaps else { return true }

        // 各文字の最も遅い位置が、次の文字の最も早い位置に届かなければ、間にかたまりの境目が必要。
        var latest = characters.count
        var minimum = 1
        for letter in word.indices.reversed() {
            repeat { latest -= 1 } while characters[latest] != word[letter]
            if letter + 1 < earliest.count, latest + 1 < earliest[letter + 1] {
                minimum += 1
                if minimum >= chunkLimit { return false }
            }
        }
        return true
    }

    private func occurrences(of word: PathQueryWord) -> [Occurrence] {
        var occurrences: [Occurrence] = []
        var next = 0
        var start = path.startIndex
        while start < path.endIndex,
              let range = path.range(of: word.text, options: .caseInsensitive, range: start..<path.endIndex) {
            while next > 0, indices[next - 1] >= range.upperBound { next -= 1 }
            while indices[next] < range.upperBound { next += 1 }
            occurrences.append(Occurrence(range: range, next: next))
            // 開始点を1スカラーだけ進めて、重なる連続一致も候補にする。
            guard range.lowerBound < path.endIndex else { break }
            start = path.unicodeScalars.index(after: range.lowerBound)
        }
        return occurrences
    }

    private func exactChoices(_ occurrences: [Occurrence], before following: [CursorScores],
                              isLast: Bool, scores: inout [CursorScores]) -> [ExactChoices] {
        guard let last = occurrences.last,
              let end = indices.firstIndex(where: { $0 > last.range.lowerBound }) else { return [] }
        var choices = Array(repeating: ExactChoices(), count: end)
        var index = occurrences.endIndex
        var bestAfterGap = Score.unmatched
        var bestOccurrence: Occurrence?
        for offset in (0..<end).reversed() {
            let start = indices[offset]
            var adjacent = Score.unmatched
            var adjacentOccurrence: Occurrence?
            while index > 0, occurrences[index - 1].range.lowerBound >= start {
                index -= 1
                let match = occurrences[index]
                let tail = following[match.next]
                let score = indices[match.next] == match.range.upperBound ? tail.adjacent : tail.afterGap
                let joined = Score(chunks: score.chunks, lastMatch: max(match.next - 1, score.lastMatch))
                let afterGap = joined.startingChunk(below: chunkLimit)
                if afterGap.precedes(bestAfterGap) {
                    bestAfterGap = afterGap
                    bestOccurrence = match
                }
                if match.range.lowerBound == start {
                    adjacent = joined
                    adjacentOccurrence = match
                }
            }
            let joins = adjacent.precedes(bestAfterGap) || adjacent.ties(bestAfterGap)
            let original = isLast ? last : occurrences[index]
            scores[offset] = CursorScores(afterGap: bestAfterGap, adjacent: joins ? adjacent : bestAfterGap,
                                          wasReachable: following[original.next].wasReachable)
            choices[offset] = ExactChoices(afterGap: bestOccurrence, adjacent: joins ? adjacentOccurrence : bestOccurrence)
        }
        return choices
    }

    private func align(_ word: PathQueryWord, before following: [CursorScores], isLast: Bool) -> (WordPlan, [CursorScores]) {
        var scores = Array(repeating: CursorScores.unmatched, count: indices.count)
        let exact = exactChoices(occurrences(of: word), before: following, isLast: isLast, scores: &scores)

        // 連続一致が残る開始位置では、ファジーの割り当てを使わない。
        let width = characters.count
        guard word.characters.count > 1, width - exact.count >= word.characters.count else {
            return (WordPlan(exact: exact, steps: [], wordLength: word.characters.count), scores)
        }
        var steps = Array(repeating: UInt8(0), count: word.characters.count * width)
        var nextLetter = Array(repeating: CursorScores.unmatched, count: indices.count)
        var currentLetter = nextLetter
        for letter in word.characters.indices.reversed() {
            var skip = Score.unmatched
            var wasReachable = false
            for offset in (exact.count..<width).reversed() {
                var take = Score.unmatched
                if word.characters[letter] == characters[offset] {
                    let isLastLetter = letter == word.characters.count - 1
                    let tail = isLastLetter ? following[offset + 1] : nextLetter[offset + 1]
                    take = isLastLetter ? Score(chunks: tail.adjacent.chunks, lastMatch: max(offset, tail.adjacent.lastMatch)) :
                        tail.adjacent
                    wasReachable = wasReachable || tail.wasReachable
                }
                let afterGap = take.startingChunk(below: chunkLimit)
                let step = letter * width + offset
                // 開始位置まで同じなら今のかたまりを伸ばす。かたまりの開始前は右側を優先する。
                let takeAdjacent = take.precedes(skip) || take.ties(skip)
                let adjacent = takeAdjacent ? take : skip
                if takeAdjacent { steps[step] = WordPlan.takeAdjacent }
                if afterGap.precedes(skip) {
                    skip = afterGap
                    steps[step] |= WordPlan.takeAfterGap
                }
                currentLetter[offset] = CursorScores(afterGap: skip, adjacent: adjacent, wasReachable: wasReachable)
            }
            swap(&nextLetter, &currentLetter)
        }
        scores.replaceSubrange(exact.count..<width, with: nextLetter[exact.count..<width])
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
