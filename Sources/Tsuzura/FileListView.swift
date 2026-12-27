import AppKit
import CoreText
import TsuzuraCore
import UniformTypeIdentifiers

@MainActor
enum FileListDate {
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }
    private static let recent = formatter("M/d H:mm")
    private static let older = formatter("yyyy/M/d")

    static func string(_ date: Date) -> String {
        let sameYear = Calendar.autoupdatingCurrent.isDate(date, equalTo: Date(), toGranularity: .year)
        return (sameYear ? recent : older).string(from: date)
    }
}

enum FileListSize {
    static func string(_ size: Int) -> String {
        if size < 1000 { return "\(size) B" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

final class FolderNavigationButton: NSButton {
    static let size: CGFloat = 22
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var acceptsFirstResponder: Bool { false }
    let key: KeyStroke
    private var hovered = false { didSet { updateTint() } }
    override var isEnabled: Bool { didSet { updateTint() } }

    init(_ name: String, shortcut: String, symbol: String, key: KeyStroke) {
        self.key = key
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: symbol == "arrow.up" ? 12.5 : 13, weight: .medium))
        toolTip = "\(name) (\(shortcut))"
        setAccessibilityLabel(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow,
            .inVisibleRect], owner: self, userInfo: nil))
        updateTint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { hovered = false }
    func updateHover(at point: NSPoint) {
        hovered = window?.isKeyWindow == true && !isHiddenOrHasHiddenAncestor && bounds.contains(convert(point, from: nil))
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
    }

    private func updateTint() {
        contentTintColor = isEnabled ? (hovered ? .labelColor : .secondaryLabelColor) : .tertiaryLabelColor
    }
}

final class PaneFileTableView: FileTableView {
    // 「編集」の標準アクションは一覧がファーストレスポンダーの間だけ引き受ける。
    private var activePane: PaneController? {
        guard let window = window as? BrowserWindow, window.firstResponder === self, window.keymap == nil,
              let pane = dataSource as? PaneController, pane.isActivePane else { return nil }
        return pane
    }

    /// ⌘を押しても、AppKitに送り側の操作を `.generic` だけへ絞らせない。絞られると、⌘でのコピーを `.copy` で示せない。
    override func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        _ = (dataSource as? PaneController)?.followDrag(sender)
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        // NSTableViewは、指す行と送り側の許可が同じ間はvalidateDropを呼ばず、前の答えを返す。
        // 前の答えが使えなくなったときは、重ね始めたときと同じ問い合わせで問い直す。
        let asksAgain = (dataSource as? PaneController)?.followDrag(sender) == true
        return asksAgain ? super.draggingEntered(sender) : super.draggingUpdated(sender)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        let command: PaneCommand
        switch item.action {
        case #selector(NSText.copy(_:)): command = .copy
        case #selector(NSText.cut(_:)): command = .cut
        case #selector(NSText.paste(_:)): command = .paste
        case #selector(NSText.selectAll(_:)): command = .selectAll
        case #selector(undoFiles(_:)):
            if window?.firstResponder !== self { return window?.validateUserInterfaceItem(item) == true }
            command = .undo
        default: return super.validateUserInterfaceItem(item)
        }
        return activePane?.canPerformListEdit(command) == true
    }

    private func fileTarget(for sender: Any?) -> PaneController? {
        guard let pane = activePane, pane.acceptsStandardFileAction(from: sender) else { return nil }
        return pane
    }

    @objc func copy(_ sender: Any?) {
        guard let pane = fileTarget(for: sender), let browser = window?.windowController as? BrowserWindowController,
              !pane.copySelection(from: browser.preview) else { return }
        _ = pane.handle(key: KeyStroke("c", modifiers: .command))
    }

    @objc func cut(_ sender: Any?) { _ = fileTarget(for: sender)?.handle(key: KeyStroke("x", modifiers: .command)) }
    @objc func paste(_ sender: Any?) { _ = fileTarget(for: sender)?.handle(key: KeyStroke("v", modifiers: .command)) }
    @objc(undo:) func undoFiles(_ sender: Any?) {
        // 名前のフィールドエディタからも表を経由してウィンドウへ undo: が届く。
        guard window?.firstResponder === self else {
            _ = nextResponder?.tryToPerform(#selector(undoFiles(_:)), with: sender)
            return
        }
        _ = fileTarget(for: sender)?.handle(key: KeyStroke("z", modifiers: .command))
    }

    override func selectAll(_ sender: Any?) { _ = activePane?.handle(key: KeyStroke("a", modifiers: .command)) }

    override func mouseDown(with event: NSEvent) {
        if !handleListClick(event) { super.mouseDown(with: event) }
    }

    func handleListClick(_ event: NSEvent) -> Bool {
        guard let pane = dataSource as? PaneController else { return false }
        // NSTableView がカーソルを移す前に、Shift の起点と ⌘ の切り替え対象を決める。
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let index = row(at: convert(event.locationInWindow, from: nil))
        if flags.isEmpty {
            return pane.handleRowClick(index, count: event.clickCount)
        }
        pane.cancelRowClick()
        if flags == .shift || flags == .command {
            return pane.selectClickedRow(index, extending: flags == .shift)
        }
        return false
    }
}

