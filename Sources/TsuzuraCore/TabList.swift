public enum TabCommand: Equatable, Sendable {
    case new, reopen, next, previous, close, number(Int)

    package static func shortcut(_ key: KeyStroke?) -> Self? {
        if let key, key.modifiers == .command, key.key.count == 1,
           let number = Int(key.key), (1...9).contains(number) {
            return .number(number)
        }
        return switch key {
        case KeyStroke("t", modifiers: .command): .new
        case KeyStroke("t", modifiers: [.command, .shift]): .reopen
        case KeyStroke("]", modifiers: [.command, .shift]): .next
        case KeyStroke("[", modifiers: [.command, .shift]): .previous
        default: nil
        }
    }
}

/// 同じ名前のファイルどうしを見分けられる、最も短い親フォルダのパス。`paths` と同じ順に返す。
/// 名前が重ならないファイルは nil。親フォルダ名も同じなら、違いが出る階層までさかのぼる。
package func distinguishingFolders(of paths: [String]) -> [String?] {
    // 区切りに結合文字が続く名前も分けられるよう、UTF-8のバイトで区切る。
    let files = paths.map { path in
        let parts = path.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
        return (path: path, name: parts.last ?? "", folders: (path.utf8.first == UInt8(ascii: "/") ? ["/"] : []) + parts.dropLast())
    }
    return files.map { file in
        let rivals = files.filter { $0.name == file.name && $0.path != file.path }
        guard !rivals.isEmpty else { return nil }
        let count = (1...max(1, file.folders.count)).first { count in
            !rivals.contains { $0.folders.suffix(count) == file.folders.suffix(count) }
        } ?? file.folders.count
        let folders = file.folders.suffix(count)
        return folders.first == "/" ? "/" + folders.dropFirst().joined(separator: "/") : folders.joined(separator: "/")
    }
}

package struct TabList<Content> {
    package private(set) var items: [Content]
    package private(set) var selectedIndex = 0
    package var active: Content { items[selectedIndex] }

    package init(first: Content) { items = [first] }

    package init(_ items: [Content], selectedIndex: Int) {
        self.items = items
        self.selectedIndex = selectedIndex
    }

    package mutating func insert(_ tab: Content, after index: Int? = nil) {
        insert(tab, at: (index ?? selectedIndex) + 1)
    }

    package mutating func insert(_ tab: Content, at index: Int) {
        selectedIndex = min(index, items.count)
        items.insert(tab, at: selectedIndex)
    }

    package mutating func select(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
    }

    package mutating func next() { selectedIndex = (selectedIndex + 1) % items.count }
    package mutating func previous() { selectedIndex = selectedIndex == 0 ? items.count - 1 : selectedIndex - 1 }

    package mutating func moveSelected(to index: Int) {
        guard items.indices.contains(index), index != selectedIndex else { return }
        let tab = items.remove(at: selectedIndex)
        items.insert(tab, at: index)
        selectedIndex = index
    }

    package mutating func close(at index: Int) {
        guard items.count > 1, items.indices.contains(index) else { return }
        items.remove(at: index)
        if index <= selectedIndex { selectedIndex = max(0, selectedIndex - 1) }
    }
}
