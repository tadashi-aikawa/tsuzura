import Foundation
import Testing
@testable import TsuzuraCore

@Test(arguments: [
    ("report.txt", false, "report"), ("README", false, "README"), ("work.old", true, "work.old"),
    (".zshrc", false, ".zshrc"), (".env.local", false, ".env.local"), ("archive.tar.gz", false, "archive.tar"),
    ("報告📁.pdf", false, "報告📁"), ("name.", false, "name."),
])
func renameSelectionUsesTheLastExtensionAndMeasuresUTF16(name: String, isDirectory: Bool, expected: String) {
    let url = URL(filePath: "/" + name, directoryHint: isDirectory ? .isDirectory : .notDirectory)
    let entry = FileEntry(url: url, isDirectory: isDirectory, values: nil)
    #expect(entry.renameSelection == NSRange(location: 0, length: expected.utf16.count))
}

func withWorkspace(_ test: (URL, LocalFileSystem, URL) async throws -> Void) async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let folder = root.appending(component: "files", directoryHint: .isDirectory)
    let trash = root.appending(component: "trash", directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    try manager.createDirectory(at: trash, withIntermediateDirectories: false)
    let fs = LocalFileSystem(trashDirectory: { _ in trash }) { url in
        let destination = trash.appending(component: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
    try await test(folder, fs, trash)
}

@Test func fileCommandsRespectPrefixesModifiersAndTextEntry() {
    for (keys, command): (String, PaneCommand) in [("yy", .copy), ("x", .cut), ("dd", .trash), ("p", .paste), ("c", .rename), ("o", .create), ("u", .undo)] {
        let strokes = keys.map { KeyStroke(String($0)) }
        let prefix = Array(strokes.dropLast())
        if let first = prefix.first {
            #expect(PaneKeys.interpret(first, after: [], mode: .navigation) == .pending(prefix))
        }
        #expect(PaneKeys.interpret(strokes.last, after: prefix, mode: .navigation) == .command(command))
        #expect(PaneKeys.interpret(strokes.last, after: prefix, mode: .textEntry) == .unhandled)
        let modified = KeyStroke(String(keys.suffix(1)), modifiers: .command)
        let expected: KeyResult = switch keys {
        case "o": .command(.back)
        case "x": .command(.cut)
        case "c": .command(.copy)
        default: .unhandled
        }
        #expect(PaneKeys.interpret(modified, after: prefix, mode: .navigation) == expected)
    }
    for redo in [KeyStroke("r", modifiers: .control), KeyStroke("r", modifiers: .command)] {
        #expect(PaneKeys.interpret(redo, after: [], mode: .navigation) == .command(.redo))
        #expect(PaneKeys.interpret(redo, after: [], mode: .textEntry) == .unhandled)
    }
}

private func crossVolume(_ fs: LocalFileSystem) -> LocalFileSystem {
    LocalFileSystem(trashDirectory: fs.trashDirectory, recycle: fs.recycle) { _, _ in
        throw POSIXError(.EXDEV)
    }
}

@Test(arguments: [false, true])
func moveReportsEachOriginalAndPreservesConflictsAndReplacements(acrossVolumes: Bool) async throws {
    try await withWorkspace { root, local, trash in
        let fs = acrossVolumes ? crossVolume(local) : local
        let destination = try fs.create(named: "dest/", in: root)
        let files = try ["a", "b", "c"].map { try fs.reference(at: fs.create(named: $0, in: root)) }
        let existing = destination.appending(component: "b")
        try Data([2]).write(to: existing)
        try Data([3]).write(to: files[2].url, options: .atomic)
        let result = await FileActions(fileSystem: fs).move(files, into: destination)
        #expect(result.items.map(\.source.path) == files.map(\.url.path))
        #expect(result.movedDestinations.map(\.path) == [destination.appending(component: "a").path])
        #expect(result.message.contains("1件を移動しました"))
        #expect(result.message.contains("2件失敗"))
        #expect(result.message.contains("「b」同じ名前の項目があります。"))
        #expect(result.message.contains("「c」元のファイルと同じ実体"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() == ["a", "b"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == (acrossVolumes ? ["a"] : []))
        #expect(!FileManager.default.fileExists(atPath: files[0].url.path))
        #expect(try Data(contentsOf: files[1].url).isEmpty)
        #expect(try Data(contentsOf: existing) == Data([2]))
        #expect(try Data(contentsOf: files[2].url) == Data([3]))
    }
}

@Test func moveToSameParentOrIntoSourceThroughAliasLeavesFolderInPlace() async throws {
    try await withWorkspace { root, fs, _ in
        let folder = try fs.create(named: "folder/", in: root)
        _ = try fs.create(named: "child/", in: folder)
        let alias = root.appending(component: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let actions = FileActions(fileSystem: fs)
        let file = try fs.reference(at: folder)
        for parent in [root, alias] {
            let result = await actions.move([file], into: parent)
            #expect(result.movedDestinations.isEmpty)
            #expect(result.message == "「folder」同じフォルダです。")
        }
        for nested in [folder, alias.appending(path: "folder/child")] {
            let result = await actions.move([file], into: nested)
            #expect(result.message.contains("1件失敗"))
            #expect(result.message.contains("その中に移動できません"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["child"])
    }
}

@Test(arguments: [false, true])
func movingDirectoryLinkIntoItsTargetMovesOnlyTheLink(acrossVolumes: Bool) async throws {
    try await withWorkspace { root, local, _ in
        let fs = acrossVolumes ? crossVolume(local) : local
        let folder = try fs.create(named: "target/", in: root)
        let contents = try fs.create(named: "data", in: folder)
        let link = root.appending(component: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let rows = try fs.contents(of: root, showsHiddenFiles: true)
        let file = try #require(rows.first { $0.name == "link" }).reference
        let result = await FileActions(fileSystem: fs).move([file], into: folder)
        let moved = try #require(result.movedDestinations.first)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: moved.path) == folder.path)
        #expect(!FileManager.default.fileExists(atPath: link.path))
        #expect(try Data(contentsOf: contents).isEmpty)
    }
}

@Test func crossVolumeTrashFailureReportsCompletedCopyAndRetainsOriginal() async throws {
    try await withWorkspace { root, local, trash in
        let fs = crossVolume(local)
        let destination = try fs.create(named: "dest/", in: root)
        let file = try fs.reference(at: fs.create(named: "a", in: root))
        try Data([7]).write(to: file.url)
        let conflict = try fs.create(named: "a", in: trash)
        let actions = FileActions(fileSystem: fs)
        let result = await actions.move([file], into: destination)
        let item = try #require(result.items.first)
        guard case .copiedOnly(let copy, _) = item.outcome else { Issue.record("コピー済みの結果がない"); return }
        #expect(result.movedDestinations.isEmpty)
        #expect(result.message.contains("「a」コピーはできましたが、元を残しました"))
        #expect(copy.path == destination.appending(component: "a").path)
        #expect(try Data(contentsOf: copy) == Data([7]))
        #expect(try Data(contentsOf: item.source) == Data([7]))
        try FileManager.default.removeItem(at: conflict)
        let undo = await actions.undo(result.undoItems)
        #expect(undo.removed.map(\.url.path) == [copy.path])
        #expect(try fs.reference(at: item.source).isSameItem(as: file))
        #expect(try Data(contentsOf: trash.appending(component: "a")) == Data([7]))
    }
}

@Test(arguments: [false, true])
func movingPathsWithoutReferencesReportsEachItemAndCanBeUndone(acrossVolumes: Bool) async throws {
    try await withWorkspace { root, local, _ in
        let fs = acrossVolumes ? crossVolume(local) : local
        let destination = try fs.create(named: "dest/", in: root)
        let file = try fs.create(named: "a", in: root)
        try Data([7]).write(to: file)
        let missing = root.appending(component: "missing")
        let actions = FileActions(fileSystem: fs)
        let files = await actions.references(of: [file, missing, destination].map { .url($0.absoluteString) })
        let result = await actions.move(files, into: try await actions.moveDestination(at: destination))
        #expect(result.movedDestinations.map(\.lastPathComponent) == ["a"])
        #expect(result.message(verb: "「dest」へ移動しました").hasPrefix("1件を「dest」へ移動しました　2件失敗　「missing」"))
        #expect(result.message.contains("「dest」フォルダをその中に移動できません。"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["a"])
        let undo = await actions.undo(result.undoItems)
        #expect(undo.restored.map(\.path) == [file.path])
        #expect(try Data(contentsOf: file) == Data([7]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }
}

@Test func movingAFileReferenceURLFollowsTheFileReplacedBeforeItIsRecorded() async throws {
    try await withWorkspace { root, fs, _ in
        let destination = try fs.create(named: "dest/", in: root)
        let file = try fs.create(named: "a", in: root)
        try Data([7]).write(to: file)
        let url = try #require((file as NSURL).perform(#selector(NSURL.fileReferenceURL))?.takeUnretainedValue() as? NSURL)
        let dragged = DraggedFile.url(try #require(url.absoluteString))
        // 参照を記録する前に、同じパスが別のファイルへ替わる。
        try FileManager.default.moveItem(at: file, to: root.appending(component: "old"))
        try Data([8]).write(to: file)
        let actions = FileActions(fileSystem: fs)
        let result = await actions.move(await actions.references(of: [dragged]),
                                        into: try await actions.moveDestination(at: destination))
        #expect(result.movedDestinations.map(\.lastPathComponent) == ["old"])
        #expect(try Data(contentsOf: destination.appending(component: "old")) == Data([7]))
        #expect(try Data(contentsOf: file) == Data([8]))
    }
}

private final class HookedMove: @unchecked Sendable {
    var beforeSecondMove: (() throws -> Void)?
    private var count = 0

    func rename(_ source: URL, _ destination: URL) throws {
        try LocalFileSystem.moveExclusively(source, destination)
        count += 1
        if count == 1 { try beforeSecondMove?() }
    }
}

@Test func moveChecksTheDestinationBeforeEachItem() async throws {
    try await withWorkspace { root, local, _ in
        let hook = HookedMove()
        let fs = LocalFileSystem(trashDirectory: local.trashDirectory, recycle: local.recycle, renameForMove: hook.rename)
        let destination = try fs.create(named: "dest/", in: root)
        let other = try fs.create(named: "other/", in: root)
        let files = try ["a", "b"].map { try fs.reference(at: fs.create(named: $0, in: root)) }
        let actions = FileActions(fileSystem: fs)
        let listed = try fs.reference(at: destination)
        let target = try await actions.moveDestination(at: destination, listed: listed)
        // 1件目を移した直後に、同じパスを別のフォルダへのリンクへ替える。
        let old = root.appending(component: "old")
        hook.beforeSecondMove = {
            try FileManager.default.moveItem(atPath: destination.path, toPath: old.path)
            try FileManager.default.createSymbolicLink(atPath: destination.path, withDestinationPath: other.path)
        }
        let result = await actions.move(files, into: target)
        #expect(result.message == "1件を移動しました　1件失敗　「b」移動先のフォルダが、重ねたときから変わっています。")
        #expect(try FileManager.default.contentsOfDirectory(atPath: old.path) == ["a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: files[1].url.path))
        // 一覧を読んだ後に替わっていたフォルダは、重ねた時点で断る。
        await #expect(throws: FileOperationError.destinationChanged) {
            _ = try await actions.moveDestination(at: destination, listed: listed)
        }
    }
}

@Test(arguments: [false, true])
func movingALinkAndAFileIntoAFolderOpenedThroughTheLinkCanBeFullyUndone(acrossVolumes: Bool) async throws {
    try await withWorkspace { root, local, _ in
        let fs = acrossVolumes ? crossVolume(local) : local
        let target = try fs.create(named: "target/", in: root)
        _ = try fs.create(named: "sub/", in: target)
        let link = root.appending(component: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let file = try fs.reference(at: fs.create(named: "a", in: root))
        let actions = FileActions(fileSystem: fs)
        // リンクを通って開いたフォルダへ、ふつうのファイルとそのリンク自身を移す。
        let opened = link.appending(component: "sub", directoryHint: .isDirectory)
        let result = await actions.move([file, try fs.reference(at: link)],
                                        into: try await actions.moveDestination(at: opened))
        let folder = target.resolvingSymlinksInPath().appending(component: "sub", directoryHint: .isDirectory)
        #expect(result.movedDestinations.map(\.path) == [opened.appending(component: "a").path, folder.appending(component: "link").path])
        #expect(result.arrivals.map(\.url.path) == result.movedDestinations.map(\.path))
        // `u` と同じく全件を渡す。先に戻すファイルの履歴も、まだ戻っていないリンクに頼らない。
        var history = FileUndoHistory()
        history.record(result.undoItems)
        for _ in 0..<2 {
            let undoItems = history.takeLast()
            let undo = await actions.undo(try #require(undoItems))
            history.recordInverse(of: .undo, undo)
            #expect(undo.restored.map(\.path) == [file.url.path, link.path])
            #expect(undo.message(in: root) == "2件を元に戻しました")
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["a", "link", "target"])
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            let redoItems = history.takeLast(.redo)
            let redo = await actions.applyHistory(try #require(redoItems), direction: .redo)
            history.recordInverse(of: .redo, redo)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a", "link"])
        }
    }
}

private final class InterruptedCopy: @unchecked Sendable {
    private(set) var staging: URL?
    private(set) var written: [String] = []

    /// フォルダの1件目だけを写してから失敗する。
    func copy(_ source: URL, _ destination: URL) throws {
        let manager = FileManager.default
        staging = destination.deletingLastPathComponent()
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
        let first = try manager.contentsOfDirectory(atPath: source.path).sorted()[0]
        try manager.copyItem(at: source.appending(component: first), to: destination.appending(component: first))
        written = try manager.contentsOfDirectory(atPath: destination.path)
        throw POSIXError(.EIO)
    }
}

@Test func failedCopyDuringCrossVolumeMoveKeepsTheOriginalAndLeavesNothingBehind() async throws {
    try await withWorkspace { root, local, trash in
        let interrupted = InterruptedCopy()
        let fs = LocalFileSystem(trashDirectory: local.trashDirectory, recycle: local.recycle,
                                 renameForMove: { _, _ in throw POSIXError(.EXDEV) }, copyContents: interrupted.copy)
        let destination = try fs.create(named: "dest/", in: root)
        let folder = try fs.create(named: "folder/", in: root)
        let names = ["a", "b", "c", "d"]
        for name in names { try Data([1]).write(to: folder.appending(component: name)) }
        let result = await FileActions(fileSystem: fs).move([try fs.reference(at: folder)], into: destination)
        // この移動の写しが、1件を書いたあとで失敗している。
        #expect(interrupted.written == ["a"])
        let staging = try #require(interrupted.staging)
        #expect(staging.deletingLastPathComponent().path == destination.path)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(result.movedDestinations.isEmpty && result.undoItems.isEmpty)
        #expect(result.message.contains("1件失敗　「folder」"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == names)
        for name in names { #expect(try Data(contentsOf: folder.appending(component: name)) == Data([1])) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }
}

@Test func operationsChooseSelectionCursorOrDraggedRow() async throws {
    try await withWorkspace { root, fs, _ in
        for name in ["a", "b", "c"] { _ = try fs.create(named: name, in: root) }
        var pane = PaneState(directory: root, fileSystem: fs)
        let initial = pane.beginReload()
        pane.apply(try #require(initial).load())
        #expect(pane.targets().map(\.url.lastPathComponent) == ["a"])
        pane.setSelected(true, path: pane.entries[1].path)
        pane.setSelected(true, path: pane.entries[2].path)
        #expect(pane.targets().map(\.url.lastPathComponent) == ["b", "c"])
        #expect(pane.targets(draggingRow: 1).count == 2)
        #expect(pane.targets(draggingRow: 0).map(\.url.lastPathComponent) == ["a"])
        guard case .rename(let entry) = pane.handle(.rename) else { Issue.record("改名の対象がない"); return }
        #expect(entry.name == "a")
        pane.inputMode = .textEntry
        #expect(pane.beginReload() == nil)
        #expect(pane.targets().isEmpty)
    }
}

@Test func replacementAndRemovalFailIndividuallyBeforeTransferRenamePasteAndTrash() async throws {
    try await withWorkspace { root, fs, trash in
        let a = try fs.create(named: "a", in: root)
        let b = try fs.create(named: "b", in: root)
        let c = try fs.create(named: "c", in: root)
        let targets = try [a, b, c].map(fs.reference)
        try Data("replacement".utf8).write(to: a, options: .atomic)
        try FileManager.default.removeItem(at: b)
        let actions = FileActions(fileSystem: fs)
        let transfer = actions.transferable(targets)
        #expect(transfer.files.map(\.url.path) == [c.path])
        #expect(transfer.report.items.count == 3)
        let rename = await actions.rename(targets[0], to: "wrong")
        #expect(rename.destinations.isEmpty)
        let pasted = await actions.paste(targets.map(PasteSource.copied), into: root)
        #expect(pasted.destinations.map(\.lastPathComponent) == ["c_2"])
        let moved = await actions.trash(targets)
        #expect(moved.destinations.map(\.path) == [c.path])
        let message = moved.message(verb: "ゴミ箱へ移しました")
        #expect(message.contains("2件失敗"))
        #expect(message.contains("「a」"))
        #expect(message.contains("「b」"))
        #expect(try Data(contentsOf: a) == Data("replacement".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path) == ["c"])
        #expect(!FileManager.default.fileExists(atPath: c.path))
    }
}

@Test func failedTrashLeavesOriginalAndDoesNotUndoSuccessfulItems() async throws {
    try await withWorkspace { root, fs, trash in
        let a = try fs.create(named: "a", in: root)
        let b = try fs.create(named: "b", in: root)
        try Data([9]).write(to: trash.appending(component: "b"))
        let report = await FileActions(fileSystem: fs).trash(try [a, b].map(fs.reference))
        #expect(report.destinations.map(\.path) == [a.path])
        #expect(report.message(verb: "ゴミ箱へ移しました").contains("「b」"))
        #expect(FileManager.default.fileExists(atPath: b.path))
        #expect(try Data(contentsOf: trash.appending(component: "b")) == Data([9]))
    }
}

@Test func externalReloadCannotRedirectTrashToAReplacementOrNeighbor() async throws {
    try await withWorkspace { root, fs, _ in
        let a = try fs.create(named: "a", in: root)
        let b = try fs.create(named: "b", in: root)
        var pane = PaneState(directory: root, fileSystem: fs)
        func refresh(_ pane: inout PaneState, removed: [URL] = []) throws {
            let request = pane.beginReload(removed: removed)
            pane.apply(try #require(request).load())
        }
        try refresh(&pane)
        pane.setSelected(true, path: b.path)
        try Data([7]).write(to: b, options: .atomic)
        try refresh(&pane)
        #expect(pane.selectedPaths.isEmpty)
        guard case .targetsChanged(["b"]) = pane.handle(.trash) else {
            Issue.record("選択を外れたbの代わりにカーソル行をゴミ箱へ移そうとした"); return
        }
        pane.placeCursor(at: 0)
        try FileManager.default.removeItem(at: a)
        try refresh(&pane)
        #expect(pane.cursorPath == b.path)
        guard case .targetsChanged(["a"]) = pane.handle(.trash) else {
            Issue.record("自動でカーソルが移った行をゴミ箱へ移そうとした"); return
        }
        pane.placeCursor(at: 0)
        guard case .trash(let chosen) = pane.handle(.trash) else { Issue.record("選び直した行を操作できない"); return }
        let c = try fs.create(named: "c", in: root)
        let moved = await FileActions(fileSystem: fs).trash(chosen)
        try refresh(&pane, removed: moved.destinations)
        guard case .trash(let next) = pane.handle(.trash) else { Issue.record("dd後のカーソル行を操作できない"); return }
        #expect(next.map(\.url.path) == [c.path])
    }
}

private enum RemovalBeforeReturn: CaseIterable {
    case move, trash, external, moveThenReplace
}

@Test(arguments: RemovalBeforeReturn.allCases, [PaneCommand.back, .forward])
private func historyAllowsNeighborOnlyAfterOurOwnRemoval(_ removal: RemovalBeforeReturn, direction: PaneCommand) async throws {
    try await withWorkspace { root, fs, _ in
        let folder = try fs.create(named: "folder/", in: root)
        let file = try fs.create(named: "a", in: folder)
        let neighbor = try fs.create(named: "b", in: folder)
        var pane = PaneState(directory: direction == .back ? folder : root, fileSystem: fs)
        let first: DirectoryRead
        if direction == .forward { first = pane.navigate(to: .directory(folder)) }
        else {
            let reload = pane.beginReload()
            first = try #require(reload)
        }
        pane.apply(first.load())
        let targets = pane.targets()
        try #require(targets.map(\.url.path) == [file.path])
        if direction == .forward {
            guard case .readHistory(let back) = pane.handle(.back) else { Issue.record("親へ戻れない"); return }
            _ = pane.apply(back.load())
        } else {
            guard case .read(let parent) = pane.handle(.parent) else { Issue.record("親へ移動できない"); return }
            pane.apply(parent.load())
        }

        let actions = FileActions(fileSystem: fs)
        let removed: [FileReference]
        switch removal {
        case .move, .moveThenReplace:
            let result = await actions.move(targets, into: root)
            removed = result.movedSources
            if removal == .moveThenReplace { try Data([2]).write(to: file) }
        case .trash:
            let result = await actions.trash(targets)
            try #require(result.destinations.map(\.path) == [file.path])
            removed = targets
        case .external:
            try FileManager.default.removeItem(at: file)
            removed = []
        }
        let reload = pane.beginReload(preferredPath: nil, afterRemoving: removed)
        pane.apply(try #require(reload).load())
        guard case .readHistory(let history) = pane.handle(direction) else { Issue.record("履歴がない"); return }
        _ = pane.apply(history.load())
        switch (removal, pane.handle(.trash)) {
        case (.move, .trash(let files)), (.trash, .trash(let files)):
            #expect(files.map(\.url.path) == [neighbor.path])
        case (.external, .targetsChanged(let names)), (.moveThenReplace, .targetsChanged(let names)):
            #expect(names == ["a"])
        default: Issue.record("履歴から開いた行に対するddの判定が合わない")
        }
    }
}

@Test(arguments: [false, true])
func missingPasteResultPreservesTargetChecks(selected: Bool) async throws {
    try await withWorkspace { root, fs, _ in
        let a = try fs.create(named: "a", in: root)
        let b = try fs.create(named: "b", in: root)
        var pane = PaneState(directory: root, fileSystem: fs)
        let initial = pane.beginReload()
        pane.apply(try #require(initial).load())
        if selected { pane.setSelected(true, path: b.path) }
        let pasted = try fs.copy(fs.reference(at: a), into: root)
        let reload = pane.beginReload(preferredPath: pasted.path)
        try FileManager.default.removeItem(at: pasted)
        let oldTarget = selected ? b : a
        try FileManager.default.removeItem(at: oldTarget)
        pane.apply(try #require(reload).load())
        #expect(pane.cursorPath == (selected ? a : b).path)
        guard case .targetsChanged(let names) = pane.handle(.trash) else {
            Issue.record("貼った行が消えたあと別の対象にddが効いた"); return
        }
        #expect(names == [oldTarget.lastPathComponent])
    }
}

@Test func unchangedRenameKeepsOriginalItem() async throws {
    try await withWorkspace { root, fs, _ in
        let url = try fs.create(named: "元の名前.txt", in: root)
        let source = try fs.reference(at: url)
        let result = try fs.rename(source, to: url.lastPathComponent)
        #expect(result.path == url.path)
        #expect(try fs.reference(at: result).isSameItem(as: source))
    }
}

@Test func missingPasteResultFollowsExistingCursorWhenRowsShift() async throws {
    try await withWorkspace { root, fs, _ in
        let original = try fs.create(named: "b", in: root)
        var pane = PaneState(directory: root, fileSystem: fs)
        let initial = pane.beginReload()
        pane.apply(try #require(initial).load())
        let pasted = try fs.copy(fs.reference(at: original), into: root)
        let refresh = pane.beginReload(preferredPath: pasted.path)
        try FileManager.default.removeItem(at: pasted)
        _ = try fs.create(named: "a", in: root)
        pane.apply(try #require(refresh).load())
        #expect(pane.cursorPath == original.path)
        guard case .trash(let targets) = pane.handle(.trash) else {
            Issue.record("元のカーソル行を操作できない"); return
        }
        #expect(targets.map(\.url.path) == [original.path])
    }
}

@Test func missingTrashFailsBeforeRecycle() async throws {
    try await withWorkspace { root, fs, _ in
        let file = try fs.create(named: "残す", in: root)
        let unavailable = LocalFileSystem(trashDirectory: { _ in root.appending(component: "ないゴミ箱") }) { _ in
            Issue.record("利用できるゴミ箱がないのに移動を開始した")
            throw CocoaError(.featureUnsupported)
        }
        let report = await FileActions(fileSystem: unavailable).trash([try fs.reference(at: file)])
        #expect(report.destinations.isEmpty)
        #expect(report.message(verb: "移動しました").contains("ゴミ箱を利用できません"))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Test func firstTrashOnVolumeRequiresWritableSharedTrash() async throws {
    try await withWorkspace { volume, fs, _ in
        let file = try fs.reference(at: fs.create(named: "ファイル", in: volume))
        let shared = volume.appending(component: ".Trashes", directoryHint: .isDirectory)
        let personal = shared.appending(component: String(getuid()), directoryHint: .isDirectory)
        let manager = FileManager.default
        let volumeFS = LocalFileSystem(trashDirectory: { _ in LocalFileSystem.volumeTrashDirectory(on: volume) },
                                      recycle: { $0 })
        await #expect(throws: FileOperationError.trashUnavailable) { try await volumeFS.trash(file) }

        try manager.createDirectory(at: shared, withIntermediateDirectories: false)
        try await volumeFS.trash(file)
        #expect(!manager.fileExists(atPath: personal.path))
        if getuid() != 0 {
            try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shared.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shared.path) }
            await #expect(throws: FileOperationError.trashUnavailable) { try await volumeFS.trash(file) }
        }

        // 利用者別の場所が既に塞がっている場合、親に書き込めても初回として通さない。
        try Data().write(to: personal)
        await #expect(throws: FileOperationError.trashUnavailable) { try await volumeFS.trash(file) }
        try manager.removeItem(at: personal)
        try manager.createDirectory(at: personal, withIntermediateDirectories: false)
        try await volumeFS.trash(file)
    }
}

@Test func copyRenameAndTrashActOnSymbolicLinkItself() async throws {
    try await withWorkspace { root, fs, trash in
        let manager = FileManager.default
        let target = try fs.create(named: "本体/", in: root)
        let contents = try fs.create(named: "中身", in: target)
        try Data([42]).write(to: contents)
        let link = root.appending(component: "リンク")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        func entry(_ name: String) throws -> FileReference {
            let entries = try fs.contents(of: root, showsHiddenFiles: true)
            return try #require(entries.first { $0.name == name }).reference
        }
        let original = try entry("リンク")
        let copy = try fs.copy(original, into: root)
        #expect(try manager.destinationOfSymbolicLink(atPath: copy.path) == target.path)
        let renamed = try fs.rename(original, to: "改名後")
        #expect(!manager.fileExists(atPath: link.path))
        #expect(try manager.destinationOfSymbolicLink(atPath: renamed.path) == target.path)
        try await fs.trash(try entry("改名後"))
        #expect(!manager.fileExists(atPath: renamed.path))
        #expect(try manager.destinationOfSymbolicLink(atPath: trash.appending(component: "改名後").path) == target.path)
        #expect(try Data(contentsOf: contents) == Data([42]))
    }
}

@Test func pasteFolderThroughLinkToItselfOrItsChildFails() async throws {
    try await withWorkspace { root, fs, _ in
        let target = try fs.create(named: "folder/", in: root)
        let child = try fs.create(named: "child/", in: target)
        let link = root.appending(component: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let source = try fs.reference(at: target)
        for destination in [link, link.appending(component: "child")] {
            #expect(throws: FileOperationError.insideSource) { try fs.copy(source, into: destination) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["child"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: child.path).isEmpty)
    }
}

@Test func pasteTriesTheOriginalNameBeforeAdvancingTheUnderscoreSuffix() async throws {
    try await withWorkspace { root, fs, _ in
        let source = try fs.create(named: "memo.txt", in: root)
        let second = try fs.copy(fs.reference(at: source), into: root)
        let third = try fs.copy(fs.reference(at: source), into: root)
        #expect([second, third].map(\.lastPathComponent) == ["memo_2.txt", "memo_3.txt"])
        let other = try fs.create(named: "other/", in: root)
        let unchanged = try fs.copy(fs.reference(at: second), into: other)
        #expect(unchanged.lastPathComponent == "memo_2.txt")
        let spaced = try fs.create(named: "old 2.txt", in: root)
        #expect(try fs.copy(fs.reference(at: spaced), into: root).lastPathComponent == "old 2_2.txt")
        for stem in ["IMG_1234", "log_20261215", "report_2024", "memo_02", "memo_+2", "memo_1", "_2"] {
            let numbered = try fs.create(named: stem + ".txt", in: root)
            let copy = try fs.copy(fs.reference(at: numbered), into: root)
            #expect(copy.lastPathComponent == stem + "_2.txt")
        }
    }
}

@Test func concurrentPastesReserveDifferentNames() async throws {
    try await withWorkspace { root, fs, _ in
        let doc = root.appending(component: "文書_2.pdf")
        try Data([6]).write(to: doc)
        let actions = FileActions(fileSystem: fs)
        async let first = actions.paste([.external(doc)], into: root)
        async let second = actions.paste([.external(doc)], into: root)
        let reports = await [first, second]
        let names = reports.flatMap(\.destinations).map(\.lastPathComponent).sorted()
        #expect(names == ["文書_3.pdf", "文書_4.pdf"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 3)
    }
}

@Test func pastePreservesExistingFilesAndCopiesFolderContents() async throws {
    try await withWorkspace { root, fs, _ in
        let doc = root.appending(component: "見積書.pdf")
        try Data([1, 2]).write(to: doc)
        try Data([3]).write(to: root.appending(component: "見積書 2.pdf"))
        let folder = try fs.create(named: "example.dir/", in: root)
        let nested = folder.appending(component: "nested")
        try Data([7]).write(to: nested)
        let actions = FileActions(fileSystem: fs)
        let report = await actions.paste([.external(doc), .external(folder)], into: root)
        #expect(report.destinations.map(\.lastPathComponent) == ["見積書_2.pdf", "example.dir_2"])
        #expect(try Data(contentsOf: root.appending(path: "example.dir_2/nested")) == Data([7]))
        #expect(try Data(contentsOf: doc) == Data([1, 2]))
        #expect(try Data(contentsOf: root.appending(component: "見積書 2.pdf")) == Data([3]))
        #expect(try Data(contentsOf: root.appending(component: "見積書_2.pdf")) == Data([1, 2]))
        let recursive = await actions.paste([.external(folder)], into: folder)
        #expect(recursive.destinations.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["nested"])
    }
}

@Test func renameAndCreateNeverOverwriteOrEscapeDirectory() async throws {
    try await withWorkspace { root, fs, _ in
        let a = try fs.create(named: "source", in: root)
        let file = try fs.reference(at: a)
        let b = root.appending(component: "existing")
        try Data([4]).write(to: b)
        let folder = try fs.create(named: "folder/", in: root)
        #expect(throws: FileOperationError.nameInUse) { try fs.rename(file, to: "existing") }
        for name in ["existing", "existing/", "folder", "folder/"] {
            #expect(throws: FileOperationError.nameInUse) { try fs.create(named: name, in: root) }
        }
        for name in ["", "/", ".", "..", "one/two", "../sibling"] {
            #expect(throws: (any Error).self) { try fs.create(named: name, in: root) }
        }
        for name in ["", ".", "..", "one/two", "../sibling"] {
            #expect(throws: (any Error).self) { try fs.rename(file, to: name) }
        }
        #expect(try Data(contentsOf: b) == Data([4]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let renamed = try fs.rename(file, to: "after")
        #expect(renamed.lastPathComponent == "after")
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(try Data(contentsOf: renamed).isEmpty)
    }
}
