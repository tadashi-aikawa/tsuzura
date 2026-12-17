import Foundation

struct EditorComment {
    private let start: String
    private let end: String
    private let protectedPrefixes: [String]
    private let forbidden: [String]

    private init(_ start: String, _ end: String = "", protecting prefixes: [String] = [], forbidden: [String] = []) {
        self.start = start
        self.end = end
        protectedPrefixes = prefixes
        self.forbidden = forbidden
    }

    init?(_ language: PreviewLanguage) {
        switch language.grammar {
        case "swift", "javascript", "typescript", "jsx", "tsx", "jsonc", "rust", "go", "kotlin", "java",
             "c", "cpp", "objective-c", "objective-cpp", "scss", "proto", "dart":
            self.init("//", protecting: ["///", "//!"])
        case "yaml", "toml", "shellscript", "python", "ruby", "perl", "just", "graphql", "hcl", "terraform",
             "make", "properties", "docker", "gitignore", "gitattributes", "dotenv":
            self.init("#", protecting: ["#!"])
        case "ini":
            self.init(language.kind == "INI" || language.kind == "PLSプレイリスト" ? ";" : "#")
        case "sql": self.init("--")
        case "lua": self.init("--", protecting: ["---", "--["])
        case "markdown", "html": self.init("<!--", "-->", forbidden: ["--!>"])
        case "xml": self.init("<!--", "-->", forbidden: ["--"])
        case "css": self.init("/*", "*/")
        default: return nil
        }
    }

    enum Failure: Error {
        case collision, tooLarge

        var message: String {
            switch self {
            case .collision: "コメント記号が重なるため変更できません"
            case .tooLarge: "コメントを付けると本文が1 MiBを超えます"
            }
        }
    }

    func toggle(in buffer: EditorBuffer, rows: ClosedRange<Int>) throws(Failure) -> (range: Range<Int>, text: String)? {
        var indent: String?
        var remove = true
        var count = 0
        for row in rows {
            let first = buffer.firstNonblank(row)
            guard first < buffer.lineEnd(row) else { continue }
            count += 1
            let prefix = buffer.slice(buffer.starts[row]..<first)
            indent = indent?.commonPrefix(with: prefix) ?? prefix
            if remove, uncommented(buffer.slice(first..<buffer.lineEnd(row))) == nil { remove = false }
        }
        guard let indent else { return nil }
        let left = start + " ", right = end.isEmpty ? "" : " " + end
        if !remove, count * (left.utf8.count + right.utf8.count) > EditorFile.limit - (buffer.string as String).utf8.count {
            throw .tooLarge
        }

        // 全行を組み立ててから1回で置換する。空白行は段落の区切りとして残す。
        var result = ""
        for row in rows {
            if row != rows.lowerBound { result += "\n" }
            let begin = buffer.starts[row], first = buffer.firstNonblank(row), limit = buffer.lineEnd(row)
            if first == limit {
                result += buffer.slice(begin..<limit)
            } else if remove {
                guard let body = uncommented(buffer.slice(first..<limit)) else { throw .collision }
                if !body.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    result += buffer.slice(begin..<first) + body
                }
            } else {
                let body = buffer.slice((begin + indent.utf16.count)..<limit)
                if conflicts(with: body) { throw .collision }
                result += indent + left + body + right
            }
        }
        return (buffer.starts[rows.lowerBound]..<buffer.lineEnd(rows.upperBound), result)
    }

    private func conflicts(with body: String) -> Bool {
        guard !end.isEmpty else { return false }
        return body.contains(start) || body.contains(end) || forbidden.contains { body.contains($0) }
    }

    private func uncommented(_ line: String) -> String? {
        guard line.hasPrefix(start), !protectedPrefixes.contains(where: { line.hasPrefix($0) }) else { return nil }
        // 記号の隣のスペースだけを外し、元のインデントと行末の空白は保つ。
        var body = line.utf8.dropFirst(start.utf8.count)
        if body.first == 32 { body = body.dropFirst() }
        if end.isEmpty { return String(decoding: body, as: UTF8.self) }
        let tail = body.endIndex
        while body.last == 32 || body.last == 9 { body = body.dropLast() }
        let trailing = line.utf8[body.endIndex..<tail]
        guard body.suffix(end.utf8.count).elementsEqual(end.utf8) else { return nil }
        body = body.dropLast(end.utf8.count)
        if body.last == 32 { body = body.dropLast() }
        let content = String(decoding: body, as: UTF8.self)
        guard !conflicts(with: content) else { return nil }
        return content + String(decoding: trailing, as: UTF8.self)
    }
}
