import Darwin
import Foundation

package struct GrepMatch: Sendable {
    package let candidate: PathCandidate
    package let line: Int
    /// 元ファイルの先頭から、最初に一致したバイトまで。
    package let offset: Int

    private struct Record: Decodable {
        struct MatchData: Decodable {
            struct Value: Decodable { let text: String? }
            struct Span: Decodable { let start: Int; let end: Int }
            let path: Value
            let lines: Value
            let line_number: Int
            let absolute_offset: Int
            let submatches: [Span]
        }
        let type: String
        let data: MatchData
    }

    static func parse(_ json: Data, directory: URL) -> Self? {
        guard let record = try? JSONDecoder().decode(Record.self, from: json), record.type == "match" else { return nil }
        let data = record.data
        guard var path = data.path.text, let line = data.lines.text, let first = data.submatches.first,
              data.line_number > 0, data.absolute_offset >= 0, first.start >= 0,
              first.start <= line.utf8.count, data.absolute_offset <= Int.max - first.start else { return nil }
        if path.utf8.starts(with: [0x2e, 0x2f]) { path = String(decoding: path.utf8.dropFirst(2), as: UTF8.self) }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.utf8.contains(0),
              !pathComponents(of: path).contains(where: { $0 == ".." || $0 == ".git" }) else { return nil }
        let bytes = Data(line.utf8)
        // バイト単位の正規表現がUTF-8の途中に一致しても、対応する文字全体を強調する。
        func scalarStart(_ index: Int) -> Int {
            var result = index
            while result > 0 && result < bytes.count && bytes[result] & 0xc0 == 0x80 { result -= 1 }
            return result
        }
        let firstByte = scalarStart(first.start)
        // 長い行の後半に一致しても、最初の一致を含む部分を表示する。
        let lower = bytes.count <= 512 ? 0 : scalarStart(max(0, firstByte - 80))
        let upper = scalarStart(min(bytes.count, lower + 512))
        let excerpt = String(decoding: bytes[lower..<upper], as: UTF8.self) as NSString
        let content = CharacterSet.whitespacesAndNewlines.inverted
        let start = excerpt.rangeOfCharacter(from: content)
        let end = excerpt.rangeOfCharacter(from: content, options: .backwards)
        let visible = start.location == NSNotFound ? NSRange(location: 0, length: 0)
            : NSRange(location: start.location, length: NSMaxRange(end) - start.location)
        func singleLine(_ string: String) -> String {
            // 改行文字は同じUTF-16長の空白にして強調位置を保つ。
            string.components(separatedBy: .newlines).joined(separator: " ")
        }
        let prefix = singleLine(path) + ":\(data.line_number)  " + (lower > 0 ? "…" : "")
        let body = singleLine(excerpt.substring(with: visible))
        let display = prefix + body + (upper < bytes.count ? "…" : "")
        var ranges: [NSRange] = []
        for span in data.submatches {
            guard span.start < upper, span.end > lower, span.start < span.end else { continue }
            let lo = scalarStart(max(lower, span.start))
            var hi = min(upper, span.end)
            while hi < upper && bytes[hi] & 0xc0 == 0x80 { hi += 1 }
            let index = String(decoding: bytes[lower..<lo], as: UTF8.self).utf16.count
            let length = String(decoding: bytes[lo..<hi], as: UTF8.self).utf16.count
            let range = NSIntersectionRange(NSRange(location: index, length: length), visible)
            if range.length > 0 {
                ranges.append(NSRange(location: prefix.utf16.count + range.location - visible.location, length: range.length))
            }
        }
        let url = directory.appending(path: path, directoryHint: .notDirectory)
        return Self(candidate: PathCandidate(path: url.path, displayPath: display, matches: ranges, modificationDate: nil,
                                             isDirectory: false), line: data.line_number, offset: data.absolute_offset + firstByte)
    }
}

