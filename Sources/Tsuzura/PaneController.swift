import AppKit
import TsuzuraCore

@MainActor
final class PaneController: NSViewController, @MainActor NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private var state: PaneState
    var directoryPath: String { state.directory.path }
    var previewEntry: FileEntry? { state.previewEntry }
    var cursorDidChange: (() -> Void)?
    var togglePreview: (() -> Void)?
    private var readTask: Task<Void, Never>?
    private var historyReadTask: Task<Void, Never>?
    let table = NSTableView()
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let scroll = FileListScrollView()
    private var isRendering = false
    // 分割したときに他方の結果を消さないよう、操作結果はそのペインの下端に出す。
    private let statusLabel = NSTextField(labelWithString: "")
    private let footer = NSStackView()
    private var searchField: NSTextField?
    private var statusMessage = ""
    private let clipboard: FilePasteboard
    private var clipboardChangeCount: Int?
    private var cutFilesByURL: [String: FileReference] = [:]
    private let actions: FileActions
    let operations: PaneOperations
    private var pendingOperationReload: (focus: URL?, removed: [FileReference])?
    private(set) var isOperating = false
    private enum EditKind {
        case rename(FileEntry), create
    }
    private struct NameEdit {
        let kind: EditKind
        let row: Int
        let field: NSTextField
        var insertsRow: Bool { if case .create = kind { true } else { false } }
    }
    private var edit: NameEdit?

    init(state: PaneState, pasteboard: NSPasteboard = .general, operations: PaneOperations = .shared) {
        self.state = state
        self.operations = operations
        actions = FileActions(fileSystem: state.fileSystem)
        clipboard = FilePasteboard(board: pasteboard)
        super.init(nibName: nil, bundle: nil)
        operations.register(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        view = NSView()
        pathLabel.lineBreakMode = .byCharWrapping
        pathLabel.setAccessibilityLabel("現在のフォルダ")
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setAccessibilityLabel("操作結果")
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 2
        footer.addArrangedSubview(statusLabel)
        for subview in [pathLabel, scroll, errorLabel, footer] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            pathLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            pathLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            pathLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            scroll.topAnchor.constraint(equalTo: pathLabel.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            footer.leadingAnchor.constraint(equalTo: pathLabel.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: pathLabel.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            statusLabel.widthAnchor.constraint(equalTo: footer.widthAnchor),
            errorLabel.leadingAnchor.constraint(equalTo: pathLabel.leadingAnchor),
            errorLabel.trailingAnchor.constraint(equalTo: pathLabel.trailingAnchor),
            errorLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8),
        ])

        table.style = .plain
        addColumn("icon", title: "")
        addColumn("name", title: "名前")
        addColumn("modified", title: "更新日時")
        addColumn("size", title: "サイズ")
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.autoresizingMask = [.width]
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.allowsTypeSelect = false
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(chooseClickedRow)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.autohidesScrollers = true
        scroll.documentView = table
        reload()
    }

    private func addColumn(_ id: String, title: String) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.minWidth = 0
        column.resizingMask = []
        table.addTableColumn(column)
    }

    func reload() {
        refreshCutRows()
        guard !isOperating, !state.isLoading, state.inputMode == .navigation else { return }
        if let pending = pendingOperationReload {
            pendingOperationReload = nil
            if let request = state.beginReload(preferredPath: pending.focus?.path, afterRemoving: pending.removed) { load(request) }
        } else if let request = state.beginReload() { load(request) }
    }

    func reloadAfterOperation(focus: URL?, removed: [FileReference]) {
        pendingOperationReload = (focus, (pendingOperationReload?.removed ?? []) + removed)
        reload()
    }

    private func load(_ request: DirectoryRead) {
        historyReadTask?.cancel()
        historyReadTask = nil
        readTask?.cancel()
        // 再読込では表示中の行を保ち、フォルダ移動では直前の行をすぐに消す。
        if pathLabel.stringValue != directoryPath { render() }
        readTask = Task { [weak self] in
            let snapshot = await request.loadInBackground()
            guard let self, !Task.isCancelled, state.apply(snapshot) else { return }
            render()
            readTask = nil
            if pendingOperationReload != nil { reload() }
        }
    }

    private func loadHistory(_ request: DirectoryHistoryRead) {
        historyReadTask = Task { [weak self] in
            let snapshot = await request.loadInBackground()
            guard let self, !Task.isCancelled, let effect = state.apply(snapshot) else { return }
            historyReadTask = nil
            render()
            switch effect {
            case .readHistory(let next): loadHistory(next)
            case .noPreviousDirectory: showNoPreviousDirectory()
            default: break
            }
            if pendingOperationReload != nil { reload() }
        }
    }

    func handle(key: KeyStroke?) -> Bool {
        refreshCutRows()
        guard state.inputMode == .navigation else { return false }
        if !isOperating { setStatus("") }
        switch state.interpret(key) {
        case .unhandled: return false
        case .pending: break
        case .command(let command):
            guard !isOperating, !operations.isUndoing else { return true }
            switch state.handle(command) {
            case .togglePreview: togglePreview?()
            case .noMatch: setStatus("一致する項目がありません")
            case .noPreviousDirectory: showNoPreviousDirectory()
            case .readHistory(let request): loadHistory(request)
            case .search: beginSearch()
            case .quit: NSApp.terminate(nil)
            case .undo:
                guard !operations.isOperating else { return true }
                guard let items = operations.beginUndo() else {
                    setStatus("取り消せる操作がありません")
                    return true
                }
                operate("取り消し中…") {
                    let result = await self.actions.undo(items)
                    let focus = self.operations.finishUndo(startedIn: self, result: result)
                    return OperationResult(message: result.message(in: self.state.directory),
                                           focus: focus, removed: result.removed)
                }
            case .targetsChanged(let names):
                if command == .copy || command == .cut { clipboard.clearOwnedCut() }
                let items = names.map { "「" + $0 + "」" }.joined(separator: "、")
                setStatus("\(names.count)件失敗　\(items)は変更されました。対象の行を選び直してください。")
                reload()
            case .copy(let targets), .cut(let targets):
                let cut = command == .cut
                clipboard.clearOwnedCut()
                refreshCutRows()
                updateRowColors()
                operate(cut ? "切り取り中…" : "コピー中…") {
                    let transfer = await FileIO.run { [actions = self.actions] in actions.transferable(targets) }
                    let report = self.clipboard.write(transfer, cut: cut)
                    self.refreshCutRows()
                    return OperationResult(message: report.message(verb: cut ? "切り取りました" : "コピーしました"))
                }
            case .paste:
                let directory = state.directory
                switch clipboard.takeForPaste() {
                case .unavailable(let reason): setStatus(reason)
                case .move(let files):
                    refreshCutRows()
                    operate("移動中…") {
                        let report = await self.actions.move(files, into: directory)
                        return OperationResult(message: report.message, focus: report.movedDestinations.first,
                                               removed: report.movedSources, undoItems: report.undoItems)
                    }
                case .copy(let sources):
                    operate("貼り付け中…") {
                        let report = await self.actions.paste(sources, into: directory)
                        return OperationResult(message: report.message(verb: "貼り付けました", empty: "クリップボードにファイルがありません"),
                                               focus: report.destinations.first, undoItems: report.undoItems)
                    }
                }
            case .trash(let targets):
                updateRowColors()
                operate("ゴミ箱へ移動中…") {
                    let report = await self.actions.trash(targets)
                    let removed = Set(report.destinations)
                    return OperationResult(message: report.message(verb: "ゴミ箱へ移しました"),
                                           removed: targets.filter { removed.contains($0.url) }, undoItems: report.undoItems)
                }
            case .rename(let entry): beginEditing(.rename(entry))
            case .create: beginEditing(.create)
            case .open(let file):
                if !NSWorkspace.shared.open(file) { NSSound.beep() }
            case .read(let request):
                updateStatus()
                load(request)
            case .none:
                if !state.isLoading { showCursor() }
            }
        }
        return true
    }

    private func showNoPreviousDirectory() {
        setStatus("戻る先のフォルダがありません")
    }

    private func setStatus(_ message: String) {
        statusMessage = message
        updateStatus()
    }

    private func updateStatus() {
        let mode = state.isSelecting ? "選択モード　\(state.selectedPaths.count)件" : ""
        let hidden = state.showsHiddenFiles ? "" : "隠しファイルを非表示"
        let text = [mode, hidden, statusMessage].filter { !$0.isEmpty }.joined(separator: "　")
        statusLabel.stringValue = text.components(separatedBy: .newlines).joined(separator: " ")
        statusLabel.toolTip = text.isEmpty ? nil : text
    }

    private func beginSearch() {
        let field = NSTextField()
        field.placeholderString = "名前を検索"
        field.setAccessibilityLabel("名前を検索")
        field.usesSingleLineMode = true
        field.delegate = self
        searchField = field
        footer.insertArrangedSubview(field, at: 0)
        field.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        if view.window?.makeFirstResponder(field) != true { finishSearch(committing: nil) }
        updateRowColors()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = searchField, notification.object as? NSTextField === field else { return }
        let matched = state.updateSearch(field.currentEditor()?.string ?? field.stringValue)
        setStatus(matched ? "" : "一致する項目がありません")
        showCursor()
    }

    private func finishSearch(committing query: String?) {
        guard let field = searchField else { return }
        searchField = nil
        let matched = query.map { state.updateSearch($0) } ?? true
        state.finishSearch(committing: query)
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
        table.reloadData()
        table.scrollRowToVisible(row)
        _ = table.view(atColumn: table.column(withIdentifier: .init("name")), row: row, makeIfNecessary: true)
        guard let window = view.window, window.makeFirstResponder(field) else {
            closeEditor()
            setStatus("名前の入力を開始できませんでした")
            return
        }
        if case .rename(let entry) = kind, let editor = field.currentEditor() {
            let stem = entry.isDirectory ? entry.name : (entry.name as NSString).deletingPathExtension
            editor.selectedRange = NSRange(location: 0, length: stem.utf16.count)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // IMEの変換確定・取り消しはフィールドエディタに任せ、確定済みの入力だけを操作に渡す。
        guard !textView.hasMarkedText() else { return false }
        if control === searchField {
            switch commandSelector {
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
            guard !operations.isUndoing else { return true }
            let name = textView.string
            closeEditor()
            switch edit.kind {
            case .rename(let entry):
                guard !entry.name.utf8.elementsEqual(name.utf8) else {
                    reload()
                    return true
                }
                operate("改名中…") {
                    let result = await self.actions.rename(entry.reference, to: name)
                    return OperationResult(message: result.message(verb: "改名しました"), focus: result.destinations.first,
                                           undoItems: result.undoItems)
                }
            case .create:
                let directory = state.directory
                operate("作成中…") {
                    let result = await self.actions.create(name, in: directory)
                    return OperationResult(message: result.message(verb: "作成しました"), focus: result.destinations.first,
                                           undoItems: result.undoItems)
                }
            }
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        // mouseDownが行を決めるまでは編集行と選択を保ち、最初のクリックは取り消しだけに使う。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.searchField === field {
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

    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pboard: NSPasteboard) -> Bool {
        guard !isOperating, let row = rowIndexes.first else { return false }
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
    }

    private func operate(_ progress: String, _ work: @escaping @MainActor () async -> OperationResult) {
        // 書き込み中のペインに次の操作や再読込を重ねず、完了時に1回だけ結果の行を復元する。
        isOperating = true
        setStatus(progress)
        Task {
            let result = await work()
            operations.history.record(result.undoItems)
            isOperating = false
            setStatus(result.message)
            reloadAfterOperation(focus: result.focus, removed: result.removed)
        }
    }

    private func render() {
        // reloadDataによる一時的な選択変更が、Coreで復元したカーソルを上書きしないようにする。
        isRendering = true
        defer { isRendering = false }
        pathLabel.stringValue = state.directory.path
        let wasShowingError = scroll.isHidden
        errorLabel.stringValue = state.readError?.message ?? ""
        errorLabel.isHidden = state.readError == nil
        scroll.isHidden = state.readError != nil
        table.reloadData()
        showCursor()
        if wasShowingError, !scroll.isHidden, let window = table.window,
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

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !isRendering, state.inputMode == .navigation, !isOperating {
            state.placeCursor(at: table.selectedRow)
            cursorChanged()
        }
    }

    @objc private func chooseClickedRow() {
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
        updateRowColors()
        updateStatus()
        cursorDidChange?()
    }

    private func updateRowColors() {
        table.enumerateAvailableRowViews { rowView, row in self.color(rowView, at: row) }
    }

    private func refreshCutRows() {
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
        (rowView as? FileRowView)?.searching = searchField != nil
        var index = row
        if let edit, edit.insertsRow, row >= edit.row { index = row == edit.row ? -1 : row - 1 }
        let entry = state.entries.indices.contains(index) ? state.entries[index] : nil
        let selected = entry.map { state.selectedPaths.contains($0.path) } ?? false
        let cut = entry.flatMap { cutFilesByURL[$0.path]?.isSameItem(as: $0.reference) } ?? false
        rowView.alphaValue = cut ? 0.5 : 1
        rowView.backgroundColor = selected ? NSColor.systemTeal.withAlphaComponent(0.22) : .clear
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
        let reused = tableView.makeView(withIdentifier: id, owner: self)
        if id.rawValue == "icon" {
            let icon = reused as? NSImageView ?? NSImageView()
            icon.identifier = id
            icon.imageScaling = .scaleProportionallyDown
            icon.image = NSWorkspace.shared.icon(forFile: entry.path)
            return icon
        }
        let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        label.lineBreakMode = id.rawValue == "name" ? .byTruncatingTail : .byTruncatingMiddle
        switch id.rawValue {
        case "name": label.stringValue = entry.name
        case "modified": label.stringValue = entry.modificationDate?.formatted(date: .numeric, time: .shortened) ?? ""
        case "size":
            label.alignment = .right
            label.stringValue = entry.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        default: return nil
        }
        return label
    }
}
