import Foundation

public enum SearchDirection: Sendable {
    case forward, backward

    var step: Int { self == .forward ? 1 : -1 }
}

public enum PathEntryStart: Sendable {
    case selectCurrentPath, empty, appendToCurrentPath
}

public enum PaneEffect {
    case none
    case open(URL)
    case openInSplit(SplitAxis, FileEntry)
    case read(DirectoryRead)
    case findGitRoot, gitChanges, gitView, gitRepositories, keymap
    case moveToGitChange(SearchDirection)
    case readHistory(DirectoryHistoryRead), showFile(URL), noPreviousDirectory, noNextDirectory
    case copy([FileReference])
    case copyPath(PathCopyFormat, [FileReference])
    case cut([FileReference])
    case paste
    case undo, redo
    case trash([FileReference])
    case rename(FileEntry)
    case create
    case search(SearchDirection)
    case enterPath(PathEntryStart)
    case noMatch, togglePreview, visitFolder, recentFiles, editorHistory, findDescendants, grep
    case closeOrHide, jump, tab(TabCommand)
    case targetsChanged([String])
}

public struct PaneState {
    public private(set) var directory: URL
    private var listing = DirectoryListing([])
    public private(set) var sortOrder: PaneSortOrder = .standard
    public private(set) var entries: [FileEntry] = []
    public private(set) var cursorPath: String?
    public private(set) var selectedPaths: Set<String> = []
    private struct SelectionRange {
        let anchor: String
        let startedWithShift: Bool
        var retainedPaths: Set<String>
    }
    private var selectionRange: SelectionRange?
    package private(set) var ambiguousPaths: Set<String> = []
    package func hasAmbiguousPath(_ path: String) -> Bool { ambiguousPaths.contains(path) }
    public var isSelecting: Bool { selectionRange != nil || !selectedPaths.isEmpty }
    package var hasFileTargets: Bool {
        !selectedPaths.isEmpty || (cursorPath != nil && lostSelection == nil && changedCursorName == nil)
    }
    private var lastSearch = (term: "", direction: SearchDirection.forward)
    public var searchTerm: String { lastSearch.term }
    private var searchInput: (origin: String?, direction: SearchDirection)?
    public private(set) var readError: DirectoryReadError?
    public private(set) var pendingKeys: [KeyStroke] = []
    private var pendingWhileLoading: [KeyStroke] = []
    public var showsHiddenFiles = true
    public var inputMode: InputMode = .navigation {
        didSet { cancelPendingKeys() }
    }
    public let fileSystem: any FileSystem
    private var pendingRead: DirectoryRead?
    private var lastReadPath: String?
    private var visitedPath: String?
    private enum HistoryDirection: Hashable, CaseIterable {
        case back, forward

        var opposite: Self { self == .back ? .forward : .back }
        var unavailable: PaneEffect { self == .back ? .noPreviousDirectory : .noNextDirectory }
    }
    private static let historyLimit = 100
    // どちらの方向も、次に開くフォルダを末尾から取り出す。
    private var history: [HistoryDirection: [DirectoryVisit]] = [:]
    /// 今の一覧に重ねて最後に表示したファイル。一覧から進むと、進む先のフォルダより先にもう一度表示する。
    private var forwardFile: URL?
    /// 履歴の今の位置が、一覧ではなく `forwardFile` の表示か。表示を待つ間も真になる。
    package private(set) var showsFile = false
    private var pendingHistoryRead: (id: UUID, direction: HistoryDirection, sortOrder: PaneSortOrder?)?
    private var queuedHistoryMoves: [HistoryDirection] = []
    private var startupFallback: URL?
    private var changedCursorName: String?
    private var lostSelection: (names: [String], wasSelecting: Bool)?
    public var isLoading: Bool { pendingRead != nil || pendingHistoryRead != nil }
    // 履歴を読んでいる間も、読み終えた後に逆向きへ移る操作を予約できる。
    package var canGoBack: Bool {
        showsFile || history[.back]?.isEmpty == false || pendingHistoryRead?.direction == .forward
    }
    package var canGoForward: Bool {
        (!showsFile && forwardFile != nil) || history[.forward]?.isEmpty == false || pendingHistoryRead?.direction == .back
    }
    package var canGoToParent: Bool { directory.path != "/" }
    public var previewEntry: FileEntry? {
        // 同じ場所の再読込中は直前の行を保つ。フォルダ移動ではnavigateが先に行を空にする。
        guard readError == nil, let index = cursorIndex else { return nil }
        return entries[index]
    }

