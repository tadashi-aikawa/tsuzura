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

/// ドラッグしている項目。TSUZURAの一覧からなら参照を、ほかのアプリからならペーストボードのURLの文字列を持つ。
/// SwiftのURLへ変えると、ファイル参照URLはその時点のパスへ替わる。参照を記録するまで、文字列のまま運ぶ。
package enum DraggedFile: Sendable {
    case listed(FileReference)
    case url(String)
}

/// ドロップで移動する先。重ねたときのフォルダの実体を覚え、項目ごとの移動の直前に照合する。
package struct MoveDestination: Sendable {
    /// 画面に示したパスの項目。フォルダへのリンクなら、リンク自身を指す。
    let shown: FileReference
    /// リンクを解いた後のフォルダ。
    let folder: FileReference
    let isOpenFolder: Bool

    /// 中身が変わるフォルダ。リンク自身を移すとリンクのパスは解けなくなるので、解いた後のパスも返す。
    package var changedFolders: [URL] { [shown.url, folder.url] }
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
    /// 移動先は、リンクを解いたパスで持つ。同時に移したリンクが戻る前でも、全件を取り消せるようにするため。
    public let undoItems: [FileUndoItem]
    /// 移動できた項目の、移動後の参照。パスは `movedDestinations` と同じ。
    package let arrivals: [FileReference]

    public var movedDestinations: [URL] {
        items.compactMap { if case .moved(let url) = $0.outcome { url } else { nil } }
    }

    public var movedSources: [FileReference] {
        items.compactMap { if case .moved = $0.outcome, !$0.retainedInTrash { $0.original } else { nil } }
    }

    public var message: String { message(verb: "移動しました") }

    package func message(verb: String) -> String {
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
        if moved > 0 { parts.append("\(moved)件を\(verb)") }
        if !failures.isEmpty { parts.append("\(failures.count)件失敗　" + failures.joined(separator: "、")) }
        return (parts + skipped).joined(separator: "　")
    }
}

extension FileActions {
    public func move(_ files: [FileReference], into directory: URL) async -> MoveReport {
        await move(sources: files.map { MoveSource($0) }, into: directory)
    }

    /// ドラッグを受け付けた時点の参照。FinderのURLには照合用のIDがないので、離す前に入れ替わった項目を見分けるために記録する。
    package func references(of files: [DraggedFile]) async -> [FileReference] {
        await FileIO.run {
            files.map { file in
                switch file {
                case .listed(let file): file
                case .url(let string): reference(toURL: string)
                }
            }
        }
    }

    private func reference(toURL string: String) -> FileReference {
        // ファイル参照URLは、改名されても同じ実体を指す。今のパスを引く。
        func currentPath() -> URL? { NSURL(string: string)?.filePathURL }
        let path = currentPath() ?? URL(string: string) ?? URL(filePath: string)
        // パスを引いてからIDを読むまでに入れ替わった項目と、読めない項目は、IDのない参照で渡す。
        // 移動の直前の照合で、失敗として報告する。
        guard let file = try? fileSystem.reference(at: path), currentPath()?.path.utf8.elementsEqual(path.path.utf8) == true else {
            return FileReference(url: path, values: nil)
        }
        return file
    }

    /// `listed` には、強調した行の、一覧を読んだときの参照を渡す。開いているフォルダへ入れるときは渡さない。
    package func moveDestination(at url: URL, listed: FileReference? = nil) async throws -> MoveDestination {
        try await FileIO.run {
            Result {
                guard let shown = try? fileSystem.reference(at: url),
                      listed.map({ shown.hasSameFileID(as: $0) }) ?? true,
                      let folder = try? fileSystem.reference(at: url.resolvingSymlinksInPath()) else {
                    throw FileOperationError.destinationChanged
                }
                return MoveDestination(shown: shown, folder: folder, isOpenFolder: listed == nil)
            }
        }.get()
    }

