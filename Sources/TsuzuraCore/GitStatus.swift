import Darwin
import Foundation
import os

package enum GitItemStatus: Equatable, Sendable {
    case modified, added, untracked, conflict, descendantChanged, ignored
}

package struct GitDirectoryMarks: Sendable {
    fileprivate struct Item: Sendable {
        var ownStatus: GitItemStatus?
        var hasChangedDescendants = false
        var contentsStatus: GitItemStatus?
    }

    fileprivate var items: [Data: Item] = [:]
    fileprivate var inheritedStatus: GitItemStatus?
    package var isEmpty: Bool { items.isEmpty && inheritedStatus == nil }

    fileprivate static func lookup<Value>(_ entries: [Data: Value], name: String, allowsPrecomposedName: Bool) -> Value? {
        // macOS の Git は core.precomposeUnicode が有効だと、ファイルシステムの名前を合成して返す。
        entries[Data(name.utf8)]
            ?? (allowsPrecomposedName ? entries[Data(name.precomposedStringWithCanonicalMapping.utf8)] : nil)
    }

    package func status(of name: String, isDirectory: Bool, allowsPrecomposedName: Bool = true) -> GitItemStatus? {
        let item = Self.lookup(items, name: name, allowsPrecomposedName: allowsPrecomposedName)
        let ownStatus = item?.ownStatus ?? inheritedStatus
        if isDirectory {
            switch ownStatus {
            case .modified, .added, .conflict:
                return .descendantChanged
            case .ignored:
                return .ignored
            default:
                if item?.hasChangedDescendants == true { return .descendantChanged }
            }
        }
        return ownStatus
    }

    fileprivate mutating func add(_ status: GitItemStatus, at path: Data, slash: Data.Index?,
                                  isFolder: Bool, renameSource: Bool) {
        if let slash {
            if status != .ignored { items[Data(path[..<slash]), default: Item()].hasChangedDescendants = true }
        } else if !renameSource, (status != .untracked && status != .ignored) || items[path]?.ownStatus == nil {
            // 追跡中の状態を、同じ名前の未追跡・無視のレコードで上書きしない。
            items[path, default: Item()].ownStatus = status
            items[path, default: Item()].contentsStatus = isFolder ? status : nil
        }
    }
}