    public init(directory: URL, fileSystem: any FileSystem) {
        self.directory = directory
        self.fileSystem = fileSystem
    }

    /// 前回の終了時の状態から始める。フォルダが無くなっていたら、読み込むときに一番近い親フォルダへ移す。
    package init(restoring saved: SavedTabs.Pane, home: URL, fileSystem: any FileSystem) {
        self.init(directory: URL(filePath: saved.path, directoryHint: .isDirectory), fileSystem: fileSystem)
        cursorPath = saved.cursorPath
        sortOrder = saved.sortOrder
        showsHiddenFiles = saved.showsHiddenFiles
        startupFallback = home
    }

    package var saved: SavedTabs.Pane {
        SavedTabs.Pane(path: directory.path, cursorPath: cursorPath ?? pendingRead?.preferredPath,
                       sortOrder: sortOrder, showsHiddenFiles: showsHiddenFiles)
    }

    public var cursorIndex: Int? {
        index(of: cursorPath, in: entries)
    }

    private func index(of path: String?, in rows: [FileEntry]) -> Int? {
        guard let path else { return nil }
        return rows.firstIndex { $0.path.utf8.elementsEqual(path.utf8) }
    }

    package func splitCopy() -> Self {
        var copy = Self(directory: directory, fileSystem: fileSystem)
        copy.listing = listing
        copy.entries = listing.standard
        copy.cursorPath = cursorPath ?? pendingRead?.preferredPath
        copy.changedCursorName = changedCursorName
        copy.ambiguousPaths = ambiguousPaths
        copy.showsHiddenFiles = showsHiddenFiles
        copy.lastReadPath = lastReadPath
        copy.startupFallback = startupFallback
        return copy
    }

    /// 編集中のファイルのフォルダを開き、そのファイルにカーソルを合わせる新しいペイン。履歴は空で始める。
    package func copy(focusing file: URL) -> Self {
        var copy = Self(directory: file.deletingLastPathComponent(), fileSystem: fileSystem)
        copy.cursorPath = file.path
        copy.showsHiddenFiles = showsHiddenFiles || file.lastPathComponent.hasPrefix(".")
        return copy
    }

    package mutating func cancelPendingKeys() {
        pendingKeys = []
        pendingWhileLoading = []
    }

    public mutating func placeCursor(at index: Int) {
        guard !isLoading, entries.indices.contains(index) else { return }
        selectRow(at: index)
    }

    package mutating func selectForMenu(at index: Int) {
        guard !isLoading, inputMode == .navigation, entries.indices.contains(index) else { return }
        // v の範囲を確定してからカーソルを移し、選択中の行を減らさない。
        selectionRange = nil
        if !selectedPaths.contains(entries[index].path) { selectedPaths.removeAll() }
        selectRow(at: index)
    }

    package mutating func jump(to index: Int) {
        guard entries.indices.contains(index) else { return }
        // 表示中の行への確定を、進行中の再読み込みが元のカーソルへ戻さないようにする。
        pendingRead?.preferredPath = entries[index].path
        pendingRead?.focusesOperationResult = false
        pendingRead?.focusesPathFile = false
        cancelHistoryRead()
        showsFile = false
        selectRow(at: index)
    }

    package mutating func toggleRow(at index: Int) {
        guard !isLoading, inputMode == .navigation, entries.indices.contains(index) else { return }
        selectionRange = nil
        selectRow(at: index)
        let path = entries[index].path
        setSelected(!selectedPaths.contains(path), path: path)
    }

    package mutating func extendSelection(to index: Int) {
        guard !isLoading, inputMode == .navigation, let current = cursorIndex else { return }
        if selectionRange == nil { startRange(at: current, withShift: true) }
        selectRow(at: min(max(index, 0), entries.count - 1), extending: true)
    }

    private mutating func startRange(at index: Int, withShift: Bool) {
        let path = entries[index].path
        guard !ambiguousPaths.contains(path) else { return }
        selectionRange = SelectionRange(anchor: path, startedWithShift: withShift, retainedPaths: selectedPaths)
    }

