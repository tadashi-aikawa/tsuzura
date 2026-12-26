import Foundation

package struct GitDiffFile: Sendable, Equatable, Encodable {
    package enum Status: String, Encodable, Sendable {
        case added, deleted, renamed, modified
    }

    package let path: String
    package let oldPath: String?
    // 置換文字を含む別のファイルと混同しないように、照合と選択の復元には元のバイト列を使う。
    // 一覧を表示する間、status や diff の出力全体を保持しないよう、パスだけをコピーして渡す。
    let rawPath: Data
    package var worktreePath: String? { rawPath.elementsEqual(path.utf8) ? path : nil }
    package let status: Status
    // 未追跡は numstat に出ない。選んで本文を読むまで行数は未確定。
    package let additions: Int?
    package let deletions: Int
    package let binary: Bool
    let oldBlob: String?
    let newBlob: String?
    let workingCopy: Bool

    package enum Stage: String, Encodable, Sendable { case staged, unstaged, partial }
    package var stage: Stage?
    package var stagedSide: Bool? { stage == .partial ? showsStaged : nil }
    package var showsStaged: Bool { !workingCopy && stage != nil }

    private enum CodingKeys: CodingKey { case path, oldPath, status, additions, deletions, binary, stage, workingCopy }

    static func treeOrder(_ files: [Self]) -> [Self] {
        // 各階層でフォルダを先に並べる。a と a/b が同じ変更に含まれるときも別の行になる。
        files.map { (file: $0, parts: $0.path.components(separatedBy: "/")) }.sorted { lhs, rhs in
            for i in 0..<min(lhs.parts.count, rhs.parts.count) {
                let leftFolder = i + 1 < lhs.parts.count
                let rightFolder = i + 1 < rhs.parts.count
                if leftFolder != rightFolder { return leftFolder }
                let a = lhs.parts[i], b = rhs.parts[i]
                if a.utf8.elementsEqual(b.utf8) { continue }
                let comparison = a.localizedCompare(b)
                if comparison == .orderedSame { return a.utf8.lexicographicallyPrecedes(b.utf8) }
                return comparison == .orderedAscending
            }
            return false
        }.map(\.file)
    }
}

extension GitDiffFile {
    /// 新旧を画像として並べる拡張子。parliamentの `IMAGE_FILE_EXTENSIONS` と同じで、大文字小文字は区別しない。
    package static let imageExtensions: Set<String> = ["webp", "png", "jpg", "jpeg", "gif", "svg", "avif"]

    package static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func isSVGPath(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == "svg"
    }

    /// 新旧を画像として並べるか。どちらかの版のパスが画像なら並べる(parliamentと同じ)。
    /// 新しいパスだけで決めると、`old.png → new.txt` の改名で旧側の画像を見られない。
    /// 新しいパスがMarkdownなら、画像からの改名でも描画差分で見せる。並置と描画差分の切り替えを1つのファイルで混ぜない。
    package var isImage: Bool {
        guard !FileTextPreview.isMarkdown(URL(fileURLWithPath: path)) else { return false }
        return Self.isImagePath(path) || oldPath.map(Self.isImagePath) == true
    }

    /// SVGか。本文がテキストなので、`t` で画像とソース差分を切り替えられる。どちらかの版がSVGなら切り替える。
    package var isSVG: Bool { isImage && (Self.isSVGPath(path) || oldPath.map(Self.isSVGPath) == true) }
}

/// 一覧を取得した時点の比較元。描画差分の画像を、本文と同じ版から読むために一覧と一緒に持つ。
/// 取得のたびに HEAD を引き直すと、一覧のあとに HEAD が動いたとき、本文と画像が別の版になる。
package struct GitDiffBase: Equatable, Sendable {
    // Gitのhashと重ならない。閲覧のために write-tree でオブジェクトを作らない。
    package static let index = ":index"
    /// 旧側のコミットかツリーの hash。ルートコミットの旧側は空なので nil。
    package let old: String?
    /// 新側のコミットの hash。未コミット変更は作業ツリーから読むので nil。
    package let new: String?

    package init(old: String?, new: String?) {
        self.old = old
        self.new = new
    }
}

package struct GitDiffListing: Equatable, Sendable {
    package let files: [GitDiffFile]
    package let base: GitDiffBase
}

extension GitViewReader {
    package static let repeatDelay: Duration = .milliseconds(150)

    package func files(for selection: GitViewSelection, repeating: Bool = false) async throws -> [GitDiffFile] {
        try await listing(for: selection, repeating: repeating).files
    }

