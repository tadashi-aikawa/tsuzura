public enum PaneCommand: Equatable, Sendable {
    case down, up, first, last, parent, open, back, forward
    case copy, cut, paste, trash, rename, create, undo, redo, quit
    case toggleSelection, cancelSelection, search, nextMatch, previousMatch, toggleHidden, togglePreview, enterPath
    case visitFolder, recentFiles
}

public enum InputMode {
    case navigation, textEntry
}

public struct KeyStroke: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let shift = Self(rawValue: 1 << 0)
        public static let control = Self(rawValue: 1 << 1)
        public static let option = Self(rawValue: 1 << 2)
        public static let command = Self(rawValue: 1 << 3)
    }

    public let key: String
    public let modifiers: Modifiers

    public init(_ key: String, modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

public enum KeyResult: Equatable {
    case pending([KeyStroke])
    case command(PaneCommand)
    case unhandled
}

public enum PaneKeys {
    private static let bindings: [[KeyStroke]: PaneCommand] = [
        [KeyStroke("j")]: .down, [KeyStroke("k")]: .up,
        [KeyStroke("g"), KeyStroke("g")]: .first, [KeyStroke("g", modifiers: .shift)]: .last,
        [KeyStroke("h")]: .parent, [KeyStroke("-")]: .parent,
        [KeyStroke("l")]: .open, [KeyStroke("\r")]: .open,
        [KeyStroke("o", modifiers: .command)]: .back, [KeyStroke("o", modifiers: .control)]: .back,
        [KeyStroke("i", modifiers: .command)]: .forward, [KeyStroke("i", modifiers: .control)]: .forward,
        [KeyStroke("l", modifiers: .command)]: .enterPath,
        [KeyStroke("z")]: .visitFolder,
        [KeyStroke("g"), KeyStroke("r")]: .recentFiles,
        [KeyStroke("y"), KeyStroke("y")]: .copy, [KeyStroke("x")]: .cut, [KeyStroke("p")]: .paste,
        [KeyStroke("d"), KeyStroke("d")]: .trash, [KeyStroke("r")]: .rename, [KeyStroke("o")]: .create,
        [KeyStroke("q")]: .quit,
        [KeyStroke("u")]: .undo,
        [KeyStroke("r", modifiers: .command)]: .redo, [KeyStroke("r", modifiers: .control)]: .redo,
        [KeyStroke("v")]: .toggleSelection, [KeyStroke("\u{1b}")]: .cancelSelection,
        [KeyStroke("/")]: .search, [KeyStroke("n")]: .nextMatch, [KeyStroke("n", modifiers: .shift)]: .previousMatch,
        [KeyStroke(".")]: .toggleHidden, [KeyStroke("p", modifiers: .shift)]: .togglePreview,
    ]

    static func isRecentFilesPrefix(_ keys: [KeyStroke]) -> Bool {
        bindings.contains { $0.value == .recentFiles && $0.key.starts(with: keys) }
    }

    public static func interpret(_ key: KeyStroke?, after pending: [KeyStroke], mode: InputMode) -> KeyResult {
        guard mode == .navigation, let key else { return .unhandled }
        // 未完成のキー列は同じ表から判定する。別のキー列に移った場合は今回の1打から再開する。
        let sequences = pending.isEmpty ? [[key]] : [pending + [key], [key]]
        for sequence in sequences {
            if let command = bindings[sequence] { return .command(command) }
            if bindings.keys.contains(where: { $0.starts(with: sequence) }) { return .pending(sequence) }
        }
        return .unhandled
    }
}

package struct PaneLayoutKeys {
    package enum Result: Equatable { case pass, consumed, command(LayoutCommand) }
    package private(set) var pending = false
    package init() {}

    package mutating func interpret(_ key: KeyStroke?, mode: InputMode) -> Result {
        guard mode == .navigation else { pending = false; return .pass }
        if pending {
            pending = false
            guard let key, key.modifiers.subtracting(.control).isEmpty else { return .consumed }
            switch key.key {
            case "v": return .command(.split(.columns))
            case "s": return .command(.split(.rows))
            case "h": return .command(.move(.left))
            case "j": return .command(.move(.down))
            case "k": return .command(.move(.up))
            case "l": return .command(.move(.right))
            case "w": return .command(.next)
            case "c": return .command(.close)
            case "o": return .command(.only)
            case "=": return .command(.equalize)
            default: return .consumed
            }
        }
        pending = key == KeyStroke("w", modifiers: .control)
        return pending ? .consumed : .pass
    }
}
