import Foundation

/// TextKitから受け取った各行の見えている部分だけを調べる。位置は本文先頭からのUTF-16単位。
package struct EditorJump {
    package struct Line {
        let pane: UUID
        let offset: Int
        let text: String

        package init(pane: UUID, offset: Int, text: String) {
            self.pane = pane
            self.offset = offset
            self.text = text
        }
    }

    package struct Target: Hashable {
        package let pane: UUID
        package let offset: Int
    }

    package struct Match {
        package let target: Target
        package let range: NSRange
        package fileprivate(set) var isEnterTarget = false
        package fileprivate(set) var label: Character?
    }

    package enum Result: Equatable {
        case update, cancel, move(Target)
    }

    private var lines: [Line]
    private let active: UUID
    private let cursor: Int
    private let source: NSString
    private let otherSources: [NSString]
    private let count: Int
    package let op: String?
    package private(set) var query = ""
    package private(set) var matches: [Match] = []
    private var labels: [Target: Character] = [:]
    // スクロール前に打とうとした検索語の続きを、移動や削除の確定キーに変えない。
    private var blocked = Set<Character>()

    /// 操作中のペインから始め、各ペイン内は上から順に渡す。ラベルはカーソルからの距離で並べない。
    package init(lines: [Line], active: UUID, cursor: Int, op: String?, count: Int, source: NSString,
                 otherSources: [NSString] = []) {
        self.lines = lines
        self.active = active
        self.cursor = cursor
        self.source = source
        self.otherSources = otherSources
        self.op = op
        self.count = count
    }

    package mutating func input(_ key: KeyStroke?) -> Result {
        guard let key, key.modifiers.isEmpty else { return .cancel }
        switch key.key {
        case "\r":
            guard !query.isEmpty else { return .cancel }
            return matches.first(where: \.isEnterTarget).map { .move($0.target) } ?? .update
        case "\u{7f}", "\u{08}":
            guard !query.isEmpty else { return .cancel }
            query.removeLast()
        default:
            guard key.key.count == 1, let character = key.key.first, let scalar = character.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar), !(0xf700...0xf8ff).contains(scalar.value)
            else { return .cancel }
            if let match = matches.first(where: { $0.label == character }) { return .move(match.target) }
            query.append(character)
        }
        blocked = continuations()
        update()
        return .update
    }

    // 入力時に全ペインの本文を調べ、スクロール中は再利用する。
    // 同じ文字が何万回続いても、ラベルに使える文字を1つ除くごとに次の検索へ進む。
    private func continuations() -> Set<Character> {
        guard !query.isEmpty else { return [] }
        let literal = NSRegularExpression.escapedPattern(for: query)
        let options: NSRegularExpression.Options = query.contains(where: \.isUppercase) ? [] : .caseInsensitive
        var blocked = Set<Character>()
        for text in [source] + otherSources {
            var start = 0
            while start < text.length {
                let available = RowJump.alphabet.filter { !blocked.contains($0) }
                guard !available.isEmpty else { return blocked }
                let pattern = literal + "([" + available + available.uppercased() + "])"
                guard let regex = try? NSRegularExpression(pattern: pattern, options: options),
                      let hit = regex.firstMatch(in: text as String, range: NSRange(start..<text.length)) else { break }
                blocked.formUnion(text.substring(with: hit.range(at: 1)).lowercased())
                start = NSMaxRange(text.rangeOfComposedCharacterSequence(at: hit.range.location))
            }
        }
        return blocked
    }

    package mutating func refresh(lines: [Line]) {
        self.lines = lines
        update()
    }

    private mutating func update() {
        matches.removeAll(keepingCapacity: true)
        guard !query.isEmpty else { labels.removeAll(); return }
        let options: String.CompareOptions = query.contains(where: \.isUppercase) ? [] : .caseInsensitive
        for line in lines {
            let text = line.text
            var start = text.startIndex
            while start < text.endIndex,
                  let range = text.range(of: query, options: options, range: start..<text.endIndex), !range.isEmpty {
                let local = NSRange(range, in: text)
                let offset = line.offset + local.location
                let target = Target(pane: line.pane, offset: offset)
                matches.append(Match(target: target, range: NSRange(location: offset, length: local.length)))
                // 「aa」の次の「a」も絞り込みに使えるよう、重なる一致の続きも予約する。
                if range.upperBound < text.endIndex {
                    blocked.formUnion(text[range.upperBound].lowercased())
                }
                start = text.index(after: range.lowerBound)
            }
        }
        guard !matches.isEmpty else { return }
        let localCount = matches.prefix { $0.target.pane == active }.count
        if localCount > 0 {
            let local = matches.prefix(localCount)
            let next = local.firstIndex { $0.target.offset > cursor }
            var index = ((next ?? 0) + (count - 1) % localCount) % localCount
            // flash.nvim は本文全体で次に当たる位置が見えない場合、直前の一致を強調する。
            // 表示中に次の一致がなければ、折り返し先を決めるときだけ表示外を調べる。
            if next == nil, count == 1, let previous = local.lastIndex(where: { $0.target.offset < cursor }) {
                let start = cursor < source.length ? NSMaxRange(source.rangeOfComposedCharacterSequence(at: cursor)) : source.length
                let after = source.range(of: query, options: options, range: NSRange(start..<source.length))
                if after.location != NSNotFound || source.range(of: query, options: options).location != local[0].target.offset {
                    index = previous
                }
            }
            matches[index].isEnterTarget = true
        } else if op == nil {
            // 操作中の本文に一致がないとき、Enterだけで別のファイルを編集しない。
            matches[0].isEnterTarget = true
        }

        let alphabet = RowJump.alphabet.filter { !blocked.contains($0) }
        let available = alphabet + alphabet.uppercased()
        var unused = Set(available)
        let indices = matches.indices.prefix(available.count)
        for i in indices {
            if let label = labels[matches[i].target], unused.remove(label) != nil { matches[i].label = label }
        }
        var remaining = available.filter { unused.contains($0) }.makeIterator()
        labels.removeAll(keepingCapacity: true)
        for i in indices {
            let label = matches[i].label ?? remaining.next()
            matches[i].label = label
            if let label, label.isLowercase { labels[matches[i].target] = label }
        }
    }
}
