import AppKit
import TsuzuraCore
import UniformTypeIdentifiers

@MainActor
enum FileDrop {
    case files([PasteSource])
    case images([URL])
    case promised(PromisedImages)

    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map {
        NSPasteboard.PasteboardType($0)
    }

    private static func imagePromises(_ board: NSPasteboard) -> [NSFilePromiseReceiver]? {
        guard let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
              !promises.isEmpty, promises.count == board.pasteboardItems?.count,
              promises.allSatisfy({ !$0.fileTypes.isEmpty && $0.fileTypes.allSatisfy {
                  UTType($0)?.supportsImageDimensions == true || UTType(filenameExtension: $0)?.supportsImageDimensions == true
              } }) else { return nil }
        return promises
    }

    static func accepts(_ board: NSPasteboard) -> Bool {
        guard let items = board.pasteboardItems, !items.isEmpty else { return false }
        if items.allSatisfy({ $0.types.contains(.fileURL) }) { return fileURLs(items) != nil }
        return imagePromises(board) != nil
    }

    /// 移動できる項目。ブラウザの画像と約束は、移す元の項目がないのでnilを返し、コピーだけを受ける。
    /// 外部のファイル参照URLはパスへ変換せずに返す。
    static func movableFiles(_ board: NSPasteboard) -> [DraggedFile]? {
        guard let items = board.pasteboardItems, !items.isEmpty, let input = fileURLs(items), !input.web else { return nil }
        let pasteboard = FilePasteboard(board: board)
        return zip(items, input.urls).map { item, url in
            pasteboard.reference(in: item).map(DraggedFile.listed) ?? .url(item.string(forType: .fileURL) ?? url.absoluteString)
        }
    }

    private static func fileURLs(_ items: [NSPasteboardItem]) -> (urls: [URL], web: Bool)? {
        var urls: [URL] = []
        var web = false
        for item in items {
            guard let value = item.string(forType: .fileURL), let url = URL(string: value),
                  url.isFileURL, url.path.hasPrefix("/"), url.host == nil || url.host == "" || url.host == "localhost",
                  !url.path.utf8.contains(0) else { return nil }
            urls.append(url)
            if let link = item.string(forType: .URL), URL(string: link)?.isFileURL != true { web = true }
        }
        guard !web || urls.allSatisfy({ UTType(filenameExtension: $0.pathExtension)?.supportsImageDimensions == true })
            else { return nil }
        return (urls, web)
    }

    init?(_ board: NSPasteboard) {
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        // 実ファイルと約束が重なる場合は実ファイルだけを使う。URLだけの項目は補完しない。
        guard items.allSatisfy({ $0.types.contains(.fileURL) }) else {
            guard let promises = Self.imagePromises(board), let receipt = try? PromisedImages(promises) else { return nil }
            self = .promised(receipt)
            return
        }

        guard let input = Self.fileURLs(items) else { return nil }
        let paths = input.urls.compactMap { ($0 as NSURL).filePathURL }
        guard paths.count == items.count else { return nil }
        if input.web {
            self = .images(paths)
        } else {
            let pasteboard = FilePasteboard(board: board)
            self = .files(zip(items, paths).map { item, path in
                pasteboard.reference(in: item).map(PasteSource.copied) ?? .external(path)
            })
        }
    }

    func copy(using actions: FileActions, into directory: URL) async throws -> FileReport {
        switch self {
        case .files(let sources): return await actions.paste(sources, into: directory)
        case .images(let urls): return try await Self.copyImages(urls, using: actions, into: directory)
        case .promised(let receipt):
            defer { receipt.finish() }
            let urls = try await receipt.receive()
            return try await Self.copyImages(urls, using: actions, into: directory)
        }
    }

    private static func copyImages(_ urls: [URL], using actions: FileActions, into directory: URL) async throws -> FileReport {
        let sources = await actions.droppedImages(at: urls)
        guard sources.count == urls.count else { throw DropError.invalidImage }
        return await actions.paste(sources, into: directory)
    }
}

private enum DropError: LocalizedError {
    case invalidImage, timeout
    var errorDescription: String? {
        switch self {
        case .invalidImage: "画像ファイルを確認できませんでした"
        case .timeout: "画像ファイルの受け取りがタイムアウトしました"
        }
    }
}

@MainActor
final class PromisedImages {
    private let directory: URL
    private let receivers: [NSFilePromiseReceiver]
    private let queue = OperationQueue()
    private let stream = AsyncThrowingStream<URL, Error>.makeStream()

    init(_ receivers: [NSFilePromiseReceiver]) throws {
        self.receivers = receivers
        directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        // ドラッグのペーストボードが有効な間に全件を同じ一時フォルダへ要求する。
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: queue) {
                @Sendable [continuation = stream.continuation] url, error in
                if let error { continuation.finish(throwing: error) }
                else { continuation.yield(url) }
            }
        }
    }

    func receive(timeout: Duration = .seconds(30)) async throws -> [URL] {
        let timer = Task { [continuation = stream.continuation] in
            try await Task.sleep(for: timeout)
            continuation.finish(throwing: DropError.timeout)
        }
        defer { timer.cancel() }
        // 古い形式では同じ種類のファイルが1件にまとめられる。要求後の名前の数を優先する。
        let count = receivers.reduce(0) { $0 + ($1.fileNames.isEmpty ? $1.fileTypes.count : $1.fileNames.count) }
        var urls: [URL] = []
        for try await url in stream.stream {
            // 受け取り元が返したパスをそのまま開かず、一時フォルダ直下の名前だけを使う。
            let file = directory.appending(component: url.lastPathComponent, directoryHint: .notDirectory)
            guard url.isFileURL, !url.path.utf8.contains(0),
                  url.standardizedFileURL.path.utf8.elementsEqual(file.standardizedFileURL.path.utf8)
                else { throw DropError.invalidImage }
            if urls.contains(file) { continue }
            urls.append(file)
            if urls.count == count { return urls }
        }
        throw DropError.invalidImage
    }

    func finish() {
        stream.continuation.finish()
        queue.cancelAllOperations()
        try? FileManager.default.removeItem(at: directory)
    }
}
