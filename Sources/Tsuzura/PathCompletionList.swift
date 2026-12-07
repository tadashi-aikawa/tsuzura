import AppKit

final class PathField: NSTextField {
    var beginEditing: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if isEditable { super.mouseDown(with: event) }
        else { beginEditing?() }
    }

    func setEditing(_ editing: Bool) {
        isEditable = editing
        isSelectable = editing
        isBezeled = editing
        drawsBackground = editing
        usesSingleLineMode = true
        lineBreakMode = editing ? .byClipping : .byTruncatingHead
    }
}

final class PathCompletionList: NSScrollView, @MainActor NSTableViewDataSource, NSTableViewDelegate {
    struct Candidate {
        let path: String
        let name: String
        var modificationDate: Date? = nil
    }

    private let icons: FileIconCache
    private let table = NSTableView()
    private let iconColumn = NSTableColumn(identifier: .init("icon"))
    private let nameColumn = NSTableColumn(identifier: .init("folder"))
    private let modifiedColumn = NSTableColumn(identifier: .init("modified"))
    private var candidates: [Candidate] = []
    private var areDirectories = true
    private var lineBreakMode: NSLineBreakMode = .byTruncatingTail
    private lazy var listHeight = heightAnchor.constraint(equalToConstant: 0)
    var chooseRow: ((Int) -> Void)?
    var numberOfCandidates: Int { candidates.count }
    var selectedRow: Int? { table.selectedRow >= 0 ? table.selectedRow : nil }
    var selectedPath: String? {
        guard let selectedRow, candidates.indices.contains(selectedRow) else { return nil }
        return candidates[selectedRow].path
    }

    init(icons: FileIconCache) {
        self.icons = icons
        super.init(frame: .zero)
        setAccessibilityLabel("パスの補完候補")
        borderType = .lineBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        // ペイン一覧と同じplainスタイルの既定の行高でアイコンの高さをそろえる。
        table.style = .plain
        table.headerView = nil
        table.refusesFirstResponder = true
        table.allowsTypeSelect = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.autoresizingMask = [.width]
        table.intercellSpacing = .zero
        for column in [iconColumn, nameColumn, modifiedColumn] {
            column.minWidth = 0
            column.resizingMask = []
            table.addTableColumn(column)
        }
        modifiedColumn.isHidden = true
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(rowClicked)
        documentView = table
        listHeight.isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func tile() {
        super.tile()
        let width = floor(contentView.bounds.width)
        let dateWidth = modifiedColumn.isHidden ? 0 : min(136, floor(width * 0.45))
        let iconWidth = FileIconView.columnWidth(for: width)
        let nameWidth = max(0, width - iconWidth - dateWidth)
        if iconColumn.width != iconWidth { iconColumn.width = iconWidth }
        if !modifiedColumn.isHidden, modifiedColumn.width != dateWidth { modifiedColumn.width = dateWidth }
        if nameColumn.width != nameWidth { nameColumn.width = nameWidth }
    }

    func show(_ candidates: [Candidate], areDirectories: Bool = true,
              lineBreakMode: NSLineBreakMode = .byTruncatingTail) {
        self.candidates = candidates
        self.areDirectories = areDirectories
        self.lineBreakMode = lineBreakMode
        modifiedColumn.isHidden = !candidates.contains { $0.modificationDate != nil }
        table.reloadData()
        table.deselectAll(nil)
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
        listHeight.constant = CGFloat(min(6, candidates.count)) * table.rowHeight + 2
        isHidden = candidates.isEmpty
        tile()
    }

    func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func chooseRow(at windowPoint: NSPoint, hit: NSView) -> Bool {
        guard hit.isDescendant(of: table) else { return false }
        let row = table.row(at: table.convert(windowPoint, from: nil))
        guard candidates.indices.contains(row) else { return false }
        chooseRow?(row)
        return true
    }

    @objc private func rowClicked() {
        guard candidates.indices.contains(table.clickedRow) else { return }
        chooseRow?(table.clickedRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { candidates.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, candidates.indices.contains(row) else { return nil }
        let candidate = candidates[row]
        let reused = tableView.makeView(withIdentifier: id, owner: self)
        if tableColumn === iconColumn {
            let icon = reused as? FileIconView ?? FileIconView(icons: icons)
            icon.identifier = id
            icon.show(path: candidate.path, isDirectory: areDirectories)
            return icon
        }
        let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        if tableColumn === modifiedColumn {
            label.alignment = .right
            label.lineBreakMode = .byTruncatingMiddle
            label.stringValue = candidate.modificationDate?.formatted(date: .numeric, time: .shortened) ?? ""
        } else {
            label.lineBreakMode = lineBreakMode
            label.stringValue = candidate.name
        }
        return label
    }
}
