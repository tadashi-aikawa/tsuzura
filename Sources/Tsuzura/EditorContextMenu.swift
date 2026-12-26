import AppKit
import TsuzuraCore

enum EditorMenuCommand: String {
    case undo = "取り消し", redo = "やり直し", cut = "切り取り", copy = "コピー", paste = "貼り付け"
    case save = "保存", keymap = "キーマップ"

    @MainActor func shortcut(in editor: FileEditorView, commit: Bool = false) -> ListShortcut? {
        let model = editor.model
        switch self {
        case .cut where model.mode == .insert: return ListShortcut("", ListShortcut.cut.key)
        case .copy where model.mode == .insert: return ListShortcut("", ListShortcut.copy.key)
        case .paste where model.mode == .insert: return ListShortcut("", ListShortcut.paste.key)
        case .undo where model.mode == .normal: return ListShortcut(EditorShortcut.undo)
        case .redo where model.mode == .normal:
            return ListShortcut("⌃" + EditorShortcut.redo.uppercased(), commit ? "" : EditorShortcut.redo)
        case .cut: return ListShortcut(EditorShortcut.cut)
        case .copy: return ListShortcut(EditorShortcut.copy)
        case .paste: return ListShortcut(EditorShortcut.paste)
        case .save where model.mode == .normal && !commit: return ListShortcut(EditorShortcut.save + " ↩")
        case .keymap where model.mode == .normal && !commit: return ListShortcut(EditorShortcut.keymap)
        default: return nil
        }
    }

    @MainActor func enabled(in editor: FileEditorView) -> Bool {
        switch self {
        case .undo: editor.model.canUndo
        case .redo: editor.model.canRedo
        case .cut, .copy: editor.model.mode == .insert ? editor.textView.selectedRange().length > 0 : editor.model.visual
        case .paste: editor.board.string(forType: .string)?.isEmpty == false
        case .save: editor.model.dirty
        case .keymap: true
        }
    }

    @MainActor func perform(in pane: PaneController, editor: FileEditorView) {
        guard let hint = shortcut(in: editor, commit: pane.commitPanel != nil), enabled(in: editor) else { return }
        if editor.model.mode == .insert {
            switch self {
            case .cut: editor.textView.cut(nil)
            case .copy: editor.textView.copy(nil)
            case .paste: _ = editor.textView.readSelection(from: editor.board, type: .string)
            default: break
            }
            return
        }
        let keys = switch self {
        case .redo: "\u{12}"
        case .save: EditorShortcut.save + "\r"
        default: hint.vim
        }
        pane.performEditorMenuKeys(keys)
    }
}

extension PaneController {
    func performEditorMenuKeys(_ keys: String) {
        if let commitPanel {
            for key in keys { commitPanel.handleEditorCharacter(key) }
        } else {
            lastKeyWasRepeat = false
            defer { holdsLastKey = false }
            for key in keys { _ = handle(key: KeyStroke(String(key))) }
        }
    }
}

extension FileEditorView {
    func prepareMenu(at point: NSPoint) {
        resetVerticalColumns()
        dismissGitPreview()
        clearYankHighlight()
        if !model.pending.isEmpty {
            if model.visual { model.cancelPending(); statusChanged?() }
            else { _ = key("\u{1b}") }
        }
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let origin = textView.textContainerOrigin
        let hit = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let offset = textView.emptyLastLineStart(atY: point.y)
            ?? layout.characterIndex(for: hit, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        if model.visual, NSLocationInRange(offset, model.selection) { return }
        if model.mode == .insert, NSLocationInRange(offset, textView.selectedRange()) { return }
        let row = model.row
        model.placeCursor(model.mode == .insert ? textView.characterIndexForInsertion(at: point) : offset)
        render(previousRow: row)
    }

    func editorMenu(in pane: PaneController) async -> NSMenu? {
        let menu = ShortcutMenu(title: "")
        let panel = pane.commitPanel
        let model = self.model, mode = model.mode, revision = model.revision, selection = model.selection
        let insertion = textView.selectedRange()
        let current = { [weak self, weak model, weak pane, weak panel] in
            guard let self, let model, let pane, pane.isActivePane, window != nil, !isHiddenOrHasHiddenAncestor,
                  pane.commitPanel === panel, (panel?.editor ?? pane.fileEditor) === self,
                  panel?.acceptsEditorMenu != false, !pane.savingEditor, !pane.isChoosingLocation,
                  !pane.awaitingPrefixKey, pane.workspace?.isJumping != true, !textView.hasMarkedText(),
                  self.model === model, model.mode == mode, model.pending.isEmpty,
                  model.revision == revision, model.selection == selection,
                  mode != .insert || textView.selectedRange() == insertion else { return false }
            return true
        }
        // メニューを開いている間の再読み込みや、ほかのペインからの編集をまたいでキーを送らない。
        func add(_ title: String, _ hint: String, keys: String? = nil, enabled: Bool = true) {
            menu.addCommand(title, vim: hint, enabled: enabled) { [weak pane] in
                guard current() else { return }
                pane?.performEditorMenuKeys(keys ?? hint)
            }
        }
        func add(_ command: EditorMenuCommand) {
            guard let hint = command.shortcut(in: self, commit: panel != nil) else { return }
            menu.addCommand(command.rawValue, vim: hint.vim, keyEquivalent: hint.key,
                            enabled: command.enabled(in: self)) { [weak pane, weak self] in
                guard current(), let pane, let self else { return }
                command.perform(in: pane, editor: self)
                if command == .keymap, let window = self.window as? BrowserWindow,
                   window.keymap != nil, !window.applicationIsActive {
                    window.activateForInput()
                }
            }
        }
        if mode == .insert {
            add(.cut)
            add(.copy)
            add(.paste)
            add("ノーマルモードに戻る", EditorShortcut.escape, keys: "\u{1b}")
            return menu
        }
        if mode == .normal {
            add(.undo)
            add(.redo)
            menu.addItem(.separator())
        }
        add(.cut)
        add(.copy)
        add(.paste)
        guard panel == nil else { return menu }

        let canOpenFile: Bool, canOpenLink: Bool
        switch model.link(underCursorOnly: true) {
        case .url:
            canOpenLink = true
            canOpenFile = false
        case .paths(let paths):
            canOpenLink = false
            canOpenFile = await pane.hasEditorPath(paths, from: self)
        }
        guard current() else { return nil }
        menu.addItem(.separator())
        add("リンクを開く", EditorShortcut.link, enabled: canOpenLink)
        add("ファイルを開く", EditorShortcut.file, enabled: canOpenFile)
        if mode == .normal {
            menu.addItem(.separator())
            add(.save)
            add("保存して閉じる", EditorShortcut.saveAndClose)
            add("閉じる", EditorShortcut.close + " ↩", keys: EditorShortcut.close + "\r")
            menu.addItem(.separator())
            add(.keymap)
        }
        return menu
    }
}
