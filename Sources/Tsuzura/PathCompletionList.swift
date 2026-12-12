import AppKit
import TsuzuraCore

extension NSTextField {
    /// 呼び出し時の lineBreakMode を段落スタイルに写すため、先にフィールドの lineBreakMode を設定する。
    func setSingleLineText(_ text: NSMutableAttributedString) {
        // 属性付き文字列では、フィールドだけに省略位置を指定しても描画に反映されない。
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreakMode
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        attributedStringValue = text
    }
}

final class PathField: NSTextField {
    var beginEditing: (() -> Void)?
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    let ring = PathInputRing()
    lazy var leadingInset = leadingAnchor.constraint(equalTo: ring.leadingAnchor)
    private lazy var trailingInset = trailingAnchor.constraint(equalTo: ring.trailingAnchor)
    private lazy var displayTrailing = trailingAnchor.constraint(lessThanOrEqualTo: ring.trailingAnchor)
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isEditable ? hit : self
    }

    func setEditing(_ editing: Bool) {
        isEditable = editing
        isSelectable = editing
        isBezeled = false
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 13)
        textColor = .labelColor
        usesSingleLineMode = true
        lineBreakMode = editing ? .byClipping : .byTruncatingHead
        cell?.isScrollable = editing
        leadingInset.constant = editing ? 7 : 0
        trailingInset.constant = editing ? -7 : 0
        trailingInset.isActive = isEditable
        displayTrailing.isActive = !isEditable
        ring.isHidden = !editing
    }

    func show(path: String, active: Bool) {
        let base = NSFont.systemFont(ofSize: 13)
        let value = NSMutableAttributedString(string: path, attributes: [.font: base, .foregroundColor: NSColor.secondaryLabelColor])
        let ns = path as NSString
        let slash = ns.range(of: "/", options: .backwards)
        let start = slash.location == NSNotFound || path == "/" ? 0 : NSMaxRange(slash)
        for index in 0..<ns.length where ns.character(at: index) == 47 {
            value.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: index, length: 1))
        }
        value.addAttributes([.font: NSFont.systemFont(ofSize: 13, weight: active ? .semibold : .regular),
                             .foregroundColor: active ? NSColor.labelColor : .secondaryLabelColor],
                            range: NSRange(location: start, length: ns.length - start))
        setSingleLineText(value)
    }

}

final class PathInputRing: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 5.5, yRadius: 5.5)
        (effectiveAppearance.hasHighContrast ? PaneStyle.mode : PaneStyle.inputRing).setStroke()
        ring.lineWidth = 3
        ring.stroke()
    }
}

final class PathCompletionList: NSView, @MainActor NSTableViewDataSource, NSTableViewDelegate {
    private let icons: FileIconCache?
    private let table = FileTableView()
    private let scroll = NSScrollView()
    var documentView: NSView? { scroll.documentView }
    private let iconColumn = NSTableColumn(identifier: .init("icon"))
    private let nameColumn = NSTableColumn(identifier: .init("name"))
    private let modifiedColumn = NSTableColumn(identifier: .init("modified"))
    private var candidates: [PathCandidate] = []
    private(set) var words: [String] = []
    private var areDirectories = true
    private var lineBreakMode: NSLineBreakMode = .byTruncatingTail
    private lazy var listHeight = heightAnchor.constraint(equalToConstant: 0)
    var chooseRow: ((Int) -> Void)?
    var numberOfCandidates: Int { icons == nil ? words.count : candidates.count }
    var selectedRow: Int? { table.selectedRow >= 0 ? table.selectedRow : nil }
    var selectedPath: String? { selectedCandidate?.path }
    var selectedCandidate: PathCandidate? {
        guard let selectedRow, candidates.indices.contains(selectedRow) else { return nil }
        return candidates[selectedRow]
    }

