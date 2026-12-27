public enum PathCopyFormat: Equatable, Sendable {
    case name, absolute, gitRelative
}

public enum PaneCommand: Equatable, Sendable {
    case down, up, first, last, parent, gitRoot, gitChanges, gitView, gitRepositories, open, back, forward
    case openInSplit(SplitAxis)
    case enterFolder, pageUp, pageDown
    case extendUp, extendDown, selectAll
    case moveToGitChange(SearchDirection)
    case copy, cut, paste, trash, rename, create, createFolder, undo, redo
    case copyPath(PathCopyFormat)
    case toggleSelection, cancelSelection, search, reverseSearch, nextMatch, previousMatch, toggleHidden, togglePreview
    case enterPath, enterEmptyPath, appendPath, visitFolder, recentFiles, editorHistory, findDescendants
    case closeOrHide, openExternally, jump, grep, keymap
    case sort(PaneSortOrder), tab(TabCommand)

    package var canRunWhileLoading: Bool {
        switch self {
        case .parent, .gitRoot, .gitChanges, .gitView, .gitRepositories, .back, .forward, .undo, .redo, .togglePreview,
             .enterPath, .enterEmptyPath, .appendPath, .visitFolder, .recentFiles, .editorHistory, .findDescendants, .grep,
             .closeOrHide, .jump, .keymap, .cancelSelection, .sort, .tab: true
        default: false
        }
    }

    package var isTabCommand: Bool {
        if case .tab = self { return true }
        return false
    }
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
    case consumeUntilKeyUp
    case unhandled
}

/// 一覧の候補をエディターとGitビューからも開く。
package enum QuickSwitch: Equatable {
    case visited, recent, editorHistory, descendants, gitRepositories

    package init?(_ key: KeyStroke?) {
        switch PaneKeys.interpret(key, after: [], mode: .navigation) {
        case .command(.visitFolder): self = .visited
        case .command(.recentFiles): self = .recent
        case .command(.editorHistory): self = .editorHistory
        case .command(.findDescendants): self = .descendants
        default: return nil
        }
    }
}

public enum PaneKeys {
    private static let selectionBindings: [KeyStroke: PaneCommand] = [
        KeyStroke("y"): .copy, KeyStroke("d"): .trash,
    ]

    private static let bindings: [[KeyStroke]: PaneCommand] = [
        [KeyStroke("j")]: .down, [KeyStroke("k")]: .up,
        [KeyStroke("\u{f700}")]: .up, [KeyStroke("\u{f701}")]: .down,
        [KeyStroke("\u{f700}", modifiers: .shift)]: .extendUp,
        [KeyStroke("\u{f701}", modifiers: .shift)]: .extendDown,
        [KeyStroke("a", modifiers: .command)]: .selectAll,
        [KeyStroke("\u{f702}")]: .parent, [KeyStroke("\u{f703}")]: .enterFolder,
        [KeyStroke("\u{f729}")]: .first, [KeyStroke("\u{f72b}")]: .last,
        [KeyStroke("\u{f72c}")]: .pageUp, [KeyStroke("\u{f72d}")]: .pageDown,
        [KeyStroke(" "), KeyStroke("j")]: .moveToGitChange(.forward),
        [KeyStroke(" "), KeyStroke("k")]: .moveToGitChange(.backward),
        [KeyStroke("g"), KeyStroke("g")]: .first, [KeyStroke("g", modifiers: .shift)]: .last,
        [KeyStroke("h")]: .parent, [KeyStroke("-")]: .parent,
        [KeyStroke("g"), KeyStroke("r")]: .gitRoot,
        [KeyStroke("g"), KeyStroke("s")]: .gitChanges,
        [KeyStroke("g"), KeyStroke("l")]: .gitView,
        [KeyStroke("g"), KeyStroke("z")]: .gitRepositories,
        [KeyStroke("g"), KeyStroke("?")]: .keymap,
        [KeyStroke("t")]: .tab(.new),
        [KeyStroke("g"), KeyStroke("t")]: .tab(.next),
        [KeyStroke("g"), KeyStroke("t", modifiers: .shift)]: .tab(.previous),
        [KeyStroke("l")]: .open, [KeyStroke("\r")]: .open,
        [KeyStroke("\r", modifiers: .control)]: .openInSplit(.columns),
        [KeyStroke("\r", modifiers: .command)]: .openInSplit(.columns),
        [KeyStroke("s", modifiers: .control)]: .openInSplit(.rows),
        [KeyStroke("s", modifiers: .command)]: .openInSplit(.rows),
        [KeyStroke("g"), KeyStroke("x")]: .openExternally,
        [KeyStroke("o", modifiers: .command)]: .back, [KeyStroke("o", modifiers: .control)]: .back,
        [KeyStroke("i", modifiers: .command)]: .forward, [KeyStroke("i", modifiers: .control)]: .forward,
        [KeyStroke("[", modifiers: .command)]: .back, [KeyStroke("]", modifiers: .command)]: .forward,
        [KeyStroke("\u{f702}", modifiers: .command)]: .back, [KeyStroke("\u{f703}", modifiers: .command)]: .forward,
        [KeyStroke("l", modifiers: .command)]: .enterPath,
        [KeyStroke("i")]: .enterEmptyPath, [KeyStroke("a")]: .appendPath,
        [KeyStroke("z")]: .visitFolder, [KeyStroke("e")]: .recentFiles, [KeyStroke("r")]: .editorHistory,
        [KeyStroke("f")]: .findDescendants, [KeyStroke("f", modifiers: .shift)]: .grep, [KeyStroke("s")]: .jump,
        [KeyStroke("y"), KeyStroke("y")]: .copy, [KeyStroke("x")]: .cut, [KeyStroke("p")]: .paste,
        [KeyStroke("c", modifiers: .command)]: .copy, [KeyStroke("x", modifiers: .command)]: .cut,
        [KeyStroke("v", modifiers: .command)]: .paste, [KeyStroke("\u{7f}", modifiers: .command)]: .trash,
        [KeyStroke("z", modifiers: .command)]: .undo, [KeyStroke("z", modifiers: [.command, .shift])]: .redo,
        [KeyStroke("\u{f705}")]: .rename,
        [KeyStroke("y"), KeyStroke("f")]: .copyPath(.name),
        [KeyStroke("y"), KeyStroke("p")]: .copyPath(.absolute),
        [KeyStroke("y"), KeyStroke("r")]: .copyPath(.gitRelative),
        [KeyStroke("d"), KeyStroke("d")]: .trash, [KeyStroke("c")]: .rename, [KeyStroke("o")]: .create,
        [KeyStroke("n", modifiers: [.command, .shift])]: .createFolder,
        [KeyStroke("u")]: .undo,
        [KeyStroke("r", modifiers: .command)]: .redo, [KeyStroke("r", modifiers: .control)]: .redo,
        [KeyStroke("v")]: .toggleSelection, [KeyStroke("\u{1b}")]: .cancelSelection,
        [KeyStroke("/")]: .search, [KeyStroke("?")]: .reverseSearch,
        [KeyStroke("n")]: .nextMatch, [KeyStroke("n", modifiers: .shift)]: .previousMatch,
        [KeyStroke(".")]: .toggleHidden, [KeyStroke("p", modifiers: .shift)]: .togglePreview,
        [KeyStroke(","), KeyStroke("m")]: .sort(.oldestFirst),
        [KeyStroke(","), KeyStroke("m", modifiers: .shift)]: .sort(.newestFirst),
        [KeyStroke(","), KeyStroke(",")]: .sort(.standard),
        [KeyStroke("q")]: .closeOrHide,
        // エディターを終えるキーと同じ打鍵でも閉じられるようにする。一覧に保存するものは無いので、どちらも同じ。
        [KeyStroke("z", modifiers: .shift), KeyStroke("z", modifiers: .shift)]: .closeOrHide,
        [KeyStroke("z", modifiers: .shift), KeyStroke("q", modifiers: .shift)]: .closeOrHide,
    ]

