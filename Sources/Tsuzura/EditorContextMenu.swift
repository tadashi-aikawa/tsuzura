import AppKit
import TsuzuraCore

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
        func add(_ title: String, _ hint: String, keys: String? = nil, equivalent: String = "", enabled: Bool = true) {
            menu.addCommand(title, vim: hint, keyEquivalent: equivalent, enabled: enabled) { [weak pane, weak panel, weak self] in
                guard current(), let pane, let self else { return }
                if hint == EditorShortcut.paste, !hasPasteText { return }
                if let panel {
                    for key in keys ?? hint { panel.handleEditorCharacter(key) }
                } else {
                    // マウスにはキーリピートも、閉じたあとに待つキーアップも無い。
                    pane.lastKeyWasRepeat = false
                    defer { pane.holdsLastKey = false }
                    for key in keys ?? hint { _ = pane.handle(key: KeyStroke(String(key))) }
                    if hint == EditorShortcut.keymap, let window = self.window as? BrowserWindow,
                       window.keymap != nil, !window.applicationIsActive {
                        window.activateForInput()
                    }
                }
            }
        }
        if mode == .insert {
            menu.addCommand("貼り付け", enabled: hasPasteText) { [weak self] in
                guard current(), let self, hasPasteText else { return }
                _ = textView.readSelection(from: board, type: .string)
            }
            add("ノーマルモードに戻る", EditorShortcut.escape, keys: "\u{1b}")
            return menu
        }
        if mode == .normal {
            add("取り消し", EditorShortcut.undo, enabled: model.canUndo)
            add("やり直し", "⌃" + EditorShortcut.redo.uppercased(), keys: "\u{12}",
                equivalent: panel == nil ? EditorShortcut.redo : "", enabled: model.canRedo)
            menu.addItem(.separator())
        }
        add("切り取り", EditorShortcut.cut, enabled: model.visual)
        add("コピー", EditorShortcut.copy, enabled: model.visual)
        add("貼り付け", EditorShortcut.paste, enabled: hasPasteText)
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
            add("保存", EditorShortcut.save + " ↩", keys: EditorShortcut.save + "\r", enabled: model.dirty)
            add("保存して閉じる", EditorShortcut.saveAndClose)
            add("閉じる", EditorShortcut.close + " ↩", keys: EditorShortcut.close + "\r")
            menu.addItem(.separator())
            add("キーマップ", EditorShortcut.keymap)
        }
        return menu
    }

    private var hasPasteText: Bool { board.string(forType: .string)?.isEmpty == false }
}