    init(icons: FileIconCache? = nil) {
        self.icons = icons
        super.init(frame: .zero)
        setAccessibilityLabel(icons == nil ? "本文の語の補完候補" : "パスの補完候補")
        wantsLayer = true
        layer?.cornerRadius = 9
        clipsToBounds = false
        let dropShadow = NSShadow()
        dropShadow.shadowOffset = NSSize(width: 0, height: -10)
        dropShadow.shadowBlurRadius = 30
        dropShadow.shadowColor = NSColor.black.withAlphaComponent(0.2)
        shadow = dropShadow
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)
        table.style = .plain
        table.rowHeight = 26
        table.backgroundColor = PaneStyle.candidates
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
        iconColumn.isHidden = icons == nil
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(rowClicked)
        scroll.documentView = table
        listHeight.isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = PaneStyle.candidates.cgColor
        layer?.borderWidth = effectiveAppearance.hasHighContrast ? 1 : 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 5, y: 5, width: max(0, bounds.width - 10), height: max(0, bounds.height - 10))
        let width = floor(scroll.contentView.bounds.width)
        let dateWidth = modifiedColumn.isHidden ? 0 : min(102, floor(width * 0.45))
        let iconWidth: CGFloat = iconColumn.isHidden ? 0 : 34
        let nameWidth = max(0, width - iconWidth - dateWidth)
        if iconColumn.width != iconWidth { iconColumn.width = iconWidth }
        if !modifiedColumn.isHidden, modifiedColumn.width != dateWidth { modifiedColumn.width = dateWidth }
        if nameColumn.width != nameWidth { nameColumn.width = nameWidth }
    }

    func show(_ candidates: [PathCandidate], areDirectories: Bool = true,
              lineBreakMode: NSLineBreakMode = .byTruncatingTail) {
        self.candidates = candidates
        self.areDirectories = areDirectories
        self.lineBreakMode = lineBreakMode
        modifiedColumn.isHidden = !candidates.contains { $0.modificationDate != nil }
        reload(maxRows: 6)
    }

    func show(words: [String], maxRows: Int) {
        self.words = words
        reload(maxRows: maxRows)
    }

    private func reload(maxRows: Int) {
        table.reloadData()
        table.deselectAll(nil)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        listHeight.constant = numberOfCandidates == 0 ? 0 : CGFloat(min(maxRows, numberOfCandidates)) * table.rowHeight + 10
        isHidden = numberOfCandidates == 0
        needsLayout = true
    }

    func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func chooseRow(at windowPoint: NSPoint, hit: NSView) -> Bool {
        guard hit.isDescendant(of: table) else { return false }
        let row = table.row(at: table.convert(windowPoint, from: nil))
        guard (0..<numberOfCandidates).contains(row) else { return false }
        chooseRow?(row)
        return true
    }

    @objc private func rowClicked() {
        guard (0..<numberOfCandidates).contains(table.clickedRow) else { return }
        chooseRow?(table.clickedRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { numberOfCandidates }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("candidateRow")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? FileRowView ?? FileRowView()
        view.identifier = id
        view.backgroundColor = .clear
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let reused = tableView.makeView(withIdentifier: id, owner: self)
        if icons == nil {
            guard words.indices.contains(row), tableColumn === nameColumn else { return nil }
            let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
            label.identifier = id
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
            label.stringValue = words[row]
            return label
        }
        guard candidates.indices.contains(row) else { return nil }
        let candidate = candidates[row]
        if tableColumn === iconColumn, let icons {
            let icon = reused as? FileIconView ?? FileIconView(icons: icons)
            icon.identifier = id
            icon.show(path: candidate.path, isDirectory: candidate.isDirectory ?? areDirectories)
            return icon
        }
        let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        if tableColumn === modifiedColumn {
            label.alignment = .right
            label.lineBreakMode = .byTruncatingMiddle
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.stringValue = candidate.modificationDate.map(FileListDate.string) ?? ""
        } else {
            label.lineBreakMode = lineBreakMode
            let text = NSMutableAttributedString(string: candidate.displayPath, attributes: [.font: NSFont.systemFont(ofSize: 13)])
            for range in candidate.matches {
                text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 13), range: range)
            }
            label.setSingleLineText(text)
        }
        return label
    }
}
