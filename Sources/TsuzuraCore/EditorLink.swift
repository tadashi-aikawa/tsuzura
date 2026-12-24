import Foundation

/// エディターの gf・gx で開く対象。
package enum EditorLink: Equatable, Sendable {
    case url(URL)
    /// 開く候補。先頭から順に探し、最初に実在した項目を使う。
    case paths([String])

    /// カーソルの両側で読む長さ。改行のない巨大な本文でもキー入力を待たせない。
    private static let reach = 4096
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    // 行き先は <> で囲んだ形か、対になった括弧1段までを含む空白なしの形。後ろに題を付けられる。
    private static let markdownLink = try? NSRegularExpression(
        pattern: #"\[[^\[\]]*\]\(\s*(<[^<>]+>|(?:[^()<\s]|\([^()\s]*\))[^()\s]*(?:\([^()\s]*\)[^()\s]*)*)"#
            + #"(?:\s+(?:"[^"]*"|'[^']*'|\([^()]*\)))?\s*\)"#)

    init(selection: String) {
        let text = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        self = Self.explicitURL(text) ?? .paths(Self.expanded([text]))
    }

    /// `row` はカーソルのある行の範囲。Vimと同じく、カーソルの上かその右にある最初の対象を使う。
    init(text: NSString, row: Range<Int>, cursor offset: Int) {
        guard !row.isEmpty else { self = .paths([]); return }
        let near = max(row.lowerBound, offset - Self.reach)..<min(row.upperBound, offset + Self.reach)
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(near))
        let line = text.substring(with: range), cursor = offset - range.location

        // リンクの上では行き先だけを使う。行き先が無いときに、文字や後ろの別のパスを開かない。
        if let destination = Self.markdownDestination(in: line, at: cursor) {
            self = Self.explicitURL(destination) ?? .paths(Self.expanded([destination]))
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
           let link = Self.explicitURL(url.text) {
            self = link
            return
        }
        let names = Self.quoted(in: line, at: cursor) + [whole, unpunctuated, ascii].compactMap { $0.map { Self.trimmingPunctuation(line[$0]) } }
        self = .paths(Self.expanded(names))
    }

    /// 候補ごとに `folders` の順で探す。絶対パスと `~` はどのフォルダでも同じ場所を指す。
    package static func destination(of paths: [String], from folders: [URL], home: URL,
                                    in fileSystem: any FileSystem) async -> PathDestination? {
        for path in paths {
            for folder in folders {
                guard !Task.isCancelled else { return nil }
                if let found = await PathInput(path, directory: folder, home: home).destination(in: fileSystem) { return found }
            }
        }
        return nil
    }

    // スキームのない `README.md` や `example.com` はURLとして扱わない。
    private static func explicitURL(_ text: String) -> EditorLink? {
        guard text.range(of: #"^(?:[A-Za-z][A-Za-z0-9+.-]*://|mailto:)\S+$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              let url = URL(string: text) else { return nil }
        guard url.isFileURL else { return .url(url) }
        // ほかのホストのファイルを、同じパスにある手元のファイルと取り違えない。文字列としての候補にも戻さない。
        guard ["", "localhost"].contains(url.host()?.lowercased() ?? "") else { return .paths([]) }
        return .paths([url.path(percentEncoded: false)])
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
    private static func expanded(_ names: [String]) -> [String] {
        var result: [String] = []
        for name in names {
            let file = name.firstIndex(of: "#").map { String(name[..<$0]) } ?? name
            for path in [name, name.removingPercentEncoding, file, file.removingPercentEncoding] {
                // `//` だけのコメント記号でルートを開かない。
                guard let path, path.contains(where: { $0 != "/" }), path.utf8.count <= Int(PATH_MAX),
                      !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                      !result.contains(where: { $0.utf8.elementsEqual(path.utf8) }) else { continue }
                result.append(path)
            }
        }
        return result
    }
}
