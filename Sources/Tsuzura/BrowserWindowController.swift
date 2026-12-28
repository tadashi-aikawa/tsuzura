import AppKit
import Carbon.HIToolbox
import ImageIO
import TsuzuraCore

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    private var tabs: TabList<PaneWorkspace>
    private var closedTabs: [(index: Int, tab: PaneWorkspace.ClosedTab)] = []
    var canReopenTab: Bool { !closedTabs.isEmpty }
    let tabBar = TabBar()
    var workspace: PaneWorkspace { tabs.active }
    var hasOtherTabs: Bool { tabs.items.count > 1 }
    var canCloseCurrentTab: Bool { !hasOtherTabs || closeBlocker(workspace) == nil }
    var panes: [PaneController] { tabs.items.flatMap(\.panes) }
    var activePane: PaneController { workspace.activePane }
    var hideApplication: (() -> Void)?
    let preview: PreviewController
    fileprivate let keyWindowCheck: ((NSWindow) -> Bool)?
    fileprivate let defaults: UserDefaults
    private let tabsStore: SavedTabsStore
    /// タブと分割を変えてから保存するまで待つ時間。強制終了で失うのは、最大でこの間の変更になる。
    static let tabsSaveDelay: Duration = .seconds(1)
    private var tabsSaveTask: Task<Void, Never>?
    private var exceedsTabsLimit = false
    private var tabsLayout: SavedTabsStore.Layout { tabs.items.map(\.arrangement.tree) }
    static let lastDirectoryKey = "lastDirectoryPath"
    static let editorHistoryKey = "editorFileHistory"
    static let gitViewHistoryKey = "gitViewHistory"
    static let windowSizeKey = "windowSize"
    static let previewFractionKey = "previewFraction"
    static let gitGraphHeightKey = "gitGraphHeight"
    static let gitTreeWidthKey = "gitTreeWidth"
    static let gitDiffLayoutKey = "gitDiffLayout"
    static let gitImageModeKey = "gitImageMode"
    /// Gitビューの境目でドラッグして決めた大きさ。全タブのGitビューで共有し、各Gitビューはウィンドウに載るときに読む。
    var gitViewSplit: GitViewSplit { didSet { gitViewSplitChanged = true } }
    private var gitViewSplitChanged = false
    /// Gitビューの差分を1列と左右のどちらで並べるか。全タブのGitビューで共有し、各Gitビューはウィンドウに載るときに読む。
    var gitDiffLayout: GitDiffLayout { didSet { gitDiffLayoutChanged = true } }
    private var gitDiffLayoutChanged = false
    /// Gitビューの画像の見せ方。並べ方と同じく全タブのGitビューで共有する。
    var gitImageMode: GitImageMode { didSet { gitImageModeChanged = true } }
    private var gitImageModeChanged = false
    private let hiddenKey = "previewHidden"
    private let split = NSSplitView()
    fileprivate let titleBar = WindowTitleBar()
    private let savedPreviewFraction: CGFloat?
    private var draggedDivider: (position: CGFloat, availableWidth: CGFloat)?
    private var userPreviewFraction: CGFloat? {
        guard let draggedDivider else { return savedPreviewFraction }
        return (draggedDivider.availableWidth - draggedDivider.position) / draggedDivider.availableWidth
    }
    private var isRestoringPreview = false
    private var needsWebWarmUp = false
    private(set) var warmUpTask: Task<Void, Never>?
    private var isDispatchingPaneClick = false
    private var isPreviewEnabled: Bool { !defaults.bool(forKey: hiddenKey) }
    /// 外から渡されたメディアを最後に表示したペイン。次に渡されたファイルで使い回す。
    private weak var externalMediaPane: PaneController?
    private var shouldShowPreview: Bool {
        guard isPreviewEnabled else { return false }
        if activePane.isChoosingLocation { return true }
        if activePane.gitView != nil || activePane.mediaView != nil { return false }
        guard let editor = activePane.fileEditor else { return true }
        return PreviewController.showsPreviewWhileEditing(editor.file.target)
    }
    var isPreviewVisible: Bool { split.arrangedSubviews.count == 2 }
    private var availableSplitWidth: CGFloat { split.bounds.width - split.dividerThickness }
    private var minimumWorkspaceWidth: CGFloat { max(220, workspace.arrangement.minimum.width) }
    private let minimumPreviewWidth: CGFloat = 140
    private var userWindowSize: NSSize?
    private var liveResizeStartSize: NSSize?

    /// 前回の終了時のタブと分割で始める。
    convenience init(defaults: UserDefaults = .standard, home: URL, preview: PreviewController = PreviewController(),
                     keyWindowCheck: ((NSWindow) -> Bool)? = nil, window: BrowserWindow = BrowserWindow(),
                     startupVisibleFrame: NSRect? = nil, warmUpPreviewOnFirstDraw: Bool = false,
                     makePane: (SavedTabs.Pane) -> PaneController) {
        let store = SavedTabsStore(defaults: defaults)
        let saved = store.load(lastDirectoryPath: defaults.string(forKey: Self.lastDirectoryKey), home: home)
        self.init(tabs: TabList(saved.tabs.map { PaneWorkspace(restoring: $0, makePane: makePane) },
                                selectedIndex: saved.selectedTab),
                  tabsStore: store, defaults: defaults, preview: preview, keyWindowCheck: keyWindowCheck, window: window,
                  startupVisibleFrame: startupVisibleFrame, warmUpPreviewOnFirstDraw: warmUpPreviewOnFirstDraw)
    }

    convenience init(pane: PaneController, defaults: UserDefaults = .standard, preview: PreviewController = PreviewController(),
                     keyWindowCheck: ((NSWindow) -> Bool)? = nil, window: BrowserWindow = BrowserWindow(),
                     startupVisibleFrame: NSRect? = nil, warmUpPreviewOnFirstDraw: Bool = false) {
        self.init(tabs: TabList(first: PaneWorkspace(pane: pane)), tabsStore: SavedTabsStore(defaults: defaults),
                  defaults: defaults, preview: preview,
                  keyWindowCheck: keyWindowCheck, window: window, startupVisibleFrame: startupVisibleFrame,
                  warmUpPreviewOnFirstDraw: warmUpPreviewOnFirstDraw)
    }

    private init(tabs: TabList<PaneWorkspace>, tabsStore: SavedTabsStore, defaults: UserDefaults, preview: PreviewController,
                 keyWindowCheck: ((NSWindow) -> Bool)?, window: BrowserWindow,
                 startupVisibleFrame: NSRect?, warmUpPreviewOnFirstDraw: Bool) {
        self.tabsStore = tabsStore
        self.preview = preview
        self.defaults = defaults
        let operations = tabs.active.activePane.operations
        operations.editorHistory = RecentPaths(paths: defaults.object(forKey: Self.editorHistoryKey) as? [String] ?? [])
        operations.gitViewHistory = RecentPaths(paths: defaults.object(forKey: Self.gitViewHistoryKey) as? [String] ?? [])
        if let saved = defaults.object(forKey: Self.previewFractionKey) as? Double,
           saved.isFinite, saved > 0, saved < 1 {
            savedPreviewFraction = CGFloat(saved)
        } else {
            savedPreviewFraction = nil
        }
        gitViewSplit = GitViewSplit(
            graphHeight: GitViewSplit.validated(defaults.object(forKey: Self.gitGraphHeightKey) as? Double),
            treeWidth: GitViewSplit.validated(defaults.object(forKey: Self.gitTreeWidthKey) as? Double))
        gitDiffLayout = defaults.string(forKey: Self.gitDiffLayoutKey).flatMap(GitDiffLayout.init(rawValue:)) ?? .split
        gitImageMode = defaults.string(forKey: Self.gitImageModeKey).flatMap(GitImageMode.init(rawValue:)) ?? .pair
        self.keyWindowCheck = keyWindowCheck
        self.tabs = tabs
        super.init(window: window)
        preview.openEditors = { [weak self] in self?.panes.compactMap(\.fileEditor) ?? [] }
        tabsStore.knownLayout = tabsLayout
        if warmUpPreviewOnFirstDraw {
            needsWebWarmUp = true
            titleBar.afterFirstDraw = { [weak self] in self?.updatePreview() }
        }
        window.delegate = self
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = PaneStyle.list
        // タブの行を常に出す前に保存した高さ200〜225 ptも読み、表示時だけ最小の高さまで広げる。
        window.contentMinSize = NSSize(width: 420, height: 200)
        let minimum = minimumFrameSize(of: window)
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        let content = window.contentView!
        let titleBarHeight = content.bounds.maxY - window.contentLayoutRect.maxY
        split.frame = NSRect(x: 0, y: 0, width: content.bounds.width,
                             height: content.bounds.height - titleBarHeight - TabBar.height)
        split.autoresizingMask = [.width, .height]
        content.addSubview(split)
        titleBar.frame = NSRect(x: 0, y: content.bounds.maxY - titleBarHeight, width: content.bounds.width, height: titleBarHeight)
        titleBar.autoresizingMask = [.width, .minYMargin]
        content.addSubview(titleBar)
        tabBar.frame = NSRect(x: 0, y: split.frame.maxY, width: content.bounds.width, height: TabBar.height)
        tabBar.autoresizingMask = [.width, .minYMargin]
        tabBar.select = { [weak self] index in self?.selectTab(index) }
        tabBar.newTab = { [weak self] in self?.handleTab(.new) }
        tabBar.close = { [weak self] index in
            guard let self else { return }
            if index == self.tabs.selectedIndex { closeTabOrHide() }
            else { closeTab(at: index) }
        }
        tabBar.moveSelected = { [weak self] index in
            self?.tabs.moveSelected(to: index)
            self?.updateTitle()
            self?.saveTabsSoon()
        }
        content.addSubview(tabBar)
        for pane in panes { pane.isActivePane = pane === activePane }
        updateTitle()
        updateMinimumSize()
        workspace.frame = split.bounds
        split.addArrangedSubview(workspace)
        for tab in tabs.items { configure(tab) }
        workspace.showPanes()
        if shouldShowPreview && !isPreviewVisible { showPreview() }
        if let data = defaults.data(forKey: Self.windowSizeKey),
           let saved = try? JSONDecoder().decode(NSSize.self, from: data),
           saved.width.isFinite, saved.height.isFinite,
           saved.width >= minimum.width, saved.height >= minimum.height {
            userWindowSize = saved
        }
        positionWindow(in: startupVisibleFrame ?? (NSScreen.main ?? window.screen)?.visibleFrame)
        window.initialFirstResponder = activePane.table
        _ = window.makeFirstResponder(activePane.table)
        updatePreview()
    }

    private func configure(_ tab: PaneWorkspace) {
        tab.titleDidChange = { [weak self] in self?.updateTitle() }
        tab.updatePreview = { [weak self, weak tab] immediately in
            guard let self, workspace === tab else { return }
            updatePreview(immediately: immediately)
        }
        tab.togglePreview = { [weak self] in self?.togglePreview() }
        tab.didChangeLayout = { [weak self, weak tab] in
            // 分割したタブは利用者が使い始めているので、次に渡されたファイルで差し替えない。
            if let self, let tab, tab.panes.count > 1, tab.panes.contains(where: { $0 === self.externalMediaPane }) {
                externalMediaPane = nil
            }
            self?.updateMinimumSize()
            self?.updateTitle()
            self?.saveTabsSoon()
        }
        tab.didMoveDivider = { [weak self] in self?.saveTabsSoon() }
        tab.widthForSplitting = { [weak self] width, sharingEditor in
            guard let self, isPreviewEnabled, !isPreviewVisible else { return width }
            // 同じ本文ならプレビューは隠れたまま。ウィンドウの最小幅に含める分だけ確保する。
            if sharingEditor { return availableSplitWidth - minimumPreviewWidth }
            return workspaceWidthWithPreview
        }
        tab.closeTabOrHide = { [weak self] in self?.closeTabOrHide() }
        tab.closeTab = { [weak self, weak tab] in
            guard let self else { return }
            // ドラッグの取り消しでタブの順番が戻るので、番号はそのあとに調べる。
            tabBar.cancelPress()
            guard let index = tabs.items.firstIndex(where: { $0 === tab }) else { return }
            closeTab(at: index)
        }
        tab.tabCommand = { [weak self] command in self?.handleTab(command) }
        tab.openListingTab = { [weak self, weak tab] in
            guard let self, workspace === tab else { return nil }
            handleTab(.new)
            return activePane
        }
        tab.openMediaTab = { [weak self, weak tab] url, kind in
            guard let self, workspace === tab else { return nil }
            // ドラッグの取り消しでタブの順番が戻るので、番号はそのあとに調べる。
            tabBar.cancelPress()
            let origin = tabs.selectedIndex
            if let index = tabs.items.firstIndex(where: {
                $0.activePane === externalMediaPane && $0.activePane.showsExternalMedia
            }) {
                if index != origin {
                    selectTab(index)
                    // 閉じると元のタブへ戻れるよう、使い回すタブも右隣へ移す。
                    tabs.moveSelected(to: index > origin ? origin + 1 : origin)
                    updateTitle()
                }
            } else {
                handleTab(.new)
            }
            externalMediaPane = activePane
            activePane.showMedia(url, kind, external: true)
            return activePane
        }
        tab.openGitView = { [weak self, weak tab] reader, reuse in
            guard let self, workspace === tab else { return }
            if reuse {
                tabBar.cancelPress()
                if let index = tabs.items.firstIndex(where: {
                    let pane = $0.activePane
                    return pane.fileEditor == nil && pane.gitView?.reader.sameWorktree(as: reader) == true
                }) {
                    selectTab(index)
                    return
                }
            }
            handleTab(.new, gitReader: reader)
        }
        tab.closeGitView = { [weak self, weak tab] in
            guard let self, workspace === tab else { return }
            if tabs.items.count > 1 { handleTab(.close) }
            else {
                activePane.leaveGitView()
                focusActivePane()
                updatePreview(immediately: true)
            }
        }
        tab.focusOpenEditor = { [weak self] url, file in self?.focusOpenEditor(url, file: file) }
        tab.findOpenEditor = { [weak self] url, file in
            self?.tabs.items.lazy.compactMap { $0.editor(for: url, file: file)?.pane }.first
        }
    }

    private func focusOpenEditor(_ url: URL, file: EditorFile?) -> PaneController? {
        tabBar.cancelPress()
        let order = [tabs.selectedIndex] + tabs.items.indices.filter { $0 != tabs.selectedIndex }
        for index in order {
            let tab = tabs.items[index]
            guard let match = tab.editor(for: url, file: file) else { continue }
            tab.focusPane(match.id)
            selectTab(index)
            if let editor = tab.activePane.fileEditor {
                tab.activePane.operations.editorHistory.record(editor.displayURL.path)
            }
            return tab.activePane
        }
        return nil
    }

    func open(_ request: ExternalOpenRequest) {
        // 前の依頼を確かめている間にペインを移っていても、後の依頼だけを開く。
        panes.forEach { $0.cancelExternalOpen() }
        switch request {
        case .reveal(let path): activePane.open(path: path)
        case .edit(let path, let line): activePane.open(path: path, edit: true, line: line)
        case .view(let path): activePane.open(path: path, viewing: true)
        }
    }

    fileprivate func closeTabOrHide() {
        if tabs.items.count == 1 { hideApplication?() }
        else { handleTab(.close) }
    }

    func handleTab(_ command: TabCommand, gitReader: GitViewReader? = nil) {
        if command == .reopen {
            guard canReopenTab else { return }
        } else if !hasOtherTabs && command != .new { return }
        if case .number(let number) = command {
            let index = number == 9 ? tabs.items.count - 1 : number - 1
            guard tabs.items.indices.contains(index), index != tabs.selectedIndex else { return }
        }
        tabBar.cancelPress()
        (window as? BrowserWindow)?.dismissKeymap()
        let previous = workspace
        switch command {
        case .new:
            previous.cancelInputForTabChange()
            insertTab(activePane.splitCopy(gitReader: gitReader), after: tabs.selectedIndex)
            return
        case .reopen:
            let closed = closedTabs.removeLast()
            previous.cancelInputForTabChange()
            let tab = PaneWorkspace(reopening: closed.tab, using: activePane)
            configure(tab)
            tabs.insert(tab, at: closed.index)
        case .next, .previous:
            previous.cancelInputForTabChange()
            if command == .next { tabs.next() } else { tabs.previous() }
        case .number(let number):
            selectTab(number == 9 ? tabs.items.count - 1 : number - 1)
            return
        case .close:
            closeTab(at: tabs.selectedIndex)
            return
        }
        showTab(replacing: previous)
    }

    private func insertTab(_ pane: PaneController, after index: Int) {
        let previous = workspace
        let tab = PaneWorkspace(pane: pane)
        configure(tab)
        tabs.insert(tab, after: index)
        showTab(replacing: previous)
    }

    var canTypeVimKeys: Bool {
        let editor = activePane.fileEditor?.model
        return activePane.inputMode == .navigation && !activePane.isChoosingLocation
            && (window?.firstResponder as? NSTextView)?.isFieldEditor != true
            && !workspace.isJumping && !activePane.awaitingPrefixKey
            && (editor.map { !$0.isEnteringText && $0.pending.isEmpty } ?? true)
    }

    func tabShortcut(_ command: TabCommand) -> ListShortcut {
        let editor = activePane.fileEditor?.model
        let vim = canTypeVimKeys && !activePane.hasPendingMenuKeys && !activePane.savingEditor
        switch command {
        case .new:
            let key = editor != nil || activePane.gitView != nil ? TabShortcut.newCommand : TabShortcut.new
            return ListShortcut(vim ? key : "", TabShortcut.newEquivalent)
        case .reopen: return TabShortcut.reopen
        case .close:
            let cancels = activePane.awaitingPrefixKey || editor?.enteringCommand == true
            return ListShortcut(vim ? TabShortcut.close : "", cancels ? "" : TabShortcut.closeEquivalent)
        case .next, .previous:
            let keys = command == .next ? TabShortcut.next : TabShortcut.previous
            return ListShortcut(vim && editor?.visual != true ? keys.vim : "", keys.key, keys.modifiers)
        case .number: return .none
        }
    }

    func tabMenu(at point: NSPoint) -> NSMenu {
        let menu = ShortcutMenu(title: "")
        // キーを受け取るのは、右クリックしたタブが裏にあっても今のペイン。
        let newKey = tabShortcut(.new)
        menu.addCommand("新しいタブ", vim: newKey.vim, keyEquivalent: newKey.key) { [weak self] in
            self?.handleTab(.new)
        }
        guard let index = tabBar.tabIndex(at: point) else { return menu }
        let target = tabs.items[index]
        // メニューを開いたあとにタブの並びが変わっても、同じ位置の別のタブを操作しない。
        func onTarget(_ action: @escaping @MainActor (BrowserWindowController, Int) -> Void) -> @MainActor () -> Void {
            { [weak self, weak target] in
                guard let self, let target, let index = tabs.items.firstIndex(where: { $0 === target }) else { return }
                action(self, index)
            }
        }
        menu.addCommand("複製", perform: onTarget { browser, index in
            browser.workspace.cancelInputForTabChange()
            browser.insertTab(browser.tabs.items[index].activePane.duplicateListing(), after: index)
        })
        menu.addItem(.separator())
        let close = tabShortcut(.close)
        menu.addCommand("閉じる", vim: close.vim, keyEquivalent: close.key,
                        perform: onTarget { $0.tabBar.close?($1) })
        menu.addCommand("ほかを閉じる", enabled: canCloseOtherTabs,
                        perform: onTarget { $0.closeOtherTabs(keeping: $1) })
        return menu
    }

    private var canCloseOtherTabs: Bool {
        tabs.items.count > 1 && activePane.operations.pasteDestination == nil
            && activePane.inputMode == .navigation && !activePane.isChoosingLocation && !activePane.awaitingPrefixKey
            && activePane.commitPanel == nil && activePane.confirmPanel == nil && activePane.pushPanel?.phase != .confirming
    }

    private enum CloseBlocker: String, CaseIterable {
        case operating = "操作中", saving = "保存中", unsaved = "未保存"
    }

    private func closeBlocker(_ tab: PaneWorkspace) -> CloseBlocker? {
        if tab.panes.contains(where: \.isOperating) { return .operating }
        if tab.panes.contains(where: \.savingEditor) { return .saving }
        if tab.panes.contains(where: \.editorDirty) { return .unsaved }
        return nil
    }

    private func closeOtherTabs(keeping index: Int) {
        guard canCloseOtherTabs else { return }
        selectTab(index)
        var remaining: [CloseBlocker: Int] = [:]
        // 先に残すタブへ移り、ほかのタブは表示せずに後ろから閉じる。
        for i in tabs.items.indices.reversed() where i != index {
            let tab = tabs.items[i]
            if let reason = closeBlocker(tab) {
                remaining[reason, default: 0] += 1
                continue
            }
            removeTab(at: i)
        }
        updateTitle()
        saveTabsSoon()
        if !remaining.isEmpty {
            let reasons = CloseBlocker.allCases.compactMap { reason in
                remaining[reason].map { "\(reason.rawValue)\($0)件" }
            }
            if activePane.awaitingPrefixKey || activePane.gitChangesTask != nil { activePane.cancelPendingKeys() }
            workspace.cancelJump()
            activePane.setStatus("閉じられなかったタブ　" + reasons.joined(separator: "・"))
        }
    }

    private func closeTab(at index: Int) {
        guard tabs.items.count > 1, tabs.items.indices.contains(index) else { return }
        let closing = tabs.items[index]
        let isActive = closing === workspace
        if isActive { closing.cancelInputForTabChange() }
        if let blocker = closeBlocker(closing) {
            let reason = switch blocker {
            case .operating: "ファイル操作中のペインは閉じられません"
            case .saving, .unsaved:
                isActive && (activePane.editorDirty || activePane.savingEditor)
                    ? "編集中のファイルを先に保存してください" : "ほかのペインに編集中のファイルがあります"
            }
            // 一覧のコマンド入力とGitの取得中表示はステータスメッセージより優先される。
            if activePane.awaitingPrefixKey || activePane.gitChangesTask != nil { activePane.cancelPendingKeys() }
            activePane.setStatus(reason)
            if isActive {
                focusActivePane()
                activePane.refuse()
            }
            return
        }
        removeTab(at: index)
        saveTabsSoon()
        if isActive {
            showTab(replacing: closing)
        } else {
            updateTitle()
        }
    }

    /// 閉じられることを確かめたタブだけを記録する。ビューや編集中の本文は残さない。
    private func removeTab(at index: Int) {
        let tab = tabs.items[index]
        closedTabs.append((index, tab.closedTab))
        if closedTabs.count > 20 { closedTabs.removeFirst() }
        tab.panes.forEach { $0.prepareForClose() }
        tabs.close(at: index)
    }

    private func selectTab(_ index: Int) {
        guard index != tabs.selectedIndex else { return }
        let previous = workspace
        previous.cancelInputForTabChange()
        tabs.select(index)
        showTab(replacing: previous)
    }

    private func showTab(replacing previous: PaneWorkspace) {
        guard workspace !== previous else { focusActivePane(); return }
        previous.activePane.isActivePane = false
        // ペインの入れ替え中に届くリサイズ通知で、ドラッグして決めた比率を上書きしない。
        isRestoringPreview = true
        previous.removeFromSuperview()
        workspace.showPanes()
        split.insertArrangedSubview(workspace, at: 0)
        workspace.activePane.isActivePane = true
        activePane.recordGitView()
        updateTitle()
        updateMinimumSize()
        // タブを切り替えても分割ビューの高さが変わらず、リサイズ処理が走らない。
        // adjustSubviews() は新しいペインの幅0や、裏のタブに残った古い幅を使ってしまう。
        layoutSplit()
        isRestoringPreview = false
        window?.initialFirstResponder = activePane.preferredResponder
        focusActivePane()
        updatePreview(immediately: true)
        // プレビューの表示・非表示で本文の折り返しが変わる。最終の幅で位置を戻す。
        workspace.layoutSubtreeIfNeeded()
        for pane in workspace.panes { pane.fileEditor?.restoreViewport() }
        updateButtonHover()
        saveTabsSoon()
    }

    private func updateTitle() {
        let title = activePane.tabTitle
        window?.title = title
        titleBar.label.stringValue = title
        var items = tabs.items.map { tab in
            let pane = tab.activePane
            let gitView = pane.fileEditor == nil ? pane.gitView : nil
            return TabBar.Item(title: pane.tabTitle, isGitView: gitView != nil,
                               unpushedCount: gitView?.graph?.aheadCount ?? 0,
                               hasEditor: tab.panes.contains { $0.fileEditor != nil },
                               isUnsaved: tab.panes.contains { $0.fileEditor?.model.dirty == true })
        }
        let files = tabs.items.enumerated().compactMap { index, tab in tab.activePane.openFilePath.map { (index, $0) } }
        for ((index, _), folder) in zip(files, distinguishingFolders(of: files.map(\.1))) { items[index].folder = folder }
        tabBar.update(items, selectedIndex: tabs.selectedIndex)
    }

    private func updatePreview(immediately: Bool = false) {
        let shouldShow = shouldShowPreview
        let isVisible = isPreviewVisible
        if shouldShow != isVisible {
            guard !isDispatchingPaneClick else { return }
            if shouldShow {
                showPreview()
            } else {
                hidePreview()
            }
        }
        guard shouldShow, titleBar.afterFirstDraw == nil else { return }
        startWebWarmUpIfNeeded()
        let selection = activePane.selectedLocationPreview
        preview.update(selection?.entry ?? activePane.previewEntry, immediately: immediately || !isVisible,
                       folderSource: activePane.previewFolderSource, grepOffset: selection?.grepOffset,
                       resolvesCandidate: selection?.resolvesCandidate == true, changes: selection?.changes,
                       editor: selection == nil ? activePane.fileEditor : nil, showsDraft: selection == nil)
    }

    private func startWebWarmUpIfNeeded() {
        guard needsWebWarmUp, warmUpTask == nil else { return }
        warmUpTask = Task(priority: .background) { [weak self] in
            guard let self else { return }
            if !Task.isCancelled { try? await preview.warmUpAfterWindowDisplay() }
            warmUpTask = nil
            needsWebWarmUp = Task.isCancelled
            if needsWebWarmUp && shouldShowPreview { startWebWarmUpIfNeeded() }
        }
    }

    fileprivate func dispatchPaneClick(_ dispatch: () -> Void) {
        // 分割の幅を変える前に、マウスダウンを元の位置にあるビューへ渡す。
        // NSTextView と NSTableView がマウスボタンを離すまで追跡する間も、レイアウトを保つ。
        let wasDispatching = isDispatchingPaneClick
        isDispatchingPaneClick = true
        defer {
            isDispatchingPaneClick = wasDispatching
            if !wasDispatching, shouldShowPreview != isPreviewVisible { updatePreview(immediately: true) }
        }
        dispatch()
    }

    func focusActivePane() {
        window?.makeFirstResponder(activePane.preferredResponder)
    }

    /// 隠すときと終了するときのほか、強制終了に備えて、タブと分割が変わったあとにも保存する。フォルダの移動だけでは保存しない。
    /// 続けて変えた分は1回で書く。分割や新しいタブで開くフォルダも、待つ間に決まる。
    private func saveTabsSoon() {
        guard tabsSaveTask == nil else { return }
        tabsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.tabsSaveDelay)
            guard !Task.isCancelled else { return }
            self?.saveTabs()
        }
    }

    private func saveTabs() {
        tabsSaveTask?.cancel()
        tabsSaveTask = nil
        let isSaved = tabsStore.save(SavedTabs(tabs: tabs.items.map(\.saved), selectedTab: tabs.selectedIndex), layout: tabsLayout)
        if !isSaved && !exceedsTabsLimit { activePane.setStatus("タブか分割が多すぎるため、いまの並びは次の起動で戻せません") }
        exceedsTabsLimit = !isSaved
        // タブの保存を読めないときに開くフォルダ。
        defaults.set(activePane.directoryPath, forKey: Self.lastDirectoryKey)
    }

    func saveWindowState() {
        saveTabs()
        defaults.set(activePane.operations.editorHistory.paths, forKey: Self.editorHistoryKey)
        defaults.set(activePane.operations.gitViewHistory.paths, forKey: Self.gitViewHistoryKey)
        if let userPreviewFraction {
            defaults.set(Double(userPreviewFraction), forKey: Self.previewFractionKey)
        }
        // 境目をドラッグするまで既定の大きさを書かない。ダブルクリックで既定へ戻したら消す。
        if gitViewSplitChanged {
            for (value, key) in [(gitViewSplit.graphHeight, Self.gitGraphHeightKey), (gitViewSplit.treeWidth, Self.gitTreeWidthKey)] {
                if let value { defaults.set(Double(value), forKey: key) } else { defaults.set(nil, forKey: key) }
            }
        }
        // 切り替えるまで既定の並べ方を書かない。
        if gitDiffLayoutChanged { defaults.set(gitDiffLayout.rawValue, forKey: Self.gitDiffLayoutKey) }
        if gitImageModeChanged { defaults.set(gitImageMode.rawValue, forKey: Self.gitImageModeKey) }
        guard let userWindowSize, let data = try? JSONEncoder().encode(userWindowSize) else { return }
        defaults.set(data, forKey: Self.windowSizeKey)
    }

    private func minimumFrameSize(of window: NSWindow) -> NSSize {
        window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
    }

    func positionWindow(in visibleFrame: NSRect?) {
        guard let window else { return }
        // ディスプレイに合わせたサイズはその場で計算し、利用者が選んだサイズは次の表示に使う。
        let preferred = userWindowSize ?? BrowserWindow.defaultFrameSize
        let available = visibleFrame?.size ?? preferred
        let minimum = minimumFrameSize(of: window)
        let width = max(minimum.width, min(preferred.width, available.width))
        let height = max(minimum.height, min(preferred.height, available.height))
        let placement = visibleFrame ?? window.frame
        window.setFrame(NSRect(x: placement.midX - width / 2, y: placement.midY - height / 2,
                               width: width, height: height), display: false)
        if visibleFrame == nil { window.center() }
    }

    private func showPreview() {
        isRestoringPreview = true
        defer { isRestoringPreview = false }
        preview.view.frame = split.bounds
        split.addArrangedSubview(preview.view)
        updateMinimumSize()
        split.setPosition(workspaceWidthWithPreview, ofDividerAt: 0)
    }

    private func hidePreview() {
        warmUpTask?.cancel()
        preview.view.removeFromSuperview()
        split.adjustSubviews()
        updateMinimumSize()
        preview.update(nil)
    }

    private func togglePreview() {
        defaults.set(isPreviewEnabled, forKey: hiddenKey)
        updatePreview()
    }

    private func updateMinimumSize() {
        guard let window else { return }
        let panes = workspace.arrangement.minimum
        let previewWidth = isPreviewEnabled ? minimumPreviewWidth + split.dividerThickness : 0
        let minimum = NSSize(width: max(420, minimumWorkspaceWidth + previewWidth),
                             height: max(200, panes.height + titleBar.frame.height) + TabBar.height)
        window.contentMinSize = minimum
        if let size = window.contentView?.bounds.size, size.width < minimum.width || size.height < minimum.height {
            window.setContentSize(NSSize(width: max(minimum.width, size.width), height: max(minimum.height, size.height)))
        }
    }

    private var workspaceWidthWithPreview: CGFloat {
        let preferred: CGFloat
        if let draggedDivider, draggedDivider.availableWidth == availableSplitWidth {
            // 同じ幅なら、ドラッグで決めた0.5 pt単位の位置もそのまま使う。
            preferred = draggedDivider.position
        } else {
            preferred = (availableSplitWidth * (1 - (userPreviewFraction ?? 0.4))).rounded()
        }
        return max(minimumWorkspaceWidth, min(availableSplitWidth - minimumPreviewWidth, preferred))
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // ウィンドウのリサイズでも通知が来る。丸めや最小幅の制約を受けた表示幅を比率に戻さない。
        guard isPreviewVisible, !isRestoringPreview, availableSplitWidth > 0,
              workspace.frame.width != workspaceWidthWithPreview else { return }
        let position = workspace.frame.width
        guard position > 0, position < availableSplitWidth else { return }
        draggedDivider = (position, availableSplitWidth)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        minimumWorkspaceWidth
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        availableSplitWidth - minimumPreviewWidth
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutSplit()
    }

    private func layoutSplit() {
        guard isPreviewVisible else {
            workspace.frame = split.bounds
            return
        }
        let width = workspaceWidthWithPreview
        workspace.frame = NSRect(x: 0, y: 0, width: width, height: split.bounds.height)
        preview.view.frame = NSRect(x: width + split.dividerThickness, y: 0,
                                    width: max(0, availableSplitWidth - width), height: split.bounds.height)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        titleBar.isWindowKey = true
        updateButtonHover()
    }

    func windowDidResignKey(_ notification: Notification) {
        tabBar.cancelPress()
        updateButtonHover()
        titleBar.isWindowKey = false
        activePane.cancelPendingKeys()
    }

    private func updateButtonHover() {
        tabBar.updateButtonHover()
        guard let point = window?.mouseLocationOutsideOfEventStream else { return }
        for pane in workspace.panes { pane.updateNavigationHover(at: point) }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        liveResizeStartSize = window?.frame.size
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        defer { liveResizeStartSize = nil }
        guard let window, let liveResizeStartSize, window.frame.size != liveResizeStartSize,
              !window.isZoomed, !window.styleMask.contains(.fullScreen) else { return }
        userWindowSize = window.frame.size
    }

    func windowWillClose(_ notification: Notification) {
        for pane in panes { pane.prepareForClose() }
        preview.update(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideApplication?()
        return false
    }
}

