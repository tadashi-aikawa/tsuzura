import Darwin
import Foundation

struct GitDescendantListing: Sendable {
    enum End: Equatable {
        case finished, unavailable, timedOut, outputLimit, stopped
    }

    struct Request {
        let directory: URL
        let deadline: ContinuousClock.Instant
        var onlyWorktreeRoot = false
    }

    static let outputLimit = 32 * 1024 * 1024
    typealias Reader = @Sendable (Request, @Sendable () -> Bool, inout Int, (Data) -> Bool) -> End

    let read: Reader

    init(read: @escaping Reader) { self.read = read }

    init(configurationHome: URL? = nil) {
        read = { request, isCancelled, remainingBytes, visit in
            Self.list(request, configurationHome: configurationHome, isCancelled: isCancelled,
                      remainingBytes: &remainingBytes, visit: visit)
        }
    }

    static func executable() -> URL? {
        for path in [
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        ] {
            // /usr/bin/git は開発ツールが無いとインストールのダイアログを開く。
            let url = URL(filePath: path).resolvingSymlinksInPath()
            if url.path != "/usr/bin/git", FileManager.default.isExecutableFile(atPath: url.path),
               (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return url
            }
        }
        return nil
    }

    private static func list(_ request: Request, configurationHome: URL?, isCancelled: @Sendable () -> Bool,
                             remainingBytes: inout Int, visit: (Data) -> Bool) -> End {
        guard remainingBytes > 0 else { return .outputLimit }
        let directory = request.directory
        guard !isCancelled(), let worktree = worktree(containing: directory, onlyRoot: request.onlyWorktreeRoot,
                                                       isCancelled: isCancelled),
              let executable = executable() else { return .unavailable }
        let process = Process()
        let pipe = Pipe()
        let output = pipe.fileHandleForReading
        process.executableURL = executable
        process.currentDirectoryURL = directory
        process.arguments = [
            "--no-pager", "--no-optional-locks",
            "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false",
            "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ".",
        ]
        // リポジトリや外部コマンドの検索先を環境から差し替えさせない。部分クローンの追加取得も止める。
        var environment = ProcessInfo.processInfo.environment.filter { ["HOME", "XDG_CONFIG_HOME", "TMPDIR"].contains($0.key) }
        if let configurationHome {
            environment["HOME"] = configurationHome.path
            environment["XDG_CONFIG_HOME"] = configurationHome.appending(component: ".config").path
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
            environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        }
        environment["PATH"] = "/usr/bin:/bin"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_ALLOW_PROTOCOL"] = ""
        // worktreeを現在のフォルダの祖先に固定し、core.worktreeによる別の場所の列挙を防ぐ。
        environment["GIT_WORK_TREE"] = worktree.path
        environment["GIT_DIR"] = worktree.appending(component: ".git").path
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        do { try process.run() } catch { return .unavailable }
        defer {
            if process.isRunning { process.terminate() }
            try? output.close()
        }

        let clock = ContinuousClock()
        var readDeadline = request.deadline
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while !isCancelled(), clock.now < readDeadline {
            // パイプを直接待つと、応答しないGitの停止とタイムアウトを検知できない。
            let ready = poll(&descriptor, 1, 50)
            if ready < 0 {
                if errno == EINTR { continue }
                return .unavailable
            }
            if ready == 0 { continue }
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor.fd, $0.baseAddress, min($0.count, remainingBytes))
            }
            if count < 0 {
                if errno == EINTR { continue }
                return .unavailable
            }
            if count == 0 {
                while process.isRunning, !isCancelled(), clock.now < readDeadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                guard !isCancelled() else { return .stopped }
                if process.isRunning { return .timedOut }
                return process.terminationStatus == 0 ? .finished : .unavailable
            }
            remainingBytes -= count
            pending.append(contentsOf: buffer.prefix(count))
            if let end = pending.lastIndex(of: 0) {
                let next = pending.index(after: end)
                let beforeVisit = clock.now
                guard visit(pending[..<next]) else { return .stopped }
                // 受け取ったパスの種類を読む時間は、Gitの応答待ちと分ける。
                readDeadline = readDeadline.advanced(by: beforeVisit.duration(to: clock.now))
                pending = Data(pending[next...])
            }
            if remainingBytes == 0 { return .outputLimit }
        }
        return isCancelled() ? .stopped : .timedOut
    }

    static func hasWorktreeMarker(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appending(component: ".git").path)
    }

    private static func worktree(containing directory: URL, onlyRoot: Bool, isCancelled: () -> Bool) -> URL? {
        var ancestor = directory.resolvingSymlinksInPath()
        if onlyRoot { return hasWorktreeMarker(ancestor) ? ancestor : nil }
        var info = stat()
        guard !isCancelled(), stat(ancestor.path, &info) == 0 else { return nil }
        let device = info.st_dev
        while !isCancelled() {
            if hasWorktreeMarker(ancestor) { return ancestor }
            if ancestor.path == "/" { return nil }
            ancestor.deleteLastPathComponent()
            guard stat(ancestor.path, &info) == 0, info.st_dev == device else { return nil }
        }
        return nil
    }
}

