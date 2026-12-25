import Foundation

/// エディターの gf・gF・gx で開く対象。
package enum EditorLink: Equatable, Sendable {
    package struct Candidate: Equatable, Sendable {
        package let path: String
        /// gF で読んだ行番号。1から数える。
        package let line: Int?

        package init(_ path: String, line: Int? = nil) { self.path = path; self.line = line }
    }

    case url(URL)
    /// 開く候補。先頭から順に探し、最初に実在した項目を使う。
    case paths([Candidate])
    /// カーソルを囲むWikiリンク。Vaultの外では `otherwise` を使う。
    indirect case wiki(EditorWikiLink, otherwise: EditorLink)

    /// カーソルの両側で読む長さ。改行のない巨大な本文でもキー入力を待たせない。
    private static let reach = 4096
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    // 行き先は <> で囲んだ形か、対になった括弧1段までを含む空白なしの形。後ろに題を付けられる。
    private static let markdownLink = try? NSRegularExpression(
        pattern: #"\[[^\[\]]*\]\(\s*(<[^<>]+>|(?:[^()<\s]|\([^()\s]*\))[^()\s]*(?:\([^()\s]*\)[^()\s]*)*)"#
            + #"(?:\s+(?:"[^"]*"|'[^']*'|\([^()]*\)))?\s*\)"#)
    // 引用符やリンクの中で、名前に続く `:行`・`:行:桁`・`:行-行`。
    private static let lineSuffix = try? NSRegularExpression(pattern: #"^(.+?)(:[0-9]+)(?:[:-][0-9]+)?$"#)
    // カーソルが行と桁の上にあるときに、前のパスへ戻すための範囲。`a:1.md` のように名前が続くものは除く。
    private static let lineReference = try? NSRegularExpression(
        pattern: #"(?<=[A-Za-z0-9/._+,#$%~=\-[^\x00-\x7F]]):[0-9]+(?:[:-][0-9]+)?(?![.,]?[A-Za-z0-9/_+#$%~=\-])"#)

    /// `readsLine` なら、パスに続く `:行` も読む。選択の直後にあれば、呼び出し側が選択に含めて渡す。
    init(selection: String, readsLine: Bool = false) {
        let text = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        self = Self.explicitURL(text, readsLine: readsLine) ?? .paths(Self.expanded([Self.candidates(text, readsLine: readsLine)]))
    }

    /// `row` はカーソルのある行の範囲。Vimと同じく、カーソルの上かその右にある最初の対象を使う。
    /// `readsWiki` なら、カーソルを囲む `[[…]]` も読む。
    init(text: NSString, row: Range<Int>, cursor offset: Int, readsLine: Bool = false, underCursorOnly: Bool = false,
         readsWiki: Bool = false) {
        guard !row.isEmpty else { self = .paths([]); return }
        let near = max(row.lowerBound, offset - Self.reach)..<min(row.upperBound, offset + Self.reach)
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(near))
        let line = text.substring(with: range)
        if readsWiki, let wiki = EditorWikiLink(in: line, at: offset - range.location, readsLine: readsLine) {
            self = .wiki(wiki, otherwise: EditorLink(text: text, row: row, cursor: offset, readsLine: readsLine,
                                                     underCursorOnly: underCursorOnly))
            return
        }
        let cursor = readsLine ? Self.pathCursor(in: line, at: offset - range.location) : offset - range.location

        // リンクの上では行き先だけを使う。行き先が無いときに、文字や後ろの別のパスを開かない。
        if let destination = Self.markdownDestination(in: line, at: cursor) {
            self = Self.explicitURL(destination, readsLine: readsLine)
                ?? .paths(Self.expanded([Self.candidates(destination, readsLine: readsLine)]))
            return
        }
        // 日本語の文に続けて書いたパスは、Vimの規則では前後の文までつながる。
        // 長い名前から順に、和文の約物で区切った範囲とASCIIだけの範囲も候補にする。
        let whole = Self.name(in: line, at: cursor, where: Self.isFileNameCharacter)
        let unpunctuated = Self.name(in: line, at: cursor) {
            Self.isFileNameCharacter($0) && ($0.isASCII || !$0.isPunctuation && !$0.isSymbol)
        }
        let ascii = Self.name(in: line, at: cursor) { $0.isASCII && Self.isFileNameCharacter($0) }
        // 和文にはカーソルがあっても飛ばし、右にあるパスとURLのうち先に出てくる方を使う。
        if let url = Self.detectedURL(in: line, at: cursor),
           ascii.map({ url.range.location < NSMaxRange(NSRange($0, in: line)) }) ?? true,
           let link = Self.explicitURL(url.text, readsLine: readsLine) {
            self = !underCursorOnly || NSLocationInRange(cursor, url.range) ? link : .paths([])
            return
        }
        let quoted = Self.quoted(in: line, at: cursor).map { Self.candidates($0, readsLine: readsLine) }
        let names = [whole, unpunctuated, ascii].compactMap { $0 }.filter {
            !underCursorOnly || NSLocationInRange(cursor, NSRange($0, in: line))
        }.map {
            [Candidate(Self.trimmingPunctuation(line[$0]), line: readsLine ? Self.lineNumber(line[$0.upperBound...]) : nil)]
        }
        self = .paths(Self.expanded(quoted + names))
    }

    /// 候補ごとに `folders` の順で探す。絶対パスと `~` はどのフォルダでも同じ場所を指す。
    package static func destination(of candidates: [Candidate], from folders: [URL], home: URL,
                                    in fileSystem: any FileSystem) async -> (destination: PathDestination, line: Int?)? {
        for candidate in candidates {
            for folder in folders {
                guard !Task.isCancelled else { return nil }
                if let found = await PathInput(candidate.path, directory: folder, home: home).destination(in: fileSystem) {
                    return (found, candidate.line)
                }
            }
        }
        return nil
    }

    /// 先頭の `:12` の行番号。Neovimと同じく、数字の後ろは読まない。0は行の指定として扱わない。
    private static func lineNumber(_ text: Substring) -> Int? {
        guard text.first == ":" else { return nil }
        let digits = text.dropFirst().prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let line = Int(digits) ?? .max
        return line > 0 ? line : nil
    }

    /// 引用符やリンクの中身。`:12` まで含む名前のファイルもありうるので、そのままの名前を先に試す。
    static func candidates(_ text: String, readsLine: Bool) -> [Candidate] {
        let whole = Candidate(text), string = text as NSString
        guard readsLine, string.length <= reach,
              let match = lineSuffix?.firstMatch(in: text, range: NSRange(location: 0, length: string.length)) else { return [whole] }
        return [whole, Candidate(string.substring(with: match.range(at: 1)), line: lineNumber(string.substring(with: match.range(at: 2))[...]))]
    }

    /// `path:行:桁` の行と桁の上にあるカーソルを、パスの末尾へ戻す。
    private static func pathCursor(in line: String, at cursor: Int) -> Int {
        let text = line as NSString
        let match = lineReference?.matches(in: line, range: NSRange(location: 0, length: text.length))
            .first { NSLocationInRange(cursor, $0.range) }
        return match.map { text.rangeOfComposedCharacterSequence(at: $0.range.location - 1).location } ?? cursor
    }

    // スキームのない `README.md` や `example.com` はURLとして扱わない。
    private static func explicitURL(_ text: String, readsLine: Bool = false) -> EditorLink? {
        guard text.range(of: #"^(?:[A-Za-z][A-Za-z0-9+.-]*://|mailto:)\S+$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              let url = URL(string: text) else { return nil }
        guard url.isFileURL else { return .url(url) }
        // ほかのホストのファイルを、同じパスにある手元のファイルと取り違えない。文字列としての候補にも戻さない。
        guard ["", "localhost"].contains(url.host()?.lowercased() ?? "") else { return .paths([]) }
        return .paths(candidates(url.path(percentEncoded: false), readsLine: readsLine))
    }

    private static func markdownDestination(in line: String, at cursor: Int) -> String? {
        let text = line as NSString
        let match = markdownLink?.matches(in: line, range: NSRange(location: 0, length: text.length))
            .first { NSLocationInRange(cursor, $0.range) }
        guard let match else { return nil }
        let destination = text.substring(with: match.range(at: 1))
        return destination.hasPrefix("<") ? String(destination.dropFirst().dropLast()) : destination
    }

    private static func detectedURL(in line: String, at cursor: Int) -> (range: NSRange, text: String)? {
        let text = line as NSString
        for match in detector?.matches(in: line, range: NSRange(location: 0, length: text.length)) ?? [] {
            // インラインコードの閉じ記号と、文を囲む括弧はURLに含めない。
            var url = String(text.substring(with: match.range).prefix { $0 != "`" })
            for (open, close) in [("(", ")"), ("[", "]")] as [(Character, Character)] {
                while url.last == close, url.count(where: { $0 == close }) > url.count(where: { $0 == open }) { url.removeLast() }
            }
            let range = NSRange(location: match.range.location, length: url.utf16.count)
            if NSMaxRange(range) > cursor, explicitURL(url) != nil { return (range, url) }
        }
        return nil
    }

    /// 空白を含む名前も開けるよう、カーソルを囲む引用符の中身を取り出す。
    private static func quoted(in line: String, at cursor: Int) -> [String] {
        let text = line as NSString
        return ["`", "\"", "'"].compactMap { quote in
            let unit = (quote as NSString).character(at: 0)
            var open: Int?
            for offset in 0..<text.length where text.character(at: offset) == unit {
                guard let start = open else { open = offset; continue }
                if start <= cursor, cursor <= offset { return text.substring(with: NSRange((start + 1)..<offset)) }
                open = nil
            }
            return nil
        }
    }

    // macOSのVimの既定の 'isfname' にそろえる。ASCII以外は空白を除いてすべて含む。
    private static func isFileNameCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return !character.isWhitespace }
        return character.isLetter || character.isNumber || "/.-_+,#$%~=".contains(character)
    }

    private static func name(in line: String, at cursor: Int,
                             where isName: (Character) -> Bool) -> Range<String.Index>? {
        let index = String.Index(utf16Offset: cursor, in: line)
        guard let hit = line[index...].firstIndex(where: isName) else { return nil }
        let start = line[..<hit].lastIndex { !isName($0) }.map(line.index(after:)) ?? line.startIndex
        return start..<(line[hit...].firstIndex { !isName($0) } ?? line.endIndex)
    }

    /// Vimと同じく、文末の句読点を1つだけ外す。`..` は残す。
    private static func trimmingPunctuation(_ name: Substring) -> String {
        guard name.count > 2, let last = name.last, ".,".contains(last), name.dropLast().last != "." else { return String(name) }
        return String(name.dropLast())
    }

    /// Markdownのリンクに付く `#見出し` と `%20` は、そのままの名前が無いときだけ外す。
    /// `groups` は、同じ文字列から読んだ候補ごとの組。`#` から後ろは、組の名前をすべて試したあとに外す。
    private static func expanded(_ groups: [[Candidate]]) -> [Candidate] {
        var result: [Candidate] = []
        func append(_ name: String, line: Int?) {
            for path in [name, name.removingPercentEncoding] {
                // `//` だけのコメント記号でルートを開かない。
                guard let path, path.contains(where: { $0 != "/" }), path.utf8.count <= Int(PATH_MAX),
                      !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                      !result.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) else { continue }
                result.append(Candidate(path, line: line))
            }
        }
        for group in groups {
            for candidate in group { append(candidate.path, line: candidate.line) }
            // 組の違いは末尾の `:12` だけなので、`#` より前はどれも同じ。行番号を読んだ最後の候補を使う。
            if let last = group.last, let hash = last.path.firstIndex(of: "#") {
                append(String(last.path[..<hash]), line: last.line)
            }
        }
        return result
    }
}
