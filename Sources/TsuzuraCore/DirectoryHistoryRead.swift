import Foundation

struct DirectoryVisit: Sendable {
    let directory: URL
    let cursorPath: String?
    let standardCursorIndex: Int
    let cursorEntry: FileEntry?
    let changedCursorName: String?
    let lostSelectionNames: [String]
    var forwardFile: URL?
    /// 一覧ではなく、`forwardFile` を表示しているところから移った。
    var showsFile = false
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
        package var hasDestination: Bool { destination != nil }
    }

    public func loadInBackground() async -> Snapshot {
        await FileIO.run { load() }
    }

    func load() -> Snapshot {
        for index in visits.indices.reversed() {
            let visit = visits[index]
            let read = DirectoryRead(directory: visit.directory, startupFallback: nil, showsHiddenFiles: showsHiddenFiles,
                                     preferredPath: visit.cursorPath, fallbackIndex: visit.standardCursorIndex, fileSystem: fileSystem)
            guard let listing = read.loadIfPresent() else { continue }
            return Snapshot(requestID: id, destination: (index, read, listing))
        }
        return Snapshot(requestID: id, destination: nil)
    }
}