class FileTableView: NSTableView {
    func configureList() {
        style = .plain
        headerView = nil
        rowHeight = PaneFont.listRowHeight
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFonts),
                                               name: PaneFont.didChange(.list), object: nil)
        intercellSpacing = .zero
        backgroundColor = PaneStyle.list
        columnAutoresizingStyle = .noColumnAutoresizing
        autoresizingMask = [.width]
        allowsColumnReordering = false
        allowsTypeSelect = false
    }

    @objc private func refreshFonts() {
        rowHeight = PaneFont.listRowHeight
        enclosingScrollView?.tile()
        // 名前の入力中に設定が届いても、編集中のセルと選択を破棄しない。
        enumerateAvailableRowViews { rowView, _ in
            for (index, column) in self.tableColumns.enumerated() {
                guard let label = rowView.view(atColumn: index) as? NSTextField else { continue }
                switch column.identifier.rawValue {
                case "name":
                    label.font = PaneFont.list
                    label.currentEditor()?.font = PaneFont.list
                case "modified", "size": label.font = PaneFont.fileMetadata
                default: break
                }
            }
        }
        if selectedRow >= 0 { scrollRowToVisible(selectedRow) }
    }

    func addColumn(_ id: String, title: String) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.minWidth = 0
        column.resizingMask = []
        addTableColumn(column)
    }

    func indexOfColumn(_ id: String) -> Int { column(withIdentifier: NSUserInterfaceItemIdentifier(id)) }

    func nameCell(_ name: String, owner: AnyObject) -> FileNameField {
        let id = NSUserInterfaceItemIdentifier("name")
        let label = makeView(withIdentifier: id, owner: owner) as? FileNameField ?? FileNameField(labelWithString: "")
        label.identifier = id
        label.font = PaneFont.list
        label.lineBreakMode = .byTruncatingTail
        label.stringValue = name
        return label
    }

    func gitStatusCell(_ status: GitItemStatus?, owner: AnyObject) -> GitStatusField {
        let id = NSUserInterfaceItemIdentifier(GitStatusField.columnID)
        let mark = makeView(withIdentifier: id, owner: owner) as? GitStatusField ?? GitStatusField(labelWithString: "")
        mark.identifier = id
        mark.font = PaneFont.gitStatus
        mark.alignment = .center
        mark.showStatus(status)
        return mark
    }

    func iconCell(path: String, isDirectory: Bool, contentType: UTType? = nil, cache: FileIconCache,
                  owner: AnyObject) -> FileIconView {
        let id = NSUserInterfaceItemIdentifier("icon")
        let icon = makeView(withIdentifier: id, owner: owner) as? FileIconView ?? FileIconView(icons: cache)
        icon.identifier = id
        icon.show(path: path, isDirectory: isDirectory, contentType: contentType)
        return icon
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var rect = super.frameOfCell(atColumn: column, row: row)
        guard !rect.isEmpty else { return rect }
        switch tableColumns[column].identifier.rawValue {
        case "icon":
            let inset: CGFloat = column == 0 ? 10 : 2
            return NSRect(x: rect.minX + inset, y: floor(rect.midY - 8), width: 16, height: 16)
        case GitStatusField.columnID:
            rect.origin.x += GitStatusField.leadingInset
            rect.size.width = GitStatusField.width
            return rect.insetBy(dx: 0, dy: 3)
        default:
            break
        }
        if tableColumns[column] === tableColumns.last(where: { !$0.isHidden }) { rect.size.width = max(0, rect.width - 10) }
        return rect.insetBy(dx: 0, dy: 3)
    }
}

final class GitStatusField: NSTextField {
    static let columnID = "gitStatusMark"
    static let leadingInset: CGFloat = 4
    static let width: CGFloat = 14
    static let columnWidth = leadingInset + width

    private(set) var isIgnored = false
    private var normalColor = NSColor.labelColor

