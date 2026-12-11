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
    private var pending: [Data: Request] = [:]

    init(read: @escaping (URL) async -> GitFolderStatus? = { await GitStatusReader().load(in: $0) }) {
        self.read = read
    }

    func load(in directory: URL, after listingStarted: ContinuousClock.Instant) async -> GitFolderStatus? {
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
            return result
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
