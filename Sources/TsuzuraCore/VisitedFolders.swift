import Foundation

package struct VisitedFolders: Codable, Sendable {
    package struct Entry: Codable, Sendable {
        package let path: String
        package var count: Int
        package var lastOpened: Date

        package func score(at now: Date) -> Double {
            let age = now.timeIntervalSince(lastOpened)
            let weight: Double = switch age {
            case ...3_600: 4
            case ...86_400: 2
            case ...604_800: 0.5
            default: 0.25
            }
            return Double(count) * weight
        }
    }

    package struct Candidate: Sendable {
        package let path: String
        package let displayPath: String
    }

    package private(set) var entries: [Entry] = []
    private enum CodingKeys: String, CodingKey { case entries }

    private struct SavedEntry: Decodable {
        let value: Entry?

        init(from decoder: any Decoder) {
            guard let entry = try? Entry(from: decoder), entry.path.utf8.first == 0x2F,
                  !entry.path.utf8.contains(0), entry.count > 0 else {
                value = nil
                return
            }
            value = entry
        }
    }

    package init() {}

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = try container.decode([SavedEntry].self, forKey: .entries).compactMap(\.value)
    }

    package mutating func record(_ path: String, at now: Date) {
        let recordedIndex: Int
        if let index = index(of: path) {
            if entries[index].count < Int.max { entries[index].count += 1 }
            entries[index].lastOpened = now
            recordedIndex = index
        } else {
            recordedIndex = entries.count
            entries.append(Entry(path: path, count: 1, lastOpened: now))
        }
        if entries.count > 500 {
            let recorded = entries.remove(at: recordedIndex)
            entries = Array(ranked(entries, at: now).prefix(499))
            entries.append(recorded)
        }
    }

    @discardableResult
    package mutating func remove(_ path: String) -> Bool {
        guard let index = index(of: path) else { return false }
        entries.remove(at: index)
        return true
    }

    package func candidates(matching query: String, excluding currentPath: String, home: String, at now: Date) -> [Candidate] {
        let filter = PathListFilter(query)
        let eligible = entries.filter { entry in
            !entry.path.utf8.elementsEqual(currentPath.utf8) && filter.matches(entry.path)
        }
        return ranked(eligible, at: now).prefix(50).map { entry in
            Candidate(path: entry.path, displayPath: displayPath(entry.path, home: home))
        }
    }

    private func index(of path: String) -> Int? {
        entries.firstIndex { $0.path.utf8.elementsEqual(path.utf8) }
    }

    private func ranked(_ entries: [Entry], at now: Date) -> [Entry] {
        entries.map { (entry: $0, score: $0.score(at: now)) }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.lastOpened != rhs.entry.lastOpened { return lhs.entry.lastOpened > rhs.entry.lastOpened }
            return lhs.entry.path.utf8.lexicographicallyPrecedes(rhs.entry.path.utf8)
        }.map(\.entry)
    }
}
