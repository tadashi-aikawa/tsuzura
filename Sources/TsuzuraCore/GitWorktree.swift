import Darwin
import Foundation
import os

package enum GitRootDestination: Sendable, Equatable {
    case directory(URL, child: URL)
    case noWorktree, noOuterWorktree

    package static func find(from directory: URL) async -> Self {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await FileIO.run { resolve(from: directory, isCancelled: { cancelled.withLock { $0 } }) }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    static func resolve(from directory: URL, isCancelled: () -> Bool = { false }) -> Self {
        let logical = resolveAlongAncestors(from: directory, isCancelled: isCancelled)
        if case .directory = logical { return logical }
        guard !isCancelled() else { return logical }
        let resolved = directory.resolvingSymlinksInPath()
        guard !resolved.path.utf8.elementsEqual(directory.path.utf8) else { return logical }
        return resolveAlongAncestors(from: resolved, isCancelled: isCancelled)
    }

    private static func resolveAlongAncestors(from directory: URL, isCancelled: () -> Bool) -> Self {
        guard var root = GitWorktree.findRoot(containing: directory, isCancelled: isCancelled) else {
            return .noWorktree
        }
        if root == directory {
            guard let outer = GitWorktree.findRoot(containing: directory, excludingStart: true, isCancelled: isCancelled) else {
                return .noOuterWorktree
            }
            root = outer
        }
        let childName = directory.pathComponents[root.pathComponents.count]
        return .directory(root, child: root.appending(component: childName, directoryHint: .isDirectory))
    }
}

package struct GitWorktree {
    enum End: Equatable {
        case finished, unavailable, timedOut, outputLimit, stopped
        /// 0以外の終了コードで終わった。
        case failed(Int32)
    }

    enum ReadMode {
        case descendants, status
    }

    let directory: URL
    let root: URL

    var relativeDirectory: String? {
        let components = directory.pathComponents.dropFirst(root.pathComponents.count)
        guard !components.contains(where: { $0.lowercased() == ".git" }) else { return nil }
        return components.joined(separator: "/")
    }

    package static func supportsRelativePaths(in directory: URL) async -> Bool {
        (try? await GitViewReader.background { cancelled in
            Self(containing: directory, isCancelled: cancelled)?.relativeDirectory != nil
        }) ?? false
    }

    package static func relativePaths(in directory: URL, for files: [FileReference]) async -> String? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await FileIO.run {
                guard let worktree = Self(containing: directory, isCancelled: { cancelled.withLock { $0 } }),
                      let relative = worktree.relativeDirectory else { return nil }
                // 親フォルダだけリンクを解決する。選んだリンク自体は作業ツリー内の名前でコピーする。
                let prefix = relative.isEmpty ? "" : relative + "/"
                return files.map { prefix + $0.url.lastPathComponent }.joined(separator: "\n")
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// エディターで開いているファイルから配下を探すときの起点。最も内側の作業ツリーのルートを返す。
    /// 作業ツリーの外と、ルートからの列挙に出てこない無視されたファイルでは nil。
    package static func searchRoot(for file: URL, timeLimit: Duration = .seconds(1)) async -> URL? {
        let directory = file.deletingLastPathComponent()
        return try? await GitViewReader.background { cancelled -> URL? in
            guard let worktree = Self(containing: directory, isCancelled: cancelled), worktree.relativeDirectory != nil,
                  let executable = Self.executable() else { return nil }
            var remaining = 64 * 1024
            var isListed = false
            // 列挙と同じ条件で調べる。追跡済みなら .gitignore に一致していても候補に出る。
            _ = worktree.read(["--literal-pathspecs", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                               "--", file.lastPathComponent],
                              executable: executable, configurationHome: nil, mode: .descendants,
                              deadline: .now + timeLimit, isCancelled: cancelled, remainingBytes: &remaining) { _ in
                isListed = true
                return true
            }
            return isListed ? worktree.rootForNavigation(from: directory, isCancelled: cancelled) : nil
        }
    }

    /// フォルダを含む最も内側の作業ツリーのルート。Gitを起動しないので、無視されたフォルダでも返す。
    package static func root(containing directory: URL) async -> URL? {
        try? await GitViewReader.background { cancelled in
            Self(containing: directory, isCancelled: cancelled)?.rootForNavigation(from: directory, isCancelled: cancelled)
        }
    }

    // sandbox-exec は最初の Git に exec で置き換わる。子プロセスは Git 自身も含めて作らせない。
    private static let readSandbox = """
        (version 1)
        (allow default)
        (deny process-fork)
        (deny process-exec)
        (allow process-exec (literal (param "GIT_EXECUTABLE")))
        (deny network*)
        (deny file-write*)
        (allow file-write* (literal "/dev/null"))
        """

    init?(containing directory: URL, onlyRoot: Bool = false, isCancelled: () -> Bool) {
        guard !isCancelled() else { return nil }
        let resolved = directory.resolvingSymlinksInPath()
        guard let root = Self.findRoot(containing: resolved, onlyRoot: onlyRoot, isCancelled: isCancelled) else { return nil }
        self.directory = resolved
        self.root = root
    }

    func rootForNavigation(from logicalDirectory: URL, isCancelled: () -> Bool) -> URL {
        // リンク元は別の作業ツリーかもしれない。リンク先で決めたルートを指す場合だけ元のパスを使う。
        if logicalDirectory.path.utf8.elementsEqual(directory.path.utf8) { return root }
        if directory == root { return logicalDirectory }
        var ancestor = logicalDirectory
        while ancestor.path != "/", !isCancelled() {
            ancestor.deleteLastPathComponent()
            if ancestor.resolvingSymlinksInPath().path.utf8.elementsEqual(root.path.utf8) { return ancestor }
        }
        return root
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

    func read(_ arguments: [String], executable: URL, configurationHome: URL?, mode: ReadMode,
              deadline: ContinuousClock.Instant, isCancelled: () -> Bool,
              remainingBytes: inout Int, receiveError: ((ArraySlice<UInt8>) -> Void)? = nil,
              didStart: ((pid_t) -> Void)? = nil,
              visit: (Data) -> Bool) -> End {
        var pending = Data()
        let end = run(arguments, executable: executable, configurationHome: configurationHome, mode: mode,
                      deadline: deadline, isCancelled: isCancelled, remainingBytes: &remainingBytes,
                      receiveError: receiveError, didStart: didStart) { bytes, deadline in
            pending.append(contentsOf: bytes)
            guard let last = bytes.lastIndex(of: 0) else { return true }
            let next = pending.endIndex - bytes.distance(from: last + 1, to: bytes.endIndex)
            let beforeVisit = ContinuousClock.now
            guard visit(pending[..<next]) else { return false }
            // パスの種類を読む時間を応答待ちから除くのは、一覧を逐次処理するときだけ。
            deadline += beforeVisit.duration(to: .now)
            pending = Data(pending[next...])
            return true
        }
        return end == .finished && !pending.isEmpty ? .unavailable : end
    }

    // cat-file の本文には NUL も含まれる。レコードの境界は呼び出し側だけが解釈する。
    func run(_ arguments: [String], input: Data = Data(), executable: URL, configurationHome: URL?, mode: ReadMode,
             deadline: ContinuousClock.Instant, isCancelled: () -> Bool, remainingBytes: inout Int,
             receiveError: ((ArraySlice<UInt8>) -> Void)? = nil, didStart: ((pid_t) -> Void)? = nil,
             receive: (ArraySlice<UInt8>, inout ContinuousClock.Instant) -> Bool) -> End {
        guard remainingBytes > 0 else { return .outputLimit }
        guard !isCancelled() else { return .stopped }
        let clock = ContinuousClock()
        guard clock.now < deadline else { return .timedOut }
        let process = Process()
        let pipe = Pipe()
        let output = pipe.fileHandleForReading
        let errorPipe = receiveError.map { _ in Pipe() }
        let errorOutput = errorPipe?.fileHandleForReading
        process.currentDirectoryURL = mode == .status ? root : directory
        var options = [
            "--no-pager", "--no-optional-locks",
            "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false",
        ]
        if mode == .status {
            options += ["-c", "core.worktree=\(root.path)", "-c", "status.submoduleSummary=false"]
        }
        process.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "GIT_EXECUTABLE=\(executable.path)", "-p", Self.readSandbox,
                             executable.path] + options + arguments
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
        environment["GIT_DIR"] = root.appending(component: ".git").path
        if mode == .descendants { environment["GIT_WORK_TREE"] = root.path }
        if receiveError != nil { environment["LC_ALL"] = "C" }
        process.environment = environment
        let inputPipe = input.isEmpty ? nil : Pipe()
        let writer = inputPipe?.fileHandleForWriting
        if let fd = writer?.fileDescriptor {
            // Git が先に終了してもアプリへ SIGPIPE を送らない。満杯なら poll に戻って出力を読む。
            guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                return .unavailable
            }
        }
        process.standardInput = (inputPipe as Any?) ?? FileHandle.nullDevice
        process.standardError = (errorPipe as Any?) ?? FileHandle.nullDevice
        process.standardOutput = pipe
        do { try process.run() } catch { return .unavailable }
        defer {
            if process.isRunning {
                // キャンセルから戻る前に、次の読み込みへこのプロセスを持ち越さない。
                _ = kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            try? output.close()
            try? errorOutput?.close()
            try? writer?.close()
        }
        didStart?(process.processIdentifier)

        var readDeadline = deadline
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var descriptors = [output.fileDescriptor, errorOutput?.fileDescriptor].compactMap { $0 }.map {
            pollfd(fd: $0, events: Int16(POLLIN), revents: 0)
        }
        let inputIndex = descriptors.count
        var written = 0
        if let writer {
            descriptors.append(pollfd(fd: writer.fileDescriptor, events: Int16(POLLOUT), revents: 0))
        }
        var openPipes = descriptors.count
        while openPipes > 0, !isCancelled(), clock.now < readDeadline {
            // 両方のパイプを並行に読み、stderr が満杯でも標準出力の待ちで止まらないようにする。
            let ready = descriptors.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), 50) }
            if ready < 0 {
                if errno == EINTR { continue }
                return .unavailable
            }
            if ready == 0 { continue }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                if index == inputIndex {
                    let count = input.withUnsafeBytes { bytes in
                        Darwin.write(descriptors[index].fd, bytes.baseAddress!.advanced(by: written),
                                     min(bytes.count - written, 64 * 1024))
                    }
                    if count < 0, errno == EINTR || errno == EAGAIN { continue }
                    guard count > 0 else { return .unavailable }
                    written += count
                    if written == input.count {
                        try? writer?.close()
                        descriptors[index].fd = -1
                        openPipes -= 1
                    }
                    continue
                }
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(descriptors[index].fd, $0.baseAddress,
                                index == 0 ? min($0.count, remainingBytes) : $0.count)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    return .unavailable
                }
                if count == 0 {
                    descriptors[index].fd = -1
                    openPipes -= 1
                    continue
                }
                let bytes = buffer.prefix(count)
                if index != 0 {
                    receiveError?(bytes)
                    continue
                }
                remainingBytes -= count
                guard receive(bytes, &readDeadline) else { return .stopped }
                if remainingBytes == 0 { return .outputLimit }
            }
        }
        while openPipes == 0, process.isRunning, !isCancelled(), clock.now < readDeadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        guard !isCancelled() else { return .stopped }
        guard openPipes == 0, !process.isRunning else { return .timedOut }
        guard process.terminationReason == .exit else { return .unavailable }
        if process.terminationStatus != 0 { return receiveError == nil ? .unavailable : .failed(process.terminationStatus) }
        return .finished
    }

    package static func hasWorktreeMarker(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appending(component: ".git").path)
    }

    fileprivate static func findRoot(containing directory: URL, onlyRoot: Bool = false,
                                     excludingStart: Bool = false, isCancelled: () -> Bool) -> URL? {
        var ancestor = directory
        if onlyRoot { return hasWorktreeMarker(ancestor) ? ancestor : nil }
        var info = stat()
        guard !isCancelled(), stat(ancestor.path, &info) == 0 else { return nil }
        let device = info.st_dev
        while !isCancelled() {
            if (!excludingStart || ancestor != directory), hasWorktreeMarker(ancestor) { return ancestor }
            if ancestor.path == "/" { return nil }
            ancestor.deleteLastPathComponent()
            guard stat(ancestor.path, &info) == 0, info.st_dev == device else { return nil }
        }
        return nil
    }
}
