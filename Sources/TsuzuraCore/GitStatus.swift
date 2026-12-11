import Foundation
import os

package enum GitItemStatus: Equatable, Sendable {
    case modified, added, untracked, conflict, descendantChanged, ignored
}

package struct GitFolderStatus: Sendable {
    package let branch: String
    package let isDetachedHead: Bool
    private struct Item: Sendable {
        var ownStatus: GitItemStatus?
        var hasChangedDescendants = false
    }

    private let items: [Data: Item]
    private let isIgnored: Bool

    package func status(of name: String, isDirectory: Bool, allowsPrecomposedName: Bool = true) -> GitItemStatus? {
        // macOS の Git は core.precomposeUnicode が有効だと、ファイルシステムの名前を合成して返す。
        let item = items[Data(name.utf8)]
            ?? (allowsPrecomposedName ? items[Data(name.precomposedStringWithCanonicalMapping.utf8)] : nil)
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

    package init?(_ output: Data, relativeDirectory: String) {
        let prefixPath = relativeDirectory.isEmpty ? "" : relativeDirectory + "/"
        let prefix = Data(prefixPath.utf8)
        let precomposedPrefix = Data(prefixPath.precomposedStringWithCanonicalMapping.utf8)
        let prefixes = prefix == precomposedPrefix ? [prefix] : [prefix, precomposedPrefix]
        var items: [Data: Item] = [:]
        var isIgnored = false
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
                isIgnored = true
            }
            guard let prefix = prefixes.first(where: { path.starts(with: $0) }) else { return }
            let relative = path.dropFirst(prefix.count)
            guard !relative.isEmpty else { return }
            if let slash = relative.firstIndex(of: 0x2F) {
                if status != .ignored { items[Data(relative[..<slash]), default: Item()].hasChangedDescendants = true }
                return
            }
            // 改名元のフォルダにも変更を伝える。改名元と同名で作り直された行の状態は上書きしない。
            guard !renameSource else { return }
            if (status != .untracked && status != .ignored) || items[relative]?.ownStatus == nil {
                items[relative, default: Item()].ownStatus = status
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
        self.items = items
        self.isIgnored = isIgnored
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

    package init() { self.init(configurationHome: nil) }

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
