import Foundation

// NSTextView と同じ座標系。移動と削除では UTF-16 の途中にも結合文字の途中にも止まらない。
struct EditorBuffer {
    private(set) var string: NSString
    private(set) var starts: [Int]
    private(set) var mixedEndings: [EditorLineEnding]?
    var finalEnding: EditorLineEnding?
    private(set) var removedAllLines = false
    private let defaultEnding: EditorLineEnding
    var end: Int { string.length }

    init(_ text: String, starts: [Int]? = nil, mixedEndings: [EditorLineEnding]? = nil, defaultEnding: EditorLineEnding = .lf) {
        string = text as NSString
        self.starts = starts ?? [0] + Self.newlines(text)
        self.mixedEndings = mixedEndings
        self.defaultEnding = defaultEnding
    }

    static func newlines(_ text: String) -> [Int] {
        text.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset + 1 : nil }
    }

    func line(_ position: Int) -> Int {
        var low = 0
        var high = starts.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if starts[mid] <= position { low = mid } else { high = mid }
        }
        return low
    }

    func lineEnd(_ row: Int) -> Int { row + 1 < starts.count ? starts[row + 1] - 1 : end }

    // 末尾の追加・削除では、本文内の改行と別に持つ最終改行が入れ替わる。
    // ハンクの直前の行も含め、既存の改行の種類は行に残す。
    mutating func restoreTailEndings(from previous: EditorBuffer, terminated: Bool) {
        let last = starts.count - 1
        let oldLast = previous.starts.count - 1
        if last > oldLast, let ending = previous.finalEnding, ending != defaultEnding {
            if mixedEndings == nil { mixedEndings = Array(repeating: defaultEnding, count: last) }
            mixedEndings?[oldLast] = ending
        }
        if !terminated { finalEnding = nil }
        else if last < oldLast { finalEnding = previous.mixedEndings?[last] ?? defaultEnding }
        else if last == oldLast { finalEnding = previous.finalEnding ?? defaultEnding }
        else { finalEnding = defaultEnding }
    }
    func previous(_ p: Int) -> Int { p > 0 ? string.rangeOfComposedCharacterSequence(at: p - 1).location : 0 }
    func next(_ p: Int) -> Int { p < end ? NSMaxRange(string.rangeOfComposedCharacterSequence(at: p)) : end }
    func character(_ p: Int) -> String { slice(p..<next(p)) }
    func slice(_ range: Range<Int>) -> String { string.substring(with: NSRange(range)) }
    func normal(_ p: Int) -> Int {
        let p = min(max(p, 0), end)
        let row = line(p)
        if p == lineEnd(row), p > starts[row] { return previous(p) }
        return p == end ? p : string.rangeOfComposedCharacterSequence(at: p).location
    }

    func firstNonblank(_ row: Int) -> Int {
        var p = starts[row]
        let limit = lineEnd(row)
        while p < limit, isIndent(at: p) { p += 1 }
        return p
    }

    // 間の本文と改行をそのままつなぎ、複数行を一度に置換する。
    func shiftedIndent(in rows: ClosedRange<Int>, by width: Int) -> (range: Range<Int>, text: String)? {
        let available = max(0, EditorFile.limit - (string as String).utf8.count)
        var growth = 0
        var offset = starts[rows.lowerBound]
        var result = ""
        for row in rows {
            let start = starts[row]
            guard start < lineEnd(row) else { continue }
            let end = firstNonblank(row)
            var keep = end, spaces = width
            if width > 0 {
                guard width <= available - growth else { return nil }
            } else {
                guard end > start else { continue }
                // 左へずらした後の桁に収まるタブを残し、タブの途中だけ空白で埋める。
                let target = max(0, displayColumn(at: end) + width)
                keep = start
                var column = 0
                while keep < end {
                    let next = column + self.width(at: keep, column: column)
                    if next > target { break }
                    column = next
                    keep += 1
                }
                spaces = target - column
            }
            result += slice(offset..<keep)
            result += String(repeating: " ", count: spaces)
            growth += spaces - (end - keep)
            offset = end
        }
        // タブを空白に変えた行と短くなった行を合算する。
        guard growth <= available else { return nil }
        return (starts[rows.lowerBound]..<offset, result)
    }

    mutating func replace(_ range: Range<Int>, with text: String, removingAllLines: Bool = false) {
        if removingAllLines || !range.isEmpty || !text.isEmpty { removedAllLines = removingAllLines }
        let row = line(range.lowerBound)
        let last = line(range.upperBound)
        let delta = text.utf16.count - range.count
        if delta != 0 {
            for i in (last + 1)..<starts.count { starts[i] += delta }
        }
        let inserted = Self.newlines(text)
        // 混在ファイルだけ改行ごとの種類を持つ。編集範囲より後ろの改行も元の行について移る。
        if mixedEndings != nil {
            let retained = min(inserted.count, last - row)
            mixedEndings?.replaceSubrange((row + retained)..<last,
                                          with: repeatElement(defaultEnding, count: inserted.count - retained))
        }
        starts.replaceSubrange((row + 1)..<(last + 1), with: inserted.map { range.lowerBound + $0 })
        string = string.replacingCharacters(in: NSRange(range), with: text) as NSString
    }

    enum WordKind {
        case space, keyword, punctuation, hiragana, katakana, hangul, ideograph, emoji
        var isSearchWord: Bool { self != .space && self != .punctuation }
    }

    func wordKind(_ p: Int, bigWord: Bool = false) -> WordKind {
        Self.wordKind(of: character(p), bigWord: bigWord)
    }

    static func wordKind(of text: String, bigWord: Bool = false) -> WordKind {
        text.first.map { wordKind(of: $0, bigWord: bigWord) } ?? .space
    }

    static func wordKind(of c: Character, bigWord: Bool = false) -> WordKind {
        guard !c.isWhitespace, let scalar = c.unicodeScalars.first else { return .space }
        if bigWord { return .keyword }
        switch scalar.value {
        case 0x3040...0x309f: return .hiragana
        case 0x30a0...0x30ff: return .katakana
        case 0xac00...0xd7a3: return .hangul
        case 0x3000...0x303f: return .punctuation
        default: break
        }
        if scalar.properties.isIdeographic { return .ideograph }
        if scalar.value > 127 && scalar.properties.isEmoji { return .emoji }
        return c.isLetter || c.isNumber || c == "_" ? .keyword : .punctuation
    }

    func searchWord(at position: Int) -> (range: Range<Int>, wholeWord: Bool)? {
        let limit = lineEnd(line(position))
        var offset = position, firstSymbol: Int?
        while offset < limit {
            let kind = wordKind(offset)
            if kind.isSearchWord { break }
            if firstSymbol == nil, kind == .punctuation { firstSymbol = offset }
            offset = next(offset)
        }
        let keyword = offset < limit
        if !keyword {
            guard let firstSymbol else { return nil }
            offset = firstSymbol
        }
        let range = startOfWordRun(at: offset, bigWord: false)..<endOfWordRun(at: offset, bigWord: false)
        return (range, keyword)
    }

    private static let wide = try! NSRegularExpression(pattern: #"^[\p{ea=W}\p{ea=F}]"#)

    private func width(at position: Int, column: Int) -> Int {
        let cluster = character(position)
        if cluster == "\t" { return VimEditor.tabWidth - column % VimEditor.tabWidth }
        guard let scalar = cluster.unicodeScalars.first else { return 0 }
        if scalar.isASCII { return 1 }
        if scalar.properties.isEmojiPresentation || cluster.unicodeScalars.contains("\u{fe0f}") { return 2 }
        return Self.wide.firstMatch(in: cluster, range: NSRange(location: 0, length: cluster.utf16.count)) == nil ? 1 : 2
    }

    func displayColumn(at position: Int) -> Int {
        var p = starts[line(position)], column = 0
        while p < position {
            column += width(at: p, column: column)
            p = next(p)
        }
        // ノーマルモードのタブ上のカーソルは、タブが占める最後の桁にある。
        if p < end, string.character(at: p) == 9 { column += VimEditor.tabWidth - 1 - column % VimEditor.tabWidth }
        return column
    }

    func position(in row: Int, column target: Int) -> Int {
        let end = lineEnd(row)
        if target == Int.max { return normal(end) }
        var p = starts[row], column = 0
        while p < end {
            column += width(at: p, column: column)
            if column > target { return p }
            p = next(p)
        }
        return normal(end)
    }

    func word(_ key: Character, from position: Int) -> Int {
        let bigWord = key.isUppercase
        func kind(at offset: Int) -> WordKind { wordKind(offset, bigWord: bigWord) }
        var p = position
        if key == "b" || key == "B" {
            guard p > 0 else { return 0 }
            p = previous(p)
            while p > 0, kind(at: p) == .space {
                if p == starts[line(p)], p == lineEnd(line(p)) { return p }
                p = previous(p)
            }
            let current = kind(at: p)
            while p > 0, kind(at: previous(p)) == current { p = previous(p) }
        } else if key == "w" || key == "W" {
            let current = kind(at: p)
            while p < end, kind(at: p) == current {
                if current == .space, p == lineEnd(line(p)) { p = next(p); break }
                p = next(p)
            }
            while p < end, kind(at: p) == .space {
                if p == starts[line(p)], p == lineEnd(line(p)) { break }
                p = next(p)
            }
        } else {
            p = next(p)
            while p < end, kind(at: p) == .space { p = next(p) }
            let current = kind(at: p)
            while next(p) < end, kind(at: next(p)) == current { p = next(p) }
        }
        return p
    }

    private func isEmptyLine(_ row: Int) -> Bool { starts[row] == lineEnd(row) }

    private func isBlankLine(_ row: Int) -> Bool {
        hasOnlyIndent(in: starts[row]..<lineEnd(row))
    }

    func hasOnlyIndent(in range: Range<Int>) -> Bool {
        range.allSatisfy { isIndent(at: $0) }
    }

    private func isIndent(at offset: Int) -> Bool {
        let code = string.character(at: offset)
        return code == 32 || code == 9
    }

    func isInIndent(_ position: Int) -> Bool {
        hasOnlyIndent(in: starts[line(position)]..<position)
    }

    // Neovimの既定の 'paragraphs' と 'sections' に含まれるnroffマクロ。
    private static let paragraphMacros: Set<String> = [
        "IP", "LP", "PP", "QP", "P", "TP", "HP", "LI", "Pp", "Lp", "It", "pp", "lp", "ip", "bp",
        "SH", "NH", "H", "HU", "nh", "sh",
    ]

    private func isParagraphBoundary(_ row: Int) -> Bool {
        if isEmptyLine(row) { return true }
        let start = starts[row], limit = lineEnd(row)
        let first = string.character(at: start)
        if first == 12 { return true }
        guard first == 46, start + 1 < limit else { return false }
        let range = (start + 1)..<min(start + 3, limit)
        guard range.allSatisfy({ string.character(at: $0) < 128 }) else { return false }
        let name = slice(range)
        return Self.paragraphMacros.contains(name.hasSuffix(" ") ? String(name.dropLast()) : name)
    }

    func paragraphMotion(from row: Int, forward: Bool, count: Int) -> (end: Int, inclusive: Bool)? {
        let direction = forward ? 1 : -1
        var target = row
        for step in 1...count {
            var passedText = !isEmptyLine(target)
            var foundBoundary = false
            while starts.indices.contains(target + direction) {
                target += direction
                passedText = passedText || !isEmptyLine(target)
                foundBoundary = passedText && isParagraphBoundary(target)
                if foundBoundary { break }
            }
            // 回数の最後でバッファの端に着いた場合だけ、端へ移動する。
            if !foundBoundary && step != count { return nil }
        }
        let lastCharacter = forward && target == starts.count - 1 && !isEmptyLine(target)
        return (lastCharacter ? previous(end) : starts[target], lastCharacter)
    }

    private func endOfParagraphGroup(from row: Int, direction: Int) -> Int {
        let blank = isBlankLine(row)
        var target = row
        while starts.indices.contains(target + direction) {
            let next = target + direction
            guard isBlankLine(next) == blank,
                  blank || !isParagraphBoundary(max(target, next)) else { break }
            target = next
        }
        return target
    }

    func paragraphObject(from row: Int, around: Bool, count: Int) -> ClosedRange<Int>? {
        let blank = isBlankLine(row)
        var first = endOfParagraphGroup(from: row, direction: -1)
        var last = blank ? endOfParagraphGroup(from: row, direction: 1) : first - 1
        let groups = count - (blank && !around ? 1 : 0)
        // ipは本文と区切りをそれぞれ1回と数える。apは本文と後ろの区切りを組にする。
        for step in 0..<groups {
            guard last + 1 < starts.count else { return nil }
            last = endOfParagraphGroup(from: last + 1, direction: 1)
            if around, !(blank && step == groups - 1), last + 1 < starts.count, isBlankLine(last + 1) {
                last = endOfParagraphGroup(from: last + 1, direction: 1)
            }
        }
        if around, !blank, !isBlankLine(last), first > 0, isBlankLine(first - 1) {
            first = endOfParagraphGroup(from: first - 1, direction: -1)
        }
        return first...last
    }

    func extendParagraphSelection(from row: Int, toward direction: Int, around: Bool, count: Int) -> Int {
        var target = row
        for _ in 0..<count {
            let next = target + direction
            guard starts.indices.contains(next) else { break }
            target = endOfParagraphGroup(from: next, direction: direction)
            let following = target + direction
            if around, starts.indices.contains(following), isBlankLine(following) != isBlankLine(next) {
                target = endOfParagraphGroup(from: following, direction: direction)
            }
        }
        return target
    }

    private func startOfWordRun(at offset: Int, bigWord: Bool) -> Int {
        var start = offset
        let limit = starts[line(offset)]
        let kind = wordKind(offset, bigWord: bigWord)
        while start > limit, wordKind(previous(start), bigWord: bigWord) == kind { start = previous(start) }
        return start
    }

    private func endOfWordRun(at offset: Int, bigWord: Bool) -> Int {
        var end = offset
        let limit = lineEnd(line(offset))
        let kind = wordKind(offset, bigWord: bigWord)
        while end < limit, wordKind(end, bigWord: bigWord) == kind { end = next(end) }
        return end
    }

    private func aroundWordObject(at cursor: Int, count: Int, bigWord: Bool, anchor: Int? = nil) -> Range<Int>? {
        if let anchor, anchor > cursor {
            var lower = cursor
            for _ in 0..<count {
                guard lower > 0 else { return nil }
                let prior = previous(lower)
                lower = startOfWordRun(at: prior, bigWord: bigWord)
                if lower > starts[line(lower)] {
                    let before = previous(lower)
                    if wordKind(prior, bigWord: bigWord) == .space || wordKind(before, bigWord: bigWord) == .space {
                        lower = startOfWordRun(at: before, bigWord: bigWord)
                    }
                }
            }
            return lower..<next(anchor)
        }
        let extending = anchor.map { $0 < cursor } == true
        var lower = extending ? anchor ?? cursor : startOfWordRun(at: cursor, bigWord: bigWord)
        var upper = extending ? next(cursor) : lower
        let startsInWord = wordKind(lower, bigWord: bigWord) != .space
        for index in 0..<count {
            // 次の語を探すときだけ改行をまたぐ。行末の空白は直前の語に含める。
            if index > 0, upper < end, upper == lineEnd(line(upper)) { upper = next(upper) }
            guard upper < end else { return nil }
            if wordKind(upper, bigWord: bigWord) == .space {
                repeat {
                    upper = next(upper)
                    if isEmptyLine(line(upper)) { break }
                } while upper < end && wordKind(upper, bigWord: bigWord) == .space
                guard upper < end || isEmptyLine(line(upper)) else { return nil }
                upper = endOfWordRun(at: upper, bigWord: bigWord)
            } else {
                upper = endOfWordRun(at: upper, bigWord: bigWord)
                if upper < lineEnd(line(upper)), wordKind(upper, bigWord: bigWord) == .space {
                    upper = endOfWordRun(at: upper, bigWord: bigWord)
                }
            }
        }
        if !extending, startsInWord, wordKind(previous(upper), bigWord: bigWord) != .space,
           lower > starts[line(lower)], wordKind(previous(lower), bigWord: bigWord) == .space {
            let space = startOfWordRun(at: previous(lower), bigWord: bigWord)
            if space > starts[line(space)] { lower = space }
        }
        return lower..<upper
    }

    func bigWordObject(around: Bool, at cursor: Int, count: Int, anchor: Int?) -> Range<Int>? {
        if around { return aroundWordObject(at: cursor, count: count, bigWord: true, anchor: anchor) }
        if let anchor, anchor > cursor {
            var lower = cursor
            for _ in 0..<count {
                guard lower > 0 else { return nil }
                lower = startOfWordRun(at: previous(lower), bigWord: true)
            }
            return lower..<next(anchor)
        }
        let extending = anchor != nil && anchor != cursor
        let lower = extending ? anchor ?? cursor : startOfWordRun(at: cursor, bigWord: true)
        var upper = extending ? next(cursor) : endOfWordRun(at: cursor, bigWord: true)
        let remaining = extending ? count : count - 1
        for _ in 0..<remaining {
            guard upper < end else { return nil }
            if upper == lineEnd(line(upper)) { upper = next(upper) }
            upper = endOfWordRun(at: upper, bigWord: true)
        }
        return lower..<upper
    }

    func object(_ key: Character, around: Bool, at cursor: Int, count: Int, anchor: Int? = nil) -> Range<Int>? {
        if key == "w" {
            if around { return aroundWordObject(at: cursor, count: count, bigWord: false, anchor: anchor) }
            guard cursor < end else { return nil }
            let lower = startOfWordRun(at: cursor, bigWord: false)
            var upper = endOfWordRun(at: cursor, bigWord: false)
            for _ in 1..<count {
                if upper >= end { break }
                if upper == lineEnd(line(upper)) { upper = next(upper) }
                upper = endOfWordRun(at: upper, bigWord: false)
            }
            return lower..<upper
        }
        let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "`": "`"]
        guard let closing = pairs[key] else { return nil }
        if key == closing { return quoteObject(key, around: around, at: cursor, count: count) }
        let open = String(key).utf16.first!, close = String(closing).utf16.first!
        // 区切りは ASCII。本文を文字列に切り出さず、カーソルを囲む組から外へたどる。
        var p = cursor
        var depth = 0, remaining = count
        while p >= 0 {
            if p < end {
                let unit = string.character(at: p)
                if unit == close && p != cursor { depth += 1 }
                if unit == open {
                    if depth == 0 { remaining -= 1; if remaining == 0 { break } }
                    else { depth -= 1 }
                }
            }
            p -= 1
        }
        if p < 0 {
            guard count == 1 else { return nil }
            p = cursor
            while p < end, string.character(at: p) != open { p += 1 }
        }
        guard p < end else { return nil }
        let start = p
        depth = 1
        p += 1
        while p < end {
            let unit = string.character(at: p)
            if unit == open { depth += 1 }
            if unit == close { depth -= 1; if depth == 0 { break } }
            p += 1
        }
        guard p < end else { return nil }
        if around { return start..<next(p) }
        var lower = next(start), upper = p
        if line(start) != line(p) {
            if lower == lineEnd(line(start)) { lower += 1 }
            if p == firstNonblank(line(p)) {
                upper = starts[line(p)] - (lower == starts[line(lower)] ? 0 : 1)
            }
        }
        return lower..<max(lower, upper)
    }

    private static let bracketPairs: [UInt16: UInt16] = [
        0x28: 0x29, 0x29: 0x28, 0x5b: 0x5d, 0x5d: 0x5b, 0x7b: 0x7d, 0x7d: 0x7b,
    ]

    func matchingBracket(from cursor: Int) -> Int? {
        let limit = lineEnd(line(cursor))
        var offset = cursor
        while offset < limit, Self.bracketPairs[string.character(at: offset)] == nil { offset += 1 }
        guard offset < limit else { return nil }
        let opening = string.character(at: offset)
        guard let partner = Self.bracketPairs[opening] else { return nil }
        let step = opening < partner ? 1 : -1
        var depth = 1
        offset += step
        while offset >= 0 && offset < end {
            let symbol = string.character(at: offset)
            if symbol == opening {
                depth += 1
            } else if symbol == partner {
                depth -= 1
                if depth == 0 { return offset }
            }
            offset += step
        }
        return nil
    }

    private func quoteObject(_ quote: Character, around: Bool, at cursor: Int, count: Int) -> Range<Int>? {
        let row = line(cursor), limit = lineEnd(row)
        var p = starts[row], previousQuote: Int?, opening = true
        while p < limit {
            let c = character(p).first
            if c == "\\" { p = next(next(p)); continue }
            if c == quote {
                if let start = previousQuote, cursor < p || (cursor == p && !opening) {
                    if !around { return count == 1 ? next(start)..<p : start..<next(p) }
                    var lower = start, upper = next(p)
                    while upper < limit, wordKind(upper) == .space { upper = next(upper) }
                    if upper == next(p) {
                        while lower > starts[row], wordKind(previous(lower)) == .space { lower = previous(lower) }
                    }
                    return lower..<upper
                }
                previousQuote = p
                opening.toggle()
            }
            p = next(p)
        }
        return nil
    }
}
