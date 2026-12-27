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

    /// macOS 27では、欄より長い文字列を編集するとエディターの幅が左の余白のぶん足りず、末尾のカーソルが見える範囲の外に出る。
    /// そのとき `firstRect(forCharacterRange:)` が空の矩形を返し、日本語入力などにカーソルの位置が伝わらないので、左右に1 ptずつ足す。
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        setEditorInset(1)
        return true
    }

    override func textDidEndEditing(_ notification: Notification) {
        setEditorInset(0)
        super.textDidEndEditing(notification)
    }

    override func abortEditing() -> Bool {
        setEditorInset(0)
        return super.abortEditing()
    }

    /// エディターはウィンドウの入力欄で共用するので、編集を終えるときに戻す。
    private func setEditorInset(_ width: CGFloat) {
        (currentEditor() as? NSTextView)?.textContainerInset = NSSize(width: width, height: 0)
    }

    private(set) var showsUnsavedMark = false

    func show(path: String, active: Bool, unsaved: Bool = false) {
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
        // 長いパスは先頭から省略するので、末尾のファイル名に続けて表示する。
        showsUnsavedMark = unsaved
        if unsaved {
            value.append(NSAttributedString(string: "  ●", attributes: [
                .font: base, .foregroundColor: PaneStyle.gitModified,
            ]))
        }
        setSingleLineText(value)
        copiedRange = nil
    }

    /// `yp`・`yr` でコピーした部分の後ろを光らせる。表示の文字列の範囲。
    var copiedRange: NSRange? {
        didSet { if oldValue != copiedRange { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { super.draw(dirtyRect) }
        guard !isEditable, let copiedRange, let cell, NSMaxRange(copiedRange) <= attributedStringValue.length else { return }
        let text = attributedStringValue
        let title = cell.titleRect(forBounds: bounds)
        // 先頭を省略して表示している間は、文字の位置を表示と対応させられないので光らせない。
        guard ceil(text.size().width) <= title.width else { return }
        let start = text.attributedSubstring(from: NSRange(location: 0, length: copiedRange.location)).size().width
        let width = text.attributedSubstring(from: copiedRange).size().width
        let chip = NSRect(x: title.minX + start - 2, y: floor(bounds.midY - 9), width: ceil(width) + 4, height: 18)
        PaneStyle.yank.setFill()
        NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
    }

    /// 表示の文字列のうち、`suffix` で終わる部分の範囲。対応しなければ nil。
    func displayedRange(ofSuffix suffix: String) -> NSRange? {
        let text = stringValue as NSString
        guard !suffix.isEmpty, text.hasSuffix(suffix) else { return nil }
        let length = (suffix as NSString).length
        // パス要素の途中から光らせない。
        let location = text.length - length
        guard location == 0 || text.character(at: location - 1) == 47 else { return nil }
        return NSRange(location: location, length: length)
    }
}

final class PathInputRing: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 5.5, yRadius: 5.5)
        // pushの送信中は、背後を暗くするパネルに重ねて出す。
        PaneStyle.list.setFill()
        ring.fill()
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
    private let gitColumn = NSTableColumn(identifier: .init(GitStatusField.columnID))
    private var showsGitMarks = false
    private var gitDirectory: URL?
    private var gitTask: Task<Void, Never>?
    private var statuses: [Data: GitItemStatus] = [:]
    private var gitStatus: GitFolderStatus?
    private var ambiguousPaths: Set<String> = []
    private var candidates: [PathCandidate] = []
    private(set) var words: [String] = []
    private var areDirectories = true
    private var fileNameFirst = false
    private var lineBreakMode: NSLineBreakMode = .byTruncatingTail
    private lazy var listHeight = heightAnchor.constraint(equalToConstant: 0)
    var chooseRow: ((Int) -> Void)?
    var availableHeight: (() -> CGFloat)?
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
        table.rowHeight = PaneFont.listRowHeight
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFonts),
                                               name: PaneFont.didChange(.list), object: nil)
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
        let dateWidth = modifiedColumn.isHidden ? 0 : min(ceil(92 * PaneFont.fileMetadata.pointSize / 12) + 10, floor(width * 0.45))
        let iconWidth: CGFloat = iconColumn.isHidden ? 0 : (showsGitMarks ? 24 : 34)
        let markWidth = showsGitMarks ? GitStatusField.columnWidth : 0
        let nameWidth = max(0, width - markWidth - iconWidth - dateWidth)
        if iconColumn.width != iconWidth { iconColumn.width = iconWidth }
        if !modifiedColumn.isHidden, modifiedColumn.width != dateWidth { modifiedColumn.width = dateWidth }
        if nameColumn.width != nameWidth { nameColumn.width = nameWidth }
    }

    func show(_ candidates: [PathCandidate], areDirectories: Bool = true,
              lineBreakMode: NSLineBreakMode = .byTruncatingTail, gitDirectory: URL? = nil, fileNameFirst: Bool = false) {
        // 絞り込みや途中経過で行が入れ替わっても、同じパスの印は次の結果が届くまで保つ。
        if let previous = self.gitDirectory,
           gitDirectory?.path.utf8.elementsEqual(previous.path.utf8) != true || candidates.isEmpty {
            statuses = [:]
        }
        let needsGitMarks = gitDirectory != nil || candidates.contains { $0.gitStatus != nil }
        if !showsGitMarks, needsGitMarks {
            gitColumn.width = GitStatusField.columnWidth
            gitColumn.resizingMask = []
            table.addTableColumn(gitColumn)
            table.moveColumn(table.numberOfColumns - 1, toColumn: 0)
        } else if showsGitMarks, !needsGitMarks {
            table.removeTableColumn(gitColumn)
        }
        showsGitMarks = needsGitMarks
        self.gitDirectory = gitDirectory
        self.candidates = candidates
        self.areDirectories = areDirectories
        self.fileNameFirst = fileNameFirst
        self.lineBreakMode = lineBreakMode
        modifiedColumn.isHidden = !candidates.contains { $0.modificationDate != nil }
        reload()
        updateGitMarks()
    }

    func setGitStatus(_ status: GitFolderStatus?, ambiguousPaths: Set<String>) {
        gitStatus = status
        self.ambiguousPaths = ambiguousPaths
        updateGitMarks()
    }

    private func updateGitMarks() {
        gitTask?.cancel()
        guard let gitDirectory, !candidates.isEmpty else { return }
        guard let gitStatus else {
            if !statuses.isEmpty { applyGitMarks([:]) }
            return
        }
        gitTask = Task { [weak self, candidates, ambiguousPaths] in
            guard !Task.isCancelled else { return }
            let statuses = await gitStatus.candidateStatuses(candidates, in: gitDirectory, ambiguousPaths: ambiguousPaths)
            guard !Task.isCancelled else { return }
            self?.applyGitMarks(statuses)
        }
    }

    private func applyGitMarks(_ statuses: [Data: GitItemStatus]) {
        self.statuses = statuses
        // 候補を読み直すと選択とスクロール位置が戻るので、表示中のセルだけを更新する。
        table.enumerateAvailableRowViews { rowView, row in
            (rowView as? FileRowView)?.updateGitStatus(self.status(at: row), in: self.table)
        }
    }

    private func status(at row: Int) -> GitItemStatus? {
        guard candidates.indices.contains(row) else { return nil }
        if let status = candidates[row].gitStatus { return status }
        guard !statuses.isEmpty else { return nil }
        return statuses[Data(candidates[row].path.utf8)]
    }

    func show(words: [String]) {
        self.words = words
        reload()
    }

    @objc private func refreshFonts() {
        let selected = selectedRow
        table.rowHeight = PaneFont.listRowHeight
        reload()
        if let selected { select(selected) }
    }

    private func reload() {
        table.reloadData()
        table.deselectAll(nil)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        // 候補は隣のペインにも重ねる。大きなフォントのときは一度に見せる行数を減らす。
        let rows: Int
        if let height = availableHeight?() {
            rows = min(6, max(1, Int((height - 10) / table.rowHeight)))
        } else {
            rows = min(6, max(1, Int(6 * 26 / PaneFont.listRowHeight)))
        }
        listHeight.constant = numberOfCandidates == 0 ? 0 : CGFloat(min(rows, numberOfCandidates)) * table.rowHeight + 10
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
        if tableColumn === gitColumn { return table.gitStatusCell(status(at: row), owner: self) }
        if tableColumn === iconColumn, candidates.indices.contains(row), candidates[row].isGitRoot {
            let rootID = NSUserInterfaceItemIdentifier("gitRoot")
            let icon = tableView.makeView(withIdentifier: rootID, owner: self) as? GitRootIconView ?? GitRootIconView()
            icon.identifier = rootID
            return icon
        }
        let cellID = fileNameFirst && tableColumn === nameColumn ? NSUserInterfaceItemIdentifier("fileCandidate") : id
        let reused = tableView.makeView(withIdentifier: cellID, owner: self)
        if icons == nil {
            guard words.indices.contains(row), tableColumn === nameColumn else { return nil }
            let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
            label.identifier = id
            label.font = PaneFont.list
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
        if tableColumn === modifiedColumn {
            let label = reused as? NSTextField ?? NSTextField(labelWithString: "")
            label.identifier = id
            label.alignment = .right
            label.lineBreakMode = .byTruncatingMiddle
            label.font = PaneFont.fileMetadata
            label.stringValue = candidate.modificationDate.map(FileListDate.string) ?? ""
            return label
        } else {
            let text = NSMutableAttributedString(string: candidate.displayPath, attributes: [.font: PaneFont.list])
            for range in candidate.matches {
                text.addAttribute(.font, value: PaneFont.listBold, range: range)
            }
            if fileNameFirst {
                let view = reused as? FileCandidateView ?? FileCandidateView()
                view.identifier = cellID
                view.show(text)
                return view
            }
            let label = reused as? FileNameField ?? FileNameField(labelWithString: "")
            label.identifier = id
            label.isGitIgnored = status(at: row) == .ignored
            label.lineBreakMode = lineBreakMode
            label.setSingleLineText(text)
            return label
        }
    }
}