package struct GrepSearch: Sendable {
    package struct Snapshot: Sendable {
        package let matches: [GrepMatch]
        package let status: String
    }

    var matchLimit = 1000
    var byteLimit = 32 * 1024 * 1024
    var timeLimit: Duration = .seconds(15)
    package init() {}

    package static func executable(command: String?, home: URL, isExecutable: (String) -> Bool = { path in
        var directory: ObjCBool = false
        let fm = FileManager.default
        return fm.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue && fm.isExecutableFile(atPath: path)
    }) -> URL? {
        let paths: [String?] = [command, home.appending(path: ".local/share/mise/shims/rg").path, "/opt/homebrew/bin/rg",
                     "/usr/local/bin/rg", home.appending(path: ".cargo/bin/rg").path]
        // miseは起動名でツールを選ぶため、shimのシンボリックリンクを解決しない。
        return paths.compactMap { $0 }.first(where: isExecutable).map { URL(filePath: $0) }
    }

    package func search(_ query: String, in directory: URL, executable: URL, hidden: Bool) -> AsyncStream<Snapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                run(query, in: directory, executable: executable, hidden: hidden) { continuation.yield($0) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ query: String, in directory: URL, executable: URL, hidden: Bool, publish: (Snapshot) -> Void) {
        guard !query.isEmpty, !Task.isCancelled else { return }
        guard !query.utf8.contains(0) else { publish(.init(matches: [], status: "検索語にNULを指定できません")); return }
        guard !directory.resolvingSymlinksInPath().pathComponents.contains(".git") else {
            publish(.init(matches: [], status: "0 件"))
            return
        }
        let process = Process(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = executable
        process.currentDirectoryURL = directory
        process.arguments = ["--no-config", "--json", "--line-buffered", "--no-messages", "--smart-case",
                             "--no-require-git", "--encoding", "none", "--glob", "!.git"]
            + (hidden ? ["--hidden"] : []) + ["--", query, "."]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        do { try process.run() } catch {
            publish(.init(matches: [], status: "ripgrepを起動できません: " + error.localizedDescription))
            return
        }
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
        }
        var descriptors = [stdout, stderr].map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        let clock = ContinuousClock(), deadline = clock.now + timeLimit
        var nextUpdate = clock.now + .milliseconds(100)
        var matches: [GrepMatch] = [], published = 0
        var record = Data(), diagnostic = Data(), remaining = byteLimit
        var buffer = [UInt8](repeating: 0, count: 65536)

        var sortedMatches: [GrepMatch] {
            // 同じ検索のパスは作業フォルダまで共通。配下の名前はUTF-8バイト順で比較する。
            matches.sorted { lhs, rhs in
                let a = lhs.candidate.path.utf8, b = rhs.candidate.path.utf8
                return a.elementsEqual(b) ? lhs.line < rhs.line : a.lexicographicallyPrecedes(b)
            }
        }

        func report(_ status: String, note: String = "") {
            publish(.init(matches: sortedMatches, status: status + "\(matches.count) 件" + note))
        }

        while !Task.isCancelled {
            if clock.now >= deadline { report("時間上限で打ち切り　"); return }
            if clock.now >= nextUpdate, matches.count != published {
                report("検索中　")
                published = matches.count
                nextUpdate = clock.now + .milliseconds(100)
            }
            if descriptors.allSatisfy({ $0.fd < 0 }), !process.isRunning { break }
            let ready = poll(&descriptors, 2, 25)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { publish(.init(matches: [], status: "ripgrepの出力を読めません")); return }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = buffer.withUnsafeMutableBytes {
                    Darwin.read(descriptors[index].fd, $0.baseAddress, min($0.count, remaining))
                }
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { publish(.init(matches: [], status: "ripgrepの出力を読めません")); return }
                if count == 0 { descriptors[index].fd = -1; continue }
                remaining -= count
                if index == 1 {
                    diagnostic.append(contentsOf: buffer.prefix(min(count, 8192 - diagnostic.count)))
                } else {
                    var start = 0
                    for end in 0..<count where buffer[end] == 10 {
                        record.append(contentsOf: buffer[start..<end])
                        if let match = GrepMatch.parse(record, directory: directory) {
                            matches.append(match)
                            if matches.count >= matchLimit { report("件数上限で打ち切り　"); return }
                        }
                        if Task.isCancelled { return }
                        record.removeAll(keepingCapacity: true)
                        start = end + 1
                    }
                    record.append(contentsOf: buffer[start..<count])
                }
                if remaining == 0 { report("出力上限で打ち切り　"); return }
            }
        }
        guard !Task.isCancelled else { return }
        if process.terminationStatus == 2 && (!matches.isEmpty || diagnostic.isEmpty) {
            report("", note: "（一部を読み取れませんでした）")
        } else if process.terminationStatus > 1 {
            let reason = String(decoding: diagnostic, as: UTF8.self).split(whereSeparator: \.isNewline).last
            publish(.init(matches: sortedMatches, status: "ripgrep: " + String(reason?.prefix(240) ?? "検索に失敗しました")))
        } else { report("") }
    }
}
