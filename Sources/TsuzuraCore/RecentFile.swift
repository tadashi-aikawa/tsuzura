import Foundation

package struct RecentFile: Sendable {
    package enum Kind: Sendable { case file, folder, package }

    package static let searchLimit = 200
    package let path: String
    package let modificationDate: Date
    let kind: Kind

    package init(path: String, modificationDate: Date, kind: Kind) {
        self.path = path
        self.modificationDate = modificationDate
        self.kind = kind
    }

    package static func cutoff(at now: Date) -> Date {
        now.addingTimeInterval(-7 * 86_400)
    }

    package func isEligible(in home: String, since cutoff: Date) -> Bool {
        let prefix = home.hasSuffix("/") ? home : home + "/"
        guard kind != .folder, modificationDate >= cutoff, !path.utf8.contains(0),
              path.utf8.starts(with: prefix.utf8), !path.utf8.elementsEqual(home.utf8) else { return false }
        let relative = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        return !relative.isEmpty && pathComponents(of: relative).first != "Library" &&
            !pathComponents(of: path).contains { $0.utf8.first == 0x2E }
    }

    package static func searchResults(_ entries: [Self], in home: String, since cutoff: Date) -> [Self] {
        let sorted = entries.sorted {
            if $0.modificationDate != $1.modificationDate { return $0.modificationDate > $1.modificationDate }
            return $0.path.utf8.lexicographicallyPrecedes($1.path.utf8)
        }
        return firstEligible(sorted, in: home, since: cutoff)
    }

    package static func firstEligible(_ sorted: some Sequence<Self>, in home: String, since cutoff: Date) -> [Self] {
        var seen: Set<Data> = []
        var results: [Self] = []
        for entry in sorted where entry.isEligible(in: home, since: cutoff) && seen.insert(Data(entry.path.utf8)).inserted {
            results.append(entry)
            if results.count == searchLimit { break }
        }
        return results
    }

    package static func candidates(matching query: String, in results: [Self], home: String) -> [PathCandidate] {
        let filter = PathListFilter(query)
        return Array(results.lazy.compactMap { filter.candidate($0.path, home: home, modificationDate: $0.modificationDate) }.prefix(50))
    }
}
