import Foundation

public enum FileUndoItem: Sendable {
    case trash(FileReference)
    case restore(FileReference, to: URL)
    case restoreFromTrash(FileReference, to: URL)
    case crossVolume(active: FileReference, trashed: FileReference, destination: URL, originalTrashURL: URL? = nil)

    var name: String {
        switch self {
        case .trash(let file): file.url.lastPathComponent
        case .restore(_, let destination), .restoreFromTrash(_, let destination), .crossVolume(_, _, let destination, _):
            destination.lastPathComponent
        }
    }
}

public enum FileHistoryDirection: Sendable {
    case undo, redo

    fileprivate var opposite: Self { self == .undo ? .redo : .undo }
}

public struct FileUndoHistory {
    private var operations: [FileHistoryDirection: [[FileUndoItem]]] = [:]

    public init() {}

    // フォルダごとの移動やゴミ箱への取り消しは、配下のファイルにも影響する。
    // リンク自身とリンクを解決した先、移動元と移動先をどちらも調べる。
    package static func overlaps(_ url: URL, tree: URL) -> Bool {
        let base = tree.resolvingSymlinksInPath().pathComponents.map { $0.lowercased() }
        return [url.standardizedFileURL, url.resolvingSymlinksInPath(),
                url.deletingLastPathComponent().resolvingSymlinksInPath().appending(component: url.lastPathComponent)].contains {
            let path = $0.pathComponents.map { $0.lowercased() }
            return path.starts(with: base) || base.starts(with: path)
        }
    }

    package mutating func discardOperations(in tree: URL) {
        for direction in [FileHistoryDirection.undo, .redo] {
            operations[direction] = operations[direction]?.compactMap { batch in
                let kept = batch.filter { item in
                    let paths: [URL] = switch item {
                    case .trash(let file): [file.url]
                    case .restore(let file, let to), .restoreFromTrash(let file, let to): [file.url, to]
                    case .crossVolume(let active, let trashed, let to, let original):
                        [active.url, trashed.url, to] + [original].compactMap { $0 }
                    }
                    return !paths.contains { Self.overlaps($0, tree: tree) }
                }
                return kept.isEmpty ? nil : kept
            }
        }
    }

    public mutating func record(_ items: [FileUndoItem]) {
        guard !items.isEmpty else { return }
        operations.removeValue(forKey: .redo)
        append(items, to: .undo)
    }

    package var canUndo: Bool { operations[.undo]?.isEmpty == false }
    package var canRedo: Bool { operations[.redo]?.isEmpty == false }

    public mutating func takeLast(_ direction: FileHistoryDirection = .undo) -> [FileUndoItem]? {
        operations[direction]?.popLast()
    }

    public mutating func recordInverse(of direction: FileHistoryDirection, _ result: FileUndoResult) {
        // 直前の操作の終わりから戻せるように、成功した項目を逆順に積む。
        append(Array(result.report.undoItems.reversed()), to: direction.opposite)
    }

    private mutating func append(_ items: [FileUndoItem], to direction: FileHistoryDirection) {
        guard !items.isEmpty else { return }
        operations[direction, default: []].append(items)
        if let count = operations[direction]?.count, count > 50 { operations[direction]?.removeFirst() }
    }
}

public struct FileUndoResult: Sendable {
    public fileprivate(set) var report = FileReport()
    public fileprivate(set) var restored: [URL] = []
    public fileprivate(set) var removed: [FileReference] = []
    /// `restored` のうち、ゴミ箱に残したまま照合しただけで、移していない項目。
    public fileprivate(set) var keptInTrash: [URL] = []
    fileprivate var restoredFromTrash: Set<URL> = []
    fileprivate var recycled: [URL] = []

    public var changedFolders: [URL] {
        (restored + removed.map(\.url) + recycled).map { $0.deletingLastPathComponent() }
    }

    /// 一覧に示すための写し。ドロップで移動した項目の履歴はリンクを解いたパスを持つので、`directory` をリンクのパスで
    /// 開いている一覧の行と対応しない。同じフォルダの項目を `directory` からのパスに直す。履歴には積まない。
    package func listed(in directory: URL) async -> Self {
        let parents = Set((restored + removed.map(\.url)).map { $0.deletingLastPathComponent() })
        let aliases = await FileIO.run {
            let folder = directory.resolvingSymlinksInPath().path
            return parents.filter {
                !$0.path.utf8.elementsEqual(directory.path.utf8)
                    && $0.resolvingSymlinksInPath().path.utf8.elementsEqual(folder.utf8)
            }
        }
        guard !aliases.isEmpty else { return self }
        func listed(_ url: URL) -> URL {
            guard aliases.contains(url.deletingLastPathComponent()) else { return url }
            return directory.appending(component: url.lastPathComponent, directoryHint: .notDirectory)
        }
        var result = self
        result.report = report.relocated(listed)
        result.restored = restored.map(listed)
        result.removed = removed.map { $0.relocated(to: listed($0.url)) }
        result.keptInTrash = keptInTrash.map(listed)
        result.restoredFromTrash = Set(restoredFromTrash.map(listed))
        return result
    }

