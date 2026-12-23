import Foundation
import TsuzuraCore

@MainActor
final class VisitedFolderStore {
    private static let key = "visitedFolders"
    // UserDefaults の読み書きはスレッドセーフだが、型は Sendable に適合していない。
    private struct ThreadSafeDefaults: @unchecked Sendable {
        let value: UserDefaults
    }
    private(set) var folders: VisitedFolders
    private let defaults: ThreadSafeDefaults?
    private let saveQueue = DispatchQueue(label: "com.tadashi-aikawa.tsuzura.visited-folders")
    private var pendingSave: Task<Void, Never>?
    private var needsSave = false
    private var revision = 0
    private var gitRoots: Set<Data> = []
    private var rootScan: Task<Void, Never>?

    init(folders: VisitedFolders = VisitedFolders(), defaults: UserDefaults? = nil) {
        self.folders = folders
        self.defaults = defaults.map(ThreadSafeDefaults.init)
    }

    static func load(defaults: UserDefaults) async -> VisitedFolderStore {
        let key = Self.key
        let storage = ThreadSafeDefaults(value: defaults)
        let folders: VisitedFolders = await FileIO.run {
            guard let data = storage.value.data(forKey: key) else { return VisitedFolders() }
            return (try? JSONDecoder().decode(VisitedFolders.self, from: data)) ?? VisitedFolders()
        }
        return VisitedFolderStore(folders: folders, defaults: defaults)
    }

    func record(_ path: String) {
        folders.record(path, at: Date())
        if !gitRoots.isEmpty, folders.entries.count == VisitedFolders.capacity { discardRemovedRoots() }
        scheduleSave()
    }

    func remove(_ path: String) {
        if folders.remove(path) {
            gitRoots.remove(Data(path.utf8))
            scheduleSave()
        }
    }

    private func discardRemovedRoots() {
        gitRoots.formIntersection(folders.entries.lazy.map { Data($0.path.utf8) })
    }

    // 遅いボリュームがあっても、z を開き直すたびに判定処理を増やさない。
    func refreshGitRoots() async -> Bool {
        let previous = gitRoots
        if rootScan == nil {
            let paths = folders.entries.sorted { $0.lastOpened > $1.lastOpened }.map(\.path)
            rootScan = Task {
                // 古い履歴の読み取りで止まっても、直近の判定は次の絞り込みから使えるようにする。
                for start in stride(from: 0, to: paths.count, by: 32) {
                    let batch = paths[start...].prefix(32)
                    let roots = await FileIO.run {
                        batch.filter { GitWorktree.hasWorktreeMarker(URL(filePath: $0, directoryHint: .isDirectory)) }
                    }
                    gitRoots.subtract(batch.map { Data($0.utf8) })
                    gitRoots.formUnion(roots.map { Data($0.utf8) })
                }
                discardRemovedRoots()
                rootScan = nil
            }
        }
        await rootScan?.value
        return gitRoots != previous
    }

    func candidates(matching query: String, excluding path: String, home: String) -> [PathCandidate] {
        folders.candidates(matching: query, excluding: path, home: home, at: Date(), gitRoots: gitRoots)
    }

    private func scheduleSave() {
        guard defaults != nil else { return }
        needsSave = true
        revision += 1
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            pendingSave = nil
            enqueueSave()
        }
    }

    private func enqueueSave() {
        guard let defaults, needsSave else { return }
        needsSave = false
        let snapshot = folders
        let key = Self.key
        saveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { defaults.value.set(data, forKey: key) }
        }
    }

    func flush() async {
        while true {
            let targetRevision = revision
            pendingSave?.cancel()
            pendingSave = nil
            enqueueSave()
            await withCheckedContinuation { continuation in
                saveQueue.async { continuation.resume() }
            }
            if targetRevision == revision { return }
        }
    }
}
