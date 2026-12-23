import Foundation

/// エディターとGitビューで別々に持つ、最後に開いた順の履歴。
package struct RecentPaths {
    private static let capacity = 200
    package private(set) var paths: [String] = []

    package init(paths: [String] = []) {
        var seen: Set<Data> = []
        for path in paths where path.hasPrefix("/") && !path.hasSuffix("/") && !path.utf8.contains(0) {
            guard seen.insert(Data(path.utf8)).inserted else { continue }
            self.paths.append(path)
            if self.paths.count == Self.capacity { break }
        }
    }

    package mutating func record(_ path: String) {
        remove(path)
        paths.insert(path, at: 0)
        if paths.count > Self.capacity { paths.removeLast() }
    }

    package mutating func remove(_ path: String) {
        paths.removeAll { $0.utf8.elementsEqual(path.utf8) }
    }

    package func candidates(matching query: String, home: String) -> [PathCandidate] {
        PathListFilter(query).candidates(in: paths.lazy.map { (path: $0, modificationDate: nil) }, home: home)
    }
}
