import Foundation

/// 行は0始まり。削除は行ではなく境目に付く。0が先頭、行数と同じなら末尾。
package struct EditorGitDiff: Sendable, Equatable {
    package private(set) var added = IndexSet()
    package private(set) var modified = IndexSet()
    package private(set) var deleted = IndexSet()

    package struct Hunk: Sendable, Equatable {
        let old: Range<Int>
        let new: Range<Int>
        package var deletion: Int? { old.count > new.count ? new.upperBound : nil }
    }
    private var hunks: [Hunk] = []

    package func hunk(atDeletion boundary: Int) -> Hunk? {
        hunks.first { $0.deletion == boundary }
    }

    package func hunk(at row: Int, lineCount: Int, includingAdditions: Bool = false) -> Hunk? {
        // 削除は赤い三角の直下から開く。末尾の削除には直下の行がない。
        if let change = hunks.first(where: { (includingAdditions || !$0.old.isEmpty) && $0.new.contains(row) }) { return change }
        return hunk(atDeletion: row) ?? (row == lineCount - 1 ? hunk(atDeletion: lineCount) : nil)
    }

    package func jumpTarget(from row: Int, forward: Bool, lineCount: Int) -> Int? {
        // 削除だけの差分は三角の直下へ、末尾の削除は最終行へ移る。
        func start(_ hunk: Hunk) -> Int { min(hunk.new.lowerBound, lineCount - 1) }
        if forward { return hunks.first { start($0) > row }.map(start) }
        // 差分の途中から戻るときも、今いる差分は飛ばす。
        return hunks.last { start($0) < row && !$0.new.contains(row) }.map(start)
    }

    package init() {}

    // プレビューは入力が止まるまで前の本文を表示する。まだ描いていない追加行は挿入位置に寄せる。
    package func originalRow(for row: Int) -> Int {
        guard let hunk = hunks.last(where: { $0.new.lowerBound <= row }) else { return row }
        if row >= hunk.new.upperBound { return row + hunk.old.upperBound - hunk.new.upperBound }
        return hunk.old.lowerBound + min(row - hunk.new.lowerBound, hunk.old.count)
    }

    @concurrent package static func changes(from saved: String, to text: String) async -> EditorGitDiff {
        if saved == text || (saved.hasSuffix("\n") && saved.dropLast() == text) { return EditorGitDiff() }
        guard let base = try? EditorGitBase(Data(saved.utf8)) else { return EditorGitDiff() }
        return base.compareText(text, finalNewline: saved.hasSuffix("\n"))
    }

    private mutating func mark(at row: Int, oldRow: Int, removed: Int, inserted: Int) {
        if removed > 0 || inserted > 0 {
            hunks.append(Hunk(old: oldRow..<(oldRow + removed), new: row..<(row + inserted)))
        }
        let changed = min(removed, inserted)
        modified.insert(integersIn: row..<(row + changed))
        added.insert(integersIn: (row + changed)..<(row + inserted))
        if removed > inserted { deleted.insert(row + inserted) }
    }

    mutating func compare(_ old: ArraySlice<Int>, _ new: ArraySlice<Int>) {
        guard !Task.isCancelled else { return }
        var a = old, b = new
        while let line = a.first, line == b.first { a.removeFirst(); b.removeFirst() }
        while let line = a.last, line == b.last { a.removeLast(); b.removeLast() }
        guard !a.isEmpty, !b.isEmpty else {
            mark(at: b.startIndex, oldRow: a.startIndex, removed: a.count, inserted: b.count)
            return
        }

        // 大きな区間は両方に一度だけ現れる行を優先する。空行や閉じ括弧を
        // 中央からの距離だけで対応付けると、挿入位置から遠くにも差分が出る。
        if a.count + b.count > 2048 {
            let split = a.count >= b.count ? Self.anchor(a, b) : Self.anchor(b, a).map { ($1, $0) }
            guard let (i, j) = split else {
                mark(at: b.startIndex, oldRow: a.startIndex, removed: a.count, inserted: b.count)
                return
            }
            compare(a[..<i], b[..<j])
            compare(a[(i + 1)...], b[(j + 1)...])
            return
        }

        // 削除は旧本文、挿入は新本文の位置。一致行までを1つの変更として扱う。
        var removals = Array(repeating: false, count: a.count)
        var insertions = Array(repeating: false, count: b.count)
        guard !Task.isCancelled else { return }
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removals[i] = true
            case .insert(let j, _, _): insertions[j] = true
            }
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let before = i, start = j
            while i < a.count, removals[i] { i += 1 }
            while j < b.count, insertions[j] { j += 1 }
            if i != before || j != start {
                mark(at: b.startIndex + start, oldRow: a.startIndex + before, removed: i - before, inserted: j - start)
            }
            i += 1
            j += 1
        }
    }

    private static func anchor(_ longer: ArraySlice<Int>, _ shorter: ArraySlice<Int>) -> (Int, Int)? {
        var positions = [Int: Int]()
        for j in shorter.indices {
            positions[shorter[j]] = positions[shorter[j]] == nil ? j : -1
        }
        var seen = Set<Int>()
        for id in longer where !seen.insert(id).inserted && positions[id] != nil {
            positions[id] = -1
        }
        let middle = longer.startIndex + longer.count / 2
        var common: Int?
        for distance in 0...longer.count / 2 {
            if Task.isCancelled { return nil }
            for i in [middle - distance, middle + distance] where longer.indices.contains(i) {
                guard let j = positions[longer[i]] else { continue }
                if j >= 0 { return (i, j) }
                if common == nil { common = i }
            }
        }
        guard let i = common, !Task.isCancelled else { return nil }

        // 繰り返しだけの区間は前後の一致が長い箇所を使う。候補を先頭と末尾の
        // 両方から探し、同じ行が何万回続いても全組み合わせは試さない。
        let matches = shorter.indices.filter { shorter[$0] == longer[i] }
        let offset = i - longer.startIndex
        let fromStart = shorter.startIndex + offset
        let fromEnd = shorter.endIndex - (longer.endIndex - i)
        var best = matches[0], length = 0
        for position in [fromStart, fromEnd] {
            guard let j = matches.min(by: { abs($0 - position) < abs($1 - position) }) else { continue }
            var left = 1, right = 1
            while i - left >= longer.startIndex, j - left >= shorter.startIndex,
                  longer[i - left] == shorter[j - left] { left += 1 }
            while i + right < longer.endIndex, j + right < shorter.endIndex,
                  longer[i + right] == shorter[j + right] { right += 1 }
            if left + right > length { best = j; length = left + right }
        }
        return (i, best)
    }
}

