import Foundation

extension String {
    func nameMatch(_ query: String, in range: Range<Index>? = nil) -> Range<Index>? {
        self.range(of: query, options: .caseInsensitive, range: range)
    }
}

package struct RowJump {
    package struct Target: Hashable {
        package let pane: UUID
        package let row: Int

        package init(pane: UUID, row: Int) {
            self.pane = pane
            self.row = row
        }
    }

    package struct Row {
        package let target: Target
        package let name: String

        package init(pane: UUID, row: Int, name: String) {
            target = Target(pane: pane, row: row)
            self.name = name
        }
    }

    package struct Match {
        package let range: NSRange
        package fileprivate(set) var label: Character?
    }

    package enum Result: Equatable {
        case update, cancel, move(Target)
    }

    private static let alphabet = "asdfghjklqwertyuiopzxcvbnm"
    private let rows: [Row]
    package private(set) var query = ""
    package private(set) var matches: [Target: Match] = [:]
    private var first: Target?

    /// 他ペインの行はレイアウト順、各ペイン内では上から順に渡す。
    package init(rows: [Row], active: UUID, cursor: Int) {
        let nearby = rows.filter { $0.target.pane == active }.sorted {
            (abs($0.target.row - cursor), $0.target.row) < (abs($1.target.row - cursor), $1.target.row)
        }
        self.rows = nearby + rows.filter { $0.target.pane != active }
        first = self.rows.first?.target
    }

    package mutating func input(_ key: KeyStroke?) -> Result {
        guard let key, key.modifiers.isEmpty else { return .cancel }
        switch key.key {
        case "\r": return first.map(Result.move) ?? .cancel
        case "\u{7f}", "\u{08}":
            guard !query.isEmpty else { return .cancel }
            query.removeLast()
        default:
            guard key.key.count == 1, let scalar = key.key.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar), !(0xf700...0xf8ff).contains(scalar.value) else {
                return .cancel
            }
            if let target = matches.first(where: { $0.value.label.map { String($0) == key.key.lowercased() } == true })?.key {
                return .move(target)
            }
            query += key.key
        }
        guard !query.isEmpty else {
            matches = [:]
            first = rows.first?.target
            return .update
        }
        return matchRows()
    }

    private mutating func matchRows() -> Result {
        let previous = matches
        matches.removeAll(keepingCapacity: true)
        var ordered: [Target] = []
        var blocked: Set<Character> = []
        for row in rows {
            let name = row.name
            guard var range = name.nameMatch(query) else { continue }
            ordered.append(row.target)
            matches[row.target] = Match(range: NSRange(range, in: name))
            // 強調は先頭だけ。ラベルは重なりを含む全一致の続きと衝突させない。
            while range.upperBound < name.endIndex {
                blocked.formUnion(String(name[range.upperBound]).folding(options: .caseInsensitive, locale: nil))
                let next = name.index(after: range.lowerBound)
                guard let following = name.nameMatch(query, in: next..<name.endIndex) else { break }
                range = following
            }
        }
        first = ordered.first
        guard let first else { return .cancel }
        if ordered.count == 1 { return .move(first) }

        let available = Self.alphabet.filter { !blocked.contains($0) }
        let labeled = ordered.prefix(available.count)
        var unused = Set(available)
        for target in labeled {
            if let label = previous[target]?.label, unused.remove(label) != nil {
                matches[target]?.label = label
            }
        }
        var remaining = available.filter { unused.contains($0) }.makeIterator()
        for target in labeled where matches[target]?.label == nil {
            matches[target]?.label = remaining.next()
        }
        return .update
    }
}
