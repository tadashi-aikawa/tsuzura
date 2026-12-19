import Foundation
import TsuzuraCore

/// gs を開いている間だけ、候補のルートと差分ページの描画順を保持する。
@MainActor
final class GitChangePreview {
    private let root: URL
    private var renameFailure: (head: String, error: Error)?
    private var revision = 0

    init(_ snapshot: DescendantSearch.Snapshot) {
        root = snapshot.directory
    }

    private func change(_ bytes: Data, reader: GitViewReader) async throws -> GitDiffFile? {
        let path = String(decoding: bytes, as: UTF8.self)
        let listing = try await reader.listing(for: .uncommitted, worktreePaths: [path])
        let file = listing.files.first { $0.worktreePath?.utf8.elementsEqual(bytes) == true }
        // 1件に絞ると改名先は追加、作り直した改名元は変更に見える。どちらも相手を含めて比べ直す。
        guard let file, let head = listing.base.old,
              (file.status == .added && file.additions != nil) || (file.status == .modified && file.additions == nil)
        else { return file }
        // 作業ツリーの編集で改名の組は変わる。上限に達したときだけ、候補ごとの全件再試行を避ける。
        if let renameFailure, renameFailure.head == head { throw renameFailure.error }
        let partner: String?
        do { partner = try await reader.renamePartner(of: bytes, from: head) }
        catch {
            try Task.checkCancellation()
            if let failure = error as? GitViewError, failure == .outputLimit || failure == .timedOut {
                renameFailure = (head, error)
            }
            throw error
        }
        guard let partner else { return file }
        let pair = try await reader.listing(for: .uncommitted, worktreePaths: [partner, path])
        return pair.files.first { $0.worktreePath?.utf8.elementsEqual(bytes) == true }
    }

    func render(_ entry: FileEntry, in web: WebPreview) async throws {
        revision += 1
        let request = revision
        let reader = try await GitViewReader.open(in: root)
        let prefix = root.path == "/" ? "/" : root.path + "/"
        guard reader.root.path.utf8.elementsEqual(root.path.utf8), entry.path.utf8.starts(with: prefix.utf8) else {
            throw GitViewError.noWorktree
        }
        let bytes = Data(entry.path.utf8.dropFirst(prefix.utf8.count))
        let file = try await change(bytes, reader: reader)
        let data: [String: Any]
        if let file, file.status == .deleted {
            data = ["message": "ファイルを読み取れません"]
        } else if let file {
            let content = try await reader.content(of: file)
            switch content {
            case .text(let old, let new):
                if (old ?? "").utf8.elementsEqual((new ?? "").utf8) {
                    data = ["message": file.oldPath == nil ? "中身は変わっていません" : "名前だけが変わりました"]
                } else {
                    data = ["oldText": old ?? "", "newText": new ?? "", "slow": content.isSlow(for: file)]
                }
            case .image, .binary: data = ["message": "バイナリファイルです"]
            case .tooLarge: data = ["message": "ファイルが大きすぎるため差分を表示できません"]
            case .deferred: data = ["message": "変更が5,000行を超えるため、Gitビューで確認してください"]
            case .unreadable: data = ["message": "ファイルを読み取れません"]
            }
        } else {
            // ステージ後に作業ツリーで元に戻したファイルは、status にだけ残る。
            data = ["message": "HEADとの差分はありません"]
        }
        try Task.checkCancellation()
        try await web.prepareIfNeeded()
        try Task.checkCancellation()
        let json = String(decoding: try JSONEncoder().encode(file.map { [$0] } ?? []), as: UTF8.self)
        try await web.runScript("""
            document.body.classList.add("change-preview");
            gitDiff.layout("unified");
            return gitDiff.select(json, revision, index, revision, data, false);
            """, arguments: ["json": json, "index": file == nil ? -1 : 0, "revision": request, "data": data])
    }
}