    public func message(in directory: URL, direction: FileHistoryDirection = .undo) -> String {
        let undoing = direction == .undo
        let successes = report.destinations
        let verb: String
        if undoing {
            verb = "元に戻しました"
        } else if !successes.isEmpty && successes.allSatisfy(restoredFromTrash.contains) {
            verb = "ゴミ箱から戻しました"
        } else {
            verb = "やり直しました"
        }
        guard let folder = restored.first?.deletingLastPathComponent(),
              !folder.path.utf8.elementsEqual(directory.path.utf8),
              restored.allSatisfy({ $0.deletingLastPathComponent().path.utf8.elementsEqual(folder.path.utf8) }) else {
            return report.message(verb: verb)
        }
        let restoredURLs = Set(restored)
        let namedDestinations = successes.filter { restoredURLs.contains($0) }
        guard !namedDestinations.isEmpty else { return report.message(verb: verb) }
        let returning = undoing || namedDestinations.allSatisfy(restoredFromTrash.contains)
        if namedDestinations.count < successes.count {
            let label = returning ? "戻し先" : "移動先"
            return report.message(verb: "\(verb)　うち\(namedDestinations.count)件の\(label)は「\(folder.lastPathComponent)」です")
        }
        return report.message(verb: "「\(folder.lastPathComponent)」へ\(returning ? "戻しました" : "移しました")")
    }
}

extension FileActions {
    public func undo(_ items: [FileUndoItem]) async -> FileUndoResult {
        await applyHistory(items, direction: .undo)
    }

    public func applyHistory(_ items: [FileUndoItem], direction: FileHistoryDirection) async -> FileUndoResult {
        var result = FileUndoResult()
        for item in items {
            do {
                switch item {
                case .trash(let file):
                    let trashed = try await fileSystem.trash(file)
                    result.removed.append(file)
                    result.recycled.append(trashed)
                    result.report.recordChange(item.name) {
                        (file.url, .restoreFromTrash(file.relocated(to: trashed), to: file.url))
                    }
                case .restore(let file, let destination), .restoreFromTrash(let file, let destination):
                    try await restore(file, to: destination)
                    result.restored.append(destination)
                    result.removed.append(file)
                    let restored = file.relocated(to: destination)
                    let inverse: FileUndoItem
                    if case .restoreFromTrash = item {
                        result.restoredFromTrash.insert(destination)
                        inverse = .trash(restored)
                    } else {
                        inverse = .restore(restored, to: file.url)
                    }
                    result.report.recordChange(item.name) { (destination, inverse) }
                case .crossVolume(let active, let trashed, let destination, let originalTrashURL):
                    let staysInTrash = originalTrashURL != nil && trashed.url.path.utf8.elementsEqual(destination.path.utf8)
                    try await FileIO.run {
                        Result {
                            try fileSystem.verify(active)
                            if staysInTrash {
                                try fileSystem.verify(trashed)
                            } else {
                                try fileSystem.restore(trashed, to: destination)
                            }
                        }
                    }.get()
                    result.restored.append(destination)
                    if staysInTrash { result.keptInTrash.append(destination) } else { result.removed.append(trashed) }
                    let recycled: URL
                    do {
                        recycled = try await trashAfterCrossVolumeMove(active, originalTrashURL: originalTrashURL)
                    } catch {
                        let folder = destination.deletingLastPathComponent().lastPathComponent
                        let reason = direction == .undo
                            ? "元の項目を「\(folder)」へ戻しましたが、移動先のコピーをゴミ箱へ移せませんでした。"
                            : "コピーを「\(folder)」へ戻しましたが、元の項目をゴミ箱へ移せませんでした。"
                        result.report.recordFailure(item.name, reason: reason + error.localizedDescription)
                        continue
                    }
                    if !active.url.path.utf8.elementsEqual(recycled.path.utf8) {
                        result.removed.append(active)
                        result.recycled.append(recycled)
                    }
                    result.restoredFromTrash.insert(destination)
                    result.report.recordChange(item.name) {
                        (destination, .crossVolume(active: trashed.relocated(to: destination),
                                                   trashed: active.relocated(to: recycled), destination: active.url,
                                                   originalTrashURL: originalTrashURL))
                    }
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