    func showStatus(_ status: GitItemStatus?) {
        isIgnored = status == .ignored
        stringValue = switch status {
        case .modified: "M"
        case .added: "A"
        case .untracked: "?"
        case .conflict: "U"
        case .descendantChanged: "•"
        case .ignored: "I"
        case nil: ""
        }
        normalColor = switch status {
        case .modified, .descendantChanged: PaneStyle.gitModified
        case .added: PaneStyle.gitAdded
        case .untracked: PaneStyle.gitUntracked
        case .conflict: PaneStyle.gitConflict
        case .ignored: PaneStyle.gitIgnoredMark
        case nil: .labelColor
        }
        updateTextColor(cursorColor: nil)
    }

    func updateTextColor(cursorColor: NSColor?) {
        if isIgnored {
            textColor = cursorColor == .white ? PaneStyle.gitIgnoredMarkOnCursor : normalColor
        } else {
            textColor = cursorColor ?? normalColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !stringValue.isEmpty, let font, let textColor, let context = NSGraphicsContext.current?.cgContext else { return }
        let mark = NSAttributedString(string: stringValue, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor.cgColor,
        ])
        let line = CTLineCreateWithAttributedString(mark)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)

        // 横はラベルと同じく文字送りで中央にそろえ、原点を整数 pt に丸める。
        // 字形を行の中央へ置くベースラインを、ディスプレイの画素にそろえる。
        let direction: CGFloat = isFlipped ? -1 : 1
        var baseline = convertToBacking(NSPoint(x: 0, y: bounds.midY - direction * glyphBounds.midY))
        baseline.y.round()
        let textMatrix = context.textMatrix
        context.saveGState()
        context.translateBy(x: 0, y: convertFromBacking(baseline).y)
        context.scaleBy(x: 1, y: direction)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: (bounds.midX - width / 2).rounded(), y: 0)
        CTLineDraw(line, context)
        context.restoreGState()
        context.textMatrix = textMatrix
    }
}

final class FileNameField: NSTextField {
    var isGitIgnored = false
    var searchQuery = "" {
        didSet { if oldValue != searchQuery { needsDisplay = true } }
    }

    var jumpMatch: RowJump.Match? {
        didSet { if oldValue != nil || jumpMatch != nil { needsDisplay = true } }
    }

    /// `yf`・`yp`・`yr` でコピーした名前の文字の後ろを光らせる。
    var showsCopiedText = false {
        didSet { if oldValue != showsCopiedText { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsCopiedText, jumpMatch == nil, let nameCell = cell?.copy() as? NSTextFieldCell {
            let name = NSMutableAttributedString(attributedString: attributedStringValue)
            name.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: name.length))
            nameCell.attributedStringValue = name
            let title = nameCell.titleRect(forBounds: bounds)
            let width = min(ceil(nameCell.cellSize(forBounds: bounds).width), bounds.width)
            let height = max(18, bounds.height - 2)
            let chip = NSRect(x: title.minX - 1, y: floor(bounds.midY - height / 2), width: width + 2, height: height)
            PaneStyle.yank.setFill()
            NSBezierPath(roundedRect: chip.intersection(bounds), xRadius: 4, yRadius: 4).fill()
            nameCell.draw(withFrame: bounds, in: self)
            return
        }
        if !searchQuery.isEmpty, jumpMatch == nil {
            var highlighted: NSMutableAttributedString?
            stringValue.forEachNameMatch(searchQuery) { range in
                if highlighted == nil { highlighted = NSMutableAttributedString(attributedString: attributedStringValue) }
                let cursor = textColor == .white || textColor == PaneStyle.gitIgnoredOnCursor
                highlighted?.addAttributes([.foregroundColor: cursor ? NSColor.black : .labelColor,
                                            .backgroundColor: cursor ? PaneStyle.jumpCursorMatch : PaneStyle.editorMatch],
                                           range: range)
            }
            if let highlighted, let nameCell = cell?.copy() as? NSTextFieldCell {
                nameCell.attributedStringValue = highlighted
                nameCell.draw(withFrame: bounds, in: self)
                return
            }
        }
        guard let match = jumpMatch, let nameCell = cell?.copy() as? NSTextFieldCell else { super.draw(dirtyRect); return }
        let labelBackground = match.isEnterTarget ? PaneStyle.jumpEnterBackground : PaneStyle.jumpLabel
        let labelForeground = match.isEnterTarget ? PaneStyle.jumpEnterForeground : NSColor.black
        let name = NSMutableAttributedString(attributedString: attributedStringValue)
        if match.isEnterTarget {
            name.addAttributes([.foregroundColor: labelForeground, .backgroundColor: labelBackground], range: match.range)
        } else {
            name.addAttributes([.foregroundColor: textColor == .white ? PaneStyle.jumpCursorMatch : PaneStyle.jumpMatch,
                                .underlineStyle: NSUnderlineStyle.single.rawValue], range: match.range)
        }
        nameCell.attributedStringValue = name
        let labelWidth: CGFloat = 18
        let gap: CGFloat = 4
        var nameRect = bounds
        if match.label != nil { nameRect.size.width = max(0, nameRect.width - labelWidth - gap) }
        nameCell.draw(withFrame: nameRect, in: self)
        guard let label = match.label else { return }
        let x = nameRect.minX + min(ceil(nameCell.cellSize.width), nameRect.width) + gap
        let rect = NSRect(x: x, y: floor(bounds.midY - 9), width: labelWidth, height: 18)
        labelBackground.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        let key = NSAttributedString(string: String(label), attributes: [
            .font: PaneFont.jumpLabel, .foregroundColor: labelForeground,
        ])
        key.draw(at: NSPoint(x: floor(rect.midX - key.size().width / 2), y: floor(rect.midY - key.size().height / 2)))
    }
}

