import Foundation
import Testing
@testable import TsuzuraCore

private let directory = URL(filePath: "/current", directoryHint: .isDirectory)
private let home = URL(filePath: "/home", directoryHint: .isDirectory)

@Test(arguments: [
    ("日本語/空 白", "/current/日本語/空 白", "/current/日本語", "日本語/", "空 白"),
    ("~/日本語", "/home/日本語", "/home", "~/", "日本語"),
    ("~/", "/home", "/home", "~/", ""),
    ("~", "/home", "/home", "~/", ""),
    ("/", "/", "/", "/", ""),
    ("/空 白/", "/空 白", "/空 白", "/空 白/", ""),
    ("/\u{301} Accent", "/\u{301} Accent", "/", "/", "\u{301} Accent"),
    ("途中", "/current/途中", "/current", "", "途中"),
    ("./foo/../途中", "/current/途中", "/current", "./foo/../", "途中"),
    ("~other", "/current/~other", "/current", "", "~other"),
])
func pathInputResolvesPathAndSeparatesCompletionQuery(
    text: String, destination: String, parent: String, prefix: String, fragment: String
) {
    let input = PathInput(text, directory: directory, home: home)
    #expect(input.url.path == destination)
    let query = input.completionQuery
    #expect(query.parent.path == parent)
    #expect(query.prefix == prefix)
    #expect(query.fragment == fragment)
}

@Test func relativePathFromRootUsesOneLeadingSlash() {
    let root = URL(filePath: "/", directoryHint: .isDirectory)
    let input = PathInput("folder/child", directory: root, home: root)
    #expect(input.url.path == "/folder/child")
    #expect(input.completionQuery.parent.path == "/folder")
}

private struct CompletionFileSystem: DirectoryReading {
    let names: [String]
    var files: [String] = []

    func isMissingDirectory(_ url: URL) -> Bool { url != directory }

    func contents(of parent: URL, showsHiddenFiles: Bool) throws -> [FileEntry] {
        guard !isMissingDirectory(parent) else { throw CocoaError(.fileNoSuchFile) }
        return names.map { FileEntry(url: parent.appending(component: $0, directoryHint: .isDirectory),
                                     isDirectory: true, values: nil) }
            + files.map { FileEntry(url: parent.appending(component: $0, directoryHint: .notDirectory),
                                    isDirectory: false, values: nil) }
    }
}

@Test func pathCandidatesPutPrefixesBeforeCanonicalCaseInsensitiveSubstringMatches() async {
    let decomposed = "ガイド 2".decomposedStringWithCanonicalMapping
    let substring = "旧 ガイド 2".decomposedStringWithCanonicalMapping
    let fileSystem = CompletionFileSystem(
        names: ["ガイド 10", "日本語", ".ガイド", ".旧 ガイド 3", decomposed, substring, "My Folder",
                "Archive MY Folder 10", ".Archive My Hidden", "Archive My Folder 2"],
        files: ["ガイド 1.txt", "My File"]
    )
    let guide = PathInput("ガイド ", directory: directory, home: home).completionQuery
    let folders = await guide.folders(in: fileSystem)
    let guides = guide.completions(from: folders)
    #expect(guides.names == [decomposed, "ガイド 10", substring])
    #expect(guides.names.first?.utf8.elementsEqual(decomposed.utf8) == true)
    #expect(guides.names.last?.utf8.elementsEqual(substring.utf8) == true)
    let hidden = PathInput(".ガ", directory: directory, home: home).completionQuery
    #expect(hidden.completions(from: folders).names == [".ガイド"])
    let english = PathInput("my ", directory: directory, home: home).completionQuery
    #expect(english.completions(from: folders).names == ["My Folder", "Archive My Folder 2", "Archive MY Folder 10"])
    let all = PathInput("/current/", directory: directory, home: home).completionQuery
    #expect(all.completions(from: folders).names == folders.filter { !$0.hasPrefix(".") })
    let missing = PathInput("存在しない/ガ", directory: directory, home: home).completionQuery
    #expect(await missing.folders(in: fileSystem).isEmpty)
}

