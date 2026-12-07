import AppKit
import UniformTypeIdentifiers

final class FileListScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let table = documentView as? NSTableView, table.numberOfColumns == 4 else { return }
        // 縦スクローラーの有無も反映した表示幅から、列間の余白を先に除く。
        let available = floor(max(0, contentView.bounds.width - table.intercellSpacing.width * 4))
        let date = min(146, floor(available * 0.44))
        let size = min(76, floor(available * 0.21))
        let icon = FileIconView.columnWidth(for: available)
        let widths = [icon, available - icon - date - size, date, size]
        for (column, width) in zip(table.tableColumns, widths) where column.width != width {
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
    private(set) var generation: UInt64 = 0

    init(loader: FileIconLoader = .shared) { self.loader = loader }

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
        let receive: (NSImage?) -> Void

        init(generation: UInt64, receive: @escaping (NSImage?) -> Void) {
            self.generation = generation
            self.receive = receive
        }
    }

    private let sleep: @Sendable (Duration) async throws -> Void
    private let read: @Sendable (String) async -> NSImage?
    private var requests: [FileIconCache.Key: Request] = [:]
    private var queued: [FileIconCache.Key] = []
    private(set) var occupiedSlots = 0
    private var unfinishedReads = 0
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

    func load(path: String, key: FileIconCache.Key, generation: UInt64,
              receive: @escaping (NSImage?) -> Void) -> Subscription {
        let subscription = Subscription(generation: generation, receive: receive)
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
            let key = queued.removeFirst()
            guard let request = requests[key] else { continue }
            let (id, path) = (request.id, request.path)
            let startedIn = generation
            occupiedSlots += 1
            unfinishedReads += 1
            requests[key]?.timeoutTask = Task { [weak self, sleep] in
                do { try await sleep(.seconds(2)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                releaseSlot(for: key, id: id)
                startQueuedReads()
            }
            Task { [weak self, read] in
                let icon = await read(path)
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

final class FileIconView: NSImageView {
    private let icons: FileIconCache
    private var key: FileIconCache.Key?
    private var fallbackType: UTType = .item
    private var showsFallback = false
    private var generation: UInt64?
    private var subscription: FileIconLoader.Subscription?

    static func columnWidth(for available: CGFloat) -> CGFloat { min(28, floor(available * 0.10)) }

    init(icons: FileIconCache) {
        self.icons = icons
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyDown
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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

        subscription = icons.loader.load(path: path, key: key, generation: generation) { [weak self] resolved in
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

final class FileRowView: NSTableRowView {
    private var tableEmphasis = false
    var paneActive = true {
        didSet { if oldValue != paneActive { updateEmphasis() } }
    }
    var searching = false {
        didSet {
            if searching != oldValue { updateEmphasis() }
        }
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
