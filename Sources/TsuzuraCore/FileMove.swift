import Foundation

public enum Relocation: Sendable {
    case sameFolder, moved(URL), copied(FileReference)
}

package struct MoveSource: Sendable {
    package let file: FileReference
    package let originalName: String?
    var name: String { originalName ?? file.url.lastPathComponent }

    package init(_ file: FileReference, originalName: String? = nil) {
        self.file = file
        self.originalName = originalName
    }
}

public struct MoveReport: Sendable {
    public struct Item: Sendable {
        public enum Outcome: Sendable {
            case moved(to: URL)
            case copiedOnly(to: URL, reason: String)
            case sameFolder
            case failed(String)
        }

        public let original: FileReference
        public var source: URL { original.url }
        let name: String
        let retainedInTrash: Bool
        public let outcome: Outcome
    }

    public let items: [Item]
    public let undoItems: [FileUndoItem]

    public var movedDestinations: [URL] {
        items.compactMap { if case .moved(let url) = $0.outcome { url } else { nil } }
    }

    public var movedSources: [FileReference] {
        items.compactMap { if case .moved = $0.outcome, !$0.retainedInTrash { $0.original } else { nil } }
    }

    public var message: String {
        var failures: [String] = []
        var skipped: [String] = []
        for item in items {
            let name = "「\(item.name)」"
            switch item.outcome {
            case .moved: break
            case .sameFolder: skipped.append(name + "同じフォルダです。")
            case .copiedOnly(_, let reason): failures.append(name + "コピーはできましたが、元を残しました。" + reason)
            case .failed(let reason): failures.append(name + reason)
            }
        }
        var parts: [String] = []
        let moved = items.count - failures.count - skipped.count
        if moved > 0 { parts.append("\(moved)件を移動しました") }
        if !failures.isEmpty { parts.append("\(failures.count)件失敗　" + failures.joined(separator: "、")) }
        return (parts + skipped).joined(separator: "　")
    }
}

extension FileActions {
    public func move(_ files: [FileReference], into directory: URL) async -> MoveReport {
        await move(sources: files.map { MoveSource($0) }, into: directory)
    }

    package func move(sources: [MoveSource], into directory: URL) async -> MoveReport {
        var items: [MoveReport.Item] = []
        var undoItems: [FileUndoItem] = []
        for source in sources {
            let file = source.file
            let outcome: MoveReport.Item.Outcome
            var retainedInTrash = false
            do {
                let relocation = try await FileIO.run {
                    Result { try fileSystem.relocate(file, into: directory, named: source.name) }
                }.get()
                switch relocation {
                case .sameFolder: outcome = .sameFolder
                case .moved(let destination):
                    outcome = .moved(to: destination)
                    undoItems.append(.restore(file.relocated(to: destination), to: file.url))
                case .copied(let copy):
                    do {
                        let originalTrashURL = source.originalName.map { _ in file.url }
                        let trashed = try await trashAfterCrossVolumeMove(file, originalTrashURL: originalTrashURL)
                        retainedInTrash = originalTrashURL != nil
                        outcome = .moved(to: copy.url)
                        undoItems.append(.crossVolume(active: copy, trashed: file.relocated(to: trashed),
                                                      destination: file.url, originalTrashURL: originalTrashURL))
                    } catch {
                        outcome = .copiedOnly(to: copy.url, reason: error.localizedDescription)
                        undoItems.append(.trash(copy))
                    }
                }
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            items.append(.init(original: file, name: source.name, retainedInTrash: retainedInTrash, outcome: outcome))
        }
        return MoveReport(items: items, undoItems: undoItems)
    }

    func trashAfterCrossVolumeMove(_ file: FileReference, originalTrashURL: URL?) async throws -> URL {
        if let originalTrashURL, file.url.path.utf8.elementsEqual(originalTrashURL.path.utf8) {
            // すでにゴミ箱にある元の項目は、利用者が戻せるよう照合して同じ名前のまま残す。
            return try await FileIO.run {
                Result {
                    try fileSystem.verify(file)
                    return file.url
                }
            }.get()
        }
        return try await fileSystem.trash(file)
    }
}