@Test(arguments: [48, 75]) func pathCandidatesAreLimitedAfterRankingAndSorting(prefixCount: Int) async {
    let prefixes = (1...prefixCount).map { "folder \($0)" }
    let substrings = (1...10).map { "Archive Folder \($0)" }
    let query = PathInput("folder ", directory: directory, home: home).completionQuery
    let folders = await query.folders(in: CompletionFileSystem(names: Array((prefixes + substrings).reversed())))
    let completions = query.completions(from: folders)
    #expect(completions.names == Array((prefixes + substrings).prefix(50)))
}

@Test func pathTabCompletesSingleCandidateCommonPrefixOrSelectedRow() async {
    let fileSystem = CompletionFileSystem(names: ["ガイド 2", "ガイド 10".decomposedStringWithCanonicalMapping, ".ゴミ",
                                                  "旧 ガイド 21", "Archive Inventory", "Zulu Inventory"])
    let folders = await PathInput("", directory: directory, home: home).completionQuery.folders(in: fileSystem)
    func tab(_ text: String, selectedRow: Int? = nil) -> PathCompletions.Tab? {
        PathInput(text, directory: directory, home: home).completionQuery.completions(from: folders).tab(selectedRow: selectedRow)
    }
    #expect(tab("/current/ガ") == .replace("/current/ガイド "))
    #expect(tab("ガイド ".decomposedStringWithCanonicalMapping) == .selectFirst)
    #expect(tab("/current/ガイド ", selectedRow: 1) == .replace("/current/ガイド 10/"))
    #expect(tab("ガイド 2") == .replace("ガイド 2/"))
    #expect(tab("/current/.ゴ") == .replace("/current/.ゴミ/"))
    #expect(tab("/current/ventory") == .replace("/current/Archive Inventory/"))
    #expect(tab("/current/ventory", selectedRow: 1) == .replace("/current/Zulu Inventory/"))
    #expect(tab("ない") == nil)
}

@Test func pathDestinationClassifiesFoldersFilesAndMissingItems() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let folder = root.appending(component: "空 白", directoryHint: .isDirectory)
        let file = folder.appending(component: "ガイド.txt", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: file)
        let folderPath = PathInput("空 白/", directory: root, home: root)
        let filePath = PathInput("~/空 白/ガイド.txt", directory: root, home: root)
        let missingPath = PathInput("空 白/ない", directory: root, home: root)
        if case .directory(let url) = await folderPath.destination(in: fileSystem) {
            #expect(url.path == folder.path)
        } else {
            Issue.record("フォルダに移動できない")
        }
        if case .file(let url) = await filePath.destination(in: fileSystem) {
            #expect(url.path == file.path)
        } else {
            Issue.record("ファイルの親フォルダに移動できない")
        }
        #expect(await missingPath.destination(in: fileSystem) == nil)
        let fileWithSlash = PathInput("空 白/ガイド.txt/", directory: root, home: root)
        #expect(await fileWithSlash.destination(in: fileSystem) == nil)
    }
}

