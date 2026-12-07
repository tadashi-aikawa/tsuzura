import AppKit

final class FileListScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let table = documentView as? NSTableView, table.numberOfColumns == 4 else { return }
        // 縦スクローラーの有無も反映した表示幅から、列間の余白を先に除く。
        let available = floor(max(0, contentView.bounds.width - table.intercellSpacing.width * 4))
        let icon = min(28, floor(available * 0.10))
        let date = min(146, floor(available * 0.44))
        let size = min(76, floor(available * 0.21))
        let widths = [icon, available - icon - date - size, date, size]
        for (column, width) in zip(table.tableColumns, widths) where column.width != width {
            column.width = width
        }
    }
}

final class FileRowView: NSTableRowView {
    private var tableEmphasis = false
    var searching = false {
        didSet {
            if searching != oldValue { super.isEmphasized = searching || tableEmphasis }
        }
    }

    // 検索欄にフォーカスが移っても選択色を保ち、検索後は表が指定した強調状態へ戻す。
    override var isEmphasized: Bool {
        get { super.isEmphasized }
        set {
            tableEmphasis = newValue
            super.isEmphasized = searching || newValue
        }
    }
}
