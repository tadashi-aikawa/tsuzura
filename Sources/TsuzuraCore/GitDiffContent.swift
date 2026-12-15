import Darwin
import Foundation

package enum GitDiffContent: Equatable, Sendable {
    case text(old: String?, new: String?)
    case binary, tooLarge, unreadable, deferred

    // Swift の文字列比較では正規化形だけが変わった本文を見落とす。
    package static func == (lhs: Self, rhs: Self) -> Bool {
        func sameBytes(_ left: String?, _ right: String?) -> Bool {
            guard let left, let right else { return left == nil && right == nil }
            return left.utf8.elementsEqual(right.utf8)
        }
        switch (lhs, rhs) {
        case (.text(let a, let b), .text(let c, let d)):
            return sameBytes(a, c) && sameBytes(b, d)
        case (.binary, .binary), (.tooLarge, .tooLarge), (.unreadable, .unreadable), (.deferred, .deferred): return true
        default: return false
        }
    }
}

extension GitViewReader {
    package func content(of file: GitDiffFile, explicit: Bool = false, repeating: Bool = false) async throws -> GitDiffContent {
        if repeating { try await Task.sleep(for: Self.repeatDelay) }
        try Task.checkCancellation()
        if file.binary { return .binary }
        // コミットの本文は blob から読める。作業ツリーでは表示用の代替パスを開かない。
        if file.workingCopy, file.status != .deleted, file.worktreePath == nil { return .unreadable }
        if !explicit, let added = file.additions, added > 5_000 - file.deletions { return .deferred }
        // 1要求で本文を載せるのは選択中の1件だけ。ファイル数の上限より先に片側の上限が効く。
        return try await read(bytes: limits.diffBytes) { read in
            let ids = [file.oldBlob, file.newBlob].compactMap { $0 }
            let blobs: [String: Data]
            do {
                blobs = try read.blobs(ids, limit: limits.blobBytes)
            } catch BlobError.tooLarge { return .tooLarge }
            catch BlobError.binary { return .binary }
            let old = file.oldBlob.flatMap { blobs[$0] }
            var new = file.newBlob.flatMap { blobs[$0] }
            if file.workingCopy, file.status != .deleted {
                do {
                    new = try read.workFile(root: worktree.root, path: file.path, limit: limits.blobBytes)
                } catch BlobError.tooLarge { return .tooLarge }
                catch BlobError.binary { return .binary }
                catch BlobError.unreadable { return .unreadable }
            }
            if !explicit, file.additions == nil, let new {
                // 未追跡には numstat がない。末尾の改行は次の行に数えない。
                let lines = new.count { $0 == 10 } + (new.isEmpty || new.last == 10 ? 0 : 1)
                if lines > 5_000 { return .deferred }
            }
            return .text(old: old.map { String(decoding: $0, as: UTF8.self) },
                         new: new.map { String(decoding: $0, as: UTF8.self) })
        }
    }
}

private enum BlobError: Error { case binary, unreadable, tooLarge }

extension GitViewReader {
    // 差分とエディターで同じ fd の開き方を使う。パスを事前に検査してから開き直すと、
    // その間に途中のフォルダがリンクへ変わった場合に作業ツリー外を読んでしまう。
    static func openWorkFile(root: URL, path: String) throws -> FileHandle {
        // 区切りに結合文字が続いても、openat と同じバイト単位で相対パスを確かめる。
        guard !path.utf8.contains(0), !path.utf8.split(separator: 47, omittingEmptySubsequences: false).contains(where: {
            $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8)
        }) else { throw GitViewError.invalidOutput }
        // macOS の /var などルートより上のリンクは許す。
        let directory = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        let fd = openat(directory, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

private extension GitViewRead {
    func blobs(_ ids: [String], limit: Int) throws -> [String: Data] {
        guard !ids.isEmpty else { return [:] }
        guard ids.allSatisfy(Self.isHash) else { throw GitViewError.invalidOutput }
        let input = Data((ids.joined(separator: "\n") + "\n").utf8)
        // 大きな blob をメモリに載せる前に型とサイズを調べる。パスを stdin に渡さないので改行も扱える。
        let headers = try Self.records(git(["cat-file", "--batch-check"], input: input), separator: 10)
        guard headers.count == ids.count else { throw GitViewError.invalidOutput }
        var sizes: [Int] = []
        for (id, header) in zip(ids, headers) {
            let parts = header.split(separator: 32)
            guard parts.count == 3, parts[0].elementsEqual(id.utf8),
                  let size = Int(String(decoding: parts[2], as: UTF8.self)), size >= 0 else { throw GitViewError.invalidOutput }
            guard parts[1].elementsEqual("blob".utf8) else { throw BlobError.binary }
            guard size <= limit else { throw BlobError.tooLarge }
            sizes.append(size)
        }
        var data = try git(["cat-file", "--batch"], input: input)
        var result: [String: Data] = [:]
        for (i, id) in ids.enumerated() {
            guard let end = data.firstIndex(of: 10), data[..<end] == headers[i] else { throw GitViewError.invalidOutput }
            data = data[(end + 1)...]
            let size = sizes[i]
            guard data.count > size, data[data.startIndex + size] == 10 else { throw GitViewError.invalidOutput }
            result[id] = data.prefix(size)
            data = data.dropFirst(size + 1)
        }
        guard data.isEmpty else { throw GitViewError.invalidOutput }
        return result
    }

    func workFile(root: URL, path: String, limit: Int) throws -> Data {
        guard let handle = try? GitViewReader.openWorkFile(root: root, path: path) else { throw BlobError.unreadable }
        defer { try? handle.close() }
        // FIFO に差し替わった場合も open で待たず、開いた fd が通常ファイルかを調べる。
        let fd = handle.fileDescriptor
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw BlobError.unreadable }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        // 読み込み中に伸びた場合も上限 + 1 まで。切れた本文を完全な変更として渡さない。
        let maxRead = info.st_size > limit ? min(8_000, limit + 1) : limit + 1
        while bytes.count < maxRead {
            try check()
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, min($0.count, maxRead - bytes.count)) }
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { throw BlobError.unreadable }
            if n == 0 { break }
            bytes.append(contentsOf: buffer.prefix(n))
        }
        if bytes.prefix(8_000).contains(0) { throw BlobError.binary }
        guard info.st_size <= limit, bytes.count <= limit else { throw BlobError.tooLarge }
        guard bytes.count == info.st_size else { throw BlobError.unreadable }
        return bytes
    }
}