    private mutating func selectRow(at index: Int, extending: Bool = false) {
        // 通常の移動で伸びるのは v から始めた範囲だけ。Shift の範囲は選択を残して確定する。
        let finishShift = !extending && selectionRange?.startedWithShift == true
        let moved = cursorPath?.utf8.elementsEqual(entries[index].path.utf8) != true
        cursorPath = entries[index].path
        changedCursorName = nil
        lostSelection = nil
        if finishShift {
            if moved { selectionRange = nil }
            return
        }
        if let selectionRange, let anchor = entries.firstIndex(where: { $0.path == selectionRange.anchor }) {
            let range = min(anchor, index)...max(anchor, index)
            let rangePaths = Set(entries[range].map(\.path)).subtracting(ambiguousPaths)
            selectedPaths = selectionRange.retainedPaths.union(rangePaths)
        }
    }

    public mutating func setSelected(_ selected: Bool, path: String) {
        guard !isLoading else { return }
        if selected {
            // Set<String>で区別できない正規化違いの名前は、別の行まで選択しないよう除く。
            guard !ambiguousPaths.contains(path), entries.contains(where: { $0.path == path }) else { return }
            selectedPaths.insert(path)
        } else {
            selectedPaths.remove(path)
            selectionRange?.retainedPaths.remove(path)
        }
        lostSelection = nil
    }

    public mutating func interpret(_ key: KeyStroke?) -> KeyResult {
        let usesSelectionKeys = isSelecting || lostSelection?.wasSelecting == true
        // 一覧が2打の間に届いても、読み込み中の g を行の操作には引き継がない。
        let pending = !pendingWhileLoading.isEmpty && PaneKeys.canKeepPrefixWhileLoading(pendingWhileLoading, followedBy: key)
            ? pendingWhileLoading : pendingKeys
        // 読み込みを挟んだパスのコピーや差分移動の2打目を単独の操作にしない。
        if !pendingWhileLoading.isEmpty {
            switch PaneKeys.interpret(key, after: pendingWhileLoading, mode: inputMode) {
            case .command(.moveToGitChange):
                cancelPendingKeys()
                return .consumeUntilKeyUp
            case .command(.copyPath):
                cancelPendingKeys()
                return .unhandled
            default: break
            }
        }
        let result = PaneKeys.interpret(key, after: pending, mode: inputMode, isSelecting: usesSelectionKeys)
        cancelPendingKeys()
        if case .pending(let prefix) = result {
            if !isLoading || PaneKeys.canKeepPrefixWhileLoading(prefix) { pendingKeys = prefix }
            else { pendingWhileLoading = prefix }
        }
        return result
    }

    package mutating func beginLocationEntry() {
        cancelHistoryRead()
        inputMode = .textEntry
    }

    public mutating func beginReload(preferredPath: String? = nil, removed: [URL] = []) -> DirectoryRead? {
        // 再アクティブ化が続いても、応答待ちの同じフォルダに同期I/Oを重ねない。
        guard !isLoading, inputMode == .navigation else { return nil }
        return startRead(preferredPath: preferredPath ?? cursorPath, fallbackIndex: cursorIndex ?? 0,
                         removed: removed, focusesResult: preferredPath != nil)
    }

    public mutating func beginReload(preferredPath: String?, afterRemoving removed: [FileReference]) -> DirectoryRead? {
        if !removed.isEmpty {
            let byPath = Dictionary(grouping: removed, by: { $0.url.path })
            for direction in HistoryDirection.allCases {
                for index in history[direction, default: []].indices {
                    let visit = history[direction, default: []][index]
                    guard let path = visit.cursorPath, let files = byPath[path] else { continue }
                    if files.contains(where: { file in
                        visit.cursorEntry?.reference.isSameItem(as: file) ?? path.utf8.elementsEqual(file.url.path.utf8)
                    }) {
                        history[direction, default: []][index].cursorRemovedByOperation = true
                    }
                }
            }
        }
        return beginReload(preferredPath: preferredPath, removed: removed.map(\.url))
    }

