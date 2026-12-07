import Foundation

public enum DirectoryReadError: Equatable, Sendable {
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
        let detail: String
        switch self {
        case .permissionDenied: detail = "システム設定の「プライバシーとセキュリティ」で許可できます。"
        case .other(let description): detail = description
        }
        return "このフォルダは読めません。\n" + detail
    }
}

public struct DirectoryRead: Sendable {
    let id = UUID()
    let directory: URL
    let startupFallback: URL?
    let showsHiddenFiles: Bool
    let preferredPath: String?
    let fallbackIndex: Int
    let fileSystem: any DirectoryReading
    var removedByOperation: Set<String> = []
    var focusesOperationResult = false

    public struct Snapshot: Sendable {
        let requestID: UUID
        let directory: URL
        let rows: [FileEntry]
        let error: DirectoryReadError?
    }

    // 同期I/Oが止まってもSwiftの共有スレッドを占有せず、親フォルダは別途読めるようにする。
    public func loadInBackground() async -> Snapshot {
        await FileIO.run { load() }
    }

    public func load() -> Snapshot {
        var location = directory
        if let startupFallback, fileSystem.isMissingDirectory(location) { location = startupFallback }
        do {
            let rows = try fileSystem.contents(of: location, showsHiddenFiles: showsHiddenFiles).sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return Snapshot(requestID: id, directory: location, rows: rows, error: nil)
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
