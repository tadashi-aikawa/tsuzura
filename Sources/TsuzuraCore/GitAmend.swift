import Foundation

extension GitStaging {
    /// 修正する直前のコミット。欄を開いたときと、書き換える直前の両方で照らす。
    package struct Amendment: Equatable, Sendable {
        package let hash: String
        /// `refs/heads/main` のような完全な名前。detached HEADなら nil。同じコミットを指す別のブランチと区別する。
        let branch: String?
        package let subject: String
        /// 空白と改行をそのまま残した元の本文。編集しなかったときに書き戻す。
        let original: String
        /// 欄に入れる本文。前後の改行を除く。
        package var message: String { original.trimmingCharacters(in: .newlines) }

        /// 欄の文が、開いたときのままか。
        func isUnedited(_ text: String) -> Bool {
            text.trimmingCharacters(in: .newlines) == EditorFile.normalizedNewlines(message)
        }
    }
}

extension GitStaging.Plan {
    /// 書き換えても内容が替わらないか。hashだけが替わるコミットを作らないために見る。
    package func leavesCommitUnchanged(_ text: String) -> Bool {
        snapshot.count == 0 && amending?.isUnedited(text) == true
    }
}

extension GitViewReader {
    /// 直前のコミットを修正する計画。ステージ済みの変更が無くてもメッセージだけを直せる。
    package func amendment() async throws -> GitStaging.Plan {
        let changes = try await staging()
        guard let location = changes.location, !changes.blocked else {
            throw GitViewError.failed("作業ツリーの所属または変更を確認できないため操作できません")
        }
        guard let hash = changes.head else { throw GitViewError.failed("直前のコミットがありません") }
        return try await read(bytes: limits.diffBytes) { read in
            let operation = GitStaging.Plan.Operation.amend
            guard GitSync.Location(root: worktree.root) == location else { throw GitViewError.noWorktree }
            try read.checkIdle(location, operation: operation.rawValue)
            try read.requireUnpushed(hash, in: location)
            return GitStaging.Plan(snapshot: changes, operation: operation, paths: [], amending: try read.amendment(hash))
        }
    }
}

extension GitViewRead {
    fileprivate func amendment(_ hash: String) throws -> GitStaging.Amendment {
        let data = try git(["--no-replace-objects", "log", "-1", "-z", "--no-patch", "--no-show-signature", "--no-notes",
                            "--encoding=UTF-8", "--format=%H%x00%s%x00%B", hash, "--"])
        let fields = try Self.records(data)
        guard fields.count == 3, fields[0].elementsEqual(hash.utf8) else { throw GitViewError.invalidOutput }
        // 読めない文字を置き換えた本文で開くと、保存したときに元の文字を失う。
        guard let subject = String(data: fields[1], encoding: .utf8),
              let message = String(data: fields[2], encoding: .utf8) else {
            throw GitViewError.failed("コミットメッセージの文字コードを読み取れないため修正できません")
        }
        return .init(hash: hash, branch: try headBranch(), subject: subject, original: message)
    }

    /// リモート追跡ブランチのどれかが含むコミットは、書き換えると履歴が分岐するので断る。
    func requireUnpushed(_ hash: String, in location: GitSync.Location) throws {
        // 履歴のつながりを差し替える設定があると、含むかどうかを確かめられない。
        guard !FileManager.default.fileExists(atPath: location.common + "/info/grafts") else {
            throw GitViewError.failed("info/graftsがあるとpush済みかを確認できないため修正できません")
        }
        guard try line(["rev-parse", "--is-shallow-repository"]) == "false" else {
            throw GitViewError.failed("浅いcloneではpush済みかを確認できないため修正できません")
        }
        let data = try git(["--no-replace-objects", "for-each-ref", "--contains=\(hash)", "--format=%(refname)", "refs/remotes"])
        let names = try Self.records(data, separator: 10).map {
            String(String(decoding: $0, as: UTF8.self).dropFirst("refs/remotes/".count))
        }
        // origin/HEAD は origin/main の別名。実際のブランチ名を先に出す。
        guard let name = names.first(where: { !$0.hasSuffix("/HEAD") }) ?? names.first else { return }
        throw GitViewError.failed("直前のコミットは \(name) にpush済みのため修正できません")
    }
}