final class FileCandidateView: NSView {
    let name = NSTextField(labelWithString: "")
    let folder = NSTextField(labelWithString: "")
    private var selected = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        name.lineBreakMode = .byTruncatingMiddle
        folder.lineBreakMode = .byTruncatingHead
        addSubview(name)
        addSubview(folder)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ path: NSAttributedString) {
        // 照合範囲は元のパスのUTF-16位置。強調してから分けると、親と名前にまたがる一致も保てる。
        let slash = (path.string as NSString).range(of: "/", options: .backwards)
        let start = slash.location == NSNotFound ? 0 : NSMaxRange(slash)
        let parentLength = start == 0 ? 0 : max(1, start - 1)
        let fileName = path.attributedSubstring(from: NSRange(location: start, length: path.length - start))
        let parent = path.attributedSubstring(from: NSRange(location: 0, length: parentLength))
        name.setSingleLineText(NSMutableAttributedString(attributedString: fileName))
        folder.setSingleLineText(NSMutableAttributedString(attributedString: parent))
        toolTip = path.string
        needsLayout = true
    }

    func updateTextColor(selected: Bool) {
        self.selected = selected
        name.textColor = selected ? .white : .labelColor
        folder.textColor = selected ? .white : .secondaryLabelColor
        folder.alphaValue = effectiveAppearance.hasHighContrast ? 1 : (selected ? 0.82 : 0.75)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTextColor(selected: selected)
    }

    override func layout() {
        super.layout()
        // 同名の長いファイルも見分けられるよう、親フォルダの末尾を残す。
        let parentWidth = min(ceil(folder.intrinsicContentSize.width), floor(bounds.width / 3))
        // 属性付き文字列が収まる幅に、テキストセルの左右の余白を加える。
        let nameWidth = ceil(name.attributedStringValue.size().width) + 6
        let width = min(max(0, bounds.width - parentWidth - 6), nameWidth)
        name.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        let x = width + 6
        folder.frame = NSRect(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
    }
}

final class GitRootIconView: NSImageView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        image = GitIcons.repository
        setAccessibilityLabel("Gitの作業ツリーのルート")
        toolTip = "Gitの作業ツリーのルート"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}
