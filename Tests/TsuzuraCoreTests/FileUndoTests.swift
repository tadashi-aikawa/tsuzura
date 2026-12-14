import Foundation
import Testing
@testable import TsuzuraCore

private extension FileUndoHistory {
    mutating func requireLast(_ direction: FileHistoryDirection = .undo) throws -> [FileUndoItem] {
        let items = takeLast(direction)
        return try #require(items)
    }
}

@Test(arguments: ["note", "folder/"])
func undoTrashRenameAndCreationInReverseOrder(name: String) async throws {
    try await withWorkspace { root, _, trash in
        let fs = LocalFileSystem(trashDirectory: { _ in trash }) { file in
            let recycled = trash.appending(component: UUID().uuidString)
            try FileManager.default.moveItem(at: file, to: recycled)
            return recycled
        }
        let actions = FileActions(fileSystem: fs)
        var history = FileUndoHistory()
        let create = await actions.create(name, in: root)
        let original = try #require(create.destinations.first)
        let created = try fs.reference(at: original)
        history.record(create.undoItems)
        let rename = await actions.rename(try fs.reference(at: original), to: "renamed")
        let renamed = try #require(rename.destinations.first)
        history.record(rename.undoItems)
        history.record(await actions.trash([try fs.reference(at: renamed)]).undoItems)
        for cycle in 0..<3 {
            let restoreTrash = await actions.undo(try history.requireLast())
            history.recordInverse(of: .undo, restoreTrash)
            #expect(restoreTrash.restored.map(\.path) == [renamed.path])
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
            let restoreName = await actions.undo(try history.requireLast())
            history.recordInverse(of: .undo, restoreName)
            #expect(restoreName.restored.map(\.path) == [original.path])
            let removeCreated = await actions.undo(try history.requireLast())
            history.recordInverse(of: .undo, removeCreated)
            #expect(removeCreated.removed.map(\.url.path) == [original.path])
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
            #expect(history.takeLast() == nil)
            if cycle == 2 { break }

            let redoCreate = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
            history.recordInverse(of: .redo, redoCreate)
            #expect(try created.isSameItem(as: fs.reference(at: original)))
            let redoRename = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
            history.recordInverse(of: .redo, redoRename)
            #expect(try created.relocated(to: renamed).isSameItem(as: fs.reference(at: renamed)))
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["renamed"])
            let redoTrash = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
            history.recordInverse(of: .redo, redoTrash)
            #expect(redoTrash.message(in: root, direction: .redo) == "1件をやり直しました")
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
            #expect(history.takeLast(.redo) == nil)
        }
    }
}

@Test func redoBatchKeepsCopiedNamesAndConsumesFailedItems() async throws {
    try await withWorkspace { root, fs, trash in
        let actions = FileActions(fileSystem: fs)
        let sources = try ["a", "b", "c"].map { try fs.create(named: $0, in: root) }
        for source in sources { try Data([1]).write(to: source) }
        let pasted = await actions.paste(sources.map(PasteSource.external), into: root)
        let copies = pasted.destinations
        #expect(copies.map(\.lastPathComponent) == ["a_2", "b_2", "c_2"])
        let copied = try copies.map(fs.reference)
        var history = FileUndoHistory()
        history.record(pasted.undoItems)
        let undo = await actions.undo(try history.requireLast())
        history.recordInverse(of: .undo, undo)

        try Data([2]).write(to: copies[1], options: .withoutOverwriting)
        let replaced = trash.appending(component: "c_2")
        try Data([3]).write(to: replaced, options: .atomic)
        try Data([4]).write(to: sources[0])
        let redo = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
        history.recordInverse(of: .redo, redo)
        #expect(redo.message(in: root, direction: .redo).hasPrefix("1件をゴミ箱から戻しました　2件失敗"))
        #expect(try copied[0].isSameItem(as: fs.reference(at: copies[0])))
        #expect(try Data(contentsOf: copies[0]) == Data([1]))
        #expect(try Data(contentsOf: copies[1]) == Data([2]))
        #expect(try Data(contentsOf: replaced) == Data([3]))
        #expect(!FileManager.default.fileExists(atPath: copies[2].path))
        #expect(history.takeLast(.redo) == nil)

        let undoRedo = await actions.undo(try history.requireLast())
        #expect(undoRedo.removed.map(\.url.path) == [copies[0].path])
        #expect(try Data(contentsOf: copies[1]) == Data([2]))
        #expect(try Data(contentsOf: sources[0]) == Data([4]))
        #expect(history.takeLast() == nil)
    }
}

