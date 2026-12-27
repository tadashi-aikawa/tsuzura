import AppKit
import TsuzuraCore

extension NSAppearance {
    var hasHighContrast: Bool {
        let match = bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
        return match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
    }
}

@MainActor
enum PaneStyle {
    private static func color(_ name: String, _ light: Int, _ dark: Int,
                              alpha: (CGFloat, CGFloat) = (1, 1)) -> NSColor {
        NSColor(name: .init(name)) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: isDark ? alpha.1 : alpha.0)
        }
    }
    static let list = color("FileList", 0xffffff, 0x1e1e1e)
    static let tabBar = color("TabBar", 0xececea, 0x323232)
    static let tabDivider = color("TabDivider", 0xdcdcd9, 0x484848)
    static let tabCloseHover = color("TabCloseHover", 0x000000, 0xffffff, alpha: (0.09, 0.14))
    static let button = color("Button", 0xebebeb, 0x3c3c3c)
    static let buttonHover = color("ButtonHover", 0xd2d2cf, 0x5e5e5e)
    static let discardAllBackground = color("DiscardAllBackground", 0xffe9e7, 0x411f23)
    static let discardAllAccent = color("DiscardAllAccent", 0xa21e26, 0xff9b98)
    static let discardAllCancel = color("DiscardAllCancel", 0xdddddd, 0x3c3c3c)
    static let preview = color("Preview", 0xf5f5f3, 0x262626)
    static let candidates = color("Candidates", 0xffffff, 0x2c2c2c)
    static let cursor = color("Cursor", 0x3d7a35, 0x3f7b37)
    static let inactiveCursor = color("InactiveCursor", 0xe5e5e3, 0x3a3a3a)
    static let selection = color("Range", 0xe2ecdc, 0x29382a)
    static let fileSelection = color("FileSelection", 0xe2ecdc, 0x2c452d)
    static let yank = color("Yank", 0xded5f6, 0x514277)
    static let pasteMark = color("PasteMark", 0x6a49c9, 0xb69cff)
    /// 視差効果を減らす設定で、不発の揺れの代わりにカーソル行へ重ねる色。成功のラベンダーとは分ける。
    static let refused = color("Refused", 0xcfcfcc, 0x5a5a5a)
    static let editorMatch = color("EditorMatch", 0xbfe5ef, 0x234756)
    static let editorCurrentMatch = color("EditorCurrentMatch", 0xffb891, 0x804327)
    static let inputRing = color("InputRing", 0x3d7a35, 0x78b464, alpha: (0.5, 0.55))
    static let mode = color("Mode", 0x3d7a35, 0x8cc27a)
    static let divider = NSColor.separatorColor
    static let cutOpacity: CGFloat = 0.45
    static let gitModified = color("GitModified", 0x8b5b13, 0xd2ab64)
    static let gitAdded = color("GitAdded", 0x306a28, 0x8dc580)
    static let gitUntracked = color("GitUntracked", 0x1d5caa, 0x86baf8)
    static let gitConflict = color("GitConflict", 0xa32c32, 0xf89291)
    static let gitIgnored = color("GitIgnored", 0x646464, 0xa4a4a4)
    static let gitIgnoredOnCursor = color("GitIgnoredOnCursor", 0xf1f1f1, 0xf1f1f1)
    static let gitIgnoredMark = color("GitIgnoredMark", 0x7b7b7b, 0x898989)
    static let gitIgnoredMarkOnCursor = color("GitIgnoredMarkOnCursor", 0xd6d6d6, 0xd6d6d6)
    static let gitBranch = color("GitBranch", 0x404040, 0xd1d1d1)
    /// 追跡先より先行している件数。ブランチとタグの一覧の「↑N push」と同じ色(`scripts/git-view/tsuzura.css` の `--ahead`)。
    static let gitAhead = color("GitAhead", 0x0c6542, 0x4cba8a)
    static let gitDim = color("GitDim", 0xa3a3a3, 0x707070)
    static let gitBlank = color("GitBlank", 0xececea, 0x1e1e1e)
    static let jumpLabel = color("JumpLabel", 0xffcf54, 0xffcf54)
    static let jumpEnterBackground = color("JumpEnterBackground", 0x4e340c, 0xc5ffff)
    static let jumpEnterForeground = color("JumpEnterForeground", 0xffcf54, 0x000000)
    static let jumpMatch = color("JumpMatch", 0x144f91, 0x94c9ff)
    static let jumpCursorMatch = color("JumpCursorMatch", 0xc5ffff, 0xc5ffff)
}

