import Darwin
import Foundation

/// 画像の並置の片側。中身は読まず、在るかと大きさだけを持つ。中身はページが `tsuzura-git-image:` で読む。
package enum GitImageFace: Equatable, Sendable {
    /// その版に無い(追加の旧側・削除の新側)
    case absent
    /// その版のパスが画像の拡張子でない(`old.png → new.txt` の改名)
    case notImage
    /// 在るが画像として読めない(blobでない・作業ツリーでシンボリックリンクか通常ファイルでない)
    case unreadable
    /// 大きさ(バイト)。表示の上限を超えるかは、ページへ渡すときに見る
    case bytes(Int)
}

/// 画像の並置の新旧。
package struct GitImagePair: Equatable, Sendable {
    package let old: GitImageFace
    package let new: GitImageFace

    package init(old: GitImageFace, new: GitImageFace) {
        self.old = old
        self.new = new
    }

    /// 新旧を見比べられるか。どちらも在り、表示の上限(`limit` バイト)の内にあれば true。
    /// 差分の強調と交互に切り替えは、このときだけ使う。
    package func comparable(limit: Int) -> Bool {
        guard case .bytes(let old) = old, case .bytes(let new) = new else { return false }
        return old <= limit && new <= limit
    }
}

package enum GitDiffContent: Equatable, Sendable {
    case text(old: String?, new: String?)
    /// SVG以外の画像。本文は読まず、新旧の在るかと大きさだけを持つ。
    case image(old: GitImageFace, new: GitImageFace)
    case binary, tooLarge, unreadable, deferred

    // Swift の文字列比較では正規化形だけが変わった本文を見落とす。
    package static func == (lhs: Self, rhs: Self) -> Bool {
        func sameBytes(_ left: String?, _ right: String?) -> Bool {
            guard let left, let right else { return left == nil && right == nil }
            return left.utf8.elementsEqual(right.utf8)
        }
        switch (lhs, rhs) {
        case (.text(let a, let b), .text(let c, let d)):
            return sameBytes(a, c) && sameBytes(b, d)
        case (.image(let a, let b), .image(let c, let d)): return a == c && b == d
        case (.binary, .binary), (.tooLarge, .tooLarge), (.unreadable, .unreadable), (.deferred, .deferred): return true
        default: return false
        }
    }
}

extension GitDiffContent {
    // parliament の diffBodyCost の slow 段(23bdd6d の packages/web/src/diff-view.ts)を写した。
    // 増減の合計か新旧の字数がこれを超える本文は、Web側で待ちの表示を塗ってから差分を計算する。
    // 計算はWebContentのメインスレッドで走るので、そのまま描くと固まってから選択と本文が同時に変わる。
    package static let slowLines = 1_000
    // 字数は JavaScript の length と同じ UTF-16 の数。1行だけ変えた巨大なファイルは行数で拾えない。
    package static let slowCharacters = 256 * 1024

    package func isSlow(for file: GitDiffFile) -> Bool {
        guard case .text(let old, let new) = self else { return false }
        // 未追跡には numstat がない。新しい本文の全行を増えた行として数える。
        let changed = file.additions.map { $0 + file.deletions } ?? new.map {
            $0.utf8.count { $0 == 10 } + ($0.isEmpty || $0.utf8.last == 10 ? 0 : 1)
        } ?? 0
        let characters = (old?.utf16.count ?? 0) + (new?.utf16.count ?? 0)
        return changed > Self.slowLines || characters > Self.slowCharacters
    }
}

// Markdownの描画差分を計算しない本文。Web側へ本文を渡しても解析させず、理由を出してソース差分へ案内する。
// 描画差分の解析と整列は計算量の予算(scripts/git-view/markdown/diff-budget.ts)で止めるが、
// 正規表現や配列の展開のように予算の外で行の長さや行数の二乗が効く処理は、見つけて直しても
// 次の1つが残りうる。その歯止めとして、計算を始める前に行の長さと行数で断る。
package enum MarkdownRenderBlock: String, Equatable, Sendable {
    case longLine = "line"
    case manyLines = "lines"
}

extension GitDiffContent {
    // エディターが1行の色付けをやめる長さと同じ(scripts/shiki/highlighter.mjs の tokenizeMaxLineLength)。
    // 字数は JavaScript の length と同じ UTF-16 の数。これ以下の長い段落は描画差分で描く。
    // 改行の直前の `\r` は数えない。Web側は行へ分ける前にCRLFをLFへそろえる(markdown/render-diff.ts)。
    package static let renderedLineLength = 16 * 1024
    // 片側の本文の行数の上限。行数で効く計算(frontmatterのキー・コールアウトの空行・描く要素の数)の歯止め。
    // parliamentに本文の行数の上限は無く、止めるのは片側512 KiB(TSUZURAも同じ)だけ。
    // 行の数え方はCoreの isSlow と同じ(改行の数、末尾が改行でなければ1を足す)。
    // parliamentが「表示する」の明示の操作まで止める変更5,000行(diffBodyCost の gated)の10倍とし、
    // 30,000行のコードの1行変更のように、予算の内側で描けることを確かめた本文を断らない値にした。
    // isSlow とは別の判定で、明示の操作(「表示する」)でも描画差分を計算しない。
    package static let renderedLines = 50_000

