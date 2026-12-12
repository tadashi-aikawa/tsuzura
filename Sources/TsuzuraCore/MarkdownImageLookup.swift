import Foundation

/// Markdownの描画ごとに、ルートの探索と名前の索引をそれぞれ一度だけ共有する。
package actor MarkdownImageLookup {
    package enum Reference: Sendable { case wiki, site }
    struct Candidate {
        let url: URL
        let relativePath: ArraySlice<String>
        let distance: Int
    }
    static let searchTimeLimit: Duration = .milliseconds(300)
    private let directory: URL
    private var rootTask: Task<URL?, Never>?
    private var indexTask: Task<[String: [Candidate]], Never>?

    package init(directory: URL) { self.directory = directory }

    package func resolve(_ file: URL, as reference: Reference) async -> URL {
        if await FileIO.run({ FileManager.default.fileExists(atPath: file.path) }) { return file }

        if rootTask == nil {
            rootTask = Task { [directory] in
                await FileIO.run {
                    let volume = try? directory.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey])
                    guard volume?.volumeIsLocal == true, let boundary = volume?.volume else { return nil }
                    return Self.searchRoot(from: directory, through: boundary)
                }
            }
        }
        guard let root = await rootTask?.value else { return file }
        let folder = directory.pathComponents
        let path = file.pathComponents
        if reference == .wiki && path.starts(with: folder) {
            let relative = path.dropFirst(folder.count).joined(separator: "/")
            let candidate = root.appending(path: relative, directoryHint: .notDirectory)
            if await FileIO.run({
                let flags = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return flags?.isRegularFile == true && flags?.isSymbolicLink == false
                    && candidate.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents)
            }) { return candidate }
        }
        if indexTask == nil {
            indexTask = Task { [directory] in
                await FileIO.run { Self.index(in: root, near: directory) }
            }
        }
        guard let candidates = await indexTask?.value[file.lastPathComponent] else { return file }
        var best: Candidate?
        var longest = 0
        for candidate in candidates {
            let length = reference == .wiki ? 1
                : zip(path.reversed(), candidate.relativePath.reversed()).prefix(while: ==).count
            if let best, length < longest || length == longest && (candidate.distance > best.distance
                || candidate.distance == best.distance && !candidate.url.path.utf8.lexicographicallyPrecedes(best.url.path.utf8)) {
                continue
            }
            best = candidate
            longest = length
        }
        return best?.url ?? file
    }

    static func searchRoot(from directory: URL, through boundary: URL,
                           deadline: ContinuousClock.Instant = .now + MarkdownImageLookup.searchTimeLimit) -> URL? {
        let manager = FileManager.default
        var folder = directory
        var worktree: URL?
        while ContinuousClock.now < deadline {
            if manager.fileExists(atPath: folder.appending(component: ".obsidian").path) { return folder }
            if worktree == nil, manager.fileExists(atPath: folder.appending(component: ".git").path) { worktree = folder }
            if folder.path == boundary.path { break }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { break }
            folder = parent
        }
        return worktree
    }

    static func index(in root: URL, near directory: URL, limit: Int = 5000,
                      deadline: ContinuousClock.Instant = .now + MarkdownImageLookup.searchTimeLimit) -> [String: [Candidate]] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isVolumeKey]
        // 列挙したURLだけに /private が付く場合も、ルートからの階層で距離を比べる。
        let from = directory.pathComponents.dropFirst(root.pathComponents.count)
        var names: [String: [Candidate]] = [:]
        // 深い依存フォルダだけで上限を使い切らないよう、浅い階層から列挙する。
        var folders = [(url: root, depth: 0)]
        var next = 0, remaining = limit
        while next < folders.count, remaining > 0, ContinuousClock.now < deadline {
            let folder = folders[next]
            next += 1
            guard let entries = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { continue }
            while remaining > 0, ContinuousClock.now < deadline, let url = entries.nextObject() as? URL {
                remaining -= 1
                guard let flags = try? url.resourceValues(forKeys: keys), flags.isVolume == false, flags.isSymbolicLink == false else { continue }
                if flags.isDirectory == true && flags.isPackage == false {
                    folders.append((url, folder.depth + 1))
                } else if flags.isRegularFile == true {
                    let path = url.pathComponents.suffix(folder.depth + 1)
                    let common = zip(from, path.dropLast()).prefix(while: ==).count
                    let distance = from.count + folder.depth - 2 * common
                    names[url.lastPathComponent, default: []].append(Candidate(url: url, relativePath: path, distance: distance))
                }
            }
        }
        return names
    }
}
