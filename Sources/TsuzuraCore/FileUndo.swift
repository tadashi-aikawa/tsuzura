import Foundation

public enum FileUndoItem: Sendable {
    case trash(FileReference)
    case restore(FileReference, to: URL)
    case crossVolume(copy: FileReference, trashed: FileReference, original: URL)

    var name: String {
        switch self {
        case .trash(let file): file.url.lastPathComponent
        case .restore(_, let original), .crossVolume(_, _, let original): original.lastPathComponent
        }
    }
}

public struct FileUndoHistory {
    private var operations: [[FileUndoItem]] = []

    public init() {}

    public mutating func record(_ items: [FileUndoItem]) {
        guard !items.isEmpty else { return }
        operations.append(items)
        if operations.count > 50 { operations.removeFirst() }
    }

    public mutating func takeLast() -> [FileUndoItem]? { operations.popLast() }
}

public struct FileUndoResult: Sendable {
    public fileprivate(set) var report = FileReport()
    public fileprivate(set) var restored: [URL] = []
    public fileprivate(set) var removed: [FileReference] = []

    public func message(in directory: URL) -> String {
        guard let folder = restored.first?.deletingLastPathComponent(),
              !folder.path.utf8.elementsEqual(directory.path.utf8),
              restored.allSatisfy({ $0.deletingLastPathComponent().path.utf8.elementsEqual(folder.path.utf8) }) else {
            return report.message(verb: "元に戻しました")
        }
        let restoredURLs = Set(restored)
        let successes = report.destinations
        let namedCount = successes.filter { restoredURLs.contains($0) }.count
        if namedCount == 0 { return report.message(verb: "元に戻しました") }
        if namedCount < successes.count {
            return report.message(verb: "元に戻しました　うち\(namedCount)件の戻し先は「\(folder.lastPathComponent)」です")
        }
        return report.message(verb: "「\(folder.lastPathComponent)」へ戻しました")
    }
}

extension FileActions {
    public func undo(_ items: [FileUndoItem]) async -> FileUndoResult {
        var result = FileUndoResult()
        for item in items {
            do {
                switch item {
                case .trash(let file):
                    try await fileSystem.trash(file)
                    result.removed.append(file)
                    result.report.record(item.name) { file.url }
                case .restore(let file, let original):
                    try await restore(file, to: original)
                    result.restored.append(original)
                    result.removed.append(file)
                    result.report.record(item.name) { original }
                case .crossVolume(let copy, let trashed, let original):
                    try await FileIO.run {
                        Result {
                            try fileSystem.verify(copy)
                            try fileSystem.restore(trashed, to: original)
                        }
                    }.get()
                    result.restored.append(original)
                    result.removed.append(trashed)
                    do {
                        try await fileSystem.trash(copy)
                    } catch {
                        let folder = original.deletingLastPathComponent().lastPathComponent
                        let reason = "元の項目を「\(folder)」へ戻しましたが、移動先のコピーをゴミ箱へ移せませんでした。"
                        result.report.recordFailure(item.name, reason: reason + error.localizedDescription)
                        continue
                    }
                    result.removed.append(copy)
                    result.report.record(item.name) { original }
                }
            } catch {
                result.report.recordFailure(item.name, reason: error.localizedDescription)
            }
        }
        return result
    }

    private func restore(_ file: FileReference, to destination: URL) async throws {
        try await FileIO.run { Result { try fileSystem.restore(file, to: destination) } }.get()
    }
}
