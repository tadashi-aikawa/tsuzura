import Foundation

// NSTextView と同じ座標系。移動と削除では UTF-16 の途中にも結合文字の途中にも止まらない。
struct EditorBuffer {
    private(set) var string: NSString
    private(set) var starts: [Int]
    private(set) var mixedEndings: [EditorLineEnding]?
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
        while p < lineEnd(row), character(p).first?.isWhitespace == true { p = next(p) }
        return p
    }

    mutating func replace(_ range: Range<Int>, with text: String) {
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

    enum WordKind { case space, keyword, punctuation, hiragana, katakana, hangul, ideograph, emoji }

    func wordKind(_ p: Int) -> WordKind {
        guard let c = character(p).first, !c.isWhitespace, let scalar = c.unicodeScalars.first else { return .space }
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
        var p = position
        if key == "b" {
            guard p > 0 else { return 0 }
            p = previous(p)
            while p > 0, wordKind(p) == .space {
                if p == starts[line(p)], p == lineEnd(line(p)) { return p }
                p = previous(p)
            }
            let kind = wordKind(p)
            while p > 0, wordKind(previous(p)) == kind { p = previous(p) }
        } else if key == "w" {
            let kind = wordKind(p)
            while p < end, wordKind(p) == kind { p = next(p) }
            while p < end, wordKind(p) == .space {
                if p == starts[line(p)], p == lineEnd(line(p)) { break }
                p = next(p)
            }
        } else {
            p = next(p)
            while p < end, wordKind(p) == .space { p = next(p) }
            let kind = wordKind(p)
            while next(p) < end, wordKind(next(p)) == kind { p = next(p) }
        }
        return p
    }

    func object(_ key: Character, around: Bool, at cursor: Int, count: Int) -> Range<Int>? {
        if key == "w" {
            guard cursor < end else { return nil }
            let kind = wordKind(cursor)
            var lower = cursor
            while lower > starts[line(cursor)], wordKind(previous(lower)) == kind { lower = previous(lower) }
            var upper = cursor
            func consumeRun() {
                let type = wordKind(upper)
                let limit = lineEnd(line(upper))
                while upper < limit, wordKind(upper) == type { upper = next(upper) }
            }
            consumeRun()
            if around && kind == .space && upper < lineEnd(line(upper)) { consumeRun() }
            for _ in 1..<count {
                if upper >= end { break }
                if upper == lineEnd(line(upper)) { upper = next(upper) }
                if around && wordKind(upper) == .space { consumeRun() }
                consumeRun()
            }
            if around && kind != .space {
                if upper < lineEnd(line(upper)), wordKind(upper) == .space { consumeRun() }
                else {
                    while lower > starts[line(lower)], wordKind(previous(lower)) == .space { lower = previous(lower) }
                }
            }
            return lower..<upper
        }
        let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"]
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
