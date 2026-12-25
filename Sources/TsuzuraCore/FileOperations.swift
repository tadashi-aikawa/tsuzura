import Darwin
import Foundation

enum FileOperationError: LocalizedError {
    case changed, invalidName, nameInUse, insideSource, moveInsideSource, destinationChanged, trashUnavailable

    var errorDescription: String? {
        switch self {
        case .changed: "元のファイルと同じ実体であることを確認できません。"
        case .invalidName: "この名前は使えません。"
        case .nameInUse: "同じ名前の項目があります。"
        case .insideSource: "フォルダをその中にコピーできません。"
        case .moveInsideSource: "フォルダをその中に移動できません。"
        case .destinationChanged: "移動先のフォルダが、重ねたときから変わっています。"
        case .trashUnavailable: "このボリュームのゴミ箱を利用できません。"
        }
    }
}

extension FileSystem {
    public func copy(_ source: FileReference, into directory: URL) throws -> URL {
        try copyItem(source, into: directory).url
    }

    public func create(named name: String, in directory: URL) throws -> URL {
        try createItem(named: name, in: directory).url
    }

    public func verify(_ source: FileReference) throws {
        guard source.isSameItem(as: try reference(at: source.url)) else { throw FileOperationError.changed }
    }

    public func relocate(_ source: FileReference, into directory: URL) throws -> Relocation {
        try relocate(source, into: directory, named: source.url.lastPathComponent)
    }
}

extension LocalFileSystem {
    public func reference(at url: URL) throws -> FileReference {
        // 列挙時のURLにはリソース値のキャッシュがある。操作直前はパスから取り直す。
        let fresh = URL(filePath: url.path, directoryHint: .notDirectory)
        let values = try fresh.resourceValues(forKeys: [.volumeUUIDStringKey, .fileIdentifierKey])
        return FileReference(url: url, values: values)
    }

    @discardableResult public func trash(_ source: FileReference) async throws -> URL {
        try await FileIO.run {
            Result {
                let directory = try? trashDirectory(source.url)
                let canRecycle = directory.map { Self.usableTrash($0, for: source.url) } ?? false
                try verify(source)
                guard canRecycle else { throw FileOperationError.trashUnavailable }
            }
        }.get()
        return try await recycle(source.url)
    }

    public func restore(_ source: FileReference, to destination: URL) throws {
        try verify(source)
        try Self.moveExclusively(source.url, destination)
    }