final class WindowTitleBar: NSView {
    var afterFirstDraw: (() -> Void)?
    let label = NSTextField(labelWithString: "")
    var isWindowKey = false { didSet { updateTitleOpacity() } }

    init() {
        super.init(frame: .zero)
        label.alignment = .center
        label.font = .titleBarFont(ofSize: 0)
        label.textColor = .windowFrameTextColor
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false) // ウィンドウ自身に同じタイトルがある。
        let sparrow = WindowSparrow()
        for subview in [label, sparrow] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 82),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -82),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            sparrow.widthAnchor.constraint(equalToConstant: 18),
            sparrow.heightAnchor.constraint(equalTo: sparrow.widthAnchor),
            sparrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            sparrow.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateTitleOpacity()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTitleOpacity()
    }

    private func updateTitleOpacity() {
        // macOSの非アクティブな標準タイトルを描画し、文字の濃さを合わせた。
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let inactiveOpacity = isDark ? 0.445 : 0.49
        label.alphaValue = isWindowKey ? 1 : inactiveOpacity
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        if let afterFirstDraw {
            self.afterFirstDraw = nil
            DispatchQueue.main.async { afterFirstDraw() }
        }
    }
}

final class WindowSparrow: NSImageView {
    private static let artwork: NSImage? = {
        // swift run・swift testではアプリバンドルを組み立てない。
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/tsuzura.png")
        let url = Bundle.main.url(forResource: "tsuzura", withExtension: "png") ?? source
        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(file, 0, nil),
              let crop = image.cropping(to: CGRect(x: 300, y: 330, width: 360, height: 360)) else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: 18, height: 18))
    }()

    init() {
        super.init(frame: .zero)
        image = Self.artwork
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}

