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
        var ignoresContents = false
    }

    fileprivate var items: [Data: Item] = [:]
    fileprivate var isIgnored = false
    package var isEmpty: Bool { items.isEmpty && !isIgnored }

    fileprivate static func lookup<Value>(_ entries: [Data: Value], name: String, allowsPrecomposedName: Bool) -> Value? {
        // macOS の Git は core.precomposeUnicode が有効だと、ファイルシステムの名前を合成して返す。
        entries[Data(name.utf8)]
            ?? (allowsPrecomposedName ? entries[Data(name.precomposedStringWithCanonicalMapping.utf8)] : nil)
    }

    package func status(of name: String, isDirectory: Bool, allowsPrecomposedName: Bool = true) -> GitItemStatus? {
        let item = Self.lookup(items, name: name, allowsPrecomposedName: allowsPrecomposedName)
        let ownStatus = item?.ownStatus ?? (isIgnored ? .ignored : nil)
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
            items[path, default: Item()].ignoresContents = status == .ignored && isFolder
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

    private enum PreviewIndex: Sendable {
        case records([Descendant])
        case marks([Data: GitDirectoryMarks])
    }

    package let branch: String
    package let isDetachedHead: Bool
    package let marks: GitDirectoryMarks
    private let previewIndex: OSAllocatedUnfairLock<PreviewIndex>

    package func status(of name: String, isDirectory: Bool, allowsPrecomposedName: Bool = true) -> GitItemStatus? {
        marks.status(of: name, isDirectory: isDirectory, allowsPrecomposedName: allowsPrecomposedName)
    }

    package func previewMarks(in name: String, allowsPrecomposedName: Bool) async -> GitDirectoryMarks? {
        let item = GitDirectoryMarks.lookup(marks.items, name: name, allowsPrecomposedName: allowsPrecomposedName)
        // Git が無視されたフォルダを「! X/」にまとめた場合は、その中にも無視が及ぶ。
        if marks.isIgnored || item?.ignoresContents == true { return GitDirectoryMarks(isIgnored: true) }
        guard item?.ownStatus != .ignored, item?.ownStatus != .untracked else { return nil }
        return await FileIO.run {
            previewIndex.withLock { index in
                let children: [Data: GitDirectoryMarks]
                switch index {
                case .marks(let cached): children = cached
                case .records(let records):
                    var built: [Data: GitDirectoryMarks] = [:]
                    for record in records {
                        let child = record.path.dropFirst(record.slash - record.path.startIndex + 1)
                        built[Data(record.path[..<record.slash]), default: GitDirectoryMarks()]
                            .add(record.status, at: child, slash: child.firstIndex(of: 0x2F),
                                 isFolder: record.isFolder, renameSource: record.renameSource)
                    }
                    index = .marks(built)
                    children = built
                }
                return GitDirectoryMarks.lookup(children, name: name, allowsPrecomposedName: allowsPrecomposedName)
                    ?? GitDirectoryMarks()
            }
        }
    }

    package init?(_ output: Data, relativeDirectory: String) {
        let prefixPath = relativeDirectory.isEmpty ? "" : relativeDirectory + "/"
        let prefix = Data(prefixPath.utf8)
        let precomposedPrefix = Data(prefixPath.precomposedStringWithCanonicalMapping.utf8)
        let prefixes = prefix == precomposedPrefix ? [prefix] : [prefix, precomposedPrefix]
        var marks = GitDirectoryMarks()
        var descendants: [Descendant] = []
        var head: String?
        var oid: String?

        func add(_ status: GitItemStatus, path: Data, renameSource: Bool = false) {
            guard !path.isEmpty else { return }
            let isFolder = path.last == 0x2F
            let path = isFolder ? path.dropLast() : path
            if status == .ignored, isFolder, prefixes.contains(where: {
                $0.starts(with: path) && $0.dropFirst(path.count).first == 0x2F
            }) {
                // Git が無視された祖先を返した場合は、表示中のフォルダにも無視ルールが及ぶ。
                marks.isIgnored = true
            }
            guard let prefix = prefixes.first(where: { path.starts(with: $0) }) else { return }
            let relative = path.dropFirst(prefix.count)
            guard !relative.isEmpty else { return }
            let slash = relative.firstIndex(of: 0x2F)
            marks.add(status, at: relative, slash: slash, isFolder: isFolder, renameSource: renameSource)
            if let slash {
                descendants.append(Descendant(path: relative, slash: slash, status: status,
                                              isFolder: isFolder, renameSource: renameSource))
            }
        }

        var start = output.startIndex
        while start < output.endIndex, let end = output[start...].firstIndex(of: 0) {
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
                    guard let originalEnd = output[start...].firstIndex(of: 0) else { return nil }
                    original = output[start..<originalEnd]
                    start = originalEnd + 1
                }
                guard fields.count == fieldCount + 1, fields[1].count == 2 else { continue }
                let status: GitItemStatus
                switch recordType {
                case 0x75: status = .conflict
                case 0x31 where fields[1].first == 0x41: status = .added
                default: status = .modified
                }
                add(status, path: fields[fieldCount])
                if let original, fields[8].first == 0x52 { add(.modified, path: original, renameSource: true) }
            case 0x3F, 0x21: // ?, !
                guard record.dropFirst().first == 0x20 else { continue }
                add(record.first == 0x3F ? .untracked : .ignored, path: record.dropFirst(2))
            default:
                continue
            }
        }
        guard start == output.endIndex, let head, !head.isEmpty else { return nil }
        isDetachedHead = head == "(detached)"
        if isDetachedHead {
            guard let oid, !oid.isEmpty, oid != "(initial)" else { return nil }
            branch = String(oid.prefix(12))
        } else {
            branch = head
        }
        self.marks = marks
        previewIndex = OSAllocatedUnfairLock(initialState: .records(descendants))
    }
}

