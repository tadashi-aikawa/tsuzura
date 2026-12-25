import Foundation
import os

public enum DirectoryReadError: Error, Equatable, Sendable {
    case permissionDenied
    case other(String)

    init(_ error: any Error) {
        let causes = sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
        var deepestPOSIXCode: Int?
        for cause in causes where cause.domain == NSPOSIXErrorDomain {
            deepestPOSIXCode = cause.code
        }
        // FileManagerはプライバシー保護による拒否（EPERM）も、ファイルの権限による拒否（EACCES）も
        // Cocoaの同じエラーで包む。設定で許可できる可能性があるEPERMだけを案内の対象にする。
        self = deepestPOSIXCode == Int(EPERM) ? .permissionDenied : .other(error.localizedDescription)
    }

    public var message: String {
        "このフォルダは読めません。\n" + detail
    }

    package var detail: String {
        switch self {
        case .permissionDenied: "システム設定の「プライバシーとセキュリティ」で許可できます。"
        case .other(let description): description
        }
    }
}

package enum FolderPreviewRead: Sendable {
    case unchanged
    case loaded(FolderPreviewListing, modificationDate: Date?)
    case failed(DirectoryReadError)

    package static func load(_ fileSystem: any FileSystem, directory: URL, showsHiddenFiles: Bool,
                             previousModificationDate: Date?) async -> Self? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await FileIO.run {
                guard !cancelled.withLock({ $0 }) else { return nil }
                // 列挙中の変更を次の更新で拾うため、開始時点の更新日時を返す。
                let modificationDate = fileSystem.folderModificationDate(at: directory)
                if let modificationDate, modificationDate == previousModificationDate { return .unchanged }
                do {
                    let listing = try fileSystem.previewContents(of: directory, showsHiddenFiles: showsHiddenFiles,
                                                                 isCancelled: { cancelled.withLock { $0 } })
                    return .loaded(listing, modificationDate: modificationDate)
                } catch is CancellationError {
                    return nil
                } catch {
                    return .failed(DirectoryReadError(error))
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}

public struct DirectoryRead: Sendable {
    let id = UUID()
    let directory: URL
    let startupFallback: URL?
    let showsHiddenFiles: Bool
    var preferredPath: String?
    let fallbackIndex: Int
    let fileSystem: any DirectoryReading
    var removedByOperation: Set<String> = []
    var focusesOperationResult = false
    var focusesPathFile = false

    public struct Snapshot: Sendable {
        let requestID: UUID
        let directory: URL
        let listing: DirectoryListing
        let error: DirectoryReadError?
        let focusedFilePath: String?

        init(requestID: UUID, directory: URL, rows: [FileEntry], error: DirectoryReadError?, focusedFilePath: String? = nil) {
            self.requestID = requestID
            self.directory = directory
            listing = DirectoryListing(rows)
            self.error = error
            self.focusedFilePath = focusedFilePath
        }
    }

    // 同期I/Oが止まってもSwiftの共有スレッドを占有せず、親フォルダは別途読めるようにする。
    public func loadInBackground() async -> Snapshot {
        await FileIO.run { load() }
    }

    package func loadIfPresentInBackground() async -> Snapshot? {
        await FileIO.run { loadIfPresent() }
    }

    func loadIfPresent() -> Snapshot? {
        guard !fileSystem.isMissingDirectory(directory) else { return nil }
        let snapshot = load()
        return snapshot.error != nil && fileSystem.isMissingDirectory(directory) ? nil : snapshot
    }

    public func load() -> Snapshot {
        var location = directory
        if let startupFallback {
            // 残っている一番近い親フォルダを開く。ルートしか残っていなければホームを開く。
            while location.path != "/", fileSystem.isMissingDirectory(location) {
                let parent = (location.path as NSString).deletingLastPathComponent
                location = parent == "/" ? startupFallback : URL(filePath: parent, directoryHint: .isDirectory)
                if parent == "/" { break }
            }
        }
        do {
            let rows = try fileSystem.contents(of: location, showsHiddenFiles: showsHiddenFiles)
            var focusedFile: FileEntry?
            if focusesPathFile, let preferredPath {
                focusedFile = rows.first { !$0.isDirectory && $0.path.utf8.elementsEqual(preferredPath.utf8) }
                if focusedFile == nil {
                    let matches = rows.filter { !$0.isDirectory && $0.path == preferredPath }
                    if matches.count == 1 { focusedFile = matches.first }
                }
            }
            return Snapshot(requestID: id, directory: location, rows: rows,
                            error: nil, focusedFilePath: focusedFile?.path)
        } catch {
            return Snapshot(requestID: id, directory: location, rows: [], error: DirectoryReadError(error))
        }
    }
}

package enum FileIO {
    private static let queue = DispatchQueue(label: "com.tadashi-aikawa.tsuzura.files",
                                             qos: .userInitiated, attributes: .concurrent)

    package static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