// Git は階層をまたいでパスを返す。元の出力と各パスの位置だけを保持し、
// フォルダを開く順番が来たときに直下の候補を取り出す。
struct GitDescendantPaths {
    struct Folder {
        fileprivate let indices: Range<Int>
        fileprivate let prefixLength: Int
    }

    private let data: Data
    private let paths: [Range<UInt32>]

    var root: Folder { Folder(indices: paths.indices, prefixLength: 0) }

    init(_ data: Data, while shouldContinue: () -> Bool) {
        var paths: [Range<UInt32>] = []
        var start = data.startIndex
        while shouldContinue(), let end = data[start...].firstIndex(of: 0) {
            let bytes = data[start..<end]
            let range = UInt32(start)..<UInt32(end)
            start = end + 1
            guard let components = Self.components(of: bytes) else { continue }
            let nameBytes = components.reduce(0) { $0 + $1.utf8.count }
            let separatorCount = bytes.last == 0x2F ? components.count : components.count - 1
            if bytes.count == nameBytes + separatorCount { paths.append(range) }
        }
        // 区切りの "/" を名前に使えるバイトより前に置くと、同じ子に属するパスが連続する。
        if shouldContinue() {
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var comparisons = 0
                try? paths.sort {
                    comparisons += 1
                    if comparisons % 1024 == 0, !shouldContinue() { throw CancellationError() }
                    return bytes[Int($0.lowerBound)..<Int($0.upperBound)].lexicographicallyPrecedes(
                        bytes[Int($1.lowerBound)..<Int($1.upperBound)], by: { lhs, rhs in
                            (lhs == 0x2F ? 0 : lhs) < (rhs == 0x2F ? 0 : rhs)
                        })
                }
            }
        }
        self.data = data
        self.paths = paths
    }

    static func components(of bytes: Data) -> [String]? {
        guard bytes.first != 0x2F, let path = String(bytes: bytes, encoding: .utf8) else { return nil }
        let components = pathComponents(of: path)
        guard !components.isEmpty,
              !components.contains(where: { $0 == "." || $0 == ".." || $0.lowercased() == ".git" }) else { return nil }
        return components
    }

    func enumerateChildren(of folder: Folder, while shouldContinue: () -> Bool,
                           visit: (String, Bool, Folder?) -> Void) {
        var index = folder.indices.lowerBound
        while index < folder.indices.upperBound, shouldContinue() {
            let start = Int(paths[index].lowerBound) + folder.prefixLength
            let end = Int(paths[index].upperBound)
            let nameBytes = data[start..<(data[start..<end].firstIndex(of: 0x2F) ?? end)]
            var inferredDirectory = false
            var firstDescendant: Int?
            while index < folder.indices.upperBound, shouldContinue() {
                let path = paths[index]
                let nameStart = Int(path.lowerBound) + folder.prefixLength
                let nameEnd = nameStart + nameBytes.count
                let pathEnd = Int(path.upperBound)
                guard nameEnd <= pathEnd, data[nameStart..<nameEnd] == nameBytes,
                      nameEnd == pathEnd || data[nameEnd] == 0x2F else { break }
                if nameEnd < pathEnd { inferredDirectory = true }
                if nameEnd + 1 < pathEnd, firstDescendant == nil { firstDescendant = index }
                index += 1
            }
            guard shouldContinue() else { return }
            let children = firstDescendant.map {
                Folder(indices: $0..<index, prefixLength: folder.prefixLength + nameBytes.count + 1)
            }
            visit(String(decoding: nameBytes, as: UTF8.self), inferredDirectory, children)
        }
    }
}
