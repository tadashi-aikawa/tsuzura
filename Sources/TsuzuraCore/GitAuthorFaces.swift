import Foundation

/// Gitビューのコミットグラフの作者の画像。設定の `[[git.authors]]` から作り、作者のメールアドレスか名前で引く。
/// 画像を読むのはアプリの側で、ここは照らし方と画像の出どころだけを持つ。
package struct GitAuthorFaces: Sendable, Equatable {
    /// 画像の出どころ。ファイルは絶対パス(`~/` は展開済み)、URLは https。
    package enum Source: Hashable, Sendable {
        case file(String)
        case url(URL)
    }

    /// 設定の1件。メールアドレスか名前のどちらか1つで作者を指す。
    package struct Author: Equatable, Sendable {
        package enum Key: Equatable, Sendable {
            case email(String)
            case name(String)
        }
        package let key: Key
        package let image: Source

        package init(key: Key, image: Source) {
            self.key = key
            self.image = image
        }
    }

    /// 画像の出どころ。同じ出どころを書いた作者どうしは1つを共有する。添字が画像の番号。
    package private(set) var sources: [Source] = []
    private var byEmail: [String: Int] = [:]
    private var byName: [String: Int] = [:]

    package init(_ authors: [Author] = []) {
        var index: [Source: Int] = [:]
        func number(_ image: Source) -> Int {
            if let known = index[image] { return known }
            index[image] = sources.count
            sources.append(image)
            return sources.count - 1
        }
        // 同じ作者を2回書いたら先の行を使う(parliamentの `commitAuthorFaces` と同じ)。
        // 使わない後の行の画像は登録しない。URLなら読まずに済む。
        for author in authors {
            switch author.key {
            case .email(let email):
                let key = Self.emailKey(email)
                if byEmail[key] == nil { byEmail[key] = number(author.image) }
            case .name(let name):
                if byName[name] == nil { byName[name] = number(author.image) }
            }
        }
    }

    package var isEmpty: Bool { sources.isEmpty }

    /// 作者の画像の番号。メールアドレスの指定を名前より優先する。名前は大文字小文字も区別して完全に一致したものだけ。
    package func face(email: String, name: String) -> Int? {
        if !email.isEmpty, let number = byEmail[Self.emailKey(email)] { return number }
        guard !name.isEmpty else { return nil }
        return byName[name]
    }

    // メールアドレスは大文字小文字を区別しない。Gitの作者のアドレスは書いた人やツールで大文字が混じることがある。
    // 名前のほうはタダシの決定で完全一致にしている。
    private static func emailKey(_ email: String) -> String { email.lowercased() }

    /// 設定の `image` の値。`/` か `~/` で始まるパスと、httpsのURLを受ける。それ以外は nil。
    /// http は受けない。App Transport Securityがアプリの通信を拒むので、書けても画像が出ない。
    package static func source(_ value: String, home: URL) -> Source? {
        guard !value.isEmpty, !value.utf8.contains(0) else { return nil }
        if value.hasPrefix("/") { return .file(value) }
        if value.hasPrefix("~/") { return .file(home.appending(path: String(value.dropFirst(2))).path) }
        guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return .url(url)
    }
}

extension GitCommitGraph {
    /// 各コミットへ作者の画像の番号を付ける。ページは番号で画像を引く。設定が空なら全部外す。
    package mutating func assignFaces(_ faces: GitAuthorFaces) {
        for i in commits.indices {
            commits[i].face = faces.isEmpty ? nil : faces.face(email: commits[i].email, name: commits[i].author)
        }
    }
}
