import AppKit
import TsuzuraCore

extension NSParagraphStyle {
    static func editorTabs(for font: NSFont) -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * CGFloat(VimEditor.tabWidth)
        return paragraph
    }
}

extension NSTextView {
    func applyTextFont(_ newFont: NSFont) {
        let paragraph = NSParagraphStyle.editorTabs(for: newFont)
        font = newFont
        defaultParagraphStyle = paragraph
        if let storage = textStorage, storage.length > 0 {
            storage.addAttributes([.font: newFont, .paragraphStyle: paragraph],
                                  range: NSRange(location: 0, length: storage.length))
        }
        typingAttributes[.font] = newFont
        typingAttributes[.paragraphStyle] = paragraph
    }
}

@MainActor
final class FileEditorView: NSView, @MainActor NSTextStorageDelegate {
    var file: EditorFile {
        didSet { reloadGitBase() }
    }
    private(set) var model: VimEditor
    let textView = EditorTextView(frame: .zero)
    let scrollView: NSScrollView = EditorScrollView()
    var statusChanged: (() -> Void)?
    var jumpInvalidated: (() -> Void)?
    var jumpScrolled: (() -> Void)?
    private let board: NSPasteboard
    private let lineNumbers = EditorLineNumbers(frame: .zero)
    private lazy var lineNumberWidth = lineNumbers.widthAnchor.constraint(equalToConstant: 0)
    private static var linewiseWrites: [NSPasteboard.Name: Int] = [:]
    private static let searchHistory = EditorSearchHistory()
    private var rendering = false
    let syntaxDrawing = EditorSyntaxDrawing()
    private var yankTimer: Task<Void, Never>?
    private var searchOrigin: (point: NSPoint, cursor: Int)?
    private var activeSearchScan: EditorSearchScan?
    private var searchTask: Task<Void, Never>?
    private var gitBase: EditorGitBase?
    private var gitLoad: Task<Void, Never>?
    private var gitComparison: Task<Void, Never>?
    private enum GitAction {
        case jump(forward: Bool)
        case revert(row: Int)
    }
    private var pendingGitAction: GitAction?
    private var comparedFinalNewline = false
    private var gitPreviewTask: Task<Void, Never>?
    private(set) var gitPreview: EditorGitPreview?
    private(set) var gitDiff = EditorGitDiff() {
        didSet { lineNumbers.needsDisplay = true }
    }

    deinit {
        gitLoad?.cancel()
        gitComparison?.cancel()
        gitPreviewTask?.cancel()
    }

    @objc private func reloadGitBase() {
        dismissGitPreview()
        gitLoad?.cancel()
        gitComparison?.cancel()
        gitComparison = nil
        gitBase = nil
        gitLoad = Task { [weak self, file] in
            let base = try? await EditorGitBase.load(file)
            guard let self, !Task.isCancelled else { return }
            gitLoad = nil
            gitBase = base
            if base == nil { pendingGitAction = nil; gitDiff = EditorGitDiff() }
            else { compareGitLines(immediately: true) }
        }
    }

