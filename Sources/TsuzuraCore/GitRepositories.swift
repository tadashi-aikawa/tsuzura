import Foundation

/// gz の入力を始めた時点の候補。表示にはリンク元のパスを使い、重複と移動先はリンク先で判定する。
package struct GitRepositories: Sendable {
    private var paths: [String] = []
    private var roots: [Data: Data] = [:]
    package private(set) var unreadableParents: [URL] = []

    package init() {}

    /// 探索中も開いているタブはすぐ選べる。探索を共有するため、除外と表示順はペインごとに決める。
    package func ordered(history: [String], views: [GitViewReader], excluding current: URL?) -> Self {
        var result = Self()
        result.unreadableParents = unreadableParents
        var known = roots
        for reader in views { known[Data(reader.root.path.utf8)] = Data(reader.worktreeRoot.path.utf8) }
        result.roots = known
        var seen = Set<Data>()
        if let current { seen.insert(Data(current.path.utf8)) }
        for path in history + views.map({ $0.root.path }) + paths {
            let id = Data(path.utf8)
            guard let root = known[id], seen.insert(root).inserted else { continue }
            result.paths.append(path)
        }
        return result
    }

    package static func load(history: [String], folders: VisitedFolders, parents: [URL]) async throws -> Self {
        try await GitViewReader.background { cancelled in
            var result = Self()
            var seen = Set<Data>()

            func include(_ directory: URL, onlyRoot: Bool) {
                // 過去に開いたGitルートが消えたとき、外側のリポジトリへ読み替えない。
                guard let tree = GitWorktree(containing: directory, onlyRoot: onlyRoot, isCancelled: cancelled),
                      tree.relativeDirectory != nil else { return }
                let key = Data(tree.root.path.utf8)
                guard seen.insert(key).inserted else { return }
                let path = tree.rootForNavigation(from: directory, isCancelled: cancelled).path
                result.paths.append(path)
                result.roots[Data(path.utf8)] = key
            }

            for path in history {
                if cancelled() { throw CancellationError() }
                include(URL(filePath: path, directoryHint: .isDirectory), onlyRoot: true)
            }
            for path in folders.rankedPaths(at: Date()) {
                if cancelled() { throw CancellationError() }
                include(URL(filePath: path, directoryHint: .isDirectory), onlyRoot: false)
            }
            for parent in parents {
                if cancelled() { throw CancellationError() }
                // 親自体がリンクのときも、列挙で得た実体のパスを候補へ持ち込まない。
                let resolved = parent.resolvingSymlinksInPath()
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: resolved.path) else {
                    result.unreadableParents.append(parent)
                    continue
                }
                for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                    if cancelled() { throw CancellationError() }
                    let child = parent.appending(component: name, directoryHint: .isDirectory)
                    if GitWorktree.hasWorktreeMarker(child) { include(child, onlyRoot: true) }
                }
            }
            return result
        }
    }

    package func candidates(matching query: String, home: String) -> [PathCandidate] {
        PathListFilter(query).candidates(in: paths, display: { displayPath($0, home: home) }) { path, display, matches in
            PathCandidate(path: path, displayPath: display, matches: matches, modificationDate: nil,
                          isDirectory: true, isGitRoot: true)
        }
    }

    package func sameRoot(_ lhs: String, _ rhs: String) -> Bool {
        guard let root = roots[Data(lhs.utf8)] else { return false }
        return root == roots[Data(rhs.utf8)]
    }

    package func open(_ path: String) async throws -> GitViewReader {
        let reader = try await GitViewReader.open(in: URL(filePath: path, directoryHint: .isDirectory))
        guard roots[Data(path.utf8)] == Data(reader.worktreeRoot.path.utf8) else { throw GitViewError.noWorktree }
        return reader
    }
}
