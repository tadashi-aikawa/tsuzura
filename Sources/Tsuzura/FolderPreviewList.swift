import AppKit
import TsuzuraCore

@MainActor
final class FolderPreviewList: NSObject, @MainActor NSTableViewDataSource, NSTableViewDelegate {
    let scroll = FileListScrollView()
    private let table = FolderPreviewTable()
    private let icons = FileIconCache(isLowPriority: true)
    private var directory: URL?
    private var items: [FolderPreviewListing.Item] = []
    private var ambiguousNames: Set<String> = []
    private var marks: GitDirectoryMarks?
    private var message: String?
    var hasItems: Bool { !items.isEmpty }

    override init() {
        super.init()
        table.configureList()
        table.addColumn(GitStatusField.columnID, title: "")
        table.addColumn("icon", title: "")
        table.addColumn("name", title: "名前")
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        scroll.configureList(table: table)
    }

    func clear() {
        directory = nil
        items = []
        ambiguousNames = []
        marks = nil
        message = nil
        table.reloadData()
        scroll.contentView.scroll(to: .zero)
    }

    func show(_ result: Result<FolderPreviewListing, DirectoryReadError>, at directory: URL) {
        self.directory = directory
        switch result {
        case .success(let listing):
            items = listing.items
            let remaining = listing.totalCount - items.count
            message = items.isEmpty ? "空のフォルダ" : (remaining > 0 ? "ほか \(remaining) 件" : nil)
        case .failure(let error):
            items = []
            let reason = error.detail.components(separatedBy: .newlines).joined(separator: " ")
            message = "フォルダを読めません。\(reason)"
        }
        var seen: Set<String> = []
        ambiguousNames = Set(items.compactMap { seen.insert($0.name).inserted ? nil : $0.name })
        icons.invalidate()
        table.reloadData()
    }

    func updateGitMarks(_ marks: GitDirectoryMarks?) {
        let marks = marks.flatMap { $0.isEmpty ? nil : $0 }
        guard self.marks != nil || marks != nil else { return }
        self.marks = marks
        let markColumn = table.indexOfColumn(GitStatusField.columnID)
        let nameColumn = table.indexOfColumn("name")
        table.enumerateAvailableRowViews { rowView, row in
            guard self.items.indices.contains(row) else { return }
            let status = self.status(for: self.items[row])
            (rowView.view(atColumn: markColumn) as? GitStatusField)?.showStatus(status)
            if let name = rowView.view(atColumn: nameColumn) as? FileNameField {
                self.color(name, for: status)
            }
        }
    }

    private func status(for item: FolderPreviewListing.Item) -> GitItemStatus? {
        marks?.status(of: item.name, isDirectory: item.isDirectory && !item.isSymbolicLink,
                      allowsPrecomposedName: !ambiguousNames.contains(item.name))
    }

    private func color(_ name: FileNameField, for status: GitItemStatus?) {
        name.isGitIgnored = status == .ignored
        name.textColor = name.isGitIgnored ? PaneStyle.gitIgnored : .labelColor
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count + (message == nil ? 0 : 1)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier.rawValue else { return nil }
        if row == items.count, let message {
            guard column == "name" else { return nil }
            let label = table.nameCell(message, owner: self)
            label.isGitIgnored = false
            label.textColor = .secondaryLabelColor
            label.toolTip = message
            return label
        }
        let item = items[row]
        if column == GitStatusField.columnID {
            return table.gitStatusCell(status(for: item), owner: self)
        }
        if column == "icon", let directory {
            let path = directory.appending(component: item.name,
                                           directoryHint: item.isDirectory ? .isDirectory : .notDirectory).path
            return table.iconCell(path: path, isDirectory: item.isDirectory, cache: icons, owner: self)
        }
        let label = table.nameCell(item.name, owner: self)
        color(label, for: status(for: item))
        label.toolTip = nil
        return label
    }
}

private final class FolderPreviewTable: FileTableView {
    override var acceptsFirstResponder: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { _ in self } }
    override func mouseDown(with event: NSEvent) {
        (window?.windowController as? BrowserWindowController)?.focusActivePaneTable()
    }
}