    // 「,」はどの続きも使える。「g」は2打目が届いてから、その組み合わせだけを調べる。
    static func canKeepPrefixWhileLoading(_ prefix: [KeyStroke], followedBy key: KeyStroke? = nil) -> Bool {
        if let key { return bindings[prefix + [key]]?.canRunWhileLoading == true }
        return bindings.allSatisfy { keys, command in
            !keys.starts(with: prefix) || command.canRunWhileLoading
        }
    }

    public static func interpret(_ key: KeyStroke?, after pending: [KeyStroke], mode: InputMode,
                                 isSelecting: Bool = false) -> KeyResult {
        guard mode == .navigation, let key else { return .unhandled }
        if isSelecting, key == KeyStroke("s") { return .unhandled }
        if isSelecting, let command = selectionBindings[key] { return .command(command) }
        // ペインを閉じるキーは、一覧キーの入力途中なら取り消しだけに使う。
        if !pending.isEmpty, bindings[[key]] == .closeOrHide { return .unhandled }
        // 未完成のキー列は同じ表から判定する。別のキー列に移った場合は今回の1打から再開する。
        let sequences = pending.isEmpty ? [[key]] : [pending + [key], [key]]
        for sequence in sequences {
            if let command = bindings[sequence] { return .command(command) }
            if bindings.keys.contains(where: { $0.starts(with: sequence) }) { return .pending(sequence) }
        }
        return .unhandled
    }
}

package struct PanePrefixKeys {
    package enum Result: Equatable { case pass, consumed, command(LayoutCommand), paneCommand(PaneCommand) }
    private enum Prefix { case layout, commandLine(String) }
    private static let commandLineBindings: [String: Result] = [
        "q": .paneCommand(.closeOrHide),
        "tabnew": .paneCommand(.tab(.new)),
        "tabc": .paneCommand(.tab(.close)),
    ]
    private var prefix: Prefix?
    package var isPending: Bool { prefix != nil }
    package var commandLine: String? {
        if case .commandLine(let text) = prefix { return ":" + text }
        return nil
    }

    package init() {}

    package mutating func interpret(_ key: KeyStroke?, mode: InputMode) -> Result {
        let pending = prefix
        prefix = nil
        guard mode == .navigation else { return .pass }
        switch pending {
        case .layout:
            return Self.interpretLayoutKey(key)
        case .commandLine(let text):
            guard let key, key.modifiers.isEmpty else { return .consumed }
            if key.key == "\r" { return Self.commandLineBindings[text] ?? .consumed }
            let next = text + key.key
            if Self.commandLineBindings.keys.contains(where: { $0.hasPrefix(next) }) {
                prefix = .commandLine(next)
            }
            return .consumed
        case nil:
            switch key {
            case KeyStroke("w", modifiers: .control): prefix = .layout
            case KeyStroke(":"): prefix = .commandLine("")
            default: return .pass
            }
            return .consumed
        }
    }

    private static func interpretLayoutKey(_ key: KeyStroke?) -> Result {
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
}