    package var markdownRenderBlock: MarkdownRenderBlock? {
        guard case .text(let old, let new) = self else { return nil }
        var lines = 0
        for text in [old, new].compactMap({ $0 }) {
            var length = 0
            var count = 0
            // 描画差分は行へ分ける前にCRLFをLFへそろえる(markdown/render-diff.ts)ので、改行の直前の \r は数えない。
            // 改行に続かない \r は行に残るので数える。
            var carriage = false
            for unit in text.utf16 {
                if unit == 10 {
                    count += 1
                    length = 0
                    carriage = false
                    continue
                }
                length += (carriage ? 1 : 0) + (unit == 13 ? 0 : 1)
                carriage = unit == 13
                if length > Self.renderedLineLength { return .longLine }
            }
            if carriage { length += 1 }
            if length > Self.renderedLineLength { return .longLine }
            lines = max(lines, count + (length > 0 ? 1 : 0))
        }
        return lines > Self.renderedLines ? .manyLines : nil
    }
}

extension GitViewReader {
    package func content(of file: GitDiffFile, explicit: Bool = false, repeating: Bool = false) async throws -> GitDiffContent {
        if repeating { try await Task.sleep(for: Self.repeatDelay) }
        try Task.checkCancellation()
        // SVG以外の画像は本文を読まない。並置に要るのは、在るかと大きさだけ。
        if file.isImage, !file.isSVG {
            let faces = try await imageFaces(of: file)
            return .image(old: faces.old, new: faces.new)
        }
        // SVGは並置の上限を超えるかを読む前に決めるので、本文の上限を超えた作業ツリーのファイルも先頭を読まない。
        // バイナリかを見分けなくても、大きすぎてソース差分を出せないことは同じ。
        if file.binary { return .binary }
        // コミットの本文は blob から読める。作業ツリーでは表示用の代替パスを開かない。
        if file.workingCopy, file.status != .deleted, file.worktreePath == nil { return .unreadable }
        if !explicit, let added = file.additions, added > 5_000 - file.deletions { return .deferred }
        // 1要求で本文を載せるのは選択中の1件だけ。ファイル数の上限より先に片側の上限が効く。
        return try await read(bytes: limits.diffBytes) { read in
            let ids = [file.oldBlob, file.newBlob].compactMap { $0 }
            let blobs: [String: Data]
            do {
                blobs = try read.blobs(ids, limit: limits.blobBytes)
            } catch BlobError.tooLarge { return .tooLarge }
            catch BlobError.binary { return .binary }
            let old = file.oldBlob.flatMap { blobs[$0] }
            var new = file.newBlob.flatMap { blobs[$0] }
            if file.workingCopy, file.status != .deleted {
                do {
                    new = try read.workFile(root: worktree.root, path: file.path, limit: limits.blobBytes,
                                            probesOversize: !file.isSVG)
                } catch BlobError.tooLarge { return .tooLarge }
                catch BlobError.binary { return .binary }
                catch BlobError.unreadable { return .unreadable }
            }
            if !explicit, file.additions == nil, let new {
                // 未追跡には numstat がない。末尾の改行は次の行に数えない。
                func lines(_ data: Data) -> Int {
                    data.count { $0 == 10 } + (data.isEmpty || data.last == 10 ? 0 : 1)
                }
                // ステージ済み削除のあとに同名で作り直したファイルは、共通の行を増減に含めない。
                if let old {
                    if lines(new) + lines(old) > 5_000,
                       try read.exceedsChangeLimit(old: old, new: new, limit: 5_000) { return .deferred }
                } else if lines(new) > 5_000 { return .deferred }
            }
            return .text(old: old.map { String(decoding: $0, as: UTF8.self) },
                         new: new.map { String(decoding: $0, as: UTF8.self) })
        }
    }
}

extension GitViewReader {
    /// 画像の並置の新旧。中身は読まず、在るかと大きさだけを調べる。
    /// コミットのblobは cat-file --batch-check の1回で調べ、作業ツリーはGitを起動しない。
    /// 作業ツリーの開き方は画像を読むときと同じ(途中のシンボリックリンクをたどらない)。
    package func imageFaces(of file: GitDiffFile) async throws -> GitImagePair {
        let root = worktree.root
        let (old, new) = try await read(bytes: limits.diffBytes) { read -> (GitImageFace, GitImageFace) in
            let sizes = try read.blobSizes([file.oldBlob, file.newBlob].compactMap { $0 })
            func blob(_ id: String?, path: String) -> GitImageFace {
                guard let id else { return .absent }
                guard GitDiffFile.isImagePath(path) else { return .notImage }
                return sizes[id].map(GitImageFace.bytes) ?? .unreadable
            }
            let old = blob(file.oldBlob, path: file.oldPath ?? file.path)
            guard file.workingCopy, file.status != .deleted else { return (old, blob(file.newBlob, path: file.path)) }
            guard GitDiffFile.isImagePath(file.path) else { return (old, .notImage) }
            // 置換文字を含むパスは、作業ツリーで別のファイルを開きうるので読まない。
            guard let path = file.worktreePath else { return (old, .unreadable) }
            switch Self.workEntry(root: root, path: path) {
            case .absent: return (old, .absent)
            case .unreadable: return (old, .unreadable)
            case .file(let stamp): return (old, .bytes(Int(stamp.size)))
            }
        }
        return GitImagePair(old: old, new: new)
    }

