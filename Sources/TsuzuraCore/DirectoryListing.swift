import Foundation
import UniformTypeIdentifiers

public struct FileReference: Codable, Sendable {
    public let url: URL
    private let volume: String?
    private let inode: UInt64?

    init(url: URL, values: URLResourceValues?) {
        self.url = url
        volume = values?.volumeUUIDString
        inode = values?.fileIdentifier
    }

    private init(url: URL, volume: String?, inode: UInt64?) {
        self.url = url
        self.volume = volume
        self.inode = inode
    }

    func relocated(to url: URL) -> Self { Self(url: url, volume: volume, inode: inode) }

    public func isSameItem(as other: Self) -> Bool {
        url.path.utf8.elementsEqual(other.url.path.utf8) && matchesFileIdentity(of: other) == true
    }

    /// ファイルIDを取得できているか。ボリュームのUUIDの有無は問わない。
    package var hasFileID: Bool { inode != nil }

    /// 入れる先のフォルダの照合に使う。ボリュームのUUIDを返さない共有フォルダも、互いに無ければ同じとみなす。
    func hasSameFileID(as other: Self) -> Bool {
        inode != nil && inode == other.inode && volume == other.volume
    }

    package func matchesFileIdentity(of other: Self) -> Bool? {
        guard let inode, let otherInode = other.inode else { return nil }
        guard inode == otherInode else { return false }
        guard let volume, let otherVolume = other.volume else { return nil }
        return volume == otherVolume
    }
}

public struct FileEntry: Sendable {
    public let reference: FileReference
    public var url: URL { reference.url }
    public let isDirectory: Bool
    package let isSymbolicLink: Bool
    public let modificationDate: Date?
    public var size: Int? { isDirectory ? nil : itemSize }
    public let itemSize: Int?
    public let contentType: UTType?

    public var path: String { url.path }
    public var name: String { url.lastPathComponent }

    package var renameSelection: NSRange {
        let fileName = name as NSString
        let selectsWholeName = isDirectory || fileName.hasPrefix(".") || fileName.pathExtension.isEmpty
        let length = selectsWholeName ? fileName.length : fileName.deletingPathExtension.utf16.count
        return NSRange(location: 0, length: length)
    }

    public init(url: URL, isDirectory: Bool, values: URLResourceValues?) {
        self.init(url: url, isDirectory: isDirectory, values: values, fallbackModificationDate: nil)
    }

    package init(url: URL, isDirectory: Bool, values: URLResourceValues?, fallbackModificationDate: Date?) {
        reference = FileReference(url: url, values: values)
        self.isDirectory = isDirectory
        isSymbolicLink = values?.isSymbolicLink == true
        modificationDate = values?.contentModificationDate ?? fallbackModificationDate
        itemSize = values?.fileSize
        contentType = values?.contentType
    }

    // カーソルはパスを追うが、選択を引き継げるのは同じ場所に同じ実体がある場合だけ。
    // IDを返さないボリュームでは、選択を別のファイルへ渡さない側に倒す。
    public func isSameItem(as other: FileEntry) -> Bool {
        reference.isSameItem(as: other.reference)
    }

    package func hasSameListEntry(as other: Self) -> Bool {
        path.utf8.elementsEqual(other.path.utf8) && reference.matchesFileIdentity(of: other.reference) != false
            && modificationDate == other.modificationDate && itemSize == other.itemSize
            && isDirectory == other.isDirectory && isSymbolicLink == other.isSymbolicLink && contentType == other.contentType
    }

    static func listedBefore(_ lhs: Self, _ rhs: Self) -> Bool {
        directoryItemListedBefore(lhs.name, lhs.isDirectory, rhs.name, rhs.isDirectory)
    }
}

private func directoryItemListedBefore(_ lhs: String, _ lhsIsDirectory: Bool, _ rhs: String, _ rhsIsDirectory: Bool) -> Bool {
    if lhsIsDirectory != rhsIsDirectory { return lhsIsDirectory }
    return lhs.localizedStandardCompare(rhs) == .orderedAscending
}

/// 生の値はタブと分割の保存にそのまま使う。
public enum PaneSortOrder: String, Codable, Sendable {
    case standard, oldestFirst, newestFirst
}

struct DirectoryListing: Sendable {
    let standard: [FileEntry]
    private let oldestFirst: [Int]
    private let newestFirst: [Int]

