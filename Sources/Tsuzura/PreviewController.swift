import AppKit
import WebKit
import Quartz
import TsuzuraCore
import UniformTypeIdentifiers

@MainActor
final class PreviewController: NSViewController {
    struct FolderSource: Sendable {
        let fileSystem: any FileSystem
        let showsHiddenFiles: Bool
        let pane: ObjectIdentifier
        let revision: UInt64
        var loadGitMarks: (@MainActor @Sendable (FileEntry) async -> GitDirectoryMarks?)? = nil
    }

    typealias ReadFolder = @Sendable (any FileSystem, URL, Bool, Date?) async -> FolderPreviewRead?
    typealias ReadText = @Sendable (any FileSystem, URL) async -> FileTextPreview?
    typealias ReadLinkTarget = @Sendable (any FileSystem, URL) async -> (entry: FileEntry, isRegularFile: Bool)?
    typealias ReadImageDimensions = @Sendable (any FileSystem, URL) async -> (width: Int, height: Int)?

    private struct FolderRequest {
        let entry: FileEntry
        let source: FolderSource
        var directory: URL { entry.url }
    }

    private struct DisplayedLink {
        let target: FileEntry?

        func matches(_ current: FileEntry?) -> Bool {
            guard let target, let current else { return target == nil && current == nil }
            return target.matchesPreviewFile(as: current)
        }
    }

    // 編集中の本文は持たない。描き始める時にエディターから取り、後回しにしている間に捨てた変更を出さない。
    private struct WebRender {
        /// ファイルから読んだ本文。
        let preview: FileTextPreview
        let url: URL
        let file: FileEntry?
        let link: DisplayedLink?
        let markdown: Bool
        let grammar: String?
        var keepsScroll: Bool
        /// 表示中の本文と比べて、変わったところだけを差し替えるか。
        var patches = false
    }

    private(set) var pending: Task<Void, Never>?
    private var requested: FileEntry?
    private var isCandidate = false
    var showsMarkdownCandidate: Bool { isCandidate && markdownPage != nil }
    private var changes: GitChangePreview?
    private var changeRead: Task<Void, Never>?
    private(set) var changePage: WebPreview?
    private var grepOffset: Int?
    private var requestedFolderSource: FolderSource?
    private var queuedFolderRead: FolderRequest?
    private var folderRead: Task<Void, Never>?
    private var queuedFolderGitRead: FolderRequest?
    private var folderGitRead: Task<Void, Never>?
    private(set) var textRead: Task<Void, Never>?
    /// rereads は、表示中のMarkdownを編集に合わせて描き直すための読み込みか。
    private var queuedTextRead: (entry: FileEntry, source: FolderSource, grepOffset: Int?, resolvesCandidate: Bool, rereads: Bool)?
    private var warmingWeb = false
    private var deferredWebRender: WebRender?
    private var imageRead: Task<Void, Never>?
    private var queuedImageRead: (url: URL, fileSystem: any FileSystem)?
    /// 続けて選んだ項目の更新をまとめる時間。テストでは短くする。
    var updateDelay: Duration = .milliseconds(120)
    var isUpdating: Bool { pending != nil || folderRead != nil || textRead != nil || imageRead != nil || changeRead != nil }
    private var textScroll: NSScrollView?
    private var textRevision = 0
    private var linkRevision: Int?
    private(set) var webPreview: WebPreview?
    private var displayedMarkdown: WebRender?
    private(set) var markdownSource: String?
    private(set) var markdownScroll: MarkdownScroll?
    /// 編集中の本文で描き直すまでに、入力が止まるのを待つ時間。テストでは短くする。
    var draftDelay: Duration = .milliseconds(300)
    /// すべてのタブとペインで開いているエディター。
    var openEditors: () -> [FileEditorView] = { [] }
    /// 編集中の本文を出す対象か。候補を選んでいる間は保存済みの内容を出す。
    private var showsDraft = false
    /// 表示しているか描いている途中のMarkdownを読んだファイル。
    private var markdownFile: EditorFile.Identity?
    /// 表示中のファイルを開いているエディター。ほかのペインやタブで開いているものも含む。
    /// リンクの先が替わることがあるので、パスではなく、本文を読んだファイルの実体で照らす。
    private var draftEditor: FileEditorView? {
        guard showsDraft, let markdownFile else { return nil }
        if let editor = markdownScroll?.editor, editor.file.identity.matches(markdownFile) { return editor }
        return openEditors().first { $0.file.identity.matches(markdownFile) }
    }
    private(set) var draftWait: Task<Void, Never>?
    private var queuedDraft = false
    /// 保存前の本文を表示しているか、描いている途中か。WebKitで描けず、色なしで表示しているときも含む。
    private var hasDraftOnPage = false
    private var drawingDraft = false
    private var consecutiveWebFailures = 0
    private(set) var webRetry: Task<Void, Never>?
    private let waitForWebRetry: @MainActor () async -> Void
    private let makeWebPreview: () -> WebPreview
    private var folderList: FolderPreviewList?
    private var listedFolderModificationDate: Date?
    private var quickLook: QLPreviewView?
    private var displayedFile: FileEntry?
    private var displayedLink: DisplayedLink?
    private let makeQuickLook: () -> QLPreviewView?
    private let readFolder: ReadFolder
    private let readText: ReadText
    private let readLinkTarget: ReadLinkTarget
    private let readImageDimensions: ReadImageDimensions
    private let resolveContentType: (FileEntry) -> UTType?
    private let heading = NSTextField(labelWithString: "")
    private let kindValue = NSTextField(labelWithString: "")
    private let sizeValue = NSTextField(labelWithString: "")
    private let modifiedValue = NSTextField(labelWithString: "")
    private let dimensionsValue = NSTextField(labelWithString: "")
    private let grid = NSGridView()
    private var dimensionsRow: NSGridRow { grid.row(at: 3) }
    private let metadata = NSStackView()
    private let media = NSLayoutGuide()
    private var emptyBottom: NSLayoutConstraint!
    private var metadataBottom: NSLayoutConstraint!