    /// `destination` が、同じドラッグで先に `url` と示した入れ先の入れ替わったものなら、エラーを投げる。
    /// `first` には先の記録を渡す。記録に失敗していればnil。
    package func checkUnreplaced(_ destination: MoveDestination, shownBeforeAt url: URL, as first: MoveDestination?) async throws {
        let isReplaced = await FileIO.run {
            if destination.shown.url.path.utf8.elementsEqual(url.path.utf8) {
                // 同じパスなら、リンク自身と、リンクを解いた後のパスと実体が、すべて同じであること。
                guard let first else { return true }
                return !(destination.shown.hasSameFileID(as: first.shown) && destination.folder.hasSameFileID(as: first.folder)
                    && destination.folder.url.path.utf8.elementsEqual(first.folder.url.path.utf8))
            }
            // パスが違っても、先に示したパスが今は別の実体を指し、それがこの入れ先なら、入れ替わったものとみなす。
            return [url, first?.folder.url].compactMap { $0 }.contains { path in
                guard let now = try? fileSystem.reference(at: path.resolvingSymlinksInPath()),
                      now.hasSameFileID(as: destination.folder) else { return false }
                return first.map { !now.hasSameFileID(as: $0.folder) } ?? true
            }
        }
        if isReplaced { throw FileOperationError.destinationChanged }
    }

    package func move(_ files: [FileReference], into destination: MoveDestination) async -> MoveReport {
        await move(sources: files.map { MoveSource($0) }, into: destination.folder.url, checking: destination)
    }

    private func check(_ destination: MoveDestination, accepts file: FileReference) throws {
        // フォルダへのリンクをリンク自身の先へ移すと、重ねた行のパスが無くなる。
        guard !file.hasSameFileID(as: destination.shown) else { throw FileOperationError.moveInsideSource }
        let url = destination.shown.url
        let folder = url.resolvingSymlinksInPath()
        guard folder.path.utf8.elementsEqual(destination.folder.url.path.utf8),
              let shown = try? fileSystem.reference(at: url), shown.hasSameFileID(as: destination.shown),
              let target = try? fileSystem.reference(at: folder), target.hasSameFileID(as: destination.folder) else {
            throw FileOperationError.destinationChanged
        }
    }

    /// 開いているフォルダへ移した項目は、一覧と同じパスで報告する。リンクを移してそのパスが切れたら、リンクを解いたパスを使う。
    private func reported(_ url: URL, in destination: MoveDestination?) async -> URL {
        guard let destination, destination.isOpenFolder else { return url }
        let listed = destination.shown.url.appending(component: url.lastPathComponent, directoryHint: .notDirectory)
        return await FileIO.run { (try? fileSystem.reference(at: listed)) == nil ? url : listed }
    }

    package func move(sources: [MoveSource], into directory: URL, checking target: MoveDestination? = nil) async -> MoveReport {
        var items: [MoveReport.Item] = []
        var undoItems: [FileUndoItem] = []
        var arrivals: [FileReference] = []
        for source in sources {
            let file = source.file
            let outcome: MoveReport.Item.Outcome
            var retainedInTrash = false
            do {
                let relocation = try await FileIO.run {
                    Result {
                        if let target { try check(target, accepts: file) }
                        return try fileSystem.relocate(file, into: directory, named: source.name)
                    }
                }.get()
                switch relocation {
                case .sameFolder: outcome = .sameFolder
                case .moved(let url):
                    let destination = await reported(url, in: target)
                    outcome = .moved(to: destination)
                    arrivals.append(file.relocated(to: destination))
                    undoItems.append(.restore(file.relocated(to: url), to: file.url))
                case .copied(let copy):
                    do {
                        let originalTrashURL = source.originalName.map { _ in file.url }
                        let trashed = try await trashAfterCrossVolumeMove(file, originalTrashURL: originalTrashURL)
                        retainedInTrash = originalTrashURL != nil
                        let destination = await reported(copy.url, in: target)
                        outcome = .moved(to: destination)
                        arrivals.append(copy.relocated(to: destination))
                        undoItems.append(.crossVolume(active: copy, trashed: file.relocated(to: trashed),
                                                      destination: file.url, originalTrashURL: originalTrashURL))
                    } catch {
                        outcome = .copiedOnly(to: await reported(copy.url, in: target), reason: error.localizedDescription)
                        undoItems.append(.trash(copy))
                    }
                }
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            items.append(.init(original: file, name: source.name, retainedInTrash: retainedInTrash, outcome: outcome))
        }
        return MoveReport(items: items, undoItems: undoItems, arrivals: arrivals)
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
