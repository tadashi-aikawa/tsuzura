import Foundation

/// エディターの gf・gF で開く、ObsidianのVaultのWikiリンク。
package struct EditorWikiLink: Equatable, Sendable {
    package enum Target: Sendable {
        /// `[[#見出し]]`。編集中のファイル自身を指す。
        case source
        case found(Matches)
        case missing
        case outsideVault
        /// 上限で打ち切った。ほかに同じ名前のファイルが無いとは言えない。
        case incomplete
        /// 時間内にVaultのルートを確かめられなかった。Vaultの外とは言えないので、パスとしても開かない。
        case undecidedVault
    }

    /// 名前の合うファイル。複数あれば、近いものを黙って選ばず、利用者に選ばせる。
    package struct Matches: Sendable {
        let vault: Vault
        /// Vaultのルートからの相対パス。編集中のファイルに近い順。
        let paths: [String]
        /// `[[a.md:12]]` を gF で開くときの行番号。1から数える。
        package let line: Int?
        package var count: Int { paths.count }
        package var only: URL? { paths.count == 1 ? vault.url.appending(path: paths[0], directoryHint: .notDirectory) : nil }

        /// 探したあとにシンボリックリンクなどへ替わったファイルを開かないよう、開く直前に、ルートも含めて確かめ直す。
        package func stillContains(_ file: URL) async -> Bool {
            await FileIO.run {
                vault.isUnchanged && EditorWikiLink.isFile(file.pathComponents.dropFirst(vault.url.pathComponents.count), in: vault.url)
            }
        }

        package func candidates(matching query: String) -> [PathCandidate] {
            PathListFilter(query).candidates(in: paths, display: { $0 }) { path, display, matches in
                PathCandidate(path: vault.url.appending(path: path, directoryHint: .notDirectory).path, displayPath: display,
                              matches: matches, modificationDate: nil, isDirectory: false)
            }
        }
    }

    /// Vaultのルートと、見つけたときの実体。
    struct Vault: Sendable {
        let url: URL
        /// パスそのものと、シンボリックリンクをたどった先の、種類・デバイス番号・inode。
        private let identity: [Identity]

        private struct Identity: Equatable {
            let kind: mode_t, device: dev_t, inode: ino_t
            init(_ info: stat) { (kind, device, inode) = (info.st_mode & S_IFMT, info.st_dev, info.st_ino) }
        }

        init?(_ url: URL) {
            guard let identity = Self.identity(of: url) else { return nil }
            (self.url, self.identity) = (url, identity)
        }

        /// 同じ場所が、別のフォルダやシンボリックリンクへ替わっていない。
        var isUnchanged: Bool { Self.identity(of: url) == identity }

        private static func identity(of url: URL) -> [Identity]? {
            var item = stat(), target = stat()
            guard lstat(url.path, &item) == 0, stat(url.path, &target) == 0 else { return nil }
            return [Identity(item), Identity(target)]
        }
    }

    /// `#` より前。同じファイルの見出しを指す `[[#見出し]]` では空。
    package let path: String
    /// `#` で区切った見出し。`[[ノート#親#子]]` は、親より後ろにある子を指す。
    package let headings: [String]
    /// gF で読んだ。`[[a.md:12]]` の行番号を使う。
    let readsLine: Bool
    private let markdownFragment: Bool

    // プレビュー(markdown-preview.js の wikiPattern)と同じ書き方を読む。表の中の `\|` も別名の区切りにする。
    private static let pattern = try? NSRegularExpression(pattern: #"\[\[([^\[\]\n|]+?)(?:\\?\|[^\[\]\n]*)?\]\]"#)

    /// `line` の `[[` から `]]` までの上に `cursor` があるときだけ読む。
    init?(in line: String, at cursor: Int, readsLine: Bool = false) {
        let text = line as NSString
        guard let match = Self.pattern?.matches(in: line, range: NSRange(location: 0, length: text.length))
            .first(where: { NSLocationInRange(cursor, $0.range) }) else { return nil }
        self.init(target: text.substring(with: match.range(at: 1)), readsLine: readsLine)
    }

    package init?(target: String, readsLine: Bool = false, markdownFragment: Bool = false) {
        self.markdownFragment = markdownFragment
        let parts = target.split(separator: "#", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        path = parts[0]
        headings = parts.dropFirst().filter { !$0.isEmpty }
        self.readsLine = readsLine
        guard !path.isEmpty || !headings.isEmpty, !path.utf8.contains(0) else { return nil }
    }

    /// 編集中のファイルを含むVaultから探す。Vaultの外では nil。
    package func find(from file: URL, limit: Int = 100_000, timeLimit: Duration = .seconds(3)) async -> Target? {
        try? await GitViewReader.background { isCancelled in
            find(from: file, limit: limit, deadline: .now + timeLimit, isCancelled: isCancelled)
        }
    }

    private func find(from file: URL, limit: Int, deadline: ContinuousClock.Instant, isCancelled: () -> Bool) -> Target? {
        let folder = file.deletingLastPathComponent()
        let vault: Vault
        switch Self.root(containing: folder, deadline: deadline) {
        case .vault(let found): vault = found
        case .none: return nil
        case .undecided: return .undecidedVault
        }
        if path.isEmpty { return .source }

        // 2つの名前で探すときも、列挙は1回で済ませる。
        lazy var index = MarkdownImageLookup.index(in: vault.url, near: folder, limit: limit, deadline: deadline, isCancelled: isCancelled)
        // `a.md:12` という名前のファイルが無いときだけ、末尾を行番号とみなして外す。
        for candidate in EditorLink.candidates(path, readsLine: true) {
            let target = Self.search(candidate.path, line: readsLine ? candidate.line : nil, from: folder, in: vault) { index }
            if case .missing = target { continue }
            return target
        }
        return .missing
    }

    private enum Root { case vault(Vault), none, undecided }

    /// 最も近い `.obsidian` フォルダのある場所。同じ名前の通常ファイルでは止まらず、さらに上を探す。
    private static func root(containing directory: URL, deadline: ContinuousClock.Instant) -> Root {
        guard let boundary = MarkdownImageLookup.localVolume(of: directory) else { return .none }
        var folder = directory
        while ContinuousClock.now < deadline {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.appending(component: ".obsidian").path, isDirectory: &isFolder),
               isFolder.boolValue { return Vault(folder).map(Root.vault) ?? .undecided }
            let parent = folder.deletingLastPathComponent()
            if folder.path == boundary.path || parent.path == folder.path { return .none }
            folder = parent
        }
        return .undecided
    }

    /// `vault` からの相対パスにある通常ファイルか。途中のフォルダも含めて、シンボリックリンクと隠しファイルは除く。
    private static func isFile(_ components: some Sequence<String>, in vault: URL) -> Bool {
        var path = vault.path, kind = S_IFDIR
        for component in components {
            path += "/" + component
            var info = stat()
            guard component.utf8.first != 0x2E, lstat(path, &info) == 0, info.st_flags & UInt32(UF_HIDDEN) == 0 else { return false }
            kind = info.st_mode & S_IFMT
            guard kind != S_IFLNK else { return false }
        }
        return kind == S_IFREG
    }

    private static func search(_ path: String, line: Int?, from folder: URL, in vault: Vault,
                               index: () -> MarkdownImageLookup.Index) -> Target {
        let written = pathComponents(of: path)
        // `./` と `../` は編集中のファイルのフォルダから、ほかはVaultのルートからたどる。`/../` もルートから数える。
        let isRelative = !path.hasPrefix("/") && (written.first == "." || written.first == "..")
        var components = isRelative ? Array(folder.pathComponents.dropFirst(vault.url.pathComponents.count)) : []
        for component in written where component != "." {
            guard component == ".." else { components.append(component); continue }
            guard !components.isEmpty else { return .outsideVault }
            components.removeLast()
        }
        guard let name = components.last else { return .missing }
        // `2026.07` のような名前は拡張子と見分けられないので、そのままの名前が無ければ `.md` を補う。
        let suffixes = (name as NSString).pathExtension.isEmpty ? [".md"] : ["", ".md"]
        let names = suffixes.map { components.dropLast() + [name + $0] }

        let pointsFromFolder = isRelative || path.hasPrefix("/") || written.contains("..")
        // フォルダまで書いたリンクは、ルートからのパスがそのまま合えば1件に決まる。
        if pointsFromFolder || components.count > 1 {
            if let name = names.first(where: { isFile($0, in: vault.url) }) {
                return .found(Matches(vault: vault, paths: [name.joined(separator: "/")], line: line))
            }
            if pointsFromFolder { return .missing }
        }

        let index = index()
        guard index.isComplete else { return .incomplete }
        for name in names {
            // Obsidianと同じく、大文字と小文字を区別しない。
            let matches = index.names.filter { isSame($0.key, name[name.count - 1]) }.values.joined().filter {
                $0.relativePath.count >= name.count && zip($0.relativePath.suffix(name.count), name).allSatisfy(isSame)
            }
            let paths = matches.map { (distance: $0.distance, path: $0.relativePath.joined(separator: "/")) }.sorted {
                $0.distance != $1.distance ? $0.distance < $1.distance : $0.path.utf8.lexicographicallyPrecedes($1.path.utf8)
            }.map(\.path)
            if !paths.isEmpty { return .found(Matches(vault: vault, paths: paths, line: line)) }
        }
        return .missing
    }

    private static func isSame(_ lhs: String, _ rhs: String) -> Bool { lhs.caseInsensitiveCompare(rhs) == .orderedSame }

    /// `#見出し` の行番号。1から数える。見出しの指定が無いか、本文に見つからなければ nil。
    package func headingLine(in text: String) -> Int? {
        // `#^id` は見出しではなく、段落に付けた目印を指す。
        guard !headings.contains(where: { $0.hasPrefix("^") }) else { return nil }
        var wanted = headings.map(normalized)[...]
        var fence: Substring?
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let indent = line.prefix { $0 == " " }.count
            let body = line.dropFirst(indent)
            guard indent < 4, let mark = body.first, "#`~".contains(mark) else { continue }
            let run = body.prefix { $0 == mark }
            let rest = body.dropFirst(run.count)
            if let open = fence {
                if run.count >= open.count, open.first == mark, rest.allSatisfy(\.isWhitespace) { fence = nil }
            } else if mark != "#" {
                // コードブロックの中にある `# コメント` を見出しにしない。
                if run.count >= 3, mark == "~" || !rest.contains("`") { fence = run }
            } else if run.count <= 6, rest.first?.isWhitespace == true, let next = wanted.first, normalized(rest) == next {
                wanted.removeFirst()
                if wanted.isEmpty { return index + 1 }
            }
        }
        return nil
    }

    private func normalized(_ heading: some StringProtocol) -> String {
        if markdownFragment {
            // Markdownの見出しではハイフンを残し、空白をハイフンにする。
            return heading.trimmingCharacters(in: .whitespaces).lowercased()
                .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}\s_-]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s"#, with: "-", options: .regularExpression)
        }
        // Obsidianはリンクに書けない記号を空白にして見出しを照合する。
        return heading.lowercased().split { $0.isWhitespace || "!\"#$%&()*+,.:;<=>?@^`{|}~/[]\\".contains($0) }.joined(separator: " ")
    }
}