package struct EditorGitBase: Sendable {
    private let bytes: [UInt8]
    let existsInHead: Bool

    // 新規ファイルもガターでは全行を追加として扱う。戻すときは空のblobと区別する。
    private init() {
        bytes = []
        existsInHead = false
    }

    init(_ data: Data) throws {
        existsInHead = true
        let body = data.dropFirst(data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0)
        guard !body.contains(0), let raw = String(validating: body, as: UTF8.self) else {
            throw GitViewError.invalidOutput
        }
        bytes = Array(EditorFile.normalizedNewlines(raw).utf8)
    }

    func diff(text: String, finalNewline: Bool) -> EditorGitDiff {
        guard text.utf8.count <= EditorFile.limit else { return EditorGitDiff() }
        return compareText(text, finalNewline: finalNewline)
    }

    fileprivate func compareText(_ text: String, finalNewline: Bool) -> EditorGitDiff {
        var result = EditorGitDiff()
        var current = Array(text.utf8)
        if finalNewline { current.append(10) }
        guard current != bytes else { return result }
        // 行頭の長いログでも探索中の比較は整数同士で済ませる。
        // 最終行に改行があるかも行の一部として比べる。
        var ids = [ArraySlice<UInt8>: Int]()
        func lines(_ bytes: [UInt8]) -> [Int] {
            var rows = [Int]()
            var start = 0
            for i in bytes.indices where bytes[i] == 10 || i == bytes.count - 1 {
                if Task.isCancelled { return [] }
                let line = bytes[start...i]
                let next = ids.count
                if let id = ids[line] { rows.append(id) }
                else {
                    ids[line] = next
                    rows.append(next)
                }
                start = i + 1
            }
            return rows
        }
        let old = lines(bytes), new = lines(current)
        result.compare(old[...], new[...])
        return result
    }

    @concurrent package func changes(in text: String, finalNewline: Bool) async -> EditorGitDiff {
        diff(text: text, finalNewline: finalNewline)
    }

    package struct Preview: Sendable, Equatable {
        package let before: String
        package let after: String
    }

    // 開いた箇所だけを文字列に戻す。行末の改行の有無も表示側で区別する。
    private func body(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        var start = 0, row = 0
        for i in bytes.indices where bytes[i] == 10 {
            row += 1
            if row == range.lowerBound { start = i + 1 }
            if row == range.upperBound { return String(decoding: bytes[start...i], as: UTF8.self) }
        }
        return String(decoding: bytes[start...], as: UTF8.self)
    }

    func original(_ hunk: EditorGitDiff.Hunk) -> String { body(bytes, hunk.old) }

    @concurrent package func preview(_ hunk: EditorGitDiff.Hunk, text: String, finalNewline: Bool) async -> Preview {
        var current = Array(text.utf8)
        if finalNewline { current.append(10) }
        return Preview(before: original(hunk), after: body(current, hunk.new))
    }

    package static func load(_ file: EditorFile) async throws -> Self? {
        let reader: GitViewReader
        if let source = file.gitReader {
            reader = source
        } else {
            reader = try await GitViewReader.open(in: file.target.deletingLastPathComponent())
        }
        let path = file.target.pathComponents.dropFirst(reader.worktree.root.pathComponents.count).joined(separator: "/")
        return try await reader.read(bytes: EditorFile.limit + 65536) { read in
            if reader.expectedBranch != nil { try reader.checkTarget() }
            let literal = ["--literal-pathspecs"]
            // パスを含むHEADの式を組み立てず、通常ファイルのblobだけを読む。
            let entry: Data
            do {
                entry = try read.git(literal + ["ls-tree", "-z", "HEAD", "--", path])
            } catch GitViewError.failed {
                // HEADの取得失敗を空の比較元として扱うのは初回コミット前に限る。
                let status = try read.git(literal + ["status", "--porcelain=v2", "-z", "--branch",
                    "--no-ahead-behind", "--no-renames", "--untracked-files=all", "--", path])
                let records = try GitViewRead.records(status)
                guard records.contains(Data("# branch.oid (initial)".utf8)),
                      records.contains(where: { $0.first != 35 }) else { return nil }
                return Self()
            }
            if entry.isEmpty {
                let data = try read.git(literal + ["status", "--porcelain=v1", "-z", "--no-renames",
                                                   "--untracked-files=all", "--", path])
                let records = try GitViewRead.records(data)
                guard records.count == 1 else { return nil }
                return Self()
            }
            let records = try GitViewRead.records(entry)
            guard records.count == 1, let record = records.first, let tab = record.firstIndex(of: 9) else { return nil }
            let fields = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, fields[0] == "100644" || fields[0] == "100755",
                  fields[1] == "blob", GitViewRead.isHash(String(fields[2])) else { return nil }
            let data = try read.git(["cat-file", "blob", String(fields[2])])
            guard data.count <= EditorFile.limit else { return nil }
            return try Self(data)
        }
    }
}