    // status の改名はインデックスとの比較。ステージ後の書き換えも含めて改名元を調べる。
    package func renamePartner(of path: Data, from head: String) async throws -> String? {
        guard GitViewRead.isHash(head) else { throw GitViewError.invalidOutput }
        return try await read(bytes: limits.diffBytes) { read in
            let data = try read.git(["diff", "--ignore-submodules=dirty", "--no-ext-diff", "--no-textconv",
                                     "--diff-filter=R", "-M", "--name-status", "-z", head, "--"])
            var records = try GitViewRead.records(data).makeIterator()
            while let status = records.next() {
                guard status.first == 82, let old = records.next(), let new = records.next() else {
                    throw GitViewError.invalidOutput
                }
                if new == path { return String(bytes: old, encoding: .utf8) }
                if old == path { return String(bytes: new, encoding: .utf8) }
            }
            return nil
        }
    }

    package func listing(for selection: GitViewSelection, repeating: Bool = false,
                         worktreePaths: [String] = []) async throws -> GitDiffListing {
        if repeating { try await Task.sleep(for: Self.repeatDelay) }
        return try await read(bytes: limits.diffBytes) { read in
            let common = ["--no-ext-diff", "--no-textconv", "--no-abbrev", "--raw", "--numstat", "-M", "-z"]
            let files: [GitDiffFile]
            let base: GitDiffBase
            switch selection {
            case .commit(let hash):
                guard GitViewRead.isHash(hash) else { throw GitViewError.invalidOutput }
                let line = try read.line(["rev-list", "--parents", "-1", hash, "--"])
                let ids = line.split(separator: " ").map(String.init)
                guard ids.first == hash, ids.allSatisfy(GitViewRead.isHash) else { throw GitViewError.invalidOutput }
                // diff-tree にマージだけを渡すと変更が出ない。ルートのときだけ空ツリーと比べる。
                let range = ids.count > 1 ? [ids[1], hash] : ["--root", hash]
                let data = try read.git(["diff-tree", "-r", "--no-commit-id"] + common + range + ["--"])
                files = try GitViewRead.parseDiff(data, workingCopy: false)
                base = GitDiffBase(old: ids.count > 1 ? ids[1] : nil, new: hash)
            case .uncommitted, .worktree:
                // ほかのworktreeは、呼び手がそのworktreeの読み手(`opening(worktree:)`)で読む。
                // 一覧の Git 表示と同じ dirty を使う。none ではサンドボックスが Git の子プロセスを
                // 拒否し、cannot fork() で status ごと失敗して未追跡ファイルも取得できない。
                // gs では選んだファイルだけを調べ直す。名前に * や : が入ってもパターンとして解釈させない。
                let options = worktreePaths.isEmpty ? [] : ["--literal-pathspecs"]
                let scope = worktreePaths.isEmpty ? [] : ["--"] + worktreePaths
                let status = try read.git(options + ["status", "--porcelain=v2", "--branch", "--no-ahead-behind", "-z",
                                                     "--no-renames", "--untracked-files=all", "--ignore-submodules=dirty"] + scope)
                let records = try GitViewRead.records(status)
                let prefix = "# branch.oid ".utf8
                guard let header = records.first(where: { $0.starts(with: prefix) }) else { throw GitViewError.invalidOutput }
                var head = String(decoding: header.dropFirst(prefix.count), as: UTF8.self)
                // HEAD の取得失敗を初回コミット前と混同しない。status が (initial) と明示した場合だけ空ツリー。
                if head == "(initial)" { head = try read.line(["hash-object", "-t", "tree", "--stdin"]) }
                guard GitViewRead.isHash(head) else { throw GitViewError.invalidOutput }
                // diff も一覧と上の status にそろえる。none で件数を取る parliament と違い、
                // サブモジュール内だけの編集は除き、gitlink の変更は残す。
                let data = try read.git(options + ["diff", "--ignore-submodules=dirty"] + common + [head, "--"] + worktreePaths)
                var tracked = try GitViewRead.parseDiff(data, workingCopy: true)
                var byPath = [Data: Int]()
                for (i, file) in tracked.enumerated() { byPath[file.rawPath] = i }
                for entry in records where entry.starts(with: "? ".utf8) && entry.last != 47 {
                    let bytes = entry.dropFirst(2)
                    let path = try GitViewRead.path(bytes)
                    // ステージ済み削除のあとに同名で作り直したファイルは、HEAD と現在の本文を1行で比べる。
                    let index = byPath[bytes]
                    let old = index.flatMap { tracked[$0].oldBlob }
                    let file = GitDiffFile(path: path, oldPath: nil, rawPath: bytes.withUnsafeBytes { Data($0) },
                                           status: old == nil ? .added : .modified,
                                           additions: nil, deletions: 0, binary: false,
                                           oldBlob: old, newBlob: nil, workingCopy: true)
                    if let index { tracked[index] = file } else { tracked.append(file) }
                }
                files = tracked
                // 初回コミットの前は空のツリー。画像は読めないが、ツリーとして渡して ls-tree に空を返させる。
                base = GitDiffBase(old: head, new: nil)
            case .range(let range):
                guard GitViewRead.isHash(range.to), range.from.map(GitViewRead.isHash) ?? true else {
                    throw GitViewError.invalidOutput
                }
                // 比較元が祖先(第1親)なら共通の祖先はそれ自身。祖先でなければ、共通の祖先から to までを比べる
                // (parliamentの `--merge-base` と同じ)。最良の共通の祖先が複数あると、parliamentの
                // `diff-tree --merge-base` は失敗する。どれか1つを選ばず、同じく比べずに理由を表示する。
                let old: String
                if let from = range.from {
                    let data: Data
                    do {
                        data = try read.git(["merge-base", "--all", from, range.to])
                    } catch GitViewError.failed(let message) where message.isEmpty {
                        // 共通の祖先が無いとき、merge-base は何も出さずに失敗する。
                        throw GitViewError.failed("2つのコミットに共通の祖先がありません")
                    }
                    guard data.last == 10, let text = String(data: data.dropLast(), encoding: .utf8), !text.isEmpty else {
                        throw GitViewError.invalidOutput
                    }
                    let bases = text.split(separator: "\n", omittingEmptySubsequences: false)
                    guard bases.count == 1 else { throw GitViewError.failed("2つのコミットに共通の祖先が複数あります") }
                    old = String(bases[0])
                } else {
                    old = try read.line(["hash-object", "-t", "tree", "--stdin"])
                }
                guard GitViewRead.isHash(old) else { throw GitViewError.invalidOutput }
                let data = try read.git(["diff-tree", "-r", "--no-commit-id"] + common + [old, range.to, "--"])
                files = try GitViewRead.parseDiff(data, workingCopy: false)
                base = GitDiffBase(old: range.from == nil ? nil : old, new: range.to)
            }
            try read.check()
            return GitDiffListing(files: GitDiffFile.treeOrder(files), base: base)
        }
    }
}

