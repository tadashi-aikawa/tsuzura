import Foundation
import TsuzuraCore

/// タブと分割の保存先。ほかのプロセスや新しい版が書いた並びを、黙って上書きしない。
@MainActor
final class SavedTabsStore {
    /// タブの順番と分割。このプロセスの中だけで通じるペインの番号で比べ、フォルダの移動と並べ替えを区別する。
    typealias Layout = [PaneTree<UUID>]
    nonisolated static let key = "tabs"
    /// 読めない保存を退けておくキー。最後の1つだけを残す。
    nonisolated static let unreadableKey = "unreadableTabs"

    private let defaults: UserDefaults
    /// このプロセスが最後に読んだか書いた並び。
    private var known: SavedTabs?
    private var knownData: Data?
    var knownLayout: Layout = []

    init(defaults: UserDefaults) { self.defaults = defaults }

    func load(lastDirectoryPath: String?, home: URL) -> SavedTabs {
        let saved: SavedTabs
        // 別のプロセスが書く前後の値を混ぜないよう、1度だけ取り出す。
        let value = defaults.object(forKey: Self.key)
        if case .tabs(let stored) = read(value) {
            saved = stored
            knownData = value as? Data
        } else {
            saved = .single(lastDirectoryPath: lastDirectoryPath, home: home)
        }
        known = saved
        return saved
    }

    /// 上限を超えていて保存できない並びなら false を返す。
    func save(_ saved: SavedTabs, layout: Layout) -> Bool {
        guard saved != known else { knownLayout = layout; return true }
        guard let data = saved.encoded() else { return false }
        let value = defaults.object(forKey: Self.key)
        if value as? Data != knownData {
            // このプロセスが読み書きしたあとに別のプロセスが書いたか、書き換えられない保存が残っている。
            switch read(value) {
            case .newerVersion, .oversized: return true
            case .tabs where layout == knownLayout: return true
            default: break
            }
        }
        defaults.set(data, forKey: Self.key)
        known = saved
        knownData = data
        knownLayout = layout
        return true
    }

    private func read(_ value: Any?) -> SavedTabs.Stored? {
        guard let value else { return nil }
        let stored = (value as? Data).map(SavedTabs.read) ?? .unreadable
        if case .unreadable = stored {
            defaults.set(value, forKey: Self.unreadableKey)
            defaults.set(nil, forKey: Self.key)
        }
        return stored
    }
}
