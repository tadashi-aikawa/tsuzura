import Foundation
import Testing
@testable import TsuzuraCore

// 日本語と絵文字を含む行で、バイト位置とAppKitのUTF-16位置を区別する。
private let record = #"{"type":"match","data":{"path":{"text":"./sub/例.txt"},"lines":{"text":"  🐦 ねこ ねこ  \r\n"},"line_number":7,"absolute_offset":20,"submatches":[{"start":7,"end":13},{"start":14,"end":20}]}}"#

@Test func grepMatchUsesRipgrepBytePositions() throws {
    let root = URL(filePath: "/tmp")
    let match = try #require(GrepMatch.parse(Data(record.utf8), directory: root))
    #expect(match.line == 7 && match.offset == 27)
    #expect(match.candidate.path == "/tmp/sub/例.txt")
    #expect(match.candidate.displayPath == "sub/例.txt:7  🐦 ねこ ねこ")
    let display = match.candidate.displayPath as NSString
    #expect(match.candidate.matches.map(display.substring(with:)) == ["ねこ", "ねこ"])
    let partialScalar = record.replacingOccurrences(of: #""start":7,"end":13"#, with: #""start":3,"end":4"#)
    let partial = try #require(GrepMatch.parse(Data(partialScalar.utf8), directory: root))
    #expect(partial.offset == 22)
    #expect(partial.candidate.matches.map(display.substring(with:)).first == "🐦")
    let invalid = record.replacingOccurrences(of: #""text":"  🐦 ねこ ねこ  \r\n""#, with: #""bytes":"/wo=""#)
    #expect(GrepMatch.parse(Data(invalid.utf8), directory: root) == nil)

    let long = record.replacingOccurrences(of: "  🐦 ", with: String(repeating: "鳥", count: 1000))
        .replacingOccurrences(of: #""start":7,"end":13"#, with: #""start":3000,"end":3006"#)
        .replacingOccurrences(of: #""start":14,"end":20"#, with: #""start":3007,"end":3013"#)
    let cropped = try #require(GrepMatch.parse(Data(long.utf8), directory: root))
    #expect(cropped.candidate.displayPath.utf8.count < 600)
    #expect(cropped.candidate.matches.map((cropped.candidate.displayPath as NSString).substring(with:)) == ["ねこ", "ねこ"])
}

@Test func grepPreviewAndEditorUseTheSamePositionAfterBOMAndCRLF() async throws {
    try await withWorkspace { root, fs, _ in
        let url = root.appending(component: "bom.txt")
        let prefix = "\u{feff}一行目\r\n日本語🐦 "
        let data = Data((prefix + "match\r\n").utf8)
        try data.write(to: url)
        let file = try fs.readEditorFile(url)
        let preview = try fs.readGrepPreview(url, offset: prefix.utf8.count)
        let expected = ("一行目\n日本語🐦 " as NSString).length
        #expect(file.editorOffset(forFileOffset: prefix.utf8.count) == expected)
        #expect(preview.matchPosition == expected)
        #expect((preview.text as NSString).substring(with: try #require(preview.highlightedLine)) == "日本語🐦 match\n")
        #expect(preview.size == data.count)
        let modified = try #require(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let previewDate = try #require(preview.modificationDate)
        #expect(abs(modified.timeIntervalSince(previewDate)) < 0.000001)
        let start = try fs.readGrepPreview(url, offset: 0)
        #expect(start.matchPosition == file.editorOffset(forFileOffset: 0))
        #expect(start.text == preview.text)
    }
}

@Test func grepCommandUsesConfiguredHomeAndFixedSearchOrder() async throws {
    try await withWorkspace { root, _, _ in
        let file = root.appending(component: "config.toml")
        try Data("[grep]\ncommand = '~/my rg'\n[hotkey]\nglobal = 'ctrl+f'".utf8).write(to: file)
        let config = try TsuzuraConfig.load(from: file, home: root)
        #expect(config.globalHotKey != nil)
        #expect(config.grepCommand == root.path + "/my rg")
        var visited: [String] = []
        let missing = GrepSearch.executable(command: config.grepCommand, home: root) { visited.append($0); return false }
        #expect(missing == nil)
        #expect(visited == [root.path + "/my rg", root.path + "/.local/share/mise/shims/rg", "/opt/homebrew/bin/rg",
                            "/usr/local/bin/rg", root.path + "/.cargo/bin/rg"])
        #expect(GrepSearch.executable(command: config.grepCommand, home: root) { _ in true }?.path == config.grepCommand)
        try Data("[grep]\ncommand = 42\n[hotkey]\nglobal = 'ctrl+f'".utf8).write(to: file)
        let badGrep = try TsuzuraConfig.load(from: file, home: root)
        #expect(badGrep.grepCommand == nil && badGrep.globalHotKey != nil && badGrep.errors.count == 1)
        try Data("[grep]\ncommand = '~/my rg'\n[hotkey]\nglobal = false".utf8).write(to: file)
        let badHotKey = try TsuzuraConfig.load(from: file, home: root)
        #expect(badHotKey.grepCommand == config.grepCommand && badHotKey.globalHotKey == nil)
        #expect(badHotKey.errors == [.invalidGlobalHotKey])
    }
}

@Test(arguments: ["count", "bytes", "time", "error", "partial", "unreadable", "args"])
func grepStopsAtLimitsAndPassesTheQueryAsOneArgument(_ scenario: String) async throws {
    try await withWorkspace { root, _, _ in
        let tool = root.appending(component: "fake rg")
        var search = GrepSearch()
        let script: String
        let expected: String
        let query = "-x ' $HOME"
        switch scenario {
        case "count":
            search.matchLimit = 1
            script = "printf '%s\\n' '" + record + "'"
            expected = "件数上限で打ち切り　1 件"
        case "bytes":
            search.byteLimit = 10
            script = "printf '%s' '1234567890'"
            expected = "出力上限で打ち切り　0 件"
        case "time":
            search.timeLimit = .milliseconds(70)
            script = "exec /bin/sleep 3"
            expected = "時間上限で打ち切り　0 件"
        case "partial":
            let earlier = record.replacingOccurrences(of: #""line_number":7"#, with: #""line_number":2"#)
            let other = record.replacingOccurrences(of: "sub/例.txt", with: "a.txt")
            script = "printf '%s\\n' '" + [record, earlier, other].joined(separator: "' '") + "'\necho error >&2\nexit 2"
            expected = "3 件（一部を読み取れませんでした）"
        case "unreadable":
            script = "exit 2"
            expected = "0 件（一部を読み取れませんでした）"
        case "error":
            script = "printf 'regex parse error:\\nerror: unclosed group\\n' >&2\nexit 2"
            expected = "ripgrep: error: unclosed group"
        default:
            script = #"for arg do printf '%s\n' "$arg"; done > args"#
            expected = "0 件"
        }
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        var last: GrepSearch.Snapshot?
        for await snapshot in search.search(query, in: root, executable: tool, hidden: true) { last = snapshot }
        #expect(last?.status == expected)
        if scenario == "partial" {
            #expect(last?.matches.map(\.line) == [7, 2, 7])
            #expect(last?.matches.first?.candidate.path == root.appending(component: "a.txt").path)
        }
        if scenario == "args" {
            let args = try String(contentsOf: root.appending(component: "args"), encoding: .utf8).components(separatedBy: "\n")
            #expect(args.contains("--no-messages") && !args.contains("--sort"))
            #expect(Array(args.suffix(5)) == ["--hidden", "--", query, ".", ""])
        }
    }
}