final class FileListScrollView: NSScrollView {
    func configureList(table: FileTableView) {
        backgroundColor = PaneStyle.list
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        autohidesScrollers = true
        documentView = table
    }

    override func tile() {
        super.tile()
        guard let table = documentView as? FileTableView else { return }
        let available = floor(contentView.bounds.width)
        if table.numberOfColumns == 3 {
            let names = max(0, available - GitStatusField.columnWidth - 24)
            let widths: [CGFloat] = [GitStatusField.columnWidth, 24, names]
            for (column, width) in zip(table.tableColumns, widths) where column.width != width { column.width = width }
            return
        }
        guard table.numberOfColumns == 5 else { return }
        let scale = PaneFont.fileMetadata.pointSize / 12
        let hideSize = (superview?.bounds.width ?? 0) < 380 + max(0, scale - 1) * 154
        let sizeColumn = table.tableColumns[table.indexOfColumn("size")]
        if sizeColumn.isHidden != hideSize { sizeColumn.isHidden = hideSize }
        let size: CGFloat = hideSize ? 0 : ceil(62 * scale)
        let mark = GitStatusField.columnWidth
        let icon: CGFloat = 24
        // 左の余白に収まらなかった印の幅は、最小幅付近では更新日時から取る。
        let dateReduction = hideSize ? min(mark + icon - 34, max(0, 214 - available)) : 0
        let date = min(ceil(92 * scale) - dateReduction, max(0, available - mark - icon - size - 66))
        let widths: [CGFloat] = [mark, icon, max(0, available - mark - icon - date - size - 10),
                                 hideSize ? date + 10 : date, size + 10]
        for (column, width) in zip(table.tableColumns, widths) where !column.isHidden && column.width != width {
            column.width = width
        }
    }
}

@MainActor
final class FileIconCache {
    struct Key: Hashable {
        let path: Data
        let isDirectory: Bool
    }

    struct Entry {
        let image: NSImage?
        let generation: UInt64
    }

    private static let capacity = 256
    private var entries: [Key: Entry] = [:]
    private var accessOrder: [Key] = []
    let loader: FileIconLoader
    let isLowPriority: Bool
    private(set) var generation: UInt64 = 0

    init(loader: FileIconLoader = .shared, isLowPriority: Bool = false) {
        self.loader = loader
        self.isLowPriority = isLowPriority
    }

    subscript(key: Key) -> Entry? {
        guard let entry = entries[key] else { return nil }
        markRecentlyUsed(key)
        return entry
    }

    // 再読込中の表示にも使うため、取得済み画像は次の結果が届くまで残す。
    func invalidate() { generation = loader.nextGeneration() }

    func store(_ image: NSImage?, for key: Key, generation: UInt64) {
        guard generation == self.generation else { return }
        if entries[key] == nil, entries.count == Self.capacity {
            entries.removeValue(forKey: accessOrder.removeFirst())
        }
        entries[key] = Entry(image: image, generation: generation)
        markRecentlyUsed(key)
    }

    private func markRecentlyUsed(_ key: Key) {
        if let index = accessOrder.firstIndex(of: key) { accessOrder.remove(at: index) }
        accessOrder.append(key)
    }
}

@MainActor
final class FileIconLoader {
    static let shared = FileIconLoader()
    private nonisolated static let readQueue = DispatchQueue(label: "com.tadashi-aikawa.tsuzura.icons",
                                                             qos: .utility, attributes: .concurrent)

