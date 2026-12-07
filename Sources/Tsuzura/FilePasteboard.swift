import AppKit
import TsuzuraCore

@MainActor
struct FilePasteboard {
    let board: NSPasteboard
    private static let referenceType = NSPasteboard.PasteboardType("com.tadashi-aikawa.tsuzura.file-reference")

    func write(_ transfer: (files: [FileReference], report: FileReport)) -> FileReport {
        guard !transfer.files.isEmpty else { return transfer.report }
        var items: [NSPasteboardItem] = []
        for file in transfer.files {
            let item = NSPasteboardItem()
            // FinderやSlackはfileURLを読む。TSUZURA同士ではコピー後の入れ替わりも検出する。
            guard let data = try? JSONEncoder().encode(file),
                  item.setString(file.url.absoluteString, forType: .fileURL),
                  item.setData(data, forType: Self.referenceType) else {
                return transfer.report.deliveryFailed("ファイルURLを準備できませんでした")
            }
            items.append(item)
        }
        board.clearContents()
        return board.writeObjects(items) ? transfer.report : transfer.report.deliveryFailed("ペーストボードに書き込めませんでした")
    }

    func read() -> [PasteSource] {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
        var references: [String: FileReference] = [:]
        for item in board.pasteboardItems ?? [] {
            if let data = item.data(forType: Self.referenceType),
               let file = try? JSONDecoder().decode(FileReference.self, from: data),
               file.url.absoluteString == item.string(forType: .fileURL) {
                references[file.url.absoluteString] = file
            }
        }
        return urls.compactMap { url in
            if let string = url.absoluteString, let file = references[string] { return .copied(file) }
            // 外部アプリはパスの代わりにファイル参照URLを渡すことがある。
            guard let path = url.filePathURL else { return nil }
            return .external(path)
        }
    }
}
