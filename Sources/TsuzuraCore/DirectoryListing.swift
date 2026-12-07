import Foundation

public struct FileEntry: Sendable {
    public let url: URL
    public let isDirectory: Bool
    public let modificationDate: Date?
    public let size: Int?
    private struct Identity: Equatable, Sendable {
        let volume: String
        let inode: UInt64
    }
    private let identity: Identity?

    public var path: String { url.path }
    public var name: String { url.lastPathComponent }

    public init(url: URL, isDirectory: Bool, values: URLResourceValues?) {
        self.url = url
        self.isDirectory = isDirectory
        modificationDate = values?.contentModificationDate
        size = isDirectory ? nil : values?.fileSize
        if let volume = values?.volumeUUIDString, let inode = values?.fileIdentifier {
            identity = Identity(volume: volume, inode: inode)
        } else {
            identity = nil
        }
    }

    // カーソルはパスを追うが、選択を引き継げるのは同じ場所に同じ実体がある場合だけ。
    // IDを返さないボリュームでは、選択を別のファイルへ渡さない側に倒す。
    public func isSameItem(as other: FileEntry) -> Bool {
        path.utf8.elementsEqual(other.path.utf8) && identity != nil && identity == other.identity
    }
}

public protocol FileSystem: Sendable {
    func isMissingDirectory(_ url: URL) -> Bool
    func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry]
}

public struct LocalFileSystem: FileSystem {
    public init() {}

    public func isMissingDirectory(_ url: URL) -> Bool {
        var info = stat()
        if stat(url.path, &info) == 0 { return (info.st_mode & S_IFMT) != S_IFDIR }
        // 権限拒否やボリュームのI/Oエラーでは、保存した場所で読み込みの失敗を表示する。
        return errno == ENOENT || errno == ENOTDIR
    }

    public func contents(of directory: URL, showsHiddenFiles: Bool) throws -> [FileEntry] {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentModificationDateKey,
            .fileSizeKey, .fileIdentifierKey, .volumeUUIDStringKey,
        ]
        // contentsOfDirectoryはフォルダへのシンボリックリンク自体を列挙できない。
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys),
            options: showsHiddenFiles ? [] : [.skipsHiddenFiles]
        )
        return urls.map { url in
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
