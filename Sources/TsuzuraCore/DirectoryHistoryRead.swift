import Foundation

struct DirectoryVisit: Sendable {
    let directory: URL
    let cursorPath: String?
    let cursorIndex: Int
    let cursorEntry: FileEntry?
    let changedCursorName: String?
    let lostSelectionNames: [String]
    var cursorRemovedByOperation = false
}

public struct DirectoryHistoryRead: Sendable {
    let id = UUID()
    let visits: [DirectoryVisit]
    let showsHiddenFiles: Bool
    let fileSystem: any DirectoryReading

    public struct Snapshot: Sendable {
        let requestID: UUID
        let destination: (index: Int, read: DirectoryRead, listing: DirectoryRead.Snapshot)?
    }

    public func loadInBackground() async -> Snapshot {
        await FileIO.run { load() }
    }

    func load() -> Snapshot {
        for index in visits.indices.reversed() {
            let visit = visits[index]
            guard !fileSystem.isMissingDirectory(visit.directory) else { continue }
            let read = DirectoryRead(directory: visit.directory, startupFallback: nil, showsHiddenFiles: showsHiddenFiles,
                                     preferredPath: visit.cursorPath, fallbackIndex: visit.cursorIndex, fileSystem: fileSystem)
            let listing = read.load()
            // 存在確認の直後に消えた場合も飛ばす。権限拒否なら通常の移動と同じく一覧にエラーを出す。
            guard listing.error == nil || !fileSystem.isMissingDirectory(visit.directory) else { continue }
            return Snapshot(requestID: id, destination: (index, read, listing))
        }
        return Snapshot(requestID: id, destination: nil)
    }
}
