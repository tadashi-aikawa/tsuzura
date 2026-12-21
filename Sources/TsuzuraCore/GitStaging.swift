import Darwin
import Foundation

/// 同じパスでも、HEAD→ステージとステージ→作業ツリーは独立した変更。
/// 互いに打ち消す場合もツリーに残す。gs の HEAD→作業ツリーの一覧は変えない。
package struct GitStaging: Sendable {
    package enum Action: Equatable, Sendable {
        case toggle, toggleAll, discard, discardAll, commit
    }

    package let reader: GitViewReader
    let location: GitSync.Location?
    let branchHeaders: [Data]
    let cached: Data
    let staged: [Data: GitDiffFile]
    let unstaged: [Data: GitDiffFile]
    let untracked: Set<Data>
    let intentToAdd: Set<Data>
    let submodules: Set<Data>
    let submoduleDiffs: [Data: Data]
    let stamps: [Data: Stamp]
    let blocked: Bool
    package let branch: String
    package var count: Int { staged.count }
    package var root: URL { reader.worktree.root }
    package var repository: String? {
        location?.ids.first.map { "\($0.device):\($0.inode)" }
    }

    struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mode: mode_t
        let seconds: Int
        let nanos: Int

        init?(root: URL, path: String, submodule: Bool) {
            // 親のリンクを一切たどらず、末尾のリンクだけはリンク自身を照合する。
            let directory: FileHandle
            let name: String
            if let slash = path.utf8.lastIndex(of: 47) {
                let parent = String(decoding: path.utf8[..<slash], as: UTF8.self)
                guard let handle = try? GitViewReader.openWorkFile(root: root, path: parent, directoryOnly: true) else { return nil }
                directory = handle
                name = String(decoding: path.utf8[path.utf8.index(after: slash)...], as: UTF8.self)
            } else {
                let fd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { return nil }
                directory = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                name = path
            }
            defer { try? directory.close() }
            var info = stat()
            guard fstatat(directory.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            let type = info.st_mode & S_IFMT
            guard submodule ? type == S_IFDIR : (type == S_IFREG || type == S_IFLNK) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            mode = info.st_mode
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    package func files(preferStaged file: GitDiffFile? = nil) -> [GitDiffFile] {
        var merged = staged.merging(unstaged) { old, new in old.rawPath == file?.rawPath ? old : new }
        for key in merged.keys {
            merged[key]?.stage = staged[key] == nil ? .unstaged : unstaged[key] == nil ? .staged : .partial
        }
        return GitDiffFile.treeOrder(Array(merged.values))
    }

    package func base(for file: GitDiffFile) -> GitDiffBase {
        let head = branchHeaders.first.map { String(decoding: $0.dropFirst("# branch.oid ".utf8.count), as: UTF8.self) }
        return file.showsStaged
            ? GitDiffBase(old: head == "(initial)" ? nil : head, new: GitDiffBase.index)
            : GitDiffBase(old: GitDiffBase.index, new: nil)
    }

    package func plan(_ action: Action, file: GitDiffFile?) throws -> Plan {
        guard location != nil, !blocked else {
            throw GitViewError.failed("作業ツリーの所属または変更を確認できないため操作できません")
        }
        let selected = file.map { [$0.rawPath] } ?? []
        switch action {
        case .commit:
            guard !staged.isEmpty else { throw GitViewError.failed("ステージ済みの変更がありません") }
            return Plan(snapshot: self, operation: .commit, paths: [])
        case .toggle, .toggleAll:
            let remove = action == .toggle ? file?.showsStaged == true : unstaged.isEmpty
            let candidates = remove ? staged : unstaged
            if candidates.isEmpty { throw GitViewError.failed("変更がありません") }
            let paths = action == .toggle ? selected : Array(candidates.keys)
            guard !paths.isEmpty, paths.allSatisfy({ candidates[$0] != nil }) else {
                throw GitViewError.failed("ファイルを選んでください")
            }
            return Plan(snapshot: self, operation: remove ? .unstage : .stage, paths: paths)
        case .discard, .discardAll:
            let targets = action == .discard ? selected.filter { unstaged[$0] != nil } : Array(unstaged.keys)
            let paths = targets.filter { !submodules.contains($0) }
            if paths.isEmpty && !targets.isEmpty {
                throw GitViewError.failed("サブモジュールの変更は戻せません")
            }
            guard !paths.isEmpty else { throw GitViewError.failed("未ステージの変更がありません") }
            return Plan(snapshot: self, operation: .discard, paths: paths, skipped: targets.count - paths.count)
        }
    }

    package struct Plan: Sendable {
        package enum Operation: String, Sendable {
            case stage = "ステージ", unstage = "アンステージ", discard = "変更の取り消し", commit = "コミット"
        }
        package let snapshot: GitStaging
        package let operation: Operation
        let paths: [Data]
        package private(set) var skipped = 0
        package var count: Int { paths.count }
        package var trashCount: Int { paths.filter(snapshot.untracked.contains).count }
        package var singlePath: String? { count == 1 ? String(data: paths[0], encoding: .utf8) : nil }

        package func execute(message: String = "") async throws {
            try await execute(message: message) { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        }

        func execute(message: String = "", trash: @escaping @Sendable (URL) throws -> Void) async throws {
            let reader = snapshot.reader
            let current = try await reader.staging()
            guard let location = snapshot.location, current.location == location, !current.blocked,
                  current.branchHeaders == snapshot.branchHeaders, current.cached == snapshot.cached else {
                throw GitViewError.failed("ブランチまたはステージが変わりました。変更を確認してください")
            }
            if operation == .stage || operation == .discard {
                guard paths.allSatisfy({ key in
                    current.unstaged[key] == snapshot.unstaged[key] &&
                    current.untracked.contains(key) == snapshot.untracked.contains(key) &&
                    current.intentToAdd.contains(key) == snapshot.intentToAdd.contains(key) &&
                    current.submodules.contains(key) == snapshot.submodules.contains(key) &&
                    current.submoduleDiffs[key] == snapshot.submoduleDiffs[key] &&
                    current.stamps[key] == snapshot.stamps[key]
                }) else {
                    throw GitViewError.failed("作業ツリーが変わりました。変更を確認してください")
                }
            }
            try await FileIO.run {
                Result { try run(location, message: message, trash: trash) }
            }.get()
        }

        private func run(_ location: GitSync.Location, message: String, trash: (URL) throws -> Void) throws {
            let reader = snapshot.reader
            let root = snapshot.root
            let deadline = ContinuousClock.now + .seconds(operation == .commit ? 300 : 60)
            let read = GitViewRead(reader, deadline: deadline, bytes: reader.limits.diffBytes, cancelled: { false })
            func validate() throws {
                try reader.checkIdentity()
                guard GitSync.Location(root: root) == location else { throw GitViewError.noWorktree }
                try read.checkIdle(location, operation: operation.rawValue)
            }
            func write(_ args: [String], input: Data) throws {
                try validate()
                let options = operation == .commit ? [] : ["--literal-pathspecs"]
                _ = try GitTransport().run(options + args, pushing: false, reader: reader,
                                           deadline: deadline, input: input)
            }
            if operation == .commit {
                guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !message.utf8.contains(0) else {
                    throw GitViewError.failed("コミットメッセージが空か無効です")
                }
                try write(["commit", "--cleanup=whitespace", "-F", "-"], input: Data(message.utf8))
                return
            }

            // フォルダをpathspecに渡すと、表示していない子まで対象になる。未追跡のフォルダも捨てない。
            var input = Data()
            var trashItems: [(Data, String)] = []
            for key in paths {
                let file = operation == .unstage ? snapshot.staged[key] : snapshot.unstaged[key]
                guard let file, let path = file.worktreePath else { throw GitViewError.invalidOutput }
                if operation != .unstage {
                    try checkFile(key, path, deleted: file.status == .deleted)
                }
                if operation == .discard, snapshot.untracked.contains(key) {
                    trashItems.append((key, path))
                    continue
                }
                if let old = file.oldPath {
                    input.append(contentsOf: old.utf8)
                    input.append(0)
                }
                input.append(key)
                input.append(0)
            }
            let options = ["--pathspec-from-file=-", "--pathspec-file-nul"]
            if !input.isEmpty {
                switch operation {
                case .stage: try write(["add", "-A"] + options, input: input)
                case .unstage: try write(["reset", "-q"] + options, input: input)
                case .discard: try write(["restore", "--worktree"] + options, input: input)
                case .commit: break
                }
            }
            for (key, path) in trashItems {
                try validate()
                try checkFile(key, path, deleted: false)
                try trash(root.appending(path: path, directoryHint: .notDirectory))
                if snapshot.intentToAdd.contains(key) {
                    // ゴミ箱へ移せたあとで、git add -N の空のエントリーだけを外す。
                    try write(["rm", "--cached", "-q"] + options, input: key + Data([0]))
                }
            }
        }

        private func checkFile(_ key: Data, _ path: String, deleted: Bool) throws {
            if deleted {
                do {
                    let file = try GitViewReader.openWorkFile(root: snapshot.root, path: path)
                    try file.close()
                } catch let error as POSIXError where error.code == .ENOENT { return }
            } else if let stamp = snapshot.stamps[key],
                      stamp == Stamp(root: snapshot.root, path: path, submodule: snapshot.submodules.contains(key)) {
                return
            }
            throw GitViewError.failed("変更を確認できません　\(path)")
        }
    }
}

extension GitViewReader {
    package func staging(repeating: Bool = false) async throws -> GitStaging {
        if repeating { try await Task.sleep(for: Self.repeatDelay) }
        return try await read(bytes: limits.diffBytes) { read in
            let location = GitSync.Location(root: worktree.root)
            let status = try read.git(["status", "--porcelain=v2", "--branch", "--no-ahead-behind", "-z",
                                       "--no-renames", "--untracked-files=all", "--ignore-submodules=dirty"])
            let records = try GitViewRead.records(status)
            let headers = records.filter { $0.starts(with: "# branch.".utf8) }
            guard let oid = headers.first, oid.starts(with: "# branch.oid ".utf8),
                  let name = headers.first(where: { $0.starts(with: "# branch.head ".utf8) }) else {
                throw GitViewError.invalidOutput
            }
            let branch = String(decoding: name.dropFirst("# branch.head ".utf8.count), as: UTF8.self)
            let options = ["--no-ext-diff", "--no-textconv", "--no-abbrev", "--raw", "--numstat",
                           "--ignore-submodules=dirty", "-z", "--"]
            let cached = try read.git(["diff", "--cached", "-M"] + options)
            let work = try read.git(["diff", "--no-renames"] + options)
            let staged = try GitViewRead.parseDiff(cached, workingCopy: false)
            var unstaged = try GitViewRead.parseDiff(work, workingCopy: true)
            // index → 作業ツリーで A になる新規ファイルは git add -N。restore すると空になる。
            let intentToAdd = Set(unstaged.filter { $0.status == .added }.map(\.rawPath))
            var untracked = intentToAdd
            var submodules = Set<Data>()
            for record in records where record.starts(with: "1 ".utf8) {
                let fields = record.split(separator: 32, maxSplits: 8, omittingEmptySubsequences: false)
                guard fields.count == 9 else { throw GitViewError.invalidOutput }
                if fields[4].elementsEqual("160000".utf8) || fields[5].elementsEqual("160000".utf8) {
                    submodules.insert(Data(fields[8]))
                }
            }
            for record in records where record.starts(with: "? ".utf8) && record.last != 47 {
                let raw = Data(record.dropFirst(2))
                untracked.insert(raw)
                unstaged.append(GitDiffFile(path: try GitViewRead.path(raw), oldPath: nil, rawPath: raw,
                                           status: .added, additions: nil, deletions: 0, binary: false,
                                           oldBlob: nil, newBlob: nil, workingCopy: true))
            }
            var stamps: [Data: GitStaging.Stamp] = [:]
            var submoduleDiffs: [Data: Data] = [:]
            for file in unstaged where file.status != .deleted {
                try read.check()
                if let path = file.worktreePath {
                    let module = submodules.contains(file.rawPath)
                    stamps[file.rawPath] = .init(root: worktree.root, path: path, submodule: module)
                    // --raw では作業ツリーのhashが0になる。子のHEADが動いてもフォルダのctimeは変わらない。
                    if module && stamps[file.rawPath] != nil {
                        submoduleDiffs[file.rawPath] = try read.git([
                            "--literal-pathspecs", "diff", "--submodule=short", "--ignore-submodules=dirty",
                            "--no-ext-diff", "--no-textconv", "--no-color", "--full-index", "--", path,
                        ])
                    }
                }
            }
            let blocked = records.contains { $0.starts(with: "u ".utf8) }
            func map(_ files: [GitDiffFile]) -> [Data: GitDiffFile] {
                Dictionary(files.map { ($0.rawPath, $0) }, uniquingKeysWith: { _, last in last })
            }
            return GitStaging(reader: self, location: location, branchHeaders: headers, cached: cached,
                              staged: map(staged), unstaged: map(unstaged), untracked: untracked,
                              intentToAdd: intentToAdd, submodules: submodules, submoduleDiffs: submoduleDiffs, stamps: stamps,
                              blocked: blocked, branch: branch)
        }
    }
}
