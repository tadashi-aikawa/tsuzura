import Foundation

public enum PaneEffect {
    case none
    case open(URL)
    case read(DirectoryRead)
}

public struct PaneState {
    public private(set) var directory: URL
    public private(set) var entries: [FileEntry] = []
    public private(set) var cursorPath: String?
    public private(set) var selectedPaths: Set<String> = []
    public private(set) var readError: DirectoryReadError?
    public private(set) var pendingKeys: [KeyStroke] = []
    public var showsHiddenFiles = true
    public var inputMode: InputMode = .navigation {
        didSet { pendingKeys = [] }
    }
    private let fileSystem: any FileSystem
    private var pendingRead: DirectoryRead?
    private var startupFallback: URL?
    public var isLoading: Bool { pendingRead != nil }

    public init(directory: URL, fileSystem: any FileSystem) {
        self.directory = directory
        self.fileSystem = fileSystem
    }

    public init(lastDirectoryPath: String?, home: URL, fileSystem: any FileSystem) {
        if let path = lastDirectoryPath, path.hasPrefix("/") {
            self.init(directory: URL(filePath: path, directoryHint: .isDirectory), fileSystem: fileSystem)
            startupFallback = home
        } else {
            self.init(directory: home, fileSystem: fileSystem)
        }
    }

    public var cursorIndex: Int? {
        guard let cursorPath else { return nil }
        return entries.firstIndex { $0.path.utf8.elementsEqual(cursorPath.utf8) }
    }

    public mutating func placeCursor(at index: Int) {
        guard !isLoading, entries.indices.contains(index) else { return }
        cursorPath = entries[index].path
    }

    public mutating func setSelected(_ selected: Bool, path: String) {
        guard !isLoading else { return }
        if selected {
            // Set<String>で区別できない正規化違いの名前は、別の行まで選択しないよう除く。
            guard entries.filter({ $0.path == path }).count == 1 else { return }
            selectedPaths.insert(path)
        } else {
            selectedPaths.remove(path)
        }
    }

    public mutating func interpret(_ key: KeyStroke?) -> KeyResult {
        let result = PaneKeys.interpret(key, after: pendingKeys, mode: inputMode)
        if case .pending(let prefix) = result, !isLoading {
            pendingKeys = prefix
        } else {
            pendingKeys = []
        }
        return result
    }

    public mutating func beginReload() -> DirectoryRead? {
        // 再アクティブ化が続いても、応答待ちの同じフォルダに同期I/Oを重ねない。
        guard pendingRead == nil else { return nil }
        return startRead(preferredPath: cursorPath, fallbackIndex: cursorIndex ?? 0)
    }

    public mutating func handle(_ command: PaneCommand) -> PaneEffect {
        // 行に依存するキーは読み込み中に捨てる。再生すると、次の一覧で別のファイルを開きうる。
        // hは現在のパスだけで決まるため、応答しないボリュームからも親へ戻れる。
        guard !isLoading || command == .parent else { return .none }
        switch command {
        case .parent:
            guard directory.path != "/" else { break }
            let child = directory.path
            return .read(navigate(to: directory.deletingLastPathComponent(), preferredPath: child))
        case .open:
            guard let index = cursorIndex else { break }
            let entry = entries[index]
            guard entry.isDirectory else { return .open(entry.url) }
            return .read(navigate(to: entry.url, preferredPath: nil))
        case .down: placeCursor(at: (cursorIndex ?? -1) + 1)
        case .up: placeCursor(at: (cursorIndex ?? 1) - 1)
        case .first: placeCursor(at: 0)
        case .last: placeCursor(at: entries.count - 1)
        }
        return .none
    }

    private mutating func navigate(to destination: URL, preferredPath: String?) -> DirectoryRead {
        directory = destination
        entries = []
        cursorPath = nil
        selectedPaths = []
        readError = nil
        startupFallback = nil
        return startRead(preferredPath: preferredPath, fallbackIndex: 0)
    }

    private mutating func startRead(preferredPath: String?, fallbackIndex: Int) -> DirectoryRead {
        pendingKeys = []
        let request = DirectoryRead(directory: directory, startupFallback: startupFallback,
                                    showsHiddenFiles: showsHiddenFiles, preferredPath: preferredPath,
                                    fallbackIndex: fallbackIndex, fileSystem: fileSystem)
        pendingRead = request
        return request
    }

    @discardableResult
    public mutating func apply(_ snapshot: DirectoryRead.Snapshot) -> Bool {
        // 同じ場所へ戻った場合もあるので、パスだけで古い読み込みを採用しない。
        guard let request = pendingRead, request.id == snapshot.requestID else { return false }
        pendingRead = nil
        startupFallback = nil
        if !selectedPaths.isEmpty {
            let oldRows = selectedEntries(in: entries)
            let newRows = selectedEntries(in: snapshot.rows)
            selectedPaths = selectedPaths.filter { path in
                guard let old = oldRows[path] ?? nil, let new = newRows[path] ?? nil else { return false }
                return old.isSameItem(as: new)
            }
        }
        directory = snapshot.directory
        entries = snapshot.rows
        readError = snapshot.error
        cursorPath = request.preferredPath
        if cursorIndex == nil {
            cursorPath = nil
            placeCursor(at: min(request.fallbackIndex, entries.count - 1))
        }
        return true
    }

    private func selectedEntries(in rows: [FileEntry]) -> [String: FileEntry?] {
        // 同じStringになる名前が複数届いたら、選択をどちらにも引き継がない。
        Dictionary(rows.compactMap { selectedPaths.contains($0.path) ? ($0.path, $0) : nil },
                   uniquingKeysWith: { _, _ in nil })
    }
}
