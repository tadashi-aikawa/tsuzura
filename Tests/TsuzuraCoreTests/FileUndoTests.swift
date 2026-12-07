import Foundation
import Testing
@testable import TsuzuraCore

private extension FileUndoHistory {
    mutating func requireLast() throws -> [FileUndoItem] {
        let items = takeLast()
        return try #require(items)
    }
}

@Test(arguments: ["note", "folder/"])
func undoTrashRenameAndCreationInReverseOrder(name: String) async throws {
    try await withWorkspace { root, _, trash in
        let recycled = trash.appending(component: "別の名前")
        let fs = LocalFileSystem(trashDirectory: { _ in trash }) { file in
            try FileManager.default.moveItem(at: file, to: recycled)
            return recycled
        }
        let actions = FileActions(fileSystem: fs)
        var history = FileUndoHistory()
        let create = await actions.create(name, in: root)
        let original = try #require(create.destinations.first)
        history.record(create.undoItems)
        let rename = await actions.rename(try fs.reference(at: original), to: "renamed")
        let renamed = try #require(rename.destinations.first)
        history.record(rename.undoItems)
        history.record(await actions.trash([try fs.reference(at: renamed)]).undoItems)
        let restoreTrash = await actions.undo(try history.requireLast())
        #expect(restoreTrash.restored.map(\.path) == [renamed.path])
        #expect(!FileManager.default.fileExists(atPath: recycled.path))
        let restoreName = await actions.undo(try history.requireLast())
        #expect(restoreName.restored.map(\.path) == [original.path])
        let removeCreated = await actions.undo(try history.requireLast())
        #expect(removeCreated.removed.map(\.url.path) == [original.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: recycled.path))
        #expect(history.takeLast() == nil)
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
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["a 2"])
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

@Test func undoHistoryKeepsOnlyLastFiftyNonemptyOperations() async throws {
    try await withWorkspace { root, fs, _ in
        let actions = FileActions(fileSystem: fs)
        var history = FileUndoHistory()
        for index in 0...50 {
            history.record(await actions.create(String(index), in: root).undoItems)
        }
        history.record(await actions.create("50", in: root).undoItems)
        for index in (1...50).reversed() {
            let undo = await actions.undo(try history.requireLast())
            #expect(undo.removed.map(\.url.lastPathComponent) == [String(index)])
        }
        #expect(history.takeLast() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["0"])
    }
}
