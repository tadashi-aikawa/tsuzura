import Foundation
import os
import TsuzuraCore
import UniformTypeIdentifiers

protocol RecentFileSearching: Sendable {
    func search(in home: URL, since cutoff: Date) async -> [RecentFile]
}

func spotlightRecentFileKind(for identifiers: [String]) -> RecentFile.Kind? {
    guard let identifier = identifiers.first else { return nil }
    if identifiers.contains(UTType.package.identifier) { return .package }
    if identifiers.contains(UTType.folder.identifier) || identifiers.contains(UTType.directory.identifier) { return .folder }
    if identifiers.count == 1 {
        guard let type = UTType(identifier) else { return nil }
        if type.conforms(to: .package) { return .package }
        if type.conforms(to: .directory) { return .folder }
    }
    return .file
}

struct SpotlightRecentFiles: RecentFileSearching {
    @MainActor
    func search(in home: URL, since cutoff: Date) async -> [RecentFile] {
        guard !Task.isCancelled else { return [] }
        let request = SpotlightRecentQuery(home: home, cutoff: cutoff)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { request.start($0) }
        } onCancel: {
            request.cancel()
        }
    }
}

@MainActor
private final class SpotlightRecentQuery {
    private enum ReadState { case waiting, reading, cancelled }
    // 起動・停止はメインスレッドで行い、初回収集の完了か打ち切りのどちらかで結果を一度だけ読む。
    private struct ResultSource: @unchecked Sendable {
        let query: NSMetadataQuery
    }

    private let home: URL
    private let cutoff: Date
    private let readState = OSAllocatedUnfairLock(initialState: ReadState.waiting)
    private let queue: OperationQueue
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var continuation: CheckedContinuation<[RecentFile], Never>?

    init(home: URL, cutoff: Date) {
        self.home = home
        self.cutoff = cutoff
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
    }

    func start(_ continuation: CheckedContinuation<[RecentFile], Never>) {
        self.continuation = continuation
        guard readState.withLock({ $0 == .waiting }) else {
            finish([])
            return
        }

        let query = NSMetadataQuery()
        self.query = query
        query.operationQueue = queue
        query.searchScopes = [home]
        query.predicate = NSPredicate(
            format: "%K >= %@ AND (%K != %@ OR %K == %@)",
            NSMetadataItemFSContentChangeDateKey, cutoff as NSDate,
            NSMetadataItemContentTypeTreeKey, UTType.folder.identifier,
            NSMetadataItemContentTypeTreeKey, UTType.package.identifier
        )
        query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        let source = ResultSource(query: query)
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering,
                                                           object: query, queue: nil) { [weak self] _ in
            self?.queue.addOperation { [weak self] in
                guard let self, beginReading() else { return }
                collectResults(from: source)
            }
        }
        guard query.start() else {
            finish([])
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.stopAndCollectResults() }
    }

    nonisolated func cancel() {
        readState.withLock { $0 = .cancelled }
        queue.addOperation { [weak self] in
            Task { @MainActor [weak self] in self?.finish([]) }
        }
    }

    private nonisolated func beginReading() -> Bool {
        readState.withLock {
            guard $0 == .waiting else { return false }
            $0 = .reading
            return true
        }
    }

    private func stopAndCollectResults() {
        guard let query, beginReading() else { return }
        query.stop()
        let source = ResultSource(query: query)
        queue.addOperation { [weak self] in self?.collectResults(from: source) }
    }

    private nonisolated func collectResults(from source: ResultSource) {
        guard readState.withLock({ $0 == .reading }) else { return }
        let query = source.query
        if !query.isStopped { query.disableUpdates() }
        let count = query.resultCount
        let entries = sequence(state: 0) { (index: inout Int) -> RecentFile? in
            while index < count, self.readState.withLock({ $0 == .reading }) {
                defer { index += 1 }
                guard let item = query.result(at: index) as? NSMetadataItem,
                      let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                      let date = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date,
                      let kind = self.kind(of: item) else { continue }
                return RecentFile(path: path, modificationDate: date, kind: kind)
            }
            return nil
        }
        let files = RecentFile.firstEligible(entries, in: home.path, since: cutoff)
        Task { @MainActor [weak self] in
            guard let self else { return }
            finish(readState.withLock { $0 == .cancelled } ? [] : files)
        }
    }

    private nonisolated func kind(of item: NSMetadataItem) -> RecentFile.Kind? {
        if let types = item.value(forAttribute: NSMetadataItemContentTypeTreeKey) as? [String],
           let kind = spotlightRecentFileKind(for: types) {
            return kind
        }
        guard let identifier = item.value(forAttribute: NSMetadataItemContentTypeKey) as? String else { return nil }
        return spotlightRecentFileKind(for: [identifier])
    }

    private func finish(_ files: [RecentFile]) {
        readState.withLock { $0 = .cancelled }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let query, !query.isStopped { query.stop() }
        query = nil
        let completion = continuation
        continuation = nil
        completion?.resume(returning: files)
    }
}
