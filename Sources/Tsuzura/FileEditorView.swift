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
    // 保存先の照合に使う版と保存中のロックも、同じ本文を表示する全ペインで共有する。
    final class Document {
        var file: EditorFile
        var gitPath: String?
        var saving = false
        var displayedRevision = 0
        let views = NSHashTable<FileEditorView>.weakObjects()

        init(_ file: EditorFile) { self.file = file }
    }
    let document: Document
    let displayURL: URL
    var willReload: (() -> Void)?
    var targetChanged: (() -> Void)?
    var file: EditorFile {
        get { document.file }
        set {
            document.file = newValue
            for view in document.views.allObjects { view.reloadGitBase() }
        }
    }
    private(set) var model: VimEditor
    /// 保存すると書き込まれる本文。改行は `\n` にそろえてあり、ファイルを読んだプレビューの本文と比べられる。
    /// 日本語の変換中は、未確定の読みを除く。
    var draftText: String {
        var text = model.text
        if let range = composingRange, NSMaxRange(range) <= text.utf16.count {
            text = (text as NSString).replacingCharacters(in: range, with: "")
        }
        return model.hasFinalNewline ? text + "\n" : text
    }
    /// 日本語の変換中の範囲。同じ本文を開いているほかのペインでの変換も含む。
    var composingRange: NSRange? {
        document.views.allObjects.first { $0.textView.hasMarkedText() }?.textView.markedRange()
    }
    let textView = EditorTextView(frame: .zero)
    let scrollView = NSScrollView()
    var statusChanged: (() -> Void)?
    /// このエディターでの編集・取り消し・やり直しで本文が変わった。
    var textChanged: (() -> Void)?
    var jumpInvalidated: (() -> Void)?
    var jumpScrolled: (() -> Void)?
    let board: NSPasteboard
    private let lineNumbers = EditorLineNumbers(frame: .zero)
    private lazy var lineNumberWidth = lineNumbers.widthAnchor.constraint(equalToConstant: 0)
    private static var linewiseWrites: [NSPasteboard.Name: Int] = [:]
    private static let searchHistory = EditorSearchHistory()
    private var rendering = false
    let syntaxDrawing = EditorSyntaxDrawing()
    private var yankTimer: Task<Void, Never>?
    private struct ScrollOrigin {
        let y: CGFloat
        let cursor: Int
        let size: NSSize
        let cursorY: CGFloat?
    }
    private var searchOrigin: ScrollOrigin?
    private var locationOrigin: ScrollOrigin?
    private var pageColumn: (x: CGFloat, crossedWrap: Bool)?
    private var displayLineX: CGFloat?
    // 行番号を指定して開いた行と、そのときに置いたカーソル。次のキー入力まで覚える。
    private var requestedLine: (line: Int, cursor: Int)?

    func resetVerticalColumns() {
        pageColumn = nil
        displayLineX = nil
    }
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

    @objc func reloadGitBase() {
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

    func showGitPreview(row: Int, deletion: Int? = nil, at offset: Int? = nil) {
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
            let anchor = offset ?? (row == model.row ? model.cursor : model.start(of: row))
            guard !Task.isCancelled, active, window != nil, let fragment = textView.lineFragment(at: anchor) else { return }
            let line = convert(fragment, from: textView)
            guard line.maxY > bounds.minY, line.minY < bounds.maxY else { return }
            let panel = EditorGitPreview(previews, beside: line, in: self)
            addSubview(panel)
            gitPreview = panel
        }
    }

    private var revealAfterResize = false
    private var pendingViewportY: CGFloat?
    private var revealRestoredCursor = false

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { resetVerticalColumns() }
        if newSize != frame.size, window != nil, !textView.visibleRect.isEmpty,
           let cursor = textView.lineFragment(at: model.cursor), cursor.intersects(textView.visibleRect) {
            revealAfterResize = true
        }
        if newSize != frame.size { jumpInvalidated?() }
        // 別のペインのクリック直後にプレビューの有無で幅が変わる。表示待ちは残す。
        if newSize != frame.size, gitPreview != nil { dismissGitPreview() }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        if revealAfterResize {
            revealAfterResize = false
            textView.scrollRangeToVisible(NSRange(location: model.cursor, length: 0))
        }
        captureViewport()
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

    func rememberLocationScroll() {
        let bounds = scrollView.contentView.bounds
        locationOrigin = ScrollOrigin(y: bounds.minY, cursor: model.cursor, size: bounds.size,
                                      cursorY: textView.lineFragment(at: model.cursor).map { $0.minY - bounds.minY })
    }

    func finishLocationScroll(restoring: Bool) {
        guard let origin = locationOrigin else { return }
        locationOrigin = nil
        // 本文のクリックでフォーカスが移ったときは、クリックした位置を優先する。
        guard restoring else { return }
        // 候補のプレビューを閉じ、本文が元の幅で折り返されてから位置を戻す。
        window?.contentView?.layoutSubtreeIfNeeded()
        scrollVertically(to: restoredY(from: origin), allowBlankAfterEOF: true)
    }

    private func restoredY(from origin: ScrollOrigin) -> CGFloat {
        var y = origin.y
        let size = scrollView.contentView.bounds.size
        if origin.size != size, let cursorY = origin.cursorY,
           let fragment = textView.lineFragment(at: origin.cursor) {
            let wasVisible = cursorY >= 0 && cursorY < origin.size.height
            let offset = wasVisible ? min(cursorY, max(0, size.height - fragment.height)) : cursorY
            y = fragment.minY - offset
        }
        return y
    }

    private func showSearchResult(from origin: ScrollOrigin, revealMatch: Bool = true) {
        let follow = origin.cursor != model.cursor || (revealMatch && model.hasSearchHighlights)
        let y = restoredY(from: origin)
        scrollVertically(to: y, allowBlankAfterEOF: true)
        render(followCursor: follow, verticalOrigin: y, previousRow: model.line(at: origin.cursor))
    }
    var active = true {
        didSet {
            if !active {
                clearYankHighlight()
                dismissGitPreview()
                if document.views.count > 1 { finishSharedInsert() }
                captureViewport()
            }
            updateSelectionColor()
            textView.needsDisplay = true
            lineNumbers.needsDisplay = true
        }
    }

    // 挿入開始時のスナップショットに、次のペインでの編集を巻き込まない。
    private func finishSharedInsert() {
        guard model.mode == .insert else { return }
        if textView.hasMarkedText() { textView.unmarkText() }
        if keepsInsertAsTyped { model.keepInsertAsTyped() }
        _ = key("\u{1b}")
    }

    private var keepsInsertAsTyped = false

    /// 外からの依頼でペインを離れる間に共有中の挿入を確定しても、本文を打ったときのまま残す。
    func keepingInsertAsTyped<Result>(_ leave: () -> Result) -> Result {
        keepsInsertAsTyped = true
        defer { keepsInsertAsTyped = false }
        return leave()
    }

    init(file: EditorFile, board: NSPasteboard, tracksGit: Bool = true, sharing other: FileEditorView? = nil,
         displayURL: URL? = nil) {
        other?.finishSharedInsert()
        document = other?.document ?? Document(file)
        self.displayURL = displayURL ?? file.url
        self.board = board
        model = other.map { VimEditor(sharing: $0.model) } ?? VimEditor(file: file, searchHistory: Self.searchHistory)
        super.init(frame: .zero)
        document.views.add(self)
        other?.captureViewport()
        // 行番号と本文の描画を、共用のステータス行の手前で切り取る。
        clipsToBounds = true
        scrollView.clipsToBounds = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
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
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.owner = self
        scrollView.documentView = textView
        textView.textStorage?.delegate = self
        // 行番号の幅を除いた本文の幅で折り返す。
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
        NotificationCenter.default.addObserver(self, selector: #selector(insertionPointChanged),
            name: NSTextView.didChangeSelectionNotification, object: textView)
        setupRegister()
        syntaxDrawing.editor = self
        render()
        // 外部でコミットしただけならファイルの更新日時は変わらない。
        guard tracksGit else { return }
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
        resetVerticalColumns()
        // 文字の大きさが変わっても、カーソルのある表示行を同じ高さに残す。見えていなければ表示範囲の先頭の行を残す。
        // 範囲選択では、選択の先頭ではなくカーソルの側を基準にする。
        let cursor = model.mode == .insert ? textView.selectedRange().location : model.cursor
        let top = scrollView.contentView.bounds.minY
        var startsAtTop = false
        if pendingViewportY == nil, !textView.hasMarkedText() {
            let line = textView.lineFragment(at: cursor)
            let visible = line?.intersects(textView.visibleRect) == true
            if let kept = visible ? line : topFragment() {
                model.viewportAnchor = visible ? cursor : textView.characterIndex(atY: top + 0.5)
                pendingViewportY = kept.minY - top
                startsAtTop = visible && top <= 0.5
            }
        }
        textView.applyTextFont(PaneFont.editor)
        // 本文の先頭が見えていれば、カーソルのある行が収まる限り先頭のまま動かさない。
        if startsAtTop {
            // 非連続レイアウトの推定座標を使わないよう、カーソルまでの行を先に組む。
            textView.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: cursor))
            if let line = textView.lineFragment(at: cursor) { pendingViewportY = line.minY }
        }
        if let y = pendingViewportY {
            pendingViewportY = min(y, max(0, scrollView.contentView.bounds.height - textView.lineHeight))
        }
        updateLineNumbers()
        // 裏のタブのエディターは、表示したときに並べて位置を戻す。
        if window != nil { layoutSubtreeIfNeeded() }
        restoreViewport()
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

    func detach() {
        document.views.remove(self)
        statusChanged = nil
        textChanged = nil
        willReload = nil
        targetChanged = nil
    }

    func markSaved(_ file: EditorFile) {
        self.file = file
        model.markSaved(file)
        for view in document.views.allObjects { view.statusChanged?() }
    }

    func reload(_ file: EditorFile) {
        let changed = file.target != self.file.target
        let views = document.views.allObjects
        for view in views { view.willReload?() }
        self.file = file
        let reloaded = VimEditor(file: file, searchHistory: Self.searchHistory)
        document.displayedRevision = reloaded.revision
        for view in views {
            view.reloadModel(view === self ? reloaded : VimEditor(sharing: reloaded))
        }
        if changed { for view in views { view.targetChanged?() } }
    }

    private func reloadModel(_ reloaded: VimEditor) {
        if let anchor = model.viewportAnchor, pendingViewportY != nil {
            reloaded.viewportAnchor = min(anchor, reloaded.text.utf16.count)
        }
        locationOrigin = nil
        resetVerticalColumns()
        jumpInvalidated?()
        clearYankHighlight()
        let offset = model.cursor
        let oldY = textView.lineFragment(at: offset).map { $0.minY - scrollView.contentView.bounds.minY }
        let inserting = model.mode == .insert
        gitDiff = EditorGitDiff()
        reloaded.copyJumpList(from: model)
        reloaded.copySearch(from: model)
        model = reloaded
        // 外で書き換えたファイルを行番号で開くと、アクティブになったときの読み直しが後から届く。
        // 文字の位置ではなく、指定された行を保つ。
        if let requested = requestedLine, requested.cursor == offset {
            model.go(toLine: requested.line, recordingJump: false)
            requestedLine?.cursor = model.cursor
        } else {
            model.placeCursor(offset)
        }
        if inserting { model.key("i") }
        setupRegister()
        render(reloading: true, cursorY: oldY)
        captureViewport()
    }

    /// 行番号を指定して開いたときの移動。検索結果からのジャンプと同じく、遠い行は中央へ寄せる。
    func go(toLine line: Int, recordingJump: Bool) {
        if model.mode == .insert {
            if textView.hasMarkedText() { textView.unmarkText() }
            model.placeCursor(textView.selectedRange().location, moving: false)
        }
        resetVerticalColumns()
        jumpInvalidated?()
        clearYankHighlight()
        model.go(toLine: line, recordingJump: recordingJump)
        requestedLine = (line, model.cursor)
        superview?.layoutSubtreeIfNeeded()
        render()
    }

    func key(_ character: Character) -> VimEditor.Action? {
        requestedLine = nil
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
            oldLine = textView.lineFragment(at: startingCursor)
            if let oldLine, oldLine.minY >= clip.bounds.minY - 0.5, oldLine.maxY <= clip.bounds.maxY + 0.5,
               let index = textView.characterIndex(atY: origin.y + 0.5) {
                let top = model.line(at: index)
                // 折り返しを含むと、表示行数をそのまま本文の行番号に足せない。
                if abs(oldLine.minY - origin.y - CGFloat(previousRow - top) * textView.lineHeight) < textView.lineHeight {
                    oldTop = top
                }
            }
        }
        var nextDisplayX: CGFloat?
        let action = model.key(character, viewportTop: oldTop, displayLineTarget: { step, operating in
            // オペレーターやドットは、その時点のカーソル位置から範囲を測る。
            let x = (operating ? nil : displayLineX) ?? textView.columnX(at: startingCursor)
            if !operating { nextDisplayX = x }
            return textView.displayLineTarget(from: startingCursor, step: step, x: x)
        }, wrappedPageTarget: wrappedPageTarget)
        // 次の gj・gk の回数や g を入力している間も、短い表示行に入る前の列を保つ。
        if !model.pending.isEmpty && (character.isNumber || character == "g") {
            nextDisplayX = displayLineX
        }
        displayLineX = nil
        // 回数の途中の 0 と、行頭へ移る単独の 0 はキー解釈後に区別する。
        if oldLine == nil && (model.pending.isEmpty || !character.isNumber) { pageColumn = nil }
        // カーソルが表示範囲外でも、ジャンプを始めた時点の本文を対象にする。
        if case .jump = action { return action }
        if !searching, model.searchInput != nil {
            searchOrigin = ScrollOrigin(y: origin.y, cursor: startingCursor, size: clip.bounds.size,
                                        cursorY: textView.lineFragment(at: startingCursor).map { $0.minY - origin.y })
            render(followCursor: false)
            return action
        }
        let request = model.scrollRequest
        render(followCursor: request == nil, verticalOrigin: origin.y, previousRow: previousRow)
        displayLineX = nextDisplayX
        if case .halfPage(let topRow)? = request, let fragment = textView.lineFragment(at: model.cursor) {
            let available = max(0, clip.bounds.height - fragment.height)
            var offset = min(available, max(0, (oldLine?.minY ?? origin.y) - origin.y))
            if let topRow, let oldTop {
                let phase = origin.y - topOrigin(for: oldTop)
                offset = CGFloat(model.row - topRow) * textView.lineHeight - phase
            }
            followCursorVertically(at: model.cursor, from: fragment.minY - offset, previousRow: previousRow)
        } else if let request, let aligned = alignedOrigin(for: request) {
            scrollVertically(to: aligned, allowBlankAfterEOF: request != .bottom)
        }
        return action
    }

    private var visibleRows: Int {
        max(1, Int(scrollView.contentView.bounds.height / max(1, textView.lineHeight)))
    }

    private func wrappedPageTarget(_ step: Int) -> Int? {
        guard let layout = textView.layoutManager, let container = textView.textContainer,
              let line = textView.lineFragment(at: model.cursor) else { return nil }
        let origin = textView.textContainerOrigin
        let x = pageColumn?.x ?? textView.columnX(at: model.cursor)
        let y = line.midY - origin.y + CGFloat(step) * textView.lineHeight
        let point = NSPoint(x: max(container.lineFragmentPadding, x), y: max(0, y))
        let offset = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard offset != NSNotFound, let target = textView.lineFragment(at: offset) else { return nil }
        let destination = model.line(at: offset)
        let rows = destination - model.row
        // 折り返した行の末尾から次の行の先頭へ移るときは、行数だけでは判別できない。
        func wraps(_ row: Int) -> Bool {
            guard let bounds = textView.lineBounds(for: row, in: model) else { return false }
            return bounds.height > textView.lineHeight * 1.5
        }
        // 折り返しに出会う前に短い行を経由しても、最初の表示列を使う。
        let crossedWrap = pageColumn?.crossedWrap == true
            || abs(target.minY - line.minY) > (CGFloat(abs(rows)) + 0.5) * textView.lineHeight
            || wraps(model.row) || wraps(destination)
        pageColumn = (x, crossedWrap)
        return crossedWrap ? offset : nil
    }

    private func topOrigin(for row: Int) -> CGFloat {
        row > 0 ? textView.lineFragment(at: model.start(of: row))?.minY ?? 0 : 0
    }

    // 上下の余裕は本文の行番号ではなく、カーソルのある表示行から測る。
    private func origin(for fragment: NSRect, rowsAbove: Int) -> CGFloat {
        let y = fragment.minY - CGFloat(rowsAbove) * textView.lineHeight
        return y <= textView.textContainerOrigin.y + 0.5 ? 0 : y
    }

    private func alignedOrigin(for request: VimEditor.ScrollRequest) -> CGFloat? {
        guard let fragment = textView.lineFragment(at: model.cursor) else { return nil }
        let middle = (visibleRows - 1) / 2
        switch request {
        case .top:
            let remaining = max(0, Int((textView.bounds.height - fragment.maxY) / textView.lineHeight))
            let above = min(VimEditor.scrollContext, max(middle, visibleRows - remaining - 1))
            return origin(for: fragment, rowsAbove: above)
        case .center:
            return origin(for: fragment, rowsAbove: middle)
        case .bottom:
            let y = origin(for: fragment, rowsAbove: visibleRows - 1 - min(VimEditor.scrollContext, middle))
            return min(y, max(0, textView.bounds.height - scrollView.contentView.bounds.height))
        case .halfPage:
            return nil
        }
    }

    private func scrollVertically(to origin: CGFloat, allowBlankAfterEOF: Bool = false) {
        guard let clip = scrollView.contentView as? EditorClipView else { return }
        // zt と zz で本文末尾の下に出た空きを、上へ戻るにつれて詰める。
        clip.trailingScrollLimit = max(0, allowBlankAfterEOF ? origin : min(origin, clip.trailingScrollLimit))
        var bounds = clip.bounds
        bounds.origin = NSPoint(x: 0, y: origin)
        let constrained = clip.constrainBoundsRect(bounds).origin
        guard clip.bounds.origin != constrained else { return }
        clip.scroll(to: constrained)
        scrollView.reflectScrolledClipView(clip)
    }

    func render(reloading: Bool = false, followCursor: Bool = true,
                verticalOrigin: CGFloat? = nil, previousRow: Int? = nil, cursorY: CGFloat? = nil) {
        // 別ペインからのジャンプなど、キー入力を経ない移動には横位置を引き継がない。
        displayLineX = nil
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
        } else if reloading {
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
        if reloading { layoutSubtreeIfNeeded() }
        if followCursor && window != nil {
            textView.scrollRangeToVisible(NSRange(location: model.cursor, length: 0))
            // 再読み込みで表示範囲より前の行が変わると、同じ行でも本文中の座標が変わる。
            var origin = originY
            if let cursorY, let line = textView.lineFragment(at: model.cursor) { origin = line.minY - cursorY }
            followCursorVertically(at: model.cursor, from: origin, previousRow: previousRow)
        }
        textView.needsDisplay = true
        statusChanged?()
        refreshOtherViews()
    }

    // キーによる変更と NSTextStorage から届く日本語入力の両方を反映する。
    private func refreshOtherViews() {
        guard document.displayedRevision != model.revision else { return }
        document.displayedRevision = model.revision
        textChanged?()
        for view in document.views.allObjects where view !== self {
            view.resetVerticalColumns()
            view.clearYankHighlight()
            // 本文は更新済みで、TextKit にはまだ古い本文がある。同じ表示行を同じ高さに残す。
            if view.pendingViewportY == nil {
                let text = view.textView
                let cursor = text.lineFragment(at: text.selectedRange().location)
                let visible = cursor?.intersects(text.visibleRect) == true && view.model.mode == .normal
                if visible { view.model.viewportAnchor = view.model.cursor }
                if let line = visible ? cursor : view.topFragment() {
                    view.pendingViewportY = line.minY - view.scrollView.contentView.bounds.minY
                }
            }
            view.render(followCursor: false)
            if view.window != nil && view.needsLayout { view.layoutSubtreeIfNeeded() }
            view.restoreViewport()
        }
    }

    func restoreCursor(_ offset: Int) {
        model.placeCursor(offset)
        if window == nil {
            // 連続してタブを開き直すと、読み終わる前に裏へ回る。最初の表示までスクロールを待つ。
            revealRestoredCursor = true
        } else {
            superview?.layoutSubtreeIfNeeded()
        }
        render()
    }

    // 裏のタブでは、表示したときに決まった幅で折り返してから同じ高さへ戻す。
    func restoreViewport() {
        guard window != nil else { return }
        if revealRestoredCursor {
            revealRestoredCursor = false
            pendingViewportY = nil
            render()
            return
        }
        guard let y = pendingViewportY else { return }
        if let anchor = model.viewportAnchor {
            // 非連続レイアウトで、スクロール先が推定座標のままにならないようにする。
            textView.scrollRangeToVisible(NSRange(location: anchor, length: 0))
            if let line = textView.lineFragment(at: anchor) { scrollVertically(to: line.minY - y) }
        }
        pendingViewportY = nil
        captureViewport()
    }

    private func topFragment() -> NSRect? {
        guard let index = textView.characterIndex(atY: scrollView.contentView.bounds.minY + 0.5) else { return nil }
        return textView.lineFragment(at: index)
    }

    private func captureViewport() {
        guard !active, pendingViewportY == nil, !rendering, document.views.count > 1 else { return }
        model.viewportAnchor = textView.characterIndex(atY: scrollView.contentView.bounds.minY + 0.5)
    }

    private func contextOrigin(for cursorLine: NSRect, from origin: CGFloat, moved: Bool) -> CGFloat {
        let rows = visibleRows
        let middle = (rows - 1) / 2
        let context = min(VimEditor.scrollContext, middle)
        let top = self.origin(for: cursorLine, rowsAbove: context)
        let bottom = self.origin(for: cursorLine, rowsAbove: rows - context - 1)
        let centered = self.origin(for: cursorLine, rowsAbove: middle)
        let height = max(1, textView.lineHeight)
        if rows < 2 * VimEditor.scrollContext && moved {
            if origin <= 0.5, rows >= 3 {
                // 先頭行が見えている間は、中央を越えるまで表示を送らない。
                if cursorLine.minY <= textView.textContainerOrigin.y + CGFloat(rows / 2) * height + 0.5 { return 0 }
                if bottom <= textView.textContainerOrigin.y + height + 0.5 { return bottom }
            }
            return centered
        }
        if top < origin - 0.5 {
            let shift = (origin - top) / height
            return shift >= CGFloat(max(2, rows / 2 - 1)) - 0.5 ? centered : top
        }
        if bottom > origin + 0.5 {
            let outside = (cursorLine.maxY - scrollView.contentView.bounds.height - origin) / height
            // Neovim は近くなら必要な行数だけスクロールし、遠くなら中央に置く。
            if outside + CGFloat(VimEditor.scrollContext) > CGFloat(rows + 1) {
                return centered
            }
            if outside > CGFloat((rows + 1) / 2) { return self.origin(for: cursorLine, rowsAbove: rows / 2) }
            return bottom
        }
        return origin
    }

    func followCursorVertically(at offset: Int, from origin: CGFloat, previousRow: Int?) {
        guard let fragment = textView.lineFragment(at: offset) else { return }
        let row = model.line(at: offset)
        let moved = row != previousRow || (visibleRows < 2 * VimEditor.scrollContext
            && fragment.minY != textView.lineFragment(at: model.start(of: row))?.minY)
        scrollVertically(to: contextOrigin(for: fragment, from: origin, moved: moved))
    }

    // 挿入中は本文やスクロール位置が変わらず、AppKitの選択位置だけが動くことがある。
    @objc private func insertionPointChanged() {
        if model.mode == .insert { lineNumbers.needsDisplay = true }
    }

    private func updateLineNumbers() {
        let digit = ceil(max(("0" as NSString).size(withAttributes: [.font: PaneFont.lineNumber]).width,
                             ("0" as NSString).size(withAttributes: [.font: PaneFont.currentLineNumber]).width))
        let width = CGFloat(max(2, String(model.lineCount).count)) * max(8, digit) + 10
        if lineNumberWidth.constant != width {
            resetVerticalColumns()
            if lineNumberWidth.constant > 0 && pendingViewportY == nil { revealAfterResize = true }
            lineNumberWidth.constant = width
        }
        lineNumbers.needsDisplay = true
    }

    private var lastScrollOrigin = NSPoint.zero
    @objc private func scrollBoundsChanged(_: Notification) {
        let origin = scrollView.contentView.bounds.origin
        if origin != lastScrollOrigin {
            lastScrollOrigin = origin
            if !rendering { captureViewport() }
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
        refreshOtherViews()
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

final class EditorTextView: NSTextView {
    // 右クリックはBrowserWindowで扱う。入力中などメニューを出さない場合も標準項目は使わない。
    override func menu(for event: NSEvent) -> NSMenu? { nil }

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

    func lineFragment(at offset: Int) -> NSRect? {
        guard let layout = layoutManager else { return nil }
        let text = string as NSString
        let fragment: NSRect
        if offset >= text.length && (text.length == 0 || text.character(at: text.length - 1) == 10) {
            fragment = layout.extraLineFragmentRect
        } else {
            let index = min(offset, text.length - 1)
            fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        }
        return fragment.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    // TextKitの空の最終行にはグリフがなく、characterIndexは前の行を指す。
    func emptyLastLineStart(atY y: CGFloat) -> Int? {
        guard let model = owner?.model else { return nil }
        let start = model.start(of: model.lineCount - 1)
        guard start == (string as NSString).length, let extra = lineFragment(at: start), y >= extra.minY else { return nil }
        return start
    }

    func characterIndex(atY y: CGFloat) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        let point = NSPoint(x: textContainer.lineFragmentPadding, y: y - textContainerOrigin.y)
        return layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
    }

    fileprivate func columnX(at offset: Int) -> CGFloat {
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        guard offset < (string as NSString).length else { return container.lineFragmentPadding }
        let glyph = layout.glyphIndexForCharacter(at: offset)
        return layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minX
    }

    fileprivate func displayLineTarget(from offset: Int, step: Int, x: CGFloat) -> Int? {
        guard let layout = layoutManager, let container = textContainer else { return nil }
        let text = string as NSString
        guard text.length > 0 else { return nil }
        let hasEmptyLastLine = text.character(at: text.length - 1) == 10
        let end = layout.numberOfGlyphs
        var glyph = offset < text.length ? layout.glyphIndexForCharacter(at: offset) : end
        var line = NSRange()
        var rect = NSRect.zero
        if glyph < end { rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line) }
        else { line = NSRange(location: end, length: 0) }

        // フォントや絵文字によって高さが違うので、隣の表示行のグリフを順にたどる。
        for i in 0..<abs(step) {
            glyph = step > 0 ? NSMaxRange(line) : line.location - 1
            if glyph == end && hasEmptyLastLine && line.length > 0 { return text.length }
            guard glyph >= 0, glyph < end else {
                if i == 0 { return nil }
                break
            }
            rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        }
        let chars = layout.characterRange(forGlyphRange: line, actualGlyphRange: nil)
        guard chars.length > 0 else { return nil }
        let point = NSPoint(x: max(container.lineFragmentPadding, x), y: rect.midY)
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        // 短い表示行の右側では次の表示行の先頭が返ることがある。
        let target = min(max(chars.location, index), NSMaxRange(chars) - 1)
        return text.rangeOfComposedCharacterSequence(at: target).location
    }

    // ガターの差分と行単位のヤンクは、折り返した先も同じ行として扱う。
    func lineBounds(for row: Int, in model: VimEditor) -> NSRect? {
        let end = row + 1 < model.lineCount ? model.start(of: row + 1) - 1 : (string as NSString).length
        guard let first = lineFragment(at: model.start(of: row)), let last = lineFragment(at: end) else { return nil }
        return first.union(last)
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
        owner?.resetVerticalColumns()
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
        // 描画を求められた範囲に表示行ごとに絞る。
        layoutManager.enumerateLineFragments(forGlyphRange: visibleGlyphs) { _, used, _, line, _ in
            let strip = used.intersection(visible)
            guard !strip.isEmpty else { return }
            let visibleLine = NSIntersectionRange(line, layoutManager.glyphRange(forBoundingRect: strip, in: textContainer))
            let chars = layoutManager.characterRange(forGlyphRange: visibleLine, actualGlyphRange: nil)
            visit(chars, strip)
        }
    }

    func visibleJumpLines(in pane: UUID) -> [EditorJump.Line] {
        guard let layoutManager, let textContainer, let model = owner?.model else { return [] }
        let text = string as NSString
        let visible = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        guard !visible.isEmpty else { return [] }
        // 幅変更直後の非連続レイアウトでは、離れた行の推定位置が表示範囲に入る。
        // 上下の一部だけ見える行も含めて、表示可能な行数より先を削除先にしない。
        guard let first = characterIndex(atY: visibleRect.minY + 0.5), first < text.length else { return [] }
        let limit = model.line(at: first) + Int(ceil(visible.height / lineHeight)) + 1
        let end = limit < model.lineCount ? model.start(of: limit) : text.length
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        var ranges = [NSRange]()
        // 横方向は常に全体が見える。表示行を本文の改行までつないで折り返しをまたぐ一致も拾う。
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, line, stop in
            guard rect.intersects(visible), line.length > 0 else { return }
            let chars = layoutManager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
            guard chars.length > 0 else { return }
            if NSMaxRange(chars) > end {
                stop.pointee = true
                return
            }
            if let last = ranges.last, NSMaxRange(last) == chars.location,
               text.character(at: chars.location - 1) != 10 {
                ranges[ranges.count - 1].length += chars.length
            } else {
                ranges.append(chars)
            }
        }
        return ranges.map { .init(pane: pane, offset: $0.location, text: text.substring(with: $0)) }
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
            let current = match.isEnterTarget
            var lastBox = NSRect.zero
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
                let part = NSIntersectionRange(line, glyphs)
                let box = layoutManager.boundingRect(forGlyphRange: part, in: textContainer)
                    .offsetBy(dx: origin.x, dy: origin.y)
                lastBox = box
                guard box.intersects(dirtyRect) else { return }
                let chars = layoutManager.characterRange(forGlyphRange: part, actualGlyphRange: nil)
                (current ? PaneStyle.editorCurrentMatch : PaneStyle.editorMatch).setFill()
                box.fill()
                (text.substring(with: NSIntersectionRange(chars, match.range)) as NSString).draw(at: box.origin, withAttributes: [
                    .font: font, .foregroundColor: current ? NSColor.labelColor : PaneStyle.jumpMatch,
                ])
            }
            if let label = match.label, !lastBox.isEmpty {
                let x = min(lastBox.maxX, visibleRect.maxX - width)
                let frame = NSRect(x: x, y: lastBox.minY, width: width, height: lastBox.height)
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
            for row in first...last {
                guard let line = lineBounds(for: row, in: model) else { continue }
                let band = NSRect(x: rect.minX, y: line.minY, width: rect.width, height: line.height)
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
        guard let offset = view.emptyLastLineStart(atY: y) ?? view.characterIndex(atY: y) else { return }
        let row = editor.model.line(at: offset)
        let anchor = max(offset, editor.model.start(of: row))
        guard let line = view.lineBounds(for: row, in: editor.model) else { return }
        // 三角の上半分はひとつ前の行にかかる。最終行の下端も同じ判定にする。
        if abs(y - line.minY) <= 5, editor.gitDiff.deleted.contains(row) {
            editor.showGitPreview(row: row, deletion: row, at: anchor)
        } else if abs(y - line.maxY) <= 5, editor.gitDiff.deleted.contains(row + 1) {
            editor.showGitPreview(row: row, deletion: row + 1, at: anchor)
        } else if y >= line.minY, y < line.maxY,
                  editor.gitDiff.modified.contains(row) || editor.gitDiff.added.contains(row) {
            editor.showGitPreview(row: row, at: anchor)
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
        let cursor = editor.model.mode == .insert ? view.selectedRange().location : editor.model.cursor
        let currentRow = editor.model.line(at: cursor)
        let regular: [NSAttributedString.Key: Any] = [.font: PaneFont.lineNumber,
                                                       .foregroundColor: NSColor.secondaryLabelColor]
        let current: [NSAttributedString.Key: Any] = [.font: PaneFont.currentLineNumber,
                                                       .foregroundColor: NSColor.white]
        for row in first...last {
            guard let fragment = view.lineBounds(for: row, in: editor.model) else { continue }
            let point = convert(fragment.origin, from: view)
            let highlighted = editor.active && row == currentRow
            if highlighted, let head = view.lineFragment(at: editor.model.start(of: row)) {
                // 折り返した行も番号は先頭にだけ描く。左のGit差分と右の境界線は残す。
                PaneStyle.cursor.setFill()
                NSRect(x: 5, y: point.y, width: bounds.width - 6, height: head.height).fill()
            }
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
            let attrs = highlighted ? current : regular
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
