import Foundation
import Darwin

enum EditorLineEnding: UInt8, Sendable {
    case lf, crlf, cr
    var string: String {
        switch self { case .lf: "\n"; case .crlf: "\r\n"; case .cr: "\r" }
    }
}

public struct EditorFile: Sendable {
    // コミット欄はファイルを開かず、保存先はパネル内のバッファだけ。
    package static func commitMessage(_ text: String = "") -> Self {
        let url = URL(filePath: "/dev/null/COMMIT_EDITMSG")
        return Self(url: url, target: url, raw: text, hasBOM: false, info: stat())
    }
    // 読み込み時の上限。挿入中に上限を越えた本文も保存できる。
    package static let limit = 1024 * 1024
    package let url: URL
    package fileprivate(set) var target: URL
    package fileprivate(set) var text: String
    fileprivate(set) var starts: [Int]
    let defaultEnding: EditorLineEnding
    private(set) var mixedEndings: [EditorLineEnding]?
    private(set) var finalEnding: EditorLineEnding?
    package fileprivate(set) var gitReader: GitViewReader?
    fileprivate let hasBOM: Bool
    fileprivate var permissions: mode_t
    fileprivate var stamp: Stamp

    fileprivate struct Stamp: Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }

        func matches(_ other: Self) -> Bool {
            // プレビューと同じく、片側で識別できなければ更新日時とサイズで照合する。
            let sameIdentity = inode == 0 || other.inode == 0 || (device == other.device && inode == other.inode)
            return sameIdentity && size == other.size && seconds == other.seconds && nanoseconds == other.nanoseconds
        }
    }

    /// リンクを解決したファイルの実体。エディターの本文の共有と、プレビューに出す編集中の本文を、同じ条件で照らす。
    package struct Identity: Sendable {
        fileprivate let target: URL
        fileprivate let device: dev_t
        fileprivate let inode: ino_t

        package func matches(_ other: Self) -> Bool {
            target == other.target || (inode != 0 && device == other.device && inode == other.inode)
        }
    }

    package var identity: Identity { Identity(target: target, device: stamp.device, inode: stamp.inode) }

    package func sameItem(_ other: Self) -> Bool { identity.matches(other.identity) }

    package func sameVersion(_ other: Self) -> Bool { stamp.matches(other.stamp) }

    package static func normalizedNewlines(_ raw: String) -> String {
        guard raw.utf8.contains(13) else { return raw }
        return raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    fileprivate init(url: URL, target: URL, raw: String, hasBOM: Bool, info: stat) {
        self.url = url
        self.hasBOM = hasBOM
        self.target = target
        stamp = Stamp(info)
        permissions = info.st_mode & 0o7777
        var endings = raw.compactMap { character -> EditorLineEnding? in
            switch character { case "\n": .lf; case "\r\n": .crlf; case "\r": .cr; default: nil }
        }
        defaultEnding = endings.first ?? .lf
        let normalized = Self.normalizedNewlines(raw)
        if normalized.hasSuffix("\n") {
            text = String(normalized.dropLast())
            finalEnding = endings.popLast()
        } else {
            text = normalized
            finalEnding = nil
        }
        let style = defaultEnding
        mixedEndings = endings.contains(where: { $0 != style }) ? endings : nil
        // 開く前に I/O キューで行頭を求め、ペインの切り替え時に全文を走査しない。
        starts = [0] + EditorBuffer.newlines(text)
    }

    package func applyingFormat(of editor: VimEditor) -> Self {
        var file = self
        file.mixedEndings = editor.buffer.mixedEndings
        file.finalEnding = editor.buffer.finalEnding
        return file
    }

    package func editorOffset(forFileOffset offset: Int) -> Int {
        let bytes = encoded(text).utf8.prefix(max(0, offset - (hasBOM ? 3 : 0)))
        return Self.normalizedNewlines(String(decoding: bytes, as: UTF8.self)).utf16.count
    }

    fileprivate func encoded(_ body: String) -> String {
        guard let mixedEndings else {
            let converted = defaultEnding == .lf ? body : body.replacingOccurrences(of: "\n", with: defaultEnding.string)
            return converted + (finalEnding?.string ?? "")
        }
        let lines = body.components(separatedBy: "\n")
        var raw = ""
        for (index, line) in lines.enumerated() {
            raw += line
            if index + 1 < lines.count {
                raw += (index < mixedEndings.count ? mixedEndings[index] : defaultEnding).string
            }
        }
        return raw + (finalEnding?.string ?? "")
    }
}