    private func compareGitLines(immediately: Bool = false) {
        if !immediately { dismissGitPreview() }
        guard let gitBase else { return }
        gitComparison?.cancel()
        comparedFinalNewline = model.hasFinalNewline
        gitComparison = Task { [weak self, comparedFinalNewline] in
            if !immediately { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled, let text = self?.model.text else { return }
            let result = await gitBase.changes(in: text, finalNewline: comparedFinalNewline)
            guard let self, !Task.isCancelled else { return }
            gitComparison = nil
            gitDiff = result
            if let action = pendingGitAction {
                pendingGitAction = nil
                performGitAction(action)
            }
        }
    }

    func moveGitDiff(forward: Bool) { performGitAction(.jump(forward: forward)) }

    func revertGitHunk() { performGitAction(.revert(row: model.row)) }

    private func performGitAction(_ action: GitAction) {
        if gitLoad != nil || gitComparison != nil {
            pendingGitAction = action
            return
        }
        let previousRow = model.row
        switch action {
        case .jump(let forward):
            model.moveGitDiff(gitDiff, forward: forward)
            if model.row == previousRow { return }
        case .revert(let row):
            guard active, row == previousRow, let gitBase else { return }
            model.revertGitHunk(gitDiff, base: gitBase)
        }
        render(previousRow: previousRow)
    }

    @discardableResult func dismissGitPreview() -> Bool {
        pendingGitAction = nil
        let open = gitPreview != nil || gitPreviewTask != nil
        gitPreviewTask?.cancel()
        gitPreviewTask = nil
        gitPreview?.removeFromSuperview()
        gitPreview = nil
        return open
    }

    func dismissGitPreview(outsideClickAt point: NSPoint) {
        // 差分内のスクロールバーはそのまま操作できる。
        if let panel = gitPreview, panel.bounds.contains(panel.convert(point, from: nil)) { return }
        dismissGitPreview()
    }

    func showGitPreview(row: Int, deletion: Int? = nil) {
        dismissGitPreview()
        // 編集直後でも、前の本文の行番号で現在の本文を切り出さない。
        gitPreviewTask = Task { [weak self, gitLoad] in
            await gitLoad?.value
            guard !Task.isCancelled else { return }
            await self?.gitComparison?.value
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { gitPreviewTask = nil } }
            guard let gitBase, row >= 0, row < model.lineCount else { return }
            let hunk = if let deletion { gitDiff.hunk(atDeletion: deletion) }
                       else { gitDiff.hunk(at: row, lineCount: model.lineCount) }
            guard let hunk else { return }
            let source = model.text
            let finalNewline = model.hasFinalNewline
            var previews = [await gitBase.preview(hunk, text: source, finalNewline: finalNewline)]
            // 最終行を挟む2つの削除は、キー操作では同じ行からしか開けない。
            if deletion == nil, row == model.lineCount - 1, hunk.deletion == row,
               let tail = gitDiff.hunk(atDeletion: row + 1) {
                previews.append(await gitBase.preview(tail, text: source, finalNewline: finalNewline))
            }
            window?.contentView?.layoutSubtreeIfNeeded()
            guard !Task.isCancelled, active, window != nil, let fragment = lineFragment(row) else { return }
            let line = convert(fragment, from: textView)
            guard line.maxY > bounds.minY, line.minY < bounds.maxY else { return }
            let panel = EditorGitPreview(previews, beside: line, in: self)
            addSubview(panel)
            gitPreview = panel
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { jumpInvalidated?() }
        // 別のペインのクリック直後にプレビューの有無で幅が変わる。表示待ちは残す。
        if newSize != frame.size, gitPreview != nil { dismissGitPreview() }
        super.setFrameSize(newSize)
    }

    private func refreshSearchHighlights() {
        let scan = model.searchScan
        guard scan !== activeSearchScan else { return }
        searchTask?.cancel()
        activeSearchScan = scan
        guard let scan else { return }
        searchTask = Task { [weak self] in
            guard let matches = await scan.run(), let self, !Task.isCancelled,
                  model.apply(matches, from: scan) else { return }
            activeSearchScan = nil
            if let origin = searchOrigin {
                model.updateSearchCursor()
                showSearchResult(from: origin)
            } else {
                textView.needsDisplay = true
                statusChanged?()
            }
        }
    }

    func previewSearch(_ text: String) {
        guard let origin = searchOrigin else { return }
        model.setSearchInput(text, deferringScan: true)
        refreshSearchHighlights()
        if activeSearchScan == nil { showSearchResult(from: origin) }
        else { textView.needsDisplay = true; statusChanged?() }
    }

    func finishSearch(_ query: String?) {
        guard let origin = searchOrigin else { return }
        searchOrigin = nil
        if let query {
            model.setSearchInput(query)
            model.key("\r")
        } else { model.cancelPending() }
        superview?.layoutSubtreeIfNeeded()
        showSearchResult(from: origin, revealMatch: query != nil)
    }

    private func showSearchResult(from origin: (point: NSPoint, cursor: Int), revealMatch: Bool = true) {
        let follow = origin.cursor != model.cursor || (revealMatch && model.hasSearchHighlights)
        scrollVertically(to: origin.point.y, x: origin.point.x, allowBlankAfterEOF: true)
        render(followCursor: follow, verticalOrigin: origin.point.y, previousRow: model.line(at: origin.cursor))
    }
    var active = true {
        didSet {
            if !active { clearYankHighlight(); dismissGitPreview() }
            updateSelectionColor()
            textView.needsDisplay = true
        }
    }

    init(file: EditorFile, board: NSPasteboard) {
        self.file = file
        self.board = board
        model = VimEditor(file: file, searchHistory: Self.searchHistory)
        super.init(frame: .zero)
        // 行番号と本文の描画を、共用のステータス行の手前で切り取る。
        clipsToBounds = true
        let size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scrollView.clipsToBounds = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.backgroundColor = PaneStyle.list
        let clip = EditorClipView()
        clip.backgroundColor = PaneStyle.list
        scrollView.contentView = clip
        textView.isRichText = false
        textView.allowsUndo = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.applyTextFont(PaneFont.editor)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFonts),
                                               name: PaneFont.didChange(.editor), object: nil)
        textView.textColor = .labelColor
        textView.backgroundColor = PaneStyle.list
        updateSelectionColor()
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = size
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = size
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.owner = self
        scrollView.documentView = textView
        textView.textStorage?.delegate = self
        // 行番号の幅をスクロールビューの外で確保し、横原点が0でも本文と重ならないようにする。
        lineNumbers.editor = self
        lineNumbers.clipsToBounds = true
        lineNumbers.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lineNumbers)
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            lineNumbers.leadingAnchor.constraint(equalTo: leadingAnchor),
            lineNumbers.topAnchor.constraint(equalTo: topAnchor),
            lineNumbers.bottomAnchor.constraint(equalTo: bottomAnchor),
            lineNumberWidth,
            scrollView.leadingAnchor.constraint(equalTo: lineNumbers.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrollBoundsChanged),
            name: NSView.boundsDidChangeNotification, object: clip)
        setupRegister()
        syntaxDrawing.editor = self
        render()
        // 外部でコミットしただけならファイルの更新日時は変わらない。
        NotificationCenter.default.addObserver(self, selector: #selector(reloadGitBase),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        reloadGitBase()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syntaxDrawing.refresh()
    }

    @objc private func refreshFonts() {
        guard textView.font != PaneFont.editor else { return }
        textView.applyTextFont(PaneFont.editor)
        updateLineNumbers()
        if !textView.hasMarkedText() { textView.scrollRangeToVisible(textView.selectedRange()) }
        layoutSubtreeIfNeeded()
        jumpScrolled?()
    }

    private func updateSelectionColor() {
        textView.selectedTextAttributes = [.backgroundColor: active ? PaneStyle.selection : PaneStyle.inactiveCursor,
                                           .foregroundColor: NSColor.labelColor]
    }

    private func setupRegister() {
        model.readRegister = { [board] in
            .init(board.string(forType: .string) ?? "", linewise: Self.linewiseWrites[board.name] == board.changeCount)
        }
        model.didWriteRegister = { [weak self] register in
            guard let self else { return }
            board.clearContents()
            board.setString(register.text, forType: .string)
            Self.linewiseWrites[board.name] = register.linewise ? board.changeCount : nil
        }
        model.didYank = { [weak self] range in self?.highlightYank(range) }
    }

    private func highlightYank(_ range: VimEditor.YankedRange) {
        clearYankHighlight()
        textView.yankHighlight = range
        yankTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.clearYankHighlight()
        }
    }

    func clearYankHighlight() {
        yankTimer?.cancel()
        yankTimer = nil
        if textView.yankHighlight != nil { textView.yankHighlight = nil }
    }

    func reload(_ file: EditorFile) {
        jumpInvalidated?()
        clearYankHighlight()
        let offset = model.cursor
        let oldY = lineFragment(model.row).map { $0.minY - scrollView.contentView.bounds.minY }
        let inserting = model.mode == .insert
        gitDiff = EditorGitDiff()
        self.file = file
        let reloaded = VimEditor(file: file, searchHistory: Self.searchHistory)
        reloaded.copyJumpList(from: model)
        reloaded.copySearch(from: model)
        model = reloaded
        model.placeCursor(offset)
        if inserting { model.key("i") }
        setupRegister()
        render(resetHorizontalScroll: true, cursorY: oldY)
    }

    func key(_ character: Character) -> VimEditor.Action? {
        if model.mode == .insert { model.placeCursor(textView.selectedRange().location, moving: false) }
        let clip = scrollView.contentView
        model.viewportRows = visibleRows
        let origin = clip.bounds.origin
        let previousRow = model.row
        let startingCursor = model.cursor
        let searching = model.searchInput != nil
        var oldLine: NSRect?
        var oldTop: Int?
        if character == "\u{04}" || character == "\u{15}" {
            oldLine = lineFragment(model.row)
            if let oldLine, oldLine.minY >= clip.bounds.minY - 0.5, oldLine.maxY <= clip.bounds.maxY + 0.5,
               let index = textView.characterIndex(atY: origin.y + 0.5) {
                oldTop = model.line(at: index)
            }
        }
        let action = model.key(character, viewportTop: oldTop)
        // カーソルが表示範囲外でも、ジャンプを始めた時点の本文を対象にする。
        if case .jump = action { return action }
        if !searching, model.searchInput != nil {
            searchOrigin = (origin, startingCursor)
            render(followCursor: false)
            return action
        }
        let request = model.scrollRequest
        render(followCursor: request == nil, verticalOrigin: origin.y, previousRow: previousRow)
        if case .halfPage(let topRow)? = request, let fragment = lineFragment(model.row) {
            let scrollY: CGFloat
            if let topRow, let oldTop {
                let phase = origin.y - topOrigin(for: oldTop)
                scrollY = topOrigin(for: topRow) + phase
            } else {
                let available = max(0, clip.bounds.height - fragment.height)
                let offset = min(available, max(0, (oldLine?.minY ?? origin.y) - origin.y))
                scrollY = contextOrigin(for: model.row, from: fragment.minY - offset, moved: true)
            }
            scrollVertically(to: scrollY, x: origin.x)
            if window != nil {
                let alignedY = clip.bounds.minY
                textView.scrollRangeToVisible(NSRange(location: model.cursor, length: 0))
                scrollVertically(to: alignedY, x: clip.bounds.minX)
            }
        } else if let request, let aligned = alignedOrigin(for: request) {
            scrollVertically(to: aligned, x: origin.x, allowBlankAfterEOF: request != .bottom)
        }
        return action
    }

    private var visibleRows: Int {
        max(1, Int(scrollView.contentView.bounds.height / max(1, textView.lineHeight)))
    }

    private func lineFragment(_ row: Int) -> NSRect? {
        textView.lineFragment(at: model.start(of: row))
    }

    private func topOrigin(for row: Int) -> CGFloat {
        row > 0 ? lineFragment(row)?.minY ?? 0 : 0
    }

    private func bottomOrigin(for row: Int) -> CGFloat {
        let last = min(row, model.lineCount - 1)
        guard let fragment = lineFragment(last) else { return 0 }
        return max(topOrigin(for: last - visibleRows + 1), fragment.maxY - scrollView.contentView.bounds.height)
    }

    private func alignedOrigin(for request: VimEditor.ScrollRequest) -> CGFloat? {
        let row = model.row
        let middle = (visibleRows - 1) / 2
        switch request {
        case .top:
            let above = min(row, VimEditor.scrollContext)
            let below = min(above, max(0, model.lineCount - row - 2))
            // 末尾付近では、余裕を片側だけに取れる場合もある。
            let top = above + below + 1 <= visibleRows
                ? row - above : min(row - middle, model.lineCount - visibleRows)
            return topOrigin(for: top)
        case .center:
            return topOrigin(for: row - middle)
        case .bottom:
            return bottomOrigin(for: row + min(VimEditor.scrollContext, middle))
        case .halfPage:
            return nil
        }
    }

    private func scrollVertically(to origin: CGFloat, x: CGFloat, allowBlankAfterEOF: Bool = false) {
        guard let clip = scrollView.contentView as? EditorClipView else { return }
        // zt と zz で本文末尾の下に出た空きを、上へ戻るにつれて詰める。
        clip.trailingScrollLimit = max(0, allowBlankAfterEOF ? origin : min(origin, clip.trailingScrollLimit))
        var bounds = clip.bounds
        bounds.origin = NSPoint(x: x, y: origin)
        let constrained = clip.constrainBoundsRect(bounds).origin
        guard clip.bounds.origin != constrained else { return }
        clip.scroll(to: constrained)
        scrollView.reflectScrolledClipView(clip)
    }

    func render(resetHorizontalScroll: Bool = false, followCursor: Bool = true,
                verticalOrigin: CGFloat? = nil, previousRow: Int? = nil, cursorY: CGFloat? = nil) {
        rendering = true
        defer { rendering = false }
        let originY = verticalOrigin ?? scrollView.contentView.bounds.minY
        let source = model.text
        let displayed = textView.string as NSString
        if !displayed.isEqual(to: source) {
            // 非連続レイアウトで全文を置換すると、変更のない表示行まで推定位置に戻り、
            // 直前のスクロール位置から遠くへ移動したと判定される。変更行より前は残す。
            let prefix = displayed.commonPrefix(with: source, options: .literal).utf16.count
            let start = model.start(of: model.line(at: prefix))
            if start > 0, let storage = textView.textStorage {
                storage.replaceCharacters(in: NSRange(start..<storage.length), with: (source as NSString).substring(from: start))
            } else {
                textView.string = source
            }
            syntaxDrawing.refresh()
            compareGitLines()
        } else if resetHorizontalScroll {
            syntaxDrawing.refresh()
        } else if comparedFinalNewline != model.hasFinalNewline {
            compareGitLines()
        }
        textView.isEditable = model.mode == .insert
        textView.isSelectable = true
        textView.insertionPointColor = model.mode == .insert ? .labelColor : .clear
        textView.setSelectedRange(model.selection)
        updateLineNumbers()
        refreshSearchHighlights()
        if resetHorizontalScroll {
            layoutSubtreeIfNeeded()
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY))
            scrollView.reflectScrolledClipView(clip)
        }
        if followCursor && window != nil {
            textView.scrollRangeToVisible(NSRange(location: model.cursor, length: 0))
            // 再読み込みで表示範囲より前の行が変わると、同じ行でも本文中の座標が変わる。
            var origin = originY
            if let cursorY, let line = lineFragment(model.row) { origin = line.minY - cursorY }
            followCursorVertically(at: model.cursor, from: origin, previousRow: previousRow)
        }
        textView.needsDisplay = true
        statusChanged?()
    }

    private func contextOrigin(for row: Int, from origin: CGFloat, moved: Bool) -> CGFloat {
        let rows = visibleRows
        let middle = (rows - 1) / 2
        let context = min(VimEditor.scrollContext, middle)
        let top = topOrigin(for: row - context)
        let bottom = bottomOrigin(for: row + context)
        let height = max(1, textView.lineHeight)
        if rows < 2 * VimEditor.scrollContext && moved {
            if origin <= 0.5, rows >= 3 {
                // 先頭行が見えている間は、中央を越えるまで表示を送らない。
                if row <= rows / 2 { return 0 }
                if row == rows / 2 + 1 { return bottom }
            }
            return topOrigin(for: row - middle)
        }
        if top < origin - 0.5 {
            let shift = (origin - top) / height
            return shift >= CGFloat(max(2, rows / 2 - 1)) - 0.5 ? topOrigin(for: row - middle) : top
        }
        if bottom > origin + 0.5 {
            guard let cursorLine = lineFragment(row) else { return bottom }
            let outside = (cursorLine.maxY - scrollView.contentView.bounds.height - origin) / height
            // Neovim は近くなら必要な行数だけスクロールし、遠くなら中央に置く。
            if outside + CGFloat(VimEditor.scrollContext) > CGFloat(rows + 1) {
                return topOrigin(for: row - middle)
            }
            if outside > CGFloat((rows + 1) / 2) { return topOrigin(for: row - rows / 2) }
            return bottom
        }
        return origin
    }

    func followCursorVertically(at offset: Int, from origin: CGFloat, previousRow: Int?) {
        let row = model.line(at: offset)
        scrollVertically(to: contextOrigin(for: row, from: origin, moved: row != previousRow),
                         x: scrollView.contentView.bounds.minX)
    }

    private func updateLineNumbers() {
        let digit = ceil(("0" as NSString).size(withAttributes: [.font: PaneFont.lineNumber]).width)
        let width = CGFloat(max(2, String(model.lineCount).count)) * max(8, digit) + 10
        if lineNumberWidth.constant != width { lineNumberWidth.constant = width }
        lineNumbers.needsDisplay = true
    }

    private var lastScrollOrigin = NSPoint.zero
    @objc private func scrollBoundsChanged(_: Notification) {
        let origin = scrollView.contentView.bounds.origin
        if origin != lastScrollOrigin {
            lastScrollOrigin = origin
            dismissGitPreview()
            jumpScrolled?()
        }
        lineNumbers.needsDisplay = true
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard !rendering, model.mode == .insert, editedMask.contains(.editedCharacters) else { return }
        let reported = NSRange(location: editedRange.location, length: editedRange.length - delta)
        let original = textView.replacedCharacters(in: reported, delta: delta)
        let inserted = NSRange(location: original.location, length: original.length + delta)
        model.insert((textStorage.string as NSString).substring(with: inserted), replacing: original)
        syntaxDrawing.refresh()
        compareGitLines()
        refreshSearchHighlights()
        textView.needsDisplay = true
        updateLineNumbers()
        statusChanged?()
    }
}

