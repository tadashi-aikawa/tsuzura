import Foundation
import os

package struct DescendantSearch: Sendable {
    package enum Status: Equatable, Sendable {
        case enumerating, finished, capacityLimit, timeLimit
    }

    fileprivate struct Entry: Sendable {
        let path: String
        let isDirectory: Bool
        let depth: Int

        init(path: String, isDirectory: Bool) {
            self.path = path
            self.isDirectory = isDirectory
            depth = path.utf8.reduce(1) { $1 == 0x2F ? $0 + 1 : $0 }
        }

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
            return lhs.path.utf8.lexicographicallyPrecedes(rhs.path.utf8)
        }
    }

    package struct Snapshot: Sendable {
        package let id = UUID()
        package let generation: Int
        package let status: Status
        package var count: Int { entries.count }
        fileprivate let directory: URL
        fileprivate let entries: [Entry]
        fileprivate var isRanked = true

        package func candidates(matching query: String) async -> [PathCandidate] {
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            return await withTaskCancellationHandler {
                await FileIO.run {
                    guard !cancelled.withLock({ $0 }) else { return [] }
                    let rankedEntries = isRanked ? entries : entries.sorted(by: Entry.precedes)
                    let activeEntries = rankedEntries.lazy.prefix { _ in !cancelled.withLock { $0 } }
                    return PathListFilter(query).candidates(in: activeEntries, display: \.path) { entry, display, matches in
                        let url = directory.appending(path: entry.path, directoryHint: .notDirectory)
                        return PathCandidate(path: url.path, displayPath: display, matches: matches,
                                             modificationDate: nil, isDirectory: entry.isDirectory)
                    }
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
    }

    package struct Enumeration: Sendable {
        package let updates: AsyncStream<Snapshot>
        package let snapshot: @Sendable () -> Snapshot
    }

    private let git: GitDescendantListing
    private let limit: Int
    private let timeLimit: Duration

    package init() { self.init(git: GitDescendantListing()) }

    init(git: GitDescendantListing, limit: Int = 100_000, timeLimit: Duration = .seconds(15)) {
        self.git = git
        self.limit = limit
        self.timeLimit = timeLimit
    }

    package func start(in directory: URL, fileSystem: any FileSystem) -> Enumeration {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeLimit)
        let (updates, continuation) = AsyncStream<Snapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let publisher = Publisher(directory: directory, continuation: continuation)
        // ファイルシステムの応答を待っていても、取得済みの候補で絞り込みを続けられる。
        let timer = Task {
            do { try await clock.sleep(until: deadline) } catch { return }
            publisher.finish(status: .timeLimit)
        }
        continuation.onTermination = { _ in
            cancelled.withLock { $0 = true }
            timer.cancel()
        }
        Task {
            await FileIO.run {
                collect(in: directory, fileSystem: fileSystem, deadline: deadline, publisher: publisher,
                        isCancelled: { cancelled.withLock { $0 } })
            }
        }
        return Enumeration(updates: updates, snapshot: publisher.capture)
    }

    private func collect(in directory: URL, fileSystem: any FileSystem, deadline: ContinuousClock.Instant,
                         publisher: Publisher, isCancelled: @Sendable () -> Bool) {
        let clock = ContinuousClock()
        var nextUpdate = clock.now
        func shouldContinue() -> Bool {
            !isCancelled() && clock.now < deadline && publisher.count < limit
        }
        func add(_ path: String, _ isDirectory: Bool) {
            guard shouldContinue() else { return }
            publisher.add(Entry(path: path, isDirectory: isDirectory))
            if clock.now >= nextUpdate {
                publisher.progress()
                nextUpdate = clock.now.advanced(by: .milliseconds(100))
            }
        }

        let gitDeadline = min(deadline, clock.now.advanced(by: .seconds(3)))
        var canDescend: [Data: Bool] = [:]
        let gitEnd = git.read(directory, gitDeadline, { isCancelled() || clock.now >= deadline }) { paths in
            collectGitPaths(paths, in: directory, fileSystem: fileSystem, canDescend: &canDescend,
                            while: shouldContinue, visit: add)
            return shouldContinue()
        }
        if gitEnd == .unavailable || (gitEnd == .finished && publisher.count == 0), shouldContinue() {
            publisher.restart()
            nextUpdate = clock.now
            fileSystem.enumerateDescendants(of: directory, while: shouldContinue, visit: add)
        }

        guard !isCancelled() else { return }
        let status: Status
        if publisher.count == limit || gitEnd == .outputLimit { status = .capacityLimit }
        else if clock.now >= deadline { status = .timeLimit }
        else { status = .finished }
        publisher.finish(status: status)
    }

    private func collectGitPaths(_ paths: Data, in directory: URL, fileSystem: any FileSystem,
                                 canDescend: inout [Data: Bool], while shouldContinue: () -> Bool,
                                 visit: (String, Bool) -> Void) {
        var start = paths.startIndex
        while shouldContinue(), let end = paths[start...].firstIndex(of: 0) {
            let bytes = paths[start..<end]
            start = paths.index(after: end)
            guard bytes.first != 0x2F, let path = String(bytes: bytes, encoding: .utf8) else { continue }
            let components = pathComponents(of: path)
            guard !components.contains(where: { $0 == "." || $0 == ".." || $0.lowercased() == ".git" }) else { continue }
            var prefix = ""
            for (index, component) in components.enumerated() {
                guard shouldContinue() else { return }
                prefix = prefix.isEmpty ? component : prefix + "/" + component
                let key = Data(prefix.utf8)
                if let canDescend = canDescend[key] {
                    if !canDescend { break }
                    continue
                }
                let url = directory.appending(path: prefix, directoryHint: .notDirectory)
                let kind: DescendantKind
                do {
                    kind = try fileSystem.descendantKind(at: url)
                } catch {
                    // Gitのインデックスから種類を補うのは、権限のために実体を確認できない場合だけ。
                    guard isPermissionDenied(error) else {
                        canDescend[key] = false
                        break
                    }
                    let inferredDirectory = index < components.count - 1 || bytes.last == 0x2F
                    kind = DescendantKind(isDirectory: inferredDirectory, canDescend: inferredDirectory)
                }
                canDescend[key] = kind.canDescend
                visit(prefix, kind.isDirectory)
                if !kind.canDescend { break }
            }
        }
    }

    private func isPermissionDenied(_ error: any Error) -> Bool {
        let causes = sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
        var posixCode: Int?
        var cocoaDenied = false
        for cause in causes {
            if cause.domain == NSPOSIXErrorDomain { posixCode = cause.code }
            if cause.domain == NSCocoaErrorDomain, cause.code == CocoaError.fileReadNoPermission.rawValue {
                cocoaDenied = true
            }
        }
        if let posixCode { return posixCode == Int(EACCES) || posixCode == Int(EPERM) }
        return cocoaDenied
    }

    private final class Publisher: Sendable {
        private struct State: Sendable {
            var entries: [Entry] = []
            var status = Status.enumerating
            var generation = 0
        }

        let directory: URL
        let continuation: AsyncStream<Snapshot>.Continuation
        private let state = OSAllocatedUnfairLock(initialState: State())
        var count: Int { state.withLock { $0.entries.count } }

        init(directory: URL, continuation: AsyncStream<Snapshot>.Continuation) {
            self.directory = directory
            self.continuation = continuation
        }

        func add(_ entry: Entry) {
            state.withLock {
                if $0.status == .enumerating { $0.entries.append(entry) }
            }
        }

        func capture() -> Snapshot {
            // Enter時点の配列を共有する。並べ替えは照合と同じバックグラウンド処理で行う。
            state.withLock {
                Snapshot(generation: $0.generation, status: $0.status, directory: directory, entries: $0.entries, isRanked: false)
            }
        }

        func restart() {
            state.withLock {
                guard $0.status == .enumerating, !$0.entries.isEmpty else { return }
                $0.entries.removeAll()
                $0.generation += 1
                continuation.yield(Snapshot(generation: $0.generation, status: .enumerating, directory: directory, entries: []))
            }
        }

        func progress() {
            let entries = state.withLock { $0.entries }.sorted(by: Entry.precedes)
            state.withLock {
                guard $0.status == .enumerating else { return }
                continuation.yield(Snapshot(generation: $0.generation, status: .enumerating, directory: directory, entries: entries))
            }
        }

        func finish(status: Status) {
            let pending = state.withLock { state -> (entries: [Entry], generation: Int)? in
                guard state.status == .enumerating else { return nil }
                state.status = status
                return (state.entries, state.generation)
            }
            if let pending {
                let entries = pending.entries.sorted(by: Entry.precedes)
                continuation.yield(Snapshot(generation: pending.generation, status: status, directory: directory, entries: entries))
                continuation.finish()
            }
        }
    }
}