    public func targets(draggingRow: Int? = nil) -> [FileReference] {
        guard !isLoading, inputMode == .navigation else { return [] }
        if let row = draggingRow {
            guard entries.indices.contains(row) else { return [] }
            if !selectedPaths.contains(entries[row].path) { return [entries[row].reference] }
        }
        if !selectedPaths.isEmpty {
            return entries.filter { selectedPaths.contains($0.path) }.map(\.reference)
        }
        return cursorIndex.map { [entries[$0].reference] } ?? []
    }

    public mutating func handle(_ command: PaneCommand, pageSize: Int = 1) -> PaneEffect {
        // 行に依存するキーは読み込み中に捨てる。再生すると、次の一覧で別のファイルを開きうる。
        // フォルダを遡る操作と履歴は一覧に頼らない。
        guard inputMode == .navigation, !isLoading || command.canRunWhileLoading else { return .none }
        switch command {
        case .sort(let order):
            sortOrder = order
            pendingHistoryRead?.sortOrder = order
            entries = listing.rows(in: order)
        case .tab(let action): return .tab(action)
        case .jump: return isSelecting ? .none : .jump
        case .keymap: return .keymap
        case .closeOrHide: return .closeOrHide
        case .enterPath: return .enterPath(.selectCurrentPath)
        case .enterEmptyPath: return .enterPath(.empty)
        case .appendPath: return .enterPath(.appendToCurrentPath)
        case .visitFolder: return .visitFolder
        case .gitRepositories: return isSelecting ? .none : .gitRepositories
        case .recentFiles: return .recentFiles
        case .editorHistory: return .editorHistory
        case .findDescendants: return .findDescendants
        case .grep: return .grep
        case .togglePreview: return .togglePreview
        case .toggleHidden:
            showsHiddenFiles.toggle()
            let hidden = showsHiddenFiles ? [] : entries.filter { $0.name.hasPrefix(".") }.map(\.url)
            return .read(startRead(preferredPath: cursorPath, fallbackIndex: cursorIndex ?? 0, removed: hidden))
        case .extendUp, .extendDown:
            if let index = cursorIndex { extendSelection(to: index + (command == .extendUp ? -1 : 1)) }
        case .selectAll:
            selectionRange = nil
            selectedPaths = Set(entries.map(\.path)).subtracting(ambiguousPaths)
            if !selectedPaths.isEmpty { lostSelection = nil }
        case .toggleSelection:
            if selectionRange != nil {
                selectionRange = nil
            } else if let index = cursorIndex, !ambiguousPaths.contains(entries[index].path) {
                startRange(at: index, withShift: false)
                placeCursor(at: index)
            }
        case .cancelSelection:
            endSelection()
            lostSelection?.wasSelecting = false
        case .search, .reverseSearch:
            let direction: SearchDirection = command == .search ? .forward : .backward
            inputMode = .textEntry
            searchInput = (cursorPath, direction)
            return .search(direction)
        case .nextMatch, .previousMatch:
            guard !searchTerm.isEmpty else { return .none }
            let step = lastSearch.direction.step
            guard let index = match(searchTerm, from: cursorIndex ?? 0, step: command == .nextMatch ? step : -step,
                                    includeStart: false) else {
                return .noMatch
            }
            placeCursor(at: index)
        case .copy, .copyPath, .cut, .trash:
            if selectedPaths.isEmpty {
                if let lostSelection { return .targetsChanged(lostSelection.names) }
                if let changedCursorName { return .targetsChanged([changedCursorName]) }
            }
            let files = targets()
            if isSelecting { endSelection() }
            if case .copyPath(let format) = command { return .copyPath(format, files) }
            if command == .cut { return .cut(files) }
            return command == .copy ? .copy(files) : .trash(files)
        case .paste: return .paste
        case .undo: return .undo
        case .redo: return .redo
        case .rename:
            if let changedCursorName { return .targetsChanged([changedCursorName]) }
            guard let index = cursorIndex else { return .none }
            return .rename(entries[index])
        case .create, .createFolder: return .create
        case .back, .forward:
            let direction: HistoryDirection = command == .back ? .back : .forward
            if pendingHistoryRead != nil {
                if queuedHistoryMoves.count < Self.historyLimit { queuedHistoryMoves.append(direction) }
                return .none
            }
            return beginHistoryRead(direction)
        case .parent:
            guard canGoToParent else { break }
            let child = directory.path
            return .read(navigate(to: directory.deletingLastPathComponent(), preferredPath: child))
        case .gitRoot: return .findGitRoot
        case .gitChanges: return isSelecting ? .none : .gitChanges
        case .moveToGitChange(let direction): return .moveToGitChange(direction)
        case .gitView: return isSelecting ? .none : .gitView
        case .openInSplit(let axis):
            guard let index = cursorIndex else { return .none }
            return .openInSplit(axis, entries[index])
        case .open, .enterFolder:
            guard let index = cursorIndex else { break }
            let entry = entries[index]
            guard entry.isDirectory else { return command == .open ? .open(entry.url) : .none }
            return .read(navigate(to: entry.url, preferredPath: nil))
        case .openExternally:
            guard let index = cursorIndex, !entries[index].isDirectory else { return .none }
            return .open(entries[index].url)
        case .down: placeCursor(at: (cursorIndex ?? -1) + 1)
        case .up: placeCursor(at: (cursorIndex ?? 1) - 1)
        case .pageUp, .pageDown:
            guard let index = cursorIndex else { break }
            let rows = min(entries.count, max(1, pageSize))
            placeCursor(at: command == .pageUp ? max(0, index - rows) : min(entries.count - 1, index + rows))
        case .first: placeCursor(at: 0)
        case .last: placeCursor(at: entries.count - 1)
        }
        return .none
    }