    init(_ entries: [FileEntry]) {
        let rows = entries.sorted(by: FileEntry.listedBefore)
        standard = rows
        // 読み込みの途中でも切り替えられるよう、バックグラウンドで両方向の行番号を作る。
        // 標準の並び順から安定ソートするので、同じ日時と日時不明の項目どうしはその順を保つ。
        oldestFirst = rows.indices.sorted { Self.modifiedBefore(rows[$0], rows[$1], ascending: true) }
        newestFirst = rows.indices.sorted { Self.modifiedBefore(rows[$0], rows[$1], ascending: false) }
    }

    private static func modifiedBefore(_ lhs: FileEntry, _ rhs: FileEntry, ascending: Bool) -> Bool {
        guard let left = lhs.modificationDate else { return false }
        guard let right = rhs.modificationDate else { return true }
        return ascending ? left < right : left > right
    }

    func rows(in order: PaneSortOrder) -> [FileEntry] {
        switch order {
        case .standard: standard
        case .oldestFirst: oldestFirst.map { standard[$0] }
        case .newestFirst: newestFirst.map { standard[$0] }
        }
    }
}

public struct FolderPreviewListing: Sendable {
    public struct Item: Sendable {
        package let name: String
        package let isDirectory: Bool
        package let isSymbolicLink: Bool

        static func listedBefore(_ lhs: Self, _ rhs: Self) -> Bool {
            directoryItemListedBefore(lhs.name, lhs.isDirectory, rhs.name, rhs.isDirectory)
        }
    }

    package static let limit = 200
    package let items: [Item]
    package let totalCount: Int
}

public protocol DirectoryReading: Sendable {
    func isMissingDirectory(_ url: URL) -> Bool
    func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry]
}

public struct DescendantKind: Sendable {
    public let isDirectory: Bool
    public let canDescend: Bool

    public init(isDirectory: Bool, canDescend: Bool) {
        self.isDirectory = isDirectory
        self.canDescend = canDescend
    }
}

public protocol FileSystem: DirectoryReading {
    func previewEntry(at url: URL) -> FileEntry?
    func previewTarget(ofSymbolicLink url: URL) -> (entry: FileEntry, isRegularFile: Bool)?
    func readImageDimensions(_ url: URL) -> (width: Int, height: Int)?
    func droppedImage(at url: URL) -> FileReference?
    /// シンボリックリンクの先が通常のファイルか。
    func isRegularFile(_ url: URL) -> Bool
    /// 通常のファイルの中身。FIFOやデバイスは、待たずに失敗する。
    func readRegularFile(_ url: URL) throws -> Data
    func readTextPreview(_ url: URL) throws -> FileTextPreview
    func readGrepPreview(_ url: URL, offset: Int) throws -> FileTextPreview
    func readEditorFile(_ url: URL) throws -> EditorFile
    func saveEditorFile(_ file: EditorFile, text: String, force: Bool) throws -> EditorFile
    func folderModificationDate(at directory: URL) -> Date?
    func previewContents(of directory: URL, showsHiddenFiles: Bool, isCancelled: @Sendable () -> Bool) throws -> FolderPreviewListing
    func destination(forPath url: URL) -> PathDestination?
    func descendantKind(at url: URL) throws -> DescendantKind
    func descendantChildren(of directory: URL, limit: Int, while shouldContinue: () -> Bool) -> [(name: String, kind: DescendantKind)]
    func reference(at url: URL) throws -> FileReference
    func copyItem(_ source: FileReference, into directory: URL) throws -> FileReference
    func relocate(_ source: FileReference, into directory: URL, named name: String) throws -> Relocation
    @discardableResult func trash(_ source: FileReference) async throws -> URL
    func restore(_ source: FileReference, to destination: URL) throws
    func rename(_ source: FileReference, to name: String) throws -> URL
    func createItem(named name: String, in directory: URL) throws -> FileReference
}

public extension FileSystem {
    func previewEntry(at url: URL) -> FileEntry? { nil }
    func previewTarget(ofSymbolicLink url: URL) -> (entry: FileEntry, isRegularFile: Bool)? { nil }
    func readImageDimensions(_ url: URL) -> (width: Int, height: Int)? { nil }
    func droppedImage(at url: URL) -> FileReference? { nil }
}

public struct LocalFileSystem: FileSystem {
    let trashDirectory: @Sendable (URL) throws -> URL
    let recycle: @Sendable (URL) async throws -> URL
    let renameForMove: @Sendable (URL, URL) throws -> Void
    let copyContents: @Sendable (URL, URL) throws -> Void

    public init(recycle: @escaping @Sendable (URL) async throws -> URL) {
        self.init(trashDirectory: Self.systemTrashDirectory, recycle: recycle)
    }

    public init(trashDirectory: @escaping @Sendable (URL) throws -> URL,
                recycle: @escaping @Sendable (URL) async throws -> URL) {
        self.init(trashDirectory: trashDirectory, recycle: recycle, renameForMove: Self.moveExclusively)
    }