package struct GitFolderStatus: Sendable {
    private struct Descendant: Sendable {
        let path: Data
        let slash: Data.Index
        let status: GitItemStatus
        let isFolder: Bool
        let renameSource: Bool
    }

    // プレビューと検索候補で共有し、必要になった階層だけ直下の印に展開する。
    private struct DirectoryIndex: Sendable {
        var marks = GitDirectoryMarks()
        var records: ArraySlice<Descendant> = []
        var children: [Data: DirectoryIndex] = [:]

        mutating func marks(in components: ArraySlice<String>, allowsPrecomposedName: Bool,
                            isCancelled: () -> Bool = { false }) -> GitDirectoryMarks {
            guard let name = components.first else { return marks }
            let item = GitDirectoryMarks.lookup(marks.items, name: name, allowsPrecomposedName: allowsPrecomposedName)
            if marks.inheritedStatus == .ignored || item?.contentsStatus == .ignored {
                return GitDirectoryMarks(inheritedStatus: .ignored)
            }
            // 途中で止めても、次の候補やプレビューが未処理のレコードから再開できるようにする。
            while !records.isEmpty {
                if records.count.isMultiple(of: 256), isCancelled() { return GitDirectoryMarks() }
                let record = records.removeFirst()
                let key = Data(record.path[..<record.slash])
                children[key, default: DirectoryIndex()].add(record.status, at: record.path[(record.slash + 1)...],
                                                              isFolder: record.isFolder, renameSource: record.renameSource)
            }
            records = []
            var key = Data(name.utf8)
            if children[key] == nil, allowsPrecomposedName {
                key = Data(name.precomposedStringWithCanonicalMapping.utf8)
            }
            var result = children[key]?.marks(in: components.dropFirst(), allowsPrecomposedName: true,
                                              isCancelled: isCancelled)
                ?? GitDirectoryMarks()
            // 「? new/」の配下にも「! new/cache/」などが届く。無視の記録を優先する。
            if item?.contentsStatus == .untracked, result.inheritedStatus == nil {
                result.inheritedStatus = .untracked
            }
            return result
        }

        mutating func add(_ status: GitItemStatus, at path: Data, isFolder: Bool, renameSource: Bool) {
            let slash = path.firstIndex(of: 0x2F)
            marks.add(status, at: path, slash: slash, isFolder: isFolder, renameSource: renameSource)
            if let slash {
                records.append(Descendant(path: path, slash: slash, status: status,
                                          isFolder: isFolder, renameSource: renameSource))
            }
        }
    }

    package let branch: String
    package let isDetachedHead: Bool
    package let marks: GitDirectoryMarks
    private let index: OSAllocatedUnfairLock<DirectoryIndex>

    package func status(of name: String, isDirectory: Bool, allowsPrecomposedName: Bool = true) -> GitItemStatus? {
        marks.status(of: name, isDirectory: isDirectory, allowsPrecomposedName: allowsPrecomposedName)
    }

    package func previewMarks(in name: String, allowsPrecomposedName: Bool) async -> GitDirectoryMarks? {
        let item = GitDirectoryMarks.lookup(marks.items, name: name, allowsPrecomposedName: allowsPrecomposedName)
        if marks.inheritedStatus == .ignored || item?.contentsStatus == .ignored {
            return GitDirectoryMarks(inheritedStatus: .ignored)
        }
        guard item?.ownStatus != .ignored, item?.ownStatus != .untracked else { return nil }
        return await FileIO.run {
            index.withLock { $0.marks(in: [name], allowsPrecomposedName: allowsPrecomposedName) }
        }
    }

    package func candidateStatuses(_ candidates: [PathCandidate], in directory: URL,
                                   ambiguousPaths: Set<String>) async -> [Data: GitItemStatus] {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await FileIO.run {
                candidateStatuses(candidates, in: directory, ambiguousPaths: ambiguousPaths,
                                  isCancelled: { cancelled.withLock { $0 } })
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    func candidateStatuses(_ candidates: [PathCandidate], in directory: URL, ambiguousPaths: Set<String>,
                           isCancelled: @Sendable () -> Bool) -> [Data: GitItemStatus] {
        let prefix = directory.path == "/" ? "/" : directory.path + "/"
        var checked = [Data: Bool]()
        var statuses = [Data: GitItemStatus]()
        var seen = Set<Data>()
        candidateLoop: for candidate in candidates {
            guard !isCancelled() else { return [:] }
            let path = Data(candidate.path.utf8)
            // F では同じファイルに複数の一致行がある。
            guard seen.insert(path).inserted, path.starts(with: prefix.utf8) else { continue }
            let relative = String(decoding: path.dropFirst(prefix.utf8.count), as: UTF8.self)
            let parts = pathComponents(of: relative)
            guard let name = parts.last else { continue }
            let parents = parts.dropLast()
            let parentMarks = parents.isEmpty ? marks : index.withLock {
                $0.marks(in: parents, allowsPrecomposedName: !ambiguousPaths.contains(prefix + parts[0]),
                         isCancelled: isCancelled)
            }
            let allowsPrecomposedName = !ambiguousPaths.contains(candidate.path)
            guard let status = parentMarks.status(of: name, isDirectory: candidate.isDirectory == true,
                                                  allowsPrecomposedName: allowsPrecomposedName) else {
                continue
            }
            // フォルダ全体の印を別の作業ツリーの中へは引き継がない。
            var folder = directory
            for parent in parents {
                guard !isCancelled() else { return [:] }
                folder.append(component: parent, directoryHint: .isDirectory)
                let key = Data(folder.path.utf8)
                let outside = checked[key] ?? (parent.lowercased() == ".git" || GitWorktree.hasWorktreeMarker(folder))
                checked[key] = outside
                if outside { continue candidateLoop }
            }
            // f ではフォルダへのリンクもフォルダ候補になる。Git の印はリンク自体に付く。
            if status == .descendantChanged,
               let own = parentMarks.status(of: name, isDirectory: false, allowsPrecomposedName: allowsPrecomposedName) {
                var info = stat()
                if lstat(candidate.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                    statuses[path] = own
                    continue
                }
            }
            statuses[path] = status
        }
        return statuses
    }

    package init?(_ output: Data, relativeDirectory: String) {
        let prefixPath = relativeDirectory.isEmpty ? "" : relativeDirectory + "/"
        let prefix = Data(prefixPath.utf8)
        let precomposedPrefix = Data(prefixPath.precomposedStringWithCanonicalMapping.utf8)
        let prefixes = prefix == precomposedPrefix ? [prefix] : [prefix, precomposedPrefix]
        var root = DirectoryIndex()

        let header = GitStatusRecords(output) { status, path, renameSource in
            guard !path.isEmpty else { return }
            let isFolder = path.last == 0x2F
            let path = isFolder ? path.dropLast() : path
            if status == .ignored, isFolder, prefixes.contains(where: {
                $0.starts(with: path) && $0.dropFirst(path.count).first == 0x2F
            }) {
                // Git が無視された祖先を返した場合は、表示中のフォルダにも無視ルールが及ぶ。
                root.marks.inheritedStatus = .ignored
            }
            guard let prefix = prefixes.first(where: { path.starts(with: $0) }) else { return }
            let relative = path.dropFirst(prefix.count)
            guard !relative.isEmpty else { return }
            root.add(status, at: relative, isFolder: isFolder, renameSource: renameSource)
        }
        guard let head = header?.head, !head.isEmpty else { return nil }
        isDetachedHead = head == "(detached)"
        if isDetachedHead {
            guard let oid = header?.oid, !oid.isEmpty, oid != "(initial)" else { return nil }
            branch = String(oid.prefix(12))
        } else {
            branch = head
        }
        self.marks = root.marks
        index = OSAllocatedUnfairLock(initialState: root)
    }
}

private struct GitStatusRecords {
    var head: String?
    var oid: String?

    init?(_ output: Data, filesOnly: Bool = false, truncated: Bool = false, isCancelled: () -> Bool = { false },
          add: (GitItemStatus, Data, _ renameSource: Bool) -> Void) {
        var start = output.startIndex
        while start < output.endIndex, let end = output[start...].firstIndex(of: 0) {
            guard !isCancelled() else { return nil }
            let record = output[start..<end]
            start = end + 1
            switch record.first {
            case 0x23: // #
                if record.starts(with: "# branch.head ".utf8) {
                    head = String(bytes: record.dropFirst("# branch.head ".utf8.count), encoding: .utf8)
                } else if record.starts(with: "# branch.oid ".utf8) {
                    oid = String(bytes: record.dropFirst("# branch.oid ".utf8.count), encoding: .utf8)
                }
            case 0x31, 0x32, 0x75: // 1, 2, u
                guard let recordType = record.first else { continue }
                let fieldCount = recordType == 0x31 ? 8 : (recordType == 0x32 ? 9 : 10)
                let fields = record.split(separator: 0x20, maxSplits: fieldCount, omittingEmptySubsequences: false)
                // 改名とコピーには NUL で区切られたもう1つのパスが続く。
                var original: Data?
                if recordType == 0x32 {
                    guard let originalEnd = output[start...].firstIndex(of: 0) else {
                        // GitWorktree は最後の NUL まで返す。旧パスの途中で打ち切られた改名は丸ごと除く。
                        if truncated { return }
                        return nil
                    }
                    original = output[start..<originalEnd]
                    start = originalEnd + 1
                }
                guard fields.count == fieldCount + 1, fields[1].count == 2 else { continue }
                // 競合の UD・DU にも移動できるファイルがある。XY の D ではなく作業ツリーのモード mW で判定する。
                if filesOnly {
                    let mode = fields[recordType == 0x75 ? 6 : 5]
                    guard mode.starts(with: "100".utf8) || mode.elementsEqual("120000".utf8) else { continue }
                }
                let status: GitItemStatus
                switch recordType {
                case 0x75: status = .conflict
                case 0x31 where fields[1].first == 0x41: status = .added
                default: status = .modified
                }
                add(status, fields[fieldCount], false)
                if !filesOnly, let original, fields[8].first == 0x52 { add(.modified, original, true) }
            case 0x3F, 0x21: // ?, !
                guard record.dropFirst().first == 0x20 else { continue }
                if filesOnly, record.first == 0x21 || record.last == 0x2F { continue }
                add(record.first == 0x3F ? .untracked : .ignored, record.dropFirst(2), false)
            default:
                continue
            }
        }
        guard truncated || start == output.endIndex else { return nil }
    }
}

package struct GitStatusReader: Sendable {
    private static let queue = DispatchQueue(label: "com.tadashi-aikawa.tsuzura.git-status",
                                             qos: .utility, attributes: .concurrent)
    private let outputLimit: Int
    private static let errorTailLimit = 8 * 1024
    private static let maximumFilterRetries = 4
    private let configurationHome: URL?
    private let timeLimit: Duration

    package init(timeLimit: Duration = .seconds(3)) { self.init(configurationHome: nil, timeLimit: timeLimit) }

    package static func previewChild(_ entry: FileEntry, of directory: URL) async -> String? {
        await FileIO.run {
            var child = stat()
            guard lstat(entry.path, &child) == 0 else { return nil }
            // 候補がリンクかどうかは、取得済みの属性に頼らず確かめる。
            let isLink = child.st_mode & S_IFMT == S_IFLNK
            let target = isLink ? entry.url.resolvingSymlinksInPath() : entry.url
            let parentDirectory = isLink ? directory.resolvingSymlinksInPath() : directory
            var parent = stat()
            // ペインの結果が直接参照できる子フォルダかを、作業ツリーの境界と合わせて確認する。
            guard target.lastPathComponent.lowercased() != ".git",
                  target.deletingLastPathComponent().path.utf8.elementsEqual(parentDirectory.path.utf8),
                  stat(parentDirectory.path, &parent) == 0, !isLink || stat(target.path, &child) == 0,
                  child.st_mode & S_IFMT == S_IFDIR, child.st_dev == parent.st_dev,
                  !GitWorktree.hasWorktreeMarker(target) else { return nil }
            return target.lastPathComponent
        }
    }

    init(configurationHome: URL?, timeLimit: Duration = .seconds(3), outputLimit: Int = 8 * 1024 * 1024) {
        self.configurationHome = configurationHome
        self.timeLimit = timeLimit
        self.outputLimit = outputLimit
    }

    package func load(in directory: URL) async -> GitFolderStatus? {
        await onQueue { isCancelled in
            guard case .success(let response) = read(in: directory, wholeWorktree: false, isCancelled: isCancelled),
                  response.end == .finished else {
                return nil
            }
            return GitFolderStatus(response.output, relativeDirectory: response.relative)
        }
    }

    package enum Failure: Error { case noWorktree, unavailable, timedOut, outputLimit }

    package func changes(in directory: URL) async -> Result<DescendantSearch.Snapshot, Failure> {
        await onQueue { isCancelled in
            read(in: directory, wholeWorktree: true, isCancelled: isCancelled).flatMap { response in
                Self.parseChanges(response.output, in: response.root, end: response.end, isCancelled: isCancelled)
            }
        }
    }

    static func parseChanges(_ output: Data, in root: URL, end: GitWorktree.End, isCancelled: () -> Bool = { false })
        -> Result<DescendantSearch.Snapshot, Failure> {
        let status: DescendantSearch.Status
        switch end {
        case .finished: status = .finished
        case .outputLimit: status = .capacityLimit
        case .timedOut: status = .timeLimit
        default: return .failure(.unavailable)
        }
        var files: [(path: String, status: GitItemStatus)] = []
        let records = GitStatusRecords(output, filesOnly: true, truncated: end != .finished,
                                       isCancelled: isCancelled) { status, path, _ in
            guard !path.isEmpty, let name = String(bytes: path, encoding: .utf8) else { return }
            files.append((name, status))
        }
        guard records != nil else { return .failure(.unavailable) }
        if files.isEmpty, end != .finished { return .failure(end == .timedOut ? .timedOut : .outputLimit) }
        files.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        guard !isCancelled() else { return .failure(.unavailable) }
        return .success(.gitChanges(in: root, files: files, status: status))
    }

    private func onQueue<Value: Sendable>(_ work: @escaping @Sendable (_ isCancelled: () -> Bool) -> Value) async -> Value {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.queue.async {
                    continuation.resume(returning: work { cancelled.withLock { $0 } })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private func read(in directory: URL, wholeWorktree: Bool, isCancelled: () -> Bool)
        -> Result<(output: Data, root: URL, relative: String, end: GitWorktree.End), Failure> {
        let deadline = ContinuousClock.now + timeLimit
        guard let worktree = GitWorktree(containing: directory, isCancelled: isCancelled) else { return .failure(.noWorktree) }
        let relative = worktree.directory.pathComponents.dropFirst(worktree.root.pathComponents.count)
        guard !relative.contains(where: { $0.lowercased() == ".git" }) else { return .failure(.noWorktree) }
        guard let executable = GitWorktree.executable() else { return .failure(.unavailable) }
        let relativeDirectory = relative.joined(separator: "/")
        var arguments = ["status", "--porcelain=v2", "-z", "--find-renames"]
        if wholeWorktree {
            arguments += ["--untracked-files=all", "--ignore-submodules=all"]
        } else {
            // 「.」では未追跡のフォルダを開いたときにそのフォルダ自体へ結果がまとめられる。
            // 1文字以上の名前を指定し、現在のフォルダと直下の項目を区別する。
            arguments += ["--branch", "--no-ahead-behind", "--untracked-files=normal", "--ignored=matching",
                          "--ignore-submodules=dirty", "--", Self.pathspec(for: relativeDirectory)]
        }
        var remainingBytes = outputLimit
        var overrides: [String] = []
        for attempt in 0...Self.maximumFilterRetries {
            var output = Data()
            var errorTail: [UInt8] = []
            // GIT_WORK_TREE を渡すと bare リポジトリでも status が成功する。ルートから pathspec で絞る。
            let end = worktree.read(overrides + arguments, executable: executable,
                                    configurationHome: configurationHome, mode: .status,
                                    deadline: deadline, isCancelled: isCancelled, remainingBytes: &remainingBytes,
                                    receiveError: { bytes in
                let tail = bytes.suffix(Self.errorTailLimit)
                let discard = errorTail.count + tail.count - Self.errorTailLimit
                if discard > 0 { errorTail.removeFirst(discard) }
                errorTail.append(contentsOf: tail)
            }, visit: { bytes in
                output.append(bytes)
                return true
            })
            guard !isCancelled() else { return .failure(.unavailable) }
            if end == .finished || end == .timedOut || end == .outputLimit {
                let root = wholeWorktree ? worktree.rootForNavigation(from: directory, isCancelled: isCancelled) : worktree.root
                return .success((output, root, relativeDirectory, end))
            }
            guard end == .failed, attempt < Self.maximumFilterRetries,
                  let name = Self.failedCleanFilter(in: errorTail) else { return .failure(.unavailable) }
            let setting = "filter.\(name).required=false"
            guard !overrides.contains(where: { $0.utf8.elementsEqual(setting.utf8) }) else { return .failure(.unavailable) }
            overrides += ["-c", setting]
        }
        return .failure(.unavailable)
    }

    private static func failedCleanFilter(in diagnostics: [UInt8]) -> Substring? {
        let prefix = ": clean filter '"
        let suffix = "' failed"
        guard let line = diagnostics.split(separator: 0x0A).last(where: { $0.starts(with: "fatal: ".utf8) }),
              let message = String(bytes: line, encoding: .utf8), message.hasSuffix(suffix),
              let marker = message.range(of: prefix, options: .backwards) else { return nil }
        let name = message[marker.upperBound...].dropLast(suffix.count)
        // stderr 由来の名前は filter 設定のサブセクションにだけ使い、値の区切りは受け付けない。
        guard !name.isEmpty, name.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x3D && $0 != 0x7F }) else { return nil }
        return name
    }

    private static func pathspec(for relativeDirectory: String) -> String {
        guard !relativeDirectory.isEmpty else { return "./?*" }
        var escaped = [UInt8]()
        for byte in relativeDirectory.utf8 {
            if byte == 0x2A || byte == 0x3F || byte == 0x5B || byte == 0x5C { escaped.append(0x5C) }
            escaped.append(byte)
        }
        return ":(top)" + String(decoding: escaped, as: UTF8.self) + "/?*"
    }
}