    /// SVGの本文を、並置の新旧の大きさで確かめ直す。行数で後回しにした本文(`.deferred`)でも、
    /// 片側が本文の上限を超えるなら「表示する」でもソース差分を出せないので、大きすぎるとして並置に固定する。
    package func svgContent(_ content: GitDiffContent, faces: GitImagePair?) -> GitDiffContent {
        guard content == .deferred, let faces else { return content }
        for face in [faces.old, faces.new] {
            if case .bytes(let bytes) = face, bytes > limits.blobBytes { return .tooLarge }
        }
        return content
    }
}

/// 描画差分の画像を、どちらの版から読むか。
package enum GitImageSide: String, Sendable { case old, new }

/// 描画差分の画像のURL。`tsuzura-git-image://d<文書>-<世代>-<old|new>/<ルートからのパス>` の形。
/// 文書はCoreの `GitViewState.document`。パスはページ側でMarkdownのパスを基準に解決済み。
/// Wikiリンクの埋め込みは `?wiki=<書かれたパス>` を付け、Markdownのフォルダで見つからなければルートからも探す。
/// それでも無ければ、書かれたパスの末尾の名前でその版の同名のファイルを引く(`GitImageNames`)。
/// 世代は同じ文書のまま、その側の画像だけを読み直すときに進める(未コミット変更で作業ツリーの画像か比較元が替わった)。
///
/// 同じ要求かはパスをUTF-8のバイトで比べる。Gitのパスはバイト列で、NFCとNFDだけが違う名前は別のファイル。
/// Swiftの `String` の等価は正規化の違いを同じとみなすので使わない(`GitDiffFile.rawPath` と同じ考え)。
package struct GitImageRequest: Hashable, Sendable {
    package static let scheme = "tsuzura-git-image"
    package let document: Int
    package let generation: Int
    package let side: GitImageSide
    package let candidates: [String]
    /// 候補のUTF-8のバイト列。同じ要求かの判定と、Gitの出力との照合に使う。
    package let candidateBytes: [Data]
    /// 名前で引くときの名前のUTF-8のバイト列。候補のどれも無ければ、その版の同名のファイルを引く(`GitImageNames`)。
    /// Wikiリンクは書かれたパスの末尾、`/` で始まるMarkdownの画像(`?site`)はルートからのパスの末尾。
    /// それ以外の要求と、名前が1つの要素として読めない要求は nil。
    package let name: Data?
    /// `/` で始まるMarkdownの画像のルートからのパス。同じ名前のファイルのうち、末尾から一致する要素の多いものを先にする。
    /// Wikiリンクは名前だけで引くので nil。
    package let suffix: Data?

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.document == rhs.document && lhs.generation == rhs.generation && lhs.side == rhs.side
            && lhs.candidateBytes == rhs.candidateBytes && lhs.name == rhs.name && lhs.suffix == rhs.suffix
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(document)
        hasher.combine(generation)
        hasher.combine(side)
        hasher.combine(candidateBytes)
        hasher.combine(name)
        hasher.combine(suffix)
    }

    package init?(_ url: URL) {
        guard url.scheme == Self.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, host.hasPrefix("d") else { return nil }
        let parts = host.dropFirst().split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let document = Int(parts[0]), let generation = Int(parts[1]),
              let side = GitImageSide(rawValue: String(parts[2])) else { return nil }
        let path = String(components.path.drop { $0 == "/" })
        var candidates = path.isEmpty ? [] : [path]
        var name: Data?
        if let written = components.queryItems?.first(where: { $0.name == "wiki" })?.value {
            let root = String(written.drop { $0 == "/" })
            if !root.isEmpty, !candidates.contains(where: { $0.utf8.elementsEqual(root.utf8) }) { candidates.append(root) }
            // 名前もバイトで切り出す。区切りに結合文字が続いても、Swiftの文字の単位で見落とさない。
            let last = Data(written.utf8.split(separator: 47, omittingEmptySubsequences: false).last ?? [])
            if let text = String(data: last, encoding: .utf8), Self.isReadablePath(text) { name = last }
        }
        // `/` で始まるMarkdownの画像。パスに無ければ、末尾から一致する要素の多いファイルを引く。
        let site = name == nil && components.queryItems?.contains { $0.name == "site" } == true
        if site, Self.isReadablePath(path), let last = path.utf8.split(separator: 47).last { name = Data(last) }
        // Gitと作業ツリーへ分かれる前に、すべての候補を同じ規則で確かめる。
        candidates = candidates.filter(Self.isReadablePath)
        guard !candidates.isEmpty else { return nil }
        self.document = document
        self.generation = generation
        self.side = side
        self.candidates = candidates
        candidateBytes = candidates.map { Data($0.utf8) }
        self.name = name
        suffix = site && name != nil ? candidateBytes.first : nil
    }

    /// その版のMarkdownを基準にするURL。ページ側は画像の書かれたパスをこれに対して解決する。
    package static func base(document: Int, generation: Int, side: GitImageSide, markdown path: String) -> String? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "d\(document)-\(generation)-\(side.rawValue)"
        components.path = "/" + path
        return components.string
    }

    /// 画像として読んでよいルートからのパスか。Gitのツリーと作業ツリーのどちらから読む場合も、
    /// 分かれる前にこの1つの規則で、UTF-8のバイトの単位で確かめる。
    /// - 空・`/` で始まる(絶対パス)・NULと制御文字を含むものを拒む
    /// - 要素の空・`.`・`..` と、大文字小文字を問わない `.git` を拒む
    /// Swiftの文字の単位で比べると、結合文字の続く区切りや `.git` を見落とす。openat と ls-tree はバイトで読む。
    package static func isReadablePath(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        guard let first = bytes.first, first != 47, !bytes.contains(where: { $0 < 0x20 || $0 == 0x7f }) else { return false }
        return !bytes.split(separator: 47, omittingEmptySubsequences: false).contains { part in
            part.isEmpty || part.elementsEqual(".".utf8) || part.elementsEqual("..".utf8)
                || (part.count == 4 && part.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }.elementsEqual(".git".utf8))
        }
    }
}

