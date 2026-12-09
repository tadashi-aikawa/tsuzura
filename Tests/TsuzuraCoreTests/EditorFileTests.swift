import Foundation
import Darwin
import Testing
@testable import TsuzuraCore

private func addACL(_ entry: String, to url: URL) throws {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/bin/chmod")
    command.arguments = ["+a", entry, url.path]
    try command.run()
    command.waitUntilExit()
    try #require(command.terminationStatus == 0)
}

@Test func editorFilePreservesLinkPermissionsNewlinesAndChecksReplacement() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(component: UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let url = folder.appending(component: "body"), link = folder.appending(component: "link")
    try manager.createSymbolicLink(at: link, withDestinationURL: url)
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    for ending in ["\n", "\r", "\r\n"] {
        for final in ["", ending] {
            try Data(("一" + ending + "二" + final).utf8).write(to: url)
            try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
            let file = try fs.readEditorFile(link)
            #expect(file.text == "一\n二")
            let saved = try fs.saveEditorFile(file, text: "三\n四", force: false)
            #expect(try Data(contentsOf: url) == Data(("三" + ending + "四" + final).utf8))
            #expect(try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o640)
            #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == url.path)
            try Data("外部変更".utf8).write(to: url, options: .atomic)
            #expect(throws: EditorFileError.self) { try fs.saveEditorFile(saved, text: "編集中", force: false) }
            #expect(try String(contentsOf: url, encoding: .utf8) == "外部変更")
            _ = try fs.saveEditorFile(saved, text: "確定", force: true)
            #expect(try String(contentsOf: url, encoding: .utf8) == "確定" + final)
        }
    }
    for data in [Data([0]), Data([0xff]), Data(repeating: 65, count: EditorFile.limit + 1)] {
        try data.write(to: url)
        #expect(throws: (any Error).self) { try fs.readEditorFile(url) }
    }
    #expect(throws: (any Error).self) { try fs.readEditorFile(folder) }
}

@Test func editorKeepsMixedLineEndingsAttachedToTheOriginalLines() throws {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("一\r\n二\n三\r四".utf8).write(to: url)
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    var file = try fs.readEditorFile(url)
    let editor = VimEditor(file: file)
    for key in "O先頭\u{1b}Go\u{1b}" { editor.key(key) }
    for _ in 0..<2 {
        file = try fs.saveEditorFile(file.applyingFormat(of: editor), text: editor.text, force: false)
        #expect(try Data(contentsOf: url) == Data("先頭\r\n一\r\n二\n三\r四\r\n".utf8))
    }
    for key in "uu" { editor.key(key) }
    _ = try fs.saveEditorFile(file.applyingFormat(of: editor), text: editor.text, force: false)
    #expect(try Data(contentsOf: url) == Data("一\r\n二\n三\r四".utf8))
}

@Test func editorSavesBOMAndMetadataAcrossAtomicReplacement() throws {
    let manager = FileManager.default
    let url = manager.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? manager.removeItem(at: url) }
    let bom = Data([0xef, 0xbb, 0xbf])
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    // 2つ目の U+FEFF は本文の文字として残す。
    try (bom + bom + Data("日本\r\n".utf8)).write(to: url)
    let file = try fs.readEditorFile(url)
    #expect(file.text == "\u{feff}日本")
    let tags = try PropertyListSerialization.data(fromPropertyList: ["日本語\n6"], format: .binary, options: 0)
    let attributes = ["com.apple.metadata:_kMDItemUserTags": tags,
                      "com.apple.quarantine": Data("0081;67500000;TSUZURA;".utf8)]
    for (name, data) in attributes {
        let result = data.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        try #require(result == 0)
    }
    func attribute(_ name: String) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        try #require(size > 0)
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        try #require(read == size)
        return data
    }
    // macOS は quarantine の書き込み時に値を正規化する。保存直前の実データと比べる。
    let stored = try Dictionary(uniqueKeysWithValues: attributes.keys.map { ($0, try attribute($0)) })
    try addACL("everyone allow readattr", to: url)
    func accessList() throws -> String {
        let acl = try #require(acl_get_file(url.path, ACL_TYPE_EXTENDED))
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let text = try #require(acl_to_text(acl, nil))
        defer { acl_free(text) }
        return String(cString: text)
    }
    let acl = try accessList()
    try #require(chflags(url.path, UInt32(UF_HIDDEN)) == 0)
    var before = stat(), after = stat()
    try #require(stat(url.path, &before) == 0)
    _ = try fs.saveEditorFile(file, text: "\u{feff}語", force: false)
    #expect(try Data(contentsOf: url) == bom + bom + Data("語\r\n".utf8))
    try #require(stat(url.path, &after) == 0)
    #expect(before.st_ino != after.st_ino)
    #expect(before.st_flags == after.st_flags)
    #expect(before.st_uid == after.st_uid && before.st_gid == after.st_gid)
    #expect(before.st_birthtimespec.tv_sec == after.st_birthtimespec.tv_sec)
    #expect(before.st_birthtimespec.tv_nsec == after.st_birthtimespec.tv_nsec)
    #expect(try accessList() == acl)
    for (name, expected) in stored {
        #expect(try attribute(name) == expected)
    }
}

