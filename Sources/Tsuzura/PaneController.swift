import AppKit
import TsuzuraCore

@MainActor
final class PaneController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private var state: PaneState
    var directoryPath: String { state.directory.path }
    private var readTask: Task<Void, Never>?
    let table = NSTableView()
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private var isRendering = false

    init(state: PaneState) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        view = NSView()
        pathLabel.lineBreakMode = .byCharWrapping
        pathLabel.setAccessibilityLabel("現在のフォルダ")
        for subview in [pathLabel, scroll, errorLabel] {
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
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            errorLabel.leadingAnchor.constraint(equalTo: pathLabel.leadingAnchor),
            errorLabel.trailingAnchor.constraint(equalTo: pathLabel.trailingAnchor),
            errorLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8),
        ])

        table.style = .plain
        addColumn("icon", title: "", width: 30)
        addColumn("name", title: "名前", width: 400)
        addColumn("modified", title: "更新日時", width: 180)
        addColumn("size", title: "サイズ", width: 100)
        // 長い名前に残りの幅を使い、アイコンと数値の列幅を保つ。
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.allowsTypeSelect = false
        table.delegate = self
        table.dataSource = self
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        reload()
    }

    private func addColumn(_ id: String, title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.minWidth = id == "name" ? 100 : width
        column.width = width
        column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : []
        table.addTableColumn(column)
    }

    func reload() {
        if let request = state.beginReload() { load(request) }
    }

    private func load(_ request: DirectoryRead) {
        readTask?.cancel()
        // 再読込では表示中の行を保ち、フォルダ移動では直前の行をすぐに消す。
        if pathLabel.stringValue != directoryPath { render() }
        readTask = Task { [weak self] in
            let snapshot = await request.loadInBackground()
            guard let self, !Task.isCancelled, state.apply(snapshot) else { return }
            render()
            readTask = nil
        }
    }

    func handle(key: KeyStroke?) -> Bool {
        switch state.interpret(key) {
        case .unhandled: return false
        case .pending: break
        case .command(let command):
            switch state.handle(command) {
            case .open(let file):
                if !NSWorkspace.shared.open(file) { NSSound.beep() }
            case .read(let request): load(request)
            case .none:
                if !state.isLoading { showCursor() }
            }
        }
        return true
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
        guard let index = state.cursorIndex else {
            table.deselectAll(nil)
            return
        }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !isRendering { state.placeCursor(at: table.selectedRow) }
    }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        // 読み込み中も表が最初のレスポンダーでいられるよう、ユーザーの行選択だけを止める。
        state.isLoading ? tableView.selectedRowIndexes : proposed
    }

    func numberOfRows(in tableView: NSTableView) -> Int { state.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let entry = state.entries[row]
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
        label.lineBreakMode = .byTruncatingMiddle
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