    private struct Request {
        let id = UUID()
        let path: String
        var listeners: [Listener] = []
        var timeoutTask: Task<Void, Never>?
    }

    private struct Listener {
        weak var subscription: Subscription?
    }

    final class Subscription {
        let generation: UInt64
        let isLowPriority: Bool
        let receive: (NSImage?) -> Void

        init(generation: UInt64, isLowPriority: Bool, receive: @escaping (NSImage?) -> Void) {
            self.generation = generation
            self.isLowPriority = isLowPriority
            self.receive = receive
        }
    }

    private let sleep: @Sendable (Duration) async throws -> Void
    private let read: @Sendable (String) async -> NSImage?
    private var requests: [FileIconCache.Key: Request] = [:]
    private var queued: [FileIconCache.Key] = []
    private(set) var occupiedSlots = 0
    private var unfinishedReads = 0
    private var unfinishedLowPriorityReads = 0
    private var generation: UInt64 = 0

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         read: @escaping @Sendable (String) async -> NSImage? = FileIconLoader.readIcon(at:)) {
        self.sleep = sleep
        self.read = read
    }

    private nonisolated static func readIcon(at path: String) async -> NSImage? {
        await withCheckedContinuation { continuation in
            readQueue.async {
                guard FileManager.default.fileExists(atPath: path) else {
                    continuation.resume(returning: nil)
                    return
                }
                let icon = NSWorkspace.shared.icon(forFile: path)
                continuation.resume(returning: icon.isValid ? icon : nil)
            }
        }
    }

    func nextGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }

    func load(path: String, key: FileIconCache.Key, generation: UInt64, isLowPriority: Bool = false,
              receive: @escaping (NSImage?) -> Void) -> Subscription {
        let subscription = Subscription(generation: generation, isLowPriority: isLowPriority, receive: receive)
        let listener = Listener(subscription: subscription)
        if requests[key] == nil { queued.append(key) }
        requests[key, default: Request(path: path)].listeners.removeAll { $0.subscription == nil }
        requests[key, default: Request(path: path)].listeners.append(listener)
        startQueuedReads()
        return subscription
    }

    private func startQueuedReads() {
        // ビューが離れても実行中の読み込みは残し、同じパスの要求を重ねない。
        queued.removeAll { key in
            guard requests[key]?.listeners.contains(where: { $0.subscription != nil }) != true else { return false }
            requests[key] = nil
            return true
        }
        while occupiedSlots < 4, unfinishedReads < 16, !queued.isEmpty {
            let firstRegular = queued.firstIndex { key in
                requests[key]?.listeners.contains { $0.subscription?.isLowPriority == false } == true
            }
            let isLowPriority = firstRegular == nil
            // プレビューの取得がタイムアウトしたあとも、ペイン用の未完了枠を確保する。
            if isLowPriority, unfinishedLowPriorityReads > 0 { break }
            let key = queued.remove(at: firstRegular ?? queued.startIndex)
            guard let request = requests[key] else { continue }
            let (id, path) = (request.id, request.path)
            let startedIn = generation
            occupiedSlots += 1
            unfinishedReads += 1
            if isLowPriority { unfinishedLowPriorityReads += 1 }
            requests[key]?.timeoutTask = Task { [weak self, sleep] in
                do { try await sleep(.seconds(2)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                releaseSlot(for: key, id: id)
                startQueuedReads()
            }
            Task { [weak self, read] in
                let icon = await read(path)
                if isLowPriority { self?.unfinishedLowPriorityReads -= 1 }
                self?.finish(key, id: id, icon: icon, startedIn: startedIn)
            }
        }
    }

    private func releaseSlot(for key: FileIconCache.Key, id: UUID) {
        // タイムアウトでも取得は残し、完了時に同じ枠を二重に返さない。
        guard let request = requests[key], request.id == id, let timeoutTask = request.timeoutTask else { return }
        requests[key]?.timeoutTask = nil
        timeoutTask.cancel()
        occupiedSlots -= 1
    }

    private func finish(_ key: FileIconCache.Key, id: UUID, icon: NSImage?, startedIn: UInt64) {
        defer { startQueuedReads() }
        guard let request = requests[key], request.id == id else { return }
        releaseSlot(for: key, id: id)
        unfinishedReads -= 1
        requests[key] = nil
        // 再読込より前に始まった取得が終わってから、同じパスの新しいアイコンを読む。
        let newer = request.listeners.filter { ($0.subscription?.generation ?? 0) > startedIn }
        if !newer.isEmpty {
            requests[key] = Request(path: request.path, listeners: newer)
            queued.append(key)
        }
        for listener in request.listeners {
            guard let subscription = listener.subscription, subscription.generation <= startedIn else { continue }
            subscription.receive(icon)
        }
    }
}

final class PasteMarkView: NSView {
    var rim: NSColor = .white {
        didSet { if rim != oldValue { needsDisplay = true } }
    }
    var overlay: NSColor? {
        didSet { if overlay != oldValue { needsDisplay = true } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        rim.setFill()
        outline.fill()
        if let overlay {
            overlay.setFill()
            outline.fill()
        }
        PaneStyle.pasteMark.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()
    }
}

final class SelectionMarkView: NSView {
    var rim: NSColor = PaneStyle.fileSelection {
        didSet { if rim != oldValue { needsDisplay = true } }
    }
    var onCursor = false {
        didSet { if onCursor != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        rim.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        (onCursor ? NSColor.white : PaneStyle.mode).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        let check = NSBezierPath()
        check.move(to: NSPoint(x: 3.5, y: 6))
        check.line(to: NSPoint(x: 5.3, y: 7.8))
        check.line(to: NSPoint(x: 8.7, y: 4))
        check.lineWidth = 1.5
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        (onCursor ? PaneStyle.cursor : PaneStyle.list).setStroke()
        check.stroke()
    }
}

final class FileIconView: NSImageView {
    private var pasteMark: PasteMarkView?
    private var selectionMark: SelectionMarkView?
    private let icons: FileIconCache
    private var key: FileIconCache.Key?
    private var fallbackType: UTType = .item
    private var showsFallback = false
    private var generation: UInt64?
    private var subscription: FileIconLoader.Subscription?

    init(icons: FileIconCache) {
        self.icons = icons
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyDown
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setSelectionMark(rim: NSColor?, onCursor: Bool) {
        guard let rim else {
            selectionMark?.removeFromSuperview()
            selectionMark = nil
            return
        }
        if selectionMark == nil {
            clipsToBounds = false
            let mark = SelectionMarkView(frame: .zero)
            addSubview(mark)
            selectionMark = mark
            needsLayout = true
        }
        selectionMark?.rim = rim
        selectionMark?.onCursor = onCursor
    }

    func setPasteMark(rim: NSColor?, overlay: NSColor?) {
        guard let rim else {
            pasteMark?.removeFromSuperview()
            pasteMark = nil
            return
        }
        if pasteMark == nil {
            // アイコンの取得や差し替えに影響されず、右上の角から1 pt内側に中心を置く。
            clipsToBounds = false
            let mark = PasteMarkView(frame: .zero)
            addSubview(mark)
            pasteMark = mark
            needsLayout = true
        }
        pasteMark?.rim = rim
        pasteMark?.overlay = overlay
    }

    override func layout() {
        super.layout()
        pasteMark?.frame = NSRect(x: bounds.maxX - 6, y: isFlipped ? bounds.minY - 4 : bounds.maxY - 6,
                                  width: 10, height: 10)
        // 右下から2 pt内側。右上の貼り付けの印との間に2 pt残す。
        selectionMark?.frame = NSRect(x: bounds.maxX - 8, y: isFlipped ? bounds.maxY - 8 : bounds.minY - 4,
                                      width: 12, height: 12)
    }

    func show(path: String, isDirectory: Bool, contentType: UTType? = nil) {
        let key = FileIconCache.Key(path: Data(path.utf8), isDirectory: isDirectory)
        let generation = icons.generation
        let cached = icons[key]
        let changedItem = self.key != key
        let type = contentType ?? (isDirectory ? .folder : .item)
        let changedType = fallbackType != type
        fallbackType = type
        guard changedItem || self.generation != generation else {
            if changedType, showsFallback { display(nil) }
            return
        }
        subscription = nil
        self.key = key
        self.generation = generation

        if let cachedImage = cached?.image {
            display(cachedImage)
        } else if changedItem || cached?.generation == generation || (changedType && showsFallback) {
            display(nil)
        }
        guard cached?.generation != generation else { return }

        subscription = icons.loader.load(path: path, key: key, generation: generation,
                                         isLowPriority: icons.isLowPriority) { [weak self] resolved in
            guard let self, self.key == key, self.generation == generation else { return }
            icons.store(resolved, for: key, generation: generation)
            display(resolved)
            subscription = nil
        }
    }

    private func display(_ resolved: NSImage?) {
        showsFallback = resolved == nil
        let next = resolved ?? NSWorkspace.shared.icon(for: fallbackType)
        if image !== next { image = next }
    }
}

class FileRowView: NSTableRowView {
    private var tableEmphasis = false
    var paneActive = true {
        didSet {
            guard oldValue != paneActive else { return }
            updateEmphasis()
            if isSelected { updateCursor() }
        }
    }
    var searching = false {
        didSet {
            if searching != oldValue { updateEmphasis() }
        }
    }
    var inputActive = false {
        didSet { if oldValue != inputActive && isSelected { updateCursor() } }
    }
    override var isSelected: Bool {
        didSet { if oldValue != isSelected { updateCursor() } }
    }
    // 重ねた演出の色が明るい間は、カーソル行でも白い文字をやめて読めるようにする。
    private var usesWhiteText: Bool { isSelected && paneActive && !inputActive && !feedbackIsLit }
    private var joinsAbove = false
    private var joinsBelow = false
    private var inRange = false
    private var cursorFill: NSColor {
        paneActive ? (inputActive ? PaneStyle.selection : PaneStyle.cursor) : PaneStyle.inactiveCursor
    }
    var showsPasteMark = false {
        didSet { if oldValue != showsPasteMark { updateIconMarks() } }
    }

    private func updateIconMarks() {
        guard let icon = subviews.first(where: { $0 is FileIconView }) as? FileIconView else { return }
        // NSTableRowViewのisSelectedはカーソル。操作対象の選択はsetRangeで受け取る。
        let onCursor = isSelected && paneActive && !inputActive
        let rim = isSelected ? cursorFill : inRange ? PaneStyle.fileSelection : PaneStyle.list
        icon.setSelectionMark(rim: inRange ? rim : nil, onCursor: onCursor)
        icon.setPasteMark(rim: showsPasteMark ? (onCursor ? .white : rim) : nil, overlay: isSelected ? nil : feedbackColor)
    }

    /// 操作のフィードバックで重ねる色の濃さ。0なら描かない。
    private(set) var feedbackLevel: CGFloat = 0
    private(set) var feedbackKind: RowFeedback.Kind?
    /// カーソル行に重ねた色が明るく、白い文字より黒い文字のほうが読める間は真。
    /// 濃さの途中で切り替えるため、重ねた後の背景の相対輝度で決める。白と黒のコントラストが釣り合う輝度は約0.179。
    private var feedbackIsLit: Bool {
        guard let feedbackKind, feedbackLevel > 0 else { return false }
        var luminance: CGFloat = 0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let top = feedbackKind == .refused ? PaneStyle.refused : PaneStyle.yank
            guard let base = PaneStyle.cursor.usingColorSpace(.sRGB), let top = top.usingColorSpace(.sRGB) else { return }
            let alpha = top.alphaComponent * feedbackLevel
            func linear(_ base: CGFloat, _ top: CGFloat) -> CGFloat {
                let value = base * (1 - alpha) + top * alpha
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            luminance = 0.2126 * linear(base.redComponent, top.redComponent)
                + 0.7152 * linear(base.greenComponent, top.greenComponent)
                + 0.0722 * linear(base.blueComponent, top.blueComponent)
        }
        return luminance > 0.179
    }

    func setFeedback(_ kind: RowFeedback.Kind?, level: CGFloat) {
        let level = kind == nil ? 0 : level
        guard kind != feedbackKind || level != feedbackLevel else { return }
        let wasLit = feedbackIsLit
        feedbackKind = kind
        feedbackLevel = level
        if showsPasteMark && !isSelected { updateIconMarks() }
        if wasLit != feedbackIsLit { subviews.forEach { updateTextColor(of: $0) } }
        needsDisplay = true
    }

    private var feedbackColor: NSColor? {
        guard let feedbackKind, feedbackLevel > 0 else { return nil }
        let color = feedbackKind == .refused ? PaneStyle.refused : PaneStyle.yank
        return color.withAlphaComponent(color.alphaComponent * feedbackLevel)
    }

    private func drawFeedback() {
        guard let feedbackColor else { return }
        feedbackColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    func setRange(selected: Bool, joinsAbove: Bool, joinsBelow: Bool) {
        let fill: NSColor = selected ? PaneStyle.fileSelection : .clear
        guard selected != inRange || fill != backgroundColor || joinsAbove != self.joinsAbove || joinsBelow != self.joinsBelow else { return }
        inRange = selected
        self.joinsAbove = joinsAbove
        self.joinsBelow = joinsBelow
        backgroundColor = fill
        updateIconMarks()
        needsDisplay = true
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        updateTextColor(of: subview)
        if subview is FileIconView { updateIconMarks() }
    }

    private func updateCursor() {
        subviews.forEach { updateTextColor(of: $0) }
        if showsPasteMark || inRange { updateIconMarks() }
        needsDisplay = true
    }

    func updateGitStatus(_ status: GitItemStatus?, in table: FileTableView) {
        if let mark = view(atColumn: table.indexOfColumn(GitStatusField.columnID)) as? GitStatusField {
            mark.showStatus(status)
            updateTextColor(of: mark)
        }
        if let name = view(atColumn: table.indexOfColumn("name")) as? FileNameField {
            name.isGitIgnored = status == .ignored
            updateTextColor(of: name)
        }
    }

    func updateTextColor(of view: NSView) {
        if let candidate = view as? FileCandidateView {
            candidate.updateTextColor(selected: usesWhiteText)
            return
        }
        if let icon = view as? GitRootIconView {
            icon.contentTintColor = usesWhiteText ? .white : PaneStyle.gitBranch
            return
        }
        guard let label = view as? NSTextField, !label.isEditable else { return }
        // 明るい演出の色を重ねたカーソル行では、無視された項目の灰色も読めなくなるので通常の文字色にする。
        if isSelected && paneActive && !inputActive && feedbackIsLit,
           (label as? GitStatusField)?.isIgnored == true || (label as? FileNameField)?.isGitIgnored == true {
            label.textColor = .labelColor
        } else if let mark = label as? GitStatusField {
            let rowColor: NSColor = usesWhiteText ? .white : .labelColor
            mark.updateTextColor(cursorColor: isSelected ? rowColor : nil)
        } else if let name = label as? FileNameField, name.isGitIgnored {
            name.textColor = usesWhiteText ? PaneStyle.gitIgnoredOnCursor : PaneStyle.gitIgnored
        } else {
            label.textColor = usesWhiteText ? .white : (label.identifier?.rawValue == "name" ? .labelColor : .secondaryLabelColor)
        }
    }
    var isCut = false {
        didSet { if oldValue != isCut { updateCutAppearance() } }
    }

    private var jumpMatching = false
    private var jumpDimmed = false

    func setJump(matching: Bool, dimmed: Bool) {
        guard matching != jumpMatching || dimmed != jumpDimmed else { return }
        jumpMatching = matching
        jumpDimmed = dimmed
        updateCutAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCutAppearance()
    }

    private func updateCutAppearance() {
        if jumpDimmed { alphaValue = 0.25 }
        else { alphaValue = isCut && !jumpMatching && !effectiveAppearance.hasHighContrast ? PaneStyle.cutOpacity : 1 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // 高コントラストでは文字の不透明度を保ち、アイコンの下の破線で切り取りを区別する。
        if isCut && (alphaValue == 1 || jumpDimmed), let icon = subviews.first(where: { $0 is FileIconView }) {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: icon.frame.minX, y: bounds.midY + (isFlipped ? 10 : -10)))
            line.relativeLine(to: NSPoint(x: icon.frame.width, y: 0))
            line.setLineDash([2, 2], count: 2, phase: 0)
            (usesWhiteText ? NSColor.white : .labelColor).setStroke()
            line.stroke()
        }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {
        if backgroundColor != .clear {
            backgroundColor.setFill()
            NSGraphicsContext.saveGraphicsState()
            bounds.clip()
            var rect = bounds
            if joinsAbove {
                rect.size.height += 6
                if isFlipped { rect.origin.y -= 6 }
            }
            if joinsBelow {
                rect.size.height += 6
                if !isFlipped { rect.origin.y -= 6 }
            }
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if !isSelected { drawFeedback() }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let fill = cursorFill
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        if feedbackLevel > 0 {
            drawFeedback()
            // 光っている間も、どの行がカーソルかを輪郭で残す。
            fill.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            ring.lineWidth = 2
            ring.stroke()
        }
        if effectiveAppearance.hasHighContrast {
            NSColor.labelColor.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
        }
    }

    /// ドロップするとこのフォルダの中へ入ることを示す。
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        if !isSelected {
            PaneStyle.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        // カーソル行の緑の上では白い輪郭にする。一覧の白い背景に溶けないよう、外側に緑を残す。
        let inset: CGFloat = usesWhiteText ? 3 : 1
        (usesWhiteText ? NSColor.white : PaneStyle.mode).setStroke()
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 6 - inset, yRadius: 6 - inset)
        ring.lineWidth = 2
        ring.stroke()
    }

    private func updateEmphasis() { super.isEmphasized = paneActive && (searching || tableEmphasis) }

    // 検索欄にフォーカスが移っても選択色を保ち、検索後は表が指定した強調状態へ戻す。
    override var isEmphasized: Bool {
        get { super.isEmphasized }
        set {
            tableEmphasis = newValue
            updateEmphasis()
        }
    }
}