    public mutating func updateSearch(_ query: String) -> Bool {
        guard inputMode == .textEntry, let searchInput else { return false }
        if query.isEmpty {
            cursorPath = searchInput.origin
            return true
        }
        // 逆方向では、入力を更新するたびに検索開始時の行のひとつ上から探す。
        let direction = searchInput.direction
        let start = direction == .forward ? cursorIndex : index(of: searchInput.origin, in: entries)
        guard let index = match(query, from: start ?? 0, step: direction.step,
                                includeStart: direction == .forward) else { return false }
        cursorPath = entries[index].path
        return true
    }

    public mutating func finishSearch(committing query: String?) {
        guard let searchInput else { return }
        if let query {
            lastSearch = (query, searchInput.direction)
            // 検索前と同じ行での確定は、外部変更後の対象の選び直しには数えない。
            if let cursorPath, searchInput.origin?.utf8.elementsEqual(cursorPath.utf8) != true, let index = cursorIndex {
                self.cursorPath = searchInput.origin
                placeCursor(at: index)
            }
        } else {
            cursorPath = searchInput.origin
        }
        self.searchInput = nil
        inputMode = .navigation
    }

    private func match(_ query: String, from start: Int, step: Int, includeStart: Bool) -> Int? {
        guard !entries.isEmpty else { return nil }
        for offset in 0..<entries.count {
            let index = (start + step * (offset + (includeStart ? 0 : 1)) + entries.count) % entries.count
            if entries[index].name.nameMatch(query) != nil { return index }
        }
        return nil
    }

    private mutating func endSelection() {
        selectionRange = nil
        selectedPaths.removeAll()
    }

    package mutating func navigate(to destination: PathDestination) -> DirectoryRead {
        switch destination {
        case .directory(let url): return navigate(to: url, preferredPath: nil)
        case .file(let url):
            return navigate(to: url.deletingLastPathComponent(), focusing: url, focusesPathFile: true)
        }
    }

    package mutating func navigate(to destination: URL, focusing item: URL, focusesPathFile: Bool = false) -> DirectoryRead {
        if item.lastPathComponent.hasPrefix(".") { showsHiddenFiles = true }
        return navigate(to: destination, preferredPath: item.path, focusesPathFile: focusesPathFile)
    }

    private mutating func navigate(to destination: URL, preferredPath: String?, focusesPathFile: Bool = false) -> DirectoryRead {
        beginNavigation(to: destination)
        return startRead(preferredPath: preferredPath, fallbackIndex: 0, focusesPathFile: focusesPathFile)
    }

    /// 今のフォルダを読み直して、ファイルにカーソルを合わせる。フォルダは変わらないので、履歴には積まない。
    /// `keepsChange` なら、履歴から戻ったときに見つからなかった項目として、行を選び直すまでゴミ箱などを止める。
    package mutating func reread(focusing item: URL, keepsChange: Bool = false) -> DirectoryRead {
        if item.lastPathComponent.hasPrefix(".") { showsHiddenFiles = true }
        cancelHistoryRead()
        cancelPendingKeys()
        endSelection()
        cursorPath = nil
        if !keepsChange || changedCursorName != item.lastPathComponent { changedCursorName = nil }
        lostSelection = nil
        return startRead(preferredPath: item.path, fallbackIndex: 0, focusesPathFile: true)
    }