package struct GitStatusReader: Sendable {
    private static let queue = DispatchQueue(label: "com.tadashi-aikawa.tsuzura.git-status",
                                             qos: .utility, attributes: .concurrent)
    private static let outputLimit = 8 * 1024 * 1024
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

    init(configurationHome: URL?, timeLimit: Duration = .seconds(3)) {
        self.configurationHome = configurationHome
        self.timeLimit = timeLimit
    }

    package func load(in directory: URL) async -> GitFolderStatus? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.queue.async {
                    continuation.resume(returning: read(in: directory, isCancelled: { cancelled.withLock { $0 } }))
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    func read(in directory: URL, isCancelled: () -> Bool = { false }) -> GitFolderStatus? {
        let deadline = ContinuousClock.now + timeLimit
        guard let worktree = GitWorktree(containing: directory, isCancelled: isCancelled),
              let executable = GitWorktree.executable() else { return nil }
        let relative = worktree.directory.pathComponents.dropFirst(worktree.root.pathComponents.count)
        guard !relative.contains(where: { $0.lowercased() == ".git" }) else { return nil }
        let relativeDirectory = relative.joined(separator: "/")
        // 「.」では未追跡のフォルダを開いたときにそのフォルダ自体へ結果がまとめられる。
        // 1文字以上の名前を指定し、現在のフォルダと直下の項目を区別する。
        let arguments = [
            "status", "--porcelain=v2", "-z", "--branch", "--no-ahead-behind", "--find-renames",
            "--untracked-files=normal", "--ignored=matching", "--ignore-submodules=dirty", "--",
            Self.pathspec(for: relativeDirectory),
        ]
        var remainingBytes = Self.outputLimit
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
            guard !isCancelled() else { return nil }
            if end == .finished { return GitFolderStatus(output, relativeDirectory: relativeDirectory) }
            guard end == .failed, attempt < Self.maximumFilterRetries,
                  let name = Self.failedCleanFilter(in: errorTail) else { return nil }
            let setting = "filter.\(name).required=false"
            guard !overrides.contains(where: { $0.utf8.elementsEqual(setting.utf8) }) else { return nil }
            overrides += ["-c", setting]
        }
        return nil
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