extension GitViewRead {
    static func path(_ data: Data) throws -> String {
        let path = String(decoding: data, as: UTF8.self)
        guard !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
            $0.isEmpty || $0 == "." || $0 == ".." || $0.lowercased() == ".git"
        }) else { throw GitViewError.invalidOutput }
        return path
    }

    // 同じプロセスから raw と numstat をこの順に受け取る。別々に読むと途中の保存で対応がずれる。
    static func parseDiff(_ data: Data, workingCopy: Bool) throws -> [GitDiffFile] {
        let records = try records(data)
        var index = 0
        func next() throws -> Data {
            guard index < records.count else { throw GitViewError.invalidOutput }
            defer { index += 1 }
            return records[index]
        }
        struct Change {
            let path: Data
            let oldPath: Data?
            let status: GitDiffFile.Status
            let old: String?
            let new: String?
            let submodule: Bool
        }
        var changes: [Change] = []
        while index < records.count, records[index].first == 58 {
            let fields = try next().dropFirst().split(separator: 32).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 5, isHash(fields[2]), isHash(fields[3]) else { throw GitViewError.invalidOutput }
            let status: GitDiffFile.Status
            switch fields[4].first {
            case "A": status = .added
            case "D": status = .deleted
            case "R": status = .renamed
            case "M", "T": status = .modified
            default: throw GitViewError.invalidOutput
            }
            let oldPath = status == .renamed ? try next() : nil
            let path = try next()
            let old = status == .added ? nil : fields[2]
            let new = status == .deleted || workingCopy ? nil : fields[3]
            changes.append(Change(path: path, oldPath: oldPath, status: status, old: old, new: new,
                                  submodule: fields[0] == "160000" || fields[1] == "160000"))
        }
        var files: [GitDiffFile] = []
        for change in changes {
            let stats = try next().split(separator: 9, maxSplits: 2, omittingEmptySubsequences: false)
            guard stats.count == 3 else { throw GitViewError.invalidOutput }
            if let old = change.oldPath {
                guard stats[2].isEmpty, try next() == old, try next() == change.path else { throw GitViewError.invalidOutput }
            } else if stats[2] != change.path { throw GitViewError.invalidOutput }
            let binary = stats[0].elementsEqual("-".utf8) && stats[1].elementsEqual("-".utf8)
            func count(_ bytes: Data) throws -> Int {
                if binary { return 0 }
                guard let number = Int(String(decoding: bytes, as: UTF8.self)), number >= 0 else { throw GitViewError.invalidOutput }
                return number
            }
            files.append(try GitDiffFile(path: path(change.path), oldPath: change.oldPath.map(path),
                                         rawPath: change.path.withUnsafeBytes { Data($0) }, status: change.status,
                                         additions: count(stats[0]), deletions: count(stats[1]), binary: binary || change.submodule,
                                         oldBlob: change.old, newBlob: change.new, workingCopy: workingCopy))
        }
        guard index == records.count else { throw GitViewError.invalidOutput }
        return files
    }
}
