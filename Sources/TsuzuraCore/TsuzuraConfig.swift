import Foundation
import TOMLKit

package struct TsuzuraConfig: Sendable {
    package enum Appearance: String, Sendable {
        case system, light, dark
    }

    package var appearance: Appearance = .system
    package enum FontTarget: String, CaseIterable, Sendable {
        case editor, list, preview, markdown
        case gitDiff = "git_diff", gitSidebar = "git_sidebar", gitGraph = "git_graph"
    }

    package struct FontSetting: Equatable, Sendable {
        package var families: [String]
        package var size: Double?

        package init(families: [String] = [], size: Double? = nil) {
            self.families = families
            self.size = size
        }

        package init(family: String, size: Double? = nil) {
            self.init(families: [family], size: size)
        }
    }

    package var fonts: [FontTarget: FontSetting] = [:]
    package var globalHotKey: GlobalHotKey?
    package var grepCommand: String?
    package var gitRepositoryParents: [URL] = []
    /// Gitビューのコミットグラフの作者の画像(`[[git.authors]]`)。読めない行は飛ばし、残りを使う。
    package var gitAuthors: [GitAuthorFaces.Author] = []
    package var autoFetchFolders: [URL] = []

    package var errors: [LoadError] = []

    package init() {}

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
        try loadIfPresent(from: url, home: home) ?? Self()
    }

    /// 設定ファイルが無ければ `nil`。上書きの保存は途中で空になるので、空のファイルも無いものとして扱う。
    package static func loadIfPresent(from url: URL, home: URL) throws(LoadError) -> Self? {
        func fileError(_ reason: String) -> LoadError {
            .file(path: displayPath(url.path, home: home.path), reason: reason)
        }

        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            if isBrokenSymlink(url) { throw fileError("シンボリックリンクのリンク先がありません") }
            return nil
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

        guard !text.allSatisfy(\.isWhitespace) else { return nil }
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

        func autoFetchFolders() throws(LoadError) -> [URL] {
            guard let value = root["git"]?.tomlValue.table?["auto_fetch_folders"] else { return [] }
            let key = "[git] の auto_fetch_folders"
            guard let array = value.tomlValue.array else { throw fileError("\(key) はフォルダの配列で指定してください") }
            var folders: [URL] = []
            for (i, item) in array.enumerated() {
                guard let path = item.tomlValue.string, !path.utf8.contains(0),
                      path.hasPrefix("/") || path.hasPrefix("~/"),
                      !path.split(separator: "/").contains("..") else {
                    throw fileError("\(key) の\(i + 1)件目には絶対パスか ~/ で始まるパスを指定してください。.. は使えません")
                }
                let url = path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))) : URL(filePath: path)
                // 起動後にリンク先が変わっても、新しいフォルダを自動で信頼しない。
                let folder = url.resolvingSymlinksInPath()
                var directory: ObjCBool = false
                guard folder.path != "/", FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory),
                      directory.boolValue else {
                    throw fileError("\(key) の\(i + 1)件目には / 以外の存在するフォルダを指定してください")
                }
                folders.append(folder)
            }
            return folders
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
        if let section = root["fonts"] {
            if let fonts = section.tomlValue.table {
                for target in FontTarget.allCases {
                    guard let entry = fonts[target.rawValue] else { continue }
                    let key = "[fonts] の \(target.rawValue)"
                    guard let table = entry.tomlValue.table else {
                        config.errors.append(fileError("\(key) がテーブルではありません"))
                        continue
                    }
                    var setting = FontSetting()
                    if let family = table["family"] {
                        let value = family.tomlValue
                        let names = value.array?.map { $0.tomlValue.string } ?? [value.string]
                        if names.isEmpty {
                            config.errors.append(fileError("\(key).family にフォントを1つ以上指定してください"))
                        }
                        for (index, raw) in names.enumerated() {
                            if let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil {
                                setting.families.append(name)
                            } else {
                                let position = value.array == nil ? "" : " の\(index + 1)件目"
                                config.errors.append(fileError("\(key).family\(position) にフォントのファミリー名を指定してください"))
                            }
                        }
                    }
                    if let size = table["size"] {
                        let value = size.tomlValue
                        if let points = value.double ?? value.int.map({ Double($0) }),
                           points.isFinite, (8...32).contains(points) {
                            setting.size = points
                        } else {
                            config.errors.append(fileError("\(key).size に8〜32の数値を指定してください"))
                        }
                    }
                    if setting != FontSetting() { config.fonts[target] = setting }
                }
            } else {
                config.errors.append(fileError("[fonts] がテーブルではありません"))
            }
        }
        if let parents = root["git"]?.tomlValue.table?["repository_parents"] {
            if let array = parents.tomlValue.array {
                for (index, value) in array.enumerated() {
                    guard let path = value.tomlValue.string, !path.utf8.contains(0),
                          path.hasPrefix("/") || path.hasPrefix("~/") else {
                        config.errors.append(fileError("[git] の repository_parents の\(index + 1)件目には / か ~/ で始まるパスを指定してください"))
                        continue
                    }
                    config.gitRepositoryParents.append(path.hasPrefix("~/")
                        ? home.appending(path: String(path.dropFirst(2)), directoryHint: .isDirectory)
                        : URL(filePath: path, directoryHint: .isDirectory))
                }
            } else {
                config.errors.append(fileError("[git] の repository_parents は配列で指定してください"))
            }
        }
        do { config.globalHotKey = try globalHotKey() } catch { config.errors.append(error) }
        do { config.grepCommand = try grepCommand() } catch { config.errors.append(error) }
        do { config.autoFetchFolders = try autoFetchFolders() } catch { config.errors.append(error) }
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