/// 作業ツリーの画像を読んだときのファイルの状態。同じ本文のまま画像だけが替わったかを、読み直さずに確かめる。
package struct GitWorkStamp: Equatable, Sendable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanoseconds: Int
}

/// 読む前に見つけた画像。大きさを先に知り、文書の合計の上限を読む前に効かせる(`GitImageLoader`)。
package struct GitImageLocation: Sendable {
    package enum Source: Sendable, Equatable {
        /// コミットのblob。ls-tree が返したもの
        case blob(String)
        /// 作業ツリーのファイル。ルートからの相対パス
        case work(String)
    }

    package let source: Source
    /// 見つけたときの大きさ。読むのはこの大きさまで
    package let size: Int
}

/// 画像を探した結果。見つからない・大きすぎるときは `location` が nil。
package struct GitImageLookup: Sendable {
    package let location: GitImageLocation?
    /// 作業ツリーで確かめた候補のバイト列と、そのときのファイルの状態(無ければ nil)。
    /// 決まった候補まで先頭から並ぶ。同じ本文のまま画像だけが替わったかを、次の自動更新で読み直さずに確かめる。
    /// コミットから探したときは空。
    /// 名前で引いた候補(`GitImageNames.candidates`)を試した場合も、試した候補をすべて含む。同じ名前のファイルの
    /// 出入りは一覧(未追跡と削除を含む)に出るので、ここに無い候補が後から現れれば、一覧が替わって文書が進む。
    package let examined: [(path: Data, stamp: GitWorkStamp?)]
    /// 候補のどれかに実体があったが、読めなかった(大きすぎる・シンボリックリンク・通常ファイルでない・開けない)。
    /// 実体のある最初の候補で決まり、それより後の候補へは落ちない。名前で引くのは、どの候補にも実体が無いときだけ。
    package let blocked: Bool

    package init(location: GitImageLocation?, examined: [(path: Data, stamp: GitWorkStamp?)], blocked: Bool = false) {
        self.location = location
        self.examined = examined
        self.blocked = blocked
    }
}

/// その版の、名前からファイルを引く索引。Wikiリンクの短縮形(`![[a.webp]]`)と、サイトの `base` や公開フォルダを
/// 挟む `/` で始まるMarkdownの画像のように、パスで見つからない画像をMarkdownプレビュー(`MarkdownImageLookup`)と
/// 同じ順で選ぶ。
/// - `/` で始まるMarkdownの画像は、同じ名前のファイルのうち、末尾から一致する要素の多いものを先にする
/// - 同じ名前のファイルのうち、Markdownのフォルダから階層の移動が少ないものを先にする
/// - 同じ距離ならルートからのパスのUTF-8のバイト順
/// - 名前はUTF-8のバイトで照らす。大文字小文字もNFCとNFDも区別する
/// - プレビューと同じく、ドットで始まる要素を含むパスは引かない
/// - 先頭の候補が大きすぎる・シンボリックリンクなどで読めなければ、後の候補を出さずに断る(`locateImage`)
///
/// コミットはツリー、未コミット変更の作業ツリーは追跡と未追跡(無視されたものを除く)のファイルを、Gitから1回で取る。
package struct GitImageNames: Sendable {
    /// 名前 → その名前のファイルのルートからのパス。どちらもUTF-8のバイト列。
    let paths: [Data: [Data]]
    /// 出力の上限で打ち切られた。取れた範囲で引く。
    package let truncated: Bool

    /// 1つの名前で試す候補の数。実体のある最初の候補で決まる(読めなければ断り、後の候補へ落ちない)。
    /// 作業ツリーの一覧には、作業ツリーから消した追跡ファイルも入る。実体の無い候補は飛ばすので、近い順にいくつかを試す。
    package static let candidateLimit = 16

    init(paths: [Data: [Data]], truncated: Bool) {
        self.paths = paths
        self.truncated = truncated
    }

    /// Gitが `-z` で返したパスの並びから作る。最後の不完全なレコードは捨てる。
    static func parse(_ records: some Sequence<Data>, truncated: Bool) -> Self {
        var paths: [Data: [Data]] = [:]
        var seen = Set<Data>()
        for path in records {
            // 作業ツリーの一覧は、競合中のファイルを段ごとに返す。
            guard !path.isEmpty, seen.insert(path).inserted, let text = String(data: path, encoding: .utf8),
                  GitImageRequest.isReadablePath(text) else { continue }
            let parts = path.split(separator: 47, omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.first == 46 }), let name = parts.last else { continue }
            paths[Data(name), default: []].append(path)
        }
        return Self(paths: paths, truncated: truncated)
    }

    /// `name` のファイルを、`markdown`(ルートからのMarkdownのパス)のフォルダに近い順に並べる。
    /// `suffix`(`/` で始まるMarkdownの画像のパス)があれば、末尾から一致する要素の多いものをそれより先にする。
    package func candidates(named name: Data, near markdown: String, suffix: Data? = nil,
                            limit: Int = candidateLimit) -> [Data] {
        guard let found = paths[name] else { return [] }
        let folder = Array(Data(markdown.utf8).split(separator: 47, omittingEmptySubsequences: false).dropLast())
        let written = suffix.map { Array($0.split(separator: 47, omittingEmptySubsequences: false).reversed()) }
        return found.map { path in
            let parts = path.split(separator: 47, omittingEmptySubsequences: false)
            let directory = parts.dropLast()
            let common = zip(folder, directory).prefix(while: ==).count
            let length = written.map { zip($0, parts.reversed()).prefix(while: ==).count } ?? 1
            return (path: path, length: length, distance: folder.count + directory.count - 2 * common)
        }.sorted {
            if $0.length != $1.length { return $0.length > $1.length }
            return $0.distance != $1.distance ? $0.distance < $1.distance : $0.path.lexicographicallyPrecedes($1.path)
        }.prefix(limit).map(\.path)
    }
}

