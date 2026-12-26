import Foundation

/// 外から渡されたURLを、どのパスをどう開くかへ読む。
public enum ExternalOpenRequest: Equatable, Sendable {
    /// パスへ移る。ファイルなら親フォルダでそのファイルにカーソルを合わせる。`open -a TSUZURA <パス>` やFinderから届く。
    case reveal(String)
    /// ファイルの親フォルダへ移り、編集できるファイルなら編集画面で開く。`line` があればその行へカーソルを置く。
    /// `tsuzura://edit?path=<絶対パス>` か `tsuzura://edit?path=<絶対パス>&line=<行>` で届く。
    case edit(String, line: Int? = nil)
    /// 画像・動画・音声・3Dモデルを、右隣のタブにいっぱいに表示する。`tsuzura://view?path=<絶対パス>` で届く。
    case view(String)

    public static let scheme = "tsuzura"

    /// 読めないURLは `nil`。
    /// - `tsuzura` のURLは、ホストが `edit` か `view` で、問い合わせが `path` だけのときに受ける。`edit` は `path` と `line` の1つずつも受ける。
    ///   ユーザー名・パスワード・ポートの付いたものは受けない。`path` は `/` で始まり `.` `..` を含まない値、`line` は先頭に0を付けない1〜9桁の正の整数に限る。
    ///   ほかのページやアプリからも開けるURLなので、形の外れたものは黙って捨てる。`line` だけを捨てて開くこともしない。
    public init?(url: URL) {
        if url.isFileURL {
            self = .reveal(url.path(percentEncoded: false))
            return
        }
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host == "edit" || components.host == "view",
              components.user == nil, components.password == nil, components.port == nil,
              components.path.isEmpty,
              components.fragment == nil,
              let items = components.queryItems,
              [["path"], ["line", "path"]].contains(items.map(\.name).sorted()),
              let path = items.first(where: { $0.name == "path" })?.value,
              path.utf8.first == UInt8(ascii: "/"),
              !path.contains("\0"),
              // パス入力は `..` をファイルシステムより先に畳むので、シンボリックリンクの先と別の親を指しうる。正規化済みのパスだけを受ける。
              // 区切りはパス入力と同じくUTF-8のバイトで探す。文字単位では、直後の結合文字と一体になった `/` を見落とす。
              !path.utf8.split(separator: UInt8(ascii: "/")).contains(where: { $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) })
        else { return nil }
        let line = items.first { $0.name == "line" }
        if components.host == "view" {
            guard line == nil else { return nil }
            self = .view(path)
            return
        }
        guard let line else { self = .edit(path); return }
        guard let value = line.value, value.range(of: "^[1-9][0-9]{0,8}\\z", options: .regularExpression) != nil,
              let number = Int(value) else { return nil }
        self = .edit(path, line: number)
    }
}
