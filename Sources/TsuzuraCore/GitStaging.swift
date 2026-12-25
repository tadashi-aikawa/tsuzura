import Darwin
import Foundation

/// 同じパスでも、HEAD→ステージとステージ→作業ツリーは独立した変更。
/// 互いに打ち消す場合もツリーに残す。gs の HEAD→作業ツリーの一覧は変えない。
package struct GitStaging: Sendable {
    package enum Action: Equatable, Sendable {
        case toggle, toggleAll, discard, discardAll, commit, amend

        /// メッセージの欄を開く操作か。
        package var writesCommit: Bool { self == .commit || self == .amend }
    }

    package let reader: GitViewReader
    let location: GitSync.Location?
    let branchHeaders: [Data]
    private(set) var status: Data
    private(set) var staged: [Data: GitDiffFile]
    private(set) var unstaged: [Data: GitDiffFile]
    let untracked: Set<Data>
    let intentToAdd: Set<Data>
    let submodules: Set<Data>
    let submoduleDiffs: [Data: Data]
    private(set) var stamps: [Data: Stamp]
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

    // porcelain v2 の X、インデックスのモード、blob、パスを照合する。
    // 作業ツリーだけの追記や未追跡の追加はコミットの対象を変えない。
    private static func indexEntries(_ status: Data) throws -> [Data: [Data]] {
        var entries: [Data: [Data]] = [:]
        for record in try GitViewRead.records(status) where record.starts(with: "1 ".utf8) {
            let fields = record.split(separator: 32, maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9, let x = fields[1].first else { throw GitViewError.invalidOutput }
            if x != 46 { entries[fields[8]] = [Data([x]), fields[4], fields[7]] }
        }
        return entries
    }

    /// 同じ作業ツリーで、ブランチ・HEAD・ステージ済みの変更が同じか。
    package func hasSameIndex(as other: GitStaging) throws -> Bool {
        try location == other.location && branchHeaders == other.branchHeaders && staged == other.staged
            && Self.indexEntries(status) == Self.indexEntries(other.status)
    }

    /// ステージ済みの変更。閉じたフォルダの分もツリー順に並べる。
    package var stagedFiles: [GitDiffFile] { GitDiffFile.treeOrder(Array(staged.values)) }

    func entry(for key: Data) -> GitDiffFile? {
        guard var file = unstaged[key] ?? staged[key] else { return nil }
        file.stage = staged[key] == nil ? .unstaged : unstaged[key] == nil ? .staged : .partial
        return file
    }

    package func files(preferStaged file: GitDiffFile? = nil) -> [GitDiffFile] {
        var merged = staged.merging(unstaged) { old, new in old.rawPath == file?.rawPath ? old : new }
        for key in merged.keys {
            merged[key]?.stage = staged[key] == nil ? .unstaged : unstaged[key] == nil ? .staged : .partial
        }
        return GitDiffFile.treeOrder(Array(merged.values))
    }

    /// 最初のコミットの前は nil。
    var head: String? {
        let oid = branchHeaders.first.map { String(decoding: $0.dropFirst("# branch.oid ".utf8.count), as: UTF8.self) }
        return oid == "(initial)" ? nil : oid
    }

    package func base(for file: GitDiffFile) -> GitDiffBase {
        file.showsStaged
            ? GitDiffBase(old: head, new: GitDiffBase.index)
            : GitDiffBase(old: GitDiffBase.index, new: nil)
    }

    package func plan(_ action: Action, file: GitDiffFile?, folder: GitViewState.Folder? = nil) throws -> Plan {
        guard location != nil, !blocked else {
            throw GitViewError.failed("作業ツリーの所属または変更を確認できないため操作できません")
        }
        // フォルダ行では右に残した差分のファイルを使わない。末尾の / を含め、Gitの元のバイト列で絞る。
        let scope = action == .toggle || action == .discard ? folder : nil
        func targets(in entries: [Data: GitDiffFile]) -> [Data] {
            if let scope { return entries.keys.filter { $0.starts(with: scope.prefix) } }
            if action == .toggleAll || action == .discardAll { return Array(entries.keys) }
            guard let file, entries[file.rawPath] != nil else { return [] }
            return [file.rawPath]
        }
        switch action {
        case .commit:
            guard !staged.isEmpty else { throw GitViewError.failed("ステージ済みの変更がありません") }
            return Plan(snapshot: self, operation: .commit, paths: [])
        case .amend:
            // 直前のコミットとpush済みかを読む必要があるので、`GitViewReader.amendment()` だけが計画を作る。
            throw GitViewError.failed("直前のコミットを読み込めませんでした")
        case .toggle, .toggleAll:
            let additions = targets(in: unstaged)
            let remove = action == .toggle && scope == nil ? file?.showsStaged == true : additions.isEmpty
            let paths = remove ? targets(in: staged) : additions
            guard !paths.isEmpty else { throw GitViewError.failed("変更がありません") }
            return Plan(snapshot: self, operation: remove ? .unstage : .stage, paths: paths, folder: scope)
        case .discard, .discardAll:
            let selected = targets(in: unstaged)
            let paths = selected.filter { !submodules.contains($0) }
            if paths.isEmpty && !selected.isEmpty {
                throw GitViewError.failed("サブモジュールの変更は戻せません")
            }
            guard !paths.isEmpty else { throw GitViewError.failed("未ステージの変更がありません") }
            return Plan(snapshot: self, operation: .discard, paths: paths, folder: scope,
                        entireWorktree: action == .discardAll, skipped: selected.count - paths.count)
        }
    }

    package struct Plan: Sendable {
        package enum Operation: String, Sendable {
            case stage = "ステージ", unstage = "アンステージ", discard = "変更の取り消し", commit = "コミット"
            case amend = "直前のコミットの修正"

            package var writesCommit: Bool { self == .commit || self == .amend }
        }
        package let snapshot: GitStaging
        package let operation: Operation
        let paths: [Data]
        package private(set) var folder: GitViewState.Folder? = nil
        package private(set) var entireWorktree = false
        package private(set) var skipped = 0
        /// 修正する直前のコミット。`operation` が `.amend` のときだけある。
        package var amending: Amendment? = nil
        package var count: Int { paths.count }
        package var trashCount: Int { paths.filter(snapshot.untracked.contains).count }
        package var singlePath: String? { count == 1 ? String(data: paths[0], encoding: .utf8) : nil }
        package var hasStagedChanges: Bool {
            if entireWorktree { return !snapshot.staged.isEmpty }
            if let folder { return snapshot.staged.keys.contains { $0.starts(with: folder.prefix) } }
            return paths.contains { snapshot.staged[$0] != nil }
        }
        package var deletedCount: Int { paths.filter { snapshot.unstaged[$0]?.status == .deleted }.count }

        // 閉じたフォルダも含むツリー順を保ち、表示中の差分がステージ側でも戻す側の状態を出す。
        package func discardPreview(in files: [GitDiffFile], limit: Int) -> [GitDiffFile] {
            let targets = Set(paths)
            return Array(files.lazy.filter { targets.contains($0.rawPath) }
                .compactMap { snapshot.unstaged[$0.rawPath] }.prefix(limit))
        }

        package var changesIndexOnly: Bool { operation == .stage || operation == .unstage }

        package func matches(_ changes: GitStaging) -> Bool {
            snapshot.location == changes.location && snapshot.status == changes.status
        }

        // 通常の変更では前後1回ずつのstatusで足りる。差分の再計算や履歴の再取得は行わない。
        // nil は書き込み済みで、改名や相殺などのため一覧を再取得する必要があることを表す。
        // dirtyCount はグラフに出す件数。未追跡のフォルダを1件にまとめて数えるので、中の1ファイルでも替わる。
        // 件数の替わらない更新では調べず nil を返す。
        package func changeIndex() async throws -> (staging: GitStaging, dirtyCount: Int?)? {
            precondition(changesIndexOnly)
            let reader = snapshot.reader
            guard let location = snapshot.location, snapshot.submodules.isDisjoint(with: paths),
                  try await reader.read(bytes: reader.limits.diffBytes, { try $0.stageStatus() }) == snapshot.status else {
                try await execute()
                return nil
            }
            try await FileIO.run {
                Result { try run(location, message: "", trash: { _ in throw GitViewError.invalidOutput }) }
            }.get()
            do {
                return try await updatedStaging(reader, at: location)
            } catch {
                throw GitViewError.failed("\(operation.rawValue)しましたが、表示の更新に失敗しました。一覧を再取得します")
            }
        }

        private func updatedStaging(_ reader: GitViewReader, at location: GitSync.Location) async throws -> (staging: GitStaging, dirtyCount: Int?)? {
            try await reader.read(bytes: reader.limits.diffBytes) { read in
                guard GitSync.Location(root: snapshot.root) == location else { throw GitViewError.noWorktree }
                let status = try read.stageStatus()
                if let changes = try applying(status) { return (changes, nil) }

                // 新規、削除、一部ステージでは行数や改名の組が変わりうる。statusは共用し、
                // 対象外の行が同じなら新しい対象行とグラフ上の件数だけを渡す。
                let dirtyCount = try read.dirtyCount()
                let changes = try reader.staging(read, status: status)
                let targets = Set(paths)
                guard dirtyCount > 0, changes.location == location, !changes.blocked,
                      changes.branchHeaders == snapshot.branchHeaders,
                      changes.staged.filter({ !targets.contains($0.key) }) == snapshot.staged.filter({ !targets.contains($0.key) }),
                      changes.unstaged.filter({ !targets.contains($0.key) }) == snapshot.unstaged.filter({ !targets.contains($0.key) }),
                      // 行数が同じでも外で書き換えられていれば読み直す。新しい控えだけを受け取ると、
                      // 前の差分を見せたまま、見せていない編集を d で戻せてしまう。
                      changes.stamps.filter({ !targets.contains($0.key) }) == snapshot.stamps.filter({ !targets.contains($0.key) }),
                      paths.allSatisfy({ changes.entry(for: $0)?.stage == (operation == .stage ? .staged : .unstaged) }) else {
                    return nil
                }
                return (changes, dirtyCount)
            }
        }

        // .M と M. の間だけなら比較元・行数・並びは同じ。新しいblobはGitの実行結果から取る。
        // 別の行、HEAD、作業ツリーの内容にも変化があれば推測で一覧を作らない。
        private func applying(_ status: Data) throws -> GitStaging? {
            let before = try GitViewRead.records(snapshot.status)
            let after = try GitViewRead.records(status)
            guard before.count == after.count else { return nil }
            var pending = Set(paths)
            var result = snapshot
            let adding = operation == .stage
            for (old, new) in zip(before, after) where old != new {
                let prefix = adding ? "1 .M N... " : "1 M. N... "
                let next = adding ? "1 M. N... " : "1 .M N... "
                guard old.starts(with: prefix.utf8), new.starts(with: next.utf8) else { return nil }
                let a = old.split(separator: 32, maxSplits: 8, omittingEmptySubsequences: false)
                let b = new.split(separator: 32, maxSplits: 8, omittingEmptySubsequences: false)
                guard a.count == 9, b.count == 9, a[8] == b[8], a[6] == b[6],
                      a[3] == b[3], a[5] == b[5], pending.remove(b[8]) != nil else { return nil }
                let key = Data(b[8])
                guard let file = adding ? result.unstaged.removeValue(forKey: key) : result.staged.removeValue(forKey: key),
                      file.status == .modified, let path = file.worktreePath,
                      let stamp = Stamp(root: snapshot.root, path: path, submodule: false),
                      stamp == snapshot.stamps[key] else { return nil }
                let blob = String(decoding: b[7], as: UTF8.self)
                guard GitViewRead.isHash(blob) else { return nil }
                let moved = GitDiffFile(path: path, oldPath: nil, rawPath: key, status: file.status,
                                        additions: file.additions, deletions: file.deletions, binary: file.binary,
                                        oldBlob: file.oldBlob, newBlob: adding ? blob : nil, workingCopy: !adding)
                if adding { result.staged[key] = moved } else { result.unstaged[key] = moved }
            }
            guard pending.isEmpty else { return nil }
            result.status = status
            return result
        }

        package func execute(message: String = "") async throws {
            try await execute(message: message) { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        }

        /// `checked` は、変更を照らし終えてから書き込むまでの間の割り込みを、テストで起こすために使う。
        func execute(message: String = "", trash: @escaping @Sendable (URL) throws -> Void,
                     checked: @escaping @Sendable () throws -> Void = {}) async throws {
            let reader = snapshot.reader
            let current = try await reader.staging()
            guard let location = snapshot.location, !current.blocked, try current.hasSameIndex(as: snapshot) else {
                throw Self.indexChanged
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
                Result {
                    try checked()
                    try run(location, message: message, trash: trash)
                }
            }.get()
        }

        private static let indexChanged = GitViewError.failed("ブランチまたはステージが変わりました。変更を確認してください")

        /// 直前のコミットを書き換える。照合は書き込みの直前に行い、ステージの照合を最後に置く。
        private func amend(_ location: GitSync.Location, message: String, read: GitViewRead,
                           deadline: ContinuousClock.Instant) throws {
            guard let amending else { throw GitViewError.invalidOutput }
            let reader = snapshot.reader
            let transport = GitTransport()
            try transport.requireWorktree(location, operation: operation.rawValue, reader: reader, deadline: deadline)
            // 欄を開いている間にpushされたコミットを書き換えない。
            try read.requireUnpushed(amending.hash, in: location)
            guard try read.headBranch() == amending.branch,
                  try read.line(["rev-parse", "--verify", "HEAD"]) == amending.hash else {
                throw GitViewError.failed("直前のコミットかブランチが変わりました。履歴を確認してください")
            }
            // 編集していない文は、空白の整理もせずそのまま書き戻す。
            let unedited = amending.isUnedited(message)
            var args = ["commit", "--amend", unedited ? "--cleanup=verbatim" : "--cleanup=whitespace", "-F", "-"]
            if snapshot.staged.isEmpty {
                // メッセージだけを直す。確かめた後にステージされた変更は入れず、ステージに残す。
                args += ["--only", "--allow-empty"]
            } else {
                // 結果が空になるときは --allow-empty を付けず、Gitが断る知らせを見せる。
                let status = try read.stageStatus()
                let headers = try GitViewRead.records(status).filter { $0.starts(with: "# branch.".utf8) }
                guard headers == snapshot.branchHeaders,
                      try GitStaging.indexEntries(status) == GitStaging.indexEntries(snapshot.status) else {
                    throw Self.indexChanged
                }
            }
            _ = try transport.run(args, pushing: false, reader: reader, deadline: deadline,
                                  input: Data((unedited ? amending.original : message).utf8))
        }

        private func run(_ location: GitSync.Location, message: String, trash: (URL) throws -> Void) throws {
            let reader = snapshot.reader
            let root = snapshot.root
            let deadline = ContinuousClock.now + .seconds(operation.writesCommit ? 300 : 60)
            let read = GitViewRead(reader, deadline: deadline, bytes: reader.limits.diffBytes, cancelled: { false })
            func validate() throws {
                try reader.checkIdentity()
                guard GitSync.Location(root: root) == location else { throw GitViewError.noWorktree }
                try read.checkIdle(location, operation: operation.rawValue)
            }
            func write(_ args: [String], input: Data) throws {
                try validate()
                let options = operation.writesCommit ? [] : ["--literal-pathspecs"]
                _ = try GitTransport().run(options + args, pushing: false, reader: reader,
                                           deadline: deadline, input: input)
            }
            if operation.writesCommit {
                guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !message.utf8.contains(0) else {
                    throw GitViewError.failed("コミットメッセージが空か無効です")
                }
                if operation == .amend {
                    try validate()
                    try amend(location, message: message, read: read, deadline: deadline)
                } else {
                    try write(["commit", "--cleanup=whitespace", "-F", "-"], input: Data(message.utf8))
                }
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
                // 別フォルダからの改名は、選んだフォルダの外にある削除をステージに残す。
                if let old = file.oldPath, folder.map({ old.utf8.starts(with: $0.prefix) }) ?? true {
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
                case .commit, .amend: break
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

private extension GitViewRead {
    func stageStatus() throws -> Data {
        try git(["status", "--porcelain=v2", "--branch", "--no-ahead-behind", "-z",
                 "--no-renames", "--untracked-files=all", "--ignore-submodules=dirty"])
    }
}

extension GitViewReader {
    package func staging(repeating: Bool = false) async throws -> GitStaging {
        if repeating { try await Task.sleep(for: Self.repeatDelay) }
        return try await read(bytes: limits.diffBytes) { read in
            try staging(read, status: read.stageStatus())
        }
    }

    fileprivate func staging(_ read: GitViewRead, status: Data) throws -> GitStaging {
        let location = GitSync.Location(root: worktree.root)
        let records = try GitViewRead.records(status)
        let headers = records.filter { $0.starts(with: "# branch.".utf8) }
        guard let oid = headers.first, oid.starts(with: "# branch.oid ".utf8),
              let name = headers.first(where: { $0.starts(with: "# branch.head ".utf8) }) else {
            throw GitViewError.invalidOutput
        }
        let branch = String(decoding: name.dropFirst("# branch.head ".utf8.count), as: UTF8.self)
        let options = ["--no-ext-diff", "--no-textconv", "--no-abbrev", "--raw", "--numstat",
                       "--ignore-submodules=dirty", "-z", "--"]
        // --no-renames なので通常の追跡ファイルは「1 XY …」。変更のない側のdiffは起動しない。
        // 未追跡の「?」はstatusから直接作る。競合などの別形式は両方を調べる。
        func hasChanges(at offset: Int) -> Bool {
            records.contains { record in
                if record.starts(with: "# ".utf8) || record.starts(with: "? ".utf8) { return false }
                return !record.starts(with: "1 ".utf8) || record.dropFirst(offset).first != 46
            }
        }
        let cached = try hasChanges(at: 2) ? read.git(["diff", "--cached", "-M"] + options) : Data()
        let work = try hasChanges(at: 3) ? read.git(["diff", "--no-renames"] + options) : Data()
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
        for file in unstaged + staged where file.status != .deleted && stamps[file.rawPath] == nil {
            try read.check()
            if let path = file.worktreePath {
                let module = submodules.contains(file.rawPath)
                stamps[file.rawPath] = .init(root: worktree.root, path: path, submodule: module)
                // --raw では作業ツリーのhashが0になる。子のHEADが動いてもフォルダのctimeは変わらない。
                if module && file.workingCopy && stamps[file.rawPath] != nil {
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
        return GitStaging(reader: self, location: location, branchHeaders: headers, status: status,
                          staged: map(staged), unstaged: map(unstaged), untracked: untracked,
                          intentToAdd: intentToAdd, submodules: submodules, submoduleDiffs: submoduleDiffs, stamps: stamps,
                          blocked: blocked, branch: branch)
    }
}
