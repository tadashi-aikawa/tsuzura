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
    private let table = NSTableView()
    private var names: [String] = []
    private var lineBreakMode: NSLineBreakMode = .byTruncatingTail
    private lazy var listHeight = heightAnchor.constraint(equalToConstant: 0)
    var chooseRow: ((Int) -> Void)?
    var numberOfCandidates: Int { names.count }
    var selectedRow: Int? { table.selectedRow >= 0 ? table.selectedRow : nil }

    init() {
        super.init(frame: .zero)
        setAccessibilityLabel("パスの補完候補")
        borderType = .lineBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        table.style = .plain
        table.headerView = nil
        table.refusesFirstResponder = true
        table.allowsTypeSelect = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autoresizingMask = [.width]
        table.intercellSpacing = .zero
        table.rowHeight = 20
        let column = NSTableColumn(identifier: .init("folder"))
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(rowClicked)
        documentView = table
        listHeight.isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ names: [String], lineBreakMode: NSLineBreakMode = .byTruncatingTail) {
        self.names = names
        self.lineBreakMode = lineBreakMode
        table.reloadData()
        table.deselectAll(nil)
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
        listHeight.constant = CGFloat(min(6, names.count)) * table.rowHeight + 2
        isHidden = names.isEmpty
    }

    func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func rowClicked() {
        guard names.indices.contains(table.clickedRow) else { return }
        chooseRow?(table.clickedRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { names.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("folder")
        let label = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        label.lineBreakMode = lineBreakMode
        label.stringValue = names[row]
        return label
    }
}
