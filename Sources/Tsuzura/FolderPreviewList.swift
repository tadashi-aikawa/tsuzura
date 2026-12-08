import AppKit
import TsuzuraCore

@MainActor
final class FolderPreviewList: NSObject, @MainActor NSTableViewDataSource, NSTableViewDelegate {
    let scroll = FileListScrollView()
    private let table = FolderPreviewTable()
    private let icons = FileIconCache(isLowPriority: true)
    private var directory: URL?
    private var items: [FolderPreviewListing.Item] = []
    private var message: String?

    override init() {
        super.init()
        table.configureList()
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
        icons.invalidate()
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count + (message == nil ? 0 : 1)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier.rawValue else { return nil }
        if row == items.count, let message {
            guard column == "name" else { return nil }
            let label = table.nameCell(message, owner: self)
            label.textColor = .secondaryLabelColor
            label.toolTip = message
            return label
        }
        let item = items[row]
        if column == "icon", let directory {
            let path = directory.appending(component: item.name,
                                           directoryHint: item.isDirectory ? .isDirectory : .notDirectory).path
            return table.iconCell(path: path, isDirectory: item.isDirectory, cache: icons, owner: self)
        }
        let label = table.nameCell(item.name, owner: self)
        label.textColor = .labelColor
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
