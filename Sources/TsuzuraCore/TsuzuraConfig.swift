import Foundation
import TOMLKit

package struct TsuzuraConfig: Sendable {
    package enum Appearance: String, Sendable {
        case system, light, dark
    }

    package var appearance: Appearance = .system
    package var globalHotKey: GlobalHotKey?
    package var grepCommand: String?
    /// Gitビューのコミットグラフの作者の画像(`[[git.authors]]`)。読めない行は飛ばし、残りを使う。
    package var gitAuthors: [GitAuthorFaces.Author] = []

    package var errors: [LoadError] = []

    package enum LoadError: LocalizedError, Equatable {
        case file(path: String, reason: String)
        case invalidGlobalHotKey

        package var errorDescription: String? {
            switch self {
            case let .file(path, reason): "設定ファイルを読めません: \(path): \(reason)"
            case .invalidGlobalHotKey: "グローバルホットキーの指定を読めません"
            }
        }
    }

    package static func fileURL(in home: URL) -> URL {
        home.appending(path: ".config/tsuzura/config.toml", directoryHint: .notDirectory)
    }

    package static func load(from url: URL, home: URL) throws(LoadError) -> Self {
        func fileError(_ reason: String) -> LoadError {
            .file(path: displayPath(url.path, home: home.path), reason: reason)
        }

        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            if isBrokenSymlink(url) { throw fileError("シンボリックリンクのリンク先がありません") }
            return Self()
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw fileError("読み取り権限がありません")
        } catch {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                throw fileError("パスがフォルダです")
            }
            let failure = error as NSError
            throw fileError(failure.localizedFailureReason ?? failure.localizedDescription)
        }

        let root: TOMLTable
        do {
            root = try TOMLTable(string: text)
        } catch let error as TOMLParseError {
            throw fileError("TOMLの\(error.source.begin.line)行目: \(error.description)")
        } catch {
            throw fileError(error.localizedDescription)
        }
        func appearance() throws(LoadError) -> Appearance {
            guard let section = root["appearance"] else { return .system }
            guard let table = section.tomlValue.table else { throw fileError("[appearance] がテーブルではありません") }
            guard let value = table["mode"] else { return .system }
            guard let mode = value.tomlValue.string.flatMap(Appearance.init(rawValue:)) else {
                throw fileError("[appearance] の mode には system、light、dark のいずれかを指定してください")
            }
            return mode
        }
        func globalHotKey() throws(LoadError) -> GlobalHotKey? {
            guard let hotkey = root["hotkey"] else { return nil }
            guard let table = hotkey.tomlValue.table else { throw fileError("[hotkey] がテーブルではありません") }
            guard let global = table["global"] else { return nil }
            guard let specification = global.tomlValue.string, let key = GlobalHotKey(specification) else {
                throw .invalidGlobalHotKey
            }
            return key
        }
        func grepCommand() throws(LoadError) -> String? {
            guard let grep = root["grep"] else { return nil }
            guard let table = grep.tomlValue.table else { throw fileError("[grep] がテーブルではありません") }
            guard let value = table["command"] else { return nil }
            guard let path = value.tomlValue.string, !path.utf8.contains(0),
                  path.hasPrefix("/") || path.hasPrefix("~/") else {
                throw fileError("[grep] の command には実行ファイルの絶対パスか ~/ で始まるパスを指定してください")
            }
            return path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))).path : path
        }

        // 1件ずつ確かめ、読めない行だけを飛ばす。1行の書き間違いで、ほかの作者の画像まで消さない。
        func gitAuthors() throws(LoadError) -> ([GitAuthorFaces.Author], [LoadError]) {
            guard let git = root["git"] else { return ([], []) }
            guard let table = git.tomlValue.table else { throw fileError("[git] がテーブルではありません") }
            guard let value = table["authors"] else { return ([], []) }
            guard let array = value.tomlValue.array else { throw fileError("[[git.authors]] が配列ではありません") }
            var authors: [GitAuthorFaces.Author] = []
            var errors: [LoadError] = []
            for (i, item) in array.enumerated() {
                func entryError(_ reason: String) -> LoadError { fileError("[[git.authors]] の\(i + 1)件目: \(reason)") }
                guard let entry = item.tomlValue.table else { errors.append(entryError("テーブルではありません")); continue }
                let email = entry["email"]
                let name = entry["name"]
                guard (email == nil) != (name == nil) else {
                    errors.append(entryError("email か name のどちらか1つを指定してください"))
                    continue
                }
                guard let text = (email ?? name)?.tomlValue.string, !text.isEmpty, !text.utf8.contains(0) else {
                    errors.append(entryError("\(email == nil ? "name" : "email") には空でない文字列を指定してください"))
                    continue
                }
                guard let image = entry["image"]?.tomlValue.string.flatMap({ GitAuthorFaces.source($0, home: home) }) else {
                    errors.append(entryError("image には / か ~/ で始まるパスか、https:// で始まるURLを指定してください"))
                    continue
                }
                authors.append(.init(key: email == nil ? .name(text) : .email(text), image: image))
            }
            return (authors, errors)
        }

        var config = Self()
        do { config.appearance = try appearance() } catch { config.errors.append(error) }
        do { config.globalHotKey = try globalHotKey() } catch { config.errors.append(error) }
        do { config.grepCommand = try grepCommand() } catch { config.errors.append(error) }
        do {
            let (authors, errors) = try gitAuthors()
            config.gitAuthors = authors
            config.errors += errors
        } catch { config.errors.append(error) }
        return config
    }

    private static func isBrokenSymlink(_ url: URL) -> Bool {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeSymbolicLink else { return false }
        return !manager.fileExists(atPath: url.path)
    }
}