    package func readVisitedFolder(at path: String) -> DirectoryRead {
        DirectoryRead(directory: URL(filePath: path, directoryHint: .isDirectory), startupFallback: nil,
                      showsHiddenFiles: showsHiddenFiles, preferredPath: nil, fallbackIndex: 0, fileSystem: fileSystem)
    }

    package mutating func navigate(using request: DirectoryRead, listing: DirectoryRead.Snapshot) {
        beginNavigation(to: request.directory)
        pendingRead = request
        apply(listing)
    }

    /// 今の一覧に重ねてファイルを表示したことを、一覧の次の履歴として残す。フォルダの移動と同じく選択を外す。
    /// `again` なら履歴をたどって表示したので、進む先のフォルダを残す。
    package mutating func visitFile(_ url: URL, again: Bool = false) {
        if !again { history[.forward] = nil }
        forwardFile = url
        showsFile = true
        endSelection()
    }

    /// ファイルの表示から一覧へ戻る。ファイルは次の履歴に残す。表示中か表示を待っていたら真を返す。
    @discardableResult
    package mutating func leaveFile() -> Bool {
        defer { showsFile = false }
        return showsFile
    }

    /// `leaveFile` で戻った位置を、ファイルの表示に直す。
    package mutating func resumeFile() { showsFile = forwardFile != nil }

    /// 表示できなくなったファイルを履歴から外し、その先のフォルダへ進めるようにする。
    package mutating func forgetFile() {
        forwardFile = nil
        showsFile = false
    }

    package mutating func cancelHistoryRead() {
        pendingHistoryRead = nil
        queuedHistoryMoves.removeAll()
    }

    package var isReadingHistory: Bool { pendingHistoryRead != nil }

    private mutating func beginNavigation(to destination: URL) {
        // 一覧から新しく移ると、その先のファイルは破棄する。表示中なら、戻ったときにもう一度表示する。
        if !showsFile { forwardFile = nil }
        let departure = currentVisit()
        forgetFile()
        history[.forward] = nil
        history[.back, default: []].append(departure)
        if history[.back, default: []].count > Self.historyLimit { history[.back]?.removeFirst() }
        cancelHistoryRead()
        cancelPendingKeys()
        move(to: destination)
    }

    private func currentVisit() -> DirectoryVisit {
        // 履歴では標準の並び順に戻るので、項目が消えたときの移動先も標準の行番号で記録する。
        let index = index(of: cursorPath, in: listing.standard)
        return DirectoryVisit(directory: directory, cursorPath: cursorPath ?? pendingRead?.preferredPath,
                              standardCursorIndex: index ?? pendingRead?.fallbackIndex ?? 0,
                              cursorEntry: index.map { listing.standard[$0] },
                              changedCursorName: changedCursorName, lostSelectionNames: lostSelection?.names ?? [],
                              forwardFile: forwardFile, showsFile: showsFile)
    }

    /// ファイルの表示は、その一覧と進む先のフォルダの間の1件として数える。
    private mutating func beginHistoryRead(_ direction: HistoryDirection, sortOrder: PaneSortOrder? = nil) -> PaneEffect {
        if direction == .back, leaveFile() { return .none }
        if direction == .forward, !showsFile, let forwardFile {
            showsFile = true
            return .showFile(forwardFile)
        }
        guard let visits = history[direction], !visits.isEmpty else { return historyEnd(direction) }
        let request = DirectoryHistoryRead(visits: visits, showsHiddenFiles: showsHiddenFiles, fileSystem: fileSystem)
        pendingHistoryRead = (request.id, direction, sortOrder)
        return .readHistory(request)
    }

    /// これ以上移れないとき。ファイルの先が無ければ、表示を待っているファイルを改めて返す。
    private func historyEnd(_ direction: HistoryDirection) -> PaneEffect {
        if showsFile, let forwardFile { return .showFile(forwardFile) }
        return direction.unavailable
    }