@MainActor
final class PaneWorkspace: NSView {
    let arrangement: PaneLayout
    private var controllers: [UUID: PaneController]
    private var dividers: [UUID: PaneDividerView] = [:]
    var updatePreview: ((_ immediately: Bool) -> Void)?
    var titleDidChange: (() -> Void)?
    var togglePreview: (() -> Void)?
    var didChangeLayout: (() -> Void)?
    var didMoveDivider: (() -> Void)?
    var widthForSplitting: ((_ width: CGFloat, _ sharingEditor: Bool) -> CGFloat)?
    var closeTabOrHide: (() -> Void)?
    var closeTab: (() -> Void)?
    var tabCommand: ((TabCommand) -> Void)?
    var openListingTab: (() -> PaneController?)?
    var openMediaTab: ((URL, MediaKind) -> PaneController?)?
    var openGitView: ((GitViewReader, _ reuse: Bool) -> Void)?
    var closeGitView: (() -> Void)?
    var focusOpenEditor: ((URL, EditorFile?) -> PaneController?)?
    var findOpenEditor: ((URL, EditorFile?) -> PaneController?)?
    var panes: [PaneController] { arrangement.panes.compactMap { controllers[$0] } }
    var activePane: PaneController { controllers[arrangement.active]! }
    private var jump: RowJump?
    private var editorJump: EditorJump?
    var isJumping: Bool { jump != nil || editorJump != nil }
    override var isFlipped: Bool { true }

    init(pane: PaneController) {
        let id = UUID()
        arrangement = PaneLayout(first: id)
        controllers = [id: pane]
        super.init(frame: .zero)
        connect(pane)
        addSubview(pane.view)
    }

    /// 前回の終了時のタブを戻す。`showPanes()` を呼ぶまで、ペインのビューを作らず一覧も読まない。
    convenience init(restoring tab: SavedTabs.Tab, makePane: (SavedTabs.Pane) -> PaneController) {
        self.init(layout: tab.layout, activePane: tab.activePane, makePane: makePane)
    }

    struct ClosedTab {
        let layout: PaneTree<PaneController.ClosedPane>
        let activePane: Int
    }

    var closedTab: ClosedTab {
        ClosedTab(layout: arrangement.tree.map { controllers[$0]!.closedPane },
                  activePane: arrangement.panes.firstIndex(of: arrangement.active)!)
    }

    convenience init(reopening tab: ClosedTab, using source: PaneController) {
        self.init(layout: tab.layout, activePane: tab.activePane, makePane: source.reopenPane)
        for pane in panes { pane.isActivePane = pane === activePane }
    }