@Test func redoCopyNamesTheFolderItRestoredTheCopyTo() async throws {
    try await withWorkspace { root, fs, _ in
        let actions = FileActions(fileSystem: fs)
        let source = try fs.create(named: "a", in: root)
        let destination = try fs.create(named: "dest/", in: root)
        let copy = await actions.paste([.external(source)], into: destination)
        let undo = await actions.undo(copy.undoItems)
        let redo = await actions.applyHistory(undo.report.undoItems, direction: .redo)
        #expect(redo.message(in: root, direction: .redo) == "1件を「dest」へ戻しました")
        #expect(redo.message(in: destination, direction: .redo) == "1件をゴミ箱から戻しました")
    }
}

@Test(arguments: [false, true])
func newOperationWithoutChangesPreservesRedo(fails: Bool) async throws {
    try await withWorkspace { root, fs, _ in
        let actions = FileActions(fileSystem: fs)
        let occupied = try fs.create(named: "occupied", in: root)
        try Data([2]).write(to: occupied)
        let created = await actions.create("a", in: root)
        let original = try fs.reference(at: #require(created.destinations.first))
        var history = FileUndoHistory()
        history.record(created.undoItems)
        let undo = await actions.undo(try history.requireLast())
        history.recordInverse(of: .undo, undo)

        let unchanged: FileReport
        if fails {
            unchanged = await actions.create("occupied", in: root)
            #expect(unchanged.message(verb: "作成しました") == "1件失敗　「occupied」同じ名前の項目があります。")
        } else {
            unchanged = await actions.paste([], into: root)
            #expect(unchanged.items.isEmpty)
        }
        history.record(unchanged.undoItems)

        _ = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
        #expect(try original.isSameItem(as: fs.reference(at: original.url)))
        #expect(try Data(contentsOf: occupied) == Data([2]))
        #expect(history.takeLast(.redo) == nil)
    }
}

@Test(arguments: [false, true])
func redoMoveOrRenameFailsWhenDestinationIsOccupied(renaming: Bool) async throws {
    try await withWorkspace { root, fs, trash in
        let actions = FileActions(fileSystem: fs)
        let original = try fs.create(named: "a", in: root)
        try Data([1]).write(to: original)
        let file = try fs.reference(at: original)
        let target: URL
        let items: [FileUndoItem]
        if renaming {
            let rename = await actions.rename(file, to: "b")
            target = try #require(rename.destinations.first)
            items = rename.undoItems
        } else {
            let destination = try fs.create(named: "dest/", in: root)
            let move = await actions.move([file], into: destination)
            target = try #require(move.movedDestinations.first)
            items = move.undoItems
        }
        let undo = await actions.undo(items)
        try #require(undo.restored.map(\.path) == [original.path])
        try Data([2]).write(to: target, options: .withoutOverwriting)
        let occupied = try fs.reference(at: target)

        let redo = await actions.applyHistory(undo.report.undoItems, direction: .redo)
        #expect(redo.message(in: root, direction: .redo) == "1件失敗　「\(target.lastPathComponent)」同じ名前の項目があります。")
        #expect(redo.changedFolders.isEmpty && redo.report.undoItems.isEmpty)
        #expect(try file.isSameItem(as: fs.reference(at: original)))
        #expect(try occupied.isSameItem(as: fs.reference(at: target)))
        #expect(try Data(contentsOf: original) == Data([1]))
        #expect(try Data(contentsOf: target) == Data([2]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }
}

@Test(arguments: [false, true])
func redoMovePreservesBothIdentitiesAcrossCycles(crossVolume: Bool) async throws {
    try await withWorkspace { root, local, trash in
        let destination = try local.create(named: "dest/", in: root)
        let source = try local.create(named: "a", in: root)
        try Data([5]).write(to: source)
        let original = try local.reference(at: source)
        let fs = crossVolume ? LocalFileSystem(trashDirectory: { _ in trash }, recycle: { file in
            let recycled = trash.appending(component: UUID().uuidString)
            try FileManager.default.moveItem(at: file, to: recycled)
            return recycled
        }, renameForMove: { _, _ in throw POSIXError(.EXDEV) }) : local
        let actions = FileActions(fileSystem: fs)
        let move = await actions.move([original], into: destination)
        let moved = try #require(move.movedDestinations.first)
        let movedItem = try fs.reference(at: moved)
        var history = FileUndoHistory()
        history.record(move.undoItems)
        for _ in 0..<3 {
            let undo = await actions.undo(try history.requireLast())
            history.recordInverse(of: .undo, undo)
            #expect(try original.isSameItem(as: fs.reference(at: source)))
            #expect(!FileManager.default.fileExists(atPath: moved.path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == (crossVolume ? 1 : 0))

            let redo = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
            history.recordInverse(of: .redo, redo)
            let verb = crossVolume ? "戻しました" : "移しました"
            #expect(redo.message(in: root, direction: .redo) == "1件を「dest」へ\(verb)")
            #expect(try movedItem.isSameItem(as: fs.reference(at: moved)))
            #expect(try Data(contentsOf: moved) == Data([5]))
            #expect(!FileManager.default.fileExists(atPath: source.path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == (crossVolume ? 1 : 0))
            let expectedFolders = crossVolume ? [destination.path, root.path, trash.path] : [destination.path, root.path]
            #expect(Set(redo.changedFolders.map(\.path)) == Set(expectedFolders))
        }
    }
}

private enum CrossVolumeRedoFailure: CaseIterable {
    case replacedSource, replacedTrashedCopy, occupiedDestination, recycleFailure
}

@Test(arguments: [false, true])
func crossVolumeMoveFromTrashKeepsTheOriginalRecoverableForUndoAndRedo(replaceOriginal: Bool) async throws {
    try await withWorkspace { root, local, sourceTrash in
        let manager = FileManager.default
        let destination = try local.create(named: "dest/", in: root)
        let destinationTrash = try local.create(named: "dest-trash/", in: root)
        let original = root.appending(component: "a.txt")
        let recycled = sourceTrash.appending(component: "renamed-a.txt")
        let pasted = destination.appending(component: "a.txt")
        try Data([5]).write(to: original)
        let originalReference = try local.reference(at: original)
        let fs = LocalFileSystem(trashDirectory: { url in
            url.deletingLastPathComponent().path == destination.path ? destinationTrash : sourceTrash
        }, recycle: { url in
            guard url.deletingLastPathComponent().path != sourceTrash.path else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let target = url.path == original.path ? recycled : destinationTrash.appending(component: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }, renameForMove: { _, _ in throw POSIXError(.EXDEV) })
        let actions = FileActions(fileSystem: fs)
        let deletion = await actions.trash([originalReference])
        guard case .restoreFromTrash(let trashed, let originalURL) = try #require(deletion.undoItems.first) else {
            Issue.record("ゴミ箱への移動を取り消せません")
            return
        }
        let move = await actions.move(sources: [MoveSource(trashed, originalName: originalURL.lastPathComponent)],
                                      into: destination)
        try #require(move.movedDestinations.map(\.path) == [pasted.path])
        #expect(move.movedSources.isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: sourceTrash.path) == ["renamed-a.txt"])
        #expect(try trashed.isSameItem(as: fs.reference(at: recycled)))
        #expect(try Data(contentsOf: pasted) == Data([5]))

        if replaceOriginal {
            try Data([9]).write(to: recycled, options: .atomic)
            let undo = await actions.undo(move.undoItems)
            #expect(undo.restored.isEmpty && undo.report.undoItems.isEmpty)
            #expect(undo.message(in: root).contains("元のファイルと同じ実体であることを確認できません"))
            #expect(try Data(contentsOf: recycled) == Data([9]))
            #expect(try Data(contentsOf: pasted) == Data([5]))
            return
        }

        let undo = await actions.undo(move.undoItems)
        try #require(undo.restored.map(\.path) == [recycled.path])
        #expect(try trashed.isSameItem(as: fs.reference(at: recycled)))
        #expect(!manager.fileExists(atPath: pasted.path))
        let redo = await actions.applyHistory(undo.report.undoItems, direction: .redo)
        try #require(redo.restored.map(\.path) == [pasted.path])
        #expect(try manager.contentsOfDirectory(atPath: sourceTrash.path) == ["renamed-a.txt"])
        #expect(try trashed.isSameItem(as: fs.reference(at: recycled)))

        let undoAgain = await actions.undo(redo.report.undoItems)
        try #require(undoAgain.restored.map(\.path) == [recycled.path])
        let restored = await actions.undo(deletion.undoItems)
        #expect(restored.restored.map(\.path) == [original.path])
        #expect(try originalReference.isSameItem(as: fs.reference(at: original)))
        #expect(try manager.contentsOfDirectory(atPath: sourceTrash.path).isEmpty)
        #expect(!manager.fileExists(atPath: pasted.path))
    }
}

@Test(arguments: CrossVolumeRedoFailure.allCases)
private func redoCrossVolumeMoveFailsWithoutDiscardingEitherItem(_ failure: CrossVolumeRedoFailure) async throws {
    try await withWorkspace { root, local, trash in
        let destination = try local.create(named: "dest/", in: root)
        let source = try local.create(named: "a", in: root)
        try Data([1]).write(to: source)
        let original = try local.reference(at: source)
        let moved = destination.appending(component: "a")
        let trashedOriginal = trash.appending(component: "original")
        let trashedCopy = trash.appending(component: "copy")
        let denyRecycle = root.appending(component: "deny-recycle")
        let fs = LocalFileSystem(trashDirectory: { _ in trash }, recycle: { file in
            if FileManager.default.fileExists(atPath: denyRecycle.path) {
                throw CocoaError(.fileWriteNoPermission)
            }
            let recycled = file.path == source.path ? trashedOriginal : trashedCopy
            try FileManager.default.moveItem(at: file, to: recycled)
            return recycled
        }, renameForMove: { _, _ in throw POSIXError(.EXDEV) })
        let actions = FileActions(fileSystem: fs)
        let move = await actions.move([original], into: destination)
        try #require(move.movedDestinations.map(\.path) == [moved.path])
        let undo = await actions.undo(move.undoItems)
        try #require(undo.restored.map(\.path) == [source.path])

        switch failure {
        case .replacedSource: try Data([3]).write(to: source, options: .atomic)
        case .replacedTrashedCopy: try Data([3]).write(to: trashedCopy, options: .atomic)
        case .occupiedDestination: try Data([3]).write(to: moved, options: .withoutOverwriting)
        case .recycleFailure: try Data().write(to: denyRecycle)
        }
        let redo = await actions.applyHistory(undo.report.undoItems, direction: .redo)
        #expect(redo.message(in: root, direction: .redo).hasPrefix("1件失敗　「a」"))
        #expect(redo.report.undoItems.isEmpty)
        #expect(try Data(contentsOf: source) == Data([failure == .replacedSource ? 3 : 1]))
        #expect(!FileManager.default.fileExists(atPath: trashedOriginal.path))
        if failure == .recycleFailure {
            #expect(redo.message(in: root, direction: .redo).contains("元の項目をゴミ箱へ移せませんでした"))
            #expect(try Data(contentsOf: moved) == Data([1]))
            #expect(!FileManager.default.fileExists(atPath: trashedCopy.path))
        } else {
            #expect(try Data(contentsOf: trashedCopy) == Data([failure == .replacedTrashedCopy ? 3 : 1]))
            if failure == .occupiedDestination { #expect(try Data(contentsOf: moved) == Data([3])) }
            else { #expect(!FileManager.default.fileExists(atPath: moved.path)) }
        }
    }
}

@Test func undoPasteChecksEachCreatedItemAndConsumesFailedBatch() async throws {
    try await withWorkspace { root, fs, trash in
        let actions = FileActions(fileSystem: fs)
        let sources = try ["a", "b", "c"].map { try fs.create(named: $0, in: root) }
        let pasted = await actions.paste(sources.map(PasteSource.external), into: root)
        let copies = pasted.destinations
        try #require(copies.count == 3)
        try Data([8]).write(to: copies[1], options: .atomic)
        try FileManager.default.removeItem(at: copies[2])
        var history = FileUndoHistory()
        history.record(pasted.undoItems)
        let result = await actions.undo(try history.requireLast())
        #expect(result.report.message(verb: "元に戻しました").contains("1件を元に戻しました　2件失敗"))
        #expect(result.removed.map(\.url.path) == [copies[0].path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["a_2"])
        #expect(try Data(contentsOf: copies[1]) == Data([8]))
        #expect(try sources.allSatisfy { try Data(contentsOf: $0).isEmpty })
        #expect(history.takeLast() == nil)
    }
}

private enum OccupiedRestore: CaseIterable {
    case trash, rename, move
}

@Test(arguments: OccupiedRestore.allCases)
private func occupiedOriginalNamePreservesBothItems(_ operation: OccupiedRestore) async throws {
    try await withWorkspace { root, fs, trash in
        let actions = FileActions(fileSystem: fs)
        let original = try fs.create(named: "a", in: root)
        try Data([1]).write(to: original)
        let file = try fs.reference(at: original)
        let current: URL
        let items: [FileUndoItem]
        switch operation {
        case .trash:
            items = await actions.trash([file]).undoItems
            current = trash.appending(component: "a")
        case .rename:
            let result = await actions.rename(file, to: "b")
            items = result.undoItems
            current = try #require(result.destinations.first)
        case .move:
            let destination = try fs.create(named: "dest/", in: root)
            let result = await actions.move([file], into: destination)
            items = result.undoItems
            current = try #require(result.movedDestinations.first)
        }
        let saved = try fs.reference(at: current)
        try Data([2]).write(to: original, options: .withoutOverwriting)
        let existing = try fs.reference(at: original)
        let undo = await actions.undo(items)
        #expect(undo.message(in: root) == "1件失敗　「a」同じ名前の項目があります。")
        #expect(undo.restored.isEmpty && undo.removed.isEmpty)
        #expect(try saved.isSameItem(as: fs.reference(at: current)))
        #expect(try existing.isSameItem(as: fs.reference(at: original)))
        #expect(try Data(contentsOf: current) == Data([1]))
        #expect(try Data(contentsOf: original) == Data([2]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == (operation == .trash ? ["a"] : []))
    }
}

@Test(arguments: [false, true])
func undoTrashReportsMissingItemAfterEmptyingOrFinderRestore(restoredByFinder: Bool) async throws {
    try await withWorkspace { root, fs, trash in
        let original = try fs.create(named: "a", in: root)
        try Data([4]).write(to: original)
        let file = try fs.reference(at: original)
        let actions = FileActions(fileSystem: fs)
        let result = await actions.trash([file])
        let recycled = trash.appending(component: "a")
        if restoredByFinder {
            try FileManager.default.moveItem(at: recycled, to: original)
        } else {
            try FileManager.default.removeItem(at: recycled)
        }
        let undo = await actions.undo(result.undoItems)
        #expect(undo.message(in: root).hasPrefix("1件失敗　「a」"))
        #expect(undo.restored.isEmpty && undo.removed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        if restoredByFinder {
            #expect(try file.isSameItem(as: fs.reference(at: original)))
            #expect(try Data(contentsOf: original) == Data([4]))
        } else {
            #expect(!FileManager.default.fileExists(atPath: original.path))
        }
    }
}

private enum MoveUndoCase: CaseIterable {
    case success, nameInUse, changedCopy, changedTrash, cannotTrashCopy
}

@Test(arguments: MoveUndoCase.allCases)
private func undoCrossVolumeMoveChecksBothCopiesAndRestoresOriginalIdentity(_ scenario: MoveUndoCase) async throws {
    try await withWorkspace { root, local, trash in
        let destination = try local.create(named: "dest/", in: root)
        let original = try local.create(named: "a", in: root)
        try Data([1]).write(to: original)
        let before = try local.reference(at: original)
        let copy = destination.appending(component: "a")
        let trashedOriginal = trash.appending(component: "a original")
        let trashedCopy = trash.appending(component: "a copy")
        let fs = LocalFileSystem(trashDirectory: { _ in trash }, recycle: { file in
            let target = file.path == original.path ? trashedOriginal : trashedCopy
            if file.path == copy.path {
                try #require(before.isSameItem(as: try local.reference(at: original)))
                #expect(scenario == .success || scenario == .cannotTrashCopy)
                if scenario == .cannotTrashCopy { throw CocoaError(.fileWriteNoPermission) }
            }
            try FileManager.default.moveItem(at: file, to: target)
            return target
        }, renameForMove: { _, _ in throw POSIXError(.EXDEV) })
        let actions = FileActions(fileSystem: fs)
        let move = await actions.move([before], into: destination)
        try #require(move.movedDestinations.map(\.path) == [copy.path])
        switch scenario {
        case .nameInUse: try Data([9]).write(to: original)
        case .changedCopy: try Data([9]).write(to: copy, options: .atomic)
        case .changedTrash: try Data([9]).write(to: trashedOriginal, options: .atomic)
        default: break
        }
        let undo = await actions.undo(move.undoItems)
        if scenario == .success {
            #expect(undo.restored.map(\.path) == [original.path])
            #expect(try before.isSameItem(as: fs.reference(at: original)))
            #expect(try Data(contentsOf: trashedCopy) == Data([1]))
            #expect(!FileManager.default.fileExists(atPath: copy.path))
        } else if scenario == .cannotTrashCopy {
            #expect(undo.restored.map(\.path) == [original.path])
            #expect(undo.removed.map(\.url.path) == [trashedOriginal.path])
            #expect(undo.message(in: destination).hasPrefix("1件失敗　「a」"))
            #expect(undo.message(in: destination).contains("移動先のコピーをゴミ箱へ移せませんでした"))
            #expect(try before.isSameItem(as: fs.reference(at: original)))
            #expect(try Data(contentsOf: original) == Data([1]))
            #expect(try Data(contentsOf: copy) == Data([1]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        } else {
            #expect(undo.restored.isEmpty)
            #expect(undo.report.message(verb: "元に戻しました").contains("1件失敗　「a」"))
            #expect(try Data(contentsOf: copy) == Data([scenario == .changedCopy ? 9 : 1]))
            #expect(try Data(contentsOf: trashedOriginal) == Data([scenario == .changedTrash ? 9 : 1]))
            #expect(!FileManager.default.fileExists(atPath: trashedCopy.path))
            if scenario == .nameInUse {
                #expect(try Data(contentsOf: original) == Data([9]))
            } else {
                #expect(!FileManager.default.fileExists(atPath: original.path))
            }
        }
    }
}

@Test(arguments: [false, true])
func undoStatusNamesOnlyASingleOtherFolder(multipleFolders: Bool) async throws {
    try await withWorkspace { root, fs, _ in
        let fixture = try fs.create(named: "fixture/", in: root)
        let second = multipleFolders ? try fs.create(named: "other/", in: root) : fixture
        let files = try [fs.create(named: "a", in: fixture), fs.create(named: "b", in: second)].map(fs.reference)
        let actions = FileActions(fileSystem: fs)
        let result = await actions.trash(files)
        let undo = await actions.undo(result.undoItems)
        #expect(undo.message(in: root) == (multipleFolders ? "2件を元に戻しました" : "2件を「fixture」へ戻しました"))
        #expect(undo.message(in: fixture) == "2件を元に戻しました")
    }
}

@Test func undoStatusCountsOnlyRestoredOriginalsWhenAMoveAlsoLeftACopy() async throws {
    try await withWorkspace { root, local, trash in
        let fixture = try local.create(named: "fixture/", in: root)
        let a = try local.create(named: "a", in: fixture)
        let b = try local.create(named: "b", in: fixture)
        let fs = LocalFileSystem(trashDirectory: { _ in trash }, recycle: { file in
            if file.path == b.path { throw CocoaError(.fileWriteNoPermission) }
            let target = trash.appending(component: UUID().uuidString)
            try FileManager.default.moveItem(at: file, to: target)
            return target
        }, renameForMove: { _, _ in throw POSIXError(.EXDEV) })
        let actions = FileActions(fileSystem: fs)
        let move = await actions.move(try [a, b].map(fs.reference), into: root)
        let undo = await actions.undo(move.undoItems)
        #expect(undo.restored.map(\.path) == [a.path])
        #expect(undo.message(in: root) == "2件を元に戻しました　うち1件の戻し先は「fixture」です")
    }
}

@Test func fileHistoryKeepsOnlyLastFiftyOperationsAndDiscardsRedoAfterANewChange() async throws {
    try await withWorkspace { root, fs, _ in
        let actions = FileActions(fileSystem: fs)
        var history = FileUndoHistory()
        for index in 0...50 {
            history.record(await actions.create(String(index), in: root).undoItems)
        }
        history.record(await actions.create("50", in: root).undoItems)
        for index in (1...50).reversed() {
            let undo = await actions.undo(try history.requireLast())
            history.recordInverse(of: .undo, undo)
            #expect(undo.removed.map(\.url.lastPathComponent) == [String(index)])
        }
        #expect(history.takeLast() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["0"])
        for index in 1...50 {
            let redo = await actions.applyHistory(try history.requireLast(.redo), direction: .redo)
            history.recordInverse(of: .redo, redo)
            #expect(redo.restored.map(\.lastPathComponent) == [String(index)])
        }
        #expect(history.takeLast(.redo) == nil)
        for _ in 0..<2 {
            let undo = await actions.undo(try history.requireLast())
            history.recordInverse(of: .undo, undo)
        }
        history.record(await actions.create("new", in: root).undoItems)
        #expect(history.takeLast(.redo) == nil)
        let undo = await actions.undo(try history.requireLast())
        #expect(undo.removed.map(\.url.lastPathComponent) == ["new"])
    }
}