@Test func pathDestinationKeepsPrivatePrefixAndLinkNameWhenCollapsingDotComponents() async throws {
    let manager = FileManager.default
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let alpine = root.appending(component: "Alpine", directoryHint: .isDirectory)
    let other = root.appending(path: "other/nested", directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    try manager.createDirectory(at: alpine, withIntermediateDirectories: false)
    try manager.createDirectory(at: other, withIntermediateDirectories: true)
    let link = root.appending(component: "Linked", directoryHint: .notDirectory)
    try manager.createSymbolicLink(at: link, withDestinationURL: other)
    let file = root.appending(component: "a.txt", directoryHint: .notDirectory)
    try Data().write(to: file)
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    for (text, base) in [(".././a.txt", alpine), ("Linked/../a.txt", root)] {
        let input = PathInput(text, directory: base, home: root)
        guard case .file(let url) = await input.destination(in: fs) else {
            Issue.record("親フォルダのファイルに移動できない")
            continue
        }
        #expect(url.path == file.path)
        #expect(url.path.hasPrefix("/private/tmp/"))
    }
    let linkInput = PathInput("Linked/", directory: root, home: root)
    guard case .directory(let linkDestination) = await linkInput.destination(in: fs) else {
        Issue.record("フォルダへのシンボリックリンクを開けない")
        return
    }
    #expect(linkDestination.path == link.path)
}

@Test func pathDestinationUsesActualSpellingOfEveryComponent() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let folder = root.appending(path: "Fixture/SubFolder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(component: "Sample.txt", directoryHint: .notDirectory)
        try Data().write(to: file)
        let input = PathInput("fixture/subfolder/sample.txt", directory: root, home: root)
        let caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames == true
        if caseSensitive {
            #expect(await input.destination(in: fileSystem) == nil)
        } else if case .file(let destination) = await input.destination(in: fileSystem) {
            #expect(destination.path == file.path)
        } else {
            Issue.record("大文字小文字が異なるパスを解決できない")
        }
    }
}

@Test func pathNamesPreferExactBytesToCaseAndCanonicalMatches() {
    let name = "ガイド"
    let decomposed = name.decomposedStringWithCanonicalMapping
    let directories = ["/": ["data", "Data"], "/Data": [decomposed, name]]
    let spelling = pathUsingDirectoryNames("/Data/" + name) { directories[$0] ?? [] }
    #expect(spelling.utf8.elementsEqual(("/Data/" + name).utf8))
}

@Test func pathNamesUseListedMountPointInsteadOfVolumeName() throws {
    let directories = ["/": ["Volumes"], "/Volumes": ["USB", "USB 1"], "/Volumes/USB 1": ["Backup"]]
    var visited: [String] = []
    let spelling = pathUsingDirectoryNames("/volumes/usb 1/backup") { directory in
        visited.append(directory)
        return try #require(directories[directory])
    }
    #expect(spelling == "/Volumes/USB 1/Backup")
    #expect(visited == ["/", "/Volumes", "/Volumes/USB 1"])
}

@Test func pathNamesKeepInputSpellingWhenParentCannotBeListed() {
    let spelling = pathUsingDirectoryNames("/one/Two") { directory in
        if directory == "/" { return ["One"] }
        throw POSIXError(.EACCES)
    }
    #expect(spelling == "/One/Two")
}

@Test func pathDestinationKeepsBrokenLinksAndRejectsSymbolicLinkLoops() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let manager = FileManager.default
        let broken = root.appending(component: "Broken", directoryHint: .notDirectory)
        try manager.createSymbolicLink(at: broken, withDestinationURL: root.appending(component: "missing"))
        let brokenInput = PathInput("Broken", directory: root, home: root)
        guard case .file(let url) = await brokenInput.destination(in: fileSystem) else {
            Issue.record("リンク先のないシンボリックリンクを選べない")
            return
        }
        #expect(url.path == broken.path)
        let loop = root.appending(component: "Loop", directoryHint: .notDirectory)
        try manager.createSymbolicLink(at: loop, withDestinationURL: loop)
        let loopInput = PathInput("Loop", directory: root, home: root)
        #expect(await loopInput.destination(in: fileSystem) == nil)
    }
}

@Test func pathDestinationPreservesLocationWhenParentSearchIsDenied() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let manager = FileManager.default
        let parent = root.appending(component: "NoSearch", directoryHint: .isDirectory)
        let child = parent.appending(component: "child", directoryHint: .isDirectory)
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: parent.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        let input = PathInput("NoSearch/child", directory: root, home: root)
        guard case .directory(let destination) = await input.destination(in: fileSystem) else {
            Issue.record("アクセスを拒否された場所に移動できない")
            return
        }
        #expect(destination.path == child.path)
    }
}
