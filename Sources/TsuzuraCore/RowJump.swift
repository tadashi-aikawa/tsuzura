import Foundation

extension String {
    func nameMatch(_ query: String, in range: Range<Index>? = nil) -> Range<Index>? {
        self.range(of: query, options: .caseInsensitive, range: range)
    }

    /// 一覧とGitビューで、移動先を決めたときと同じ照合規則で強調する。
    package func forEachNameMatch(_ query: String, _ visit: (NSRange) -> Void) {
        guard !query.isEmpty else { return }
        var start = startIndex
        while start < endIndex, let range = nameMatch(query, in: start..<endIndex), !range.isEmpty {
            visit(NSRange(range, in: self))
            start = range.upperBound
        }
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
        package let isEnterTarget: Bool
        package fileprivate(set) var label: Character?
    }

    package enum Result: Equatable {
        case update, cancel, move(Target)
    }

    private static let alphabet = "asdfghjklqwertyuiopzxcvbnm"
    private let rows: [Row]
    package private(set) var query = ""
    package private(set) var matches: [Target: Match] = [:]
    private var previousLabels: [Target: Character] = [:]
    private var first: Target?
    package var hasNoMatches: Bool { !query.isEmpty && first == nil }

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
        case "\r": return first.map(Result.move) ?? .update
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
            previousLabels = [:]
            first = rows.first?.target
            return .update
        }
        matchRows()
        return .update
    }

    private mutating func matchRows() {
        matches.removeAll(keepingCapacity: true)
        var ordered: [Target] = []
        var blocked: Set<Character> = []
        for row in rows {
            let name = row.name
            guard var range = name.nameMatch(query) else { continue }
            matches[row.target] = Match(range: NSRange(range, in: name), isEnterTarget: ordered.isEmpty)
            ordered.append(row.target)
            // 名前の強調は最初の一致だけ。ラベルは重なりを含む全一致の続きと衝突させない。
            while range.upperBound < name.endIndex {
                blocked.formUnion(String(name[range.upperBound]).folding(options: .caseInsensitive, locale: nil))
                let next = name.index(after: range.lowerBound)
                guard let following = name.nameMatch(query, in: next..<name.endIndex) else { break }
                range = following
            }
        }
        first = ordered.first
        guard !ordered.isEmpty else { return }

        let available = Self.alphabet.filter { !blocked.contains($0) }
        let labeled = ordered.prefix(available.count)
        var unused = Set(available)
        for target in labeled {
            if let label = previousLabels[target], unused.remove(label) != nil {
                matches[target]?.label = label
            }
        }
        var remaining = available.filter { unused.contains($0) }.makeIterator()
        for target in labeled where matches[target]?.label == nil {
            matches[target]?.label = remaining.next()
        }
        previousLabels = matches.compactMapValues(\.label)
    }
}