    private init<Pane>(layout: PaneTree<Pane>, activePane: Int, makePane: (Pane) -> PaneController) {
        var controllers: [UUID: PaneController] = [:]
        let tree = layout.map { saved in
            let id = UUID()
            controllers[id] = makePane(saved)
            return id
        }
        arrangement = PaneLayout(tree: tree, active: tree.panes[activePane])
        self.controllers = controllers
        super.init(frame: .zero)
        panes.forEach(connect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    /// 次の起動で戻すタブ。
    var saved: SavedTabs.Tab {
        SavedTabs.Tab(layout: arrangement.tree.map { controllers[$0]!.saved },
                      activePane: arrangement.panes.firstIndex(of: arrangement.active)!)
    }

    func showPanes() {
        for pane in panes where pane.viewIfLoaded?.superview !== self { addSubview(pane.view) }
        // 操作中のペインからはみ出す候補一覧に、ほかのペインを重ねない。
        if subviews.last !== activePane.view { addSubview(activePane.view, positioned: .above, relativeTo: nil) }
    }

    private func connect(_ pane: PaneController) {
        pane.workspace = self
        pane.focusOpenEditor = { [weak self] url, file in self?.focusOpenEditor?(url, file) }
        pane.cursorDidChange = { [weak self, weak pane] in
            guard let self, activePane === pane else { return }
            updatePreview?(false)
        }
        // 保存中に別のペインへ移ると、操作中でないペインの未保存の印が後から消える。
        pane.titleDidChange = { [weak self] in self?.titleDidChange?() }
        pane.togglePreview = { [weak self] in self?.togglePreview?() }
        pane.layoutCommand = { [weak self] command in self?.handle(command) }
    }

    private func refuse(_ pane: PaneController, _ reason: String) {
        pane.setStatus(reason)
        pane.refuse()
    }

    private func splitBounds(openingItem: Bool) -> CGRect {
        var result = bounds
        result.size.width = widthForSplitting?(bounds.width, !openingItem && activePane.fileEditor != nil) ?? bounds.width
        return result
    }

    /// 操作中のペインを分割できない理由。分割できるなら nil。
    func splitRefusal(_ axis: SplitAxis, openingItem: Bool = false) -> String? {
        if activePane.gitView != nil { return "Gitビューは分割できません" }
        if arrangement.canSplit(axis, in: splitBounds(openingItem: openingItem)) { return nil }
        return axis == .columns ? "左右に分割する幅が足りません" : "上下に分割する高さが足りません"
    }

    /// 分割できなかったときに元のペインで項目を開かない。
    func openSplitPane(_ axis: SplitAxis) -> PaneController? {
        let original = activePane
        handle(.split(axis), openingItem: true)
        return activePane === original ? nil : activePane
    }

    // 未保存でも、閉じたあとに同じ本文がこのタブに残るなら編集を続けられる。
    private func mustKeep(_ pane: PaneController, keeping others: [PaneController]) -> Bool {
        if pane.savingEditor || pane.commitPanel != nil { return true }
        guard let editor = pane.fileEditor, editor.model.dirty else { return false }
        return !others.contains { $0.fileEditor?.document === editor.document }
    }

    var closeRefusal: String? {
        if activePane.isOperating { return "ファイル操作中のペインは閉じられません" }
        if mustKeep(activePane, keeping: panes.filter { $0 !== activePane }) { return "編集中のファイルを先に保存してください" }
        return controllers.count == 1 ? "最後のペインは閉じられません" : nil
    }

    private func handle(_ command: LayoutCommand, openingItem: Bool = false) {
        cancelJump()
        let original = activePane
        defer { if activePane !== original { updateFocus(from: original) } }
        switch command {
        case .split(let axis):
            if let reason = splitRefusal(axis, openingItem: openingItem) { refuse(original, reason); return }
            let id = UUID()
            guard arrangement.split(axis, new: id, in: splitBounds(openingItem: openingItem)) else { return }
            let pane = original.splitCopy()
            controllers[id] = pane
            // 一覧や候補から開く項目が決まっているときは、その項目の表示を呼び出し元に任せる。
            if !openingItem, let editor = original.fileEditor { pane.shareEditor(editor) }
            connect(pane)
            addSubview(pane.view)
            applyLayoutChange()
            if let editor = pane.fileEditor, let source = original.fileEditor {
                editor.restoreCursor(source.model.cursor)
            }
            return
        case .move(let direction):
            arrangement.move(direction, in: bounds)
            return
        case .next:
            arrangement.next()
            return
        case .close, .closeOrHide:
            if command == .closeOrHide, controllers.count == 1 {
                closeTabOrHide?()
                return
            }
            if let reason = closeRefusal { refuse(original, reason); return }
            guard arrangement.close() else { return }
        case .only:
            guard !panes.contains(where: { $0 !== original && mustKeep($0, keeping: [original]) }) else {
                refuse(original, "ほかのペインに編集中のファイルがあります"); return
            }
            guard !panes.contains(where: \.isOperating) else { refuse(original, "ファイル操作中のペインがあります"); return }
            arrangement.closeOthers()
        case .equalize: arrangement.equalize(in: bounds)
        }
        applyLayoutChange()
    }

    /// エディターを終えたペインを閉じる。最後のペインならタブを閉じ、最後のタブなら一覧を残す。
    /// 保存を待つ間に別のペインやタブへ移っていても、操作中のペインは変えない。
    func closePane(_ pane: PaneController) {
        guard controllers.count > 1 else { closeTab?(); return }
        if pane === activePane, window != nil { handle(.close); return }
        guard let id = controllers.first(where: { $0.value === pane })?.key else { return }
        cancelJump()
        arrangement.close(id)
        applyLayoutChange()
    }

    private func applyLayoutChange() {
        let remaining = Set(arrangement.panes)
        for (id, pane) in controllers where !remaining.contains(id) {
            pane.isActivePane = false
            pane.prepareForClose()
            pane.view.removeFromSuperview()
            controllers[id] = nil
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        didChangeLayout?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let windowPoint = superview?.convert(point, to: nil), let hit = activePane.completionHit(at: windowPoint) {
            return hit
        }
        return super.hitTest(point)
    }

    func focusPane(at windowPoint: NSPoint) {
        guard let point = superview?.convert(windowPoint, from: nil), let hit = hitTest(point),
              let (id, _) = controllers.first(where: { hit.isDescendant(of: $0.value.view) }),
              id != arrangement.active else { return }
        focusPane(id)
    }

    func focusPane(_ pane: PaneController) {
        guard pane !== activePane, let id = controllers.first(where: { $0.value === pane })?.key else { return }
        focusPane(id)
    }

    func focusPane(_ id: UUID) {
        // 裏のタブでは表示する前に移動先を決め、別のペインに一瞬フォーカスが移るのを防ぐ。
        guard window != nil else { arrangement.focus(id); return }
        let original = activePane
        original.cancelInput()
        arrangement.focus(id)
        updateFocus(from: original)
    }

    func cancelInputForTabChange() {
        activePane.cancelInput()
        activePane.cancelExternalOpen()
    }

    func editor(for url: URL, file: EditorFile?) -> (id: UUID, pane: PaneController)? {
        for id in [arrangement.active] + arrangement.panes.filter({ $0 != arrangement.active }) {
            guard let pane = controllers[id], let editor = pane.fileEditor else { continue }
            let existing = editor.file
            if existing.url.path.utf8.elementsEqual(url.path.utf8) || file.map(existing.sameItem) == true {
                return (id, pane)
            }
        }
        return nil
    }

    private func updateFocus(from original: PaneController) {
        original.cancelPendingKeys()
        // 外から渡されたパスを確かめている間に別のペインへ移ったら、移った先の操作を優先して元のペインを動かさない。
        // 操作中のペイン自身へ移るときは非アクティブにしない。共有中の挿入が確定し、数の分だけ本文が増える。
        if original !== activePane {
            original.cancelExternalOpen()
            original.isActivePane = false
        }
        activePane.isActivePane = true
        addSubview(activePane.view, positioned: .above, relativeTo: nil)
        window?.makeFirstResponder(activePane.preferredResponder)
        titleDidChange?()
        updatePreview?(true)
    }

    func beginJump() {
        layoutSubtreeIfNeeded()
        let rows = arrangement.panes.flatMap { id in controllers[id]?.visibleJumpRows(in: id) ?? [] }
        jump = RowJump(rows: rows, active: arrangement.active, cursor: activePane.cursorIndex ?? 0)
        displayJump()
    }

    func beginEditorJump(op: String?, count: Int) {
        guard let current = activePane.fileEditor else { return }
        layoutSubtreeIfNeeded()
        let others = jumpEditors.compactMap { _, editor in editor === current ? nil : editor.model.text as NSString }
        editorJump = EditorJump(lines: visibleEditorLines(), active: arrangement.active, cursor: current.model.cursor,
                                op: op, count: count, source: current.model.text as NSString, otherSources: others)
        displayEditorJump()
    }

    private var jumpEditors: [(UUID, FileEditorView)] {
        let active = arrangement.active
        let ids = [active] + arrangement.panes.filter { $0 != active }
        return ids.compactMap { id in
            guard let pane = controllers[id], let editor = pane.fileEditor, !pane.savingEditor,
                  id == active || editor.model.mode == .normal else { return nil }
            return (id, editor)
        }
    }

    private func visibleEditorLines() -> [EditorJump.Line] {
        jumpEditors.flatMap { id, editor in editor.textView.visibleJumpLines(in: id) }
    }

    func refreshEditorJump() {
        // 慣性スクロールで入力を取り消すと、検索語の続きが編集コマンドになる。
        guard editorJump != nil else { return }
        let lines = visibleEditorLines()
        editorJump?.refresh(lines: lines)
        displayEditorJump()
    }

    private func displayEditorJump() {
        let matches = Dictionary(grouping: editorJump?.matches ?? [], by: { $0.target.pane })
        for (id, pane) in controllers {
            guard let editor = pane.fileEditor else { continue }
            let query = editorJump?.query ?? ""
            editor.textView.jumpMatches = query.isEmpty ? nil : matches[id] ?? []
            if pane === activePane {
                let suffix = !query.isEmpty && matches.isEmpty ? "　一致なし" : ""
                let command = editorJump.map { ($0.op ?? "") + "s" + query + suffix }
                pane.displayEditorJump(command)
            }
        }
    }

    private func handleEditorJump(_ key: KeyStroke?) {
        switch editorJump?.input(key) {
        case .update: displayEditorJump()
        case .cancel: cancelJump()
        case .move(let target):
            let op = editorJump?.op
            cancelJump()
            guard let destination = controllers[target.pane], let editor = destination.fileEditor,
                  !destination.savingEditor else { return }
            if destination !== activePane {
                guard editor.model.mode == .normal else { return }
                if let source = activePane.fileEditor, source.model.mode != .normal {
                    // ペインをまたぐ選択は移動先のカーソルから始める。
                    let mode = source.model.mode
                    _ = source.key("\u{1b}")
                    editor.model.key(mode == .visualLine ? "V" : "v")
                }
                focusPane(target.pane)
            }
            let previous = editor.model.row
            editor.model.jump(to: target.offset, op: op)
            editor.render(previousRow: previous)
        case nil: break
        }
    }

    func handleJump(_ key: KeyStroke?) {
        if editorJump != nil { handleEditorJump(key); return }
        switch jump?.input(key) {
        case .update: displayJump()
        case .cancel: cancelJump()
        case .move(let target):
            cancelJump()
            guard let destination = controllers[target.pane] else { return }
            let original = activePane
            arrangement.focus(target.pane)
            if destination !== original { updateFocus(from: original) }
            destination.jump(to: target.row)
        case nil: break
        }
    }

    func cancelJump() {
        cancelEditorJump()
        cancelRowJump()
    }

    func cancelEditorJump() {
        if editorJump != nil {
            editorJump = nil
            displayEditorJump()
        }
    }

    func cancelRowJump() {
        guard jump != nil else { return }
        jump = nil
        displayJump()
    }

    private func displayJump() {
        let byPane = jump.map { Dictionary(grouping: $0.matches, by: { $0.key.pane }) } ?? [:]
        for (id, pane) in controllers where pane.fileEditor == nil {
            let matches = byPane[id] ?? []
            pane.displayJump(query: jump?.query, hasNoMatches: jump?.hasNoMatches == true,
                             matches: Dictionary(uniqueKeysWithValues: matches.map { ($0.key.row, $0.value) }))
        }
    }

    override func layout() {
        super.layout()
        let frames = arrangement.frames(in: bounds)
        for (id, frame) in frames.panes {
            if controllers[id]?.view.frame != frame { cancelJump() }
            controllers[id]?.view.frame = frame
        }
        for (id, view) in dividers where frames.dividers[id] == nil {
            view.removeFromSuperview()
            dividers[id] = nil
        }
        for (id, handle) in frames.dividers {
            let view: PaneDividerView
            if let existing = dividers[id] { view = existing }
            else {
                view = PaneDividerView()
                view.didMove = { [weak self] in self?.didMoveDivider?() }
                // 操作中のペインからはみ出す候補一覧に、境目の線を重ねない。
                addSubview(view, positioned: .below, relativeTo: nil)
                dividers[id] = view
            }
            view.handle = handle
            view.frame = handle.bounds
        }
    }
}

private final class PaneDividerView: NSView {
    var handle: PaneLayout.DividerFrame?
    var didMove: (() -> Void)?
    private var dragOffset: CGFloat = 0

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: handle?.axis == .columns ? .resizeLeftRight : .resizeUpDown)
    }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.divider.setFill()
        let line = handle?.axis == .columns
            ? NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height)
            : NSRect(x: 0, y: floor(bounds.midY), width: bounds.width, height: 1)
        line.fill()
    }

    override func mouseDown(with event: NSEvent) {
        let point = superview?.convert(event.locationInWindow, from: nil) ?? .zero
        dragOffset = handle?.axis == .columns ? point.x - frame.minX : point.y - frame.minY
    }

    override func mouseDragged(with event: NSEvent) {
        guard let superview, let handle else { return }
        let point = superview.convert(event.locationInWindow, from: nil)
        handle.move(to: (handle.axis == .columns ? point.x : point.y) - dragOffset)
        superview.needsLayout = true
        superview.layoutSubtreeIfNeeded()
        didMove?()
    }
}
