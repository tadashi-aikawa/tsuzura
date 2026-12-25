import CoreGraphics
import Foundation

/// 次の起動で元に戻す、タブの並びと分割。UserDefaultsにJSONで保存する。
package struct SavedTabs: Codable, Equatable, Sendable {
    /// 前の版で読めない形に変えたら上げる。
    static let currentVersion = 1

    package struct Pane: Codable, Equatable, Sendable {
        package var path: String
        package var cursorPath: String?
        package var sortOrder = PaneSortOrder.standard
        package var showsHiddenFiles = true
    }

    package struct Tab: Codable, Equatable, Sendable {
        package var layout: PaneTree<Pane>
        /// 操作中のペインの、`layout.panes` での番号。
        package var activePane: Int

        package init(layout: PaneTree<Pane>, activePane: Int) {
            self.layout = layout
            self.activePane = activePane
        }

        fileprivate var isValid: Bool {
            let panes = layout.panes
            return panes.indices.contains(activePane) && layout.hasValidFractions
                && panes.allSatisfy { $0.path.utf8.first == UInt8(ascii: "/") && !$0.path.utf8.contains(0) }
        }
    }

    private var version = Self.currentVersion
    package private(set) var tabs: [Tab]
    package private(set) var selectedTab: Int

    package init(tabs: [Tab], selectedTab: Int) {
        self.tabs = tabs
        self.selectedTab = selectedTab
    }

    // 壊れた保存から際限なくペインを作り、起動できなくなるのを防ぐ。
    static let maximumBytes = 4 << 20
    static let maximumTabs = 500
    static let maximumPanes = 1000
    static let maximumDepth = 100
    /// 1つのタブの分割を、最小の大きさで並べたときの幅と高さ。
    static let maximumTabLength: CGFloat = 10_000

    private var isWithinLimits: Bool {
        tabs.count <= Self.maximumTabs && tabs.reduce(0) { $0 + $1.layout.panes.count } <= Self.maximumPanes
            && tabs.allSatisfy {
                let minimum = $0.layout.minimum
                return $0.layout.depth <= Self.maximumDepth && max(minimum.width, minimum.height) <= Self.maximumTabLength
            }
    }

    package enum Stored: Equatable {
        case tabs(SavedTabs)
        /// 新しい版の保存。このアプリからは書き換えない。
        case newerVersion
        /// 大きすぎて、新しい版かどうかを確かめられない保存。書き換えない。
        case oversized
        /// 壊れているか、タブや分割の上限を超えている保存。
        case unreadable
    }

    private struct Header: Decodable { var version: Int }

    package static func read(_ data: Data) -> Stored {
        let decoder = JSONDecoder()
        guard data.count <= maximumBytes else { return .oversized }
        guard let header = try? decoder.decode(Header.self, from: data) else { return .unreadable }
        if header.version > currentVersion { return .newerVersion }
        guard header.version == currentVersion, let saved = try? decoder.decode(Self.self, from: data), saved.isWithinLimits,
              saved.tabs.indices.contains(saved.selectedTab), saved.tabs.allSatisfy(\.isValid) else { return .unreadable }
        return .tabs(saved)
    }

    /// 次の起動で読める大きさなら、保存する形にする。
    package func encoded() -> Data? {
        guard isWithinLimits, let data = try? JSONEncoder().encode(self), data.count <= Self.maximumBytes else { return nil }
        return data
    }

    /// タブの保存を読めないときに開く1タブ・1ペイン。最後のフォルダが無ければホームを開く。
    package static func single(lastDirectoryPath: String?, home: URL) -> Self {
        func single(_ path: String) -> Self {
            Self(tabs: [Tab(layout: .pane(Pane(path: path)), activePane: 0)], selectedTab: 0)
        }
        if let lastDirectoryPath {
            let last = single(lastDirectoryPath)
            if last.tabs[0].isValid { return last }
        }
        return single(home.path)
    }
}
