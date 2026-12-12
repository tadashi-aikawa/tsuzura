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
        let gitStatus: GitItemStatus?

        init(path: String, isDirectory: Bool, gitStatus: GitItemStatus? = nil) {
            self.path = path
            self.isDirectory = isDirectory
            self.gitStatus = gitStatus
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

        static func gitChanges(in root: URL, files: [(path: String, status: GitItemStatus)], status: Status) -> Self {
            let entries = files.map { Entry(path: $0.path, isDirectory: false, gitStatus: $0.status) }
            return Self(generation: 0, status: status, directory: root, entries: entries)
        }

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
                                             modificationDate: nil, isDirectory: entry.isDirectory, gitStatus: entry.gitStatus)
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

        var remainingGitBytes = GitDescendantListing.outputLimit
        func readGit(in folder: URL, onlyWorktreeRoot: Bool = false, visit: (Data) -> Bool) -> GitDescendantListing.End {
            let request = GitDescendantListing.Request(directory: folder, deadline: min(deadline, clock.now.advanced(by: .seconds(3))),
                                                       onlyWorktreeRoot: onlyWorktreeRoot)
            return git.read(request, { isCancelled() || clock.now >= deadline }, &remainingGitBytes, visit)
        }
        var canDescend: [Data: Bool] = [:]
        let gitEnd = readGit(in: directory) { paths in
            collectGitPaths(paths, in: directory, fileSystem: fileSystem, canDescend: &canDescend,
                            while: shouldContinue, visit: add)
            return shouldContinue()
        }
        if gitEnd == .unavailable || gitEnd == .timedOut || (gitEnd == .finished && publisher.count == 0), shouldContinue() {
            publisher.restart()
            nextUpdate = clock.now
            func readWorktree(_ folder: URL) -> (GitDescendantListing.End, Data) {
                var output = Data()
                let end = readGit(in: folder, onlyWorktreeRoot: true) {
                    output.append($0)
                    return shouldContinue()
                }
                return (end, output)
            }
            enumerateDescendants(in: directory, fileSystem: fileSystem, remaining: { limit - publisher.count },
                                 readWorktree: readWorktree, while: shouldContinue, visit: add)
        }

        guard !isCancelled() else { return }
        let status: Status
        if publisher.count == limit || remainingGitBytes == 0 || gitEnd == .outputLimit { status = .capacityLimit }
        else if clock.now >= deadline { status = .timeLimit }
        else { status = .finished }
        publisher.finish(status: status)
    }

    private struct PendingFolder {
        let prefix: String
        var git: (paths: GitDescendantPaths, folder: GitDescendantPaths.Folder)?
    }

    private func enumerateDescendants(in directory: URL, fileSystem: any FileSystem, remaining: () -> Int,
                                      readWorktree: (URL) -> (GitDescendantListing.End, Data),
                                      while shouldContinue: () -> Bool, visit: (String, Bool) -> Void) {
        // 末尾に "/" を含め、"a!/" と "a/" の子を相対パスの順で列挙する。
        var folders = [PendingFolder(prefix: "")]
        var canReadWorktrees = true
        while !folders.isEmpty, shouldContinue() {
            var next: [PendingFolder] = []
            for pending in folders {
                guard shouldContinue() else { return }
                let prefix = pending.prefix
                let folderPath = String(decoding: prefix.utf8.dropLast(), as: UTF8.self)
                let folder = prefix.isEmpty ? directory : directory.appending(path: folderPath, directoryHint: .notDirectory)
                func addChild(_ name: String, _ kind: DescendantKind,
                              git: (GitDescendantPaths, GitDescendantPaths.Folder)? = nil) {
                    let path = prefix + name
                    visit(path, kind.isDirectory)
                    if kind.canDescend { next.append(PendingFolder(prefix: path + "/", git: git)) }
                }
                func addGitChildren(_ paths: GitDescendantPaths, _ folderPaths: GitDescendantPaths.Folder) -> Bool {
                    var found = false
                    paths.enumerateChildren(of: folderPaths, while: shouldContinue) { name, inferredDirectory, children in
                        let url = folder.appending(component: name, directoryHint: .notDirectory)
                        guard let kind = gitKind(at: url, inferredDirectory: inferredDirectory, fileSystem: fileSystem) else { return }
                        found = true
                        addChild(name, DescendantKind(isDirectory: kind.isDirectory, canDescend: kind.canDescend && children != nil),
                                 git: children.map { (paths, $0) })
                    }
                    return found
                }
                if let git = pending.git {
                    guard gitKind(at: folder, inferredDirectory: true, fileSystem: fileSystem)?.canDescend == true else { continue }
                    _ = addGitChildren(git.paths, git.folder)
                    continue
                }
                if !prefix.isEmpty {
                    // 待機中に別の項目へ置き換わっていたら、その配下には降りない。
                    guard (try? fileSystem.descendantKind(at: folder).canDescend) == true else { continue }
                    if canReadWorktrees, GitWorktree.hasWorktreeMarker(folder) {
                        let (end, output) = readWorktree(folder)
                        if end == .outputLimit || end == .timedOut { canReadWorktrees = false }
                        if end == .finished || end == .outputLimit {
                            let paths = GitDescendantPaths(output, while: shouldContinue)
                            let found = addGitChildren(paths, paths.root)
                            // 上限で途切れた出力からは、確認できたパスだけを使う。
                            if found || end == .outputLimit { continue }
                        }
                    }
                }
                let children = fileSystem.descendantChildren(of: folder, limit: remaining(), while: shouldContinue)
                for child in children {
                    guard shouldContinue() else { return }
                    addChild(child.name, child.kind)
                }
            }
            // 追加するのは候補に入れたフォルダだけ。待機数も候補件数の上限内に収まる。
            guard shouldContinue() else { return }
            folders = next.sorted { $0.prefix.utf8.lexicographicallyPrecedes($1.prefix.utf8) }
        }
    }

    private func collectGitPaths(_ paths: Data, in directory: URL, fileSystem: any FileSystem,
                                 canDescend: inout [Data: Bool], while shouldContinue: () -> Bool,
                                 visit: (String, Bool) -> Void) {
        var start = paths.startIndex
        while shouldContinue(), let end = paths[start...].firstIndex(of: 0) {
            let bytes = paths[start..<end]
            start = paths.index(after: end)
            guard let components = GitDescendantPaths.components(of: bytes) else { continue }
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
                let inferredDirectory = index < components.count - 1 || bytes.last == 0x2F
                guard let kind = gitKind(at: url, inferredDirectory: inferredDirectory, fileSystem: fileSystem) else {
                    canDescend[key] = false
                    break
                }
                canDescend[key] = kind.canDescend
                visit(prefix, kind.isDirectory)
                if !kind.canDescend { break }
            }
        }
    }

    private func gitKind(at url: URL, inferredDirectory: Bool, fileSystem: any FileSystem) -> DescendantKind? {
        do {
            return try fileSystem.descendantKind(at: url)
        } catch {
            // Gitのインデックスから種類を補うのは、権限のために実体を確認できない場合だけ。
            guard isPermissionDenied(error) else { return nil }
            return DescendantKind(isDirectory: inferredDirectory, canDescend: inferredDirectory)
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