public struct FileTextPreview: Sendable {
    package static let byteLimit = 16 * 1024
    package static let markdownByteLimit = 1024 * 1024

    package static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    package let text: String
    package let truncated: Bool
    package var highlightedLine: NSRange?
    package var matchPosition: Int?
    package var size: Int?
    package var modificationDate: Date?
    /// 本文を読んだファイル。全文検索の結果と編集中の本文には無い。
    package var file: EditorFile.Identity?
}

package extension FileTextPreview {
    /// 編集中のMarkdownの本文。保存したファイルを読んだときと同じ大きさで打ち切る。
    init(draft: String) {
        guard draft.utf8.count > Self.markdownByteLimit else {
            self.init(text: draft, truncated: false)
            return
        }
        var end = draft.utf8.index(draft.startIndex, offsetBy: Self.markdownByteLimit)
        while end.samePosition(in: draft.unicodeScalars) == nil { end = draft.utf8.index(before: end) }
        self.init(text: String(draft.unicodeScalars[..<end]), truncated: true)
    }
}

public extension FileSystem {
    func readTextPreview(_ url: URL) throws -> FileTextPreview { throw CocoaError(.featureUnsupported) }
    func readGrepPreview(_ url: URL, offset: Int) throws -> FileTextPreview { throw CocoaError(.featureUnsupported) }
    func readEditorFile(_ url: URL) throws -> EditorFile { throw CocoaError(.featureUnsupported) }
    func saveEditorFile(_ file: EditorFile, text: String, force: Bool) throws -> EditorFile {
        throw CocoaError(.featureUnsupported)
    }
}

public enum EditorFileError: LocalizedError {
    case changed
    case recoveryFailed(URL)
    public var errorDescription: String? {
        switch self {
        case .changed: "ファイルが外部で変更されました。:w! で上書きできます"
        case .recoveryFailed(let url): "元の内容を復元できませんでした。バックアップ: \(url.path)"
        }
    }
}

// ハードリンクを保ったまま書く場合、復元も同じディスクリプターを通す。
enum EditorFileBackup {
    private static func copy(_ source: FileHandle, to destination: FileHandle) throws {
        try source.seek(toOffset: 0)
        try destination.seek(toOffset: 0)
        while let block = try source.read(upToCount: 256 * 1024), !block.isEmpty {
            try destination.write(contentsOf: block)
        }
        try destination.truncate(atOffset: destination.offset())
        try destination.synchronize()
    }

    private static func create(in directory: URL, from source: FileHandle) throws -> (URL, FileHandle) {
        let url = directory.appending(component: ".tsuzura-backup-" + UUID().uuidString)
        let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try copy(source, to: handle)
            return (url, handle)
        } catch {
            unlink(url.path)
            throw error
        }
    }

    static func protect<T>(_ handle: FileHandle, at target: URL, validate: () throws -> Void,
                           writing: () throws -> T) throws -> T {
        var original = stat()
        guard fstat(handle.fileDescriptor, &original) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let backup: (URL, FileHandle)
        do { backup = try create(in: target.deletingLastPathComponent(), from: handle) }
        catch { backup = try create(in: FileManager.default.temporaryDirectory, from: handle) }
        var keep = false
        defer {
            try? backup.1.close()
            if !keep { unlink(backup.0.path) }
        }
        try validate()
        try handle.seek(toOffset: 0)
        do { return try writing() }
        catch let writeError {
            do {
                try copy(backup.1, to: handle)
                // 復元後の :w でも、元の更新日時による外部変更の照合を使えるようにする。
                _ = futimens(handle.fileDescriptor, [original.st_atimespec, original.st_mtimespec])
            }
            catch {
                keep = true
                throw EditorFileError.recoveryFailed(backup.0)
            }
            throw writeError
        }
    }
}