    static func systemTrashDirectory(for source: URL) throws -> URL {
        let manager = FileManager.default
        // trashDirectoryではappropriateForが無視されるため、ホームのゴミ箱を他のボリューム用に使わない。
        if let directory = try? manager.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: source, create: false),
           usableTrash(directory, for: source) { return directory }
        // リンクを捨てるときもリンク自身のボリュームにある、作成済みのゴミ箱だけを調べる。
        let parent = source.deletingLastPathComponent().resolvingSymlinksInPath()
        guard let volume = try parent.resourceValues(forKeys: [.volumeURLKey]).volume else {
            throw FileOperationError.trashUnavailable
        }
        return volumeTrashDirectory(on: volume)
    }

    static func volumeTrashDirectory(on volume: URL) -> URL {
        let shared = volume.appending(component: ".Trashes", directoryHint: .isDirectory)
        let personal = shared.appending(component: String(getuid()), directoryHint: .isDirectory)
        var info = stat()
        // 初回だけ利用者別のゴミ箱をrecycleが作る。既存だが使えない場合は親で代用しない。
        if lstat(personal.path, &info) != 0 && errno == ENOENT { return shared }
        return personal
    }

    private static func usableTrash(_ directory: URL, for source: URL) -> Bool {
        var item = stat()
        var trash = stat()
        return lstat(source.path, &item) == 0 && lstat(directory.path, &trash) == 0
            && (trash.st_mode & S_IFMT) == S_IFDIR && trash.st_dev == item.st_dev
            && access(directory.path, W_OK | X_OK) == 0
    }

    public func rename(_ source: FileReference, to name: String) throws -> URL {
        try validateName(name)
        let destination = source.url.deletingLastPathComponent().appending(component: name, directoryHint: .notDirectory)
        try verify(source)
        if name.utf8.elementsEqual(source.url.lastPathComponent.utf8) { return source.url }
        try Self.moveExclusively(source.url, destination)
        return destination
    }

    public func createItem(named input: String, in directory: URL) throws -> FileReference {
        let folder = input.hasSuffix("/")
        let name = folder ? String(input.dropLast()) : input
        try validateName(name)
        let destination = directory.appending(component: name, directoryHint: folder ? .isDirectory : .notDirectory)
        return try withStagedItem(in: directory) { temporary in
            if folder {
                guard mkdir(temporary.path, 0o777) == 0 else { throw Self.writeError(errno) }
            } else {
                try Data().write(to: temporary, options: .withoutOverwriting)
            }
            let item = try reference(at: temporary)
            try Self.moveExclusively(temporary, destination)
            return item.relocated(to: destination)
        }
    }

    public func copyItem(_ source: FileReference, into directory: URL) throws -> FileReference {
        let kind = try checkedKind(of: source, into: directory, insideError: .insideSource)
        return try stagedCopy(source, into: directory, named: source.url.lastPathComponent, kind: kind, keepName: false)
    }

    public func relocate(_ source: FileReference, into directory: URL, named name: String) throws -> Relocation {
        try validateName(name)
        let kind = try checkedKind(of: source, into: directory, insideError: .moveInsideSource)
        let parent = source.url.deletingLastPathComponent().resolvingSymlinksInPath()
        var relationship = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relationship, ofDirectoryAt: parent,
                                                toItemAt: directory.resolvingSymlinksInPath())
        try verify(source)
        if relationship == .same, name.utf8.elementsEqual(source.url.lastPathComponent.utf8) { return .sameFolder }
        let destination = directory.appending(component: name, directoryHint: .notDirectory)
        do {
            try renameForMove(source.url, destination)
            return .moved(destination)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EXDEV) {
            return .copied(try stagedCopy(source, into: directory, named: name, kind: kind, keepName: true))
        }
    }

    private func checkedKind(of source: FileReference, into directory: URL,
                             insideError: FileOperationError) throws -> URLResourceValues {
        try verify(source)
        let fresh = URL(filePath: source.url.path, directoryHint: .notDirectory)
        let kind = try fresh.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
        if kind.isDirectory == true, kind.isSymbolicLink != true {
            var relationship = FileManager.URLRelationship.other
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: fresh.resolvingSymlinksInPath(),
                                                    toItemAt: directory.resolvingSymlinksInPath())
            guard relationship == .other else { throw insideError }
        }
        return kind
    }

    private func withStagedItem(in directory: URL, _ publish: (URL) throws -> FileReference) throws -> FileReference {
        let manager = FileManager.default
        // コピー途中の項目が完成名で見えないよう、同じボリュームで作り終えてから公開する。
        // 強制終了で残った一時フォルダは、隠しファイルを既定表示する一覧で確認できる。
        // 起動ごとに利用者のフォルダで削除を走らせないため、自動では片付けない。
        let staging = directory.appending(component: ".tsuzura-" + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        return try publish(staging.appending(component: "item", directoryHint: .notDirectory))
    }

    private func stagedCopy(_ source: FileReference, into directory: URL, named name: String,
                            kind: URLResourceValues, keepName: Bool) throws -> FileReference {
        try withStagedItem(in: directory) { temporary in
            try verify(source)
            try copyContents(URL(filePath: source.url.path, directoryHint: .notDirectory), temporary)
            try verify(source)
            // 完成名を公開した後にIDを取ると、その間に置き換わった別の項目を取り消しうる。
            let item = try reference(at: temporary)
            let destination = try publishCopy(temporary, into: directory, named: name, kind: kind, keepName: keepName)
            return item.relocated(to: destination)
        }
    }

    private func publishCopy(_ temporary: URL, into directory: URL, named name: String,
                             kind: URLResourceValues, keepName: Bool) throws -> URL {
        if keepName {
            let destination = directory.appending(component: name, directoryHint: .notDirectory)
            try Self.moveExclusively(temporary, destination)
            return destination
        }
        let ext = kind.isDirectory == true && kind.isPackage != true ? "" : (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var candidate = name
        var number = 2
        var base = stem
        // 写真の番号や年・日付、ゼロ埋めの番号は元の名前に残す。
        if let separator = stem.lastIndex(of: "_"), separator != stem.startIndex,
           let existing = Int(stem[stem.index(after: separator)...]), (2...999).contains(existing),
           stem[stem.index(after: separator)...] == String(existing) {
            base = String(stem[..<separator])
            number = existing + 1
        }
        while true {
            let destination = directory.appending(component: candidate, directoryHint: .notDirectory)
            do {
                try Self.moveExclusively(temporary, destination)
                return destination
            } catch FileOperationError.nameInUse {
                candidate = "\(base)_\(number)" + (ext.isEmpty ? "" : "." + ext)
                if number == Int.max { throw FileOperationError.nameInUse }
                number += 1
            }
        }
    }

    private func validateName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0x2F), !name.utf8.contains(0) else {
            throw FileOperationError.invalidName
        }
    }

    static func moveExclusively(_ source: URL, _ destination: URL) throws {
        // 存在確認の直後に別アプリが同名で作っても上書きしないよう、OSに排他条件を渡す。
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw writeError(errno) }
    }

    private static func writeError(_ code: Int32) -> any Error {
        if code == EEXIST || code == ENOTEMPTY { return FileOperationError.nameInUse }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