@Test func editorCanReplaceAFileWhenOptionalMetadataCannotBeCopied() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(component: UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let url = folder.appending(component: "original")
    try Data("元".utf8).write(to: url)
    try #require(chmod(url.path, 0o640) == 0)
    var tag: UInt8 = 1
    let name = "com.example.tsuzura.test"
    try #require(setxattr(url.path, name, &tag, 1, 0, 0) == 0)
    try addACL("everyone deny readextattr", to: url)
    try addACL("everyone deny writeattr,writeextattr,file_inherit,only_inherit", to: folder)
    try #require(getxattr(url.path, name, nil, 0, 0, 0) == -1)
    var before = stat(), after = stat()
    try #require(stat(url.path, &before) == 0)
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    _ = try fs.saveEditorFile(fs.readEditorFile(url), text: "更新", force: false)
    try #require(stat(url.path, &after) == 0)
    #expect(after.st_ino != before.st_ino)
    #expect(after.st_mode == before.st_mode)
    #expect(try Data(contentsOf: url) == Data("更新".utf8))
}

@Test(arguments: [true, false]) func editorBackupRestoresPartialWritesAndKeepsHardLinks(writableFolder: Bool) throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(component: UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { chmod(folder.path, 0o700); try? manager.removeItem(at: folder) }
    let target = folder.appending(component: "original"), alias = folder.appending(component: "alias")
    let bytes = Data(String(repeating: "元の本文\n", count: 50_000).utf8)
    try bytes.write(to: target)
    try #require(link(target.path, alias.path) == 0)
    if !writableFolder { try #require(chmod(folder.path, 0o500) == 0) }
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    let opened = try fs.readEditorFile(target)
    let handle = try FileHandle(forUpdating: target)
    defer { try? handle.close() }
    #expect(throws: POSIXError.self) {
        try EditorFileBackup.protect(handle, at: target, validate: {}) {
            let contents = try manager.contentsOfDirectory(atPath: folder.path)
            #expect(contents.contains { $0.hasPrefix(".tsuzura-backup-") } == writableFolder)
            try handle.write(contentsOf: Data("途中".utf8))
            try handle.truncate(atOffset: 8)
            throw POSIXError(.ENOSPC)
        } as Void
    }
    #expect(try Data(contentsOf: alias) == bytes)
    #expect(try manager.contentsOfDirectory(atPath: folder.path).sorted() == ["alias", "original"])
    _ = try fs.saveEditorFile(opened, text: "再保存", force: false)
    #expect(try Data(contentsOf: alias) == Data("再保存\n".utf8))
}

@Test(arguments: [true, false]) func editorReportsRecoverableBackupWhenRestoreFails(writableFolder: Bool) throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(component: UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { chmod(folder.path, 0o700); try? manager.removeItem(at: folder) }
    let target = folder.appending(component: "original")
    let bytes = Data("回収する元の本文".utf8)
    try bytes.write(to: target)
    if !writableFolder { try #require(chmod(folder.path, 0o500) == 0) }
    let handle = try FileHandle(forUpdating: target)
    do {
        try EditorFileBackup.protect(handle, at: target, validate: {}) {
            try handle.write(contentsOf: Data("途中".utf8))
            try handle.close()
            throw POSIXError(.EIO)
        } as Void
        Issue.record("保存の失敗を検出できませんでした")
    } catch EditorFileError.recoveryFailed(let backup) {
        defer { try? manager.removeItem(at: backup) }
        let directory = writableFolder ? folder : manager.temporaryDirectory
        #expect(backup.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path)
        #expect(try Data(contentsOf: backup) == bytes)
        #expect(EditorFileError.recoveryFailed(backup).localizedDescription.contains(backup.path))
    }
}

@Test(arguments: [true, false]) func editorWritesInPlace(hardLink: Bool) throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(component: UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { chmod(folder.path, 0o700); try? manager.removeItem(at: folder) }
    let url = folder.appending(component: "a")
    let alias = hardLink ? folder.appending(component: "b") : url
    try Data("日本語\n".utf8).write(to: url)
    if hardLink { try #require(link(url.path, alias.path) == 0) }
    else { try #require(chmod(folder.path, 0o500) == 0) }
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    let file = try fs.readEditorFile(url)
    var before = stat(), after = stat()
    try #require(stat(url.path, &before) == 0)
    let saved = try fs.saveEditorFile(file, text: "文", force: false)
    try #require(stat(url.path, &after) == 0)
    #expect(before.st_ino == after.st_ino)
    #expect(try Data(contentsOf: alias) == Data("文\n".utf8))
    try Data("外部の編集".utf8).write(to: alias)
    #expect(throws: EditorFileError.self) { try fs.saveEditorFile(saved, text: "競合", force: false) }
    #expect(try Data(contentsOf: url) == Data("外部の編集".utf8))
}

@Test func editorKeepsTheOriginalGroupWhenTheParentGroupChanges() throws {
    let manager = FileManager.default
    // macOS の /private/tmp で作ると wheel を継承する。親だけを利用者のグループへ変更する。
    let folder = URL(fileURLWithPath: "/private/tmp").appending(component: UUID().uuidString)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let url = folder.appending(component: "original"), probe = folder.appending(component: "probe")
    try Data("元".utf8).write(to: url)
    var before = stat(), after = stat()
    try #require(stat(url.path, &before) == 0)
    try #require(chown(folder.path, getuid(), getgid()) == 0)
    try Data().write(to: probe)
    let canReproduceGroup = chown(probe.path, before.st_uid, before.st_gid) == 0
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    _ = try fs.saveEditorFile(fs.readEditorFile(url), text: "更新", force: false)
    try #require(stat(url.path, &after) == 0)
    #expect(after.st_gid == before.st_gid)
    #expect((after.st_ino != before.st_ino) == canReproduceGroup)
    #expect(try Data(contentsOf: url) == Data("更新".utf8))
}