/// 背面でメニューを選んだときだけ作る。確認の準備中にアプリが切り替わったら前面を奪わない。
@MainActor final class MenuActivation: NSObject {
    private weak var window: BrowserWindow?

    init?(in window: NSWindow?) {
        guard let window = window as? BrowserWindow, !window.applicationIsActive else { return nil }
        self.window = window
        super.init()
        window.workspaceNotifications.addObserver(self, selector: #selector(cancel(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func cancel(_ notification: Notification) { window = nil }

    func activateIfNeeded() {
        guard let window, !window.applicationIsActive else { return }
        window.activateForInput()
    }
}

class BrowserWindow: NSWindow {
    static let defaultFrameSize = NSSize(width: 1120, height: 700)
    private enum MousePress {
        case titleBar(NSEvent)
        case path(PathField, boundsInWindow: NSRect)
        case preview
        case controlPreview(ControlPreviewClick)
    }
    // Ctrl+クリックではWebKitがリンク先を返す前にドラッグやマウスアップが届くことがある。
    private final class ControlPreviewClick {
        let start: NSPoint
        var dragged = false
        var released = false
        var open: (@MainActor () -> Void)?

        init(_ start: NSPoint) { self.start = start }

        func moved(to point: NSPoint) {
            if hypot(point.x - start.x, point.y - start.y) > 3 { dragged = true }
        }
    }
    private var mousePress: MousePress?
    private var heldJumpKeys: Set<UInt16> = []
    private var heldHistoryKeys: [UInt16: NSEvent.ModifierFlags] = [:]
    private(set) var menuPreparation: Task<Void, Never>?
    private var menuRequest = 0 {
        didSet {
            menuPreparation?.cancel()
            menuPreparation = nil
            if case .controlPreview = mousePress { mousePress = nil }
        }
    }
    private var trackingContextMenu = false

    convenience init() {
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let frame = NSRect(origin: .zero, size: Self.defaultFrameSize)
        self.init(contentRect: Self.contentRect(forFrameRect: frame, styleMask: style),
                  styleMask: style, backing: .buffered, defer: false)
    }

    private(set) var keymap: KeymapView?

    func showKeymap(_ context: KeymapView.Context) {
        guard let contentView, keymap == nil else { return }
        let help = KeymapView(context)
        help.frame = contentLayoutRect
        help.autoresizingMask = [.width, .height]
        contentView.addSubview(help)
        keymap = help
        help.layoutSubtreeIfNeeded()
    }

    func dismissKeymap() {
        keymap?.removeFromSuperview()
        keymap = nil
    }

    override func resignKey() {
        menuRequest += 1
        dismissKeymap()
        mousePress = nil
        super.resignKey()
    }

    override func close() {
        mousePress = nil
        super.close()
    }

    override func performClose(_ sender: Any?) {
        guard let browser = windowController as? BrowserWindowController else {
            super.performClose(sender)
            return
        }
        // performClose の既定動作では、デリゲートが閉じる操作を止めると警告音が鳴る。
        mousePress = nil
        if let button = sender as? NSButton, button === standardWindowButton(.closeButton) {
            browser.hideApplication?()
        } else {
            browser.closeTabOrHide()
        }
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let browser = windowController as? BrowserWindowController, let target = responder as? NSView,
           browser.preview.isViewLoaded, target.isDescendant(of: browser.preview.view) { return false }
        return super.makeFirstResponder(responder)
    }

    /// 打鍵とクリックで、全ペインの表示中と開始待ちの演出を打ち切る。入力欄・ショートカット・キーリピートも含める。
    private func endFeedback(for event: NSEvent) {
        guard [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
              let browser = windowController as? BrowserWindowController else { return }
        // パスのボタンは離したときにキーの処理で世代を進める。押した時点で再表示を
        // 取り消すと、離すまでに履歴の位置が一覧へ戻り、そこからもう1つ戻ってしまう。
        let button = event.type == .leftMouseDown
            ? contentView?.superview?.hitTest(event.locationInWindow) as? FolderNavigationButton : nil
        for pane in browser.panes {
            if event.type != .keyDown { pane.fileEditor?.dismissGitPreview(outsideClickAt: event.locationInWindow) }
            if button?.target !== pane { pane.invalidateFeedback() }
            pane.lastKeyWasRepeat = event.type == .keyDown && event.isARepeat
        }
    }

    private func isEditMenuShortcut(_ key: KeyStroke?) -> Bool {
        guard let key, key.modifiers == .command else { return false }
        return ["a", "x", "c", "v", "z"].contains(key.key)
    }

    // 読み取りエラーで一覧が隠れると、ウィンドウがファーストレスポンダーになる。
    private var listHistoryPane: PaneController? {
        guard let pane = (windowController as? BrowserWindowController)?.activePane,
              pane.fileEditor == nil, pane.gitView == nil, keymap == nil,
              pane.inputMode == .navigation, (firstResponder as? NSTextView)?.isFieldEditor != true else { return nil }
        return pane
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undoFiles(_:)), let pane = listHistoryPane {
            return pane.canPerformListEdit(.undo)
        }
        return super.validateUserInterfaceItem(item)
    }

    @objc(undo:) func undoFiles(_ sender: Any?) {
        if let pane = listHistoryPane {
            guard pane.acceptsStandardFileAction(from: sender) else { return }
            _ = pane.handle(key: KeyStroke("z", modifiers: .command))
        } else { firstResponder?.undoManager?.undo() }
    }

    // 一覧のやり直しはperformKeyEquivalentかperformMenuCommandで処理する。
    @objc(redo:) func redoText(_ sender: Any?) {
        if let pane = listHistoryPane, !pane.acceptsStandardFileAction(from: sender) { return }
        firstResponder?.undoManager?.redo()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if trackingContextMenu { return true }
        if event.type == .keyDown { menuRequest += 1 }
        endFeedback(for: event)
        if consumesKeyRepeat(event) { return true }
        if event.type == .keyDown { mousePress = nil }
        if event.type == .keyDown, let browser = windowController as? BrowserWindowController,
           browser.keyWindowCheck?(self) ?? isKeyWindow {
            let pane = browser.activePane
            if let panel = pane.commitPanel {
                if panel.handleEquivalent(event) { return true }
                return super.performKeyEquivalent(with: event)
            }
            if handleTabShortcut(event, in: browser) || handleRightPaneKey(event, in: pane) { return true }
            if pane.confirmPanel != nil || pane.pushPanel?.phase == .confirming { return super.performKeyEquivalent(with: event) }
            if keymap != nil {
                // 背後の本文にフォーカスが残るので、編集メニューより先に消費する。
                let key = KeyStroke(event: event)
                if isEditMenuShortcut(key) { return true }
                switch PaneKeys.interpret(key, after: [], mode: .navigation) {
                case .command(.enterPath), .command(.redo): return true
                default: return super.performKeyEquivalent(with: event)
                }
            }
            if browser.workspace.isJumping || pane.awaitingQuickSwitch { return handlePaneKey(event, in: browser) }
            if pane.fileEditor != nil, let redo = event.editorRedoEquivalent {
                sendEvent(redo)
                return true
            }
            let key = KeyStroke(event: event, editor: pane.fileEditor != nil)
            if pane.fileEditor != nil && event.modifierFlags.contains(.command) {
                if key == KeyStroke("w", modifiers: .command) || key == KeyStroke("j", modifiers: .command)
                    || key?.editorJumpCharacter != nil
                    || key?.editorHalfPageCharacter != nil || key?.editorNumberCharacter != nil {
                    if pane.handle(key: key) { return true }
                }
                return super.performKeyEquivalent(with: event)
            }
            // Ctrlを離さず分割したときも、2打目のリピートを分割先へ渡さない。
            if pane.awaitingPrefixKey {
                return pane.fileEditor == nil ? pane.handle(key: key) : handlePaneKey(event, in: browser)
            }
            if pane.gitView != nil, !pane.isChoosingLocation,
               key?.editorHalfPageCharacter != nil || key == KeyStroke("c", modifiers: .command)
                || key == KeyStroke("j", modifiers: .command),
               (firstResponder as? NSTextView)?.isFieldEditor != true { return pane.handle(key: key) }
            // 画像や動画の表示中は、フォーカスがWebKitや再生の操作部にあっても、一覧と同じショートカットを受ける。
            if pane.mediaView != nil, pane.inputMode == .navigation,
               case .command = PaneKeys.interpret(key, after: [], mode: .navigation) {
                return handlePaneKey(event, in: browser)
            }
            switch PaneKeys.interpret(key, after: [], mode: .navigation) {
            case .command(.enterPath):
                if pane.handle(key: key) { return true }
            case .command(.redo) where key?.key == "r":
                if listHistoryPane != nil, pane.operations.pasteDestination === pane {
                    return handlePaneKey(event, in: browser)
                }
                if pane.handle(key: key) { return true }
            case .command(.undo), .command(.redo):
                if listHistoryPane != nil, event.modifierFlags.contains(.command) {
                    return handlePaneKey(event, in: browser)
                }
            case .command(.back), .command(.forward),
                 .command(.selectAll), .command(.copy), .command(.cut), .command(.paste),
                 .command(.trash), .command(.rename), .command(.createFolder):
                if firstResponder === pane.table, pane.inputMode == .navigation,
                   event.modifierFlags.contains(.command) || Int(event.keyCode) == kVK_F2 {
                    return handlePaneKey(event, in: browser)
                }
            case .command(.openInSplit):
                if pane.fileEditor == nil, pane.gitView == nil, pane.inputMode == .navigation,
                   (firstResponder as? NSTextView)?.isFieldEditor != true {
                    return handlePaneKey(event, in: browser)
                }
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if trackingContextMenu && event.type == .keyDown { return }
        if [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { menuRequest += 1 }
        // キーマップや候補一覧が1回目を受けても、2回目を以前のクリックと組にしない。
        if event.type == .leftMouseDown, event.clickCount == 1, let browser = windowController as? BrowserWindowController {
            for pane in browser.panes { pane.cancelRowClick() }
        }
        endFeedback(for: event)
        if consumesKeyRepeat(event) { return }
        if let bar = (windowController as? BrowserWindowController)?.tabBar, bar.isTrackingPress {
            switch event.type {
            case .leftMouseDragged: bar.mouseDragged(with: event); return
            case .leftMouseUp: bar.mouseUp(with: event); return
            case .leftMouseDown: bar.cancelPress()
            case .otherMouseUp where event.buttonNumber == 2: bar.otherMouseUp(with: event); return
            default: break
            }
        }
        let menuClick = event.type == .rightMouseDown || event.type == .rightMouseUp ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        if menuClick, keymap == nil, let browser = windowController as? BrowserWindowController {
            let bar = browser.tabBar
            let point = bar.convert(event.locationInWindow, from: nil)
            let pane = browser.activePane
            // パネル表示中のCtrl+クリックもAppKitに渡すと、タブや一覧の左クリックになり得る。
            let canPresent = event.type != .rightMouseUp && !bar.isTrackingPress && attachedSheet == nil
                && pane.commitPanel == nil && pane.confirmPanel == nil && pane.pushPanel == nil
            if bar.bounds.contains(point) {
                guard canPresent else { return }
                mousePress = nil
                let responder = firstResponder as? NSView
                trackingContextMenu = true
                presentTabMenu(browser.tabMenu(at: point), at: point, in: bar)
                trackingContextMenu = false
                if browser.activePane === pane, let responder, responder.window === self, firstResponder !== responder {
                    makeFirstResponder(responder)
                }
                return
            }
            if let hit = contentView?.superview?.hitTest(event.locationInWindow),
               let target = browser.workspace.panes.first(where: {
                   guard let clip = $0.table.enclosingScrollView?.contentView else { return false }
                   return hit.isDescendant(of: clip)
               }) {
                // 名前やパスの入力中は、入力欄と候補一覧にフォーカスを残す。
                guard canPresent, pane.inputMode == .navigation else { return }
                mousePress = nil
                browser.dispatchPaneClick {
                    browser.workspace.focusPane(target)
                    let table = target.table
                    let location = event.locationInWindow
                    let point = table.convert(location, from: nil)
                    guard let menu = target.listMenu(at: table.row(at: point)) else { return }
                    guard makeFirstResponder(table) else { return }
                    let request = menuRequest
                    scheduleMenu { [weak self, weak target] in
                        guard let self, let target, request == menuRequest, target.acceptsListMenu,
                              table.window === self, firstResponder === table else { return }
                        trackContextMenu(menu, at: table.convert(location, from: nil), in: table)
                        if target.acceptsListMenu, firstResponder !== table { _ = makeFirstResponder(table) }
                    }
                }
                return
            }
        }
        if let browser = windowController as? BrowserWindowController, let panel = browser.activePane.commitPanel {
            if menuClick {
                if panel.acceptsEditorMenu { requestEditorMenu(event, in: panel.editor, browser: browser) }
                return
            }
            if event.type == .keyDown {
                if panel.discardMessage != nil { heldJumpKeys.insert(event.keyCode) }
                if panel.handle(event.editorEscapeEquivalent) { return }
            }
            sendAppKitEvent(event)
            return
        }
        if let browser = windowController as? BrowserWindowController, let panel = browser.activePane.confirmPanel {
            if event.type == .keyDown {
                if handleTabShortcut(event, in: browser) { return }
                heldJumpKeys.insert(event.keyCode)
                panel.handle(event)
                return
            }
            if panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)) {
                sendAppKitEvent(event)
                return
            }
        }
        if let browser = windowController as? BrowserWindowController, let panel = browser.activePane.pushPanel {
            // 送信を始めたあとのキーと、パネルに重ねて出す候補のクリックは、ふだんと同じ経路でペインへ渡す。
            if event.type == .keyDown {
                if panel.phase == .confirming {
                    if handleTabShortcut(event, in: browser) { return }
                    if event.modifierFlags.contains(.command) { sendAppKitEvent(event) }
                    else { panel.handle(event) { browser.handleTab($0) } }
                    return
                }
            } else if !browser.activePane.isChoosingLocation,
                      !(menuClick && panel.phase == .sending && !panel.panel.contains(panel.convert(event.locationInWindow, from: nil))),
                      panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)) {
                sendAppKitEvent(event)
                return
            }
        }
        if let keymap {
            if event.type == .keyDown {
                if let browser = windowController as? BrowserWindowController, handleTabShortcut(event, in: browser) { return }
                let key = KeyStroke(event: event)
                if key == KeyStroke("\u{1b}") || key == KeyStroke("q") || key == KeyStroke("?") {
                    if !event.isARepeat {
                        heldJumpKeys.insert(event.keyCode)
                        dismissKeymap()
                    }
                } else if event.modifierFlags.contains(.command) {
                    if !isEditMenuShortcut(key) { sendAppKitEvent(event) }
                } else {
                    keymap.handle(key)
                }
                return
            }
            if event.type == .leftMouseDown, !keymap.panel.frame.contains(keymap.convert(event.locationInWindow, from: nil)) {
                dismissKeymap()
                if keymap.frame.contains(event.locationInWindow) { return }
            } else { sendAppKitEvent(event); return }
        }
        if event.type == .leftMouseDragged, let mousePress {
            if case .preview = mousePress { sendAppKitEvent(event); return }
            if case .controlPreview(let click) = mousePress {
                click.moved(to: event.locationInWindow)
                return
            }
            self.mousePress = nil
            if case .titleBar(let down) = mousePress { performDrag(with: down) }
            return
        }
        if event.type == .leftMouseUp, let mousePress {
            self.mousePress = nil
            if case .controlPreview(let click) = mousePress {
                click.moved(to: event.locationInWindow)
                click.released = true
                if !click.dragged { click.open?() }
                return
            }
            if case .preview = mousePress {
                sendAppKitEvent(event)
                if let browser = windowController as? BrowserWindowController, !browser.preview.showsMarkdownCandidate {
                    browser.focusActivePane()
                }
                return
            }
            if case .path(let path, let bounds) = mousePress, bounds.contains(event.locationInWindow) {
                path.beginEditing?()
            }
            return
        }
        if event.type == .keyDown { mousePress = nil }
        if menuClick, let browser = windowController as? BrowserWindowController {
            let pane = browser.activePane
            if let source = browser.preview.menuSource(at: event.locationInWindow, in: self) {
                if event.type != .rightMouseUp { requestPreviewMenu(event, in: source, browser: browser) }
                return
            }
            if hitsWebPreview(event, in: browser) {
                if let git = pane.gitView, git.acceptsMenu {
                    if event.type != .rightMouseUp { requestGitMenu(at: event.locationInWindow, in: git) }
                } else if event.type == .leftMouseDown, (firstResponder as? NSTextView)?.isFieldEditor != true {
                    browser.focusActivePane()
                }
                return
            }
            // フィールドエディターへ配送すると、検索欄や候補の上に標準メニューが出る。
            if let editor = pane.fileEditor, pane.isChoosingLocation || editor.model.searchInput != nil { return }
            if let text = contentView?.superview?.hitTest(event.locationInWindow) as? EditorTextView,
               let editor = text.owner {
                requestEditorMenu(event, in: editor, browser: browser)
                return
            }
        }
        if event.type == .otherMouseDown, event.buttonNumber == 2,
           let bar = (windowController as? BrowserWindowController)?.tabBar,
           bar.bounds.contains(bar.convert(event.locationInWindow, from: nil)) {
            bar.otherMouseDown(with: event)
            return
        }
        if event.type == .otherMouseDown, event.buttonNumber == 3 || event.buttonNumber == 4,
           let browser = windowController as? BrowserWindowController,
           let hit = contentView?.superview?.hitTest(event.locationInWindow),
           let pane = browser.workspace.panes.first(where: { hit.isDescendant(of: $0.view) }),
           pane.fileEditor == nil, pane.gitView == nil, pane.inputMode == .navigation {
            browser.dispatchPaneClick {
                browser.workspace.focusPane(at: event.locationInWindow)
                pane.navigateHistory(buttonNumber: event.buttonNumber)
            }
            return
        }
        if event.type == .leftMouseDown, let browser = windowController as? BrowserWindowController {
            browser.workspace.cancelJump()
            mousePress = nil
            if browser.tabBar.bounds.contains(browser.tabBar.convert(event.locationInWindow, from: nil)) {
                browser.tabBar.mouseDown(with: event)
                return
            }
            if browser.titleBar.bounds.contains(browser.titleBar.convert(event.locationInWindow, from: nil)),
               !styleMask.contains(.fullScreen), !hitsWindowButton(at: event.locationInWindow) {
                if event.clickCount == 2 { titleBarDoubleClick(using: browser.defaults) }
                else if isMovable { mousePress = .titleBar(event) }
                return
            }
            // ペインの外に出た候補は、hitTestで入力中のペインを維持しても通常のクリック配送では行が選択されない。
            if browser.activePane.chooseOverlappingCandidate(at: event.locationInWindow) { return }
            if browser.preview.isViewLoaded, browser.preview.view.window === self,
               browser.preview.view.bounds.contains(browser.preview.view.convert(event.locationInWindow, from: nil)) {
                mousePress = .preview
                sendAppKitEvent(event)
                // AppKitの同期トラッキングがmouseUpまで消費した場合にもフォーカスを戻す。
                // 候補の入力を閉じると、WebKitからクリックが届く前にプレビューが切り替わる。
                if NSEvent.pressedMouseButtons & 1 == 0, !browser.preview.showsMarkdownCandidate { browser.focusActivePane() }
                return
            }
            browser.dispatchPaneClick {
                browser.workspace.focusPane(at: event.locationInWindow)
                let hit = contentView?.superview?.hitTest(event.locationInWindow)
                if let gutter = hit as? EditorLineNumbers {
                    // アクティブでないペインでも、フォーカス移動に使ったクリックをガターに渡す。
                    gutter.mouseDown(with: event)
                } else if let path = hit as? PathField, !path.isEditable {
                    mousePress = .path(path, boundsInWindow: path.convert(path.bounds, to: nil))
                } else {
                    sendAppKitEvent(event)
                }
            }
            return
        }
        guard event.type == .keyDown, let browser = windowController as? BrowserWindowController else {
            sendAppKitEvent(event)
            return
        }
        if handleTabShortcut(event, in: browser) { return }
        let pane = browser.activePane
        if handleRightPaneKey(event, in: pane) { return }
        let event = pane.fileEditor == nil ? event : (event.editorRedoEquivalent ?? event.editorEscapeEquivalent)
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            let key = KeyStroke(event: event)
            if pane.fileEditor?.model.searchInput != nil, !editor.hasMarkedText(),
               key == KeyStroke("i", modifiers: .control) {
                editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
                return
            }
            if pane.fileEditor != nil, !pane.isChoosingLocation, key == KeyStroke("w", modifiers: .control) {
                _ = pane.handle(key: key)
                return
            }
            // タブ操作と ⌘L 以外はフィールドエディタの入力コンテキストへ元のイベントを渡す。
            if !handlePathKey(event, in: pane) { editor.keyDown(with: event) }
        } else if !handlePaneKey(event, in: browser) {
            sendAppKitEvent(event)
        }
    }

