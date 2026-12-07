import AppKit
import Quartz
import TsuzuraCore
import UniformTypeIdentifiers

@MainActor
final class PreviewController: NSViewController {
    private var pending: Task<Void, Never>?
    private var requested: FileEntry?
    private var quickLook: QLPreviewView?
    private var displayedFile: FileEntry?
    private let makeQuickLook: () -> QLPreviewView?
    private let icon = NSImageView()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let metadata = NSStackView()

    init(makeQuickLook: @escaping () -> QLPreviewView? = { QLPreviewView(frame: .zero, style: .compact) }) {
        self.makeQuickLook = makeQuickLook
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        view = PreviewBackground()
        metadata.alignment = .centerY
        metadata.spacing = 8
        metadata.addArrangedSubview(icon)
        metadata.addArrangedSubview(details)
        metadata.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metadata)
        NSLayoutConstraint.activate([
            metadata.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            metadata.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            metadata.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
        ])
        details.lineBreakMode = .byTruncatingMiddle
        details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metadata.isHidden = true
    }

    func update(_ entry: FileEntry?, immediately: Bool = false) {
        if let entry, let requested, entry.isSameItem(as: requested),
           entry.modificationDate == requested.modificationDate, entry.itemSize == requested.itemSize,
           !immediately || pending == nil { return }
        pending?.cancel()
        pending = nil
        requested = entry
        guard let entry else {
            quickLook?.previewItem = nil
            displayedFile = nil
            quickLook?.isHidden = true
            metadata.isHidden = true
            return
        }
        let type = entry.contentType ?? (entry.isDirectory ? UTType.folder : .data)
        if immediately {
            display(entry, type: type)
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.display(entry, type: type)
        }
    }

    private func display(_ entry: FileEntry, type: UTType) {
        icon.image = NSWorkspace.shared.icon(for: type)
        let size = entry.itemSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—"
        let modified = entry.modificationDate?.formatted(date: .numeric, time: .shortened) ?? "—"
        let kind = type.localizedDescription ?? "ファイル"
        details.stringValue = "\(entry.name)\n\(kind)　\(size)\n更新日時　\(modified)"
        details.toolTip = details.stringValue
        // QLPreviewViewには描画失敗の通知がない。拡張機能にも描画の機会を残し、項目情報は常に読めるようにする。
        metadata.isHidden = false
        if entry.isDirectory {
            quickLook?.previewItem = nil
            displayedFile = nil
            quickLook?.isHidden = true
            return
        }
        if quickLook == nil, let preview = makeQuickLook() {
            preview.autostarts = false
            preview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                preview.topAnchor.constraint(equalTo: view.topAnchor),
                preview.bottomAnchor.constraint(equalTo: metadata.topAnchor, constant: -4),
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
}

private final class PreviewBackground: NSView {
    // プレビュー階層へキー割り当てを渡さず、一覧と入力欄の操作を優先する。
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        if let browser = window?.windowController as? BrowserWindowController {
            window?.makeFirstResponder(browser.activePane.table)
        }
    }
}
