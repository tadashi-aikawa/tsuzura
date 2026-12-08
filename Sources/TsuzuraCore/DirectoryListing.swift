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
        reference = FileReference(url: url, values: values)
        self.isDirectory = isDirectory
        modificationDate = values?.contentModificationDate
        itemSize = values?.fileSize
        contentType = values?.contentType
    }

    // カーソルはパスを追うが、選択を引き継げるのは同じ場所に同じ実体がある場合だけ。
    // IDを返さないボリュームでは、選択を別のファイルへ渡さない側に倒す。
    public func isSameItem(as other: FileEntry) -> Bool {
        reference.isSameItem(as: other.reference)
    }

    static func listedBefore(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}

public protocol DirectoryReading: Sendable {
    func isMissingDirectory(_ url: URL) -> Bool
    func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry]
}

public protocol FileSystem: DirectoryReading {
    func destination(forPath url: URL) -> PathDestination?
    func reference(at url: URL) throws -> FileReference
    func copyItem(_ source: FileReference, into directory: URL) throws -> FileReference
    func relocate(_ source: FileReference, into directory: URL, named name: String) throws -> Relocation
    @discardableResult func trash(_ source: FileReference) async throws -> URL
    func restore(_ source: FileReference, to destination: URL) throws
    func rename(_ source: FileReference, to name: String) throws -> URL
    func createItem(named name: String, in directory: URL) throws -> FileReference
}

public struct LocalFileSystem: FileSystem {
    let trashDirectory: @Sendable (URL) throws -> URL
    let recycle: @Sendable (URL) async throws -> URL
    let renameForMove: @Sendable (URL, URL) throws -> Void

    public init(recycle: @escaping @Sendable (URL) async throws -> URL) {
        self.init(trashDirectory: Self.systemTrashDirectory, recycle: recycle)
    }

    public init(trashDirectory: @escaping @Sendable (URL) throws -> URL,
                recycle: @escaping @Sendable (URL) async throws -> URL) {
        self.init(trashDirectory: trashDirectory, recycle: recycle, renameForMove: Self.moveExclusively)
    }

    init(trashDirectory: @escaping @Sendable (URL) throws -> URL,
         recycle: @escaping @Sendable (URL) async throws -> URL,
         renameForMove: @escaping @Sendable (URL, URL) throws -> Void) {
        self.trashDirectory = trashDirectory
        self.recycle = recycle
        self.renameForMove = renameForMove
    }

    public func isMissingDirectory(_ url: URL) -> Bool {
        var info = stat()
        if stat(url.path, &info) == 0 { return (info.st_mode & S_IFMT) != S_IFDIR }
        // 権限拒否やボリュームのI/Oエラーでは、保存した場所で読み込みの失敗を表示する。
        return errno == ENOENT || errno == ENOTDIR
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

    public func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry] {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentModificationDateKey,
            .fileSizeKey, .fileIdentifierKey, .volumeUUIDStringKey, .contentTypeKey,
        ]
        // contentsOfDirectoryはフォルダへのシンボリックリンク自体を列挙できない。
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys),
            options: []
        )
        return urls.compactMap { url in
            guard showsHiddenFiles || !url.lastPathComponent.hasPrefix(".") else { return nil }
            // 読めない項目が1つあっても、列挙できた名前は一覧に残す。
            let values = try? url.resourceValues(forKeys: keys)
            var kind = values
            if values?.isSymbolicLink == true {
                kind = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            }
            // パッケージとそのリンクは、並び順も開き方もFinderのファイルにそろえる。
            let isDirectory = (kind?.isDirectory ?? url.hasDirectoryPath) && kind?.isPackage != true
            // 列挙結果は /var を /private/var に展開することがある。hで元の場所へ戻れるよう、
            // 表示と移動にはペインがたどったパス、同一性には列挙結果のIDを使う。
            let path = directory.appending(component: url.lastPathComponent, directoryHint: isDirectory ? .isDirectory : .notDirectory)
            return FileEntry(url: path, isDirectory: isDirectory, values: values)
        }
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
