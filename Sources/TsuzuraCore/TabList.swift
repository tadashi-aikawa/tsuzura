public enum TabCommand: Equatable, Sendable {
    case new, next, previous, close

    package static func shortcut(_ key: KeyStroke?) -> Self? {
        switch key {
        case KeyStroke("t", modifiers: .command): .new
        case KeyStroke("]", modifiers: [.command, .shift]): .next
        case KeyStroke("[", modifiers: [.command, .shift]): .previous
        default: nil
        }
    }
}

package struct TabList<Content> {
    package private(set) var items: [Content]
    package private(set) var selectedIndex = 0
    package var active: Content { items[selectedIndex] }

    package init(first: Content) { items = [first] }

    package mutating func insert(_ tab: Content) {
        selectedIndex += 1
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
