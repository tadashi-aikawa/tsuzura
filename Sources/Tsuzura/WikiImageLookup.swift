import Foundation
import TsuzuraCore

/// Markdownの描画ごとに、ルートの探索と名前の索引をそれぞれ一度だけ共有する。
actor WikiImageLookup {
    static let searchTimeLimit: Duration = .milliseconds(300)
    private let directory: URL
    private var rootTask: Task<URL?, Never>?
    private var indexTask: Task<[String: URL], Never>?

    init(directory: URL) { self.directory = directory }

    func resolve(_ file: URL) async -> URL {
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
        if path.starts(with: folder) {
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
        return await indexTask?.value[file.lastPathComponent] ?? file
    }

    static func searchRoot(from directory: URL, through boundary: URL,
                           deadline: ContinuousClock.Instant = .now + WikiImageLookup.searchTimeLimit) -> URL? {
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
                      deadline: ContinuousClock.Instant = .now + WikiImageLookup.searchTimeLimit) -> [String: URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isVolumeKey]
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
        // 列挙したURLだけに /private が付く場合も、ルートからの階層で距離を比べる。
        let from = directory.pathComponents.dropFirst(root.pathComponents.count)
        var names: [String: (url: URL, distance: Int)] = [:]
        for _ in 0..<limit {
            guard ContinuousClock.now < deadline, let url = entries.nextObject() as? URL else { break }
            let flags = try? url.resourceValues(forKeys: keys)
            if flags?.isVolume == true || flags?.isSymbolicLink == true {
                entries.skipDescendants()
                continue
            }
            guard flags?.isRegularFile == true else { continue }
            let path = url.pathComponents.suffix(entries.level).dropLast()
            let common = zip(from, path).prefix(while: { $0 == $1 }).count
            let distance = from.count + path.count - 2 * common
            let name = url.lastPathComponent
            if let old = names[name], old.distance < distance
                || old.distance == distance && !url.path.utf8.lexicographicallyPrecedes(old.url.path.utf8) { continue }
            names[name] = (url, distance)
        }
        return names.mapValues(\.url)
    }
}
