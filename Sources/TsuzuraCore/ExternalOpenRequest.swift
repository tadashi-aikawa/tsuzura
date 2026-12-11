import Foundation

/// 外から渡されたURLを、どのパスをどう開くかへ読む。
public enum ExternalOpenRequest: Equatable, Sendable {
    /// パスへ移る。ファイルなら親フォルダでそのファイルにカーソルを合わせる。`open -a TSUZURA <パス>` やFinderから届く。
    case reveal(String)
    /// ファイルの親フォルダへ移り、編集できるファイルなら編集画面で開く。`tsuzura://edit?path=<絶対パス>` で届く。
    case edit(String)

    public static let scheme = "tsuzura"

    /// 読めないURLは `nil`。
    /// - `tsuzura` のURLは、ホストが `edit` で、問い合わせが `path` の1つだけ、値が `/` で始まり `.` `..` を含まないときだけ受ける。
    ///   ほかのページやアプリからも開けるURLなので、形の外れたものは黙って捨てる。
    public init?(url: URL) {
        if url.isFileURL {
            self = .reveal(url.path(percentEncoded: false))
            return
        }
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host == "edit",
              components.path.isEmpty,
              components.fragment == nil,
              let items = components.queryItems, items.count == 1,
              items[0].name == "path",
              let path = items[0].value,
              path.utf8.first == UInt8(ascii: "/"),
              !path.contains("\0"),
              // パス入力は `..` をファイルシステムより先に畳むので、シンボリックリンクの先と別の親を指しうる。正規化済みのパスだけを受ける。
              // 区切りはパス入力と同じくUTF-8のバイトで探す。文字単位では、直後の結合文字と一体になった `/` を見落とす。
              !path.utf8.split(separator: UInt8(ascii: "/")).contains(where: { $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) })
        else { return nil }
        self = .edit(path)
    }
}