    init(trashDirectory: @escaping @Sendable (URL) throws -> URL,
         recycle: @escaping @Sendable (URL) async throws -> URL,
         renameForMove: @escaping @Sendable (URL, URL) throws -> Void,
         copyContents: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }) {
        self.trashDirectory = trashDirectory
        self.recycle = recycle
        self.renameForMove = renameForMove
        self.copyContents = copyContents
    }

    public func isMissingDirectory(_ url: URL) -> Bool {
        var info = stat()
        if stat(url.path, &info) == 0 { return (info.st_mode & S_IFMT) != S_IFDIR }
        // 権限拒否やボリュームのI/Oエラーでは、保存した場所で読み込みの失敗を表示する。
        return errno == ENOENT || errno == ENOTDIR
    }

    public func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    public func readRegularFile(_ url: URL) throws -> Data {
        // 確かめてから開くまでにFIFOへ入れ替わっても待たないよう、開いたファイルで確かめる。
        let fd = open(url.path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try handle.readToEnd() ?? Data()
    }

    public func destination(forPath url: URL) -> PathDestination? {
        var info = stat()
        let path = url.path
        if stat(url.hasDirectoryPath && path != "/" ? path + "/" : path, &info) != 0 {
            switch errno {
            case EACCES, EPERM:
                return .directory(urlWithActualNames(path, hint: .isDirectory))
            case ENOENT:
                guard !url.hasDirectoryPath, lstat(path, &info) == 0 else { return nil }
            default: return nil
            }
        }
        let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        // リンク先のパッケージ判定は一覧にそろえ、移動先のパスはリンク側の名前で組み立てる。
        let isPackage = isDirectory && (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isPackageKey]).isPackage) == true
        if isDirectory && !isPackage {
            return .directory(urlWithActualNames(path, hint: .isDirectory))
        }
        return .file(urlWithActualNames(path, hint: .notDirectory))
    }

    private func urlWithActualNames(_ path: String, hint: URL.DirectoryHint) -> URL {
        let actualPath = pathUsingDirectoryNames(path, namesInDirectory: FileManager.default.contentsOfDirectory(atPath:))
        return URL(filePath: actualPath, directoryHint: hint)
    }

    private static let kindKeys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
    private static let entryKeys = kindKeys.union([
        .contentModificationDateKey, .fileSizeKey, .fileIdentifierKey, .volumeUUIDStringKey, .contentTypeKey,
    ])

    public func previewEntry(at url: URL) -> FileEntry? {
        guard let values = try? url.resourceValues(forKeys: Self.entryKeys) else { return nil }
        let isDirectory = Self.isBrowsableFolder(url, values: values)
        let path = URL(filePath: url.path, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        return FileEntry(url: path, isDirectory: isDirectory, values: values)
    }

    public func previewTarget(ofSymbolicLink url: URL) -> (entry: FileEntry, isRegularFile: Bool)? {
        let target = url.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .contentTypeKey,
            .contentModificationDateKey, .fileSizeKey, .fileIdentifierKey, .volumeUUIDStringKey,
        ]
        guard let values = try? target.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
        let entry = FileEntry(url: target, isDirectory: values.isDirectory == true, values: values)
        return (entry, values.isRegularFile == true)
    }

    public func folderModificationDate(at directory: URL) -> Date? {
        var info = stat()
        // リンク自身の属性ではなく、列挙先のフォルダの更新日時を調べる。
        guard stat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let time = info.st_mtimespec
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
    }

    public func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry] {
        let keys = Self.entryKeys
        var rows: [FileEntry] = []
        try enumerateContents(of: directory, showsHiddenFiles: showsHiddenFiles, keys: keys) { url, name in
            // 読めない項目が1つあっても、列挙できた名前は一覧に残す。
            let values = try? url.resourceValues(forKeys: keys)
            let isDirectory = Self.isBrowsableFolder(url, values: values)
            // 列挙結果は /var を /private/var に展開することがある。hで元の場所へ戻れるよう、
            // 表示と移動にはペインがたどったパス、同一性には列挙結果のIDを使う。
            let path = directory.appending(component: name, directoryHint: isDirectory ? .isDirectory : .notDirectory)
            rows.append(FileEntry(url: path, isDirectory: isDirectory, values: values))
        }
        return rows
    }

    public func descendantKind(at url: URL) throws -> DescendantKind {
        let values = try url.resourceValues(forKeys: Self.kindKeys)
        let isDirectory = Self.isBrowsableFolder(url, values: values)
        return DescendantKind(isDirectory: isDirectory, canDescend: isDirectory && values.isSymbolicLink != true)
    }

    public func descendantChildren(of directory: URL, limit: Int,
                                   while shouldContinue: () -> Bool) -> [(name: String, kind: DescendantKind)] {
        guard limit > 0 else { return [] }
        var children: [(name: String, kind: DescendantKind)] = []
        func keepFirstChildren() {
            children.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
            if children.count > limit { children.removeLast(children.count - limit) }
        }
        try? enumerateContents(of: directory, showsHiddenFiles: true, keys: Self.kindKeys,
                               isCancelled: { !shouldContinue() }) { url, name in
            let values = try? url.resourceValues(forKeys: Self.kindKeys)
            let isDirectory = Self.isBrowsableFolder(url, values: values)
            let canDescend = isDirectory && values?.isSymbolicLink == false && name.utf8.first != 0x2E
            children.append((name, DescendantKind(isDirectory: isDirectory, canDescend: canDescend)))
            // 大きなフォルダでも、残りの候補枠で使える名前だけを保持する。
            if children.count / 2 == limit { keepFirstChildren() }
        }
        guard shouldContinue() else { return [] }
        keepFirstChildren()
        return children
    }

    public func previewContents(of directory: URL, showsHiddenFiles: Bool,
                                isCancelled: @Sendable () -> Bool) throws -> FolderPreviewListing {
        let limit = FolderPreviewListing.limit
        var best: [FolderPreviewListing.Item] = []
        best.reserveCapacity(limit)
        var totalCount = 0
        try enumerateContents(of: directory, showsHiddenFiles: showsHiddenFiles, keys: Self.kindKeys,
                              isCancelled: isCancelled) { url, name in
            let values = try? url.resourceValues(forKeys: Self.kindKeys)
            let item = FolderPreviewListing.Item(name: name, isDirectory: Self.isBrowsableFolder(url, values: values),
                                                 isSymbolicLink: values?.isSymbolicLink == true)
            totalCount += 1
            if best.count == limit, let last = best.last {
                guard FolderPreviewListing.Item.listedBefore(item, last) else { return }
                best.removeLast()
            }
            // 同順の項目の後ろに挿入し、ペインの安定ソートと同じ列挙順を保つ。
            var lower = 0
            var upper = best.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if FolderPreviewListing.Item.listedBefore(item, best[middle]) { upper = middle }
                else { lower = middle + 1 }
            }
            best.insert(item, at: lower)
        }
        return FolderPreviewListing(items: best, totalCount: totalCount)
    }

    private static func isBrowsableFolder(_ url: URL, values: URLResourceValues?) -> Bool {
        var kind = values
        if values?.isSymbolicLink == true {
            kind = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        }
        // パッケージとそのリンクは、並び順も開き方もFinderのファイルにそろえる。
        return (kind?.isDirectory ?? url.hasDirectoryPath) && kind?.isPackage != true
    }

    private func enumerateContents(of directory: URL, showsHiddenFiles: Bool, keys: Set<URLResourceKey>,
                                   isCancelled: () -> Bool = { false }, visit: (URL, String) -> Void) throws {
        if isCancelled() { throw CancellationError() }
        // DirectoryEnumeratorは列挙元のリンクをたどらず、ファイルを渡すと空の結果を返すことがある。
        let root = directory.resolvingSymlinksInPath()
        guard !isMissingDirectory(root) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: directory])
        }
        var readError: (any Error)?
        guard let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsSubdirectoryDescendants],
                                                         errorHandler: { _, error in readError = error; return false }) else {
            throw readError ?? CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: directory])
        }
        while !isCancelled() {
            let hasNext = autoreleasepool {
                guard let url = urls.nextObject() as? URL else { return false }
                let name = url.lastPathComponent
                if showsHiddenFiles || !name.hasPrefix(".") { visit(url, name) }
                return true
            }
            if !hasNext { break }
        }
        if isCancelled() { throw CancellationError() }
        if let readError { throw readError }
    }
}

func pathUsingDirectoryNames(_ path: String, namesInDirectory: (String) throws -> [String]) -> String {
    var parent = "/"
    for component in pathComponents(of: path) {
        let names = (try? namesInDirectory(parent)) ?? []
        // ボリュームの表示名はマウントポイントの名前と異なることがある。
        let exact = names.first { $0.utf8.elementsEqual(component.utf8) }
        let name: String
        if let exact {
            name = exact
        } else {
            let matches = names.lazy.filter { $0.compare(component, options: .caseInsensitive) == .orderedSame }.prefix(2)
            name = matches.count == 1 ? matches.first ?? component : component
        }
        parent = (parent == "/" ? parent : parent + "/") + name
    }
    return parent
}
