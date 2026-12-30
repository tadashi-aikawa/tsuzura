import AppKit
import TsuzuraCore

@MainActor
final class PaneController: NSViewController, @MainActor NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private var state: PaneState
    var directoryPath: String { state.directory.path }
    var directoryTitle: String {
        if let gitView { return gitView.reader.root.lastPathComponent }
        if directoryPath == "/" { return "/" }
        if directoryPath.utf8.elementsEqual(home.path.utf8) { return "~" }
        return state.directory.lastPathComponent
    }
    /// タブとタイトルバーに出す名前。
    var tabTitle: String { openFile?.lastPathComponent ?? directoryTitle }
    /// エディターかメディアの表示で開いているファイル。
    private var openFile: URL? { fileEditor?.displayURL ?? mediaView?.url }
    /// エディターかメディアの表示で開いているファイルのパス。ホームは `~` に縮める。
    var openFilePath: String? { openFile.map { displayPath($0.path, home: home.path) } }
    var inputMode: InputMode { state.inputMode }
    var isLoading: Bool { state.isLoading }
    var hasPendingMenuKeys: Bool {
        if let editor = fileEditor { return !editor.model.pending.isEmpty }
        if let gitView { return gitView.keys.isPending }
        return !(mediaView?.pendingKeys ?? state.pendingKeys).isEmpty
    }
    var isSelectingFiles: Bool { state.isSelecting }
    var sortOrder: PaneSortOrder { state.sortOrder }
    var showsHiddenFiles: Bool { state.showsHiddenFiles }
    var cursorIndex: Int? { state.cursorIndex }
    var previewEntry: FileEntry? {
        guard let editor = fileEditor else { return state.previewEntry }
        // 外部で削除されたファイルの代わりに、一覧でカーソルが移った別の行を表示しない。
        let path = editor.displayURL.path
        return state.entries.first { !$0.isDirectory && $0.path.utf8.elementsEqual(path.utf8) }
    }
    var previewFolderSource: PreviewController.FolderSource {
        .init(fileSystem: state.fileSystem, showsHiddenFiles: state.showsHiddenFiles,
              pane: ObjectIdentifier(self), revision: previewRevision,
              loadGitMarks: { [weak self, directory = state.directory] entry in
                  await self?.previewGitMarks(for: entry, in: directory)
              })
    }
    private var previewRevision: UInt64 = 0
    var cursorDidChange: (() -> Void)?
    /// フォルダ・開いているファイル・未保存の変更の有無のどれかが変わったか、Gitビューがグラフを読み直した。
    var titleDidChange: (() -> Void)?
    private var shownFile: (path: String, unsaved: Bool)?
    var togglePreview: (() -> Void)?
    var openExternally: (URL) -> Void = { if !NSWorkspace.shared.open($0) { NSSound.beep() } }
    var listApplications = ListApplications()
    private(set) var fileEditor: FileEditorView?
    private(set) var fileRead: Task<Void, Never>?
    fileprivate struct OpenedFile {
        let url: URL
        let gitReader: GitViewReader?
        let gitPath: String?

        func read(in fs: any FileSystem) -> EditorFile? {
            if let gitReader, let gitPath { return try? gitReader.readEditorFile(path: gitPath) }
            return try? fs.readEditorFile(url)
        }
    }
    struct ClosedPane {
        fileprivate let listing: SavedTabs.Pane
        fileprivate let git: GitViewReader?
        fileprivate let editor: (file: OpenedFile, cursor: Int)?
        fileprivate let media: URL?
        fileprivate let closesWithFile: Bool
    }
    private var reopening: ClosedPane?
    private var quittingEditor: ClosedPane?
    private var fileJumps = EditorFileJumpList<OpenedFile>()
    /// 一覧を表示せずにエディターかメディアの表示で始めたペイン。終えたら、一覧へ戻らずペインを閉じる。
    private var closesWithFile = false
    /// 画像・動画・音声・3Dモデルの表示。エディターと同じく一覧に重ね、同時には開かない。
    private(set) var mediaView: MediaView?
    /// 外から渡されたファイルを表示しているか。次に渡されたファイルも、このペインで表示する。
    private(set) var showsExternalMedia = false
    private(set) var fileJumpTask: Task<Void, Never>?
    /// Wikiリンクの見出しを本文から探す。1 MiBに近い本文では0.1秒を超えることがあるので、メインスレッドでは探さない。
    var findHeading: @MainActor (EditorWikiLink, String) async -> Int? = { link, text in await FileIO.run { link.headingLine(in: text) } }
    // 前後のファイルを読んでいる間に続けて入力した Ctrl+O(偽)と Ctrl+I(真)。
    private var queuedFileJumps: [Bool] = []
    var savingEditor: Bool { fileEditor?.document.saving == true }
    var editorDirty: Bool { fileEditor?.model.dirty == true || commitPanel != nil }
    var focusOpenEditor: ((URL, EditorFile?) -> PaneController?)?
    private(set) var gitView: GitView?
    private var gitViewTop: NSLayoutConstraint?
    var preferredResponder: NSView {
        if let confirmation = commitPanel?.discardMessage { return confirmation }
        return commitPanel?.editor.textView ?? fileEditor?.textView ?? mediaView ?? gitView ?? table as NSView
    }
    var layoutCommand: ((LayoutCommand) -> Void)?
    weak var workspace: PaneWorkspace?
    private var jumpQuery: String?
    private var editorJumpCommand: String?
    private var jumpHasNoMatches = false
    private var jumpMatches: [Int: RowJump.Match] = [:]
    private var prefixKeys = PanePrefixKeys()
    private var quickSwitchPrefix: String?
    var awaitingQuickSwitch: Bool { quickSwitchPrefix != nil }
    var awaitingPrefixKey: Bool {
        if awaitingQuickSwitch { return true }
        if fileEditor == nil, let gitView { return gitView.keys.awaitingPrefixKey }
        return prefixKeys.isPending && state.inputMode == .navigation
    }
    var isActivePane = true {
        didSet {
            // 表示前のペインには、ビューを作るときに反映する。
            guard isViewLoaded else { return }
            updatePath()
            updateRowColors()
            fileEditor?.active = isActivePane
            if !isActivePane {
                operations.cancelPaste(in: self)
                if pushPanel?.phase == .success { pushPanel?.dismiss() }
                cancelFileJump()
                // 続けてタブを開き直しても、裏に移ったタブの復元は続ける。
                if fileEditor == nil && reopening == nil { cancelFileRead() }
                // 離れている間に、表示を先のフォルダへ替えない。
                if mediaView != nil { cancelHistoryRead() }
            }
        }
    }
    private var readTask: Task<Void, Never>?
    private var historyReadTask: Task<Void, Never>?
    private(set) var gitRootTask: Task<Void, Never>?
    private(set) var gitChangesTask: Task<Void, Never>? {
        didSet { if isViewLoaded { updateStatus() } }
    }
    private let gitStatusLoader: GitStatusLoader
    private var supportsRelativePaths = false
    private var gitStatus: GitFolderStatus? {
        didSet { if !usesLocationGitStatus { showPaneGitStatusInCandidates() } }
    }
    /// 候補の印を、ペインの一覧ではなく検索の起点のフォルダで取得しているか。
    private var usesLocationGitStatus = false
    private var gitStatusGeneration: UInt64 = 0
    private(set) var gitStatusTask: Task<Void, Never>?
    private var gitStatusWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    var hasGitStatusWaiters: Bool { !gitStatusWaiters.isEmpty }
    let table = PaneFileTableView()
    private let pathField = PathField(labelWithString: "")
    private let backButton = FolderNavigationButton("戻る", shortcut: "⌘O", symbol: "chevron.left",
                                                    key: KeyStroke("o", modifiers: .command))
    private let forwardButton = FolderNavigationButton("進む", shortcut: "⌘I", symbol: "chevron.right",
                                                       key: KeyStroke("i", modifiers: .command))
    private let parentButton = FolderNavigationButton("親フォルダ", shortcut: "h", symbol: "arrow.up", key: KeyStroke("h"))
    private var displayedDirectory: String?
    private let fileIcons: FileIconCache
    private lazy var pathCompletionList = PathCompletionList(icons: fileIcons)
    private let home: URL
    private let visitedFolders: VisitedFolderStore
    private let recentFileSearch: any RecentFileSearching
    private let descendantSearch: DescendantSearch
    var grepCommand: String?
    private var grepTask: Task<Void, Never>?
    private enum LocationEntryKind {
        case path, visited, recent, editorHistory, descendants, gitChanges, gitRepositories, grep, wikiLink

        var usesDescendantSnapshot: Bool { self == .descendants || self == .gitChanges }
    }
    var selectedGrepMatch: GrepMatch? {
        guard let results = locationEntry?.grepResult?.matches, let row = pathCompletionList.selectedRow,
              results.indices.contains(row) else { return nil }
        return results[row]
    }
    var selectedLocationPreview: (entry: FileEntry, grepOffset: Int?, resolvesCandidate: Bool, changes: GitChangePreview?)? {
        guard let kind = locationEntry?.kind else { return nil }
        if kind == .grep {
            guard let match = selectedGrepMatch else { return nil }
            let entry = FileEntry(url: URL(filePath: match.candidate.path), isDirectory: false, values: nil)
            return (entry, match.offset, false, nil)
        }
        guard let candidate = pathCompletionList.selectedCandidate else { return nil }
        let folderPicker = kind == .path || kind == .visited || kind == .gitRepositories
        let isDirectory = folderPicker || candidate.isDirectory == true
        let url = URL(filePath: candidate.path, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        let entry = FileEntry(url: url, isDirectory: isDirectory, values: nil, fallbackModificationDate: candidate.modificationDate)
        // フォルダだけを選ぶ入力では種類が分かる。応答の遅いフォルダも本文の読み込み枠を塞がない。
        return (entry, nil, !folderPicker, locationEntry?.changes)
    }
    private enum PathCompletionCommand { case tab, next, previous }
    private enum PathListing {
        case loading
        case loaded([String])
    }
    private struct LocationEntry {
        let id = UUID()
        let kind: LocationEntryKind
        var directory: URL
        /// Gitビューの f で選んだ行のworktree。確定時に所属とブランチを照合し、開いたエディターにも引き継ぐ。
        var worktree: (reader: GitViewReader, source: GitCommitGraph.WorktreeSource)?
        var opensRightPane = false
        var query: PathCompletionQuery?
        var listings: [Data: PathListing] = [:]
        var queuedCommands: [PathCompletionCommand] = []
        var recentFiles: [RecentFile]?
        var repositories: GitRepositories?
        var queuedRepositorySubmit: String?
        var choseRepository = false
        var descendantEnumeration: DescendantSearch.Enumeration?
        var descendants: DescendantSearch.Snapshot?
        var changes: GitChangePreview?
        var filteredDescendantCount: Int?
        var descendantSubmitMessage: String?
        var refusal: String?
        var grepExecutable: URL?
        var grepResult: GrepSearch.Snapshot?
        var hasCurrentGrepResult = false
        /// gf またはプレビューで開くWikiリンク。候補を選ぶ間も開き方を保つ。
        var wiki: (link: EditorWikiLink, matches: EditorWikiLink.Matches, newTab: Bool)?
    }
    private var locationEntry: LocationEntry?
    var isChoosingLocation: Bool { locationEntry != nil }
    private var pathCompletions: PathCompletions?
    private var pathReadsInFlight: [Data: Task<Void, Never>] = [:]
    private var isClosed = false
    private var locationSubmitTask: Task<Void, Never>?
    /// 渡されたパスを確かめている処理。テストは完了を待つためだけに読む。
    private(set) var externalOpenTask: Task<Void, Never>?
    /// `open(path:edit:)` で移ったあと、読み込みを待って編集画面を開く処理。利用者の操作で `externalOpenTask` と一緒に取り消す。
    private var externalEditTask: Task<Void, Never>?
    private var recentFileSearchTask: Task<Void, Never>?
    private var repositorySearchTask: Task<Void, Never>?
    private var repositoryDeadline: Task<Void, Never>?
    private var locationGitStatusTask: Task<Void, Never>?
    private(set) var visitedRootTask: Task<Void, Never>?
    var visitedRootRefreshLimit: Duration = .milliseconds(80)
    private var descendantSearchTask: Task<Void, Never>?
    private var descendantFilterTask: Task<Void, Never>?
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let scroll = FileListScrollView()
    private var isRendering = false
    private var renderedSelection: Set<String> = []
    // 分割したときに他方の結果を消さないよう、操作結果はそのペインの下端に出す。
    private let statusLabel = PaneStatusField(labelWithString: "")
    private let positionLabel = NSTextField(labelWithString: "")
    private let footer = NSStackView()
    private var searchField: NSTextField?
    // Escで強調を消しても、再検索には確定済みの state.searchTerm を使う。
    private var highlightedNameQuery = "" {
        didSet { if oldValue != highlightedNameQuery { updateRowColors() } }
    }
    // ステータス行の上の入力欄。検索方向が無ければコミットの絞り込み。
    private var gitFilterField: NSTextField?
    private var treeSearchDirection: SearchDirection?
    // ブランチとタグの一覧でEnterの返答を待っている間の打鍵の番号。
    private var gitRefsSubmit = 0
    private static let narrowRefsMessage = "ウィンドウの幅が足りないため、ブランチとタグの一覧を出せません"
    /// 絞り込みのEnterで出した断り。語を替えたときと選べたときに、まだ出ていれば消す。
    private var gitFilterMessage: String?
    /// 直前に処理したキーの繰り返しを、離すまで捨てさせる。ウィンドウが読んで戻す。
    var holdsLastKey = false
    private var editorSearchMenu: EditorSearchCompletionMenu?
    private(set) var statusMessage = ""
    private let clipboard: FilePasteboard
    private var clipboardChangeCount: Int?
    private var cutFilesByURL: [String: FileReference] = [:]
    private let actions: FileActions
    let operations: PaneOperations
    private var pendingOperationReload: (focus: URL?, removed: [FileReference])?
    private(set) var isOperating = false {
        didSet {
            gitView?.refreshTreeControls()
            updateNavigationButtons()
        }
    }
    /// fetch・pull・pushの実行中か。準備中は含めない。準備が終わった時点で別のタブにいると操作を取り消すため。
    private var isSyncing = false
    private(set) var commitPanel: GitCommitPanel? { didSet { gitView?.refreshTreeControls() } }
    private(set) var discardPanel: GitDiscardPanel? { didSet { gitView?.refreshTreeControls() } }
    private(set) var switchPanel: GitSwitchPanel? { didSet { gitView?.refreshTreeControls() } }
    private(set) var resetPanel: GitResetPanel? { didSet { gitView?.refreshTreeControls() } }
    var confirmPanel: (any GitConfirmPanel)? { discardPanel ?? switchPanel ?? resetPanel }
    /// 直前のコミットか移る先を読み込んでいる間。続けて打った ZZ や Enter を、欄を開く前のGitビューへ渡さない。
    private var preparingPanel = false

    private struct StageInput {
        let action: GitStaging.Action
        let index: Int?
        let folder: GitViewState.Folder?
        let tree: Int
    }
    private var stagingQueue: [StageInput]? { didSet { gitView?.refreshTreeControls() } }

    var acceptsGitMenu: Bool {
        !preparingPanel && commitPanel == nil && confirmPanel == nil
            && (pushPanel == nil || pushPanel?.phase == .sending)
    }

    var acceptsGitClicks: Bool { acceptsGitMenu && (!isOperating || stagingQueue != nil) }

    // 送信パネルが受け取るキーと、作業中に開ける対象は、メニューとキーでそろえる。
    func allowsGitCommand(_ command: GitViewKeys.Command) -> Bool {
        if pushPanel != nil && !command.leavesGitView { return false }
        if command == .open { return !isOperating || isSyncing && gitView?.state.activeFolder != nil }
        return true
    }

    var canStartGitOperation: Bool {
        !isOperating && pushPanel == nil && commitPanel == nil && confirmPanel == nil
            && isActivePane && fileEditor == nil && gitView?.window?.attachedSheet == nil
    }

    func canStageFromTree(_ action: GitStaging.Action) -> Bool {
        guard acceptsGitClicks, let repo = gitView?.graph?.syncRepository else { return false }
        if let stagingQueue { return action != .discard && stagingQueue.last?.action.writesCommit != true }
        return !operations.isReserved(repo)
    }

    func startStaging(_ action: GitStaging.Action, in git: GitView, at index: Int? = nil,
                      folder: GitViewState.Folder? = nil) {
        let discarding = (action == .discard || action == .discardAll) && git.state.selection?.isWorkingTree == true
        defer {
            if discarding {
                let keys: GitViewKeys.RejectedConfirmation = action == .discardAll ? .tabThenEnter : .enter
                git.keys.rejectedConfirmation = discardPanel == nil ? keys : nil
            }
        }
        if discarding, git.isReadingFileList || git.treeRevision == nil {
            setStatus("一覧の更新後にもう一度\(action == .discard ? "d" : "Shift+D")を入力してください")
            return
        }
        // 連打中も移動は受け付ける。実行時のカーソル位置でなく、打鍵した行を記録する。
        if stagingQueue != nil {
            guard isActivePane, let tree = git.treeRevision, !git.isReadingFileList,
                  git.state.outline != .shown, git.state.selection?.isWorkingTree == true,
                  stagingQueue?.last?.action.writesCommit != true,
                  action == .toggleAll || action.writesCommit || action == .toggle else {
                setStatus("ステージ操作中のため、この操作は受け付けません")
                return
            }
            stagingQueue?.append(StageInput(action: action, index: index ?? git.state.fileIndex,
                                           folder: index == nil ? git.state.activeFolder : folder, tree: tree))
            return
        }
        guard canStartGitOperation, let window = git.window else { return }
        if action == .amend {
            startAmend(in: git, window: window)
            return
        }
        do {
            guard let plan = try git.plan(action, at: index, folder: folder) else { return }
            cancelFileRead()
            if plan.operation == .discard {
                // d に続く Enter を取りこぼさないよう、同じキーイベントの中で確認を始める。
                holdsLastKey = true
                let panel = GitDiscardPanel(plan, files: git.state.files)
                panel.frame = view.bounds
                panel.finish = { [weak self, weak git, weak window] approved in
                    guard let self else { return }
                    dismissDiscard()
                    guard approved, isActivePane, !isClosed, let git, gitView === git,
                          let window, git.window === window, window.attachedSheet == nil else { return }
                    execute(plan, in: git)
                }
                discardPanel = panel
                view.addSubview(panel)
                window.makeFirstResponder(panel)
                return
            }
            guard action == .commit else { execute(plan, in: git); return }
            holdsLastKey = true
            showCommitPanel(plan, in: git, window: window)
        } catch {
            setStatus(Self.detail(of: error))
        }
    }

    private static func detail(of error: Error) -> String {
        (error as? GitSync.Failure)?.message ?? (error as? GitViewError)?.status ?? error.localizedDescription
    }

    private func showCommitPanel(_ plan: GitStaging.Plan, in git: GitView, window: NSWindow) {
        let panel = GitCommitPanel(plan, board: clipboard.board)
        panel.frame = view.bounds
        panel.finish = { [weak self, weak git] message in
            guard let self, let git else { return }
            guard let message else {
                dismissCommit()
                setStatus("\(plan.operation.rawValue)を中止しました")
                return
            }
            if plan.leavesCommitUnchanged(message) {
                dismissCommit()
                setStatus("変更がないため、直前のコミットはそのままです")
            } else {
                execute(plan, in: git, message: message)
            }
        }
        commitPanel = panel
        view.addSubview(panel)
        window.makeFirstResponder(panel.editor.textView)
    }

    /// 直前のコミットとpush済みかを読んでから欄を開く。書き換える直前にも同じ条件を照らす。
    private func startAmend(in git: GitView, window: NSWindow) {
        let target: (reader: GitViewReader, head: String?, shown: GitStaging?)
        do { target = try git.amendTarget() } catch {
            setStatus(Self.detail(of: error))
            return
        }
        let row = git.state.current
        beginPreparing("直前のコミットを読み込み中…")
        Task {
            let result: Result<GitStaging.Plan, Error>
            do { result = .success(try await target.reader.amendment()) } catch { result = .failure(error) }
            endPreparing()
            guard canShowPanel(in: git, window: window), git.state.current == row else {
                setStatus("\(GitStaging.Plan.Operation.amend.rawValue)を取り消しました")
                return
            }
            do {
                let plan = try result.get()
                guard target.head == nil || target.head == plan.amending?.hash,
                      plan.snapshot.repository == git.graph?.syncRepository else {
                    throw GitViewError.failed("直前のコミットが変わりました。R でグラフを読み直してください")
                }
                guard try target.shown?.hasSameIndex(as: plan.snapshot) ?? true else {
                    throw GitViewError.failed("ステージが表示中の内容から変わりました。R で読み直してください")
                }
                (window as? BrowserWindow)?.dismissKeymap()
                cancelInput()
                setStatus("")
                showCommitPanel(plan, in: git, window: window)
            } catch {
                setStatus(Self.detail(of: error))
            }
        }
    }

    private func beginPreparing(_ message: String) {
        cancelFileRead()
        // C に続く ZZ や B に続く Enter を、長押しの分も含めて欄が開くまで捨てる。
        holdsLastKey = true
        preparingPanel = true
        isOperating = true
        setStatus(message)
    }

    private func endPreparing() {
        preparingPanel = false
        isOperating = false
    }

    /// 読み込みを待つ間に、別のタブへ移ったりエディターを開いたりしていないか。
    private func canShowPanel(in git: GitView, window: NSWindow) -> Bool {
        isActivePane && !isClosed && gitView === git && git.window === window && fileEditor == nil
            && window.attachedSheet == nil
    }

    func startReset(activation: MenuActivation? = nil) {
        guard let git = gitView, let graph = git.graph, let window = git.window else { return }
        git.keys.rejectedConfirmation = .enter
        guard let hash = git.resetTarget else {
            setStatus("移動先のコミットを1件選んでください")
            return
        }
        guard let repo = graph.syncRepository else {
            setStatus("作業ツリーの所属を確認できません")
            return
        }
        guard canStartGitOperation, stagingQueue == nil, operations.reserve(repo, showActivity: false) else {
            setStatus("このリポジトリでGitの操作中です")
            return
        }
        beginPreparing("リセットの準備中…")
        Task {
            let result: Result<GitReset, Error>
            do { result = .success(try await GitReset.prepare(hash, reader: git.reader, graph: graph)) }
            catch { result = .failure(error) }
            endPreparing()
            operations.finishSync(repo, pullStarted: false, checkout: false, refresh: false)
            guard canShowPanel(in: git, window: window), git.graph == graph, git.resetTarget == hash else {
                setStatus("リセットを取り消しました")
                return
            }
            do {
                let plan = try result.get()
                (window as? BrowserWindow)?.dismissKeymap()
                showResetPanel(plan, in: git, repo: repo, window: window)
                activation?.activateIfNeeded()
            } catch { setStatus(Self.detail(of: error)) }
        }
    }

    private func showResetPanel(_ plan: GitReset, reselecting previousMode: GitReset.Mode? = nil,
                                in git: GitView, repo: String, window: NSWindow) {
        cancelInput()
        setStatus("")
        let panel = GitResetPanel(plan, reselecting: previousMode)
        panel.frame = view.bounds
        panel.finish = { [weak self, weak git, weak window, weak panel] approved in
            guard let self, let panel else { return }
            dismissReset()
            guard approved, let git, let window, canShowPanel(in: git, window: window) else { return }
            execute(plan, mode: panel.mode, in: git, repo: repo, window: window)
        }
        resetPanel = panel
        view.addSubview(panel)
        window.makeFirstResponder(panel)
    }

    private func execute(_ plan: GitReset, mode: GitReset.Mode, in git: GitView, repo: String, window: NSWindow) {
        guard !isOperating, operations.reserve(repo) else {
            setStatus("このリポジトリでGitの操作中です")
            return
        }
        isOperating = true
        Task {
            var writing = false
            @MainActor func finish(refresh: Bool) {
                isOperating = false
                isSyncing = false
                operations.finishSync(repo, pullStarted: writing, checkout: writing && refresh, refresh: refresh,
                                      refreshMarks: refresh, committedTree: refresh ? plan.root : nil)
            }
            do {
                if mode == .hard {
                    try operations.beginPull(plan.root, operation: "リセット")
                    writing = true
                }
                isSyncing = true
                setStatus("リセット中…")
                let message = try await plan.execute(mode)
                git.afterReset = (plan.target.hash, mode != .hard)
                setStatus(message)
                finish(refresh: true)
            } catch let changed as GitReset.Changed {
                finish(refresh: false)
                guard canShowPanel(in: git, window: window) else {
                    setStatus("リセットを取り消しました")
                    return
                }
                showResetPanel(changed.plan, reselecting: mode, in: git, repo: repo, window: window)
            } catch {
                let uncertain = (error as? GitSync.Failure)?.uncertain == true
                let title = uncertain ? "リセットの結果が不明です" : "リセットできませんでした"
                setStatus(title)
                finish(refresh: uncertain)
                await showSyncFailure(GitSyncAlert.failure(title, detail: Self.detail(of: error)), window)
            }
        }
    }

    private func dismissReset() {
        guard let panel = resetPanel else { return }
        panel.finish = nil
        panel.removeFromSuperview()
        resetPanel = nil
        if isActivePane { view.window?.makeFirstResponder(gitView) }
    }

    var executeSwitch: (GitSwitch) async throws -> String = { try await $0.execute() }

    func startSwitch(to ref: String, graph: GitCommitGraph, activation: MenuActivation? = nil) {
        guard let git = gitView else { return }
        // 断ったあとに続けて打った Enter で、ファイルを開かない。
        git.keys.rejectedConfirmation = .enter
        if stagingQueue != nil {
            setStatus("ステージ操作中のため、\(GitSwitch.operation)を実行できません")
            return
        }
        guard canStartGitOperation, let window = git.window, git.graph == graph else { return }
        guard let repo = graph.syncRepository else {
            setStatus("作業ツリーの所属を確認できません")
            return
        }
        do { try operations.checkTree(git.reader.worktreeRoot, operation: GitSwitch.operation) } catch {
            setStatus(Self.detail(of: error))
            return
        }
        guard operations.reserve(repo, showActivity: false) else {
            setStatus("このリポジトリでGitの操作中です")
            return
        }
        beginPreparing("\(GitSwitch.operation)の準備中…")
        Task {
            let result: Result<GitSwitch, Error>
            do { result = .success(try await GitSwitch.prepare(ref, reader: git.reader, graph: graph)) }
            catch { result = .failure(error) }
            endPreparing()
            // 確認中はタブを閉じたり終了したりできる。切り替えるときに再び排他を取る。
            operations.finishSync(repo, pullStarted: false, checkout: false, refresh: false)
            guard canShowPanel(in: git, window: window), git.graph == graph else {
                setStatus("\(GitSwitch.operation)を取り消しました")
                return
            }
            let plan: GitSwitch
            do { plan = try result.get() } catch {
                setStatus(Self.detail(of: error))
                return
            }
            (window as? BrowserWindow)?.dismissKeymap()
            cancelInput()
            setStatus("")
            showSwitchPanel(plan, in: git, repo: repo, window: window)
            activation?.activateIfNeeded()
        }
    }

    private func showSwitchPanel(_ plan: GitSwitch, changed: Bool = false, in git: GitView, repo: String, window: NSWindow) {
        let panel = GitSwitchPanel(plan, changed: changed)
        panel.frame = view.bounds
        panel.finish = { [weak self, weak git, weak window] approved in
            guard let self else { return }
            dismissSwitch()
            guard approved, let git, let window, canShowPanel(in: git, window: window) else { return }
            execute(plan, in: git, repo: repo, window: window)
        }
        switchPanel = panel
        view.addSubview(panel)
        window.makeFirstResponder(panel)
    }

    private func execute(_ plan: GitSwitch, in git: GitView, repo: String, window: NSWindow) {
        guard !isOperating, operations.reserve(repo) else {
            setStatus("このリポジトリでGitの操作中です")
            return
        }
        isOperating = true
        Task {
            var writingTree = false, checkout = false
            @MainActor func finish(refresh: Bool = true) {
                isOperating = false
                isSyncing = false
                operations.finishSync(repo, pullStarted: writingTree, checkout: checkout, refresh: refresh && writingTree)
            }
            do {
                try operations.beginPull(plan.root, operation: GitSwitch.operation)
                writingTree = true
                isSyncing = true
                setStatus("\(plan.destination) へ切り替え中…")
                let message = try await executeSwitch(plan)
                checkout = true
                setStatus(message)
                finish()
            } catch let changed as GitSwitch.Changed {
                // まだ何も書き換えていない。今の内容でもう一度確かめてもらう。
                finish(refresh: false)
                guard canShowPanel(in: git, window: window) else {
                    setStatus("\(GitSwitch.operation)を取り消しました")
                    return
                }
                cancelInput()
                setStatus("")
                showSwitchPanel(changed.plan, changed: true, in: git, repo: repo, window: window)
            } catch {
                let failure = error as? GitSync.Failure
                checkout = failure?.checkoutStarted == true
                let title = failure?.uncertain == true ? "ブランチの切り替えの結果が不明です" : "ブランチを切り替えられませんでした"
                setStatus(title)
                finish()
                await showSyncFailure(GitSyncAlert.failure(title, detail: Self.detail(of: error)), window)
            }
        }
    }

    private func dismissSwitch() {
        guard let panel = switchPanel else { return }
        panel.finish = nil
        panel.removeFromSuperview()
        switchPanel = nil
        if isActivePane { view.window?.makeFirstResponder(gitView) }
    }

    private func dismissDiscard() {
        guard let panel = discardPanel else { return }
        panel.finish = nil
        panel.removeFromSuperview()
        discardPanel = nil
        if isActivePane { view.window?.makeFirstResponder(gitView) }
    }

    private func dismissCommit() {
        commitPanel?.removeFromSuperview()
        commitPanel = nil
        if isActivePane { view.window?.makeFirstResponder(gitView) }
    }

    private func execute(_ plan: GitStaging.Plan, in git: GitView, message: String = "") {
        guard git.window != nil, let repo = plan.snapshot.repository, !isOperating,
              operations.reserve(repo, showActivity: !plan.changesIndexOnly) else {
            let reason = "このリポジトリでGitの操作中です"
            commitPanel?.failed(reason)
            setStatus(reason)
            return
        }
        isOperating = true
        if plan.changesIndexOnly {
            stagingQueue = []
            Task { await changeIndex(plan, in: git, repo: repo) }
            return
        }
        Task {
            var writingTree = false, started = false
            defer {
                isOperating = false
                operations.finishSync(repo, pullStarted: writingTree, checkout: writingTree, refresh: started,
                                      refreshMarks: started && !writingTree,
                                      committedTree: started && plan.operation.writesCommit ? plan.snapshot.root : nil)
            }
            do {
                if plan.operation == .discard {
                    try operations.beginPull(plan.snapshot.root, operation: plan.operation.rawValue)
                    writingTree = true
                }
                started = true
                try await plan.execute(message: message)
                if plan.operation.writesCommit { dismissCommit() }
                if plan.operation == .amend {
                    setStatus("直前のコミットを修正しました")
                } else if plan.operation == .discard {
                    setStatus(plan.trashCount == plan.count
                        ? "新規ファイル\(plan.count)件をゴミ箱へ移しました" : "未ステージの変更を戻しました")
                } else {
                    setStatus("\(plan.operation.rawValue)しました")
                }
            } catch {
                let detail = (error as? GitSync.Failure)?.message ?? (error as? GitViewError)?.status ?? error.localizedDescription
                commitPanel?.failed(detail)
                setStatus(detail)
            }
        }
    }
    private func changeIndex(_ first: GitStaging.Plan, in git: GitView, repo: String) async {
        var plan = first
        var updated: GitStaging?
        var following: GitStaging.Action?
        defer {
            stagingQueue = nil
            isOperating = false
            operations.finishSync(repo, pullStarted: false, checkout: false, refresh: true,
                                  refreshMarks: true, updatedView: updated == nil ? nil : git)
            if let following, updated != nil { startStaging(following, in: git) }
        }
        do {
            while true {
                let result = try await plan.changeIndex()
                guard let result, git.applyStages(result.staging, dirtyCount: result.dirtyCount, plan: plan) else {
                    updated = nil
                    if stagingQueue?.isEmpty == false { setStatus("一覧が変わったため続きの操作を中止しました") }
                    return
                }
                updated = result.staging
                // 成功はチェックと件数で示す。ステータス行のブランチ名を消さない。
                guard let input = stagingQueue?.first else { return }
                stagingQueue?.removeFirst()
                guard input.tree == git.treeRevision, isActivePane else {
                    setStatus("操作先が変わったため続きの操作を中止しました")
                    return
                }
                if input.action.writesCommit { following = input.action; return }
                guard let next = try git.plan(input.action, at: input.index, folder: input.folder) else {
                    setStatus("操作先が変わったため続きの操作を中止しました")
                    return
                }
                plan = next
            }
        } catch {
            updated = nil
            let detail = (error as? GitSync.Failure)?.message ?? (error as? GitViewError)?.status ?? error.localizedDescription
            setStatus(detail)
        }
    }

    private(set) var pushPanel: GitPushPanel? { didSet { gitView?.refreshTreeControls() } }
    // 非同期クロージャの型にも @MainActor がないとシートをメインスレッド以外で開いてしまう。
    var showSyncFailure: @MainActor (NSAlert, NSWindow) async -> Void = { alert, window in
        _ = await alert.beginSheetModal(for: window)
    }
    var executeSync: (GitSync) async throws -> GitSync.Outcome = { try await $0.execute() }

    func startSync(_ action: GitSync.Action, graph: GitCommitGraph, activation: MenuActivation? = nil) {
        if stagingQueue != nil {
            setStatus("ステージ操作中のため、\(action.rawValue)を実行できません")
            return
        }
        guard canStartGitOperation, let gitView, let window = gitView.window, gitView.graph == graph else { return }
        guard let repo = graph.syncRepository else {
            setStatus("作業ツリーの所属を確認できません")
            return
        }
        guard operations.reserve(repo, action: action, source: gitView) else {
            setStatus("このリポジトリでGitの操作中です")
            return
        }
        isOperating = true
        setStatus("\(action.rawValue)の準備中…")
        Task {
            var pulling = false, checkout = false, refresh = false
            var feedback = ""
            var reserved = true
            @MainActor func finish() {
                guard reserved else { return }
                reserved = false
                isOperating = false
                isSyncing = false
                operations.finishSync(repo, pullStarted: pulling, checkout: checkout, refresh: refresh, feedback: feedback)
            }
            defer { finish() }
            do {
                let plan = try await GitSync.prepare(action, reader: gitView.reader, graph: graph)
                guard isActivePane, gitView.window === window, gitView.graph == graph,
                      fileEditor == nil, window.attachedSheet == nil else {
                    setStatus("Gitの操作を取り消しました")
                    return
                }
                if action == .push {
                    guard let preview = plan.push else { throw GitViewError.invalidOutput }
                    (window as? BrowserWindow)?.dismissKeymap()
                    cancelInput()
                    cancelFileRead()
                    let overlay = GitPushPanel(preview, returningTo: gitView)
                    overlay.onDismiss = { [weak self] in self?.pushPanel = nil }
                    overlay.frame = view.bounds
                    // 送信中に開いた候補の入力欄と一覧は、パネルの上に出す。
                    view.addSubview(overlay, positioned: .below, relativeTo: pathField.ring)
                    pushPanel = overlay
                    setStatus("")
                    // 確認中はタブを閉じたり終了したりできる。送信ボタンで再び排他を取る。
                    finish()
                    let approved = await overlay.confirm(activation: activation) { [weak self] in
                        guard let self, !isClosed, isActivePane, self.gitView === gitView, gitView.window === window,
                              fileEditor == nil, window.attachedSheet == nil, !isOperating else { return false }
                        guard operations.reserve(repo, action: .push, source: gitView) else {
                            setStatus("このリポジトリでGitの操作中です")
                            return false
                        }
                        isOperating = true
                        isSyncing = true
                        return true
                    }
                    guard approved else { return }
                    reserved = true
                }
                if action == .pull {
                    try operations.beginPull(plan.root)
                    pulling = true
                }
                refresh = true
                isSyncing = true
                setStatus("\(action.rawValue)中…")
                if action == .fetch { operations.recordFetchAttempt(repo) }
                let result = try await executeSync(plan)
                if action == .fetch { operations.setAutoFetchFailure(false, repo: repo) }
                checkout = result.checkedOut
                feedback = result.feedback
                // 裏で成功したときは、戻った直後のキー入力をパネルが消費しないように閉じる。
                if result.pushed && isActivePane { pushPanel?.complete() } else { pushPanel?.dismiss() }
                setStatus(result.message)
            } catch {
                pushPanel?.dismiss()
                let failure = error as? GitSync.Failure
                checkout = failure?.checkoutStarted == true
                let title = action.rawValue + (failure?.uncertain == true ? "の結果が不明です" : "できませんでした")
                let detail = failure?.message ?? (error as? GitViewError)?.status ?? error.localizedDescription
                setStatus(title)
                finish()
                await showSyncFailure(GitSyncAlert.failure(title, detail: detail), window)
            }
        }
    }
    private enum EditKind {
        case rename(FileEntry), create(folder: Bool)
    }
    private struct NameEdit {
        let kind: EditKind
        let row: Int
        let field: NSTextField
        var insertsRow: Bool { if case .create = kind { true } else { false } }
    }
    private var edit: NameEdit?
    /// 表示中の行のフィードバック。行のビューを設定し直すたびに反映する。
    private(set) var rowFeedback: RowFeedback?
    private(set) var copiedText: CopiedTextHighlight?
    private var feedbackTicker: Task<Void, Never>?
    /// 次の打鍵・クリックで進む。操作を始めたときの値と違えば、完了しても演出を始めない。
    private(set) var feedbackGeneration: UInt64 = 0
    /// 操作が成功して、再読み込みで現れるのを待つ行。
    private var pendingReveal: (items: [FileReference], generation: UInt64)?
    /// 直近の貼り付け先。次の打鍵で終わる演出とは別に、ペインごとに保持する。
    private var pastedItems: FeedbackTargets?
    /// 最後に履歴移動を受け付けたときの世代。
    private var historyGeneration: UInt64?
    /// 揺らしている行と、揺れの終わる時刻。行のビューの使い回しで別の行へ持ち越さないために持つ。
    private var shaking: (item: FileReference, until: ContinuousClock.Instant, duration: Duration)?
    /// 開く・閉じる動きの最中の行。揺れと同じく、行のビューの作り直しで続きから付け直す。
    private var rowSlide: RowSlide?
    /// 操作の完了時の一覧の姿。再読み込みで一覧が届いてから、ここから行を開く・閉じる。
    private var pendingSlide: PendingSlide?
    private var ghostViews: [RowGhostView] = []
    private var ghostTask: Task<Void, Never>?
    /// 操作のあとの再読み込みを待って始める演出があるか。
    private var feedbackAwaitsListing = false
    private static let slideKey = "tsuzura.slide"
    private static let slideHideKey = "tsuzura.slide.hide"
    /// 行のアニメーションに、付けたときの行の番号を持たせる。使い回された行のビューで古い動きを見分ける。
    private static let slideRowKey = "tsuzura.slide.row"

    private struct PendingSlide {
        /// 操作の完了時の一覧のパス。
        let paths: [Data]
        /// 見えていた行の姿。位置は表示範囲の原点からの相対。
        let snapshots: [(row: Int, image: NSImage, frame: NSRect)]
        let originY: CGFloat
        let generation: UInt64
    }
    /// 直前のキーがキーリピートか。不発の揺れは押し始めの1回だけ出す。
    var lastKeyWasRepeat = false
    /// 演出の時間の倍率。テストで演出を長くして途中の状態を確かめる。
    var feedbackTimeScale = 1.0
    /// ドラッグ中の修飾キー。ほかのアプリからのドラッグではキーのイベントが届かないため、今の状態を読む。テストで差し替える。
    var dropModifiers: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// 最後に重ねたときに示した内容。離したときの状態がこれと食い違えば、ドロップを取り消す。
    private struct DropPlan {
        /// 判定に使ったドラッグとペーストボードの内容。
        let files: PaneOperations.DraggedFiles.Key
        let operation: NSDragOperation
        let target: PaneOperations.DropTarget
    }
    private var dropPlan: DropPlan?
    /// ドラッグ中のマウスの位置と、そこへ来たときに指していた入れ先。
    private struct DropPoint {
        let session: Int
        let location: NSPoint
        let folder: FileEntry?
        let directory: URL
    }
    private var dropPoint: DropPoint?
    /// 最後の問い合わせで決めた操作。指す行も送り側の許可も替わらずに、修飾キーか参照の記録で変わることがある。
    private var askedOperation: NSDragOperation = []
    /// 止まったマウスの下で入れ先が替わったので断ったか。
    private var refusedStillMouse = false
    private static let shakeKey = "tsuzura.refused"

    init(state: PaneState, pasteboard: NSPasteboard = .general, operations: PaneOperations = .shared,
         home: URL = FileManager.default.homeDirectoryForCurrentUser, visitedFolders: VisitedFolderStore = VisitedFolderStore(),
         recentFileSearch: any RecentFileSearching = SpotlightRecentFiles(), descendantSearch: DescendantSearch = DescendantSearch(),
         iconLoader: FileIconLoader = .shared, gitStatusLoader: GitStatusLoader = .shared) {
        self.state = state
        self.operations = operations
        self.home = home
        self.visitedFolders = visitedFolders
        self.recentFileSearch = recentFileSearch
        self.descendantSearch = descendantSearch
        self.gitStatusLoader = gitStatusLoader
        fileIcons = FileIconCache(loader: iconLoader)
        actions = FileActions(fileSystem: state.fileSystem)
        clipboard = FilePasteboard(board: pasteboard)
        super.init(nibName: nil, bundle: nil)
        operations.register(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func splitCopy(gitReader: GitViewReader? = nil) -> PaneController {
        var initial: PaneState
        if let gitReader {
            initial = PaneState(directory: gitReader.root, fileSystem: state.fileSystem)
            initial.showsHiddenFiles = state.showsHiddenFiles
        } else if let file = openFile, gitView != nil || !isListing(folderOf: file) {
            // Gitビューのペインの一覧は作業ツリーのルートのまま。編集中のファイルのフォルダを開く。
            initial = state.copy(focusing: file)
        } else {
            initial = state.splitCopy()
        }
        let copy = copyPane(initial)
        if let gitReader { copy.gitView = GitView(reader: gitReader) }
        return copy
    }

    // タブの複製ではGitビューから開いたファイルの親へ移らず、裏の一覧を引き継ぐ。
    func duplicateListing() -> PaneController { copyPane(state.splitCopy()) }

    var closedPane: ClosedPane {
        if let pending = quittingEditor ?? reopening { return pending }
        return ClosedPane(listing: gitView == nil ? saved : state.saved, git: gitView?.reader,
                          editor: fileEditor.map { (openedFile(in: $0), $0.model.cursor) },
                          media: mediaView?.url, closesWithFile: closesWithFile)
    }

    func reopenPane(_ closed: ClosedPane) -> PaneController {
        let pane = copyPane(PaneState(restoring: closed.listing, home: home, fileSystem: state.fileSystem))
        if let reader = closed.git { pane.gitView = GitView(reader: reader) }
        if closed.editor != nil || closed.media != nil { pane.reopenFile(closed) }
        return pane
    }

    private func reopenFile(_ closed: ClosedPane) {
        reopening = closed
        fileRead = Task { [weak self, fs = state.fileSystem] in
            let (file, kind) = await FileIO.run {
                (closed.editor?.file.read(in: fs), closed.media.flatMap { MediaKind($0, in: fs) })
            }
            guard let self, !Task.isCancelled, !isClosed else { return }
            reopening = nil
            guard openFile == nil, inputMode == .navigation, !isChoosingLocation else { return }
            guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
            if let file, let source = closed.editor {
                let shared = workspace?.findOpenEditor?(file.url, file)?.fileEditor
                guard canShare(file, gitPath: source.file.gitPath, with: shared) else { return }
                closesWithFile = closed.closesWithFile
                let editor = showEditor(file, sharing: shared)
                if shared == nil { editor.document.gitPath = source.file.gitPath }
                editor.restoreCursor(source.cursor)
            } else if let url = closed.media, let kind {
                closesWithFile = closed.closesWithFile
                showMedia(url, kind, autoplay: false)
            } else {
                setStatus("ファイルを開き直せません")
            }
        }
    }

    private func copyPane(_ initial: PaneState) -> PaneController {
        let copy = PaneController(state: initial, pasteboard: clipboard.board, operations: operations,
                       home: home, visitedFolders: visitedFolders, recentFileSearch: recentFileSearch,
                       descendantSearch: descendantSearch, iconLoader: fileIcons.loader, gitStatusLoader: gitStatusLoader)
        copy.grepCommand = grepCommand
        copy.openExternally = openExternally
        copy.listApplications = listApplications
        return copy
    }

    /// 次の起動で戻す状態。ファイルを開いているペインは、そのファイルにカーソルを合わせた一覧として戻す。
    var saved: SavedTabs.Pane {
        guard let file = openFile else { return state.saved }
        var saved = state.copy(focusing: file).saved
        if isListing(folderOf: file) { saved.sortOrder = state.saved.sortOrder }
        return saved
    }

    private func isListing(folderOf file: URL) -> Bool {
        state.directory.path.utf8.elementsEqual(file.deletingLastPathComponent().path.utf8)
    }

    func cancelPendingKeys(cancelPaste: Bool = true) {
        if cancelPaste { operations.cancelPaste(in: self) }
        cancelRowClick()
        dismissDiscard()
        dismissSwitch()
        dismissReset()
        cancelFileJump()
        fileEditor?.dismissGitPreview()
        invalidateFeedback()
        cancelGitNavigation()
        workspace?.cancelJump()
        if fileEditor != nil, searchField != nil { finishSearch(committing: nil) }
        fileEditor?.model.cancelPending()
        mediaView?.pendingKeys = []
        quickSwitchPrefix = nil
        let wasEnteringCommand = prefixKeys.commandLine != nil || gitView?.keys.commandLine != nil
        gitView?.keys = GitViewKeys()
        prefixKeys = PanePrefixKeys()
        state.cancelPendingKeys()
        if wasEnteringCommand || fileEditor != nil { updateStatus() }
    }

    func cancelInput() {
        if pushPanel?.phase == .confirming { pushPanel?.dismiss() }
        if locationEntry != nil {
            // アプリを隠すときや外部からの移動を断ったときも、本文で挿入を再開できるようにする。
            closeLocationEntry(restoringFocus: isActivePane && fileEditor != nil)
            reload()
        }
        if searchField != nil { finishSearch(committing: nil) }
        // 絞り込みの語は残し、欄だけを閉じる。
        gitView?.discardPendingSearch()
        closeGitFilter(restoringFocus: false)
        if let gitView, gitView.refsField.currentEditor() != nil {
            gitRefsSubmit += 1
            gitView.refsField.abortEditing()
            gitView.refsField.stringValue = gitView.refsQuery
        }
        if edit != nil { closeEditor(); reload() }
        cancelPendingKeys()
    }

    func prepareForClose() {
        operations.cancelPaste(in: self)
        dismissDiscard()
        dismissSwitch()
        dismissReset()
        pushPanel?.dismiss()
        cancelFileRead()
        cancelFileJump()
        isClosed = true
        fileEditor?.detach()
        mediaView?.stop()
        gitView?.stop()
        invalidateFeedback()
        operations.unregister(self)
        cursorDidChange = nil
        titleDidChange = nil
        layoutCommand = nil
        togglePreview = nil
        readTask?.cancel()
        readTask = nil
        historyReadTask?.cancel()
        historyReadTask = nil
        cancelGitNavigation()
        invalidateGitStatusRead()
        for task in pathReadsInFlight.values { task.cancel() }
        pathReadsInFlight.removeAll()
        cancelLocationSubmit()
        cancelLocationSearch()
        cancelExternalOpen()
    }

    /// 外から渡されたパスへの移動と、そのあと編集画面を開く処理を取り消す。後から別の依頼が届いたときは、ほかのペインの分も取り消す。
    func cancelExternalOpen() {
        externalOpenTask?.cancel()
        externalOpenTask = nil
        externalEditTask?.cancel()
        externalEditTask = nil
    }

    private func canOpenExternalPath() -> Bool {
        // Gitビューからは別のタブでの操作中にも新しいタブを作らない。
        let busy = gitView == nil ? isOperating : operations.isOperating
        guard !busy, !operations.isReplayingHistory else {
            setStatus("ファイル操作中は移動できません")
            return false
        }
        return true
    }

    func openSettings() {
        let url = TsuzuraConfig.fileURL(in: home)
        cancelExternalOpen()
        externalOpenTask = Task { [weak self, fs = state.fileSystem] in
            let result = await FileIO.run {
                Result {
                    if !FileManager.default.fileExists(atPath: url.path) {
                        let directory = url.deletingLastPathComponent()
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        // 作成の競合やリンク切れでも、既存の設定ファイルを上書きしない。
                        _ = try fs.createItem(named: url.lastPathComponent, in: directory)
                    }
                    return try fs.readEditorFile(url)
                }
            }
            guard let self, !Task.isCancelled else { return }
            externalOpenTask = nil
            guard !isClosed, isActivePane, canOpenSettings else { return }
            do {
                let file = try result.get()
                let existing = workspace?.findOpenEditor?(url, file)?.fileEditor
                guard let pane = leavingInsertAsTyped({ workspace?.openListingTab?() }) else { return }
                pane.replaceEditor(with: file, sharing: existing)
                pane.closesWithFile = true
            } catch {
                setStatus("設定ファイルを開けません　\(error.localizedDescription)")
            }
        }
    }

    var canOpenSettings: Bool {
        !operations.isOperating && !operations.isReplayingHistory && operations.pulling == nil
            && operations.pasteDestination == nil && acceptsGitMenu && pushPanel == nil && !savingEditor
            && fileEditor?.textView.hasMarkedText() != true
            && !awaitingPrefixKey && !hasPendingMenuKeys && workspace?.isJumping != true && inputMode == .navigation
            && (view.window?.firstResponder as? NSTextView)?.isFieldEditor != true
            && !isChoosingLocation && (view.window as? BrowserWindow)?.keymap == nil && view.window?.attachedSheet == nil
    }

    /// 外のアプリから渡されたパスへ移る。ファイルなら親フォルダへ移り、そのファイルにカーソルを合わせる。
    /// 確かめている間に利用者がキー・行のクリック・パスの入力で操作したら、渡されたパスへは移らない。
    /// `edit` なら続けて、編集できるファイルを編集画面で開き、`line` があればその行へ移る。
    /// 編集できないファイルは既定のアプリで開かず、カーソルを合わせたままにする。
    /// `viewing` なら移らずに、メディアを右隣のタブで表示する。表示できないものは理由だけを出す。
    func open(path: String, edit: Bool = false, line: Int? = nil, viewing: Bool = false) {
        guard !isClosed else { return }
        cancelInput()
        cancelExternalOpen()
        if fileEditor == nil { cancelFileRead() }
        guard canOpenExternalPath() else { return }
        let input = PathInput(path, directory: state.directory, home: home)
        externalOpenTask = Task { [weak self, fileSystem = state.fileSystem] in
            defer { if !Task.isCancelled { self?.externalOpenTask = nil } }
            let destination = await input.destination(in: fileSystem)
            guard let self, !Task.isCancelled, !isClosed else { return }
            // 確かめている間に利用者が入力や操作を始めたら、そちらを優先する。
            guard state.inputMode == .navigation, canOpenExternalPath() else { return }
            guard let destination else {
                setStatus("パスが見つかりません")
                return
            }
            if viewing {
                var media: (url: URL, kind: MediaKind)?
                if case .file(let url) = destination {
                    media = await FileIO.run { MediaKind(url, in: fileSystem) }.map { (url, $0) }
                    guard !Task.isCancelled, !isClosed, canOpenExternalPath() else { return }
                }
                guard let (url, kind) = media else {
                    setStatus("画像・動画・音声・3Dモデルとして表示できません")
                    return
                }
                setStatus("")
                _ = leavingInsertAsTyped { workspace?.openMediaTab?(url, kind) }
                return
            }
            if gitView != nil {
                setStatus("")
                // 別名で開いている場合も、一覧のEnterと同じ照合をタブの作成前に行う。
                if edit, case .file(let url) = destination, operations.hasOpenEditor {
                    if moveToOpenEditor(url, nil, line: line) { return }
                    let file = await FileIO.run { try? fileSystem.readEditorFile(url) }
                    guard !Task.isCancelled, !isClosed, canOpenExternalPath() else { return }
                    if moveToOpenEditor(url, file, line: line) { return }
                }
                guard let pane = leavingInsertAsTyped({ workspace?.openListingTab?() }) else { return }
                pane.open(destination, edit: edit, line: line, closesWithFile: true)
            } else {
                open(destination, edit: edit, line: line)
            }
        }
    }

    /// すでに開いているエディターへ移る。`line` があれば、未保存の本文を変えずにカーソルをその行へ移す。
    private func moveToOpenEditor(_ url: URL, _ file: EditorFile?, line: Int?) -> Bool {
        guard let existing = leavingInsertAsTyped({ focusOpenEditor?(url, file) }) else { return false }
        if let line { existing.fileEditor?.go(toLine: line, recordingJump: true) }
        return true
    }

    /// 利用者の操作ではなく外からの依頼で離れるので、挿入の途中でも打った分より多く本文を変えない。
    private func leavingInsertAsTyped(_ leave: () -> PaneController?) -> PaneController? {
        guard let fileEditor else { return leave() }
        return fileEditor.keepingInsertAsTyped(leave)
    }

    private func open(_ destination: PathDestination, edit: Bool, line: Int? = nil, closesWithFile: Bool = false) {
        let editor = fileEditor
        let closesWithFile = closesWithFile || self.closesWithFile
        // 同じファイルをもう編集画面で開いていれば、未保存でも閉じずにそのまま使う。
        // 正規化の違う別名を同じとみなさないよう、分割ペインの照合と同じくUTF-8のバイトで比べる。
        if edit, case .file(let url) = destination, let editor,
           editor.displayURL.path.utf8.elementsEqual(url.path.utf8) {
            if let line { editor.go(toLine: line, recordingJump: true) }
            return
        }
        if let editor {
            guard !editorDirty, !savingEditor else {
                setStatus("編集中のファイルを先に保存してください")
                return
            }
            removeFileEditor(editor)
        }
        let media = mediaView
        removeMediaView()
        setStatus("")
        let request = state.navigate(to: destination)
        render()
        if editor != nil || media != nil, isActivePane { view.window?.makeFirstResponder(table) }
        load(request)
        guard edit, case .file(let url) = destination else { return }
        cancelFileRead()
        fileRead = Task { [weak self, readTask] in
            await readTask?.value
            guard let self, !Task.isCancelled, isActivePane, !isClosed, state.inputMode == .navigation else { return }
            guard state.cursorPath == url.path else {
                setStatus("ファイルが見つかりません")
                return
            }
            openEditor(url, line: line, openingExternally: false, closesWithFile: closesWithFile)
            // ファイルの読み込みも、利用者の操作で取り消せるようにする。
            externalEditTask = fileRead
        }
        externalEditTask = fileRead
    }

    func completionHit(at windowPoint: NSPoint) -> NSView? {
        guard locationEntry != nil, !pathCompletionList.isHidden else { return nil }
        return pathCompletionList.hitTest(view.convert(windowPoint, from: nil))
    }

    func chooseOverlappingCandidate(at windowPoint: NSPoint) -> Bool {
        guard !view.bounds.contains(view.convert(windowPoint, from: nil)), let hit = completionHit(at: windowPoint) else { return false }
        return pathCompletionList.chooseRow(at: windowPoint, hit: hit)
    }

    override func loadView() {
        // 分割直後は既に行があり、テーブルの初期化でも選択変更の通知が届く。
        isRendering = true
        view = PaneBackground()
        view.clipsToBounds = false
        pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathField.setAccessibilityLabel("現在のフォルダ")
        pathField.delegate = self
        pathField.beginEditing = { [weak self] in self?.beginLocationEntry(.path) }
        for (index, button) in [backButton, forwardButton, parentButton].enumerated() {
            button.target = self
            button.action = #selector(navigateFolder(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            let size = FolderNavigationButton.size
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12 + CGFloat(index) * size),
                button.topAnchor.constraint(equalTo: view.topAnchor, constant: (40 - size) / 2),
                button.widthAnchor.constraint(equalToConstant: size),
                button.heightAnchor.constraint(equalToConstant: size),
            ])
        }
        pathCompletionList.chooseRow = { [weak self] row in
            guard let self, let editor = pathField.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
            selectLocationCandidate(row, in: editor)
        }
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setAccessibilityLabel("操作結果")
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.configureBranchIcon()
        positionLabel.font = PaneFont.position
        positionLabel.textColor = .secondaryLabelColor
        positionLabel.alignment = .right
        positionLabel.setContentHuggingPriority(.required, for: .horizontal)
        positionLabel.setAccessibilityLabel("カーソル位置")
        let separator = NSBox()
        separator.boxType = .separator
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 2
        footer.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        footer.addArrangedSubview(statusLabel)
        for subview in [scroll, errorLabel, footer, positionLabel, separator, pathField.ring, pathField, pathCompletionList] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            pathField.ring.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            pathField.ring.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            pathField.ring.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            pathField.ring.heightAnchor.constraint(equalToConstant: 28),
            pathField.leadingInset,
            pathField.centerYAnchor.constraint(equalTo: pathField.ring.centerYAnchor),
            pathCompletionList.leadingAnchor.constraint(equalTo: pathField.ring.leadingAnchor),
            pathCompletionList.trailingAnchor.constraint(equalTo: pathField.ring.trailingAnchor),
            pathCompletionList.topAnchor.constraint(equalTo: pathField.ring.bottomAnchor, constant: 2),
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 40),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: positionLabel.leadingAnchor, constant: -8),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusLabel.widthAnchor.constraint(equalTo: footer.widthAnchor),
            statusLabel.heightAnchor.constraint(equalToConstant: 14),
            positionLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            positionLabel.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.topAnchor.constraint(equalTo: footer.topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),
            errorLabel.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            errorLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            errorLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8),
        ])
        pathField.setEditing(false)

        updateNavigationButtons()
        table.configureList()
        NotificationCenter.default.addObserver(self, selector: #selector(jumpViewportChanged),
                                               name: PaneFont.didChange(.list), object: nil)
        table.addColumn(GitStatusField.columnID, title: "")
        table.addColumn("icon", title: "")
        table.addColumn("name", title: "名前")
        table.addColumn("modified", title: "更新日時")
        table.addColumn("size", title: "サイズ")
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(chooseClickedRow)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        // アプリの中では移動を .generic で示す。外のアプリへはコピーだけを許す。
        table.setDraggingSourceOperationMask([.copy, .generic], forLocal: true)
        table.registerForDraggedTypes(FileDrop.types)
        scroll.configureList(table: table)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(jumpViewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        isRendering = false
        if let gitView {
            for item in [pathField, pathField.ring, scroll, errorLabel] as [NSView] { item.isHidden = true }
            gitView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(gitView, positioned: .below, relativeTo: scroll)
            let top = gitView.topAnchor.constraint(equalTo: view.topAnchor)
            gitViewTop = top
            NSLayoutConstraint.activate([
                gitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                gitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                top,
                gitView.bottomAnchor.constraint(equalTo: footer.topAnchor),
            ])
            gitView.refsField.delegate = self
            gitView.pane = self
            gitView.statusChanged = { [weak self] in self?.updateStatus() }
            gitView.syncRequested = { [weak self] action, graph, activation in
                self?.startSync(action, graph: graph, activation: activation)
            }
            gitView.switchRequested = { [weak self] ref, graph, activation in
                self?.startSwitch(to: ref, graph: graph, activation: activation)
            }
            gitView.graphDisplayed = { [weak gitView, weak operations] in
                if let gitView { operations?.autoFetchIfNeeded(in: gitView) }
            }
            gitView.graphReloaded = { [weak self] in
                self?.clearGitFilterMessage()
                self?.updateStatus()
                self?.titleDidChange?()
            }
            gitView.treeSearchResumed = { [weak self] matched in
                guard let self else { return }
                clearGitFilterMessage()
                if !matched { setGitFilterMessage("一致するファイルがありません") }
                updateStatus()
            }
            gitView.headingSearchInvalidated = { [weak self] in
                self?.clearGitFilterMessage()
                self?.closeGitFilter()
            }
            gitView.rowClicked = { [weak self] in
                // WebKitの行はフォーカスを受け取らないため、候補の入力を明示的に閉じる。
                if self?.isChoosingLocation == true { self?.closeLocationEntry() }
                // 検索前の位置への復元が保留されても、クリックした行の選択を上書きしない。
                if self?.treeSearchDirection != nil { self?.closeGitFilter() }
                self?.gitView?.discardPendingSearch()
                // クリックで選んだら、待っている絞り込み欄のEnterの答えでは選び直さない。
                self?.gitRefsSubmit += 1
                self?.cancelExternalOpen()
                self?.cancelGitNavigation()
                self?.cancelFileRead()
                self?.statusMessage = ""
            }
            gitView.refsTabChanged = { [weak self] in
                // 待っている絞り込み欄のEnterの答えは前のタブの先頭の行なので、選ばない。
                self?.gitRefsSubmit += 1
            }
            gitView.reload()
        } else {
            reload()
        }
    }

    func leaveGitView() {
        guard !isOperating else { setStatus("Gitの操作中は閉じられません"); return }
        guard let gitView else { return }
        cancelFileRead()
        gitView.stop()
        gitView.statusChanged = nil
        gitView.graphReloaded = nil
        gitView.graphDisplayed = nil
        gitView.rowClicked = nil
        gitView.treeSearchResumed = nil
        gitView.headingSearchInvalidated = nil
        gitView.refsTabChanged = nil
        gitView.removeFromSuperview()
        gitViewTop = nil
        self.gitView = nil
        pathField.isHidden = false
        pathField.setEditing(false)
        updateNavigationButtons()
        setStatus("")
        titleDidChange?()
        reload()
    }

    func applicationDidBecomeActive() {
        gitStatusLoader.invalidatePreviewCache()
        mediaView?.reloadIfChanged()
        if isActivePane, fileEditor == nil, pushPanel?.phase != .confirming, let gitView, gitView.fetchTrigger == nil {
            gitView.fetchTrigger = .activation
        }
        if let editor = fileEditor, !editorDirty, !savingEditor {
            cancelFileRead()
            let previous = editor.file
            fileRead = Task { [weak self, fs = state.fileSystem, gitEditorPath = editor.document.gitPath] in
                let result = await FileIO.run {
                    Result {
                        if let reader = previous.gitReader, let gitEditorPath { return try reader.readEditorFile(path: gitEditorPath) }
                        return try fs.readEditorFile(previous.url)
                    }
                }
                guard let self, !Task.isCancelled, fileEditor === editor, !editorDirty, !savingEditor,
                      previous.sameVersion(editor.file) else { return }
                guard case .success(let file) = result else {
                    if case .failure(GitViewError.noWorktree) = result, let ref = previous.gitReader?.expectedBranch {
                        setStatus("\(ref.dropFirst("refs/heads/".count)) のworktreeを確認できません。ブランチを戻すか :q で閉じて開き直してください")
                    } else {
                        setStatus("ファイルを読み直せません")
                    }
                    return
                }
                if !file.sameVersion(previous) { editor.reload(file) }
            }
        }
        if let locationEntry, locationEntry.kind == .path {
            fileIcons.invalidate()
            self.locationEntry?.listings = locationEntry.listings.filter { _, listing in
                if case .loading = listing { return true }
                return false
            }
            if let editor = pathField.currentEditor() { loadPathCompletions(for: editor.string) }
        }
        reload()
    }

    func reload() {
        // 起動してから一度も表示していない裏のタブの一覧は、表示するときに読む。
        guard !isClosed, isViewLoaded else { return }
        if let gitView { gitView.reload(automatically: true); return }
        refreshCutRows()
        guard !isOperating, !state.isLoading, state.inputMode == .navigation else { return }
        gitStatusLoader.invalidatePreviewCache()
        if let pending = pendingOperationReload {
            pendingOperationReload = nil
            if let request = state.beginReload(preferredPath: pending.focus?.path, afterRemoving: pending.removed) {
                feedbackAwaitsListing = pendingReveal != nil || pendingSlide != nil
                load(request)
            }
        } else if let request = state.beginReload() { load(request) }
    }

    func reloadAfterOperation(focus: URL?, removed: [FileReference]) {
        gitStatusLoader.invalidatePreviewCache()
        pendingOperationReload = (focus, (pendingOperationReload?.removed ?? []) + removed)
        reload()
    }

    func refreshFolderPreview() {
        previewRevision &+= 1
        cursorDidChange?()
    }

    private func load(_ request: DirectoryRead) {
        historyReadTask?.cancel()
        historyReadTask = nil
        readTask?.cancel()
        invalidateGitStatusRead()
        let started = ContinuousClock.now
        // 再読込では表示中の行を保ち、フォルダ移動では直前の行をすぐに消す。
        if locationEntry == nil, displayedDirectory?.utf8.elementsEqual(directoryPath.utf8) != true { render() }
        readTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let snapshot = await request.loadInBackground()
            guard let self, !Task.isCancelled else { return }
            let keepJump = workspace?.isJumping == true && state.hasSameListing(as: snapshot)
            guard state.apply(snapshot) else { return }
            recordVisit()
            previewRevision &+= 1
            fileIcons.invalidate()
            render(keepingJump: keepJump)
            startPendingFeedback()
            refreshGitStatus(after: started)
            readTask = nil
            if pendingOperationReload != nil { reload() }
        }
    }

    private func loadHistory(_ request: DirectoryHistoryRead) {
        updateNavigationButtons()
        let started = ContinuousClock.now
        historyReadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let snapshot = await request.loadInBackground()
            guard let self, !Task.isCancelled, let effect = state.apply(snapshot) else { return }
            recordVisit()
            previewRevision &+= 1
            historyReadTask = nil
            fileIcons.invalidate()
            // 表示から進む先を読む間は、表示を残している。進めなければそのままにする。
            if mediaView != nil, snapshot.hasDestination || !state.showsFile { endMediaView() } else { render() }
            if snapshot.hasDestination { refreshGitStatus(after: started) }
            switch effect {
            case .readHistory(let next): loadHistory(next)
            case .showFile(let url) where mediaView == nil: showMediaAgain(url)
            case .noPreviousDirectory, .noNextDirectory, .showFile:
                showHistoryBoundary(effect)
                // 消えたフォルダを飛ばした末に端へ着いた場合も、最後の履歴移動のあとに入力がなければ断ったキーとして示す。
                if historyGeneration == feedbackGeneration { refuse() }
            default: showHistoryBoundary(effect)
            }
            if pendingOperationReload != nil { reload() }
        }
    }

    private func writePaths(_ text: String, count: Int) -> (message: String, success: Bool) {
        let success = clipboard.writeText(text)
        operations.refreshCutRows()
        return (success ? "\(count)件をコピーしました" : "クリップボードに書き込めませんでした", success)
    }

    func canPerformListEdit(_ command: PaneCommand) -> Bool {
        guard state.inputMode == .navigation, !operations.isReplayingHistory,
              !awaitingPrefixKey, workspace?.isJumping != true else { return false }
        if command == .paste, operations.waitsForCopy(in: self) { return true }
        if command == .undo, operations.pasteDestination === self { return true }
        guard !isOperating else { return false }
        if command == .undo { return !operations.blocksHistory && operations.history.canUndo }
        if command == .redo { return !operations.blocksHistory && operations.history.canRedo }
        guard !state.isLoading else { return false }
        if command == .selectAll { return !state.entries.isEmpty }
        guard operations.pulling == nil else { return false }
        switch command {
        case .copy, .cut: return state.hasFileTargets
        case .paste: return clipboard.board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        default: return false
        }
    }

    // 予約の表示を、先に始めたコピーの進捗や完了メッセージで上書きしない。
    private var pasteNoticeGeneration: UInt64?

    func showPasteNotice(_ message: String) {
        pasteNoticeGeneration = operations.copyGeneration
        setStatus(message)
    }

    func canPasteAfterCopy(in directory: String) -> Bool {
        !isClosed && isActivePane && directoryPath.utf8.elementsEqual(directory.utf8)
            && !awaitingPrefixKey && workspace?.isJumping != true && fileEditor == nil && gitView == nil && mediaView == nil
            && state.inputMode == .navigation && !state.isLoading && !isOperating
            && !operations.isReplayingHistory && operations.pulling == nil
    }

    func copySelection(from preview: PreviewController, filesIfEmpty: Bool = true) -> Bool {
        if operations.isCopyPending && (isOperating || state.isLoading) { return false }
        operations.cancelPathCopy()
        let generation = operations.copyGeneration
        let count = clipboard.board.changeCount
        // 応答の前にカーソルや選択が変わっても、⌘C の時点のファイルIDを照合する。
        let original = state
        let canCopyFiles = canPerformListEdit(.copy)
        operations.beginCopy()
        let reading = preview.readSelection(assumingSelection: !filesIfEmpty) { [weak self, operations] text in
            // WebKitの応答を待つ間に行った別のコピーを上書きしない。
            guard let self, !isClosed, generation == operations.copyGeneration, clipboard.board.changeCount == count else {
                operations.finishCopy(generation, written: false)
                return
            }
            if text.isEmpty {
                guard filesIfEmpty else {
                    operations.finishCopy(generation, written: false)
                    return
                }
                guard canCopyFiles else {
                    setStatus("ファイルをコピーできませんでした")
                    operations.finishCopy(generation, written: false)
                    return
                }
                if original.isSelecting, original.selectedPaths == state.selectedPaths, !state.isLoading {
                    _ = state.handle(.cancelSelection)
                }
                transferFiles(original.targets(), cut: false, copyGeneration: generation)
                return
            }
            let written = clipboard.writeText(text)
            if !written { setStatus("クリップボードに書き込めませんでした") }
            operations.refreshCutRows()
            operations.finishCopy(generation, written: written)
        }
        if !reading { operations.finishCopy(generation, written: false) }
        return reading
    }

    private func transferFiles(_ targets: [FileReference], cut: Bool, copyGeneration: UInt64? = nil) {
        clipboard.clearOwnedCut()
        operations.refreshCutRows()
        updateRowColors()
        let count = clipboard.board.changeCount
        if copyGeneration != nil { operations.beginCopy() }
        func transfer() async -> OperationResult {
            let transfer = await FileIO.run { [actions = self.actions] in actions.transferable(targets) }
            if let copyGeneration, operations.copyGeneration != copyGeneration || clipboard.board.changeCount != count {
                return OperationResult(message: "クリップボードが変更されました")
            }
            let report = clipboard.write(transfer, cut: cut)
            operations.refreshCutRows()
            // 切り取りは薄くする表示が語るので光らせない。
            let written = Set(report.destinations.map { Data($0.path.utf8) })
            let flashed = cut ? [] : transfer.files.filter { written.contains(Data($0.url.path.utf8)) }
            return OperationResult(message: report.message(verb: cut ? "切り取りました" : "コピーしました"),
                                   flashed: flashed, wroteFiles: !written.isEmpty)
        }
        if let copyGeneration, isOperating || operations.isReplayingHistory || operations.pulling != nil {
            // WebKitの応答待ちに始まった操作の進捗・再読込を上書きせず、控えたファイルを照合する。
            Task {
                let result = await transfer()
                operations.finishCopy(copyGeneration, written: result.wroteFiles)
            }
        } else {
            operate(cut ? "切り取り中…" : "コピー中…", copyGeneration: copyGeneration, transfer)
        }
    }

    private func copyPath(_ format: PathCopyFormat, files: [FileReference]) {
        guard !files.isEmpty else { setStatus("コピーする項目がありません"); return }
        switch format {
        case .name, .absolute:
            let paths = files.map { format == .name ? $0.url.lastPathComponent : $0.url.path }
            let written = writePaths(paths.joined(separator: "\n"), count: files.count)
            setStatus(written.message)
            guard written.success else { return }
            let path = format == .absolute ? NSRange(location: 0, length: (pathField.stringValue as NSString).length) : nil
            showCopiedText(CopiedTextHighlight(items: files, pathRange: path, scale: feedbackTimeScale))
        case .gitRelative:
            let count = clipboard.board.changeCount
            let generation = feedbackGeneration
            operations.pathCopyTask = Task { [weak self, weak operations, directory = state.directory] in
                let text = await GitWorktree.relativePaths(in: directory, for: files)
                guard !Task.isCancelled else { return }
                operations?.pathCopyTask = nil
                guard let self, !isClosed, clipboard.board.changeCount == count else { return }
                let written = text.map { writePaths($0, count: files.count) }
                guard fileEditor == nil, state.inputMode == .navigation, !isOperating,
                      state.directory.path.utf8.elementsEqual(directory.path.utf8) else { return }
                // コピーが終わるまでに次のキーを打っていたら、移動先で古い行を光らせない。
                if let text, written?.success == true, generation == feedbackGeneration {
                    showCopiedText(CopiedTextHighlight(items: files, pathRange: copiedFolderRange(in: text),
                                                       scale: feedbackTimeScale))
                }
                guard statusMessage.isEmpty else { return }
                setStatus(written?.message ?? "Gitの作業ツリーが見つかりません")
            }
        }
    }

    /// `yr` でコピーした文字のうち、今のフォルダに当たる部分を表示中のパスから探す。
    /// シンボリックリンクを解決した文字は表示と対応しないので、名前だけを光らせる。
    private func copiedFolderRange(in text: String) -> NSRange? {
        guard let first = text.split(separator: "\n", omittingEmptySubsequences: false).first,
              let slash = first.lastIndex(of: "/") else { return nil }
        return pathField.displayedRange(ofSuffix: String(first[..<slash]))
    }

    private func findGitRoot() {
        gitRootTask = Task { [weak self, directory = state.directory] in
            let destination = await GitRootDestination.find(from: directory)
            guard let self, !Task.isCancelled else { return }
            gitRootTask = nil
            guard state.directory.path.utf8.elementsEqual(directory.path.utf8) else { return }
            guard state.inputMode == .navigation, fileEditor == nil, !isOperating, !operations.isReplayingHistory else {
                return
            }
            switch destination {
            case .directory(let root, let child):
                let request = state.navigate(to: root, focusing: child)
                if mediaView != nil { endMediaView() }
                load(request)
            case .noWorktree: setStatus("Gitの作業ツリーが見つかりません")
            case .noOuterWorktree: setStatus("外側にGitの作業ツリーがありません")
            }
        }
    }

    func recordGitView() {
        if fileEditor == nil, let gitView { operations.gitViewHistory.record(gitView.reader.root.path) }
    }

    private func findGitView() {
        gitRootTask = Task { [weak self, directory = state.directory] in
            do {
                defer { if !Task.isCancelled { self?.gitRootTask = nil } }
                let reader = try await GitViewReader.open(in: directory)
                guard let self, !Task.isCancelled, isActivePane, !isClosed,
                      state.directory.path.utf8.elementsEqual(directory.path.utf8),
                      state.inputMode == .navigation, !state.isSelecting, fileEditor == nil else { return }
                workspace?.openGitView?(reader, false)
            } catch let error as GitViewError {
                if !Task.isCancelled { self?.setStatus(error.status) }
            } catch { /* 別の操作で探索を取り消した */ }
        }
    }

    private func findGitChanges() {
        gitChangesTask = Task { [weak self, directory = state.directory, gitStatusLoader] in
            let result = await gitStatusLoader.readChanges(directory)
            guard let self, !Task.isCancelled else { return }
            gitChangesTask = nil
            guard state.directory.path.utf8.elementsEqual(directory.path.utf8), isActivePane,
                  state.inputMode == .navigation, !state.isSelecting, fileEditor == nil else { return }
            switch result {
            case .success(let snapshot) where snapshot.count == 0: setStatus("変更なし")
            case .success(let snapshot): beginLocationEntry(.gitChanges, changes: snapshot)
            case .failure(.noWorktree): setStatus("Gitの作業ツリーが見つかりません")
            case .failure(.timedOut): setStatus("Gitの変更の取得を時間上限で打ち切りました")
            case .failure(.outputLimit): setStatus("Gitの変更の取得を出力上限で打ち切りました")
            case .failure(.unavailable): setStatus("Gitの変更を取得できません")
            }
        }
    }

    private func cancelGitNavigation() {
        gitRootTask?.cancel()
        gitRootTask = nil
        if let gitChangesTask {
            gitChangesTask.cancel()
            self.gitChangesTask = nil
        }
    }

    private func invalidateGitStatusRead() {
        gitStatusGeneration &+= 1
        gitStatusTask?.cancel()
        gitStatusTask = nil
        resumeGitStatusWaiters()
    }

    private func resumeGitStatusWaiters() {
        let waiters = gitStatusWaiters.values
        gitStatusWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForGitStatus() async {
        guard gitStatusTask != nil else { return }
        let listener = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || gitStatusTask == nil { continuation.resume() }
                else { gitStatusWaiters[listener] = continuation }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.gitStatusWaiters.removeValue(forKey: listener)?.resume() }
        }
    }

    func refreshGitMarks() {
        guard isViewLoaded else { return }
        gitStatusLoader.invalidatePreviewCache()
        refreshGitStatus(after: .now)
    }

    private func refreshGitStatus(after listingStarted: ContinuousClock.Instant) {
        invalidateGitStatusRead()
        guard state.readError == nil else {
            gitStatus = nil
            supportsRelativePaths = false
            updateStatus()
            return
        }
        let directory = state.directory
        let generation = gitStatusGeneration
        gitStatusTask = Task { [weak self, gitStatusLoader] in
            guard !Task.isCancelled else { return }
            // yr は Git の実行や状態の取得に失敗しても使える。印を待たずに作業ツリーだけを確かめる。
            async let marks = gitStatusLoader.load(in: directory, after: listingStarted)
            let relative = await GitWorktree.supportsRelativePaths(in: directory)
            guard self?.gitStatusGeneration == generation else { return }
            self?.supportsRelativePaths = relative
            let result = await marks
            guard let self, gitStatusGeneration == generation else { return }
            gitStatusTask = nil
            defer { resumeGitStatusWaiters() }
            if gitStatus == nil && result == nil { return }
            gitStatus = result
            updateRowColors()
            updateStatus()
        }
    }

    private func previewGitMarks(for entry: FileEntry, in directory: URL) async -> GitDirectoryMarks? {
        guard !Task.isCancelled, state.directory.path.utf8.elementsEqual(directory.path.utf8) else { return nil }
        if gitStatus != nil || gitStatusTask != nil, let child = await GitStatusReader.previewChild(entry, of: directory) {
            // ペインの結果が使える場合に限り、プレビューからの取り消しが利く形で待つ。
            await waitForGitStatus()
            guard !Task.isCancelled else { return nil }
            let path = directory.appending(component: child).path
            if let marks = await gitStatus?.previewMarks(in: child, allowsPrecomposedName: !state.hasAmbiguousPath(path)) {
                return marks
            }
        }
        return await gitStatusLoader.loadPreview(in: entry.url)
    }

    func cancelEditorMenuPrefixes() {
        cancelFileJump()
        workspace?.cancelJump()
        prefixKeys = PanePrefixKeys()
        quickSwitchPrefix = nil
        updateStatus()
    }

    private func handle(_ key: KeyStroke?, in editor: FileEditorView) -> Bool {
        if fileJumpTask != nil {
            // 続けて入力した Ctrl+O・Ctrl+I は、ファイルを開いてから1回ずつ移る。別の操作は読み込みより優先する。
            if let character = key?.editorJumpCharacter ?? key?.editorCharacter, "\u{0f}\t".contains(character) {
                queuedFileJumps.append(character == "\t")
                return true
            }
            cancelFileJump()
        }
        if editor.dismissGitPreview(), key?.editorCharacter == "\u{1b}" { return true }
        editor.clearYankHighlight()
        if awaitingQuickSwitch {
            guard !lastKeyWasRepeat else { return true }
            quickSwitchPrefix = nil
            updateStatus()
            if key == KeyStroke("g") { beginQuickSwitch(.gitRepositories) }
            else if let picker = QuickSwitch(key) { beginQuickSwitch(picker) }
            return true
        }
        if awaitingPrefixKey || key == KeyStroke("w", modifiers: .control) {
            if searchField != nil { finishSearch(committing: nil) }
            if case .command(let command) = prefixKeys.interpret(key, mode: .navigation) {
                if case .split = command { holdsLastKey = true }
                layoutCommand?(command)
            }
            editor.model.cancelPending()
            updateStatus()
            return true
        }
        if key == KeyStroke("w", modifiers: .command), editor.model.enteringCommand {
            editor.model.cancelPending()
            updateStatus()
            return true
        }
        let model = editor.model
        var shortcut: Character?
        if !model.isEnteringText {
            shortcut = key?.editorHalfPageCharacter ?? key?.editorNumberCharacter
            if model.mode == .normal { shortcut = shortcut ?? key?.editorJumpCharacter }
            // 入力途中の d や r に 0・$ を渡すと、移動のつもりで本文を編集してしまう。
            if model.mode == .normal, model.pending.isEmpty, let key, key.modifiers == .control {
                switch key.key {
                case "a": shortcut = "0"
                case "e": shortcut = "$"
                default: break
                }
            }
        }
        if model.mode == .normal, !model.isEnteringText, let key, key.key == "j",
           key.modifiers == .command || key.modifiers == .control {
            guard !savingEditor, !lastKeyWasRepeat else { return true }
            model.cancelPending()
            quickSwitchPrefix = key.modifiers == .command ? "⌘J" : "Ctrl+J"
            setStatus("")
            return true
        }
        if key?.modifiers.contains(.command) == true && shortcut == nil { return false }
        if savingEditor { return true }
        guard let key else { return editor.model.mode != .insert }
        if editor.model.mode == .insert && (key.editorCharacter != "\u{1b}" || editor.textView.hasMarkedText()) { return false }
        guard let character = shortcut ?? key.editorCharacter else { return true }
        setStatus("")
        switch editor.key(character) {
        case .jump(let op, let count):
            if !lastKeyWasRepeat { workspace?.beginEditorJump(op: op, count: count) }
        case .save(let force, let close):
            // 閉じたあとに操作するペインへ、Enterや Z の繰り返しを渡さない。
            if close { holdsLastKey = true }
            editor.document.saving = true
            Task {
                let success = await writeEditor(editor, force: force)
                editor.document.saving = false
                if success && close { quitEditor(force: false) }
            }
        case .close(let force):
            holdsLastKey = true
            quitEditor(force: force)
        case .tab(let command): workspace?.tabCommand?(command)
        case .keymap: (view.window as? BrowserWindow)?.showKeymap(.editor)
        case .showGitDiff:
            // Space d の長押しを、新たな dd による行削除として解釈しない。
            holdsLastKey = true
            editor.showGitPreview(row: model.row)
        case .revertGitHunk:
            // 2打目のリピートで直前の編集まで取り消さない。
            holdsLastKey = true
            editor.revertGitHunk()
        case .moveGitDiff(let forward): editor.moveGitDiff(forward: forward)
        case .openFolder: openEditorFolder(of: editor)
        case .openLink(let link, let externally):
            // 開いた先の本文で f を、元の本文で x の文字削除を、長押しの続きで実行しない。
            holdsLastKey = true
            openLink(link, externally: externally, from: editor)
        case .travelFile(let count, let forward): travelFile(count: count, forward: forward, from: editor)
        case nil:
            // Z を長押ししただけで保存して閉じない。回数付きの 2Z も含める。
            if editor.model.pending.drop(while: \.isNumber) == "Z" { holdsLastKey = true }
            if let direction = editor.model.searchInput, searchField == nil { beginSearch(direction: direction) }
        }
        return true
    }

    private enum MediaKeyResult { case handled(Bool), list(PaneCommand) }

    /// メディアの表示中のキー。一覧のコマンドは、表示中のファイルを対象にして一覧と同じ処理へ渡す。
    /// 行の見えないまま一覧を動かさないよう、カーソルの移動は受けない。
    private func handle(_ key: KeyStroke?, in media: MediaView, listCommand: PaneCommand?) -> MediaKeyResult {
        if !awaitingPrefixKey, key == KeyStroke("w", modifiers: .command) || key == KeyStroke("q", modifiers: .command) {
            return .handled(false)
        }
        // 進む先を読む間に別のキーを打ったら、表示に留まる。yp などの途中で一覧へ替わると、残りのキーが別の操作になる。
        if state.isReadingHistory {
            switch listCommand.map(KeyResult.command) ?? PaneKeys.interpret(key, after: media.pendingKeys, mode: .navigation) {
            case .command(.back), .command(.forward): break
            default: cancelHistoryRead()
            }
        }
        let previousCommandLine = prefixKeys.commandLine
        let command: PaneCommand
        switch listCommand.map(PanePrefixKeys.Result.paneCommand) ?? prefixKeys.interpret(key, mode: .navigation) {
        case .consumed:
            media.pendingKeys = []
            updateStatus()
            return .handled(true)
        case .command(let layout):
            media.pendingKeys = []
            layoutCommand?(layout)
            return .handled(true)
        case .paneCommand(let paneCommand):
            command = paneCommand
        case .pass:
            let pending = media.pendingKeys
            media.pendingKeys = []
            if key == KeyStroke(" ") {
                if !lastKeyWasRepeat { media.togglePlayback() }
                return .handled(true)
            }
            switch PaneKeys.interpret(key, after: pending, mode: .navigation) {
            case .command(let paneCommand): command = paneCommand
            case .pending(let keys):
                media.pendingKeys = keys
                // Z や d を長押ししただけで、ZZ や dd にしない。
                holdsLastKey = true
                return .handled(true)
            case .unhandled, .consumeUntilKeyUp: return .handled(true)
            }
        }
        if previousCommandLine != nil { updateStatus() }
        switch command {
        // 進む先を読む間の戻る操作は、着いた先から戻る操作として続ける。
        case .back where state.isReadingHistory: return passToList(command)
        case .closeOrHide, .cancelSelection, .parent, .back:
            // 表示を終えたあとの一覧やタブを、長押しの続きで閉じたり、親フォルダへ移したりしない。
            holdsLastKey = true
            // q は一覧やGitビューと同じく閉じる。Escは開く前へ戻るので、一覧を経ずに開いたペインだけを閉じる。
            leaveMediaView(closingPane: command == .closeOrHide || command == .cancelSelection && closesWithFile)
        case .openExternally:
            holdsLastKey = true
            openExternally(media.url)
        case .tab(let action): workspace?.tabCommand?(action)
        case .down, .up, .first, .last, .pageUp, .pageDown, .extendUp, .extendDown, .moveToGitChange,
             .open, .enterFolder, .togglePreview: break
        case .copy, .cut, .copyPath, .openInSplit, .trash, .rename:
            // 断ったときも、yp などの長押しの続きを p だけの打鍵にしない。
            holdsLastKey = true
            // 一覧と同じく、読み込み中は受けない。
            guard !state.isLoading else { break }
            // 外で消えたり別のファイルに置き換わったりしたら、一覧の行を代わりの対象にしない。
            guard matchesMedia(media) else {
                setStatus("表示中のファイルが一覧と一致しません。一覧で選び直してください")
                break
            }
            return passToList(command)
        default: return passToList(command)
        }
        return .handled(true)
    }

    /// 行を見て使うコマンドと、項目を増減させるコマンドは、一覧へ戻ってから実行する。
    private func passToList(_ command: PaneCommand) -> MediaKeyResult {
        // 開いた入力欄や戻った一覧に、長押しの続きを渡さない。
        holdsLastKey = true
        let showsList = switch command {
        case .trash, .rename, .create, .createFolder, .paste, .toggleSelection, .selectAll, .search, .reverseSearch, .nextMatch,
             .previousMatch, .jump, .toggleHidden, .sort: true
        case .undo: operations.history.canUndo
        case .redo: operations.history.canRedo
        default: false
        }
        if showsList { leaveMediaView(closingPane: false) }
        return .list(command)
    }

    func handle(key: KeyStroke?, gitCommand: GitViewKeys.Command? = nil, listCommand: PaneCommand? = nil) -> Bool {
        invalidateFeedback()
        // 渡されたパスを確かめている間にキーを打ったら、利用者の操作を優先して渡されたパスへは移らない。
        cancelExternalOpen()
        cancelGitNavigation()
        if fileEditor != nil, key == KeyStroke("w", modifiers: .control) { workspace?.cancelJump() }
        if workspace?.isJumping == true {
            workspace?.handleJump(key)
            return true
        }
        if let editor = fileEditor {
            guard locationEntry == nil else { return false }
            return handle(key, in: editor)
        }
        var mediaCommand: PaneCommand?
        if let mediaView, state.inputMode == .navigation {
            // 分割して開くファイルを読む間に次のキーを打ったら、あとから分割しない。
            cancelFileRead()
            switch handle(key, in: mediaView, listCommand: listCommand) {
            case .handled(let handled): return handled
            case .list(let command): mediaCommand = command
            }
        }
        // 未割り当てのキーも一覧には渡さない。メニューの操作は一覧と同じ条件で通す。
        if let gitView {
            guard locationEntry == nil else { return false }
            if !awaitingPrefixKey, key == KeyStroke("w", modifiers: .command) || key == KeyStroke("q", modifiers: .command) {
                return false
            }
            if preparingPanel { return true }
            let command = gitCommand ?? gitView.keys.interpret(key, isRepeat: lastKeyWasRepeat)
            if let pushPanel {
                let allowed = allowsGitCommand(command)
                gitView.keys.keepLeavingPrefix()
                // gz の g など、入力の途中では成功の表示を閉じない。
                if pushPanel.phase == .success, !lastKeyWasRepeat, !gitView.keys.isPending { pushPanel.dismiss() }
                guard allowed else { updateStatus(); return true }
            }
            if let rejected = gitView.keys.rejectedConfirmation, !lastKeyWasRepeat {
                if rejected == .tabThenEnter && command == .toggleSidebar {
                    gitView.keys.rejectedConfirmation = .enter
                    // 「見出し」では Shift+D 自体が対象外。「ファイル」へ戻る Tab は通す。
                    if gitView.state.outline != .shown { return true }
                } else {
                    gitView.keys.rejectedConfirmation = nil
                    if command == .open { return true }
                }
            }
            // Enterの長押しは新しい操作ではない。取得中のツリーに対する検索を残す。
            if !lastKeyWasRepeat || command != .consumed { gitView.discardPendingSearch() }
            statusMessage = ""
            gitView.clearError()
            defer { if self.gitView === gitView { updateStatus() } }
            switch command {
            case .moveRow(let step):
                cancelFileRead()
                gitView.move(by: step, repeating: lastKeyWasRepeat)
            case .toggleSidebar:
                if gitView.state.outline == .unavailable {
                    setStatus("現在の差分には表示できる見出しがありません")
                } else {
                    gitView.showOutline(gitView.state.outline != .shown)
                }
            case .moveSidebar(let move):
                cancelFileRead()
                gitView.moveSidebar(move, repeating: lastKeyWasRepeat)
            case .halfPage(let step): gitView.scrollDiff(step)
            case .staging(let action): startStaging(action, in: gitView)
            case .toggleStageSide: gitView.toggleStageSide()
            case .copyPath(let format):
                copyGitPath(format, target: gitView.pathCopyTarget, in: gitView)
            case .copySelection:
                _ = copySelection(using: gitView.readSelection)
            case .openFolder:
                openGitFolder(in: gitView)
            case .quickSwitch(let picker):
                cancelFileRead()
                beginQuickSwitch(picker)
            case .open:
                // フォルダは別のタブで開くので、fetchとpullの実行中も受け付ける。
                guard allowsGitCommand(command) else { return true }
                if gitView.state.activeFolder != nil {
                    openGitFolder(in: gitView)
                    break
                }
                guard let file = gitView.state.file else { break }
                guard let path = file.worktreePath else { setStatus("作業ツリーにありません"); break }
                openGitEditor(path, in: gitView)
            case .reload: gitView.reload()
            case .toggleRendered: gitView.toggleRendered()
            case .toggleDiffLayout: gitView.toggleDiffLayout()
            case .cycleImageMode: gitView.setImageMode()
            case .flipImage: gitView.flipImage()
            case .moveHunk(let step): gitView.moveHunk(by: step)
            case .toggleRange:
                if !gitView.toggleRange() {
                    setStatus(gitView.state.current?.isWorkingTree == true
                        ? "未コミット変更は範囲の端にできません" : "表示していないコミットは範囲の端にできません")
                }
            case .cancelRange: gitView.cancelRange()
            case .keymap: (view.window as? BrowserWindow)?.showKeymap(.git)
            case .search(let direction):
                cancelFileRead()
                beginGitFilter(search: direction)
            case .repeatSearch(let reverse):
                cancelFileRead()
                if !gitView.repeatTreeSearch(reverse: reverse, repeating: lastKeyWasRepeat) {
                    setStatus(gitView.noSearchMatch)
                }
            case .filter: beginGitFilter()
            case .toggleRefs:
                if !gitView.toggleRefs() { setStatus(Self.narrowRefsMessage) }
            case .reset: startReset()
            case .switchBranch:
                cancelFileRead()
                gitView.requestSwitch()
            case .push:
                cancelFileRead()
                gitView.requestPush()
            case .tab(let action): workspace?.tabCommand?(action)
            case .layout(let action): layoutCommand?(action)
            case .close:
                holdsLastKey = true
                workspace?.closeGitView?()
            case .consumed: break
            }
            return true
        }
        // 履歴のファイルの表示を待つ間に別のキーを打ったら、一覧に留まる。戻る・進むは、表示した位置から数える。
        let awaitedFile = mediaView == nil && state.showsFile
        cancelFileRead()
        let previousCommandLine = prefixKeys.commandLine
        let prefixResult = (listCommand ?? mediaCommand).map(PanePrefixKeys.Result.paneCommand)
            ?? prefixKeys.interpret(key, mode: state.inputMode)
        if prefixKeys.commandLine != previousCommandLine { updateStatus() }
        let result: KeyResult
        switch prefixResult {
        case .pass: result = state.interpret(key)
        case .consumed: state.cancelPendingKeys(); return true
        case .command(let command):
            state.cancelPendingKeys()
            layoutCommand?(command)
            return true
        case .paneCommand(let command):
            state.cancelPendingKeys()
            result = .command(command)
        }
        guard state.inputMode == .navigation else {
            guard let kind = locationEntry?.kind, PaneKeys.interpret(key, after: [], mode: .navigation) == .command(.enterPath),
                  let editor = pathField.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return false }
            if kind != .path {
                cancelLocationSearch()
                locationEntry = LocationEntry(kind: .path, directory: state.directory)
                // 空欄でプレースホルダーを変えると、AppKit がフィールドエディタの編集を一度終了する。
                replacePathText(pathWithTrailingSlash, in: editor)
                pathField.placeholderString = nil
                updateLocationCandidates(editor.string)
            }
            editor.selectAll(nil)
            return true
        }
        let closesOrHides = result == .command(.closeOrHide)
        if !closesOrHides {
            operations.refreshCutRows()
            if !isOperating && operations.pasteDestination !== self { setStatus("") }
        }
        switch result {
        case .unhandled: return false
        case .consumeUntilKeyUp: holdsLastKey = true
        // Z を長押ししただけで ZZ にしない。
        case .pending(let keys): if keys == [KeyStroke("z", modifiers: .shift)] { holdsLastKey = true }
        case .command(let command):
            // 閉じたあとに操作するペインへ、Enterや Z の繰り返しを渡さない。
            if closesOrHides { holdsLastKey = true }
            // ファイル操作中に移動を断っても、リピートを通常の j・k にしない。
            if case .moveToGitChange = command { holdsLastKey = true }
            if case .openInSplit = command { holdsLastKey = true }
            // ファイル操作中も検索の色だけは消せる。選択の変更は引き続き止める。
            if command == .cancelSelection { highlightedNameQuery = "" }
            if command == .paste, operations.waitsForCopy(in: self) {
                operations.reservePaste(in: self)
                return true
            }
            // コピー中も再読み込み中も、以前の履歴には進めない。
            if command == .undo || command == .redo, operations.cancelPaste(in: self) { return true }
            guard acceptsListCommand(command) else { return true }
            if blocksFileOperation(command) {
                setStatus("\(operations.treeOperation)中はファイル操作ができません")
                return true
            }
            let pageSize = command == .pageUp || command == .pageDown
                ? Int(table.visibleRect.height / (table.rowHeight + table.intercellSpacing.height)) : 1
            if awaitedFile, command == .back || command == .forward { state.resumeFile() }
            let effect = state.handle(command, pageSize: pageSize)
            switch effect {
            // 操作中や再読み込み中に受け付けなかったキーでは、貼り付けの予約を残す。
            case .copyPath, .copy, .cut, .trash: operations.cancelPathCopy()
            case .rename, .create, .search, .open, .openInSplit, .readHistory, .showFile, .gitView:
                operations.cancelPaste(in: self)
            default: break
            }
            switch command {
            case .nextMatch, .previousMatch:
                if !state.isLoading { highlightedNameQuery = state.searchTerm }
            // 読み込み中に予約した履歴移動も、最後に受け付けた移動の世代で端の演出を判定する。
            case .back, .forward: historyGeneration = feedbackGeneration
            default: break
            }
            switch effect {
            case .keymap: (view.window as? BrowserWindow)?.showKeymap(.explorer)
            case .jump: workspace?.beginJump()
            case .tab(let action): workspace?.tabCommand?(action); return true
            case .closeOrHide: layoutCommand?(.closeOrHide); return true
            case .togglePreview: togglePreview?()
            case .noMatch: setStatus("一致する項目がありません")
            case .showFile(let url) where mediaView == nil: showMediaAgain(url)
            case .noPreviousDirectory, .noNextDirectory, .showFile:
                showHistoryBoundary(effect)
                refuse()
            case .readHistory(let request): loadHistory(request)
            case .findGitRoot: findGitRoot()
            case .gitChanges: findGitChanges()
            case .moveToGitChange(let direction): moveToGitChange(direction)
            case .gitView: findGitView()
            case .gitRepositories: beginQuickSwitch(.gitRepositories)
            case .enterPath(let start): beginLocationEntry(.path, pathStart: start)
            case .visitFolder: beginLocationEntry(.visited)
            case .recentFiles: beginLocationEntry(.recent)
            case .editorHistory: beginLocationEntry(.editorHistory)
            case .findDescendants: beginLocationEntry(.descendants)
            case .grep: beginLocationEntry(.grep)
            case .search(let direction): beginSearch(direction: direction)
            case .undo, .redo:
                guard !operations.blocksHistory else { return true }
                let direction: FileHistoryDirection = command == .undo ? .undo : .redo
                guard let items = operations.beginHistory(direction) else {
                    setStatus(direction == .undo ? "取り消せる操作がありません" : "やり直す操作がありません")
                    refuse()
                    return true
                }
                operate(direction == .undo ? "取り消し中…" : "やり直し中…") {
                    let applied = await self.actions.applyHistory(items, direction: direction)
                    self.operations.finishHistory(direction, startedIn: self, result: applied)
                    let directory = self.state.directory
                    let result = await applied.listed(in: directory)
                    let restored = result.restored.filter {
                        $0.deletingLastPathComponent().path.utf8.elementsEqual(directory.path.utf8)
                    }
                    // 成功して、今のフォルダへ実際に戻った項目だけを光らせる。ゴミ箱に残して照合しただけの項目は除く。
                    let kept = Set(result.keptInTrash)
                    let returned = restored.filter { !kept.contains($0) }
                    return OperationResult(message: result.message(in: directory, direction: direction),
                                           focus: restored.first, removed: result.removed,
                                           revealed: Self.arrivals(of: result.report.undoItems, at: returned))
                }
            case .targetsChanged(let names):
                if command == .copy || command == .cut || command == .trash {
                    clipboard.clearOwnedCut()
                    operations.refreshCutRows()
                }
                let items = names.map { "「" + $0 + "」" }.joined(separator: "、")
                setStatus("\(names.count)件失敗　\(items)は変更されました。対象の行を選び直してください。")
                refuse()
                reload()
            case .copyPath(let format, let files):
                updateRowColors()
                copyPath(format, files: files)
            case .copy(let targets), .cut(let targets):
                let generation = key == KeyStroke("c", modifiers: .command) ? operations.copyGeneration : nil
                transferFiles(targets, cut: command == .cut, copyGeneration: generation)
            case .paste:
                let directory = state.directory
                switch clipboard.takeForPaste() {
                case .unavailable(let reason):
                    setStatus(reason)
                    refuse()
                case .move(let sources):
                    operations.refreshCutRows()
                    operate("移動中…", marksPaste: true) {
                        let report = await self.actions.move(sources: sources, into: directory)
                        return OperationResult(message: report.message, focus: report.movedDestinations.first,
                                               removed: report.movedSources, undoItems: report.undoItems,
                                               revealed: Self.arrivals(of: report.undoItems, at: report.movedDestinations))
                    }
                case .copy(let sources):
                    operate("貼り付け中…", marksPaste: true) {
                        let report = await self.actions.paste(sources, into: directory)
                        // 貼り付けるファイルがなければ、断ったキーとして示す。
                        return OperationResult(message: report.message(verb: "貼り付けました", empty: "クリップボードにファイルがありません"),
                                               focus: report.destinations.first, undoItems: report.undoItems,
                                               revealed: Self.arrivals(of: report.undoItems, at: report.destinations),
                                               refused: sources.isEmpty)
                    }
                }
            case .trash(let targets):
                clipboard.clearOwnedCut()
                operations.refreshCutRows()
                updateRowColors()
                operate("ゴミ箱へ移動中…") {
                    let report = await self.actions.trash(targets)
                    let clipboardFailure = self.clipboard.writeTrashed(report)
                    self.operations.refreshCutRows()
                    let removed = Set(report.destinations)
                    var message = report.message(verb: "ゴミ箱へ移しました")
                    if let clipboardFailure { message += "　" + clipboardFailure }
                    // 直前の照合で1件も移せなかったときは、断ったキーとして示す。
                    return OperationResult(message: message,
                                           removed: targets.filter { removed.contains($0.url) }, undoItems: report.undoItems,
                                           refused: !targets.isEmpty && removed.isEmpty)
                }
            case .rename(let entry): beginEditing(.rename(entry))
            case .create: beginEditing(.create(folder: command == .createFolder))
            case .openInSplit(let axis, let entry):
                if entry.isDirectory {
                    workspace?.openSplitPane(axis)?.open(.directory(entry.url), edit: false)
                } else {
                    openEditor(entry.url, target: .split(axis))
                }
            case .open(let file):
                if command == .open && !state.isSelecting { openEditor(file, target: .current) } else { openExternally(file) }
            case .read(let request):
                if command == .toggleHidden { gitStatusLoader.invalidatePreviewCache() }
                updateStatus()
                load(request)
            case .none:
                if case .sort = command { render() }
                else if !state.isLoading { showCursor() }
            }
        }
        return true
    }

    private func acceptsListCommand(_ command: PaneCommand) -> Bool {
        command == .closeOrHide || command.isTabCommand || command == .jump || command == .keymap ||
            (!isOperating && !operations.isReplayingHistory)
    }

    private func blocksFileOperation(_ command: PaneCommand) -> Bool {
        guard operations.pulling != nil else { return false }
        switch command {
        case .paste, .copy, .cut, .trash, .rename, .create, .createFolder, .undo, .redo: return true
        default: return false
        }
    }

    private func moveToGitChange(_ direction: SearchDirection) {
        guard gitStatus != nil, let current = state.cursorIndex else { return }
        let step = direction == .forward ? 1 : -1
        var index = current + step
        while state.entries.indices.contains(index) {
            if let status = gitStatus(for: state.entries[index]), status != .ignored {
                state.placeCursor(at: index)
                showCursor()
                return
            }
            index += step
        }
    }

    private func showHistoryBoundary(_ effect: PaneEffect) {
        switch effect {
        case .noPreviousDirectory: setStatus("戻る先のフォルダがありません")
        // 表示中のファイルの先が無い。
        case .noNextDirectory, .showFile: setStatus("次のフォルダがありません")
        default: break
        }
    }

    func setStatus(_ message: String) {
        statusMessage = message
        updateStatus()
    }

    private func showUnavailableWorktree(_ source: GitCommitGraph.WorktreeSource) {
        switch source {
        case .row: setStatus("このworktreeを確認できません")
        case .current(let ref, _), .other(let ref, _, _), .unavailable(let ref):
            setStatus("\(ref.dropFirst("refs/heads/".count)) のworktreeを確認できません")
        }
    }

    private func copySelection(using read: (@escaping @MainActor (String) -> Void) -> Bool) -> Bool {
        operations.cancelPathCopy()
        let generation = operations.copyGeneration
        let count = clipboard.board.changeCount
        return read { [weak self] text in
            // WebKitの応答を待つ間に行った別のコピーを上書きしない。
            guard let self, !isClosed, generation == operations.copyGeneration, clipboard.board.changeCount == count else { return }
            if !clipboard.writeText(text) { setStatus("クリップボードに書き込めませんでした") }
            operations.refreshCutRows()
        }
    }

    func copyPreviewLink(_ url: URL) {
        operations.cancelPathCopy()
        if !clipboard.writeText(url.absoluteString) { setStatus("クリップボードに書き込めませんでした") }
        operations.refreshCutRows()
    }

    func copyGitText(_ text: String) {
        operations.cancelPathCopy()
        setStatus(writePaths(text, count: 1).message)
    }

    func copyGitPath(_ format: PathCopyFormat, target: GitView.PathCopyTarget?, in view: GitView) {
        operations.cancelPathCopy()
        guard let target else {
            setStatus("コピーする項目がありません")
            return
        }
        let path = target.path, reader = target.reader
        func copy(_ text: String) {
            let written = writePaths(text, count: 1)
            setStatus(written.message)
            if written.success && view.stillShows(target) { view.highlightCopy(scale: feedbackTimeScale) }
        }
        switch format {
        case .name: copy((path as NSString).lastPathComponent)
        case .gitRelative: copy(path)
        case .absolute:
            guard let source = target.source else { setStatus("コピーする項目がありません"); return }
            if source == .row {
                copy(reader.root.appending(path: path, directoryHint: .notDirectory).path)
                return
            }
            let count = clipboard.board.changeCount
            let generation = operations.copyGeneration
            let feedback = feedbackGeneration
            operations.pathCopyTask = Task { [weak self, weak operations] in
                // 削除済みでもコピーできるように、worktreeだけを照合してファイルや親フォルダは開かない。
                let result = await reader.withWorktree(source) { $0.root.appending(path: path, directoryHint: .notDirectory).path }
                guard !Task.isCancelled, operations?.copyGeneration == generation else { return }
                operations?.pathCopyTask = nil
                guard let self, !isClosed, clipboard.board.changeCount == count else { return }
                // 一覧のyrと同じく入力時の項目をコピーする。移動後に別の項目を光らせない。
                let active = isActivePane && gitView === view && fileEditor == nil
                switch result {
                case .success(let text):
                    let written = writePaths(text, count: 1)
                    guard active else { return }
                    if written.success {
                        guard feedback == feedbackGeneration, view.stillShows(target) else { return }
                        view.highlightCopy(scale: feedbackTimeScale)
                    }
                    if statusMessage.isEmpty { setStatus(written.message) }
                case .failure:
                    if active && statusMessage.isEmpty { showUnavailableWorktree(source) }
                }
            }
        }
    }

    private func openGitFolder(in view: GitView) {
        // 一覧へ移ったあとも、離すまで o・Enter の繰り返しを渡さない。
        holdsLastKey = true
        cancelFileRead()
        guard let reader = view.diffReader, let source = view.worktreeSource, let path = view.state.selectedPath else {
            setStatus("開けるフォルダがありません")
            return
        }
        let isFolder = view.state.activeFolder != nil
        gitRootTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.gitRootTask = nil } }
            while view.isReadingFileList && !Task.isCancelled { await view.waitForFileList() }
            guard !Task.isCancelled else { return }
            let result = await reader.withWorktree(source) { try $0.listingDestination(path: path, isFolder: isFolder) }
            while view.isReadingFileList && !Task.isCancelled { await view.waitForFileList() }
            guard let self, !Task.isCancelled, !isClosed, isActivePane, gitView === view, fileEditor == nil else { return }
            guard view.worktreeSource == source, view.diffReader?.sameWorktree(as: reader) == true,
                  view.state.selectedPath?.utf8.elementsEqual(path.utf8) == true,
                  (view.state.activeFolder != nil) == isFolder else {
                setStatus("選択中の項目が変わったため開けません")
                return
            }
            switch result {
            case .success(let destination):
                workspace?.openListingTab?()?.open(destination, edit: false)
            case .failure(GitViewError.noWorktree):
                showUnavailableWorktree(source)
            case .failure(let error as POSIXError) where error.code == .ELOOP:
                setStatus("Gitビューではシンボリックリンクをたどれません")
            case .failure:
                setStatus("作業ツリーのフォルダを開けません")
            }
        }
    }

    private func openGitEditor(_ path: String, in view: GitView) {
        cancelFileRead()
        // 開く作業ツリーは入力した時点で決める。自動更新でほかのworktreeの行から別の行へ移ったあと、
        // 同じ相対パスのファイルを別の作業ツリーで開かない。
        guard let original = view.diffReader, let source = view.worktreeSource else {
            setStatus("このworktreeを開けません")
            return
        }
        // 同じパスへ別のworktreeが移ってきて読み手が開き直されたときも、別の作業ツリーとして扱う。
        let sameTree = { view.worktreeSource == source && view.diffReader?.sameWorktree(as: original) == true }
        fileRead = Task { [weak self] in
            // 自動更新は同じパスでも revision を進める。更新が重なったら最後の一覧で判定する。
            while !Task.isCancelled {
                if view.isReadingFileList { await view.waitForFileList(); continue }
                let revision = view.state.revision
                guard sameTree(), view.state.activeFolder == nil,
                      view.state.selectedPath?.utf8.elementsEqual(path.utf8) == true else {
                    self?.setStatus("選択中のファイルが変わったため開けません")
                    return
                }
                let result = await original.withWorktree(source) { try $0.readEditorFile(path: path) }
                guard let self, !Task.isCancelled, !isClosed, isActivePane, gitView === view, fileEditor == nil else { return }
                guard !view.isReadingFileList, revision == view.state.revision, sameTree(),
                      view.state.activeFolder == nil else { continue }
                // 他のブランチのファイルを既定のアプリで実行しない。既存のエディターも検査後に探す。
                switch result {
                case .success(let file):
                    guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
                    if let existing = focusOpenEditor?(file.url, file) {
                        existing.refreshGitEditor(file, path: path)
                        return
                    }
                    // 読み込み中に入力した1打目を、エディターを閉じたあとの打鍵とつなげない。
                    view.keys = GitViewKeys()
                    showEditor(file).document.gitPath = path
                case .failure(GitViewError.noWorktree):
                    showUnavailableWorktree(source)
                case .failure(let error as POSIXError) where error.code == .ENOENT || error.code == .ENOTDIR:
                    setStatus("作業ツリーにありません")
                case .failure(let error as POSIXError) where error.code == .ELOOP:
                    setStatus("Gitビューではシンボリックリンクをたどれません")
                case .failure:
                    setStatus("このファイルはエディターで開けません")
                }
                return
            }
        }
    }

    /// 同じworktreeでブランチを切り替えた後、開き直したファイルに古いブランチの保存条件を残さない。
    private func refreshGitEditor(_ file: EditorFile, path: String) {
        guard let editor = fileEditor, let old = editor.file.gitReader, let new = file.gitReader,
              !old.sameWorktree(as: new), editor.file.url.path.utf8.elementsEqual(file.url.path.utf8) else { return }
        guard !editorDirty, !savingEditor else {
            if let ref = old.expectedBranch {
                setStatus("編集中のため \(ref.dropFirst("refs/heads/".count)) で開いた本文を残します。保存には元のブランチが必要です")
            } else {
                setStatus("編集中のため開いたときの本文を残します")
            }
            return
        }
        cancelFileRead()
        setStatus("")
        editor.document.gitPath = path
        if file.sameVersion(editor.file) {
            editor.file = file
            return
        }
        editor.reload(file)
    }

    /// エディターの Space o。未保存の本文とGitビューは残し、一覧を新しいタブに開く。
    private func openEditorFolder(of editor: FileEditorView) {
        // 一覧へ移ったあとの o の長押しで、新規作成を始めない。
        holdsLastKey = true
        guard !editorDirty, gitView == nil else {
            _ = workspace?.openListingTab?()
            return
        }
        let file = editor.displayURL
        leaveEditor(force: false)
        showInListing(file)
    }

    /// 右クリックメニューの「ファイルを開く」を使えるか。gf と同じ規則で探す。
    func canOpenFile(_ link: EditorLink, from editor: FileEditorView) async -> Bool {
        switch link {
        case .url: return false
        case .paths(let candidates): return await hasEditorPath(candidates, from: editor)
        case .wiki(let wiki, let otherwise):
            guard FileTextPreview.isMarkdown(editor.displayURL), let target = await wiki.find(from: editor.displayURL) else {
                return await canOpenFile(otherwise, from: editor)
            }
            switch target {
            case .source, .found: return true
            case .missing, .outsideVault, .incomplete, .undecidedVault: return false
            }
        }
    }

    private func hasEditorPath(_ candidates: [EditorLink.Candidate], from editor: FileEditorView) async -> Bool {
        guard !candidates.isEmpty else { return false }
        let folder = editor.displayURL.deletingLastPathComponent()
        let root = await GitWorktree.root(containing: folder)
        return await EditorLink.destination(of: candidates, from: [folder, root].compactMap { $0 },
                                            home: home, in: state.fileSystem) != nil
    }

    /// リンク先をTSUZURAの中だけで開く。編集できないファイルも外部アプリには渡さない。
    func openPreviewDocument(_ target: String, from source: URL, newTab: Bool, current: @escaping @MainActor () -> Bool) {
        let wiki: EditorWikiLink?
        let path: String
        let heading: EditorWikiLink?
        if target.hasPrefix("[["), target.hasSuffix("]]") {
            guard let link = EditorWikiLink(target: String(target.dropFirst(2).dropLast(2))) else { return }
            wiki = link
            path = link.path
            heading = link
        } else {
            guard let parts = URLComponents(string: target), parts.scheme == nil, parts.host == nil,
                  !target.hasPrefix("//") else { return }
            wiki = nil
            path = parts.path
            heading = parts.fragment.flatMap { EditorWikiLink(target: "#" + $0, markdownFragment: true) }
        }
        guard !path.isEmpty, !path.hasPrefix("//"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              !isClosed, !savingEditor, canOpenExternalPath() else { return }
        let pull = operations.pullGeneration
        guard canFollowPreviewLink(since: pull) else { return }
        cancelExternalOpen()
        cancelFileJump()
        externalOpenTask = Task { [weak self, fs = state.fileSystem, home] in
            defer { if !Task.isCancelled { self?.externalOpenTask = nil } }
            let destination: PathDestination?
            if let wiki, let target = await wiki.find(from: source) {
                guard let self, !Task.isCancelled, current(), isActivePane, canFollowPreviewLink(since: pull) else { return }
                guard case .found(let matches) = target else {
                    reportWikiFailure(target, link: wiki)
                    return
                }
                guard let url = matches.only else {
                    cancelInput()
                    beginLocationEntry(.wikiLink, wiki: (wiki, matches, newTab))
                    return
                }
                guard await matches.stillContains(url) else {
                    if !Task.isCancelled, current(), isActivePane { setStatus(Self.changedWikiLink(wiki)) }
                    return
                }
                destination = .file(url)
            } else {
                let folder = source.deletingLastPathComponent()
                var paths = [EditorLink.Candidate(path)]
                if wiki != nil && !path.lowercased().hasSuffix(".md") { paths.append(.init(path + ".md")) }
                destination = await EditorLink.destination(of: paths, from: [folder], home: home, in: fs)?.destination
            }
            let (found, file) = await Self.readLinked(destination, in: fs)
            guard let self, !Task.isCancelled, current(), isActivePane else { return }
            let line = if let heading { await headingLine(of: heading, at: found, file: file) } else { nil as Int? }
            guard !Task.isCancelled, current(), isActivePane, !isClosed, !savingEditor,
                  canOpenExternalPath(), canFollowPreviewLink(since: pull) else { return }
            guard let found else { setStatus("\(path) が見つかりません"); return }
            cancelInput()
            if newTab {
                openPreviewTab(found, file: file, line: line)
            } else if let editor = fileEditor {
                openFromEditor(found, file: file, line: line, editor: editor)
            } else if case .file(let url) = found, moveToOpenEditor(url, file, line: line) {
                return
            } else if gitView != nil {
                workspace?.openListingTab?()?.open(found, edit: true, line: line, closesWithFile: true)
            } else {
                view.window?.makeFirstResponder(table)
                open(found, edit: true, line: line)
            }
        }
    }

    // すでに開いているファイルでもタブを作り、未保存の本文を共有する。
    private func openPreviewTab(_ destination: PathDestination, file: EditorFile?, line: Int?) {
        guard let pane = leavingInsertAsTyped({ workspace?.openListingTab?() }) else { return }
        guard let file else {
            pane.open(destination, edit: false)
            return
        }
        // 共有元は別タブの場合もある。初めて共有する時点で挿入が確定しても、見出しを探した本文を保つ。
        let existing = pane.workspace?.findOpenEditor?(file.url, file)?.fileEditor
        let editor = existing?.keepingInsertAsTyped { pane.replaceEditor(with: file, sharing: existing) }
            ?? pane.replaceEditor(with: file)
        pane.closesWithFile = true
        if let line { editor.go(toLine: line, recordingJump: false) }
    }

    private func canFollowPreviewLink(since generation: UInt64) -> Bool {
        guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return false }
        guard generation == operations.pullGeneration else {
            setStatus("\(operations.treeOperation)と重なったため開けません")
            return false
        }
        return true
    }

    /// エディターの gf・gF・gx。相対パスは編集中のファイルのフォルダ、作業ツリーのルートの順で探す。
    private func openLink(_ link: EditorLink, externally: Bool, from editor: FileEditorView) {
        let paths: [EditorLink.Candidate]
        switch link {
        case .url(let url):
            if externally { openExternally(url) } else { setStatus("URLは gx で開けます") }
            return
        case .paths(let candidates): paths = candidates
        case .wiki(let wiki, let otherwise):
            // シェルスクリプトの `[[ -f a.txt ]]` などを、Wikiリンクとして読まない。
            if FileTextPreview.isMarkdown(editor.displayURL) { openWikiLink(wiki, otherwise: otherwise, from: editor) }
            else { openLink(otherwise, externally: externally, from: editor) }
            return
        }
        guard let name = paths.first?.path else { setStatus("カーソルの位置にパスがありません"); return }
        guard externally || operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
        let folder = editor.displayURL.deletingLastPathComponent()
        waitForLink(from: editor) { [fs = state.fileSystem, home] in
            let root = await GitWorktree.root(containing: folder)
            let found = await EditorLink.destination(of: paths, from: [folder, root].compactMap { $0 }, home: home, in: fs)
            guard !externally else { return (found?.destination, nil as EditorFile?, found?.line) }
            let (destination, file) = await Self.readLinked(found?.destination, in: fs)
            return (destination, file, found?.line)
        } open: { [weak self] destination, file, line in
            guard let self else { return }
            switch destination {
            case nil: setStatus("\(name) が見つかりません")
            case .directory(let url) where externally, .file(let url) where externally: openExternally(url)
            case let destination?: openFromEditor(destination, file: file, line: line, editor: editor)
            }
        }
    }

    /// Vaultの中で `[[ノート]]` を gf・gF で開く。Vaultの外では `otherwise` をパスとして探す。
    private func openWikiLink(_ link: EditorWikiLink, otherwise: EditorLink, from editor: FileEditorView) {
        guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
        let source = editor.displayURL
        waitForLink(from: editor) { [weak self, fs = state.fileSystem] in
            let target = await link.find(from: source)
            var destination: PathDestination?, file: EditorFile?, line: Int?
            switch target {
            // 別名で開いて本文を共有していると、パスからはエディターを引けない。操作したエディターの本文から探す。
            case .source: line = await self?.headingLine(of: link, in: nil) { editor.model }
            case .found(let matches):
                guard let url = matches.only else { break }
                let found = await FileIO.run { fs.destination(forPath: url) }
                guard await matches.stillContains(url) else { break }
                (destination, file) = await Self.readLinked(found, in: fs)
                line = matches.line
                if line == nil { line = await self?.headingLine(of: link, at: destination, file: file) }
            default: break
            }
            return (target, destination, file, line)
        } open: { [weak self] target, destination, file, line in
            guard let self else { return }
            switch target {
            case nil: openLink(otherwise, externally: false, from: editor)
            case .source: if let line { editor.go(toLine: line, recordingJump: true) }
            case .found(let matches) where matches.only == nil: beginLocationEntry(.wikiLink, wiki: (link, matches, false))
            case .found:
                guard let destination else { setStatus(Self.changedWikiLink(link)); return }
                openFromEditor(destination, file: file, line: line, editor: editor)
            case let target?: reportWikiFailure(target, link: link)
            }
        }
    }

    private func reportWikiFailure(_ target: EditorWikiLink.Target, link: EditorWikiLink) {
        switch target {
        case .missing: setStatus("\(link.path) がVaultに見つかりません")
        case .outsideVault: setStatus("\(link.path) はVaultの外を指しています")
        case .incomplete: setStatus("Vaultのファイルが多いため、\(link.path) を探しきれません")
        case .undecidedVault: setStatus("Vaultの場所を時間内に確かめられないため、\(link.path) を開けません")
        case .source, .found: break
        }
    }

    private static func changedWikiLink(_ link: EditorWikiLink) -> String {
        "\(link.path) は、探したあとにファイルが変わったため開けません"
    }

    /// リンクの見出しの行。開いているファイルでは、未保存の本文から探す。
    private func headingLine(of link: EditorWikiLink, at destination: PathDestination?, file: EditorFile?) async -> Int? {
        guard case .file(let url) = destination else { return nil }
        return await headingLine(of: link, in: file) { [weak self] in self?.workspace?.findOpenEditor?(url, file)?.fileEditor?.model }
    }

    /// `model` は移動先を開いているエディターの本文。開いていなければ `file` から探す。
    /// 見つからなければ先頭、見出しの指定が無ければ nil。
    private func headingLine(of link: EditorWikiLink, in file: EditorFile?, model: () -> VimEditor?) async -> Int? {
        guard !link.headings.isEmpty else { return nil }
        while !Task.isCancelled {
            let searched = model(), revision = searched?.revision
            guard let text = searched?.text ?? file?.text else { return 1 }
            let line = await findHeading(link, text) ?? 1
            // 探す間に移動先を読み直したら、見出しの行も変わっているので探し直す。
            // 呼び出し側もメインアクターなので、確かめてから行を使うまでに読み直しは挟まらない。
            let current = model()
            if current === searched, current?.revision == revision { return line }
        }
        return nil
    }

    private static func readLinked(_ destination: PathDestination?,
                                   in fs: any FileSystem) async -> (PathDestination?, EditorFile?) {
        guard case .file(let url) = destination, !Task.isCancelled else { return (destination, nil) }
        if let file = await FileIO.run({ try? fs.readEditorFile(url) }) { return (destination, file) }
        // 読む間に消えたファイルを、編集できないファイルとして一覧で開かない。
        if case .file = await FileIO.run({ fs.destination(forPath: url) }) { return (destination, nil) }
        return (nil, nil)
    }

    /// リンクの行き先を待ってから開く。待つ間の別のキーと、本文の読み直しで取り消す。
    private func waitForLink<Found>(from editor: FileEditorView, find: @escaping @MainActor () async -> Found,
                                    open: @escaping (Found) -> Void) {
        let model = editor.model
        let caret = editor.textView.selectedRange()
        fileJumpTask = Task { [weak self] in
            let found = await find()
            guard let self, !Task.isCancelled else { return }
            let queued = queuedFileJumps
            cancelFileJump()
            // 外部の変更で本文を読み直したら、古い本文のパスは開かない。
            guard !isClosed, isActivePane, fileEditor === editor, editor.model === model, !savingEditor, model.mode == .normal,
                  state.inputMode == .navigation, editor.textView.selectedRange() == caret else { return }
            open(found)
            // 待つ間に入力した Ctrl+O・Ctrl+I は、このペインで開いたあとに1回ずつ適用する。候補の入力中には適用しない。
            guard isActivePane, state.inputMode == .navigation else { return }
            queuedFileJumps = queued
            resumeFileJumps()
        }
    }

    /// 保存済みのエディターは同じペインで切り替える。未保存の本文は残し、フォルダと編集できないファイルも新しいタブに開く。
    private func openFromEditor(_ destination: PathDestination, file: EditorFile?, line: Int?, editor: FileEditorView) {
        if case .file(let url) = destination, moveToOpenEditor(url, file, line: line) { return }
        if let file, !editorDirty {
            fileJumps.leave(.init(file: openedFile(in: editor), place: editor.model.departure))
            let opened = replaceEditor(with: file)
            if let line { opened.go(toLine: line, recordingJump: false) }
            return
        }
        guard let pane = workspace?.openListingTab?() else { return }
        if let file {
            let opened = pane.replaceEditor(with: file)
            if let line { opened.go(toLine: line, recordingJump: false) }
            pane.closesWithFile = true
        } else {
            pane.open(destination, edit: false)
        }
    }

    /// 一覧をファイルのフォルダへ移し、カーソルを合わせる。すでに表示している行なら、履歴を積まずカーソルだけを移す。
    private func showInListing(_ file: URL, keepsChange: Bool = false) {
        if !state.isLoading, isListing(folderOf: file),
           let index = state.entries.firstIndex(where: { $0.path.utf8.elementsEqual(file.path.utf8) }) {
            state.placeCursor(at: index)
            render()
        } else {
            // 開いたばかりのペインや再読み込み中でも、同じフォルダを履歴に重ねない。
            let request = isListing(folderOf: file) ? state.reread(focusing: file, keepsChange: keepsChange)
                : state.navigate(to: .file(file))
            render()
            load(request)
        }
    }

    /// 読み込んだファイルをこのペインのエディターで開く。背後の一覧も移し、:q でそのファイルの行へ戻れるようにする。
    @discardableResult
    private func replaceEditor(with file: EditorFile, gitPath: String? = nil, sharing other: FileEditorView? = nil) -> FileEditorView {
        if let editor = fileEditor { removeFileEditor(editor, keepingFileJumps: true) }
        setStatus("")
        // Gitビューの背後の一覧は作業ツリーのルートのまま残す。
        if gitView == nil {
            showInListing(file.url)
            // 同じフォルダなら移らないので、ファイルを表示していた位置を一覧へ戻す。
            state.leaveFile()
        }
        let opened = showEditor(file, sharing: other)
        if other == nil { opened.document.gitPath = gitPath }
        return opened
    }

    private func openedFile(in editor: FileEditorView) -> OpenedFile {
        OpenedFile(url: editor.displayURL, gitReader: editor.file.gitReader, gitPath: editor.document.gitPath)
    }

    /// 履歴で戻っても共有中の保存先を緩めない。Gitの条件を追加できるのは同じ版のときだけ。
    private func canShare(_ file: EditorFile, gitPath: String?, with shared: FileEditorView?) -> Bool {
        guard let shared, let reader = file.gitReader, shared.file.gitReader?.sameWorktree(as: reader) != true else { return true }
        guard shared.file.gitReader == nil, shared.file.sameVersion(file), !shared.model.dirty,
              !shared.document.saving, shared.file.url.path.utf8.elementsEqual(file.url.path.utf8) else {
            setStatus("編集中のファイルと保存先の条件が異なります")
            return false
        }
        shared.document.gitPath = gitPath
        shared.file = file
        return true
    }

    /// ファイル内のジャンプリストを使い切った Ctrl+O・Ctrl+I。同じペインで開いた前後のファイルへ移る。
    private func travelFile(count: Int, forward: Bool, from editor: FileEditorView) {
        guard fileJumps.target(count: count, forward: forward, current: editor.model.jumpSteps(forward: forward)) != nil else { return }
        guard !editorDirty else {
            setStatus("編集中のファイルを先に保存してください")
            return
        }
        guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
        let caret = editor.textView.selectedRange()
        fileJumpTask = Task { [weak self, fs = state.fileSystem] in
            var checked = 0
            while let self, !Task.isCancelled {
                let current = editor.model.jumpSteps(forward: forward)
                guard fileJumps.target(count: count, forward: forward, current: current) != nil,
                      let next = fileJumps.neighbor(checked, forward: forward) else {
                    fileJumpTask = nil
                    setStatus("\(forward ? "次" : "前")のファイルを開けません")
                    // 続けて入力した逆方向の移動は、1回ずつ入力したときと同じく受け付ける。
                    resumeFileJumps()
                    return
                }
                let source = next.visit.file
                let file = await FileIO.run { source.read(in: fs) }
                guard !Task.isCancelled else { return }
                guard !isClosed, isActivePane, fileEditor === editor, !editorDirty, !savingEditor,
                      editor.model.mode == .normal, state.inputMode == .navigation,
                      editor.textView.selectedRange() == caret else { cancelFileJump(); return }
                // 消えたファイルと、エディターで開けなくなったファイルは飛ばす。通り過ぎるファイルも回数に数えない。
                guard let file else { fileJumps.drop(next); continue }
                fileJumps.fit(next, to: file)
                guard let target = fileJumps.target(count: count, forward: forward, current: current),
                      target.distance == checked else { checked += 1; continue }
                let queued = queuedFileJumps
                cancelFileJump()
                guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
                let existing = workspace?.findOpenEditor?(file.url, file)?.fileEditor
                let shared = existing.flatMap { $0.document !== editor.document || $0.document.views.count > 1 ? $0 : nil }
                guard canShare(file, gitPath: source.gitPath, with: shared) else { return }
                fileJumps.travel(to: target, leaving: .init(file: openedFile(in: editor), place: editor.model.place))
                let opened = shared === editor ? editor : replaceEditor(with: file, gitPath: source.gitPath, sharing: shared)
                opened.model.restore(target.visit.place, travelling: target.remaining, forward: forward)
                opened.superview?.layoutSubtreeIfNeeded()
                opened.render()
                queuedFileJumps = queued
                resumeFileJumps()
                return
            }
        }
    }

    private func resumeFileJumps() {
        while fileJumpTask == nil, !queuedFileJumps.isEmpty, let editor = fileEditor {
            let forward = queuedFileJumps.removeFirst()
            if case .travelFile(let count, let forward) = editor.key(forward ? "\t" : "\u{0f}") {
                travelFile(count: count, forward: forward, from: editor)
            }
        }
    }

    func cancelFileJump() {
        fileJumpTask?.cancel()
        fileJumpTask = nil
        queuedFileJumps = []
    }

    private func moveCursor(in editor: FileEditorView?, toFileOffset offset: Int?) {
        guard let offset, let editor, !editor.model.dirty else { return }
        editor.model.placeCursor(editor.file.editorOffset(forFileOffset: offset))
        editor.superview?.layoutSubtreeIfNeeded()
        editor.render()
    }

    private enum EditorTarget { case preferExisting, current, split(SplitAxis) }

    /// 一覧に重ねてメディアを表示する。背後の一覧も移し、閉じるとそのファイルの行へ戻れるようにする。
    /// `external` なら外から渡されたファイルとして、閉じるとペインも閉じる。`again` なら履歴をたどった表示として扱う。
    func showMedia(_ url: URL, _ kind: MediaKind, external: Bool = false, again: Bool = false, autoplay: Bool = true) {
        let closesPane = external || closesWithFile
        removeMediaView()
        closesWithFile = closesPane
        showsExternalMedia = external
        // 使い回すペインに、前のファイルの失敗を残さない。
        setStatus("")
        // 履歴から戻った行のファイルが置き換わっていたら、選び直すまでゴミ箱などを止めたままにする。
        if !again || !isListing(folderOf: url) || state.cursorPath?.utf8.elementsEqual(url.path.utf8) != true {
            showInListing(url, keepsChange: again)
        }
        state.visitFile(url, again: again)
        let media = MediaView(url: url, kind: kind, fileSystem: state.fileSystem, autoplay: autoplay)
        mediaView = media
        media.failed = { [weak self, weak media] in
            guard let self, let media, mediaView === media else { return }
            setStatus("表示できません。gx で既定のアプリで開けます")
        }
        media.willReload = { [weak self, weak media] in
            guard let self, let media, mediaView === media else { return }
            setStatus("")
        }
        media.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(media, positioned: .above, relativeTo: scroll)
        NSLayoutConstraint.activate([
            media.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            media.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            media.topAnchor.constraint(equalTo: scroll.topAnchor),
            media.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
        ])
        render()
        if isActivePane { view.window?.makeFirstResponder(media) }
    }

    private func removeMediaView() {
        guard let media = mediaView else { return }
        mediaView = nil
        closesWithFile = false
        showsExternalMedia = false
        media.stop()
        media.removeFromSuperview()
    }

    /// 一覧の履歴をたどって、前に表示したファイルをもう一度表示する。
    /// 履歴の読み込みやファイルの確認を待つ間に、キーかクリックを受けたらやめる。
    private func showMediaAgain(_ url: URL) {
        let generation = historyGeneration
        guard generation == feedbackGeneration else { cancelPendingMedia(); return }
        guard operations.pulling == nil else {
            cancelPendingMedia()
            setStatus("\(operations.treeOperation)中は開けません")
            return
        }
        // 履歴の位置はもうファイルの表示にあるので、`cancelFileRead` で戻さない。
        updateNavigationButtons()
        fileRead?.cancel()
        // 履歴で移る前のフォルダの読み込みが残っていても、それは待たない。
        let reading = state.isLoading ? readTask : nil
        fileRead = Task { [weak self, fs = state.fileSystem] in
            await reading?.value
            let kind = await FileIO.run { MediaKind(url, in: fs) }
            // 取り消したときは、`cancelFileRead` が履歴の位置を一覧へ戻している。
            guard let self, !Task.isCancelled, mediaView == nil else { return }
            guard generation == feedbackGeneration, !isClosed, isActivePane,
                  fileEditor == nil, gitView == nil, state.inputMode == .navigation else {
                cancelPendingMedia()
                return
            }
            guard let kind else {
                state.forgetFile()
                updateNavigationButtons()
                setStatus("\(url.lastPathComponent) を表示できません")
                refuse()
                return
            }
            showMedia(url, kind, again: true)
        }
    }

    /// 開く途中のファイルをやめる。履歴のファイルの表示を待っていたら、履歴の位置もその一覧へ戻す。
    /// ファイルを経由して先のフォルダを読んでいるときは、ファイルから移ったことを残す。
    func cancelFileRead() {
        reopening = nil
        fileRead?.cancel()
        if mediaView == nil, !state.isReadingHistory { cancelPendingMedia() }
    }

    private func cancelPendingMedia() {
        if state.leaveFile() { updateNavigationButtons() }
    }

    private func cancelHistoryRead() {
        historyReadTask?.cancel()
        historyReadTask = nil
        state.cancelHistoryRead()
        updateNavigationButtons()
    }

    /// メディアの表示を終え、そのファイルのあるフォルダの一覧へ戻る。
    /// `closingPane` ならペインも閉じる。最後のペインならタブを閉じ、最後のタブなら一覧を残す。
    private func leaveMediaView(closingPane: Bool) {
        if closingPane {
            // 閉じられないときは、表示と閉じ方を変えずに理由を示す。
            guard !isOperating else {
                setStatus("ファイル操作中のペインは閉じられません")
                return
            }
            workspace?.closePane(self)
            if isClosed { return }
        }
        cancelHistoryRead()
        state.leaveFile()
        endMediaView()
    }

    /// 履歴の位置を変えずに表示を片づけ、フォーカスを一覧へ戻す。別の場所へ移るときは、表示していたことが履歴に残る。
    private func endMediaView() {
        removeMediaView()
        setStatus("")
        render()
        if isActivePane { view.window?.makeFirstResponder(preferredResponder) }
    }

    /// `openingExternally` が偽なら、編集できないファイルをメディアの表示や既定のアプリで開かない。
    private func openEditor(_ url: URL, target: EditorTarget = .preferExisting, grepOffset: Int? = nil, line: Int? = nil,
                            openingExternally: Bool = true, closesWithFile: Bool = false) {
        guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
        cancelFileRead()
        // 既定のアプリで開く場合に空のペインが残らないよう、本文が確定してから分割する。
        func destination() -> PaneController? {
            if case .split(let axis) = target {
                let pane = workspace?.openSplitPane(axis)
                pane?.closesWithFile = true
                return pane
            }
            self.closesWithFile = closesWithFile
            return self
        }
        // 一覧からは指定のペインで本文を共有する。全文検索や外部からの依頼は元の位置へ移る。
        func reuse(_ file: EditorFile?) -> Bool {
            switch target {
            case .current, .split:
                guard let existing = workspace?.findOpenEditor?(url, file), let other = existing.fileEditor else { return false }
                _ = destination()?.showEditor(file ?? other.file, sharing: other)
            case .preferExisting:
                guard let existing = focusOpenEditor?(url, file) else { return false }
                moveCursor(in: existing.fileEditor, toFileOffset: grepOffset)
                if let line { existing.fileEditor?.go(toLine: line, recordingJump: true) }
            }
            return true
        }
        if reuse(nil) { return }
        // 表示中のファイルを分割して開くときは、このペインの表示を残す。
        let shown = mediaView
        fileRead = Task { [weak self, fs = state.fileSystem] in
            let (file, media) = await FileIO.run {
                let file = try? fs.readEditorFile(url)
                return (file, file == nil ? MediaKind(url, in: fs) : nil)
            }
            guard let self, !Task.isCancelled, !isClosed, isActivePane, fileEditor == nil, mediaView === shown,
                  gitView == nil, state.cursorPath == url.path,
                  state.inputMode == .navigation else { return }
            if state.isSelecting {
                guard case .split = target else { return }
            }
            guard let file else {
                if grepOffset == nil && openingExternally {
                    if let media { destination()?.showMedia(url, media) } else { openExternally(url) }
                }
                if !openingExternally { setStatus("このファイルはエディターで開けません") }
                return
            }
            if reuse(file) { return }
            let editor = destination()?.showEditor(file)
            moveCursor(in: editor, toFileOffset: grepOffset)
            if let line { editor?.go(toLine: line, recordingJump: false) }
        }
    }

    func shareEditor(_ source: FileEditorView) {
        closesWithFile = true
        // リンクから開いたペインでは、共有中の保存先と表示中のパスが異なることがある。
        _ = showEditor(source.file, sharing: source, displayURL: source.displayURL)
    }

    private func showEditor(_ file: EditorFile, sharing other: FileEditorView? = nil, displayURL: URL? = nil) -> FileEditorView {
        let editor = FileEditorView(file: file, board: clipboard.board, sharing: other, displayURL: displayURL)
        operations.editorHistory.record(editor.displayURL.path)
        fileEditor = editor
        editor.willReload = { [weak self] in self?.finishSearch(committing: nil) }
        editor.targetChanged = { [weak self] in self?.cursorDidChange?() }
        editor.statusChanged = { [weak self] in self?.updateStatus() }
        editor.jumpInvalidated = { [weak self] in self?.workspace?.cancelEditorJump() }
        editor.jumpScrolled = { [weak self] in self?.workspace?.refreshEditorJump() }
        editor.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(editor, positioned: .above, relativeTo: scroll)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            editor.topAnchor.constraint(equalTo: scroll.topAnchor),
            editor.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
        ])
        render()
        editor.active = isActivePane
        if isActivePane { view.window?.makeFirstResponder(editor.textView) }
        return editor
    }

    /// `:q` や `:wq` などでエディターを終える。一覧を経ずに開いたペインなら閉じる。
    private func quitEditor(force: Bool) {
        let closesPane = closesWithFile
        // :q でタブも閉じるときは、エディターを外す前のパスを履歴に渡す。
        if closesPane { quittingEditor = closedPane }
        defer { quittingEditor = nil }
        leaveEditor(force: force)
        if closesPane, fileEditor == nil { workspace?.closePane(self) }
    }

    private func leaveEditor(force: Bool) {
        guard let editor = fileEditor else { return }
        guard force || !editorDirty || editor.document.views.count > 1 else {
            setStatus("未保存の変更があります。:q! で破棄できます")
            return
        }
        removeFileEditor(editor)
        if isActivePane { recordGitView() }
        setStatus("")
        render()
        if isActivePane { view.window?.makeFirstResponder(preferredResponder) }
        if gitView?.state.selection?.isWorkingTree == true { gitView?.reload(automatically: true) }
    }

    private func removeFileEditor(_ editor: FileEditorView, keepingFileJumps: Bool = false) {
        workspace?.cancelEditorJump()
        cancelFileRead()
        cancelFileJump()
        if !keepingFileJumps {
            fileJumps = EditorFileJumpList()
            closesWithFile = false
        }
        fileEditor = nil
        editor.detach()
        editor.removeFromSuperview()
        if let index = state.entries.firstIndex(where: { $0.path == editor.displayURL.path }) { state.placeCursor(at: index) }
    }

    func saveBeforeQuit() async -> Bool {
        guard let editor = fileEditor, editorDirty else { return true }
        guard !savingEditor else { return false }
        editor.document.saving = true
        defer { editor.document.saving = false }
        return await writeEditor(editor, force: false)
    }

    private func writeEditor(_ editor: FileEditorView, force: Bool) async -> Bool {
        guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は保存できません"); return false }
        let body = editor.model.text, previous = editor.file.applyingFormat(of: editor.model)
        // ほかのworktreeから開いたファイルは、同じパスが別のリポジトリかworktreeに替わっていたら :w! でも書かない。
        let result = await FileIO.run { [fs = state.fileSystem] in
            Result {
                try previous.gitReader?.checkTarget()
                return try fs.saveEditorFile(previous, text: body, force: force)
            }
        }
        switch result {
        case .failure(GitViewError.noWorktree):
            if let ref = previous.gitReader?.expectedBranch {
                setStatus("\(ref.dropFirst("refs/heads/".count)) のworktreeを確認できないため保存しません。ブランチを戻して再試行してください")
            } else {
                setStatus("開いたときのworktreeと替わったため保存しません")
            }
            return false
        case .success(let file):
            editor.markSaved(file)
            setStatus("保存しました")
            // 一覧の再読み込みでリンク先も照合する。先にプレビューを消すとMarkdownのスクロール位置を失う。
            if gitView != nil { reload() }
            else { reloadAfterOperation(focus: editor.displayURL, removed: []) }
            let folders = editor.document.views.allObjects.map { $0.displayURL.deletingLastPathComponent() }
            operations.reloadPeers(of: self, in: folders + [file.url.deletingLastPathComponent(), file.target.deletingLastPathComponent()])
            return true
        case .failure(let error):
            setStatus(error.localizedDescription)
            return false
        }
    }

    private func updateStatus() {
        if let editor = fileEditor {
            statusLabel.showBranchIcon(false)
            let model = editor.model
            if pathField.showsUnsavedMark != model.dirty { updatePath() }
            let pending = editorJumpCommand ?? (model.pending == " " ? "Space" : model.pending)
            let command = quickSwitchPrefix ?? (awaitingPrefixKey ? "Ctrl+W" : pending)
            statusLabel.stringValue = [model.mode.rawValue, model.dirty ? "[+]" : "", model.searchStatus,
                                       command, model.message, statusMessage]
                .filter { !$0.isEmpty }.joined(separator: "　")
            statusLabel.toolTip = statusLabel.stringValue
            positionLabel.stringValue = "\(model.row + 1), \(model.column + 1)"
            return
        }
        if mediaView != nil {
            statusLabel.showBranchIcon(false)
            statusLabel.stringValue = prefixKeys.commandLine
                ?? (gitChangesTask == nil ? statusMessage : "Gitの変更を取得中…")
            statusLabel.toolTip = statusLabel.stringValue
            positionLabel.stringValue = ""
            return
        }
        if let gitView {
            let graph = gitView.graph
            let branch = graph?.branch.map { String($0.dropFirst("refs/heads/".count)) }
            let head = graph?.head.map { String($0.prefix(12)) }
            let command = gitView.keys.commandLine
            let message = statusMessage.isEmpty ? gitView.statusMessage : statusMessage
            // 一覧の選択モードと同じく、範囲の起点を置いている間はブランチの代わりに出す。
            // 件数は差分に含まれるコミットの数。端が起点か未コミット変更の行のときは1件の選択なので出さない。
            let rows = gitView.state.rangeRows.count
            let mode = gitView.state.rangeAnchor == nil ? nil : rows > 0 ? "範囲選択　\(rows)件のコミット" : "範囲選択"
            let showsBranch = command == nil && message.isEmpty && mode == nil && branch != nil
            var text = command ?? (message.isEmpty ? mode ?? branch ?? head ?? "" : message)
            if command == nil, message.isEmpty, gitView.autoFetchFailed { text += "　自動fetch失敗" }
            statusLabel.showBranchIcon(showsBranch)
            statusLabel.setSingleLineText(NSMutableAttributedString(string: text, attributes: [
                .foregroundColor: showsBranch ? PaneStyle.gitBranch : NSColor.secondaryLabelColor,
            ]))
            statusLabel.toolTip = text
            // 絞り込み中は位置の代わりに当たりの件数を出す(parliamentの欄の右端の件数)。
            positionLabel.stringValue = if let hits = gitView.state.filterHits {
                "一致 \(hits.count.formatted())件"
            } else {
                "\(gitView.index.map { $0 + 1 } ?? 0) / \(gitView.state.rows.count)"
            }
            return
        }
        let mode = state.isSelecting ? "選択モード　\(state.selectedPaths.count)件" : ""
        let hidden = state.showsHiddenFiles ? "" : "隠しファイルを非表示"
        let commandLine = if let jumpQuery, isActivePane {
            "s" + jumpQuery + (jumpHasNoMatches ? "　一致なし" : "")
        } else {
            prefixKeys.commandLine
        }
        let messageText = gitChangesTask == nil ? statusMessage : "Gitの変更を取得中…"
        let branch = mode.isEmpty && messageText.isEmpty && commandLine == nil ? gitStatus : nil
        let order = switch state.sortOrder {
        case .standard: ""
        case .oldestFirst: "更新日時の古い順"
        case .newestFirst: "更新日時の新しい順"
        }
        let showsBranchIcon = branch?.isDetachedHead == false
        statusLabel.showBranchIcon(showsBranchIcon)
        let text = commandLine ?? [branch?.branch ?? mode, hidden, messageText.isEmpty ? order : messageText]
            .filter { !$0.isEmpty }.joined(separator: "　")
        let message = NSMutableAttributedString(string: text.components(separatedBy: .newlines).joined(separator: " "))
        if let branch, showsBranchIcon {
            message.addAttribute(.foregroundColor, value: PaneStyle.gitBranch, range: NSRange(location: 0, length: branch.branch.utf16.count))
        } else if commandLine == nil && !mode.isEmpty {
            message.addAttributes([.foregroundColor: PaneStyle.mode, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)],
                                  range: NSRange(location: 0, length: mode.utf16.count))
        }
        statusLabel.setSingleLineText(message)
        positionLabel.stringValue = "\(state.cursorIndex.map { $0 + 1 } ?? 0) / \(state.entries.count)"
        statusLabel.toolTip = text.isEmpty ? nil : text
    }

    private func recordVisit() {
        if let path = state.takeVisitedPath() { visitedFolders.record(path) }
    }

    private var pathWithTrailingSlash: String { directoryPath.hasSuffix("/") ? directoryPath : directoryPath + "/" }

    private func beginQuickSwitch(_ picker: QuickSwitch) {
        holdsLastKey = true
        switch picker {
        case .visited: beginLocationEntry(.visited)
        case .gitRepositories: beginLocationEntry(.gitRepositories)
        case .recent: beginLocationEntry(.recent)
        case .editorHistory: beginLocationEntry(.editorHistory)
        case .descendants: beginLocationEntry(.descendants)
        }
    }

    private func beginLocationEntry(_ kind: LocationEntryKind, pathStart: PathEntryStart = .selectCurrentPath,
                                    changes: DescendantSearch.Snapshot? = nil,
                                    wiki: (link: EditorWikiLink, matches: EditorWikiLink.Matches, newTab: Bool)? = nil) {
        cancelExternalOpen()
        guard fileEditor == nil || kind != .path, state.inputMode == .navigation, !isOperating || isSyncing, !operations.isReplayingHistory,
              let window = view.window else { return }
        let executable = kind == .grep ? GrepSearch.executable(command: grepCommand, home: home) : nil
        if kind == .grep, executable == nil {
            setStatus("実行できるripgrepが見つかりません")
            return
        }
        cancelPendingKeys()
        // パスのクリックはキーの処理を通らない。入力を取り消したあとに、読みかけのファイルを分割して開かない。
        state.beginLocationEntry()
        if state.showsFile { cancelFileRead() }
        fileEditor?.rememberLocationScroll()
        historyReadTask?.cancel()
        historyReadTask = nil
        let directory = fileEditor?.displayURL.deletingLastPathComponent() ?? state.directory
        locationEntry = LocationEntry(kind: kind, directory: directory, descendants: changes,
                                      changes: changes.map(GitChangePreview.init),
                                      grepExecutable: executable, wiki: wiki)
        let appendsToCurrentPath = pathStart == .appendToCurrentPath
        if gitView != nil {
            gitViewTop?.constant = 40
            pathField.isHidden = false
        }
        pathField.setEditing(true)
        updateNavigationButtons()
        updateRowColors()
        switch kind {
        case .gitRepositories:
            pathField.stringValue = ""
            pathField.placeholderString = "リポジトリを絞り込む"
        case .visited:
            pathField.stringValue = ""
            pathField.placeholderString = "以前に開いたフォルダを絞り込む"
        case .recent:
            pathField.stringValue = ""
            pathField.placeholderString = "最近更新されたファイルを絞り込む"
        case .editorHistory:
            pathField.stringValue = ""
            pathField.placeholderString = "最近開いたファイルを絞り込む"
        case .grep:
            pathField.stringValue = ""
            pathField.placeholderString = "このフォルダの配下を全文検索"
        case .descendants:
            pathField.stringValue = ""
            // エディターの起点は非同期に決まる。空欄でプレースホルダーを変えると編集が終わるので、起点によらない文言にする。
            pathField.placeholderString = fileEditor != nil ? "ファイルとフォルダを絞り込む"
                : gitView != nil ? "Gitルートの配下を絞り込む" : "このフォルダの配下を絞り込む"
        case .gitChanges:
            pathField.stringValue = ""
            pathField.placeholderString = "Gitの変更を絞り込む"
        case .wikiLink:
            pathField.stringValue = ""
            pathField.placeholderString = "同じ名前のファイルを絞り込む"
        case .path:
            pathField.stringValue = pathStart == .empty ? "" : pathWithTrailingSlash
        }
        // 編集時の幅が確定してからフィールドエディタを作り、末尾へスクロールする。
        if appendsToCurrentPath { view.layoutSubtreeIfNeeded() }
        guard window.makeFirstResponder(pathField), let editor = pathField.currentEditor() else {
            closeLocationEntry()
            reload()
            return
        }
        if appendsToCurrentPath {
            movePathCaretToEnd(in: editor)
        } else {
            editor.selectAll(nil)
        }
        if kind == .gitRepositories { startRepositorySearch() }
        updateLocationCandidates(editor.string)
        if kind == .visited { refreshVisitedRoots() }
        if kind == .recent { startRecentFileSearch() }
        if kind == .descendants { startDescendantSearch() }
    }

    private func updateLocationCandidates(_ text: String) {
        guard let kind = locationEntry?.kind else { return }
        cancelLocationSubmit()
        locationEntry?.refusal = nil
        if kind == .gitRepositories {
            locationEntry?.queuedCommands.removeAll()
            locationEntry?.choseRepository = false
        }
        if kind == .grep { searchContents(text); return }
        if kind.usesDescendantSnapshot {
            descendantFilterTask?.cancel()
            descendantFilterTask = nil
            locationEntry?.filteredDescendantCount = nil
            locationEntry?.descendantSubmitMessage = nil
            showDescendantCandidates(matching: text)
            return
        }
        setStatus("")
        if kind == .path {
            locationEntry?.queuedCommands.removeAll()
            loadPathCompletions(for: text)
        } else {
            showListedCandidates(matching: text)
        }
    }

    private func loadPathCompletions(for text: String) {
        guard let directory = locationEntry?.directory else { return }
        guard !text.utf8.contains(0) else {
            locationEntry?.query = nil
            showPathCompletions(nil)
            return
        }
        let query = PathInput(text, directory: directory, home: home).completionQuery
        locationEntry?.query = query
        let key = query.parentKey
        if case .loaded(let folders) = locationEntry?.listings[key] {
            showPathCompletions(query.completions(from: folders))
            return
        }
        locationEntry?.listings[key] = .loading
        showPathCompletions(nil)
        guard pathReadsInFlight[key] == nil else { return }
        pathReadsInFlight[key] = Task { [weak self, fileSystem = state.fileSystem] in
            guard !Task.isCancelled else { return }
            let folders = await query.folders(in: fileSystem)
            guard let self, !Task.isCancelled else { return }
            pathReadsInFlight[key] = nil
            guard case .loading = locationEntry?.listings[key] else { return }
            locationEntry?.listings[key] = .loaded(folders)
            guard let latest = locationEntry?.query, latest.parentKey == key else { return }
            showPathCompletions(latest.completions(from: folders))
            let commands = locationEntry?.queuedCommands ?? []
            locationEntry?.queuedCommands.removeAll()
            guard let editor = pathField.currentEditor() as? NSTextView, editor === view.window?.firstResponder,
                  !editor.hasMarkedText() else { return }
            for command in commands { handleCompletionCommand(command, in: editor) }
        }
    }

    private func showPathCompletions(_ completions: PathCompletions?) {
        pathCompletions = completions
        pathCompletionList.show(completions?.candidates ?? [])
        cursorDidChange?()
    }

    private func refreshVisitedRoots() {
        guard let id = locationEntry?.id else { return }
        // 表示済みの候補を遅れて入れ替えない。期限後は次の絞り込みか次回の z で使う。
        let deadline = ContinuousClock.now + visitedRootRefreshLimit
        visitedRootTask = Task { [weak self, visitedFolders] in
            guard !Task.isCancelled else { return }
            guard await visitedFolders.refreshGitRoots(),
                  let self, !Task.isCancelled, locationEntry?.id == id, ContinuousClock.now < deadline,
                  locationSubmitTask == nil, let editor = pathField.currentEditor() as? NSTextView,
                  !editor.hasMarkedText() else { return }
            showListedCandidates(matching: editor.string)
        }
    }

    private func startRepositorySearch() {
        guard let id = locationEntry?.id else { return }
        let history = operations.gitViewHistory.paths
        let views = operations.openGitViews
        let current = fileEditor == nil ? gitView?.reader.worktreeRoot : nil
        locationEntry?.repositories = GitRepositories().ordered(history: history, views: views, excluding: current)
        // 遅いボリュームを待たず、1秒後には表示済みの候補だけでも操作できるようにする。
        repositoryDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, locationEntry?.id == id else { return }
            repositoryDeadline = nil
            locationEntry?.queuedCommands.removeAll()
            locationEntry?.queuedRepositorySubmit = nil
            setStatus("検索中…　開いているGitビューから選べます")
        }
        repositorySearchTask = Task { [weak self, operations, folders = visitedFolders.folders] in
            guard !Task.isCancelled else { return }
            let results = await operations.scanRepositories(in: folders)
            guard let self, !Task.isCancelled, locationEntry?.id == id,
                  let editor = pathField.currentEditor() as? NSTextView else { return }
            repositorySearchTask = nil
            repositoryDeadline?.cancel()
            repositoryDeadline = nil
            locationEntry?.repositories = results.ordered(history: history, views: views, excluding: current)
            let commands = locationEntry?.queuedCommands ?? []
            let query = locationEntry?.queuedRepositorySubmit
            locationEntry?.queuedCommands.removeAll()
            locationEntry?.queuedRepositorySubmit = nil
            showListedCandidates(matching: editor.string)
            guard editor === view.window?.firstResponder, !editor.hasMarkedText() else { return }
            for command in commands { moveCandidateSelection(command, in: editor) }
            if let query, query.utf8.elementsEqual(editor.string.utf8) { submitRepository(matching: query) }
        }
    }

    private func submitRepository(matching query: String) {
        guard let entry = locationEntry, let repositories = entry.repositories else { return }
        let path = pathCompletionList.selectedPath
        // 直前のタブを閉じていたら、開いている別のタブを先頭として確定しない。
        let previous = operations.gitViewHistory.paths.first { $0 != gitView?.reader.root.path || fileEditor != nil }
        let isPrevious = query.isEmpty && path?.utf8.elementsEqual((previous ?? "").utf8) == true
        if repositoryDeadline != nil, !entry.queuedCommands.isEmpty || (!entry.choseRepository && !isPrevious) {
            locationEntry?.queuedRepositorySubmit = query
            return
        }
        guard let path else { return }
        locationEntry?.choseRepository = true
        locationSubmitTask = Task { [weak self] in
            do {
                let reader = try await repositories.open(path)
                guard let self, canApplyLocationSubmit(query) else { return }
                closeLocationEntry()
                if gitView == nil { reload() }
                workspace?.openGitView?(reader, true)
            } catch {
                guard let self, canApplyLocationSubmit(query) else { return }
                setStatus((error as? GitViewError)?.status ?? "Gitビューを開けません")
            }
        }
    }

    private func startRecentFileSearch() {
        guard let id = locationEntry?.id else { return }
        let cutoff = RecentFile.cutoff(at: Date())
        recentFileSearchTask = Task { [weak self, recentFileSearch, home] in
            guard !Task.isCancelled else { return }
            let files = await recentFileSearch.search(in: home, since: cutoff)
            guard !Task.isCancelled else { return }
            let results = await FileIO.run { RecentFile.searchResults(files, in: home.path, since: cutoff) }
            guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
            recentFileSearchTask = nil
            locationEntry?.recentFiles = results
            showListedCandidates(matching: pathField.currentEditor()?.string ?? pathField.stringValue)
        }
    }

    private func searchContents(_ query: String) {
        grepTask?.cancel()
        guard let entry = locationEntry, let executable = entry.grepExecutable else { return }
        locationEntry?.hasCurrentGrepResult = false
        guard !query.isEmpty else {
            locationEntry?.grepResult = nil
            pathCompletionList.show([])
            cursorDidChange?()
            setStatus("")
            return
        }
        setStatus("検索中…")
        grepTask = Task { [weak self, hidden = state.showsHiddenFiles, directory = entry.directory, id = entry.id] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            let updates = GrepSearch().search(query, in: directory, executable: executable, hidden: hidden)
            for await update in updates {
                guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
                let selected = selectedGrepMatch
                let row = selected.flatMap { previous in
                    update.matches.firstIndex {
                        $0.line == previous.line && $0.candidate.path.utf8.elementsEqual(previous.candidate.path.utf8)
                    }
                }
                locationEntry?.grepResult = update
                locationEntry?.hasCurrentGrepResult = true
                pathCompletionList.show(update.matches.map(\.candidate), areDirectories: false, gitDirectory: directory)
                if !update.matches.isEmpty { pathCompletionList.select(row ?? 0) }
                showGrepStatus()
                cursorDidChange?()
            }
        }
    }

    private func showGrepStatus() {
        let status = locationEntry?.grepResult?.status ?? ""
        setStatus(locationEntry?.refusal.map { $0 + "　" + status } ?? status)
    }

    private func cancelLocationSearch() {
        visitedRootTask?.cancel()
        visitedRootTask = nil
        grepTask?.cancel()
        grepTask = nil
        recentFileSearchTask?.cancel()
        recentFileSearchTask = nil
        repositorySearchTask?.cancel()
        repositorySearchTask = nil
        repositoryDeadline?.cancel()
        repositoryDeadline = nil
        locationGitStatusTask?.cancel()
        locationGitStatusTask = nil
        descendantSearchTask?.cancel()
        descendantSearchTask = nil
        descendantFilterTask?.cancel()
        descendantFilterTask = nil
    }

    /// エディターでは編集中のファイルの作業ツリー、Gitビューでは選んだ行のworktreeのルートから探す。
    private func startDescendantSearch() {
        guard let id = locationEntry?.id else { return }
        if let file = fileEditor?.displayURL {
            descendantSearchTask = Task { [weak self] in
                let root = await GitWorktree.searchRoot(for: file)
                guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
                if let root { locationEntry?.directory = root }
                enumerateDescendants()
            }
        } else if let gitView {
            // グラフが届くまでは、Gitビューを開いた作業ツリーから探す。
            let source = gitView.worktreeSource ?? .row
            guard let reader = gitView.diffReader else {
                closeLocationEntry()
                setStatus("このworktreeを開けません")
                return
            }
            descendantSearchTask = Task { [weak self] in
                let result = await reader.withWorktree(source) { $0 }
                guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
                guard case .success(let reader) = result else {
                    closeLocationEntry()
                    showUnavailableWorktree(source)
                    return
                }
                locationEntry?.directory = reader.root
                locationEntry?.worktree = (reader, source)
                enumerateDescendants()
            }
        } else {
            enumerateDescendants()
        }
    }

    private func showPaneGitStatusInCandidates() {
        pathCompletionList.setGitStatus(gitStatus, ambiguousPaths: state.ambiguousPaths)
    }

    private func enumerateDescendants() {
        guard let entry = locationEntry else { return }
        // Gitビューのペインには一覧の状態取得がない。エディターでは起点が一覧のフォルダと異なり得る。
        if gitView != nil || !entry.directory.path.utf8.elementsEqual(state.directory.path.utf8) {
            usesLocationGitStatus = true
            pathCompletionList.setGitStatus(nil, ambiguousPaths: [])
            locationGitStatusTask = Task { [weak self, gitStatusLoader, id = entry.id, directory = entry.directory] in
                let status = await gitStatusLoader.load(in: directory, after: .now)
                guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
                pathCompletionList.setGitStatus(status, ambiguousPaths: [])
            }
        }
        let enumeration = descendantSearch.start(in: entry.directory, fileSystem: state.fileSystem)
        locationEntry?.descendantEnumeration = enumeration
        descendantSearchTask = Task { [weak self, id = entry.id] in
            for await snapshot in enumeration.updates {
                guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
                if let previous = locationEntry?.descendants, previous.generation != snapshot.generation {
                    // Gitが失敗して列挙し直すときは、前の候補を選べないようにする。
                    descendantFilterTask?.cancel()
                    descendantFilterTask = nil
                    locationEntry?.filteredDescendantCount = nil
                }
                locationEntry?.descendants = snapshot
                showDescendantCandidates(matching: pathField.currentEditor()?.string ?? pathField.stringValue)
            }
        }
    }

    private func showDescendantCandidates(matching query: String) {
        updateDescendantStatus()
        guard descendantFilterTask == nil, let entry = locationEntry, let snapshot = entry.descendants else { return }
        // gs の印は作業ツリー全体から取得済み。ペインの配下だけの印で上書きしない。
        let gitDirectory = entry.kind == .descendants ? entry.directory : nil
        descendantFilterTask = Task { [weak self, id = entry.id] in
            let candidates = await snapshot.candidates(matching: query)
            guard let self, !Task.isCancelled, locationEntry?.id == id else { return }
            descendantFilterTask = nil
            let selected = locationEntry?.filteredDescendantCount != nil ? pathCompletionList.selectedPath : nil
            pathCompletionList.show(candidates, lineBreakMode: .byTruncatingHead, gitDirectory: gitDirectory)
            if !candidates.isEmpty {
                let row = selected.flatMap { path in candidates.firstIndex { $0.path.utf8.elementsEqual(path.utf8) } }
                pathCompletionList.select(row ?? 0)
                if locationEntry?.descendantSubmitMessage != nil {
                    locationEntry?.descendantSubmitMessage = nil
                    updateDescendantStatus()
                }
            }
            locationEntry?.filteredDescendantCount = snapshot.count
            cursorDidChange?()
            // 同じ入力なら処理中の結果も表示し、列挙が進んでいれば最新の候補を続けて照合する。
            if locationEntry?.descendants?.id != snapshot.id { showDescendantCandidates(matching: query) }
        }
    }

    private func updateDescendantStatus() {
        let snapshot = locationEntry?.descendants
        let progress = "\(snapshot?.count ?? 0) 件"
        let status = switch snapshot?.status ?? .enumerating {
        case .enumerating: "列挙中…　" + progress
        case .finished: progress
        case .capacityLimit: "上限で打ち切り　" + progress
        case .timeLimit: "時間上限で打ち切り　" + progress
        }
        let message = locationEntry?.refusal ?? locationEntry?.descendantSubmitMessage
        setStatus(message.map { $0 + "　" + status } ?? status)
    }

    private func showListedCandidates(matching query: String) {
        guard let entry = locationEntry else { return }
        var selectedRow = 0
        switch entry.kind {
        case .path, .descendants, .gitChanges, .grep: return
        case .gitRepositories:
            var candidates = entry.repositories?.candidates(matching: query, home: home.path) ?? []
            // 探索中に選んだ行は、同じ作業ツリーが別名で履歴にあっても残す。
            if entry.choseRepository, let chosen = pathCompletionList.selectedCandidate, let list = entry.repositories {
                if let index = candidates.firstIndex(where: { list.sameRoot($0.path, chosen.path) }) {
                    candidates[index] = chosen
                    selectedRow = index
                } else {
                    if candidates.count == 50 { candidates.removeLast() }
                    candidates.append(chosen)
                    selectedRow = candidates.count - 1
                }
            }
            pathCompletionList.show(candidates, fileNameFirst: true)
            var messages: [String] = []
            if repositorySearchTask != nil { messages.append("検索中…") }
            else if candidates.isEmpty { messages.append("一致するリポジトリがありません") }
            if let parent = entry.repositories?.unreadableParents.first {
                messages.append("親フォルダを読めません: \(displayPath(parent.path, home: home.path))")
            }
            setStatus(messages.joined(separator: "　"))
        case .visited:
            let candidates = visitedFolders.candidates(matching: query, excluding: entry.directory.path, home: home.path)
            pathCompletionList.show(candidates, lineBreakMode: .byTruncatingHead)
        case .editorHistory:
            let candidates = operations.editorHistory.candidates(matching: query, home: home.path)
            pathCompletionList.show(candidates, areDirectories: false, fileNameFirst: true)
            setStatus(operations.editorHistory.paths.isEmpty ? "最近開いたファイルがありません" : "")
        case .recent:
            guard let files = entry.recentFiles else {
                setStatus("検索中…")
                pathCompletionList.show([])
                cursorDidChange?()
                return
            }
            let candidates = RecentFile.candidates(matching: query, in: files, home: home.path)
            pathCompletionList.show(candidates, areDirectories: false, fileNameFirst: true)
            setStatus(files.isEmpty ? "最近更新されたファイルが見つかりません" : "")
        case .wikiLink:
            guard let wiki = entry.wiki else { return }
            pathCompletionList.show(wiki.matches.candidates(matching: query), areDirectories: false, lineBreakMode: .byTruncatingHead)
            setStatus("\(wiki.link.path) に当たるファイルが \(wiki.matches.count) 件あります")
        }
        if pathCompletionList.numberOfCandidates > 0 { pathCompletionList.select(selectedRow) }
        cursorDidChange?()
    }

    private func handleLocationCommand(_ command: Selector, in editor: NSTextView) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)): submitLocation(editor.string, inRightPane: false)
        case #selector(NSResponder.cancelOperation(_:)):
            closeLocationEntry()
            reload()
        case #selector(NSResponder.insertTab(_:)): handleCompletionCommand(.tab, in: editor)
        case #selector(NSResponder.moveDown(_:)): handleCompletionCommand(.next, in: editor)
        case #selector(NSResponder.moveUp(_:)): handleCompletionCommand(.previous, in: editor)
        default: return false
        }
        return true
    }

    private func submitLocation(_ text: String, inRightPane: Bool) {
        guard let kind = locationEntry?.kind, locationSubmitTask == nil else { return }
        if kind == .gitRepositories {
            if inRightPane {
                cancelLocationSubmit()
                setStatus("Gitビューは分割できません")
            } else {
                submitRepository(matching: text)
            }
            return
        }
        locationEntry?.opensRightPane = inRightPane
        locationEntry?.refusal = nil
        if kind == .path { submitPath(text) } else { submitListedLocation(matching: text) }
    }

    /// 候補の入力中の ⌘Enter・Ctrl+Enter。Enterと同じ行き先を右の新しいペインに開く。IMEの変換中は受けない。
    func submitLocationInRightPane() -> Bool {
        guard locationEntry != nil, let editor = pathField.currentEditor() as? NSTextView,
              editor === view.window?.firstResponder, !editor.hasMarkedText() else { return false }
        submitLocation(editor.string, inRightPane: true)
        return true
    }

    private func handleCompletionCommand(_ command: PathCompletionCommand, in editor: NSTextView) {
        if locationEntry?.kind != .path {
            if command != .tab { moveCandidateSelection(command, in: editor) }
            return
        }
        guard let pathCompletions else {
            if locationEntry?.query != nil { locationEntry?.queuedCommands.append(command) }
            return
        }
        switch command {
        case .tab:
            switch pathCompletions.tab(selectedRow: pathCompletionList.selectedRow) {
            case .replace(let text):
                replacePathText(text, in: editor)
                updateLocationCandidates(text)
            case .selectFirst: selectLocationCandidate(0, in: editor)
            case nil: break
            }
        case .next, .previous:
            moveCandidateSelection(command, in: editor)
        }
    }

    private func moveCandidateSelection(_ command: PathCompletionCommand, in editor: NSTextView) {
        let count = pathCompletionList.numberOfCandidates
        if locationEntry?.kind == .gitRepositories, repositoryDeadline != nil, locationEntry?.choseRepository == false {
            cancelLocationSubmit()
            locationEntry?.queuedCommands.append(command)
            return
        }
        guard count > 0 else { return }
        let step = command == .next ? 1 : -1
        let row = pathCompletionList.selectedRow ?? (step > 0 ? -1 : 0)
        selectLocationCandidate((row + step + count) % count, in: editor)
    }

    private func selectLocationCandidate(_ row: Int, in editor: NSTextView) {
        visitedRootTask?.cancel()
        if locationEntry?.kind == .gitRepositories {
            locationEntry?.choseRepository = true
            locationEntry?.queuedCommands.removeAll()
        }
        cancelLocationSubmit()
        let wasRefused = locationEntry?.refusal != nil
        locationEntry?.refusal = nil
        if locationEntry?.kind.usesDescendantSnapshot == true {
            locationEntry?.descendantSubmitMessage = nil
            updateDescendantStatus()
        }
        else if locationEntry?.kind == .grep, wasRefused { showGrepStatus() }
        else if locationEntry?.kind != .grep { setStatus("") }
        if let pathCompletions { replacePathText(pathCompletions.text(for: row), in: editor) }
        pathCompletionList.select(row)
        cursorDidChange?()
    }

    private func replacePathText(_ text: String, in editor: NSTextView) {
        editor.string = text
        movePathCaretToEnd(in: editor)
    }

    private func movePathCaretToEnd(in editor: NSText) {
        editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
        editor.scrollRangeToVisible(editor.selectedRange)
    }

    private func submitPath(_ text: String, selectedPath: String? = nil, requiresFile: Bool = false, grepOffset: Int? = nil) {
        guard let entry = locationEntry, locationSubmitTask == nil else { return }
        locationEntry?.queuedCommands.removeAll()
        let input = PathInput(selectedPath ?? text, directory: entry.directory, home: home)
        let edit = entry.kind == .editorHistory
        // エディターとGitビューで選んだファイルは、一覧を経ずにエディターで開く。
        let opensEditor = entry.wiki != nil || opensLocationElsewhere || entry.opensRightPane && (edit || grepOffset != nil)
        // 右に一覧を開くときも、別名で編集中のファイルなら分割せずに既存のエディターへ移る。
        let findsEditor = opensEditor || edit || entry.opensRightPane
        let readsFile = opensEditor || entry.opensRightPane && operations.hasOpenEditor
        let pull = (generation: operations.pullGeneration, running: operations.pulling != nil)
        if edit, let selectedPath {
            guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中は開けません"); return }
            // ディスクから消えていても、開いたままの未保存の本文に戻れるようにする。
            if focusOpenEditor?(URL(filePath: selectedPath, directoryHint: .notDirectory), nil) != nil { return }
        }
        locationSubmitTask = Task { [weak self, fileSystem = state.fileSystem] in
            guard !Task.isCancelled else { return }
            let destination = await input.destination(in: fileSystem)
            var missing = false
            if edit, destination == nil, let selectedPath {
                // 移動先が取得できないだけでは、権限や一時的なI/Oエラーと区別できない。
                missing = await FileIO.run {
                    var info = stat()
                    return lstat(selectedPath, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
                }
            }
            // 別名で編集中なら、空のタブやペインを作る前に既存のエディターを探す。
            var found: EditorFile?, gitPath: String?, unavailable = false
            if let reader = entry.worktree?.reader {
                if case .file(let url) = destination { gitPath = reader.path(of: url) }
                let result = await FileIO.run { [gitPath] in
                    Result<EditorFile?, Error> {
                        try reader.checkTarget()
                        guard let gitPath else { return nil }
                        do { return try reader.readEditorFile(path: gitPath) }
                        catch GitViewError.noWorktree { throw GitViewError.noWorktree }
                        catch { return nil }
                    }
                }
                switch result {
                case .success(let file): found = file
                case .failure: unavailable = true
                }
            }
            // 候補を選ぶ間に、Vaultの外へのシンボリックリンクへ替わっていれば読まない。
            var changedWiki: EditorWikiLink?
            if let wiki = entry.wiki, let selectedPath,
               await !wiki.matches.stillContains(URL(filePath: selectedPath, directoryHint: .notDirectory)) { changedWiki = wiki.link }
            if entry.worktree == nil, changedWiki == nil, readsFile, case .file(let url) = destination, !Task.isCancelled {
                found = await FileIO.run { try? fileSystem.readEditorFile(url) }
            }
            var line: Int?
            if let wiki = entry.wiki, changedWiki == nil {
                line = wiki.matches.line
                if line == nil { line = await self?.headingLine(of: wiki.link, at: destination, file: found) }
            }
            guard let self, canApplyLocationSubmit(text) else { return }
            if let changedWiki {
                reportLocationRefusal(Self.changedWikiLink(changedWiki))
                return
            }
            if unavailable, let source = entry.worktree?.source {
                closeLocationEntry()
                showUnavailableWorktree(source)
                return
            }
            let file = opensEditor ? found : nil
            if requiresFile {
                guard case .file = destination else {
                    if missing, let selectedPath {
                        operations.editorHistory.remove(selectedPath)
                        showListedCandidates(matching: text)
                    }
                    setStatus(edit && !missing ? "このファイルはエディターで開けません" : "ファイルが見つかりません")
                    return
                }
            }
            guard let destination else {
                setStatus("フォルダが見つかりません")
                return
            }
            // pullをまたいで読んだ本文は、作業ツリーの今の内容と違うことがある。
            if file != nil, pull.running || operations.pulling != nil || pull.generation != operations.pullGeneration {
                reportLocationRefusal(operations.pulling != nil ? "\(operations.treeOperation)中は開けません"
                    : "\(operations.treeOperation)と重なったため開けません")
                return
            }
            if entry.wiki?.newTab == true, !entry.opensRightPane {
                closeLocationEntry()
                if gitView == nil { reload() }
                openPreviewTab(destination, file: file, line: line)
                return
            }
            if findsEditor, case .file(let url) = destination, let existing = focusOpenEditor?(url, found) {
                if let file, let gitPath { existing.refreshGitEditor(file, path: gitPath) }
                moveCursor(in: existing.fileEditor, toFileOffset: grepOffset)
                if let line { existing.fileEditor?.go(toLine: line, recordingJump: true) }
                return
            }
            guard canOpenLocationTarget() else { return }
            // 保存済みのエディターは同じペインで切り替える。未保存の本文は残して新しいタブに開く。
            if let file, let editor = fileEditor, !entry.opensRightPane, !editorDirty, !savingEditor {
                closeLocationEntry()
                fileJumps.leave(.init(file: openedFile(in: editor), place: editor.model.departure))
                let opened = replaceEditor(with: file)
                if let line { opened.go(toLine: line, recordingJump: false) }
                return
            }
            // 表示を終える前に控える。全文検索で開いた編集画面も、閉じると表示の開き元へ戻る。
            let closesWithFile = mediaView != nil && closesWithFile
            let target = openLocationTarget(for: entry)
            if target === self, entry.wiki != nil {
                open(destination, edit: true, line: line)
                return
            }
            if let file {
                let opened = target?.replaceEditor(with: file, gitPath: gitPath)
                moveCursor(in: opened, toFileOffset: grepOffset)
                if let line { opened?.go(toLine: line, recordingJump: false) }
                target?.closesWithFile = true
                return
            }
            if target !== self || edit {
                target?.open(destination, edit: edit)
                return
            }
            let request = state.navigate(to: destination)
            render()
            load(request)
            if let grepOffset, case .file(let url) = destination {
                cancelFileRead()
                fileRead = Task { [weak self, readTask] in
                    await readTask?.value
                    guard let self, !Task.isCancelled, isActivePane, !isClosed, state.inputMode == .navigation,
                          state.cursorPath == url.path else { return }
                    openEditor(url, grepOffset: grepOffset, closesWithFile: closesWithFile)
                }
            }
        }
    }

    // 編集中の本文やグラフの選択を残すため、選んだフォルダを同じペインでは開かない。
    private var opensLocationElsewhere: Bool { gitView != nil || fileEditor != nil }

    /// 右に分割できないときは理由を示し、入力欄を残す。
    private func canOpenLocationTarget() -> Bool {
        guard locationEntry?.opensRightPane == true, let reason = workspace?.splitRefusal(.columns, openingItem: true) else { return true }
        reportLocationRefusal(reason)
        return false
    }

    private func reportLocationRefusal(_ reason: String) {
        // 列挙や検索が続いても、件数の更新で理由を消さない。
        locationEntry?.refusal = reason
        if locationEntry?.kind.usesDescendantSnapshot == true { updateDescendantStatus() }
        else if locationEntry?.kind == .grep { showGrepStatus() }
        else { setStatus(reason) }
    }

    /// 入力欄を閉じ、確定した移動先を開くペインを返す。移動先を確かめたあとにだけタブやペインを作る。
    private func openLocationTarget(for entry: LocationEntry) -> PaneController? {
        closeLocationEntry()
        guard entry.opensRightPane || opensLocationElsewhere else {
            // 履歴から編集画面で開くファイルは、`open` が表示を替える。先に終えると、閉じたあとの戻り先を失う。
            if mediaView != nil, entry.kind != .editorHistory { endMediaView() }
            return self
        }
        // 候補の入力中は、編集中のファイルの背後の一覧も再読み込みを保留している。
        if gitView == nil { reload() }
        return entry.opensRightPane ? workspace?.openSplitPane(.columns) : workspace?.openListingTab?()
    }

    private func submitListedLocation(matching text: String) {
        guard locationSubmitTask == nil, let entry = locationEntry else { return }
        if entry.kind == .grep {
            guard entry.hasCurrentGrepResult else {
                setStatus(text.isEmpty ? "検索語を入力してください" : "検索中です")
                return
            }
            guard let match = selectedGrepMatch else {
                setStatus("一致する行がありません　" + (entry.grepResult?.status ?? ""))
                return
            }
            submitPath(text, selectedPath: match.candidate.path, requiresFile: true, grepOffset: match.offset)
            return
        }
        if entry.kind.usesDescendantSnapshot {
            submitDescendantLocation(matching: text, in: entry)
            return
        }
        if entry.kind == .recent, entry.recentFiles == nil { return }
        guard let path = pathCompletionList.selectedPath else {
            setStatus(entry.kind == .visited ? "一致するフォルダがありません" : "一致するファイルがありません")
            return
        }
        if entry.kind == .recent || entry.kind == .editorHistory || entry.kind == .wikiLink {
            submitPath(text, selectedPath: path, requiresFile: true)
            return
        }
        visitedRootTask?.cancel()
        let request = state.readVisitedFolder(at: path)
        let started = ContinuousClock.now
        locationSubmitTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let listing = await request.loadIfPresentInBackground()
            guard let self, canApplyLocationSubmit(text) else { return }
            guard let listing else {
                visitedFolders.remove(path)
                showListedCandidates(matching: text)
                setStatus("フォルダが見つかりません")
                return
            }
            guard canOpenLocationTarget(), let entry = locationEntry, let target = openLocationTarget(for: entry) else { return }
            target.readTask?.cancel()
            target.readTask = nil
            target.state.navigate(using: request, listing: listing)
            target.recordVisit()
            target.fileIcons.invalidate()
            target.render()
            target.refreshGitStatus(after: started)
            if target.pendingOperationReload != nil { target.reload() }
        }
    }

    private func submitDescendantLocation(matching text: String, in entry: LocationEntry) {
        guard let captured = entry.descendantEnumeration?.snapshot() ?? entry.descendants else {
            // 起点を調べている間も、列挙を始めた直後のEnterと同じに扱う。
            reportNoDescendantMatch(status: .enumerating)
            return
        }
        if entry.descendants?.generation == captured.generation, let count = entry.filteredDescendantCount {
            if let path = pathCompletionList.selectedPath {
                submitPath(text, selectedPath: path)
                return
            }
            if count == captured.count {
                reportNoDescendantMatch(status: captured.status)
                return
            }
        }
        guard captured.count > 0 else {
            reportNoDescendantMatch(status: captured.status)
            return
        }
        // 同じ項目が表示用にすでに並んでいれば、その並び順を使う。
        let snapshot = entry.descendants.flatMap {
            $0.generation == captured.generation && $0.count == captured.count ? $0 : nil
        } ?? captured
        let status = captured.status
        locationSubmitTask = Task { [weak self] in
            let candidate = await snapshot.candidates(matching: text).first
            guard let self, canApplyLocationSubmit(text) else { return }
            if let candidate { submitPath(text, selectedPath: candidate.path) }
            else { reportNoDescendantMatch(status: status) }
        }
    }

    private func reportNoDescendantMatch(status: DescendantSearch.Status) {
        locationEntry?.descendantSubmitMessage = status == .enumerating ? "Enter 時点の一致 0 件" : "一致する項目がありません"
        updateDescendantStatus()
    }

    private func canApplyLocationSubmit(_ text: String) -> Bool {
        guard !Task.isCancelled else { return false }
        locationSubmitTask = nil
        guard let editor = pathField.currentEditor() as? NSTextView, editor === view.window?.firstResponder else { return false }
        return !editor.hasMarkedText() && editor.string.utf8.elementsEqual(text.utf8)
    }

    private func cancelLocationSubmit() {
        locationEntry?.queuedRepositorySubmit = nil
        locationSubmitTask?.cancel()
        locationSubmitTask = nil
    }

    private func closeLocationEntry(restoringFocus: Bool = true) {
        locationEntry = nil
        cancelLocationSubmit()
        cancelLocationSearch()
        if usesLocationGitStatus {
            usesLocationGitStatus = false
            showPaneGitStatusInCandidates()
        }
        state.inputMode = .navigation
        pathField.abortEditing()
        pathField.setEditing(false)
        pathField.placeholderString = nil
        if gitView != nil {
            pathField.isHidden = fileEditor == nil
            gitViewTop?.constant = 0
        }
        updatePath()
        updateRowColors()
        showPathCompletions(nil)
        setStatus("")
        if restoringFocus { view.window?.makeFirstResponder(preferredResponder) }
        fileEditor?.finishLocationScroll(restoring: restoringFocus)
    }

    private func beginGitFilter(search direction: SearchDirection? = nil) {
        guard let gitView else { return }
        let field = NSTextField()
        if let direction {
            gitView.beginTreeSearch()
            let target = gitView.state.outline == .shown ? "見出し" : "ファイルツリー"
            field.placeholderString = direction == .forward ? "/ \(target)を下へ検索" : "? \(target)を上へ検索"
            field.setAccessibilityLabel("\(target)を検索")
        } else {
            field.placeholderString = "件名・作者・hashで絞り込む"
            field.setAccessibilityLabel("コミットグラフを絞り込む")
            field.stringValue = gitView.state.filterQuery
        }
        treeSearchDirection = direction
        field.usesSingleLineMode = true
        field.delegate = self
        gitFilterField = field
        footer.insertArrangedSubview(field, at: 0)
        field.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        holdsLastKey = true
        guard view.window?.makeFirstResponder(field) == true else { return closeGitFilter() }
        field.currentEditor()?.selectAll(nil)
    }

    /// 検索は未確定の移動を取り消す。コミットの絞り込みは語を残す。
    private func closeGitFilter(restoringFocus: Bool = true) {
        guard let field = gitFilterField else { return }
        gitFilterField = nil
        if treeSearchDirection != nil {
            gitView?.cancelTreeSearch()
            treeSearchDirection = nil
        }
        field.abortEditing()
        field.removeFromSuperview()
        if restoringFocus, isActivePane { view.window?.makeFirstResponder(preferredResponder) }
    }

    /// 絞り込みの欄のEnter・Esc。IMEの変換中は呼ばれない。
    private func handleGitFilterCommand(_ selector: Selector, in textView: NSTextView, refs: Bool) -> Bool {
        guard let gitView else { return false }
        let commands = [#selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertNewline(_:))]
        // 長押しの続きは受けるだけにする。Escの長押しで語を消したあと欄まで閉じない(parliamentと同じ)。
        if commands.contains(selector), NSApp.currentEvent.map({ $0.type == .keyDown && $0.isARepeat }) == true {
            return true
        }
        if refs { return handleGitRefsFilterCommand(selector, in: textView, gitView: gitView) }
        if let direction = treeSearchDirection {
            guard commands.contains(selector) else { return false }
            clearGitFilterMessage()
            if selector == #selector(NSResponder.insertNewline(_:)),
               !gitView.searchTree(textView.string, direction: direction, commit: true) {
                setGitFilterMessage(gitView.noSearchMatch)
            }
            closeGitFilter()
            updateStatus()
            return true
        }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            clearGitFilterMessage()
            // 語があれば消すだけ、空なら欄を閉じてグラフへ戻る。
            if textView.string.isEmpty {
                closeGitFilter()
            } else {
                textView.string = ""
                gitView.setFilter("")
            }
        case #selector(NSResponder.insertNewline(_:)):
            gitView.setFilter(textView.string)
            clearGitFilterMessage()
            switch gitView.submitFilter() {
            case .selected: closeGitFilter()
            case .none: break
            case .missingHash(let hash): setGitFilterMessage("読み込んだコミットに \(hash) はありません")
            case .ambiguousHash(let hash): setGitFilterMessage("\(hash) は複数のコミットに当たります")
            }
            // hashで開くと語を消す。欄を開いたままのときも合わせる。
            if gitFilterField != nil, textView.string != gitView.state.filterQuery {
                textView.string = gitView.state.filterQuery
            }
        default: return false
        }
        updateStatus()
        return true
    }

    /// ブランチとタグの入力欄は常設し、確定したらGitビューへフォーカスを戻す。
    private func handleGitRefsFilterCommand(_ selector: Selector, in textView: NSTextView, gitView: GitView) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            clearGitFilterMessage()
            if textView.string.isEmpty {
                view.window?.makeFirstResponder(gitView)
            } else {
                textView.string = ""
                gitView.setRefsFilter("")
            }
        case #selector(NSResponder.insertNewline(_:)):
            gitView.setRefsFilter(textView.string)
            clearGitFilterMessage()
            gitRefsSubmit += 1
            // 欄を開いたあとにウィンドウを狭めると、一覧は隠れている。
            guard gitView.refsAvailable else {
                setGitFilterMessage(Self.narrowRefsMessage)
                break
            }
            let submit = gitRefsSubmit
            Task { [weak self, weak gitView] in
                guard let gitView, let result = await gitView.firstRef() else { return }
                // 待つ間に欄を閉じたり、語を替えたり、ほかのEnterを打ったりしていれば、選ばない。
                guard let self, self.gitView === gitView, gitRefsSubmit == submit else { return }
                // 変換中の字は変更の知らせが来ないので、ここでも確かめる。
                guard let input = gitView.refsField.currentEditor() as? NSTextView, !input.hasMarkedText(),
                      !gitView.refsField.isHidden else { return }
                switch result {
                case .row(let hash, let ref):
                    // 行のクリックと同じく、そのブランチ・タグを固定する。固定中のものなら外す。
                    if gitView.selectCommit(hash, pin: .branch(ref)) {
                        view.window?.makeFirstResponder(gitView)
                    } else {
                        setGitFilterMessage(GitView.outsideMessage)
                    }
                case .none: setGitFilterMessage("当たるブランチ・タグがありません")
                case .failed: setGitFilterMessage("ブランチとタグの一覧を読み取れません")
                }
                updateStatus()
            }
        default: return false
        }
        updateStatus()
        return true
    }

    private func setGitFilterMessage(_ message: String) {
        gitFilterMessage = message
        setStatus(message)
    }

    /// 絞り込みの断りがまだ出ていれば消す。ほかの知らせは消さない。
    private func clearGitFilterMessage() {
        if let message = gitFilterMessage, statusMessage == message { statusMessage = "" }
        gitFilterMessage = nil
    }

    private func beginSearch(direction: SearchDirection) {
        updateNavigationButtons()
        let field = NSTextField()
        let target = fileEditor == nil ? "名前" : "本文"
        field.placeholderString = (direction == .backward ? "? " : "") + target + "を検索"
        field.setAccessibilityLabel(target + (direction == .backward ? "を逆方向に検索" : "を検索"))
        field.usesSingleLineMode = true
        field.delegate = self
        searchField = field
        if fileEditor == nil { highlightedNameQuery = "" }
        footer.insertArrangedSubview(field, at: 0)
        field.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        if let fileEditor { editorSearchMenu = EditorSearchCompletionMenu(in: view, above: field, editor: fileEditor) }
        if view.window?.makeFirstResponder(field) != true { finishSearch(committing: nil) }
        updateRowColors()
    }

    func controlTextDidChange(_ notification: Notification) {
        if locationEntry != nil, notification.object as? NSTextField === pathField {
            updateLocationCandidates(pathField.currentEditor()?.string ?? pathField.stringValue)
            return
        }
        if let field = notification.object as? NSTextField, let gitView,
           field === gitFilterField || field === gitView.refsField {
            let input = field.currentEditor() as? NSTextView
            gitRefsSubmit += 1
            guard input?.hasMarkedText() != true else { return }
            let query = input?.string ?? field.stringValue
            clearGitFilterMessage()
            if field === gitView.refsField {
                gitView.setRefsFilter(query)
            } else if let direction = treeSearchDirection {
                if !gitView.searchTree(query, direction: direction, commit: false) {
                    setGitFilterMessage(gitView.noSearchMatch)
                }
            } else {
                gitView.setFilter(query)
            }
            updateStatus()
            return
        }
        guard let field = searchField, notification.object as? NSTextField === field else { return }
        if let editor = fileEditor {
            editorSearchMenu?.dismiss()
            let input = field.currentEditor() as? NSTextView
            if input?.hasMarkedText() != true { editor.previewSearch(input?.string ?? field.stringValue) }
            return
        }
        let query = field.currentEditor()?.string ?? field.stringValue
        let matched = state.updateSearch(query)
        highlightedNameQuery = query
        setStatus(matched ? "" : "一致する項目がありません")
        showCursor()
    }

    private func finishSearch(committing query: String?) {
        guard let field = searchField else { return }
        searchField = nil
        if let editor = fileEditor {
            editorSearchMenu?.close()
            editorSearchMenu = nil
            field.abortEditing()
            field.removeFromSuperview()
            editor.finishSearch(query)
            if isActivePane { view.window?.makeFirstResponder(editor.textView) }
            updateStatus()
            return
        }
        let matched = query.map { state.updateSearch($0) } ?? true
        state.finishSearch(committing: query)
        updateNavigationButtons()
        highlightedNameQuery = query ?? ""
        field.abortEditing()
        field.removeFromSuperview()
        view.window?.makeFirstResponder(table)
        setStatus(matched ? "" : "一致する項目がありません")
        showCursor()
        reload()
    }

    private func beginEditing(_ kind: EditKind) {
        if let error = state.readError {
            setStatus(error.message)
            return
        }
        let field = NSTextField()
        field.delegate = self
        field.usesSingleLineMode = true
        field.font = PaneFont.list
        field.focusRingType = .none
        let row: Int
        switch kind {
        case .rename(let entry):
            guard let cursor = state.cursorIndex else { return }
            row = cursor
            field.stringValue = entry.name
        case .create:
            row = state.cursorIndex.map { $0 + 1 } ?? 0
        }
        state.inputMode = .textEntry
        edit = NameEdit(kind: kind, row: row, field: field)
        updateNavigationButtons()
        table.reloadData()
        table.scrollRowToVisible(row)
        _ = table.view(atColumn: table.column(withIdentifier: .init("name")), row: row, makeIfNecessary: true)
        guard let window = view.window, window.makeFirstResponder(field) else {
            closeEditor()
            setStatus("名前の入力を開始できませんでした")
            return
        }
        if case .rename(let entry) = kind, let editor = field.currentEditor() {
            editor.selectedRange = entry.renameSelection
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // IMEの変換確定・取り消しはフィールドエディタに任せ、確定済みの入力だけを操作に渡す。
        guard !textView.hasMarkedText() else { return false }
        // Home・Endの標準バインディングはスクロールだけなので、1行の入力欄では挿入位置を移す。
        switch commandSelector {
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            textView.moveToBeginningOfDocument(nil)
            return true
        case #selector(NSResponder.scrollToEndOfDocument(_:)):
            textView.moveToEndOfDocument(nil)
            return true
        default: break
        }
        if locationEntry != nil, control === pathField { return handleLocationCommand(commandSelector, in: textView) }
        if control === gitFilterField || control === gitView?.refsField {
            return handleGitFilterCommand(commandSelector, in: textView, refs: control === gitView?.refsField)
        }
        if control === searchField {
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                guard let editorSearchMenu else { return false }
                editorSearchMenu.cycle(backward: commandSelector == #selector(NSResponder.insertBacktab(_:)),
                                       input: textView.string)
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
                guard let editor = fileEditor else { return false }
                editorSearchMenu?.dismiss()
                let older = commandSelector == #selector(NSResponder.moveUp(_:))
                if let value = editor.model.recallSearch(older: older, deferringScan: true) {
                    textView.string = value
                    textView.setSelectedRange(NSRange(location: value.utf16.count, length: 0))
                    editor.previewSearch(value)
                }
            case #selector(NSResponder.cancelOperation(_:)): finishSearch(committing: nil)
            case #selector(NSResponder.insertNewline(_:)): finishSearch(committing: textView.string)
            default: return false
            }
            return true
        }
        guard let edit, control === edit.field else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            closeEditor()
            reload()
        case #selector(NSResponder.insertNewline(_:)):
            guard !operations.isReplayingHistory else { return true }
            guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中はファイル操作ができません"); return true }
            let name = textView.string
            closeEditor()
            switch edit.kind {
            case .rename(let entry):
                guard !entry.name.utf8.elementsEqual(name.utf8) else {
                    reload()
                    return true
                }
                operate("名前を変更中…") {
                    let result = await self.actions.rename(entry.reference, to: name)
                    return OperationResult(message: result.message(verb: "名前を変更しました"), focus: result.destinations.first,
                                           undoItems: result.undoItems,
                                           revealed: Self.arrivals(of: result.undoItems, at: result.destinations))
                }
            case .create(let folder):
                let directory = state.directory
                let input = folder && !name.hasSuffix("/") ? name + "/" : name
                operate("作成中…") {
                    let result = await self.actions.create(input, in: directory)
                    return OperationResult(message: result.message(verb: "作成しました"), focus: result.destinations.first,
                                           undoItems: result.undoItems,
                                           revealed: Self.arrivals(of: result.undoItems, at: result.destinations))
                }
            }
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === gitView?.refsField {
            gitRefsSubmit += 1
            return
        }
        if field === pathField {
            guard let id = locationEntry?.id else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, locationEntry?.id == id else { return }
                closeLocationEntry(restoringFocus: false)
                reload()
            }
            return
        }
        // mouseDownが行を決めるまでは編集行と選択を保ち、最初のクリックは取り消しだけに使う。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.gitFilterField === field {
                // フォーカスが移ったら欄だけを閉じ、語は残す。フォーカスは移った先のままにする。
                self.closeGitFilter(restoringFocus: false)
            } else if self.searchField === field {
                self.finishSearch(committing: nil)
            } else if self.edit?.field === field {
                self.closeEditor()
                self.reload()
            }
        }
    }

    private func closeEditor() {
        let field = edit?.field
        edit = nil
        state.inputMode = .navigation
        field?.abortEditing()
        render()
        view.window?.makeFirstResponder(table)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let files = operations.draggedFiles(for: info, actions: actions)
        dropPlan = nil
        // 行の上下の端ではAppKitが行の間を提案する。重ねている行はマウスカーソルの位置から決める。
        let (target, folder) = pointedFolder(info)
        let operation = requestedOperation(for: info, files: files)
        // 止まったマウスの下で、一覧の読み直しなどで入れ先が替わったら、マウスを動かすまで受けない。
        let isChosen = dropPoint.map { isSameDropPlace($0.folder, $0.directory, as: folder) } ?? true
        askedOperation = operation
        refusedStillMouse = !isChosen
        guard isChosen, files.isAccepted, !files.isReplaced, !operation.isEmpty, canDrop(from: info.draggingSource, into: folder) else { return [] }
        let shown = operations.dropTarget(for: folder, in: state.directory, session: info.draggingSequenceNumber, actions: actions)
        guard isPointing(at: shown, info) else { return [] }
        tableView.setDropRow(folder == nil ? -1 : target, dropOperation: .on)
        dropPlan = DropPlan(files: files.key, operation: operation, target: shown)
        return operation
    }

    /// 今のマウスの位置が、このドラッグで最初に示したものと同じ実体の入れ先を指しているか。
    /// 行の番号や前の答えには頼らない。示すときも離したときも、入れ先はこの判定だけで決める。
    private func isPointing(at target: PaneOperations.DropTarget, _ info: NSDraggingInfo) -> Bool {
        isSameDropPlace(target.folder, target.url, as: pointedFolder(info).folder)
    }

    private func pointedFolder(_ info: NSDraggingInfo) -> (row: Int, folder: FileEntry?) {
        let row = table.row(at: table.convert(info.draggingLocation, from: nil))
        return (row, entry(atRow: row).flatMap { $0.isDirectory ? $0 : nil })
    }

    private func isSameDropPlace(_ shown: FileEntry?, _ directory: URL, as folder: FileEntry?) -> Bool {
        if let shown { return folder.map(shown.isSameDropFolder) ?? false }
        return folder == nil && directory.path.utf8.elementsEqual(state.directory.path.utf8)
    }

    /// ドラッグ中のマウスの位置と、そこへ動かしたときの入れ先を覚える。前の答えが使えず、問い直すならtrueを返す。
    func followDrag(_ info: NSDraggingInfo) -> Bool {
        let moved = dropPoint?.session != info.draggingSequenceNumber || dropPoint?.location != info.draggingLocation
        if moved {
            dropPoint = DropPoint(session: info.draggingSequenceNumber, location: info.draggingLocation,
                                  folder: pointedFolder(info).folder, directory: state.directory)
        }
        // 送り側がペーストボードを書き替えたら、前の答えは使えない。
        if let dropPlan, dropPlan.files != .init(info) { return true }
        let operation = requestedOperation(for: info, files: operations.draggedFiles(for: info, actions: actions))
        return operation != askedOperation || refusedStillMouse && moved
    }

    /// 移動なら `.generic`、コピーなら `.copy` を返す。送り側が許さない移動は、許されていればコピーにする。
    private func requestedOperation(for info: NSDraggingInfo, files: PaneOperations.DraggedFiles) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        let keys = dropModifiers()
        // TSUZURAの一覧からは移動が既定で、⌘でコピーする。ほかのアプリからはその逆。
        // 一覧からのドラッグではAppKitがOptionでコピーへ絞らないので、ここで見る。
        let moves = files.isFromList ? keys.isDisjoint(with: [.command, .option]) : keys.contains(.command)
        guard files.isMovable, moves, mask.contains(.generic) else { return mask.intersection(.copy) }
        return files.references == nil ? [] : .generic
    }

    /// 重ねたときに始めた記録が終わるまで待つ。テストが、記録の後にファイルを入れ替えるために使う。
    func finishDropCapture() async {
        await operations.finishDragCapture()
        await dropPlan?.target.capture?.value
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let plan = dropPlan else { return false }
        dropPlan = nil
        // 別のドラッグか、書き替わったペーストボードの内容なら、判定していないファイルなので受けない。
        let files = operations.draggedFiles(for: info, actions: actions)
        guard files.key == plan.files, !files.isReplaced else {
            setStatus("ドラッグしている項目が変わったため、ドロップを取り消しました")
            return false
        }
        // 送り側へは最後に重ねたときの操作が伝わっている。離す直前に変わったら、印と違う操作はせずに止める。
        guard requestedOperation(for: info, files: files) == plan.operation else {
            setStatus("コピーと移動が切り替わったため、ドロップを取り消しました")
            return false
        }
        // 引数の `row` は最後に示した行の番号で、スクロールや読み直しのあとはマウスの下の行と違うことがある。
        let target = plan.target
        guard isPointing(at: target, info) else {
            setStatus("ドロップ先が変わったため、ドロップを取り消しました")
            return false
        }
        if plan.operation == .copy {
            return acceptDrop(info.draggingPasteboard, from: info.draggingSource, mask: .copy, into: target.folder)
        }
        guard canDrop(from: info.draggingSource, into: target.folder), let references = files.references else { return false }
        move(references, to: target)
        return true
    }

    private func canDrop(from source: Any?, into folder: FileEntry?) -> Bool {
        (folder != nil || (source as? NSTableView) !== table) && !isClosed &&
            !isOperating && !operations.isReplayingHistory && operations.pulling == nil && !state.isLoading && state.readError == nil &&
            state.inputMode == .navigation && openFile == nil && gitView == nil
    }

    private func prepareForDrop() {
        cancelPendingKeys()
        cancelExternalOpen()
        cancelFileRead()
    }

    /// 別のフォルダへ入れた項目は今の一覧に現れない。入れた先をステータス行に出す。
    private static func dropMessage(_ verb: String, into folder: FileEntry?) -> String {
        (folder.map { "「\($0.name)」へ" } ?? "") + verb
    }

    private func move(_ files: [FileReference], to target: PaneOperations.DropTarget) {
        prepareForDrop()
        let folder = target.folder
        operate("移動中…", marksPaste: true) {
            do {
                let destination = try await target.confirmedDestination()
                let report = await self.actions.move(files, into: destination)
                return OperationResult(message: report.message(verb: Self.dropMessage("移動しました", into: folder)),
                                       focus: folder == nil ? report.movedDestinations.first : nil,
                                       removed: report.movedSources, undoItems: report.undoItems,
                                       destinations: destination.changedFolders,
                                       revealed: folder == nil ? report.arrivals : [])
            } catch {
                return OperationResult(message: error.localizedDescription)
            }
        }
    }

    /// コピーで受ける。`folder` を渡すとその中へ、渡さなければ開いているフォルダへ入れる。
    func acceptDrop(_ board: NSPasteboard, from source: Any?, mask: NSDragOperation, into folder: FileEntry? = nil) -> Bool {
        guard mask.contains(.copy), canDrop(from: source, into: folder) else { return false }
        guard let drop = FileDrop(board) else {
            setStatus("ドロップできるファイルがありません")
            return false
        }
        prepareForDrop()
        let directory = folder?.url ?? state.directory
        let progress = if case .promised = drop { "画像ファイルを受け取り中…" } else { "コピー中…" }
        operate(progress, marksPaste: true) {
            do {
                let report = try await drop.copy(using: self.actions, into: directory)
                return OperationResult(message: report.message(verb: Self.dropMessage("コピーしました", into: folder)),
                                       focus: folder == nil ? report.destinations.first : nil,
                                       undoItems: report.undoItems, destinations: [directory],
                                       revealed: folder == nil ? Self.arrivals(of: report.undoItems, at: report.destinations) : [])
            } catch {
                return OperationResult(message: error.localizedDescription)
            }
        }
        return true
    }

    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pboard: NSPasteboard) -> Bool {
        guard state.inputMode == .navigation, !isOperating, let row = rowIndexes.first else { return false }
        // NSTableViewの選択行はカーソル1行。1行ごとのwriterではなくドラッグ全体のボードへ
        // 書き込み、ペイン独自の複数選択にも1ファイル1アイテムで対応する。
        let transfer = actions.transferable(state.targets(draggingRow: row))
        let report = FilePasteboard(board: pboard).write(transfer)
        setStatus(report.message(verb: "ドラッグ対象にしました"))
        guard !report.destinations.isEmpty else {
            reload()
            return false
        }
        return true
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        reload()
    }

    private struct OperationResult {
        let message: String
        var focus: URL?
        var removed: [FileReference] = []
        var undoItems: [FileUndoItem] = []
        /// 入れた先のフォルダ。表示しているほかのペインも読み直す。
        var destinations: [URL] = []
        /// 今のフォルダに現れた項目。再読み込みで行が届いてから色を引かせる。
        var revealed: [FileReference] = []
        /// 1件も実行できず、断ったキーとして示す。
        var refused = false
        /// コピーできた項目。今の一覧の行を光らせる。
        var flashed: [FileReference] = []
        var wroteFiles = false
    }

    private func operate(_ progress: String, marksPaste: Bool = false, copyGeneration: UInt64? = nil,
                         _ work: @escaping @MainActor () async -> OperationResult) {
        guard operations.pulling == nil else { setStatus("\(operations.treeOperation)中はファイル操作ができません"); return }
        // 書き込み中のペインに次の操作や再読込を重ねず、完了時に1回だけ結果の行を復元する。
        isOperating = true
        if copyGeneration == nil || pasteNoticeGeneration != copyGeneration { setStatus(progress) }
        let generation = feedbackGeneration
        Task {
            let result = await work()
            operations.history.record(result.undoItems)
            isOperating = false
            if copyGeneration == nil || pasteNoticeGeneration != copyGeneration { setStatus(result.message) }
            if marksPaste, !result.revealed.isEmpty {
                pastedItems = FeedbackTargets(result.revealed)
            }
            if !result.undoItems.isEmpty {
                let folders = [state.directory] + result.destinations + result.removed.map { $0.url.deletingLastPathComponent() }
                operations.reloadPeers(of: self, in: folders)
            }
            // 操作の途中で次のキーやクリックがあれば、演出を始めない。
            if generation == feedbackGeneration, !isClosed {
                if !result.flashed.isEmpty {
                    showRowFeedback(RowFeedback(kind: .flash, items: result.flashed, scale: feedbackTimeScale))
                }
                if !result.revealed.isEmpty { pendingReveal = (result.revealed, generation) }
                // 再読み込みで一覧が変わる前に、行の並びと見えている姿を控えておく。
                // 改名は結果に旧名を持たないので、内容が変わりうる操作では必ず控える。
                if !RowFeedbackStyle.reducesMotion, !result.removed.isEmpty || !result.revealed.isEmpty {
                    pendingSlide = slideSource(generation: generation)
                }
                if result.refused { refuse() }
            }
            reloadAfterOperation(focus: result.focus, removed: result.removed)
            if let copyGeneration {
                guard result.wroteFiles else {
                    operations.finishCopy(copyGeneration, written: false)
                    return
                }
                let count = clipboard.board.changeCount
                operations.beginCopyReload(copyGeneration, in: self)
                guard operations.waitsForCopy(in: self), operations.copyGeneration == copyGeneration else { return }
                await readTask?.value
                operations.finishCopy(copyGeneration, written: clipboard.board.changeCount == count)
            }
        }
    }

    /// 操作で `destinations` に現れた項目を、取り消しの項目から操作後のファイルIDつきで引く。
    /// 取り消しの項目は、操作後の項目を戻す・ゴミ箱へ移す対象として持つ。
    private static func arrivals(of items: [FileUndoItem], at destinations: [URL]) -> [FileReference] {
        let destinations = Set(destinations.map { Data($0.path.utf8) })
        return items.compactMap { item -> FileReference? in
            switch item {
            case .trash(let file), .restore(let file, _): file
            case .crossVolume(let active, _, _, _): active
            case .restoreFromTrash: nil
            }
        }.filter { destinations.contains(Data($0.url.path.utf8)) }
    }

    // MARK: - 操作のフィードバック

    /// 次の打鍵・クリック・入力の取り消しで、表示中と開始待ちの演出を打ち切る。
    func invalidateFeedback() {
        gitView?.clearCopyHighlight()
        feedbackGeneration &+= 1
        pendingReveal = nil
        pendingSlide = nil
        feedbackAwaitsListing = false
        removeGhosts()
        if shaking != nil || rowSlide != nil {
            shaking = nil
            rowSlide = nil
            table.enumerateAvailableRowViews { rowView, row in self.applyMotion(to: rowView, entry: self.entry(atRow: row)) }
        }
        guard rowFeedback != nil || copiedText != nil else { return }
        rowFeedback = nil
        copiedText = nil
        feedbackTicker?.cancel()
        feedbackTicker = nil
        applyFeedback()
    }

    private func showRowFeedback(_ feedback: RowFeedback) {
        rowFeedback = feedback
        applyFeedback()
        startFeedbackTicker()
    }

    private func showCopiedText(_ highlight: CopiedTextHighlight) {
        copiedText = highlight
        applyFeedback()
        startFeedbackTicker()
    }

    /// 再読み込みで行が届いた時点から、行を開く・閉じる。現れた行の色は、開き終えてから引かせる。
    private func startPendingFeedback() {
        guard feedbackAwaitsListing else { return }
        feedbackAwaitsListing = false
        let slide = pendingSlide
        let reveal = pendingReveal
        pendingSlide = nil
        pendingReveal = nil
        // 届いた行と照合できた項目だけを光らせる。操作時のファイルIDを保ち、以後の再読み込みでも同じ実体を追う。
        var listed: [FileReference] = []
        if let reveal, reveal.generation == feedbackGeneration {
            listed = FeedbackTargets(reveal.items).matched(in: state.entries)
        }
        let plan = slide.flatMap { $0.generation == feedbackGeneration ? slidePlan(from: $0) : nil }
        if !listed.isEmpty {
            let delay = plan != nil ? RowFeedbackStyle.slideDuration * feedbackTimeScale : .zero
            showRowFeedback(RowFeedback(kind: .reveal, items: listed, started: .now + delay, scale: feedbackTimeScale))
        }
        if let slide, let plan { startSlide(plan, from: slide) }
    }

    /// 操作の完了時の一覧の並びと、見えている行の姿を控える。
    /// 姿の位置は表示範囲の原点からの相対で持つ。末尾の行を消して一覧がスクロールしても、見えていた場所から閉じる。
    private func slideSource(generation: UInt64) -> PendingSlide {
        let origin = table.visibleRect.origin
        let visible = table.rows(in: table.visibleRect)
        let snapshots = (visible.lowerBound..<visible.upperBound).compactMap { row -> (row: Int, image: NSImage, frame: NSRect)? in
            guard let image = rowImage(atRow: row), let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { return nil }
            return (row, image, rowView.frame.offsetBy(dx: -origin.x, dy: -origin.y))
        }
        return PendingSlide(paths: state.entries.map { Data($0.path.utf8) }, snapshots: snapshots,
                            originY: origin.y, generation: generation)
    }

    private func rowImage(atRow row: Int) -> NSImage? {
        guard let rowView = table.rowView(atRow: row, makeIfNecessary: false),
              let rep = rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds) else { return nil }
        rowView.cacheDisplay(in: rowView.bounds, to: rep)
        let image = NSImage(size: rowView.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// 届いた一覧と操作の完了時の一覧を対応させる。並びが変わらないときと、
    /// 表示範囲の原点か見えている行が上限の行数より大きくずれるときは滑らせない。元の位置の行のビューがなく、一覧が一瞬空くため。
    private func slidePlan(from source: PendingSlide) -> RowSlidePlan? {
        table.layoutSubtreeIfNeeded()
        let paths = state.entries.map { Data($0.path.utf8) }
        guard paths != source.paths else { return nil }
        let visibleRect = table.visibleRect
        let plan = RowSlidePlan(old: source.paths, new: paths, originDelta: visibleRect.minY - source.originY,
                                pitch: table.rowHeight + table.intercellSpacing.height)
        let visible = table.rows(in: visibleRect)
        // 表示範囲の高さと同じだけずれても、元の行のビューがすべて外れる。
        let fits = { (shift: CGFloat) in
            abs(shift) <= plan.pitch * RowFeedbackStyle.slideLimitRows && abs(shift) < visibleRect.height
        }
        guard fits(plan.originDelta), (visible.lowerBound..<visible.upperBound).allSatisfy({ fits(plan.startOffset(ofRow: $0)) })
        else { return nil }
        return plan
    }

    /// 消えた行を閉じ、現れた行を開く。ほかの行は、見えていた位置から確定した位置へ滑る。
    private func startSlide(_ plan: RowSlidePlan, from source: PendingSlide) {
        // 再読み込み直後の行のビューを先に配置し、重ねる姿をその前面へ置く。
        table.layoutSubtreeIfNeeded()
        let origin = table.visibleRect.origin
        let visible = table.rows(in: table.visibleRect)
        // 動きの間にスクロールで見えてくる行も滑らせる。
        let window = max(0, visible.lowerBound - visible.length)..<min(table.numberOfRows, visible.upperBound + visible.length)
        var offsets: [Int: CGFloat] = [:]
        var hidden: Set<Int> = []
        var views: [(view: RowGhostView, end: NSRect)] = []
        for row in window {
            guard plan.isAppeared(row) else {
                let offset = plan.startOffset(ofRow: row)
                if offset != 0 { offsets[row] = offset }
                continue
            }
            // 現れた行は、色を付けた姿を高さ0から広げる。姿を作れた行だけ、開き終えるまで本物を隠す。
            guard visible.contains(row), let image = rowImage(atRow: row),
                  let end = table.rowView(atRow: row, makeIfNecessary: false)?.frame else { continue }
            let start = NSRect(x: end.minX, y: plan.startTop(ofRow: row), width: end.width, height: 0)
            views.append((RowGhostView(image: image, frame: start), end))
            hidden.insert(row)
        }
        // 消えた行は、見えていた位置から、直前に残った行の下端まで閉じる。
        for snapshot in source.snapshots where plan.isGone(oldRow: snapshot.row) {
            let start = snapshot.frame.offsetBy(dx: origin.x, dy: origin.y)
            let end = NSRect(x: start.minX, y: plan.closeTop(ofOldRow: snapshot.row), width: start.width, height: 0)
            views.append((RowGhostView(image: snapshot.image, frame: start), end))
        }
        guard !offsets.isEmpty || !views.isEmpty else { return }
        let duration = RowFeedbackStyle.slideDuration * feedbackTimeScale
        rowSlide = RowSlide(offsets: offsets, hidden: hidden, until: .now + duration, duration: duration)
        table.enumerateAvailableRowViews { rowView, row in self.applySlide(to: rowView, row: row) }
        for (view, _) in views {
            table.addSubview(view, positioned: .above, relativeTo: nil)
            view.layer?.zPosition = 1
            ghostViews.append(view)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration / .seconds(1)
            context.timingFunction = RowFeedbackStyle.slideTiming
            for (view, end) in views { view.animator().frame = end }
        }
        ghostTask?.cancel()
        ghostTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            rowSlide = nil
            removeGhosts()
            table.enumerateAvailableRowViews { rowView, row in self.applySlide(to: rowView, row: row) }
        }
    }

    private func removeGhosts() {
        ghostTask?.cancel()
        ghostTask = nil
        ghostViews.forEach { $0.removeFromSuperview() }
        ghostViews = []
    }

    private func startFeedbackTicker() {
        guard feedbackTicker == nil else { return }
        feedbackTicker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, tickFeedback() else { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// 終わった演出を外し、続いている演出の濃さを行へ反映する。続きがあれば真。
    private func tickFeedback() -> Bool {
        let now = ContinuousClock.now
        if let rowFeedback, rowFeedback.level(at: now) == nil { self.rowFeedback = nil }
        if let copiedText, !copiedText.isVisible(at: now) { self.copiedText = nil }
        applyFeedback()
        guard rowFeedback != nil || copiedText != nil else {
            feedbackTicker = nil
            return false
        }
        return true
    }

    private func applyFeedback() {
        table.enumerateAvailableRowViews { rowView, row in self.applyFeedback(to: rowView, entry: self.entry(atRow: row)) }
        pathField.copiedRange = copiedText?.pathRange
    }

    private func applyFeedback(to rowView: NSTableRowView, entry: FileEntry?) {
        guard let fileRow = rowView as? FileRowView else { return }
        // ジャンプの表示を演出より優先する。
        let jumping = jumpQuery != nil
        if !jumping, let rowFeedback, let entry, rowFeedback.contains(entry), let level = rowFeedback.level(at: .now) {
            fileRow.setFeedback(rowFeedback.kind, level: level)
        } else {
            fileRow.setFeedback(nil, level: 0)
        }
        if let name = fileRow.view(atColumn: table.indexOfColumn("name")) as? FileNameField {
            name.showsCopiedText = !jumping && entry.map { copiedText?.contains($0) == true } ?? false
        }
        applyMotion(to: fileRow, entry: entry)
    }

    /// 揺れと、開く・閉じる動きを、ペインの状態から行のビューへ反映する。
    private func applyMotion(to rowView: NSTableRowView, entry: FileEntry?) {
        applyShake(to: rowView, entry: entry)
        applySlide(to: rowView, row: table.row(for: rowView))
    }

    /// 開く・閉じる動きの間、行を見えていた位置から確定した位置へ滑らせる。現れた行は重ねた姿が広がり終えるまで隠す。
    /// 再読み込みで行のビューが作り直されたら続きから付け直し、動きが終わったら外す。
    /// 行のビューが使い回されたら、その行の番号に合わせて付け直す。動きの終わりは `rowSlide` を外して知らせる。
    private func applySlide(to rowView: NSTableRowView, row: Int) {
        guard let rowSlide, row >= 0 else {
            rowView.layer?.removeAnimation(forKey: Self.slideKey)
            rowView.layer?.removeAnimation(forKey: Self.slideHideKey)
            return
        }
        rowView.wantsLayer = true
        guard let layer = rowView.layer else { return }
        let remaining = max(0, (rowSlide.until - .now) / .seconds(1))
        let isForRow = { (key: String) in layer.animation(forKey: key)?.value(forKey: Self.slideRowKey) as? Int == row }
        if rowSlide.hidden.contains(row) {
            layer.removeAnimation(forKey: Self.slideKey)
            guard !isForRow(Self.slideHideKey) else { return }
            // 重ねた姿を外すのと同時に明示して外す。それまで本物が見えないよう、長めに取る。
            let hide = CABasicAnimation(keyPath: "opacity")
            hide.fromValue = 0
            hide.toValue = 0
            hide.duration = remaining + 1
            hide.setValue(row, forKey: Self.slideRowKey)
            layer.add(hide, forKey: Self.slideHideKey)
            return
        }
        layer.removeAnimation(forKey: Self.slideHideKey)
        guard !isForRow(Self.slideKey) else { return }
        layer.removeAnimation(forKey: Self.slideKey)
        guard let offset = rowSlide.offsets[row], remaining > 0 else { return }
        let flipped = (layer.superlayer ?? table.layer)?.contentsAreFlipped() ?? true
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = offset * (flipped ? 1 : -1)
        slide.toValue = 0
        slide.isAdditive = true
        slide.duration = rowSlide.duration / .seconds(1)
        slide.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - (rowSlide.duration / .seconds(1) - remaining)
        slide.timingFunction = RowFeedbackStyle.slideTiming
        slide.setValue(row, forKey: Self.slideRowKey)
        layer.add(slide, forKey: Self.slideKey)
    }

    private func entry(atRow row: Int) -> FileEntry? {
        var index = row
        if let edit, edit.insertsRow, row >= edit.row { index = row == edit.row ? -1 : row - 1 }
        return state.entries.indices.contains(index) ? state.entries[index] : nil
    }

    /// 理由を出して断ったキーで、カーソル行を小さく揺らす。理由はステータス行が語る。
    func refuse() {
        guard !lastKeyWasRepeat, !isClosed, fileEditor == nil, state.inputMode == .navigation,
              let cursor = state.cursorIndex, state.entries.indices.contains(cursor),
              let rowView = table.rowView(atRow: cursor, makeIfNecessary: false) else { return }
        let target = state.entries[cursor].reference
        if RowFeedbackStyle.reducesMotion {
            showRowFeedback(RowFeedback(kind: .refused, items: [target], scale: feedbackTimeScale))
            return
        }
        // 揺れている間は重ねない。
        if let shaking, ContinuousClock.now < shaking.until { return }
        let duration = RowFeedback.shakeDuration * feedbackTimeScale
        shaking = (target, .now + duration, duration)
        applyShake(to: rowView, entry: state.entries[cursor])
    }

    /// 揺れをペインの状態から行のビューへ反映する。
    /// 再読み込みで行のビューが作り直されたら続きから付け直し、別の項目に使い回されたら外す。
    private func applyShake(to rowView: NSTableRowView, entry: FileEntry?) {
        let now = ContinuousClock.now
        guard let shaking, now < shaking.until, let entry, shaking.item.isFeedbackTarget(entry) else {
            rowView.layer?.removeAnimation(forKey: Self.shakeKey)
            return
        }
        rowView.wantsLayer = true
        guard let layer = rowView.layer, layer.animation(forKey: Self.shakeKey) == nil else { return }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = RowFeedbackStyle.shakeOffsets
        shake.duration = shaking.duration / .seconds(1)
        shake.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - (shaking.duration - (shaking.until - now)) / .seconds(1)
        shake.isAdditive = true
        layer.add(shake, forKey: Self.shakeKey)
    }

    private func render(keepingJump: Bool = false) {
        // 保存後に裏の一覧が更新されても、本文ジャンプの続きを編集キーにしない。
        if !keepingJump { workspace?.cancelRowJump() }
        if let gitView {
            // 一覧のカーソルや初回読み込みを動かさず、同じタブでエディターだけを切り替える。
            gitView.isHidden = fileEditor != nil
            pathField.isHidden = fileEditor == nil && locationEntry == nil
            // 編集を破棄した直後の履歴入力に、ファイルの読み上げ名やパスを残さない。
            updatePath()
            updateStatus()
            return
        }
        // reloadDataによる一時的な選択変更が、Coreで復元したカーソルを上書きしないようにする。
        isRendering = true
        defer { isRendering = false }
        updatePath()
        let wasShowingError = scroll.isHidden
        errorLabel.stringValue = state.readError?.message ?? ""
        errorLabel.isHidden = state.readError == nil || openFile != nil
        scroll.isHidden = state.readError != nil || openFile != nil
        table.reloadData()
        showCursor()
        if locationEntry == nil, wasShowingError, !scroll.isHidden, let window = table.window,
           (window.windowController as? BrowserWindowController)?.activePane === self {
            window.makeFirstResponder(table)
        }
    }

    private func showCursor() {
        let wasRendering = isRendering
        isRendering = true
        defer {
            isRendering = wasRendering
            cursorChanged()
        }
        guard let index = state.cursorIndex else {
            table.deselectAll(nil)
            return
        }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    private func updatePath() {
        updateNavigationButtons()
        // 終了前の保存は候補の入力中にも終わる。パスの行は入力欄のままでも、タブの印は合わせる。
        let file = openFile.map { (path: $0.path, unsaved: fileEditor?.model.dirty == true) }
        if file?.path != shownFile?.path || file?.unsaved != shownFile?.unsaved {
            shownFile = file
            titleDidChange?()
        }
        guard locationEntry == nil else { return }
        let directoryChanged = displayedDirectory?.utf8.elementsEqual(directoryPath.utf8) != true
        if directoryChanged {
            operations.cancelPaste(in: self)
            pastedItems = nil
            cancelGitNavigation()
            invalidateGitStatusRead()
            gitStatus = nil
            supportsRelativePaths = false
        }
        displayedDirectory = directoryPath
        let path = openFile?.path ?? directoryPath
        let fileLabel = editorDirty ? "編集中のファイル、未保存の変更あり" : "編集中のファイル"
        pathField.setAccessibilityLabel(mediaView != nil ? "表示中のファイル" : fileEditor == nil ? "現在のフォルダ" : fileLabel)
        pathField.show(path: displayPath(path, home: home.path), active: isActivePane, unsaved: editorDirty)
        pathField.copiedRange = copiedText?.pathRange
        pathField.toolTip = path
        if directoryChanged { titleDidChange?() }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !isRendering, state.inputMode == .navigation, !isOperating {
            state.placeCursor(at: table.selectedRow)
            cursorChanged()
        }
    }

    private var acceptsFolderNavigation: Bool {
        fileEditor == nil && gitView == nil && state.inputMode == .navigation && !isOperating && !operations.isReplayingHistory
    }

    func updateNavigationButtons() {
        guard isViewLoaded else { return }
        let hidden = fileEditor != nil || gitView != nil || locationEntry != nil
        for button in [backButton, forwardButton, parentButton] { button.isHidden = hidden }
        if !pathField.isEditable {
            pathField.leadingInset.constant = hidden ? 0 : FolderNavigationButton.size * 3 + 8 - 6
        }
        let enabled = acceptsFolderNavigation
        // 全面表示の h と ⌘O はファイル操作中も一覧へ戻れる。進む先を読んでいる間の ⌘O だけは履歴移動になる。
        let canLeaveMedia = mediaView != nil && state.inputMode == .navigation
        backButton.isEnabled = (canLeaveMedia && !state.isReadingHistory) || (enabled && state.canGoBack)
        forwardButton.isEnabled = enabled && state.canGoForward
        parentButton.isEnabled = canLeaveMedia || (enabled && state.canGoToParent)
    }

    func updateNavigationHover(at point: NSPoint) {
        for button in [backButton, forwardButton, parentButton] { button.updateHover(at: point) }
    }

    @objc private func navigateFolder(_ sender: FolderNavigationButton) {
        guard sender.isEnabled, !sender.isHidden else { return }
        workspace?.focusPane(self)
        // 貼り付けの予約は、キーと同じく移動を受け付けたときに取り消して知らせる。
        cancelPendingKeys(cancelPaste: false)
        _ = handle(key: sender.key)
        // マウス操作にはキーを離すイベントがない。次の打鍵のリピートを止めない。
        holdsLastKey = false
    }

    func navigateHistory(buttonNumber: Int) {
        navigateFolder(buttonNumber == 3 ? backButton : forwardButton)
    }

    private var firstClick: (count: Int, path: String)?

    func cancelRowClick() { firstClick = nil }

    var acceptsListCommands: Bool {
        guard isActivePane, !isClosed, state.inputMode == .navigation, openFile == nil, gitView == nil,
              let window = table.window as? BrowserWindow, window.keymap == nil, window.attachedSheet == nil else { return false }
        return true
    }

    var acceptsListMenu: Bool { acceptsListCommands && !table.isHiddenOrHasHiddenAncestor }

    struct MenuTarget: Equatable {
        weak var pane: PaneController?
        let directory: Data
        let row: MenuRow?
    }

    struct MenuRow: Equatable {
        let revision: UInt64
        let path: Data?
        let selection: Set<String>
    }

    func menuTarget(includingRow: Bool) -> MenuTarget {
        let row = includingRow ? MenuRow(revision: previewRevision, path: state.cursorPath.map { Data($0.utf8) },
                                         selection: state.selectedPaths) : nil
        return MenuTarget(pane: self, directory: Data(directoryPath.utf8), row: row)
    }

    enum MenuSource { case menuBar, contextMenu }

    func reportStaleMenu(from source: MenuSource) {
        switch source {
        case .menuBar: setStatus("一覧の更新後にもう一度選んでください")
        case .contextMenu: setStatus("一覧の更新後にもう一度右クリックしてください")
        }
    }

    // 一覧で開いた項目はperformMenuCommand、打鍵は別のNSMenuを通る。
    // 入力欄で開いた「編集」の標準アクションを、入力終了後にファイルへ適用しない。
    func acceptsStandardFileAction(from sender: Any?) -> Bool {
        guard (sender as? NSMenuItem)?.menu is ShortcutMenu else { return true }
        reportStaleMenu(from: .menuBar)
        return false
    }

    private var canRevealInFinder: Bool { acceptsFolderNavigation && !state.isLoading }

    private func matchesMedia(_ media: MediaView) -> Bool {
        guard let index = state.cursorIndex else { return false }
        return media.shows(state.entries[index].reference)
    }

    func canTravelEditor(forward: Bool) -> Bool {
        guard let fileEditor else { return false }
        return fileEditor.model.jumpSteps(forward: forward) > 0 ||
            (!editorDirty && operations.pulling == nil && fileJumps.neighbor(0, forward: forward) != nil)
    }

    func canChoose(_ command: PaneCommand) -> Bool {
        if let mediaView {
            switch command {
            case .open, .togglePreview: return false
            case .openExternally: return true
            case .copy, .cut, .copyPath, .openInSplit, .trash, .rename:
                guard matchesMedia(mediaView) else { return false }
            default: break
            }
        }
        switch command {
        case .back: return backButton.isEnabled
        case .forward: return forwardButton.isEnabled
        case .parent: return parentButton.isEnabled
        case .copy, .cut, .undo, .redo, .selectAll: return canPerformListEdit(command)
        case .paste: return operations.pasteDestination !== self && canPerformListEdit(command)
        default: break
        }
        guard acceptsListCommand(command), !blocksFileOperation(command),
              !state.isLoading || command.canRunWhileLoading else { return false }
        switch command {
        case .openExternally: return state.previewEntry?.isDirectory == false
        case .gitView: return !state.isSelecting
        case .open: return state.previewEntry != nil && (state.previewEntry?.isDirectory == true || state.isSelecting || operations.pulling == nil)
        case .openInSplit(let axis):
            return state.previewEntry != nil && workspace?.splitRefusal(axis, openingItem: true) == nil &&
                (state.previewEntry?.isDirectory == true || operations.pulling == nil)
        case .trash, .copyPath, .rename: return state.hasFileTargets
        default: return true
        }
    }

    func performMenuCommand(_ command: PaneCommand, preview: PreviewController? = nil) {
        guard canChoose(command) else { return }
        lastKeyWasRepeat = false
        defer { holdsLastKey = false }
        if command == .copy, let preview, mediaView == nil, copySelection(from: preview) { return }
        _ = handle(key: nil, listCommand: command)
    }

    func listMenu(at row: Int) -> NSMenu? {
        guard acceptsListMenu else { return nil }
        cancelExternalOpen()
        cancelPendingKeys(cancelPaste: false)
        cancelFileRead()
        let entry = entry(atRow: row)
        if row >= 0 {
            guard entry != nil else { return nil }
            if acceptsFolderNavigation, !state.isLoading {
                state.selectForMenu(at: row)
                showCursor()
            }
        }
        // メニューを開いたあとに一覧が更新されても、別の行や同名の別ファイルに操作を渡さない。
        let folder = menuTarget(includingRow: false)
        let rowTarget = menuTarget(includingRow: true)
        let target = { @MainActor [weak self] (usesRow: Bool) -> PaneController? in
            guard let self, acceptsListMenu else { return nil }
            let checkRow = usesRow && entry != nil
            let expected = checkRow ? rowTarget : folder
            guard expected == menuTarget(includingRow: checkRow),
                  !checkRow || expected.row?.path == entry.map({ Data($0.path.utf8) }) else {
                reportStaleMenu(from: .contextMenu)
                return nil
            }
            return self
        }
        return ListContextMenu.make(entry: entry, state: state, inGit: supportsRelativePaths, applications: listApplications,
            canReveal: canRevealInFinder, enabled: canChoose, perform: { command in
                // コピー待ちの貼り付けは行に依存しない。読み込み中でカーソルを移せないときも予約できる。
                guard let pane = target(command != .paste) else { return }
                pane.performMenuCommand(command)
                // 入力を始めてからアクティブにすれば、全ペインの再読み込みでこの一覧は保たれる。
                if pane.inputMode == .textEntry {
                    (pane.table.window as? BrowserWindow)?.activateForInput()
                }
            }, open: { app in
                guard let pane = target(true), pane.canChoose(.openExternally), let entry else { return }
                pane.listApplications.open(entry.url, app)
            }, reveal: {
                guard let pane = target(true), pane.canRevealInFinder else { return }
                pane.listApplications.reveal(entry == nil ? [pane.state.directory] : pane.state.targets().map(\.url))
            })
    }

    func handleRowClick(_ index: Int, count: Int) -> Bool {
        let previous = firstClick
        firstClick = nil
        let second = count.isMultiple(of: 2)
        guard mediaView == nil, acceptsFolderNavigation, let entry = entry(atRow: index) else { return second }
        if !second {
            // 3回目以降も奇数回は表に渡し、行の選択とドラッグを始められるようにする。
            firstClick = (count, entry.path)
            return false
        }
        // 読み直しで同じ位置に別の行が来ても、その項目を開かない。
        guard !state.isLoading, let previous, previous.count == count - 1,
              previous.path.utf8.elementsEqual(entry.path.utf8) else { return true }
        // フォルダには続けて入れるようにし、既定のアプリには同じファイルを繰り返し渡さない。
        guard count == 2 || entry.isDirectory else { return true }
        cancelPendingKeys(cancelPaste: false)
        state.placeCursor(at: index)
        showCursor()
        _ = handle(key: KeyStroke("\r"))
        return true
    }

    func selectClickedRow(_ index: Int, extending: Bool) -> Bool {
        guard state.inputMode == .navigation, !isOperating, !state.isLoading,
              state.entries.indices.contains(index) else { return false }
        cancelExternalOpen()
        cancelGitNavigation()
        if extending { state.extendSelection(to: index) }
        else { state.toggleRow(at: index) }
        showCursor()
        return true
    }

    @objc private func chooseClickedRow() {
        cancelExternalOpen()
        cancelGitNavigation()
        // 同じ行の再クリックではselectionDidChangeが来ないが、対象を選び直したことは伝える。
        guard state.inputMode == .navigation, !isOperating else { return }
        state.placeCursor(at: table.clickedRow)
        cursorChanged()
    }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        // 読み込み中も表が最初のレスポンダーでいられるよう、ユーザーの行選択だけを止める。
        !isRendering && (state.isLoading || isOperating || state.inputMode == .textEntry) ? tableView.selectedRowIndexes : proposed
    }

    private func cursorChanged() {
        if renderedSelection != state.selectedPaths { updateRowColors() }
        updateStatus()
        cursorDidChange?()
    }

    private func updateRowColors() {
        renderedSelection = state.selectedPaths
        table.enumerateAvailableRowViews { rowView, row in self.color(rowView, at: row) }
    }

    @objc private func jumpViewportChanged() {
        workspace?.cancelRowJump()
    }

    func visibleJumpRows(in pane: UUID) -> [RowJump.Row] {
        guard fileEditor == nil, !scroll.isHidden else { return [] }
        let range = NSIntersectionRange(table.rows(in: table.visibleRect), NSRange(location: 0, length: state.entries.count))
        return (range.location..<NSMaxRange(range)).map { RowJump.Row(pane: pane, row: $0, name: state.entries[$0].name) }
    }

    func displayEditorJump(_ command: String?) {
        editorJumpCommand = command
        updateStatus()
    }

    func displayJump(query: String?, hasNoMatches: Bool, matches: [Int: RowJump.Match]) {
        jumpQuery = query
        jumpHasNoMatches = hasNoMatches
        jumpMatches = matches
        updateRowColors()
        updateStatus()
    }

    func jump(to row: Int) {
        state.jump(to: row)
        updateNavigationButtons()
        showCursor()
    }

    func refreshCutRows() {
        let count = clipboard.board.changeCount
        guard clipboardChangeCount != count else { return }
        clipboardChangeCount = count
        cutFilesByURL.removeAll(keepingCapacity: true)
        for file in clipboard.cutFiles() ?? [] { cutFilesByURL[file.url.path] = file }
        updateRowColors()
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        color(rowView, at: row)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("fileRow")
        let rowView = tableView.makeView(withIdentifier: id, owner: self) as? FileRowView ?? FileRowView()
        rowView.identifier = id
        return rowView
    }

    private func color(_ rowView: NSTableRowView, at row: Int) {
        guard let fileRow = rowView as? FileRowView else { return }
        fileRow.paneActive = isActivePane
        fileRow.searching = searchField != nil
        fileRow.inputActive = locationEntry != nil || edit != nil
        var index = row
        if let edit, edit.insertsRow, row >= edit.row { index = row == edit.row ? -1 : row - 1 }
        let entry = entry(atRow: row)
        let selected = entry.map { state.selectedPaths.contains($0.path) } ?? false
        let cut = entry.flatMap { cutFilesByURL[$0.path]?.isSameItem(as: $0.reference) } ?? false
        fileRow.isCut = cut
        let match = jumpMatches[row]
        fileRow.setJump(matching: match != nil, dimmed: jumpQuery?.isEmpty == false && match == nil)
        let status = entry.flatMap { gitStatus(for: $0) }
        fileRow.updateGitStatus(status, in: table)
        if let name = fileRow.view(atColumn: table.indexOfColumn("name")) as? FileNameField {
            name.jumpMatch = match
            name.searchQuery = jumpQuery == nil ? highlightedNameQuery : ""
        }
        func inRange(_ index: Int) -> Bool {
            state.entries.indices.contains(index) && state.selectedPaths.contains(state.entries[index].path)
        }
        fileRow.setRange(selected: selected, joinsAbove: selected && inRange(index - 1), joinsBelow: selected && inRange(index + 1))
        fileRow.showsPasteMark = entry.map { pastedItems?.contains($0) == true } ?? false
        applyFeedback(to: fileRow, entry: entry)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { state.entries.count + (edit?.insertsRow == true ? 1 : 0) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        if let edit, row == edit.row {
            if id.rawValue == "name" { return edit.field }
            if edit.insertsRow { return nil }
        }
        let index = if let edit, edit.insertsRow, row > edit.row { row - 1 } else { row }
        let entry = state.entries[index]
        if id.rawValue == GitStatusField.columnID {
            return table.gitStatusCell(gitStatus(for: entry), owner: self)
        }
        if id.rawValue == "icon" {
            return table.iconCell(path: entry.path, isDirectory: entry.isDirectory, contentType: entry.contentType,
                                  cache: fileIcons, owner: self)
        }
        if id.rawValue == "name" {
            let name = table.nameCell(entry.name, owner: self)
            name.jumpMatch = jumpMatches[row]
            name.searchQuery = jumpQuery == nil ? highlightedNameQuery : ""
            name.isGitIgnored = gitStatus(for: entry) == .ignored
            name.showsCopiedText = jumpQuery == nil && copiedText?.contains(entry) == true
            return name
        }
        let reused = tableView.makeView(withIdentifier: id, owner: self)
        let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        label.lineBreakMode = .byTruncatingMiddle
        switch id.rawValue {
        case "modified": label.stringValue = entry.modificationDate.map(FileListDate.string) ?? ""
        case "size": label.stringValue = entry.size.map(FileListSize.string) ?? ""
        default: return nil
        }
        label.font = PaneFont.fileMetadata
        label.alignment = .right
        return label
    }

    private func gitStatus(for entry: FileEntry) -> GitItemStatus? {
        gitStatus?.status(of: entry.name, isDirectory: entry.isDirectory && !entry.isSymbolicLink,
                          allowsPrecomposedName: !state.hasAmbiguousPath(entry.path))
    }
}

private final class PaneStatusField: NSTextField {
    private let branchIcon = NSImageView()

    func configureBranchIcon() {
        branchIcon.image = GitIcons.branch
        branchIcon.contentTintColor = PaneStyle.gitBranch
        branchIcon.imageScaling = .scaleNone
        branchIcon.setAccessibilityElement(false)
        branchIcon.isHidden = true
        branchIcon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(branchIcon)
        NSLayoutConstraint.activate([
            branchIcon.leadingAnchor.constraint(equalTo: leadingAnchor),
            // ステータス行のラベルは枠の中央より字形が少し上に来る。
            branchIcon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
        ])
    }

    func showBranchIcon(_ shows: Bool) {
        let hidden = !shows || branchIcon.image == nil
        guard branchIcon.isHidden != hidden else { return }
        branchIcon.isHidden = hidden
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !branchIcon.isHidden, let cell else { super.draw(dirtyRect); return }
        var title = bounds
        let inset = branchIcon.frame.width + 1
        title.origin.x += inset
        title.size.width = max(0, title.width - inset)
        cell.draw(withFrame: title, in: self)
    }
}

private extension FileEntry {
    /// 強調した行と同じフォルダか。中身が増えただけで取り消さないよう、更新日時は比べない。
    func isSameDropFolder(as other: FileEntry) -> Bool {
        path.utf8.elementsEqual(other.path.utf8) && reference.matchesFileIdentity(of: other.reference) != false
            && isDirectory == other.isDirectory && isSymbolicLink == other.isSymbolicLink
    }
}

private final class PaneBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.list.setFill()
        dirtyRect.intersection(bounds).fill()
    }
}