    public mutating func apply(_ snapshot: DirectoryHistoryRead.Snapshot) -> PaneEffect? {
        guard let pending = pendingHistoryRead, pending.id == snapshot.requestID else { return nil }
        let direction = pending.direction
        pendingHistoryRead = nil
        guard let destination = snapshot.destination else {
            history[direction] = nil
            return continueHistory(after: historyEnd(direction), sortOrder: pending.sortOrder)
        }
        let departure = currentVisit()
        let visit = history[direction, default: []][destination.index]
        history[direction]?.removeSubrange(destination.index...)
        history[direction.opposite, default: []].append(departure)
        // 履歴では移動先が読み込み後に決まる。待っている間の指定だけを移動先へ渡す。
        move(to: destination.read.directory)
        forwardFile = visit.forwardFile
        showsFile = visit.showsFile
        if let order = pending.sortOrder { sortOrder = order }
        pendingRead = destination.read
        apply(destination.listing)
        lostSelection = visit.lostSelectionNames.isEmpty ? nil : (visit.lostSelectionNames, false)
        if visit.cursorRemovedByOperation, let path = visit.cursorPath, cursorPath?.utf8.elementsEqual(path.utf8) != true {
            changedCursorName = visit.changedCursorName
        } else if let previousEntry = visit.cursorEntry {
            let sameItem = cursorIndex.map { entries[$0].isSameItem(as: previousEntry) } == true
            changedCursorName = sameItem ? visit.changedCursorName : previousEntry.name
        } else if let preferredPath = visit.cursorPath {
            let samePath = !visit.cursorRemovedByOperation && cursorPath?.utf8.elementsEqual(preferredPath.utf8) == true
            changedCursorName = samePath ? visit.changedCursorName : (preferredPath as NSString).lastPathComponent
        }
        let shown = showsFile ? forwardFile.map(PaneEffect.showFile) : nil
        return continueHistory(after: shown ?? .none, sortOrder: pending.sortOrder)
    }

    private mutating func continueHistory(after result: PaneEffect, sortOrder: PaneSortOrder?) -> PaneEffect {
        var effect = result
        while !queuedHistoryMoves.isEmpty {
            let direction = queuedHistoryMoves.removeFirst()
            effect = beginHistoryRead(direction, sortOrder: sortOrder)
            if case .readHistory = effect { break }
        }
        return effect
    }

    private mutating func move(to destination: URL) {
        if !directory.path.utf8.elementsEqual(destination.path.utf8) { sortOrder = .standard }
        directory = destination
        listing = DirectoryListing([])
        entries = []
        cursorPath = nil
        endSelection()
        readError = nil
        startupFallback = nil
        changedCursorName = nil
        lostSelection = nil
    }

    private mutating func startRead(preferredPath: String?, fallbackIndex: Int,
                                    removed: [URL] = [], focusesResult: Bool = false,
                                    focusesPathFile: Bool = false) -> DirectoryRead {
        let prefix = pendingKeys.isEmpty ? pendingWhileLoading : pendingKeys
        pendingWhileLoading = prefix == [KeyStroke("y")] || prefix == [KeyStroke(" ")] ? prefix : []
        // Z の続きは一覧の行に頼らないので、読み込みを挟まないときと同じく続ける。
        pendingKeys = prefix == [KeyStroke("z", modifiers: .shift)] ? prefix : []
        let request = DirectoryRead(directory: directory, startupFallback: startupFallback,
                                    showsHiddenFiles: showsHiddenFiles, preferredPath: preferredPath,
                                    fallbackIndex: fallbackIndex, fileSystem: fileSystem,
                                    removedByOperation: Set(removed.map(\.path)), focusesOperationResult: focusesResult,
                                    focusesPathFile: focusesPathFile)
        pendingRead = request
        return request
    }

    package func hasSameListing(as snapshot: DirectoryRead.Snapshot) -> Bool {
        directory.path.utf8.elementsEqual(snapshot.directory.path.utf8) && readError == snapshot.error
            && listing.standard.elementsEqual(snapshot.listing.standard, by: { $0.hasSameListEntry(as: $1) })
    }