    func sendAppKitEvent(_ event: NSEvent) { super.sendEvent(event) }

    override func drag(_ image: NSImage, at point: NSPoint, offset: NSSize, event: NSEvent,
                       pasteboard: NSPasteboard, source: Any, slideBack: Bool) {
        guard let table = source as? FileTableView, let pane = table.dataSource as? PaneController,
              let original = pasteboard.pasteboardItems, original.count > 1 else {
            sendAppKitDrag(image, at: point, offset: offset, event: event, pasteboard: pasteboard,
                           source: source, slideBack: slideBack)
            return
        }
        // writeRowsWith はペインの選択全体を書けるが、NSTableView はカーソル行の画像1件で
        // ドラッグを始める。AppKit に渡す項目数をペーストボードの項目数に合わせる。
        guard let writers = FilePasteboard(board: pasteboard).dragWriters(for: original) else {
            pane.setStatus("ファイルURLを準備できませんでした")
            pane.reload()
            return
        }
        let items = writers.map { writer in
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(NSRect(origin: point, size: image.size), contents: image)
            return item
        }
        let session = beginDraggingSession(items: items, event: event, source: table)
        session.animatesToStartingPositionsOnCancelOrFail = slideBack
    }

    func sendAppKitDrag(_ image: NSImage, at point: NSPoint, offset: NSSize, event: NSEvent,
                        pasteboard: NSPasteboard, source: Any, slideBack: Bool) {
        super.drag(image, at: point, offset: offset, event: event, pasteboard: pasteboard,
                   source: source, slideBack: slideBack)
    }