    convenience init(makeQuickLook: @escaping () -> QLPreviewView? = { QLPreviewView(frame: .zero, style: .compact) }) {
        self.init(readFolder: FolderPreviewRead.load, makeQuickLook: makeQuickLook)
    }

    init(readFolder: @escaping ReadFolder, readText: @escaping ReadText = { fs, url in
        await FileIO.run { try? fs.readTextPreview(url) }
    }, readLinkTarget: @escaping ReadLinkTarget = { fs, url in
        await FileIO.run { fs.previewTarget(ofSymbolicLink: url) }
    }, readImageDimensions: @escaping ReadImageDimensions = { fs, url in
        await FileIO.run { fs.readImageDimensions(url) }
    }, resolveContentType: @escaping (FileEntry) -> UTType? = { $0.contentType },
         waitForWebRetry: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(30)) },
         makeWebPreview: @escaping () -> WebPreview = { WebPreview() },
         makeQuickLook: @escaping () -> QLPreviewView?) {
        self.waitForWebRetry = waitForWebRetry
        self.makeWebPreview = makeWebPreview
        self.makeQuickLook = makeQuickLook
        self.readFolder = readFolder
        self.readText = readText
        self.readLinkTarget = readLinkTarget
        self.readImageDimensions = readImageDimensions
        self.resolveContentType = resolveContentType
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    isolated deinit {
        webRetry?.cancel()
        changeRead?.cancel()
        pending?.cancel()
        draftWait?.cancel()
        folderRead?.cancel()
        textRead?.cancel()
        imageRead?.cancel()
    }

    override func loadView() {
        view = PreviewBackground()
        view.addLayoutGuide(media)
        metadata.orientation = .vertical
        metadata.alignment = .leading
        metadata.spacing = 8
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        metadata.addArrangedSubview(heading)
        grid.columnSpacing = 12
        grid.rowSpacing = 3
        grid.xPlacement = .leading
        for (title, value) in [("種類", kindValue), ("サイズ", sizeValue), ("更新日時", modifiedValue), ("寸法", dimensionsValue)] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .tertiaryLabelColor
            value.font = .systemFont(ofSize: 11)
            value.textColor = .secondaryLabelColor
            value.lineBreakMode = .byTruncatingTail
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            grid.addRow(with: [label, value])
        }
        dimensionsRow.isHidden = true
        grid.column(at: 0).width = 44
        metadata.addArrangedSubview(grid)
        metadata.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metadata)
        emptyBottom = media.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14)
        metadataBottom = media.bottomAnchor.constraint(equalTo: metadata.topAnchor, constant: -12)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            media.topAnchor.constraint(equalTo: view.topAnchor, constant: 40),
            media.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            media.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            emptyBottom,
            metadata.leadingAnchor.constraint(equalTo: media.leadingAnchor),
            metadata.trailingAnchor.constraint(equalTo: media.trailingAnchor),
            metadata.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
            heading.widthAnchor.constraint(lessThanOrEqualTo: metadata.widthAnchor),
            grid.widthAnchor.constraint(lessThanOrEqualTo: metadata.widthAnchor),
        ])
        metadata.isHidden = true
    }

    func update(_ entry: FileEntry?, immediately: Bool = false, folderSource: FolderSource? = nil,
                grepOffset: Int? = nil, resolvesCandidate: Bool = false, changes: GitChangePreview? = nil,
                editor: FileEditorView? = nil, showsDraft: Bool = false) {
        self.showsDraft = showsDraft
        let previousEditor = markdownScroll?.editor
        // 一覧とエディターの切り替えでは、同じファイルのページをそのまま使う。
        if let editor, entry != nil, FileTextPreview.isMarkdown(editor.file.target) {
            if markdownScroll?.editor !== editor {
                markdownScroll?.editor?.textChanged = nil
                markdownScroll = MarkdownScroll(editor: editor, preview: self)
                editor.textChanged = { [weak self] in self?.scheduleDraft() }
            }
        } else {
            markdownScroll?.editor?.textChanged = nil
            markdownScroll = nil
        }
        if entry?.url != requested?.url {
            draftWait?.cancel()
            draftWait = nil
            queuedDraft = false
            markdownFile = nil
            hasDraftOnPage = false
        }
        // 入力が止まるのを待つ間にペインを移っても、最後の本文まで描く。
        if markdownScroll?.editor !== previousEditor, draftEditor?.model.dirty == true { scheduleDraft() }
        // 変更を捨ててもファイルの更新日時は変わらない。保存前の本文が残っていたら読み直す。
        let restoresSaved = hasDraftOnPage && draftEditor?.model.dirty != true
        if let grepOffset, self.grepOffset == grepOffset, let entry, let requested,
           entry.path.utf8.elementsEqual(requested.path.utf8), folderSource?.pane == requestedFolderSource?.pane { return }
        let sameSource = folderSource?.pane == requestedFolderSource?.pane
            && folderSource?.revision == requestedFolderSource?.revision
        if resolvesCandidate, isCandidate, sameSource, self.changes === changes, let entry, let requested,
           entry.path.utf8.elementsEqual(requested.path.utf8), !immediately || pending == nil { return }
        let sameMode = self.grepOffset == grepOffset && isCandidate == resolvesCandidate && self.changes === changes
        self.grepOffset = grepOffset
        let source = entry?.isDirectory == true ? folderSource : nil
        let isLink = entry?.isDirectory == false && entry?.contentType == .symbolicLink
        let retainsFolder = if let entry, entry.isDirectory, let requested, requested.isDirectory,
                               let source, let previous = requestedFolderSource {
            entry.path.utf8.elementsEqual(requested.path.utf8)
                && entry.reference.matchesFileIdentity(of: requested.reference) != false
                && source.pane == previous.pane && source.showsHiddenFiles == previous.showsHiddenFiles
        } else { false }
        let sameEntry = if let entry, let requested {
            if isLink {
                entry.matchesPreviewFile(as: requested)
            } else {
                (source != nil ? retainsFolder && source?.revision == requestedFolderSource?.revision : entry.isSameItem(as: requested))
                    && entry.modificationDate == requested.modificationDate && entry.itemSize == requested.itemSize
            }
        } else { false }
        if !resolvesCandidate, sameMode, sameEntry, !isLink || sameSource, !restoresSaved,
           !immediately || pending == nil { return }
        // 一覧の読み直しだけではリンク先の変更は分からない。照合が終わるまで表示を保つ。
        textRevision += 1
        let retainsLink = sameMode && sameEntry && isLink && folderSource != nil && displayedLink != nil && !restoresSaved
        // ペインを移っても同じページを再利用する間は、行の同期先を残す。
        if !retainsLink && (!sameMode || entry?.url != requested?.url || entry?.isDirectory == true
                            || folderSource?.pane != requestedFolderSource?.pane && !restoresSaved) {
            displayedMarkdown = nil
        }
        pending?.cancel()
        pending = nil
        queuedFolderRead = nil
        folderRead?.cancel()
        queuedFolderGitRead = nil
        folderGitRead?.cancel()
        queuedTextRead = nil
        deferredWebRender = nil
        textRead?.cancel()
        changeRead?.cancel()
        changeRead = nil
        changePage?.isHidden = true
        if self.changes !== changes {
            changePage?.removeFromSuperview()
            changePage = nil
            self.changes = changes
        }
        if !retainsLink {
            // 同じMarkdownを読み直す間は、前の本文を消さずに待つ。
            if markdownPage == nil {
                markdownSource = nil
                webPreview?.isHidden = true
            }
            displayedLink = nil
        }
        requested = entry
        isCandidate = resolvesCandidate
        requestedFolderSource = folderSource
        if !retainsFolder {
            listedFolderModificationDate = nil
            folderList?.clear()
            folderList?.scroll.isHidden = true
        }
        guard let entry else {
            textScroll?.isHidden = true
            clearQuickLook()
            if isViewLoaded {
                clearImageDimensions()
                metadataBottom.isActive = false
                emptyBottom.isActive = true
                metadata.isHidden = true
            }
            return
        }
        let media: (checksText: Bool, readsImageDimensions: Bool)
        if resolvesCandidate {
            textScroll?.isHidden = true
            // 属性を待つ間も、ファイル名からテキスト判定が必要と分かる場合は前の本文を消す。
            let type = UTType(filenameExtension: entry.url.pathExtension) ?? .data
            if changes != nil || entry.isDirectory || Self.needsTextCheck(type, at: entry.url) { clearQuickLook() }
            showMetadata(entry, kind: "")
            media = (false, false)
        } else {
            media = prepareMedia(entry, folderSource: folderSource, retainsLink: retainsLink)
        }
        if immediately {
            display(entry, checkText: media.checksText, readsImageDimensions: media.readsImageDimensions,
                    folderSource: folderSource, resolvesCandidate: resolvesCandidate)
            return
        }
        pending = Task { [weak self, updateDelay] in
            try? await Task.sleep(for: updateDelay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.display(entry, checkText: media.checksText, readsImageDimensions: media.readsImageDimensions,
                         folderSource: folderSource, resolvesCandidate: resolvesCandidate)
        }
    }

    private func prepareMedia(_ entry: FileEntry, folderSource: FolderSource?, retainsLink: Bool = false)
        -> (checksText: Bool, readsImageDimensions: Bool) {
        let isLink = !entry.isDirectory && entry.contentType == .symbolicLink
        let type = resolveContentType(entry) ?? (entry.isDirectory ? UTType.folder : .data)
        let checkText = !entry.isDirectory && folderSource != nil && (grepOffset != nil || isLink || Self.needsTextCheck(type, at: entry.url))
        let readsImageDimensions = folderSource != nil && !entry.isDirectory && !isLink && grepOffset == nil
            && type.supportsImageDimensions
        if !retainsLink {
            if entry.isDirectory || checkText {
                textScroll?.isHidden = true
                clearQuickLook()
            }
            showMetadata(entry, kind: checkText ? "" : type.localizedDescription ?? "ファイル",
                         expectsImageDimensions: readsImageDimensions)
        }
        return (checkText, readsImageDimensions)
    }

    private func showMetadata(_ entry: FileEntry, kind: String, expectsImageDimensions: Bool = false) {
        _ = view
        clearImageDimensions(keepsRowVisible: expectsImageDimensions)
        heading.stringValue = entry.name
        heading.toolTip = entry.name
        kindValue.stringValue = kind
        sizeValue.stringValue = entry.itemSize.map(FileListSize.string) ?? "—"
        grid.row(at: 1).isHidden = entry.isDirectory
        modifiedValue.stringValue = entry.modificationDate.map(FileListDate.string) ?? "—"
        // QLPreviewViewには描画失敗の通知がない。拡張機能にも描画の機会を残し、項目情報は常に読めるようにする。
        metadata.isHidden = false
        emptyBottom.isActive = false
        metadataBottom.isActive = true
    }

    private func display(_ entry: FileEntry, checkText: Bool, readsImageDimensions: Bool, folderSource: FolderSource?,
                         resolvesCandidate: Bool = false) {
        if resolvesCandidate, let folderSource {
            queuedTextRead = (entry, folderSource, nil, true, false)
            startTextRead()
            return
        }
        if entry.isDirectory {
            if let folderSource {
                queuedFolderRead = FolderRequest(entry: entry, source: folderSource)
                startFolderRead()
            }
            return
        }
        if let folderSource, checkText {
            queuedTextRead = (entry, folderSource, grepOffset, false, false)
            startTextRead()
        } else {
            showQuickLook(entry)
        }
        if readsImageDimensions, let folderSource {
            requestImageDimensions(at: entry.url, fileSystem: folderSource.fileSystem)
        }
    }

    private nonisolated static let misidentifiedTypes: Set<String> = [
        "public.mpeg-2-transport-stream", "public.avchd-mpeg-2-transport-stream",
    ]

    static func showsPreviewWhileEditing(_ url: URL) -> Bool {
        FileTextPreview.isMarkdown(url) || usesQuickLookForSource(url)
    }

    private static func usesQuickLookForSource(_ url: URL) -> Bool {
        ["html", "htm", "svg"].contains(url.pathExtension.lowercased())
    }

    private static func needsTextCheck(_ type: UTType?, at url: URL) -> Bool {
        // 一覧ではQuick Lookで描画する。全文検索はこの判定を通らず、一致行のソースを読む。
        if usesQuickLookForSource(url) { return false }
        if let type, type.isDynamic || type == .data || misidentifiedTypes.contains(type.identifier) { return true }
        if url.pathExtension.isEmpty && type == .unixExecutable { return true }
        return PreviewLanguage.file(url) != nil || type?.conforms(to: .plainText) == true
    }

    private func startTextRead() {
        guard textRead == nil else { return }
        if !warmingWeb, webRetry == nil, let render = deferredWebRender {
            deferredWebRender = nil
            textRead = Task { [weak self] in
                await self?.renderWebPreview(render)
                self?.finishTextRead()
            }
            return
        }
        guard let request = queuedTextRead else {
            // WebKitの再試行を待つ間も、色なしの本文を最後の編集に合わせる。
            if queuedDraft, pending == nil, !warmingWeb { startDraftRender() }
            return
        }
        queuedTextRead = nil
        textRead = Task { [weak self, readText, readLinkTarget, displayedLink] in
            defer { self?.finishTextRead() }
            let fileSystem = request.source.fileSystem
            if request.resolvesCandidate {
                // 属性の取得もリンク先や本文と同じ枠で行い、同期I/Oが戻るまでは次の取得を始めない。
                let entry = await FileIO.run { fileSystem.previewEntry(at: request.entry.url) } ?? request.entry
                guard let self, !Task.isCancelled else { return }
                if entry.isDirectory != request.entry.isDirectory {
                    listedFolderModificationDate = nil
                    folderList?.clear()
                    folderList?.scroll.isHidden = true
                }
                requested = entry
                if let changes {
                    showMetadata(entry, kind: entry.contentType?.localizedDescription ?? "ファイル")
                    // Esc 後の通常プレビューが差分の描画を待たずに済むよう、本文の読み込み枠を返す。
                    changeRead = Task { [weak self] in
                        guard !Task.isCancelled else { return }
                        await self?.showChanges(changes, for: entry)
                        if !Task.isCancelled { self?.changeRead = nil }
                    }
                    return
                }
                let media = prepareMedia(entry, folderSource: request.source)
                display(entry, checkText: media.checksText, readsImageDimensions: media.readsImageDimensions,
                        folderSource: request.source)
                return
            }
            if let offset = request.grepOffset {
                let preview = await FileIO.run { try? fileSystem.readGrepPreview(request.entry.url, offset: offset) }
                guard let self, !Task.isCancelled else { return }
                if let preview {
                    await showPreview(preview, at: request.entry.url)
                } else { kindValue.stringValue = "読み込めません" }
                return
            }
            let isLink = request.entry.contentType == .symbolicLink
            let target: (entry: FileEntry, isRegularFile: Bool)? = if isLink {
                await readLinkTarget(fileSystem, request.entry.url)
            } else { nil }
            guard !Task.isCancelled else { return }
            if displayedLink?.matches(target?.entry) == true {
                // 照合のために取り消した描き直しをやり直す。照合の間に未保存の変更が無くなっていたら、ファイルの本文へ戻す。
                if let self, draftWait == nil, hasDraftOnPage || draftEditor?.model.dirty == true { queuedDraft = true }
                return
            }
            let targetType = target.flatMap { self?.resolveContentType($0.entry) }
            let url: URL? = if !isLink {
                request.entry.url
            } else if let target, target.isRegularFile, Self.needsTextCheck(targetType, at: target.entry.url) {
                target.entry.url
            } else { nil }
            if displayedLink != nil {
                self?.displayedLink = nil
                self?.webPreview?.isHidden = true
                if url != nil {
                    self?.textScroll?.isHidden = true
                    self?.clearQuickLook()
                }
                self?.showMetadata(request.entry, kind: "")
            }
            let preview: FileTextPreview? = if let url { await readText(fileSystem, url) } else { nil }
            guard let self, !Task.isCancelled else { return }
            if let preview, let url {
                // 前の読み直しが失敗していると、Quick Lookが出たままになっている。
                if request.rereads { clearQuickLook() }
                await showPreview(preview, at: url, link: isLink ? request.entry.url : nil, file: target?.entry ?? request.entry)
            } else {
                let file = markdownFile
                if request.rereads { showMetadata(request.entry, kind: "") }
                showQuickLook(request.entry, refresh: displayedLink != nil)
                // 読み直しの失敗は一時的なことがある。次の入力かWebKitの再試行で、もう一度読んで確かめる。
                if request.rereads { markdownFile = file }
                if let target, target.isRegularFile, targetType?.supportsImageDimensions == true {
                    requestImageDimensions(at: target.entry.url, fileSystem: fileSystem)
                }
                self.displayedLink = isLink ? DisplayedLink(target: target?.entry) : nil
            }
        }
    }

    private func scheduleDraft() {
        draftWait?.cancel()
        queuedDraft = false
        draftWait = Task { [weak self, draftDelay] in
            repeat {
                try? await Task.sleep(for: draftDelay)
                // 変換中の読みは、確定するまで本文とみなさない。
            } while !Task.isCancelled && self?.draftEditor?.composingRange != nil
            guard !Task.isCancelled, let self else { return }
            draftWait = nil
            queuedDraft = true
            startTextRead()
        }
    }

    // ファイルの読み込みと同じ枠で描く。描いている間に入力が進んだら、次に止まったときに最後の本文だけを描く。
    private func startDraftRender() {
        queuedDraft = false
        guard let draft = currentDraft() else {
            // 取り消しで未保存の変更が無くなった。編集中に外で書き換えられていることがあるので、ファイルから読み直す。
            if hasDraftOnPage { rereadFile() }
            return
        }
        guard var render = displayedMarkdown, markdownPage != nil else {
            // WebKitで描けず、色なしで表示している。差し替える元のページが無いので、開いたときと同じ手順で描く。
            rereadFile()
            return
        }
        // 前の描き直しが途中で取り消されていると、ページがどちらの本文か分からない。
        guard drawingDraft || draft.text != markdownSource else { return }
        drawingDraft = true
        // 描き始める前に :q! で捨てられても、読み直しの対象になるようにする。
        hasDraftOnPage = true
        render.keepsScroll = true
        render.patches = true
        textRead = Task { [weak self, render] in
            await self?.renderWebPreview(render, draft: draft)
            self?.finishTextRead()
        }
    }

    /// 表示中のファイルの、保存していない本文。無ければ、ファイルから読んだ本文を出す。
    private func currentDraft() -> FileTextPreview? {
        guard let editor = draftEditor, editor.model.dirty else { return nil }
        return FileTextPreview(draft: editor.draftText)
    }

    private func rereadFile() {
        guard let requested, let requestedFolderSource else { return }
        // リンク先の照合だけで済ませない。
        displayedLink = nil
        // 読み直している間に再試行の時刻が来ても、前に読んだ本文を描かない。
        deferredWebRender = nil
        queuedTextRead = (requested, requestedFolderSource, grepOffset, false, true)
        startTextRead()
    }

    private func showChanges(_ changes: GitChangePreview, for entry: FileEntry) async {
        let web = changePage ?? WebPreview(content: .gitDiff)
        if changePage == nil {
            installMedia(web)
            changePage = web
            web.processTerminated = { [weak self, weak web] in
                guard let self, let web, changePage === web else { return }
                web.removeFromSuperview()
                changePage = nil
                kindValue.stringValue = "差分を表示できません"
            }
        }
        do {
            try await changes.render(entry, in: web)
            guard !Task.isCancelled, changePage === web else { return }
            web.isHidden = false
        } catch {
            guard !Task.isCancelled, changePage === web else { return }
            kindValue.stringValue = (error as? GitViewError)?.status ?? "差分を表示できません"
        }
    }

    private func clearImageDimensions(keepsRowVisible: Bool = false) {
        queuedImageRead = nil
        imageRead?.cancel()
        dimensionsRow.isHidden = !keepsRowVisible
        dimensionsValue.stringValue = ""
    }

    private func requestImageDimensions(at url: URL, fileSystem: any FileSystem) {
        dimensionsRow.isHidden = false
        queuedImageRead = (url, fileSystem)
        startImageRead()
    }

    private func startImageRead() {
        // 同期I/Oの完了を待ち、待機中は最後に要求された画像だけを残す。
        guard imageRead == nil, let request = queuedImageRead else { return }
        queuedImageRead = nil
        imageRead = Task { [weak self, readImageDimensions] in
            let dimensions = await readImageDimensions(request.fileSystem, request.url)
            guard let self else { return }
            self.imageRead = nil
            if !Task.isCancelled {
                if let dimensions {
                    self.dimensionsValue.stringValue = "\(dimensions.width) × \(dimensions.height)"
                } else {
                    self.dimensionsRow.isHidden = true
                }
            }
            self.startImageRead()
        }
    }

    private func finishTextRead() {
        textRead = nil
        startTextRead()
    }

    func warmUpAfterWindowDisplay() async throws {
        let web = sharedWebPreview()
        warmingWeb = true
        defer {
            warmingWeb = false
            startTextRead()
        }
        try await web.prepareIfNeeded()
        for (language, sample) in WebPreview.frequentSources {
            // 色付けの準備は1言語ずつ行い、一覧で選んだ対象の読み込みを先に通す。
            warmingWeb = false
            startTextRead()
            await Task.yield()
            while let selection = pending ?? textRead {
                try Task.checkCancellation()
                await selection.value
            }
            try Task.checkCancellation()
            guard webPreview === web else { return }
            warmingWeb = true
            try await web.warmUp(language: language, sample: sample)
        }
    }

    private func sharedWebPreview() -> WebPreview {
        if let webPreview { return webPreview }
        let web = makeWebPreview()
        web.configuration.userContentController.add(LinkHandler(self), contentWorld: .defaultClient, name: "previewLink")
        installMedia(web)
        webPreview = web
        web.processTerminated = { [weak self, weak web] in
            guard let self, let web, webPreview === web else { return }
            let wasVisible = !web.isHidden
            discardWebPreview(web)
            if wasVisible, let entry = requested {
                requested = nil
                update(entry, immediately: true, folderSource: requestedFolderSource, grepOffset: grepOffset,
                       resolvesCandidate: isCandidate, editor: markdownScroll?.editor, showsDraft: showsDraft)
            }
        }
        return web
    }

    private func discardWebPreview(_ web: WebPreview) {
        guard webPreview === web else { return }
        web.processTerminated = nil
        web.removeFromSuperview()
        webPreview = nil
        displayedMarkdown = nil
    }

    private func showPreview(_ preview: FileTextPreview, at url: URL, link: URL? = nil, file: FileEntry? = nil) async {
        let language = PreviewLanguage.file(url) ?? PreviewLanguage.shebang(in: preview.text)
        kindValue.stringValue = language?.kind ?? link.flatMap(PreviewLanguage.file)?.kind ?? "テキスト"
        let markdown = preview.matchPosition == nil && FileTextPreview.isMarkdown(url)
        markdownFile = markdown ? preview.file : nil
        let keepsScroll = if let file, let shown = displayedMarkdown, let previous = shown.file {
            file.path.utf8.elementsEqual(previous.path.utf8)
                && (hasDraftOnPage || file.modificationDate != previous.modificationDate || file.itemSize != previous.itemSize)
        } else { false }
        let render = WebRender(preview: preview, url: url, file: file, link: link.map { _ in DisplayedLink(target: file) },
                               markdown: markdown, grammar: language?.grammar, keepsScroll: keepsScroll,
                               // 保存のたびに画像を読み直すと、読み終えるまで欠ける。
                               patches: markdown && keepsScroll && (hasDraftOnPage || draftEditor != nil))
        if warmingWeb || webRetry != nil {
            if !markdown || webRetry != nil {
                let draft = currentDraft()
                hasDraftOnPage = draft != nil
                showPlainTextFallback(draft ?? preview)
            }
            deferredWebRender = render
        } else {
            await renderWebPreview(render)
        }
        guard !Task.isCancelled else { return }
        if preview.matchPosition != nil {
            sizeValue.stringValue = preview.size.map(FileListSize.string) ?? "—"
            modifiedValue.stringValue = preview.modificationDate.map(FileListDate.string) ?? "—"
            if preview.truncated { sizeValue.stringValue += "（一致箇所の前後を表示）" }
        } else {
            // 項目情報を出し直さずに読み直すことがあるので、前の注記へ書き足さない。
            sizeValue.stringValue = requested?.itemSize.map(FileListSize.string) ?? "—"
            if preview.truncated {
                let limit = markdown ? "\(FileTextPreview.markdownByteLimit / (1024 * 1024)) MiB" : "\(FileTextPreview.byteLimit / 1024) KiB"
                sizeValue.stringValue += "（先頭\(limit)を表示）"
            }
        }
    }

    private func renderWebPreview(_ render: WebRender, draft: FileTextPreview? = nil) async {
        textRevision += 1
        let revision = textRevision
        linkRevision = nil
        let web = sharedWebPreview()
        // 保存していない変更があるファイルは、開き直しても外で書き換えられても、エディターの本文を表示する。
        let draft = draft ?? currentDraft()
        let preview = draft ?? render.preview
        if draft != nil { hasDraftOnPage = true }
        do {
            // 描いている間に開いたメニューも、差し替わる前の本文を指している。取り消した描画でもページは差し替わる。
            defer { textRevision += 1 }
            try await web.render(preview, at: render.url, markdown: render.markdown,
                                 language: render.grammar, keepsScroll: render.keepsScroll, patches: render.patches,
                                 retriesImages: draft == nil, revision: revision)
            guard !Task.isCancelled, webPreview === web else { return }
            hasDraftOnPage = draft != nil
            drawingDraft = false
            consecutiveWebFailures = 0
            textScroll?.isHidden = true
            web.isHidden = false
            displayedMarkdown = render.markdown ? render : nil
            linkRevision = render.markdown ? revision : nil
            markdownSource = render.markdown ? preview.text : nil
            if render.markdown {
                markdownScroll?.didRender(keepingScroll: render.keepsScroll, draft: render.patches)
                // ファイルを読んでいる間に進んだ編集を取りこぼさない。入力中なら、止まってから描く。
                if draftWait == nil, draftEditor?.model.dirty == true { queuedDraft = true }
            }
        } catch is CancellationError { return }
        catch {
            if (error as? WKError)?.code == .javaScriptExceptionOccurred {
                web.isHidden = true
                displayedMarkdown = nil
                consecutiveWebFailures = 0
            } else {
                discardWebPreview(web)
                guard !Task.isCancelled else { return }
                consecutiveWebFailures += 1
                if consecutiveWebFailures >= 2 {
                    deferredWebRender = render
                    webRetry = Task { [weak self, waitForWebRetry] in
                        await waitForWebRetry()
                        guard !Task.isCancelled, let self else { return }
                        consecutiveWebFailures = 0
                        webRetry = nil
                        // 待っている間の読み直しが失敗していると、後回しにした描画が無い。
                        if deferredWebRender == nil, showsDraft, markdownFile != nil, markdownPage == nil,
                           textRead == nil, pending == nil {
                            rereadFile()
                        } else { startTextRead() }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            hasDraftOnPage = draft != nil
            showPlainTextFallback(preview)
        }
        // 一覧の再読み込みでリンク先を再利用できるのは、後回しにした描画まで済んだときだけ。
        if deferredWebRender == nil { displayedLink = render.link }
    }

    var markdownPage: WebPreview? {
        guard displayedMarkdown != nil, let webPreview, !webPreview.isHidden else { return nil }
        return webPreview
    }

    func menuSource(at location: NSPoint, in window: NSWindow) -> NSView? {
        [webPreview, textScroll?.documentView].compactMap { $0 }.first {
            $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.contains($0.convert(location, from: nil))
        }
    }

    enum ContextAction {
        case menu(NSMenu)
        case openInTab(@MainActor () -> Void)
    }

    func contextAction(at point: NSPoint, in source: NSView, for pane: PaneController, controlClick: Bool) async -> ContextAction? {
        let revision = textRevision
        let current: @MainActor () -> Bool = { [weak self, weak source, weak pane] in
            guard let self, let source, let pane else { return false }
            return pane.isActivePane && source.window != nil && !source.isHiddenOrHasHiddenAncestor && textRevision == revision
        }
        let selected: Bool
        var link: URL?
        if let web = source as? WebPreview, web === webPreview {
            let y = web.isFlipped ? point.y : web.bounds.height - point.y
            guard let hit = try? await web.callAsyncJavaScript("return previewContext(x, y)",
                arguments: ["x": point.x, "y": y], in: nil, contentWorld: .defaultClient) as? [String: Any] else { return nil }
            selected = hit["selected"] as? Bool == true
            if markdownPage === web, let href = hit["link"] as? String {
                link = Self.webLink(href)
                if controlClick, link == nil, !href.hasPrefix("#"), !href.hasPrefix("[[#"),
                   let url = displayedMarkdown?.url, linkRevision != nil, current() {
                    return .openInTab { [weak pane] in
                        guard current() else { return }
                        pane?.openPreviewDocument(href, from: url, newTab: true, current: current)
                    }
                }
            }
        } else if let text = source as? PreviewTextView {
            selected = text.selectedRange().length > 0
        } else { return nil }
        guard current() else { return nil }
        let menu = ShortcutMenu(title: "")
        let listCopy = source.window?.firstResponder === pane.table && !pane.awaitingPrefixKey
        menu.addCommand("コピー", keyEquivalent: listCopy ? "c" : "", enabled: selected) { [weak self, weak pane] in
            guard current(), let self else { return }
            _ = pane?.copySelection(from: self, filesIfEmpty: false)
        }
        if let link {
            menu.addItem(.separator())
            menu.addCommand("リンクを開く") { [weak pane] in
                if current() { pane?.openExternally(link) }
            }
            menu.addCommand("リンクをコピー") { [weak pane] in
                if current() { pane?.copyPreviewLink(link) }
            }
        }
        return .menu(menu)
    }

    // WKUserContentControllerがハンドラーを保持するため、プレビューは弱参照にする。
    private final class LinkHandler: NSObject, WKScriptMessageHandler {
        weak var preview: PreviewController?
        init(_ preview: PreviewController) { self.preview = preview }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let preview, message.frameInfo.isMainFrame,
                  let web = preview.markdownPage, web === message.webView, !web.isHiddenOrHasHiddenAncestor,
                  let browser = web.window?.windowController as? BrowserWindowController,
                  browser.preview === preview, web.window?.attachedSheet == nil,
                  let source = preview.displayedMarkdown?.url,
                  let data = message.body as? [String: Any], let revision = data["revision"] as? Int,
                  revision == preview.linkRevision, let target = data["target"] as? String else { return }
            let pane = browser.activePane
            let newTab = data["newTab"] as? Bool == true
            if let url = PreviewController.webLink(target) {
                if !newTab { pane.openExternally(url) }
            } else {
                pane.openPreviewDocument(target, from: source, newTab: newTab) { [weak preview, weak web] in
                    preview?.linkRevision == revision && preview?.markdownPage === web && web?.window != nil
                }
            }
        }
    }

    // 外部アプリへ任意のスキームやパスを渡さない。
    private static func webLink(_ value: String) -> URL? {
        guard !value.contains(where: \.isWhitespace), !value.contains("\\"),
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host()?.isEmpty == false,
              url.user() == nil, url.password() == nil else { return nil }
        return url
    }

    // キー入力は一覧が受けるので、表示中の本文から選択範囲だけを取り出す。
    func readSelection(assumingSelection: Bool = false, _ receive: @escaping @MainActor (String) -> Void) -> Bool {
        guard isViewLoaded, view.window != nil else { return false }
        if let web = webPreview, !web.isHiddenOrHasHiddenAncestor {
            guard assumingSelection || web.mayHaveSelection else { return false }
            Task { [weak self, revision = textRevision] in
                let text = try? await web.runScriptString("return previewSelection()", arguments: [:], timeout: .seconds(1))
                // メニューが指した本文が替わったら、新しい選択や一覧のファイルをコピーしない。
                if assumingSelection, self?.textRevision != revision { receive(""); return }
                receive(text ?? "")
            }
            return true
        }
        guard let text = textScroll?.documentView as? NSTextView, !text.isHiddenOrHasHiddenAncestor,
              text.selectedRange().length > 0 else { return false }
        receive((text.string as NSString).substring(with: text.selectedRange()))
        return true
    }

    private func showPlainTextFallback(_ preview: FileTextPreview) {
        textRevision += 1
        // ほかの項目を選ぶと隠れる。表示したままなら同じファイルの描き直しなので、見ていた位置を保つ。
        let keepsScroll = textScroll?.isHidden == false
        let scroll = textScroll ?? NSScrollView()
        let font = PaneFont.preview
        if textScroll == nil {
            let text = PreviewTextView()
            NotificationCenter.default.addObserver(text, selector: #selector(PreviewTextView.refreshFonts),
                                                   name: PaneFont.didChange(.preview), object: nil)
            text.isEditable = false
            text.isSelectable = true
            text.textColor = .labelColor
            text.drawsBackground = false
            text.textContainer?.lineFragmentPadding = 0
            text.isVerticallyResizable = true
            text.autoresizingMask = .width
            text.textContainer?.widthTracksTextView = true
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.documentView = text
            installMedia(scroll)
            textScroll = scroll
        }
        let text = scroll.documentView as? NSTextView
        text?.setSelectedRange(NSRange(location: 0, length: 0))
        text?.textStorage?.setAttributedString(NSAttributedString(string: preview.text, attributes: [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: NSParagraphStyle.editorTabs(for: font),
        ]))
        if !keepsScroll { scroll.contentView.scroll(to: .zero) }
        scroll.isHidden = false
        if let line = preview.highlightedLine, let position = preview.matchPosition {
            text?.textStorage?.addAttribute(.backgroundColor, value: PaneStyle.selection, range: line)
            view.layoutSubtreeIfNeeded()
            text?.scrollRangeToVisible(NSRange(location: position, length: 0))
        }
    }

    private func installMedia(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: media.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: media.trailingAnchor),
            child.topAnchor.constraint(equalTo: media.topAnchor),
            child.bottomAnchor.constraint(equalTo: media.bottomAnchor),
        ])
    }

    private func showQuickLook(_ entry: FileEntry, refresh: Bool = false) {
        displayedMarkdown = nil
        markdownFile = nil
        hasDraftOnPage = false
        webPreview?.isHidden = true
        textScroll?.isHidden = true
        kindValue.stringValue = (resolveContentType(entry) ?? .data).localizedDescription ?? "ファイル"
        if quickLook == nil, let preview = makeQuickLook() {
            preview.autostarts = false
            preview.wantsLayer = true
            preview.layer?.cornerRadius = 6
            preview.layer?.masksToBounds = true
            installMedia(preview)
            quickLook = preview
        }
        guard let quickLook else { return }
        quickLook.isHidden = false
        // 同じURLを設定し直してもQuick Lookが古い内容を保つため、実体の変更も再読み込みする。
        if let displayedFile, displayedFile.path.utf8.elementsEqual(entry.path.utf8) {
            let replaced = displayedFile.reference.matchesFileIdentity(of: entry.reference) == false
            if refresh || replaced || displayedFile.modificationDate != entry.modificationDate || displayedFile.itemSize != entry.itemSize {
                quickLook.refreshPreviewItem()
            }
        } else {
            quickLook.previewItem = entry.url as NSURL
        }
        displayedFile = entry
    }

    private func clearQuickLook() {
        quickLook?.previewItem = nil
        quickLook?.isHidden = true
        displayedFile = nil
    }

    private func startFolderRead() {
        // 同期I/Oから戻るまでは次を始めず、最後に要求されたフォルダだけを待たせる。
        guard folderRead == nil, let request = queuedFolderRead else { return }
        queuedFolderRead = nil
        folderRead = Task { [weak self, readFolder, listedFolderModificationDate] in
            let result = await readFolder(request.source.fileSystem, request.directory, request.source.showsHiddenFiles,
                                          listedFolderModificationDate)
            guard let self else { return }
            self.folderRead = nil
            if !Task.isCancelled, let result {
                switch result {
                case .unchanged: break
                case .loaded(let listing, let date):
                    self.listedFolderModificationDate = date
                    self.showFolder(.success(listing), at: request.directory)
                case .failed(let error):
                    self.listedFolderModificationDate = nil
                    self.showFolder(.failure(error), at: request.directory)
                }
                if self.folderList?.hasItems == true {
                    self.queuedFolderGitRead = request
                    self.startFolderGitRead()
                }
            }
            self.startFolderRead()
        }
    }

    private func startFolderGitRead() {
        // キャンセルした問い合わせが終了するまで、最後に選んだフォルダだけを待たせる。
        guard folderGitRead == nil, let request = queuedFolderGitRead else { return }
        queuedFolderGitRead = nil
        guard let loadGitMarks = request.source.loadGitMarks else { return }
        folderGitRead = Task { [weak self] in
            let marks = await loadGitMarks(request.entry)
            guard let self else { return }
            self.folderGitRead = nil
            if !Task.isCancelled { self.folderList?.updateGitMarks(marks) }
            self.startFolderGitRead()
        }
    }

    private func showFolder(_ result: Result<FolderPreviewListing, DirectoryReadError>, at directory: URL) {
        let list: FolderPreviewList
        if let folderList {
            list = folderList
        } else {
            list = FolderPreviewList()
            let scroll = list.scroll
            scroll.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: media.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: media.bottomAnchor),
            ])
            folderList = list
        }
        list.show(result, at: directory)
        list.scroll.isHidden = false
    }
}

private extension FileEntry {
    func matchesPreviewFile(as other: Self) -> Bool {
        path.utf8.elementsEqual(other.path.utf8) && reference.matchesFileIdentity(of: other.reference) != false
            && modificationDate == other.modificationDate && itemSize == other.itemSize
            && contentType == other.contentType && isDirectory == other.isDirectory
    }
}

private final class PreviewTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    @objc func refreshFonts() { applyTextFont(PaneFont.preview) }
    override var acceptsFirstResponder: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}

private final class PreviewBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.preview.setFill()
        dirtyRect.fill()
    }

    // プレビュー階層へキー割り当てを渡さず、一覧と入力欄の操作を優先する。
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        (window?.windowController as? BrowserWindowController)?.focusActivePane()
    }
}