extension GitViewReader {
    /// ルートからの相対パス。作業ツリーの外なら nil。
    package func path(of url: URL) -> String? {
        let prefix = root.path + "/"
        guard url.path.utf8.starts(with: prefix.utf8) else { return nil }
        return String(decoding: url.path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    package func readEditorFile(path: String) throws -> EditorFile {
        // 開いたあとでworktreeの跡に別のリポジトリが置かれたら、読み直しもしない。保存はファイルの照合で止まる。
        try checkIdentity()
        let handle = try Self.openWorkFile(root: worktree.root, path: path)
        defer { try? handle.close() }
        let target = worktree.root.appending(path: path, directoryHint: .notDirectory)
        let file = try LocalFileSystem.readText(handle, target: target)
        if expectedBranch != nil { try checkTarget() }
        var result = EditorFile(url: root.appending(path: path, directoryHint: .notDirectory), target: target,
                                raw: file.raw, hasBOM: file.hasBOM, info: file.info)
        result.gitReader = self
        return result
    }
}

extension LocalFileSystem {
    public func readEditorFile(_ url: URL) throws -> EditorFile {
        let file = try readText(url)
        return EditorFile(url: url, target: file.target, raw: file.raw, hasBOM: file.hasBOM, info: file.info)
    }

    public func readTextPreview(_ url: URL) throws -> FileTextPreview {
        let limit = FileTextPreview.isMarkdown(url) ? FileTextPreview.markdownByteLimit : FileTextPreview.byteLimit
        let file = try readText(url, previewByteLimit: limit)
        return FileTextPreview(text: EditorFile.normalizedNewlines(file.raw), truncated: file.truncated,
                               file: .init(target: file.target, device: file.info.st_dev, inode: file.info.st_ino))
    }

    public func readGrepPreview(_ url: URL, offset: Int) throws -> FileTextPreview {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, offset >= 0, offset <= info.st_size else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let lastStart = max(0, Int(info.st_size) - FileTextPreview.byteLimit)
        let start = min(lastStart, max(0, offset - FileTextPreview.byteLimit / 2))
        try handle.seek(toOffset: UInt64(start))
        let data = try handle.read(upToCount: FileTextPreview.byteLimit) ?? Data()
        var index = offset - start
        guard index <= data.count else { throw EditorFileError.changed }
        var lower = 0
        if start > 0 {
            while lower < index && data[lower] & 0xc0 == 0x80 { lower += 1 }
        } else if data.starts(with: [0xef, 0xbb, 0xbf]) {
            lower = 3
            index = max(index, lower)
        }
        let before = EditorFile.normalizedNewlines(String(decoding: data[lower..<index], as: UTF8.self))
        let text = EditorFile.normalizedNewlines(String(decoding: data[lower...], as: UTF8.self))
        let position = before.utf16.count
        let range = (text as NSString).lineRange(for: NSRange(location: position, length: 0))
        return FileTextPreview(text: text, truncated: start > 0 || data.count < info.st_size,
                               highlightedLine: range, matchPosition: position, size: Int(info.st_size),
                               modificationDate: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                                   + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000))
    }

    private func readText(_ url: URL, previewByteLimit: Int? = nil) throws
        -> (target: URL, raw: String, hasBOM: Bool, info: stat, truncated: Bool) {
        let target = url.resolvingSymlinksInPath()
        var before = stat()
        guard lstat(target.path, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        // FIFO やデバイスに入れ替わっても一覧の読み込みキューを待たせない。
        let fd = open(target.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        return try Self.readText(handle, target: target, previewByteLimit: previewByteLimit)
    }

    fileprivate static func readText(_ handle: FileHandle, target: URL, previewByteLimit: Int? = nil) throws
        -> (target: URL, raw: String, hasBOM: Bool, info: stat, truncated: Bool) {
        let fd = handle.fileDescriptor
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              previewByteLimit != nil || before.st_size <= EditorFile.limit else { throw CocoaError(.fileReadUnsupportedScheme) }
        var data = Data()
        let length = min(Int(before.st_size), previewByteLimit ?? EditorFile.limit)
        let truncated = length < before.st_size
        // 全文を読む場合はEOFも確かめる。サイズを0と報告する仮想ファイルを空として開かない。
        let readLimit = truncated ? length : length + 1
        while data.count < readLimit,
              let chunk = try handle.read(upToCount: readLimit - data.count), !chunk.isEmpty {
            data.append(chunk)
        }
        var after = stat()
        guard fstat(fd, &after) == 0, EditorFile.Stamp(before).matches(EditorFile.Stamp(after)),
              data.count == length else { throw EditorFileError.changed }
        let (raw, hasBOM) = try Self.decodeText(data, truncated: truncated)
        return (target, raw, hasBOM, after, truncated)
    }

    private static func decodeText(_ data: Data, truncated: Bool) throws -> (String, Bool) {
        let hasBOM = data.starts(with: [0xef, 0xbb, 0xbf])
        var body = data.dropFirst(hasBOM ? 3 : 0)
        // 最大3バイトの末尾が、有効なスカラーの途中で切れた場合だけ取り除く。
        if truncated, let start = body.suffix(3).lastIndex(where: { $0 & 0xc0 != 0x80 }) {
            let lead = body[start]
            let width = lead >= 0xf0 ? 4 : lead >= 0xe0 ? 3 : lead >= 0xc2 ? 2 : 1
            let suffix = body[start...]
            if suffix.count < width {
                var completed = Array(suffix)
                if completed.count == 1 { completed.append(lead == 0xe0 ? 0xa0 : lead == 0xf0 ? 0x90 : 0x80) }
                completed += repeatElement(0x80, count: width - completed.count)
                if String(validating: completed, as: UTF8.self) != nil { body = body[..<start] }
            }
        }
        guard !body.contains(0), let raw = String(validating: body, as: UTF8.self) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return (raw, hasBOM)
    }

    public func saveEditorFile(_ file: EditorFile, text: String, force: Bool) throws -> EditorFile {
        let target = file.url.resolvingSymlinksInPath()
        // 作業ツリーへのリンクが別のworktreeへ替わっていたら、照合したworktreeの外へ書くので :w! でも断る。
        // 消えたファイルのパスはリンクが解決されないので、親フォルダを解決して比べる。
        let destination = target.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(component: target.lastPathComponent, directoryHint: .notDirectory)
        guard file.gitReader == nil || destination == file.target else { throw GitViewError.noWorktree }
        var data = file.hasBOM ? Data([0xef, 0xbb, 0xbf]) : Data()
        data.append(contentsOf: file.encoded(text).utf8)
        let info = try EditorFileWriter(data: data, file: file, target: target, force: force).write()
        // 末尾に空行を追加した場合も、「開いた時点で末尾改行なし」の設定を次の保存へ引き継ぐ。
        var saved = file
        saved.text = text
        saved.starts = [0] + EditorBuffer.newlines(text)
        saved.target = destination
        saved.stamp = EditorFile.Stamp(info)
        saved.permissions = info.st_mode & 0o7777
        return saved
    }
}

private struct EditorFileWriter {
    let data: Data
    let file: EditorFile
    let target: URL
    let force: Bool

    private func failure() -> POSIXError { POSIXError(.init(rawValue: errno) ?? .EIO) }

    private func currentStatus() throws -> stat? {
        var info = stat()
        guard file.url.resolvingSymlinksInPath() == target else { throw EditorFileError.changed }
        if lstat(target.path, &info) != 0 {
            guard errno == ENOENT else { throw failure() }
            guard force else { throw EditorFileError.changed }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileWriteUnknown) }
        guard force || (target == file.target && file.stamp.matches(EditorFile.Stamp(info))) else {
            throw EditorFileError.changed
        }
        return info
    }

    private func writeInPlace() throws -> stat {
        let fd = open(target.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw failure() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw failure() }
        let original = EditorFile.Stamp(info)
        func validate() throws {
            guard let live = try currentStatus(), original.matches(EditorFile.Stamp(live)) else { throw EditorFileError.changed }
        }
        try validate()
        return try EditorFileBackup.protect(handle, at: target, validate: validate) {
            try handle.write(contentsOf: data)
            try handle.truncate(atOffset: UInt64(data.count))
            try handle.synchronize()
            guard fstat(fd, &info) == 0 else { throw failure() }
            return info
        }
    }

    private func copyMetadata(from original: stat, to fd: Int32) throws {
        var info = stat()
        let source = open(target.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard source >= 0 else { throw failure() }
        defer { close(source) }
        guard fstat(source, &info) == 0 else { throw failure() }
        guard EditorFile.Stamp(original).matches(EditorFile.Stamp(info)) else { throw EditorFileError.changed }
        // 書き込みで更新した日時は保ち、作成日だけを元のファイルから写す。
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var created = original.st_birthtimespec
        _ = fsetattrlist(fd, &attributes, &created, MemoryLayout.size(ofValue: created), 0)
        guard fchmod(fd, original.st_mode & 0o7777) == 0 else { throw failure() }
        if fcopyfile(source, fd, nil, copyfile_flags_t(COPYFILE_ACL)) != 0, errno != ENOTSUP { throw failure() }
        _ = fcopyfile(source, fd, nil, copyfile_flags_t(COPYFILE_XATTR))
        // copyfile は quarantine を再エンコードし、元のアプリ名などを落とす場合がある。
        let quarantine = "com.apple.quarantine"
        let size = fgetxattr(source, quarantine, nil, 0, 0, 0)
        if size >= 0 {
            var value = Data(count: size)
            let read = value.withUnsafeMutableBytes { fgetxattr(source, quarantine, $0.baseAddress, $0.count, 0, 0) }
            if read == size {
                _ = value.withUnsafeBytes { fsetxattr(fd, quarantine, $0.baseAddress, $0.count, 0, 0) }
            }
        }
        _ = fchflags(fd, original.st_flags)
    }

    func write() throws -> stat {
        let original = try currentStatus()
        if let original, original.st_nlink > 1 { return try writeInPlace() }
        let temporary = target.deletingLastPathComponent().appending(component: ".tsuzura-" + UUID().uuidString)
        let fd = open(temporary.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        if fd < 0 {
            if original != nil && (errno == EACCES || errno == EPERM) { return try writeInPlace() }
            throw failure()
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            if !published {
                _ = fchflags(fd, 0)
                unlink(temporary.path)
            }
            try? handle.close()
        }
        try handle.write(contentsOf: data)
        var info = stat()
        if let original {
            guard fstat(fd, &info) == 0 else { throw failure() }
            if original.st_uid != info.st_uid || original.st_gid != info.st_gid {
                if fchown(fd, original.st_uid, original.st_gid) != 0 { return try writeInPlace() }
            }
            try copyMetadata(from: original, to: fd)
        } else if fchmod(fd, file.permissions) != 0 { throw failure() }
        guard fsync(fd) == 0, fstat(fd, &info) == 0 else { throw failure() }
        let live = try currentStatus()
        if let live, live.st_nlink > 1 { return try writeInPlace() }
        guard live?.st_ino == original?.st_ino, live?.st_dev == original?.st_dev else { throw EditorFileError.changed }
        if Darwin.rename(temporary.path, target.path) != 0 {
            if live != nil && (errno == EACCES || errno == EPERM) { return try writeInPlace() }
            throw failure()
        }
        published = true
        return info
    }
}