    @discardableResult
    public mutating func apply(_ snapshot: DirectoryRead.Snapshot) -> Bool {
        // 同じ場所へ戻った場合もあるので、パスだけで古い読み込みを採用しない。
        guard let request = pendingRead, request.id == snapshot.requestID else { return false }
        pendingRead = nil
        startupFallback = nil
        if request.startupFallback != nil {
            // 起動時に戻しただけのフォルダを、z の順位を決める移動の回数に数えない。代わりに開いた親フォルダも同じ。
            lastReadPath = snapshot.directory.path
        } else if snapshot.error == nil {
            let path = snapshot.directory.path
            if lastReadPath?.utf8.elementsEqual(path.utf8) != true { visitedPath = path }
            lastReadPath = path
        }
        let oldCursor = cursorIndex.map { entries[$0] }
        if !selectedPaths.isEmpty {
            let oldRows = selectedEntries(in: entries)
            let newRows = selectedEntries(in: snapshot.listing.standard)
            selectedPaths = selectedPaths.filter { path in
                guard let old = oldRows[path] ?? nil, let new = newRows[path] ?? nil else { return false }
                return old.isSameItem(as: new)
            }
            if selectedPaths.isEmpty {
                let names = oldRows.keys.filter { !request.removedByOperation.contains($0) }
                    .map { ($0 as NSString).lastPathComponent }.sorted()
                lostSelection = names.isEmpty ? nil : (names, true)
            }
        }
        // 起動時に無くなっていたフォルダの代わりに開いた親フォルダへ、前回の並び順を引き継がない。
        if !directory.path.utf8.elementsEqual(snapshot.directory.path.utf8) { sortOrder = .standard }
        directory = snapshot.directory
        listing = snapshot.listing
        entries = listing.rows(in: sortOrder)
        var seen: Set<String> = []
        ambiguousPaths = Set(entries.compactMap { seen.insert($0.path).inserted ? nil : $0.path })
        selectionRange?.retainedPaths.formIntersection(selectedPaths)
        if let range = selectionRange, !selectedPaths.contains(range.anchor) {
            // 起点が消えても、前に残した選択を編集中の範囲の起点にはしない。
            let remainingRange = selectedPaths.subtracting(range.retainedPaths)
            selectionRange = entries.first(where: { remainingRange.contains($0.path) })
                .map { SelectionRange(anchor: $0.path, startedWithShift: range.startedWithShift, retainedPaths: range.retainedPaths) }
        }
        readError = snapshot.error
        // 読み込みを始めたあとに選び直した行を、始めたときのファイルへ戻さない。
        cursorPath = (request.focusesPathFile ? snapshot.focusedFilePath : nil) ?? request.preferredPath
        let preferredIndex = cursorIndex
        // 貼った行が既に消えていても、元のカーソル行が残っていれば並び順の変化を追う。
        if preferredIndex == nil { cursorPath = oldCursor?.path }
        let index = preferredIndex ?? cursorIndex ?? min(request.fallbackIndex, entries.count - 1)
        let newCursor = entries.indices.contains(index) ? entries[index] : nil
        cursorPath = newCursor?.path
        // 貼り付け先への移動や外部での削除でも、別の項目まで次の Shift 選択を伸ばさない。
        if selectionRange?.startedWithShift == true, let oldCursor,
           newCursor.map({ oldCursor.isSameItem(as: $0) }) != true {
            selectionRange = nil
        }
        // 外部で項目が消えてカーソルが近くの行へ移っただけでは、その行にddを適用しない。
        // 利用者が行を選ぶか、自分の操作で移動先が決まったときに新しい対象を使う。
        if request.focusesOperationResult, preferredIndex != nil {
            changedCursorName = nil
            lostSelection = nil
        } else if let oldCursor, !request.removedByOperation.contains(oldCursor.path),
                  newCursor.map({ oldCursor.isSameItem(as: $0) }) != true {
            changedCursorName = oldCursor.name
        }
        return true
    }

    package mutating func takeVisitedPath() -> String? {
        defer { visitedPath = nil }
        return visitedPath
    }

    private func selectedEntries(in rows: [FileEntry]) -> [String: FileEntry?] {
        // 同じStringになる名前が複数届いたら、選択をどちらにも引き継がない。
        Dictionary(rows.compactMap { selectedPaths.contains($0.path) ? ($0.path, $0) : nil },
                   uniquingKeysWith: { _, _ in nil })
    }
}
