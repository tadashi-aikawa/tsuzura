import Darwin
import Foundation

struct GitDescendantListing: Sendable {
    enum End: Equatable {
        case finished, unavailable, outputLimit, stopped
    }

    typealias Reader = @Sendable (URL, ContinuousClock.Instant, @Sendable () -> Bool, (Data) -> Bool) -> End

    let read: Reader

    init(read: @escaping Reader) { self.read = read }

    init(configurationHome: URL? = nil) {
        read = { directory, deadline, isCancelled, visit in
            Self.list(in: directory, until: deadline, configurationHome: configurationHome,
                      isCancelled: isCancelled, visit: visit)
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

    private static func list(in directory: URL, until deadline: ContinuousClock.Instant, configurationHome: URL?,
                             isCancelled: @Sendable () -> Bool, visit: (Data) -> Bool) -> End {
        guard !isCancelled(), let worktree = worktree(containing: directory, isCancelled: isCancelled),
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
        let byteLimit = 32 * 1024 * 1024
        var readDeadline = deadline
        var byteCount = 0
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
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor.fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return .unavailable
            }
            if count == 0 {
                while process.isRunning, !isCancelled(), clock.now < readDeadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                guard !isCancelled(), !process.isRunning, process.terminationStatus == 0 else { return .unavailable }
                return .finished
            }
            let length = min(count, byteLimit - byteCount)
            byteCount += length
            pending.append(contentsOf: buffer.prefix(length))
            if let end = pending.lastIndex(of: 0) {
                let next = pending.index(after: end)
                let beforeVisit = clock.now
                guard visit(pending[..<next]) else { return .stopped }
                // 受け取ったパスの種類を読む時間は、Gitの応答待ちと分ける。
                readDeadline = readDeadline.advanced(by: beforeVisit.duration(to: clock.now))
                pending = Data(pending[next...])
            }
            if byteCount == byteLimit { return .outputLimit }
        }
        return .unavailable
    }

    private static func worktree(containing directory: URL, isCancelled: () -> Bool) -> URL? {
        var ancestor = directory.resolvingSymlinksInPath()
        var info = stat()
        guard !isCancelled(), stat(ancestor.path, &info) == 0 else { return nil }
        let device = info.st_dev
        while !isCancelled() {
            if FileManager.default.fileExists(atPath: ancestor.appending(component: ".git").path) { return ancestor }
            if ancestor.path == "/" { return nil }
            ancestor.deleteLastPathComponent()
            guard stat(ancestor.path, &info) == 0, info.st_dev == device else { return nil }
        }
        return nil
    }
}
