import AppKit
import TsuzuraCore

@MainActor
struct FilePasteboard {
    let board: NSPasteboard
    private static let referenceType = NSPasteboard.PasteboardType("com.tadashi-aikawa.tsuzura.file-reference")
    private static let cutType = NSPasteboard.PasteboardType("com.tadashi-aikawa.tsuzura.cut")
    private static let originalNameType = NSPasteboard.PasteboardType("com.tadashi-aikawa.tsuzura.original-name")
    // 履歴アプリが独自の型ごと復元しても、過去の切り取りを再実行しない。
    private static var cutChangeCounts: [NSPasteboard.Name: Int] = [:]

    func writeText(_ text: String) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        board.clearContents()
        Self.cutChangeCounts[board.name] = nil
        return board.writeObjects([item])
    }

    func write(_ transfer: (files: [FileReference], report: FileReport), cut: Bool = false) -> FileReport {
        if let failure = writeItems(for: transfer.files.map { MoveSource($0) }, cut: cut) {
            return transfer.report.deliveryFailed(failure)
        }
        return transfer.report
    }

    func writeTrashed(_ report: FileReport) -> String? {
        let sources = report.undoItems.compactMap { item -> MoveSource? in
            guard case .restoreFromTrash(let file, let original) = item else { return nil }
            return MoveSource(file, originalName: original.lastPathComponent)
        }
        return writeItems(for: sources, cut: true)
    }

    private func writeItems(for sources: [MoveSource], cut: Bool) -> String? {
        guard !sources.isEmpty else { return nil }
        guard let items = items(for: sources, cut: cut) else { return "ファイルURLを準備できませんでした" }
        let count = board.clearContents()
        Self.cutChangeCounts[board.name] = nil
        guard board.writeObjects(items) else { return "ペーストボードに書き込めませんでした" }
        if cut { Self.cutChangeCounts[board.name] = count }
        return nil
    }

    private func items(for sources: [MoveSource], cut: Bool) -> [NSPasteboardItem]? {
        var items: [NSPasteboardItem] = []
        for source in sources {
            let item = NSPasteboardItem()
            let file = source.file
            // FinderやSlackはfileURLを読む。TSUZURA同士ではコピー後の入れ替わりも検出する。
            guard let data = try? JSONEncoder().encode(file),
                  item.setString(file.url.absoluteString, forType: .fileURL),
                  item.setData(data, forType: Self.referenceType),
                  !cut || item.setString("1", forType: Self.cutType) else { return nil }
            if let originalName = source.originalName,
               !item.setString(originalName, forType: Self.originalNameType) { return nil }
            items.append(item)
        }
        return items
    }

    func dragWriters(for original: [NSPasteboardItem]) -> [NSPasteboardItem]? {
        // 元のボードに属する項目は新しいセッションに再登録できない。検証済みの参照から作り直す。
        let files = original.compactMap { reference(in: $0) }
        guard files.count == original.count else { return nil }
        return items(for: files.map { MoveSource($0) }, cut: false)
    }

    func reference(in item: NSPasteboardItem) -> FileReference? {
        guard let data = item.data(forType: Self.referenceType),
              let file = try? JSONDecoder().decode(FileReference.self, from: data),
              file.url.isFileURL, file.url.absoluteString == item.string(forType: .fileURL) else { return nil }
        return file
    }

    private func cutSources() -> [MoveSource]? {
        guard Self.cutChangeCounts[board.name] == board.changeCount,
              board.types?.contains(Self.cutType) == true else { return nil }
        let items = board.pasteboardItems ?? []
        let sources = items.compactMap { item -> MoveSource? in
            guard item.string(forType: Self.cutType) == "1", let file = reference(in: item) else { return nil }
            return MoveSource(file, originalName: item.string(forType: Self.originalNameType))
        }
        return sources.count == items.count ? sources : []
    }

    func cutFiles() -> [FileReference]? {
        cutSources()?.filter { $0.originalName == nil }.map(\.file)
    }

    @discardableResult
    func clearOwnedCut() -> Bool {
        guard let count = Self.cutChangeCounts.removeValue(forKey: board.name),
              count == board.changeCount else { return false }
        board.clearContents()
        return true
    }

    enum Paste {
        case copy([PasteSource]), move([MoveSource]), unavailable(String)
    }

    func takeForPaste() -> Paste {
        if let sources = cutSources() {
            guard !sources.isEmpty else { return .unavailable("切り取り元を確認できませんでした") }
            guard clearOwnedCut() else { return .unavailable("クリップボードが変更されました") }
            return .move(sources)
        }
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
        var references: [String: FileReference] = [:]
        for item in board.pasteboardItems ?? [] {
            if let file = reference(in: item) {
                references[file.url.absoluteString] = file
            }
        }
        return .copy(urls.compactMap { url in
            if let string = url.absoluteString, let file = references[string] { return .copied(file) }
            // 外部アプリはパスの代わりにファイル参照URLを渡すことがある。
            guard let path = url.filePathURL else { return nil }
            return .external(path)
        })
    }
}
