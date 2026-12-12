import Foundation
import TsuzuraCore

@MainActor
final class GitStatusLoader {
    static let shared = GitStatusLoader()

    @MainActor
    private final class Request {
        let started = ContinuousClock.now
        let task: Task<GitFolderStatus?, Never>
        var listeners: Set<UUID> = []

        init(task: Task<GitFolderStatus?, Never>) { self.task = task }
    }

    private let read: (URL) async -> GitFolderStatus?
    private let readPreview: (URL) async -> GitFolderStatus?
    typealias Changes = Result<DescendantSearch.Snapshot, GitStatusReader.Failure>
    let readChanges: (URL) async -> Changes
    private var pending: [Data: Request] = [:]
    private var previewCache: [Data: GitDirectoryMarks?] = [:]
    private var previewAccessOrder: [Data] = []
    private var previewGeneration: UInt64 = 0

    convenience init() {
        self.init(read: { await GitStatusReader().load(in: $0) },
                  readPreview: { await GitStatusReader(timeLimit: .seconds(1)).load(in: $0) })
    }

    init(read: @escaping (URL) async -> GitFolderStatus?, readPreview: ((URL) async -> GitFolderStatus?)? = nil,
         readChanges: @escaping (URL) async -> Changes = { await GitStatusReader().changes(in: $0) }) {
        self.read = read
        self.readPreview = readPreview ?? read
        self.readChanges = readChanges
    }

    func loadPreview(in directory: URL) async -> GitDirectoryMarks? {
        guard !Task.isCancelled else { return nil }
        let path = Data(directory.path.utf8)
        if let marks = previewCache[path] {
            recordPreviewAccess(path)
            return marks
        }

        let generation = previewGeneration
        let marks = await readPreview(directory)?.marks
        guard !Task.isCancelled else { return nil }
        if previewGeneration == generation {
            // 印が得られなかったフォルダも覚えて、同じパスへの再問い合わせを防ぐ。
            previewCache.updateValue(marks, forKey: path)
            recordPreviewAccess(path)
        }
        return marks
    }

    private func recordPreviewAccess(_ path: Data) {
        previewAccessOrder.removeAll { $0 == path }
        previewAccessOrder.append(path)
        if previewAccessOrder.count > 32 { previewCache.removeValue(forKey: previewAccessOrder.removeFirst()) }
    }

    func invalidatePreviewCache() {
        previewGeneration &+= 1
        previewCache.removeAll()
        previewAccessOrder.removeAll()
    }

    func load(in directory: URL, after listingStarted: ContinuousClock.Instant) async -> GitFolderStatus? {
        guard !Task.isCancelled else { return nil }
        let path = Data(directory.path.utf8)
        // 同じフォルダの同時読み込みをまとめる。操作後の読み直しには、操作前に始めた結果を使わない。
        let request: Request
        if let existing = pending[path], existing.started >= listingStarted {
            request = existing
        } else {
            request = Request(task: Task { await read(directory) })
            pending[path] = request
        }
        let listener = UUID()
        request.listeners.insert(listener)
        return await withTaskCancellationHandler {
            let result = await request.task.value
            release(listener, of: request, at: path)
            return Task.isCancelled ? nil : result
        } onCancel: {
            Task { @MainActor in self.release(listener, of: request, at: path) }
        }
    }

    private func release(_ listener: UUID, of request: Request, at path: Data) {
        guard request.listeners.remove(listener) != nil, request.listeners.isEmpty else { return }
        if pending[path] === request { pending[path] = nil }
        request.task.cancel()
    }
}