    // popUpは閉じるまで戻らない。メインキューを空けてからメニューのイベントループへ入る。
    private func scheduleMenu(_ show: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated { show() } }
    }

    private func requestEditorMenu(_ event: NSEvent, in editor: FileEditorView, browser: BrowserWindowController) {
        let text = editor.textView
        let location = event.locationInWindow
        let point = text.convert(location, from: nil)
        guard event.type != .rightMouseUp, text.visibleRect.contains(point), attachedSheet == nil,
              !editor.document.saving, !editor.model.isEnteringText || editor.model.mode == .insert,
              !text.hasMarkedText(), (firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        mousePress = nil
        browser.dispatchPaneClick {
            if browser.activePane.commitPanel == nil { browser.workspace.focusPane(at: location) }
            let pane = browser.activePane
            guard pane.preferredResponder === text, makeFirstResponder(text) else { return }
            if pane.commitPanel == nil { pane.cancelEditorMenuPrefixes() }
            editor.prepareMenu(at: point)
            let request = menuRequest
            menuPreparation = Task { [weak self, weak pane, weak editor] in
                guard let self, let pane, let editor, request == menuRequest,
                      let menu = await editor.editorMenu(in: pane), !Task.isCancelled else { return }
                scheduleMenu { [self] in
                    guard request == menuRequest, pane.isActivePane, editor.window === self,
                          firstResponder === editor.textView, keymap == nil, attachedSheet == nil else { return }
                    trackContextMenu(menu, at: editor.textView.convert(location, from: nil), in: editor.textView)
                    if pane.isActivePane, pane.preferredResponder === editor.textView, editor.window === self {
                        _ = makeFirstResponder(editor.textView)
                    }
                }
            }
        }
    }

    private func requestPreviewMenu(_ event: NSEvent, in source: NSView, browser: BrowserWindowController) {
        guard attachedSheet == nil, (firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        let pane = browser.activePane
        let request = menuRequest
        let point = source.convert(event.locationInWindow, from: nil)
        let controlClick = event.type == .leftMouseDown && event.clickCount == 1 &&
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .control &&
            source === browser.preview.markdownPage ? ControlPreviewClick(event.locationInWindow) : nil
        if let controlClick { mousePress = .controlPreview(controlClick) }
        // クリックを本文に配送しないため、一覧や入力欄からフォーカスを移す必要はない。
        // 一覧へ戻すと候補の入力が終わり、コピー中の本文まで切り替わってしまう。
        let responder = firstResponder
        menuPreparation = Task { [weak self, weak source, weak browser, weak pane] in
            guard let self, let source, let browser, let pane, request == menuRequest,
                  let action = await browser.preview.contextAction(at: point, in: source, for: pane, controlClick: controlClick != nil),
                  !Task.isCancelled else { return }
            scheduleMenu { [self] in
                guard request == menuRequest, browser.activePane === pane, firstResponder === responder,
                      source.window === self, !source.isHiddenOrHasHiddenAncestor,
                      attachedSheet == nil, keymap == nil else { return }
                switch action {
                case .menu(let menu):
                    if controlClick != nil { mousePress = nil }
                    trackContextMenu(menu, at: point, in: source)
                case .openInTab(let open):
                    // WebKitの応答とマウスアップはどちらが先でも、両方がそろってから開く。
                    guard let controlClick, !controlClick.dragged else { return }
                    if controlClick.released { open() }
                    else { controlClick.open = open }
                }
            }
        }
    }

    private func requestGitMenu(at location: NSPoint, in git: GitView) {
        // WebKitにはマウスイベントを渡さず、選択を残したまま表示中の要素を聞く。
        guard let page = [git.diff, git.web].first(where: {
            !$0.isHiddenOrHasHiddenAncestor && $0.bounds.contains($0.convert(location, from: nil))
        }) else { return }
        let point = page.convert(location, from: nil)
        let y = page.isFlipped ? point.y : page.bounds.height - point.y
        let request = menuRequest
        let script = page === git.diff ? "return gitDiff.context(x, y)" : "return gitGraph.context(x, y)"
        page.callAsyncJavaScript(script, arguments: ["x": point.x, "y": y], in: nil, in: .defaultClient) {
            [weak self, weak git, weak page] result in
            guard let self, let git, let page, request == menuRequest, git.window === self,
                  git.acceptsMenu, !page.isHiddenOrHasHiddenAncestor,
                  case .success(let value) = result, let hit = value as? [String: Any],
                  let menu = git.contextMenu(for: hit, in: page) else { return }
            makeFirstResponder(git)
            trackContextMenu(menu, at: point, in: page)
            if git.acceptsMenu, git.window === self { makeFirstResponder(git) }
        }
    }

    private func trackContextMenu(_ menu: NSMenu, at point: NSPoint, in page: NSView) {
        trackingContextMenu = true
        defer { trackingContextMenu = false }
        presentContextMenu(menu, at: point, in: page)
    }

    func presentContextMenu(_ menu: NSMenu, at point: NSPoint, in page: NSView) {
        menu.popUp(positioning: nil, at: point, in: page)
    }

    func presentTabMenu(_ menu: NSMenu, at point: NSPoint, in bar: TabBar) {
        menu.popUp(positioning: nil, at: point, in: bar)
    }

    var applicationIsActive: Bool { NSApp.isActive }
    var workspaceNotifications: NotificationCenter { NSWorkspace.shared.notificationCenter }

    // アクティブ化で全ペインを読み直すので、入力欄や確認パネルがキーを受け取れるようになってから呼ぶ。
    func activateForInput() {
        guard !applicationIsActive, isVisible else { return }
        NSApp.activate()
        if !isKeyWindow { makeKeyAndOrderFront(nil) }
    }

    private func hitsWebPreview(_ event: NSEvent, in browser: BrowserWindowController) -> Bool {
        if let field = browser.activePane.gitView?.refsField, !field.isHiddenOrHasHiddenAncestor,
           field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { return false }
        let git = browser.activePane.gitView
        let views = [git?.web, git?.diff, browser.preview.changePage].compactMap { $0 }
        return views.contains { web in
            web.window === self && !web.isHiddenOrHasHiddenAncestor
                && web.bounds.contains(web.convert(event.locationInWindow, from: nil))
        }
    }

    private func hitsWindowButton(at point: NSPoint) -> Bool {
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        return types.contains { type in
            guard let button = standardWindowButton(type), !button.isHiddenOrHasHiddenAncestor else { return false }
            return button.bounds.contains(button.convert(point, from: nil))
        }
    }

    private func handleTabShortcut(_ event: NSEvent, in browser: BrowserWindowController) -> Bool {
        if browser.tabBar.isTrackingPress, event.charactersIgnoringModifiers == "\u{1b}" {
            browser.tabBar.cancelPress()
            return true
        }
        // Ctrl+I もタブ文字になるので、入力欄へ渡す前に物理キーで区別する。
        if Int(event.keyCode) == kVK_Tab {
            switch event.modifierFlags.intersection([.control, .shift, .option, .command, .function]) {
            case .control: browser.handleTab(.next)
            case [.control, .shift]: browser.handleTab(.previous)
            default: return false
            }
            return true
        }
        guard event.modifierFlags.contains(.command), let key = KeyStroke(event: event) else { return false }
        // ジャンプ中も ⌘W はメニューの「閉じる」へ渡す。
        if key == KeyStroke("w", modifiers: .command) { browser.workspace.cancelJump() }
        guard let command = TabCommand.shortcut(key) else { return false }
        if command == .reopen && event.isARepeat { return true }
        browser.handleTab(command)
        return true
    }

    // macOSのコンテキストメニューのキーがCtrl+Enterなら、一覧と候補では分割を優先する。
    override func contextMenuKeyDown(_ event: NSEvent) {
        if KeyStroke(event: event) == KeyStroke("\r", modifiers: .control),
           let browser = windowController as? BrowserWindowController {
            endFeedback(for: event)
            if consumesKeyRepeat(event) { return }
            let pane = browser.activePane
            if handleRightPaneKey(event, in: pane) { return }
            if firstResponder === pane.table || pane.mediaView != nil && pane.inputMode == .navigation,
               keymap == nil, handlePaneKey(event, in: browser) { return }
        }
        super.contextMenuKeyDown(event)
    }

    /// 候補の入力中の ⌘Enter・Ctrl+Enter。離すまでの繰り返しは、開いたペインにも渡さない。
    private func handleRightPaneKey(_ event: NSEvent, in pane: PaneController) -> Bool {
        let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
        guard [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)), modifiers == .command || modifiers == .control,
              pane.submitLocationInRightPane() else { return false }
        heldJumpKeys.insert(event.keyCode)
        return true
    }

    private func handlePaneKey(_ event: NSEvent, in browser: BrowserWindowController) -> Bool {
        if browser.workspace.isJumping {
            heldJumpKeys.insert(event.keyCode)
            return browser.activePane.handle(key: KeyStroke(jumpEvent: event))
        }
        let pane = browser.activePane
        let key = KeyStroke(event: event, editor: pane.fileEditor != nil)
        // 予約を取り消したキーを離すまで、リピートで以前の履歴に進まない。
        if pane.operations.pasteDestination === pane {
            switch PaneKeys.interpret(key, after: [], mode: pane.inputMode) {
            case .command(.undo), .command(.redo): heldJumpKeys.insert(event.keyCode)
            default: break
            }
        }
        if listHistoryPane != nil, event.modifierFlags.contains(.command) {
            switch PaneKeys.interpret(key, after: [], mode: pane.inputMode) {
            case .command(.createFolder):
                guard firstResponder === pane.table || pane.mediaView != nil else { return false }
                heldJumpKeys.insert(event.keyCode)
            case .command(.selectAll), .command(.copy), .command(.cut), .command(.paste), .command(.trash):
                heldJumpKeys.insert(event.keyCode)
            case .command(.undo), .command(.redo):
                heldHistoryKeys[event.keyCode] = event.modifierFlags.intersection([.command, .shift, .option, .control])
            default: break
            }
        }
        if firstResponder === pane.table, !pane.awaitingPrefixKey, key == KeyStroke("c", modifiers: .command),
           pane.copySelection(from: browser.preview) { return true }
        let handled = pane.handle(key: key)
        if browser.workspace.isJumping { heldJumpKeys.insert(event.keyCode) }
        // 入力欄を開いたキー(Gitビューの /)の繰り返しも、離すまで欄へ渡さない。
        if pane.holdsLastKey {
            pane.holdsLastKey = false
            heldJumpKeys.insert(event.keyCode)
        }
        return handled
    }

    private func consumesKeyRepeat(_ event: NSEvent) -> Bool {
        // 非アクティブ中に keyUp が届かなかった場合も、同じキーの新しい打鍵で解除する。
        if event.type == .keyUp || (event.type == .keyDown && !event.isARepeat) {
            heldJumpKeys.remove(event.keyCode)
            heldHistoryKeys[event.keyCode] = nil
            return false
        }
        guard event.type == .keyDown, let browser = windowController as? BrowserWindowController else { return false }
        if browser.workspace.isJumping || heldJumpKeys.contains(event.keyCode) { return true }
        // ⌘Z・⌘⇧Z は同じ修飾キーを保っている間だけ繰り返す。
        if let flags = heldHistoryKeys[event.keyCode],
           event.modifierFlags.intersection([.command, .shift, .option, .control]) != flags {
            heldJumpKeys.insert(event.keyCode)
            return true
        }
        let key = KeyStroke(event: event)
        if key == KeyStroke("w", modifiers: .command) { return true }
        guard browser.activePane.fileEditor == nil, browser.activePane.commitPanel == nil,
              (firstResponder as? NSTextView)?.isFieldEditor != true else { return false }
        let pane = browser.activePane
        switch PaneKeys.interpret(key, after: [], mode: pane.inputMode) {
        case .command(.closeOrHide): return true
        case .command(.cut), .command(.paste), .command(.trash), .command(.copy):
            return (firstResponder === pane.table || pane.mediaView != nil) && key?.modifiers == .command
        default: return false
        }
    }

    private func titleBarDoubleClick(using defaults: UserDefaults) {
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: performZoom(nil)
        }
    }

    private func handlePathKey(_ event: NSEvent, in pane: PaneController) -> Bool {
        guard event.modifierFlags.contains(.command), let key = KeyStroke(event: event),
              PaneKeys.interpret(key, after: [], mode: .navigation) == .command(.enterPath) else { return false }
        return pane.handle(key: key)
    }
}