private final class EditorClipView: NSClipView {
    var trailingScrollLimit: CGFloat = 0

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var constrained = super.constrainBoundsRect(proposedBounds)
        constrained.origin.y = max(constrained.minY, min(proposedBounds.minY, trailingScrollLimit))
        return constrained
    }
}

private final class EditorScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let textView = documentView as? EditorTextView else { return }
        let minimum = contentSize
        textView.minSize = minimum
        if textView.frame.width < minimum.width || textView.frame.height < minimum.height {
            textView.setFrameSize(NSSize(width: max(textView.frame.width, minimum.width),
                                         height: max(textView.frame.height, minimum.height)))
        }
    }
}

final class EditorTextView: NSTextView {
    weak var owner: FileEditorView?
    var jumpMatches: [EditorJump.Match]? {
        didSet { if oldValue != nil || jumpMatches != nil { needsDisplay = true } }
    }
    fileprivate(set) var yankHighlight: VimEditor.YankedRange? {
        didSet { needsDisplay = true }
    }
    var lineHeight: CGFloat { font.flatMap { layoutManager?.defaultLineHeight(for: $0) } ?? 16 }
    private var inputRange: NSRange?
    private var trackingNativeCursor = false

    func lineFragment(at lineStart: Int) -> NSRect? {
        guard let layout = layoutManager else { return nil }
        let fragment = lineStart < (string as NSString).length
            ? layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: lineStart), effectiveRange: nil)
            : layout.extraLineFragmentRect
        return fragment.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func characterIndex(atY y: CGFloat) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        let point = NSPoint(x: textContainer.lineFragmentPadding, y: y - textContainerOrigin.y)
        return layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
    }

    private func trackNativeCursor(_ edit: () -> Void) {
        guard let owner, isEditable, !trackingNativeCursor else { edit(); return }
        let origin = owner.scrollView.contentView.bounds.minY
        let previousRow = owner.model.line(at: selectedRange().location)
        trackingNativeCursor = true
        defer { trackingNativeCursor = false }
        edit()
        owner.followCursorVertically(at: selectedRange().location, from: origin, previousRow: previousRow)
    }

    // IME が文字と属性を同時に変更すると NSTextStorage の通知範囲は段落まで広がる。
    // 確定前に置換対象を取り、ドットと数の繰り返しには文字の変更だけを記録する。
    private func withInputRange(_ replacement: NSRange, _ edit: () -> Void) {
        guard inputRange == nil else { edit(); return }
        inputRange = replacement.location != NSNotFound ? replacement : hasMarkedText() ? markedRange() : selectedRange()
        defer { inputRange = nil }
        edit()
    }

    func replacedCharacters(in reported: NSRange, delta: Int) -> NSRange {
        guard let range = inputRange, range.location >= reported.location,
              NSMaxRange(range) <= NSMaxRange(reported), range.length + delta >= 0 else { return reported }
        inputRange = NSRange(location: range.location, length: range.length + delta)
        return range
    }

    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        trackNativeCursor {
            withInputRange(replacementRange) {
                super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
            }
        }
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        trackNativeCursor {
            withInputRange(replacementRange) { super.insertText(text, replacementRange: replacementRange) }
        }
    }

    override func keyDown(with event: NSEvent) {
        trackNativeCursor {
            let composing = hasMarkedText()
            super.keyDown(with: event)
            if let owner, owner.model.mode == .insert {
                owner.model.placeCursor(selectedRange().location, moving: !composing && !hasMarkedText())
                owner.statusChanged?()
            }
        }
    }

    override func cut(_ sender: Any?) {
        trackNativeCursor { super.cut(sender) }
    }

    override func insertTab(_ sender: Any?) {
        guard owner?.model.mode == .insert, !hasMarkedText() else {
            super.insertTab(sender)
            return
        }
        insertText(String(repeating: " ", count: VimEditor.indentWidth), replacementRange: selectedRange())
    }

    override func insertNewline(_ sender: Any?) {
        guard let model = owner?.model, model.mode == .insert, !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        let replacement = model.newline(at: selectedRange().location)
        insertText(replacement, replacementRange: selectedRange())
        model.didAutoindent(replacement)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: FileDrop.types) != nil { return [] }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: FileDrop.types) != nil { return [] }
        return super.draggingUpdated(sender)
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if isEditable, type == .string, let text = pasteboard.string(forType: type) {
            insertText(EditorFile.normalizedNewlines(text), replacementRange: selectedRange())
            return true
        }
        return super.readSelection(from: pasteboard, type: type)
    }

    override func mouseDown(with event: NSEvent) {
        owner?.clearYankHighlight()
        let origin = owner?.scrollView.contentView.bounds.minY
        let previousRow = owner?.model.row
        trackNativeCursor { super.mouseDown(with: event) }
        guard let owner else { return }
        owner.model.placeCursor(selectedRange().location)
        if owner.model.mode != .insert { owner.render(verticalOrigin: origin, previousRow: previousRow) }
    }

    func enumerateVisibleLines(in rect: NSRect, visit: @escaping (NSRange, NSRect) -> Void) {
        guard let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let visible = rect.intersection(visibleRect).offsetBy(dx: -origin.x, dy: -origin.y)
        guard !visible.isEmpty else { return }
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        // 複数行の連続範囲には、長い行の右端の見えないグリフも含まれる。行ごとに横幅を絞る。
        layoutManager.enumerateLineFragments(forGlyphRange: visibleGlyphs) { _, used, _, line, _ in
            let strip = used.intersection(visible)
            guard !strip.isEmpty else { return }
            let visibleLine = NSIntersectionRange(line, layoutManager.glyphRange(forBoundingRect: strip, in: textContainer))
            let chars = layoutManager.characterRange(forGlyphRange: visibleLine, actualGlyphRange: nil)
            visit(chars, strip)
        }
    }

    func visibleJumpLines(in pane: UUID) -> [EditorJump.Line] {
        guard let layoutManager, let textContainer else { return [] }
        let text = string as NSString
        var lines = [EditorJump.Line]()
        enumerateVisibleLines(in: visibleRect) { range, strip in
            guard range.length > 0 else { return }
            // glyphRange(forBoundingRect:) は横スクロールで隠れた行末まで含むことがある。
            func index(at x: CGFloat) -> Int {
                let point = NSPoint(x: x, y: strip.midY)
                let index = layoutManager.characterIndex(for: point, in: textContainer,
                                                          fractionOfDistanceBetweenInsertionPoints: nil)
                return min(max(index, range.location), NSMaxRange(range) - 1)
            }
            let left = index(at: strip.minX), right = index(at: strip.maxX.nextDown)
            let first = text.rangeOfComposedCharacterSequence(at: min(left, right)).location
            let end = NSMaxRange(text.rangeOfComposedCharacterSequence(at: max(left, right)))
            lines.append(.init(pane: pane, offset: first, text: text.substring(with: NSRange(first..<end))))
        }
        return lines
    }

    // 本文やシンタックスの属性は変えず、ラベルを一致の直後に重ねる。
    private func drawJump(_ matches: [EditorJump.Match], in dirtyRect: NSRect) {
        guard let layoutManager, let textContainer, let font else { return }
        PaneStyle.list.withAlphaComponent(0.65).setFill()
        dirtyRect.fill()
        let text = string as NSString
        let origin = textContainerOrigin
        let labelFont = PaneFont.editorJumpLabel
        let width = ("a" as NSString).size(withAttributes: [.font: labelFont]).width
        var labels = [(NSString, NSRect, Bool)]()
        for match in matches {
            let glyphs = layoutManager.glyphRange(forCharacterRange: match.range, actualCharacterRange: nil)
            let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                .offsetBy(dx: origin.x, dy: origin.y)
            let current = match.isEnterTarget
            if box.intersects(dirtyRect) {
                (current ? PaneStyle.editorCurrentMatch : PaneStyle.editorMatch).setFill()
                box.fill()
                (text.substring(with: match.range) as NSString).draw(at: box.origin, withAttributes: [
                    .font: font, .foregroundColor: current ? NSColor.labelColor : PaneStyle.jumpMatch,
                ])
            }
            if let label = match.label {
                let x = min(box.maxX, visibleRect.maxX - width)
                let frame = NSRect(x: x, y: box.minY, width: width, height: box.height)
                if frame.intersects(dirtyRect) { labels.append((String(label) as NSString, frame, current)) }
            }
        }
        // 連続する一致の背景で直前のラベルを消さない。
        for (label, frame, current) in labels {
            (current ? PaneStyle.jumpEnterBackground : PaneStyle.jumpLabel).setFill()
            frame.fill()
            label.draw(at: frame.origin, withAttributes: [
                .font: labelFont, .foregroundColor: current ? PaneStyle.jumpEnterForeground : NSColor.black,
            ])
        }
    }

    func enumerateSearchHighlights(in rect: NSRect, draw: @escaping (NSRect, Bool) -> Void) {
        guard let model = owner?.model, model.hasSearchHighlights, let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        enumerateVisibleLines(in: rect) { chars, strip in
            for match in model.searchHighlights(in: chars) {
                let current = NSLocationInRange(model.cursor, match)
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSIntersectionRange(match, chars),
                                                      actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { box, _ in
                    let clipped = box.intersection(strip)
                    if !clipped.isEmpty { draw(clipped.offsetBy(dx: origin.x, dy: origin.y), current) }
                }
            }
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if jumpMatches != nil { return }
        enumerateSearchHighlights(in: rect) { box, current in
            (current ? PaneStyle.editorCurrentMatch : PaneStyle.editorMatch).setFill()
            box.fill()
        }
        guard let yankHighlight, let model = owner?.model, let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let visible = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        PaneStyle.yank.setFill()
        switch yankHighlight {
        case .characters(let characters):
            let glyphs = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            let drawn = NSIntersectionRange(glyphs, visibleGlyphs)
            guard drawn.length > 0 else { return }
            layoutManager.enumerateEnclosingRects(forGlyphRange: drawn, withinSelectedGlyphRange: glyphs,
                                                  in: textContainer) { glyphRect, _ in
                glyphRect.offsetBy(dx: origin.x, dy: origin.y).intersection(rect).fill()
            }
        case .lines(let lines):
            let chars = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
            let first = max(lines.lowerBound, model.line(at: chars.location))
            let last = min(lines.upperBound, model.line(at: NSMaxRange(chars)))
            guard first <= last else { return }
            let length = (string as NSString).length
            for row in first...last {
                let start = model.start(of: row)
                let fragment = start < length
                    ? layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
                    : layoutManager.extraLineFragmentRect
                let band = NSRect(x: rect.minX, y: fragment.minY + origin.y, width: rect.width, height: fragment.height)
                band.intersection(rect).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let jumpMatches { drawJump(jumpMatches, in: dirtyRect) }
        guard let owner, owner.model.mode == .normal || jumpMatches != nil, let layoutManager, let textContainer else { return }
        let index = owner.model.cursor
        let storage = string as NSString
        var rect: NSRect
        var glyph = ""
        if index < storage.length {
            let chars = storage.rangeOfComposedCharacterSequence(at: index)
            let range = layoutManager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            rect = layoutManager.boundingRect(forGlyphRange: range, in: textContainer)
            glyph = storage.substring(with: chars)
        } else { rect = layoutManager.extraLineFragmentRect }
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        if glyph.isEmpty || glyph == "\n" {
            let width = (" " as NSString).size(withAttributes: [.font: font ?? PaneFont.editor]).width
            rect.size = NSSize(width: ceil(width), height: lineHeight)
        }
        guard rect.intersects(dirtyRect) else { return }
        if jumpMatches != nil {
            // 一致の直後にカーソルがある場合もラベルと起点の両方を残す。
            PaneStyle.mode.setFill()
            NSRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2).fill()
            return
        }
        (owner.active ? PaneStyle.cursor : PaneStyle.inactiveCursor).setFill()
        rect.fill()
        if !glyph.isEmpty && glyph != "\n", let font {
            (glyph as NSString).draw(at: rect.origin, withAttributes: [.font: font, .foregroundColor: owner.active ? NSColor.white : .labelColor])
        }
    }
}

final class EditorLineNumbers: NSView {
    weak var editor: FileEditorView?
    override var isFlipped: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        editor?.scrollView.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let editor, !editor.model.isEnteringText, editor.model.pending.isEmpty else { return }
        let view = editor.textView
        let y = view.convert(event.locationInWindow, from: nil).y
        guard let offset = view.characterIndex(atY: y) else { return }
        var row = editor.model.line(at: offset)
        // TextKitの空の最終行にはグリフがなく、characterIndexは前の行を指す。
        let last = editor.model.lineCount - 1
        if editor.model.start(of: last) == (view.string as NSString).length,
           let extra = view.lineFragment(at: editor.model.start(of: last)), y >= extra.minY { row = last }
        guard let line = view.lineFragment(at: editor.model.start(of: row)) else { return }
        // 三角の上半分はひとつ前の行にかかる。最終行の下端も同じ判定にする。
        if abs(y - line.minY) <= 5, editor.gitDiff.deleted.contains(row) {
            editor.showGitPreview(row: row, deletion: row)
        } else if abs(y - line.maxY) <= 5, editor.gitDiff.deleted.contains(row + 1) {
            editor.showGitPreview(row: row, deletion: row + 1)
        } else if y >= line.minY, y < line.maxY,
                  editor.gitDiff.modified.contains(row) || editor.gitDiff.added.contains(row) {
            editor.showGitPreview(row: row)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.list.setFill()
        dirtyRect.fill()
        PaneStyle.divider.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        guard let editor, let layout = editor.textView.layoutManager,
              let container = editor.textView.textContainer else { return }
        let view = editor.textView
        let visibleRect = view.visibleRect
        let viewport = convert(visibleRect, from: view)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSRect(x: bounds.minX, y: viewport.minY, width: bounds.width, height: viewport.height).clip()
        let visible = visibleRect.offsetBy(dx: -view.textContainerOrigin.x, dy: -view.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = editor.model.line(at: chars.location), last = editor.model.line(at: NSMaxRange(chars))
        let attrs: [NSAttributedString.Key: Any] = [.font: PaneFont.lineNumber,
                                                     .foregroundColor: NSColor.secondaryLabelColor]
        for row in first...last {
            guard let fragment = view.lineFragment(at: editor.model.start(of: row)) else { continue }
            let point = convert(fragment.origin, from: view)
            let diff = editor.gitDiff
            if diff.added.contains(row) || diff.modified.contains(row) {
                (diff.added.contains(row) ? PaneStyle.gitAdded : PaneStyle.gitModified).setFill()
                NSRect(x: 1, y: point.y, width: 3, height: fragment.height).fill()
            }
            if diff.deleted.contains(row) { drawDeletion(at: point.y) }
            if row == editor.model.lineCount - 1, diff.deleted.contains(row + 1) {
                drawDeletion(at: point.y + fragment.height)
            }
            let number = "\(row + 1)" as NSString
            number.draw(at: NSPoint(x: bounds.maxX - number.size(withAttributes: attrs).width - 4, y: point.y + 1),
                        withAttributes: attrs)
        }
    }

    private func drawDeletion(at y: CGFloat) {
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: 0, y: y - 4))
        triangle.line(to: NSPoint(x: 7, y: y))
        triangle.line(to: NSPoint(x: 0, y: y + 4))
        triangle.close()
        PaneStyle.gitConflict.setFill()
        triangle.fill()
    }
}
