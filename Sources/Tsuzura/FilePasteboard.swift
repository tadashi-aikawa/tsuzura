import AppKit
import TsuzuraCore

@MainActor
struct FilePasteboard {
    let board: NSPasteboard
    private static let referenceType = NSPasteboard.PasteboardType("com.tadashi-aikawa.tsuzura.file-reference")
    private static let cutType = NSPasteboard.PasteboardType("com.tadashi-aikawa.tsuzura.cut")
    // 履歴アプリが独自の型ごと復元しても、過去の切り取りを再実行しない。
    private static var cutChangeCounts: [NSPasteboard.Name: Int] = [:]

    func write(_ transfer: (files: [FileReference], report: FileReport), cut: Bool = false) -> FileReport {
        guard !transfer.files.isEmpty else { return transfer.report }
        guard let items = items(for: transfer.files, cut: cut) else {
            return transfer.report.deliveryFailed("ファイルURLを準備できませんでした")
        }
        let count = board.clearContents()
        Self.cutChangeCounts[board.name] = nil
        guard board.writeObjects(items) else {
            return transfer.report.deliveryFailed("ペーストボードに書き込めませんでした")
        }
        if cut { Self.cutChangeCounts[board.name] = count }
        return transfer.report
    }

    private func items(for files: [FileReference], cut: Bool) -> [NSPasteboardItem]? {
        var items: [NSPasteboardItem] = []
        for file in files {
            let item = NSPasteboardItem()
            // FinderやSlackはfileURLを読む。TSUZURA同士ではコピー後の入れ替わりも検出する。
            guard let data = try? JSONEncoder().encode(file),
                  item.setString(file.url.absoluteString, forType: .fileURL),
                  item.setData(data, forType: Self.referenceType),
                  !cut || item.setString("1", forType: Self.cutType) else { return nil }
            items.append(item)
        }
        return items
    }

    private func reference(in item: NSPasteboardItem) -> FileReference? {
        guard let data = item.data(forType: Self.referenceType),
              let file = try? JSONDecoder().decode(FileReference.self, from: data),
              file.url.isFileURL, file.url.absoluteString == item.string(forType: .fileURL) else { return nil }
        return file
    }

    func cutFiles() -> [FileReference]? {
        guard Self.cutChangeCounts[board.name] == board.changeCount,
              board.types?.contains(Self.cutType) == true else { return nil }
        let items = board.pasteboardItems ?? []
        let files = items.compactMap { item in
            item.string(forType: Self.cutType) == "1" ? reference(in: item) : nil
        }
        return files.count == items.count ? files : []
    }

    @discardableResult
    func clearOwnedCut() -> Bool {
        guard let count = Self.cutChangeCounts.removeValue(forKey: board.name),
              count == board.changeCount else { return false }
        board.clearContents()
        return true
    }

    enum Paste {
        case copy([PasteSource]), move([FileReference]), unavailable(String)
    }

    func takeForPaste() -> Paste {
        if let files = cutFiles() {
            guard !files.isEmpty else { return .unavailable("切り取り元を確認できませんでした") }
            guard clearOwnedCut() else { return .unavailable("クリップボードが変更されました") }
            return .move(files)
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