extension GitViewReader {
    /// その版の名前の索引を取る。Gitの起動は1回で、上限と期限は本文の取得と同じ。
    /// 出力の上限で打ち切られたら、最後の完全なレコードまでで作る。
    package func imageNames(side: GitImageSide, base: GitDiffBase) async throws -> GitImageNames {
        if side == .new, base.new == nil {
            return try await read(bytes: limits.diffBytes) { read in
                // 未追跡の画像も引く。無視されたファイルは `f` と同じく除く(依存のフォルダで上限を使い切らない)。
                // Gitはルートで動くので、パスはルートからの相対になる。
                let (data, truncated) = try read.gitPrefix(["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
                return GitImageNames.parse(Self.completeRecords(data, truncated: truncated), truncated: truncated)
            }
        }
        // ルートコミットの旧側は空なので、画像は無い。
        guard let tree = side == .old ? base.old : base.new else { return GitImageNames(paths: [:], truncated: false) }
        if tree == GitDiffBase.index {
            return try await read(bytes: limits.diffBytes) { read in
                let (data, truncated) = try read.gitPrefix(["ls-files", "-z", "--cached"])
                return GitImageNames.parse(Self.completeRecords(data, truncated: truncated), truncated: truncated)
            }
        }
        guard GitViewRead.isHash(tree) else { throw GitViewError.invalidOutput }
        return try await read(bytes: limits.diffBytes) { read in
            let (data, truncated) = try read.gitPrefix(["ls-tree", "-r", "-z", "--full-tree", tree, "--"])
            let paths = Self.completeRecords(data, truncated: truncated).compactMap { record -> Data? in
                // シンボリックリンクとサブモジュールも索引に入れる。作業ツリーの一覧(ls-files)と同じく、
                // 近い順で先に当たれば読まずに断り、後の同名へ落ちない(`locateImage` が判定する)。
                guard let tab = record.firstIndex(of: 9), record[..<tab].split(separator: 32).count == 3 else { return nil }
                return Data(record[(tab + 1)...])
            }
            return GitImageNames.parse(paths, truncated: truncated)
        }
    }

    private static func completeRecords(_ data: Data, truncated: Bool) -> [Data] {
        guard let end = data.lastIndex(of: 0) else { return [] }
        // 打ち切られていなければ、末尾は必ずレコードの区切り。
        guard truncated || end == data.index(before: data.endIndex) else { return [] }
        return data[..<end].split(separator: 0, omittingEmptySubsequences: false).map { Data($0) }
    }

    /// 要求の画像を探す。書かれたパスの候補(`request.candidates`)に無く、引く名前(`request.name`)があれば、
    /// その版の索引(`names`)から同じ名前のファイルを近い順に探す。索引は呼び出し側が版ごとに1回だけ取って使い回す。
    /// `markdown` はその版のMarkdownのルートからのパス。
    package func locateImage(_ request: GitImageRequest, markdown: String, base: GitDiffBase,
                             names: @Sendable () async -> GitImageNames?) async throws -> GitImageLookup {
        let direct = try await locateImage(request.candidates, side: request.side, base: base)
        // 書かれたパスに実体があれば、読めなくても(大きすぎる・リンクなど)名前では引かない。別のファイルを代わりに出さない。
        guard direct.location == nil, !direct.blocked, let name = request.name, let index = await names() else { return direct }
        let tried = Set(request.candidateBytes)
        let more = index.candidates(named: name, near: markdown, suffix: request.suffix)
            .filter { !tried.contains($0) }.compactMap { String(data: $0, encoding: .utf8) }
        guard !more.isEmpty else { return direct }
        // 名前で引いた候補どうしも、実体のある最初の候補で決める。上の候補が大きすぎれば、下の候補へ落ちない。
        let found = try await locateImage(more, side: request.side, base: base)
        return GitImageLookup(location: found.location, examined: direct.examined + found.examined, blocked: found.blocked)
    }
}

extension GitViewReader {
    /// Markdownが指す画像を、一覧を取得した時点の版(`base`)から探す。`candidates` は作業ツリーのルートからの
    /// 相対パスで、先に見つかったものを返す。コミットはblobから、未コミット変更の新しい側は作業ツリーから探す。
    /// 上限は既定で本文の片側と同じ512 KiB。画像の並置は `imageBytes` を渡す。
    /// 見つからない・大きすぎる・ファイルでない場合は `nil`。
    ///
    /// 中身は読まない。Gitの起動は ls-tree の1回だけで、比較元は一覧が持つので引き直さない。
    /// 作業ツリーからはGitを起動しない。
    package func locateImage(_ candidates: [String], side: GitImageSide, base: GitDiffBase,
                             limit: Int? = nil) async throws -> GitImageLookup {
        let candidates = candidates.filter(GitImageRequest.isReadablePath)
        let none = GitImageLookup(location: nil, examined: [])
        let limit = limit ?? limits.blobBytes
        guard !candidates.isEmpty else { return none }
        if side == .new, base.new == nil {
            let root = worktree.root
            return await FileIO.run {
                var examined: [(path: Data, stamp: GitWorkStamp?)] = []
                for path in candidates {
                    let entry = Self.workEntry(root: root, path: path)
                    let stamp: GitWorkStamp? = if case .file(let stamp) = entry { stamp } else { nil }
                    examined.append((Data(path.utf8), stamp))
                    // 実体のある最初の候補で決める。大きすぎる・リンク・通常ファイルでない候補の代わりに、後の候補を読まない。
                    if case .absent = entry { continue }
                    guard let stamp, stamp.size <= limit else {
                        return GitImageLookup(location: nil, examined: examined, blocked: true)
                    }
                    return GitImageLookup(location: GitImageLocation(source: .work(path), size: Int(stamp.size)),
                                          examined: examined)
                }
                return GitImageLookup(location: nil, examined: examined)
            }
        }
        // ルートコミットの旧側は空なので、画像は無い。
        guard let tree = side == .old ? base.old : base.new else { return none }
        if tree == GitDiffBase.index {
            return try await read(bytes: limits.diffBytes) { read in
                let data = try read.git(["--literal-pathspecs", "ls-files", "--stage", "-z", "--"] + candidates)
                var entries: [Data: Data] = [:]
                for record in try GitViewRead.records(data) {
                    guard let tab = record.firstIndex(of: 9) else { throw GitViewError.invalidOutput }
                    entries[Data(record[(tab + 1)...])] = record[..<tab]
                }
                guard let entry = candidates.lazy.compactMap({ entries[Data($0.utf8)] }).first else { return none }
                let fields = entry.split(separator: 32).map { String(decoding: $0, as: UTF8.self) }
                guard fields.count == 3, ["100644", "100755"].contains(fields[0]), fields[2] == "0",
                      let size = try read.blobSizes([fields[1]])[fields[1]], size <= limit else {
                    return GitImageLookup(location: nil, examined: [], blocked: true)
                }
                return GitImageLookup(location: GitImageLocation(source: .blob(fields[1]), size: size), examined: [])
            }
        }
        guard GitViewRead.isHash(tree) else { throw GitViewError.invalidOutput }
        return try await read(bytes: limits.diffBytes) { read in
            // ls-tree はパスをワイルドカードとして読まない。パスはバイト列のまま照らす(NFCとNFDだけが違う名前を混同しない)。
            // 実体のある最初の候補で決める。通常ファイルのblobでないか大きすぎれば、後の候補へ落ちずに断る。
            let records = try GitViewRead.records(read.git(["ls-tree", "-z", "-l", "--full-tree", tree, "--"] + candidates))
            var entries: [Data: (id: String, size: Int)?] = [:]
            for record in records {
                guard let tab = record.firstIndex(of: 9) else { continue }
                let fields = record[..<tab].split(separator: 32).map { String(decoding: $0, as: UTF8.self) }
                let readable = fields.count == 4 && (fields[0] == "100644" || fields[0] == "100755") && fields[1] == "blob"
                    && GitViewRead.isHash(fields[2])
                // 読めない実体も、値が nil のキーとして残す(代入の nil はキーを消すので updateValue を使う)。
                entries.updateValue(readable ? Int(fields[3]).map { (fields[2], $0) } : nil, forKey: Data(record[(tab + 1)...]))
            }
            guard let found = candidates.lazy.compactMap({ entries[Data($0.utf8)] }).first else { return none }
            guard let entry = found, entry.size <= limit else {
                return GitImageLookup(location: nil, examined: [], blocked: true)
            }
            return GitImageLookup(location: GitImageLocation(source: .blob(entry.id), size: entry.size), examined: [])
        }
    }

    /// 見つけた画像を読む。読むのは見つけたときの大きさまでで、それより大きくなっていれば読まずに `nil`。
    /// blobは cat-file の1回、作業ツリーはGitを起動しない。
    package func readImage(_ location: GitImageLocation) async throws -> Data? {
        switch location.source {
        case .blob(let id):
            guard GitViewRead.isHash(id) else { throw GitViewError.invalidOutput }
            // 出力の上限も見つけたときの大きさにする。超えたら読み続けずに止める。
            return try await read(bytes: location.size + 1) { read in
                let data = try read.git(["cat-file", "blob", id])
                guard data.count == location.size else { throw GitViewError.invalidOutput }
                return data
            }
        case .work(let path):
            return try await read(bytes: location.size + 1) { read in
                do {
                    return try read.workFile(root: worktree.root, path: path, limit: location.size, allowsBinary: true)
                } catch BlobError.tooLarge, BlobError.unreadable { return nil }
            }
        }
    }

    /// 探して読む(テストと、上限を数えない読み込み用)。
    package func image(_ candidates: [String], side: GitImageSide, base: GitDiffBase) async throws -> Data? {
        guard let location = try await locateImage(candidates, side: side, base: base).location else { return nil }
        return try await readImage(location)
    }

    /// 作業ツリーの画像のファイルの状態。読めない・通常のファイルでないパスは含めない。キーはパスのバイト列。
    /// 開き方は画像を読むときと同じ(途中のシンボリックリンクをたどらない)。
    package func workStamps(_ paths: [Data]) async -> [Data: GitWorkStamp] {
        let root = worktree.root
        return await FileIO.run {
            var stamps: [Data: GitWorkStamp] = [:]
            for bytes in paths {
                guard let path = String(data: bytes, encoding: .utf8), path.utf8.elementsEqual(bytes),
                      let stamp = Self.workStamp(root: root, path: path) else { continue }
                stamps[bytes] = stamp
            }
            return stamps
        }
    }

    private static func workStamp(root: URL, path: String) -> GitWorkStamp? {
        if case .file(let stamp) = workEntry(root: root, path: path) { stamp } else { nil }
    }

    private enum WorkEntry {
        /// そのパスに何も無い(途中の要素がファイルの場合も含む)。
        case absent
        /// 何かあるが、画像として開けない。シンボリックリンク(途中の要素を含む)・通常ファイルでない・権限など。
        case unreadable
        case file(GitWorkStamp)
    }

    private static func workEntry(root: URL, path: String) -> WorkEntry {
        guard GitImageRequest.isReadablePath(path) else { return .unreadable }
        let handle: FileHandle
        do {
            handle = try openWorkFile(root: root, path: path)
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ENOTDIR {
            return .absent
        } catch {
            return .unreadable
        }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        return .file(GitWorkStamp(device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
                                  seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec))
    }
}

private enum BlobError: Error { case binary, unreadable, tooLarge }

extension GitViewReader {
    /// 作業ツリーのファイルを読む量の上限。`nil` なら読まずに断る。開いた fd の大きさ `size` で決める。
    /// - 本文は、上限を超えていてもバイナリか大きすぎるかを見分けるため、先頭8,000バイトまで読む
    /// - 画像(`allowsBinary`)は中身で種類を見分けないので、上限を超えていれば読まない。
    ///   上限は探したときに確保した大きさなので、確保した量より多くは読まない(3周目の4)
    /// - SVGの本文(`probesOversize` が false)も、上限を超えていれば読まない。並置の画像として読む前に、
    ///   大きすぎる画像の中身を読まないため
    /// - 上限の内なら上限 + 1 まで。読む間に伸びたことを見分ける
    package static func workReadLength(size: Int64, limit: Int, allowsBinary: Bool, probesOversize: Bool = true) -> Int? {
        guard size > limit else { return limit + 1 }
        return allowsBinary || !probesOversize ? nil : min(8_000, limit + 1)
    }

    /// 削除済みのファイルでも親フォルダが残っていれば一覧を開ける。ファイル自体は開かない。
    package func listingDestination(path: String, isFolder: Bool) throws -> PathDestination {
        try checkIdentity()
        let url = root.appending(path: path, directoryHint: isFolder ? .isDirectory : .notDirectory)
        if isFolder || path.utf8.contains(47) {
            let folder = isFolder ? path : (path as NSString).deletingLastPathComponent
            let handle = try Self.openWorkFile(root: worktree.root, path: folder, directoryOnly: true)
            try handle.close()
        } else {
            let fd = Darwin.open(worktree.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            close(fd)
        }
        return isFolder ? .directory(url) : .file(url)
    }

    // 差分とエディターで同じ fd の開き方を使う。パスを事前に検査してから開き直すと、
    // その間に途中のフォルダがリンクへ変わった場合に作業ツリー外を読んでしまう。
    static func openWorkFile(root: URL, path: String, directoryOnly: Bool = false) throws -> FileHandle {
        // 区切りに結合文字が続いても、openat と同じバイト単位で相対パスを確かめる。
        guard !path.utf8.contains(0), !path.utf8.split(separator: 47, omittingEmptySubsequences: false).contains(where: {
            $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8)
        }) else { throw GitViewError.invalidOutput }
        // macOS の /var などルートより上のリンクは許す。
        let directory = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        let flags = O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_NOCTTY
        let fd = openat(directory, path, directoryOnly ? flags | O_DIRECTORY : flags)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

private extension GitViewRead {
    // 削除後に同名で作り直した未追跡ファイルには新旧を比較した numstat がない。
    // Myers 法で増減の合計が上限に収まるかだけを調べ、差分の復元用の履歴は持たない。
    func exceedsChangeLimit(old: Data, new: Data, limit: Int) throws -> Bool {
        var ids = [ArraySlice<UInt8>: Int]()
        func rows(_ bytes: [UInt8]) -> [Int] {
            var result = [Int]()
            var start = 0
            for i in bytes.indices where bytes[i] == 10 || i == bytes.count - 1 {
                let line = bytes[start...i]
                if let id = ids[line] { result.append(id) }
                else {
                    result.append(ids.count)
                    ids[line] = ids.count
                }
                start = i + 1
            }
            return result
        }
        let a = rows(Array(old)), b = rows(Array(new))
        if abs(a.count - b.count) > limit { return true }
        let offset = limit + 1
        var furthest = Array(repeating: 0, count: 2 * limit + 3)
        for edits in 0...limit {
            try check()
            for diagonal in stride(from: -edits, through: edits, by: 2) {
                let k = offset + diagonal
                let insert = diagonal == -edits || (diagonal != edits && furthest[k - 1] < furthest[k + 1])
                var x = insert ? furthest[k + 1] : furthest[k - 1] + 1
                var y = x - diagonal
                while x < a.count && y < b.count && a[x] == b[y] { x += 1; y += 1 }
                if x >= a.count && y >= b.count { return false }
                furthest[k] = x
            }
        }
        return true
    }

    /// blobの大きさ。blobでないものと、リポジトリに無いものは含めない。中身は読まない。
    func blobSizes(_ ids: [String]) throws -> [String: Int] {
        guard !ids.isEmpty else { return [:] }
        guard ids.allSatisfy(Self.isHash) else { throw GitViewError.invalidOutput }
        let input = Data((ids.joined(separator: "\n") + "\n").utf8)
        let headers = try Self.records(git(["cat-file", "--batch-check"], input: input), separator: 10)
        guard headers.count == ids.count else { throw GitViewError.invalidOutput }
        var sizes: [String: Int] = [:]
        for (id, header) in zip(ids, headers) {
            let parts = header.split(separator: 32)
            guard parts.first?.elementsEqual(id.utf8) == true else { throw GitViewError.invalidOutput }
            if parts.count == 2, parts[1].elementsEqual("missing".utf8) { continue }
            guard parts.count == 3, let size = Int(String(decoding: parts[2], as: UTF8.self)), size >= 0 else {
                throw GitViewError.invalidOutput
            }
            if parts[1].elementsEqual("blob".utf8) { sizes[id] = size }
        }
        return sizes
    }

    func blobs(_ ids: [String], limit: Int) throws -> [String: Data] {
        guard !ids.isEmpty else { return [:] }
        guard ids.allSatisfy(Self.isHash) else { throw GitViewError.invalidOutput }
        let input = Data((ids.joined(separator: "\n") + "\n").utf8)
        // 大きな blob をメモリに載せる前に型とサイズを調べる。パスを stdin に渡さないので改行も扱える。
        let headers = try Self.records(git(["cat-file", "--batch-check"], input: input), separator: 10)
        guard headers.count == ids.count else { throw GitViewError.invalidOutput }
        var sizes: [Int] = []
        for (id, header) in zip(ids, headers) {
            let parts = header.split(separator: 32)
            guard parts.count == 3, parts[0].elementsEqual(id.utf8),
                  let size = Int(String(decoding: parts[2], as: UTF8.self)), size >= 0 else { throw GitViewError.invalidOutput }
            guard parts[1].elementsEqual("blob".utf8) else { throw BlobError.binary }
            guard size <= limit else { throw BlobError.tooLarge }
            sizes.append(size)
        }
        var data = try git(["cat-file", "--batch"], input: input)
        var result: [String: Data] = [:]
        for (i, id) in ids.enumerated() {
            guard let end = data.firstIndex(of: 10), data[..<end] == headers[i] else { throw GitViewError.invalidOutput }
            data = data[(end + 1)...]
            let size = sizes[i]
            guard data.count > size, data[data.startIndex + size] == 10 else { throw GitViewError.invalidOutput }
            result[id] = data.prefix(size)
            data = data.dropFirst(size + 1)
        }
        guard data.isEmpty else { throw GitViewError.invalidOutput }
        return result
    }

    func workFile(root: URL, path: String, limit: Int, allowsBinary: Bool = false,
                  probesOversize: Bool = true) throws -> Data {
        guard let handle = try? GitViewReader.openWorkFile(root: root, path: path) else { throw BlobError.unreadable }
        defer { try? handle.close() }
        // FIFO に差し替わった場合も open で待たず、開いた fd が通常ファイルかを調べる。
        let fd = handle.fileDescriptor
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw BlobError.unreadable }
        // 読み込み中に伸びた場合も上限 + 1 まで。切れた本文を完全な変更として渡さない。
        guard let maxRead = GitViewReader.workReadLength(size: Int64(info.st_size), limit: limit, allowsBinary: allowsBinary,
                                                         probesOversize: probesOversize) else { throw BlobError.tooLarge }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while bytes.count < maxRead {
            try check()
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, min($0.count, maxRead - bytes.count)) }
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { throw BlobError.unreadable }
            if n == 0 { break }
            bytes.append(contentsOf: buffer.prefix(n))
        }
        if !allowsBinary, bytes.prefix(8_000).contains(0) { throw BlobError.binary }
        guard info.st_size <= limit, bytes.count <= limit else { throw BlobError.tooLarge }
        guard bytes.count == info.st_size else { throw BlobError.unreadable }
        return bytes
    }
}
