import Foundation

/// worktreeがどのリポジトリのものかを、Gitを起動せずに `.git` から照合する。
/// parliamentはGitに共通の管理フォルダを聞く(`git-graph-repos.ts` の `inspect`)。TSUZURAは状態の問い合わせの前に
/// 32件まで照合するので、プロセスを起こさずにファイルを読む。
package enum GitWorktreeIdentity {
    /// worktreeの所属。共通の管理フォルダと、そのworktree固有の管理フォルダ(主の作業ツリーでは共通と同じ)。
    /// 同じリポジトリの別のworktreeが同じパスへ移ってきても、固有の管理フォルダで見分ける。
    package struct Key: Equatable, Sendable {
        let common: String
        let gitDir: String
    }

    static func key(of root: URL) -> Key? {
        let dotGit = root.appending(component: ".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            let path = canonical(dotGit)
            return Key(common: path, gitDir: path)
        }
        guard let common = commonDirectory(of: root), let pointer = contents(of: dotGit) else { return nil }
        return Key(common: common, gitDir: canonical(resolve(String(pointer.dropFirst("gitdir: ".count)), from: root)))
    }

    /// 作業ツリーのルートから、共通の管理フォルダのパスを引く。シンボリックリンクは解決する。
    /// - `.git` がフォルダなら、それ自身
    /// - `.git` がファイルなら、`gitdir:` の指す管理フォルダ。その `commondir` があれば、それが指す先
    ///   - `commondir` のある管理フォルダ(ほかのworktree)は、その `gitdir` がこのルートの `.git` を指し返すときだけ認める。
    ///     `.git` のファイルを写しただけの別のフォルダを、同じリポジトリのworktreeとして扱わないため
    /// 読めない、または指し返さなければ nil。
    static func commonDirectory(of root: URL) -> String? {
        let dotGit = root.appending(component: ".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return canonical(dotGit) }
        guard let pointer = contents(of: dotGit), pointer.hasPrefix("gitdir: ") else { return nil }
        let gitDir = resolve(String(pointer.dropFirst("gitdir: ".count)), from: root)
        guard let common = contents(of: gitDir.appending(component: "commondir")) else {
            // サブモジュールと --separate-git-dir の主の作業ツリー。管理フォルダがそのまま共通の管理フォルダ。
            return canonical(gitDir)
        }
        guard let back = contents(of: gitDir.appending(component: "gitdir")),
              canonical(resolve(back, from: gitDir)) == canonical(dotGit) else { return nil }
        return canonical(resolve(common, from: gitDir))
    }

    /// 管理ファイルの中身。Gitが書く末尾の改行だけを外す。パスの中の改行は残す(Gitは改行を含むパスもそのまま書く)。
    /// 通常のファイルで、64 KiB以下のものだけを読む。それより大きければ読み切らずに照合を断る。
    private static func contents(of url: URL) -> String? {
        let limit = 64 * 1024
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              var text = String(data: data, encoding: .utf8) else { return nil }
        // Swiftの文字列では CRLF が1文字になる。どちらの改行も1文字として外す。
        if text.hasSuffix("\r\n") || text.hasSuffix("\n") { text.removeLast() }
        return text.isEmpty ? nil : text
    }

    private static func resolve(_ path: String, from base: URL) -> URL {
        path.hasPrefix("/") ? URL(filePath: path) : base.appending(path: path)
    }

    private static func canonical(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
