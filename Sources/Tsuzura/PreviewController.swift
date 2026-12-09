import AppKit
import Quartz
import TsuzuraCore
import UniformTypeIdentifiers

@MainActor
final class PreviewController: NSViewController {
    struct FolderSource {
        let fileSystem: any FileSystem
        let showsHiddenFiles: Bool
        let pane: ObjectIdentifier
        let revision: UInt64
    }

    typealias ReadFolder = @Sendable (any FileSystem, URL, Bool, Date?) async -> FolderPreviewRead?

    private struct FolderRequest {
        let directory: URL
        let source: FolderSource
    }

    private var pending: Task<Void, Never>?
    private var requested: FileEntry?
    private var requestedFolderSource: FolderSource?
    private var queuedFolderRead: FolderRequest?
    private var folderRead: Task<Void, Never>?
    private var folderList: FolderPreviewList?
    private var listedFolderModificationDate: Date?
    private var quickLook: QLPreviewView?
    private var displayedFile: FileEntry?
    private let makeQuickLook: () -> QLPreviewView?
    private let readFolder: ReadFolder
    private let heading = NSTextField(labelWithString: "")
    private let kindValue = NSTextField(labelWithString: "")
    private let sizeValue = NSTextField(labelWithString: "")
    private let modifiedValue = NSTextField(labelWithString: "")
    private let grid = NSGridView()
    private let metadata = NSStackView()
    private let media = NSLayoutGuide()
    private var emptyBottom: NSLayoutConstraint!
    private var metadataBottom: NSLayoutConstraint!

    convenience init(makeQuickLook: @escaping () -> QLPreviewView? = { QLPreviewView(frame: .zero, style: .compact) }) {
        self.init(readFolder: FolderPreviewRead.load, makeQuickLook: makeQuickLook)
    }

    init(readFolder: @escaping ReadFolder, makeQuickLook: @escaping () -> QLPreviewView?) {
        self.makeQuickLook = makeQuickLook
        self.readFolder = readFolder
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    isolated deinit {
        pending?.cancel()
        folderRead?.cancel()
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
        for (title, value) in [("種類", kindValue), ("サイズ", sizeValue), ("更新日時", modifiedValue)] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .tertiaryLabelColor
            value.font = .systemFont(ofSize: 11)
            value.textColor = .secondaryLabelColor
            value.lineBreakMode = .byTruncatingTail
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            grid.addRow(with: [label, value])
        }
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

    func update(_ entry: FileEntry?, immediately: Bool = false, folderSource: FolderSource? = nil) {
        let source = entry?.isDirectory == true ? folderSource : nil
        let retainsFolder = if let entry, entry.isDirectory, let requested, requested.isDirectory,
                               let source, let previous = requestedFolderSource {
            entry.path.utf8.elementsEqual(requested.path.utf8)
                && entry.reference.matchesFileIdentity(of: requested.reference) != false
                && source.pane == previous.pane && source.showsHiddenFiles == previous.showsHiddenFiles
        } else { false }
        if let entry, let requested,
           (source != nil ? retainsFolder && source?.revision == requestedFolderSource?.revision : entry.isSameItem(as: requested)),
           entry.modificationDate == requested.modificationDate, entry.itemSize == requested.itemSize,
           !immediately || pending == nil { return }
        pending?.cancel()
        pending = nil
        queuedFolderRead = nil
        folderRead?.cancel()
        requested = entry
        requestedFolderSource = source
        if !retainsFolder {
            listedFolderModificationDate = nil
            folderList?.clear()
            folderList?.scroll.isHidden = true
        }
        guard let entry else {
            clearQuickLook()
            if isViewLoaded {
                metadataBottom.isActive = false
                emptyBottom.isActive = true
                metadata.isHidden = true
            }
            return
        }
        if entry.isDirectory { clearQuickLook() }
        let type = entry.contentType ?? (entry.isDirectory ? UTType.folder : .data)
        if immediately {
            display(entry, type: type, folderSource: source)
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.display(entry, type: type, folderSource: source)
        }
    }

    private func display(_ entry: FileEntry, type: UTType, folderSource: FolderSource?) {
        _ = view
        heading.stringValue = entry.name
        heading.toolTip = entry.name
        kindValue.stringValue = type.localizedDescription ?? "ファイル"
        sizeValue.stringValue = entry.itemSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—"
        grid.row(at: 1).isHidden = entry.isDirectory
        modifiedValue.stringValue = entry.modificationDate.map(FileListDate.string) ?? "—"
        // QLPreviewViewには描画失敗の通知がない。拡張機能にも描画の機会を残し、項目情報は常に読めるようにする。
        metadata.isHidden = false
        emptyBottom.isActive = false
        metadataBottom.isActive = true
        if entry.isDirectory {
            if let folderSource {
                queuedFolderRead = FolderRequest(directory: entry.url, source: folderSource)
                startFolderRead()
            }
            return
        }
        if quickLook == nil, let preview = makeQuickLook() {
            preview.autostarts = false
            preview.wantsLayer = true
            preview.layer?.cornerRadius = 6
            preview.layer?.masksToBounds = true
            preview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: media.leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: media.trailingAnchor),
                preview.topAnchor.constraint(equalTo: media.topAnchor),
                preview.bottomAnchor.constraint(equalTo: media.bottomAnchor),
            ])
            quickLook = preview
        }
        guard let quickLook else { return }
        quickLook.isHidden = false
        // 同じURLを設定し直してもQuick Lookが古い内容を保つため、実体の変更も再読み込みする。
        if let displayedFile, displayedFile.path.utf8.elementsEqual(entry.path.utf8) {
            let replaced = displayedFile.reference.matchesFileIdentity(of: entry.reference) == false
            if replaced || displayedFile.modificationDate != entry.modificationDate || displayedFile.itemSize != entry.itemSize {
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

    func refreshSavedLink(_ url: URL) {
        // リンク先を置換しても、一覧が取得するリンク自体のサイズ・日時・ID は変わらない。
        if displayedFile?.url == url { quickLook?.refreshPreviewItem() }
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
            }
            self.startFolderRead()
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

private final class PreviewBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.preview.setFill()
        dirtyRect.fill()
    }

    // プレビュー階層へキー割り当てを渡さず、一覧と入力欄の操作を優先する。
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        (window?.windowController as? BrowserWindowController)?.focusActivePaneTable()
    }
}
