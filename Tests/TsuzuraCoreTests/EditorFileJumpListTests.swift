import Foundation
import Testing
@testable import TsuzuraCore

private let text = "1\n2\n3\n4\n5"

private func editor(_ keys: String = "") -> VimEditor {
    let editor = VimEditor(text)
    for key in keys { editor.key(key) }
    return editor
}

@Test func editorAsksForAnotherFileOnlyAfterItsOwnJumps() {
    let editor = editor("3G5G")
    #expect(editor.jumpSteps(forward: false) == 2)
    #expect(editor.key("\u{0f}") == nil)
    #expect(editor.key("2") == nil && editor.key("\u{0f}") == .travelFile(count: 2, forward: false))
    #expect(editor.row == 2)
    #expect(editor.key("\u{0f}") == nil && editor.row == 0)
    #expect(editor.key("\u{0f}") == .travelFile(count: 1, forward: false))
    #expect(editor.key(" ") == nil && editor.key("o") == .openFolder)
}

@Test func fileJumpCountsTheJumpsInsideEachFile() throws {
    var list = EditorFileJumpList<String>()
    list.leave(.init(file: "a", place: editor("3G5G").departure))
    list.leave(.init(file: "b", place: editor("4G").departure))
    let current = editor()
    func target(_ count: Int, forward: Bool = false) -> (String, Int)? {
        list.target(count: count, forward: forward, current: 0).map { ($0.visit.file, $0.remaining) }
    }
    // bの離れた行、bの1行目、aの離れた行、aの3行目、aの1行目の順に戻る。
    #expect(try #require(target(1)) == ("b", 0) && #require(target(2)) == ("b", 1))
    #expect(try #require(target(3)) == ("a", 0) && #require(target(5)) == ("a", 2))
    #expect(target(6) == nil && target(1, forward: true) == nil)

    let back = try #require(list.target(count: 4, forward: false, current: 0))
    list.travel(to: back, leaving: .init(file: "c", place: current.place))
    let reopened = editor()
    reopened.restore(back.visit.place, travelling: back.remaining, forward: false)
    #expect(reopened.row == 2 && reopened.jumpSteps(forward: false) == 1 && reopened.jumpSteps(forward: true) == 1)
    // 回数を指定して通り過ぎたbへも、1回ずつ戻ったときと同じ順に進み直す。
    let forward = try #require(list.target(count: 2, forward: true, current: 1))
    #expect(forward.visit.file == "b" && forward.remaining == 0)
    let passed = editor()
    passed.restore(forward.visit.place, travelling: 0, forward: true)
    #expect(passed.row == 0 && passed.jumpSteps(forward: true) == 1)
    #expect(list.target(count: 3, forward: true, current: 1)?.remaining == 1)
    #expect(list.target(count: 4, forward: true, current: 1)?.visit.file == "c")
    #expect(list.neighbor(0, forward: true)?.visit.file == "b" && list.neighbor(2, forward: true) == nil)
    #expect(list.target(count: 1, forward: false, current: 0) == nil)

    // 別のファイルを開くと、進む先を捨てる。
    list.leave(.init(file: "a", place: reopened.departure))
    #expect(list.target(count: 1, forward: true, current: 0) == nil)
}

@Test func fileJumpListKeepsTheMostRecentFilesAndDropsMissingOnes() throws {
    var list = EditorFileJumpList<Int>(limit: 2)
    for file in 1...3 { list.leave(.init(file: file, place: editor().place)) }
    let latest = try #require(list.target(count: 1, forward: false, current: 0))
    #expect(latest.visit.file == 3)
    list.drop(latest)
    #expect(list.target(count: 1, forward: false, current: 0)?.visit.file == 2)
    #expect(list.target(count: 2, forward: false, current: 0) == nil)
}

@Test func leavingWithoutJumpsKeepsTheCursor() throws {
    // 端まで戻ってから j で動いた位置を、ジャンプリストの記録で上書きしない。
    let current = editor("3G\u{0f}j")
    try #require(current.row == 1 && current.jumpSteps(forward: false) == 0)
    var list = EditorFileJumpList<String>()
    list.leave(.init(file: "a", place: editor().place))
    list.travel(to: try #require(list.target(count: 1, forward: false, current: 0)),
                leaving: .init(file: "b", place: current.place))
    let returned = editor()
    returned.restore(try #require(list.neighbor(0, forward: true)).visit.place, travelling: 0, forward: true)
    #expect(returned.row == 1)
}

@Test func removedRowsAreNotCounted() throws {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try Data("1\n2\n".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let fs = LocalFileSystem(trashDirectory: { _ in throw CocoaError(.featureUnsupported) },
                             recycle: { _ in throw CocoaError(.featureUnsupported) })
    var list = EditorFileJumpList<String>()
    list.leave(.init(file: "a", place: editor().place))
    list.leave(.init(file: "b", place: editor("3G5G").departure))
    #expect(list.target(count: 3, forward: false, current: 0)?.visit.file == "b")
    try list.fit(#require(list.neighbor(0, forward: false)), to: fs.readEditorFile(url))
    #expect(list.target(count: 2, forward: false, current: 0)?.visit.file == "b")
    #expect(list.target(count: 3, forward: false, current: 0)?.visit.file == "a")
}

@Test func restoringAShorterFileStaysInside() {
    let place = editor("5G").departure
    let short = VimEditor("1\n2")
    short.restore(place, travelling: 0, forward: false)
    #expect(short.row == 1 && short.lineCount == 2)
}

@Suite(.enabled(if: GitWorktree.executable() != nil)) struct SearchRootTests {
    private func git(_ root: URL, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = GitWorktree.executable()
        process.arguments = ["-C", root.path] + arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    @Test func searchRootIsTheInnermostWorktreeListingTheFile() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        defer { try? manager.removeItem(at: base) }
        let root = base.appending(component: "root", directoryHint: .isDirectory)
        let nested = root.appending(path: "vendor/nested", directoryHint: .isDirectory)
        for folder in ["root/src", "root/build", "root/vendor/nested/lib"] {
            try manager.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
        }
        try git(root, "init", "-q")
        try git(nested, "init", "-q")
        try Data("build/\n".utf8).write(to: root.appending(component: ".gitignore"))
        for path in ["root/src/:(top)*.txt", "root/build/ignored.txt", "root/build/tracked.txt",
                     "root/vendor/nested/lib/inner.txt", "outside.txt"] {
            try Data("x".utf8).write(to: base.appending(path: path))
        }
        try git(root, "add", "-f", "build/tracked.txt")
        let link = base.appending(component: "link", directoryHint: .isDirectory)
        try manager.createSymbolicLink(at: link, withDestinationURL: root)

        func found(_ path: String) async -> String? {
            await GitWorktree.searchRoot(for: base.appending(path: path), timeLimit: .seconds(10))?.path
        }
        #expect(await found("root/src/:(top)*.txt") == root.path)
        #expect(await found("root/build/ignored.txt") == nil)
        #expect(await found("root/build/tracked.txt") == root.path)
        #expect(await found("root/vendor/nested/lib/inner.txt") == nested.path)
        #expect(await found("outside.txt") == nil)
        #expect(await found("link/src/:(top)*.txt") == link.path)
    }
}
