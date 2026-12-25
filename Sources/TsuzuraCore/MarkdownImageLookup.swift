import Foundation

/// Markdownの描画ごとに、ルートの探索と名前の索引をそれぞれ一度だけ共有する。
package actor MarkdownImageLookup {
    package enum Reference: Sendable { case wiki, site }
    struct Folder {
        let url: URL
        /// ルートからのパス。
        let path: [String]
        /// Markdownのフォルダからの、階層の移動の数。
        let distance: Int
    }
    /// URLとパスは、名前が一致した項目だけで組み立てる。
    struct Candidate {
        let folder: Folder
        let name: String
        var url: URL { folder.url.appending(component: name, directoryHint: .notDirectory) }
        var relativePath: [String] { folder.path + [name] }
        var distance: Int { folder.distance }
    }
    struct Index {
        let names: [String: [Candidate]]
        /// 件数と時間の上限で打ち切らず、最後まで列挙した。
        let isComplete: Bool
    }
    static let searchTimeLimit: Duration = .milliseconds(300)
    private let directory: URL
    private var rootTask: Task<URL?, Never>?
    private var indexTask: Task<Index, Never>?

    package init(directory: URL) { self.directory = directory }

    package func resolve(_ file: URL, as reference: Reference) async -> URL {
        if await FileIO.run({ FileManager.default.fileExists(atPath: file.path) }) { return file }

        if rootTask == nil {
            rootTask = Task { [directory] in
                await FileIO.run { Self.localVolume(of: directory).flatMap { Self.searchRoot(from: directory, through: $0) } }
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
        guard let candidates = await indexTask?.value.names[file.lastPathComponent] else { return file }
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

    /// `directory` のあるローカルボリュームのルート。ルートの探索はここより上へ出ない。
    static func localVolume(of directory: URL) -> URL? {
        let volume = try? directory.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey])
        return volume?.volumeIsLocal == true ? volume?.volume : nil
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
                      deadline: ContinuousClock.Instant = .now + MarkdownImageLookup.searchTimeLimit,
                      isCancelled: () -> Bool = { false }) -> Index {
        let from = directory.pathComponents.dropFirst(root.pathComponents.count)
        var names: [String: [Candidate]] = [:]
        // 深い依存フォルダだけで上限を使い切らないよう、浅い階層から列挙する。
        var folders = [Folder(url: root, path: [], distance: from.count)]
        var next = 0, remaining = limit
        while next < folders.count, remaining > 0, ContinuousClock.now < deadline, !isCancelled() {
            let folder = folders[next]
            next += 1
            BulkDirectoryListing.visit(folder.url) { entry in
                guard remaining > 0, ContinuousClock.now < deadline else { return false }
                remaining -= 1
                switch entry.kind {
                case .file: names[entry.name, default: []].append(Candidate(folder: folder, name: entry.name))
                case .folder:
                    let url = folder.url.appending(component: entry.name, directoryHint: .isDirectory)
                    if entry.needsFolderCheck {
                        let flags = try? url.resourceValues(forKeys: [.isVolumeKey, .isPackageKey])
                        guard flags?.isVolume == false, flags?.isPackage == false else { return true }
                    }
                    let path = folder.path + [entry.name]
                    folders.append(Folder(url: url, path: path,
                                          distance: from.count + path.count - 2 * zip(from, path).prefix(while: ==).count))
                case .other: break
                }
                return true
            }
        }
        return Index(names: names, isComplete: next == folders.count && remaining > 0 && ContinuousClock.now < deadline)
    }
}
