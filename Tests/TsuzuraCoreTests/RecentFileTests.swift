import Foundation
import Testing
@testable import TsuzuraCore

@Test func recentFilesExcludeOrdinaryFoldersLibraryHiddenPathsAndOldItems() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let cutoff = RecentFile.cutoff(at: now)
    let home = "/home"
    let files = [
        RecentFile(path: "/home/Library/cache", modificationDate: now, kind: .file),
        RecentFile(path: "/home/Work/.scratch/name.md", modificationDate: now, kind: .file),
        RecentFile(path: "/home/Work/.env", modificationDate: now, kind: .file),
        RecentFile(path: "/home/.\u{301}hidden/note", modificationDate: now, kind: .file),
        RecentFile(path: "/home/Work", modificationDate: now, kind: .folder),
        RecentFile(path: "/home-other/note.md", modificationDate: now, kind: .file),
        RecentFile(path: "/home/old", modificationDate: cutoff.addingTimeInterval(-1), kind: .file),
        RecentFile(path: "/home/Work/Library/notes", modificationDate: now, kind: .file),
        RecentFile(path: "/home/Example.app", modificationDate: now, kind: .package),
        RecentFile(path: "/home/boundary.txt", modificationDate: cutoff, kind: .file),
    ]
    let results = RecentFile.searchResults(files, in: home, since: cutoff)
    #expect(results.map(\.path) == ["/home/Example.app", "/home/Work/Library/notes", "/home/boundary.txt"])
}

@Test func recentFilesSortAndLimitBeforeFilteringAndDisplayAtMost50() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let files = (0..<230).map {
        RecentFile(path: "/home/Work/\($0).txt", modificationDate: now.addingTimeInterval(Double($0)), kind: .file)
    }
    let results = RecentFile.searchResults(files, in: "/home", since: RecentFile.cutoff(at: now))
    #expect(results.map(\.path) == (30..<230).reversed().map { "/home/Work/\($0).txt" })
    #expect(RecentFile.candidates(matching: "work txt", in: results, home: "/home").count == 50)
    #expect(RecentFile.candidates(matching: "work 0.txt", in: results, home: "/home").allSatisfy { $0.path != "/home/Work/0.txt" })
}

@Test func recentFileReadingStopsAt200EligibleItemsInALargeResultSet() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    var inspected = 0
    let entries = (0..<10_500).lazy.map { index in
        inspected += 1
        let folder = index < 320 ? "Library" : "Work"
        return RecentFile(path: "/home/\(folder)/\(index).txt", modificationDate: now, kind: .file)
    }
    let files = RecentFile.firstEligible(entries, in: "/home", since: RecentFile.cutoff(at: now))
    #expect(files.count == 200)
    #expect(inspected == 520)
    #expect(files.last?.path == "/home/Work/519.txt")
}

@Test func recentFilesUseTheSameOrderedAndCanonicalPathMatchingAsVisitedFolders() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let nfd = "ガイド".decomposedStringWithCanonicalMapping
    let guide = "/home/Work/Projects/\(nfd).md"
    let parentGuide = "/home/Work/ガイド/Other.txt"
    let files = [parentGuide, guide, "/home/Projects/Work/Note.md"].map {
        RecentFile(path: $0, modificationDate: now, kind: .file)
    }
    #expect(RecentFile.candidates(matching: " WORK  pro ガイ", in: files, home: "/home").map(\.path) == [guide])
    #expect(RecentFile.candidates(matching: "pro work note", in: files, home: "/home").map(\.path) == ["/home/Projects/Work/Note.md"])
    #expect(RecentFile.candidates(matching: "pro Work ガイ", in: files, home: "/home").isEmpty)
    let candidates = RecentFile.candidates(matching: "ガイド", in: files, home: "/home")
    #expect(candidates.map(\.path) == [guide, parentGuide])
    #expect(candidates.last?.displayPath == "~/Work/ガイド/Other.txt")
    #expect(candidates.last?.matches == [NSRange(location: 7, length: 3)])
    let fuzzy = RecentFile.candidates(matching: "work pro ガド", in: files, home: "/home")
    #expect(fuzzy.map(\.path) == [guide])
    #expect(fuzzy.first?.matches == [
        NSRange(location: 2, length: 4), NSRange(location: 7, length: 3),
        NSRange(location: 16, length: 2), NSRange(location: 19, length: 2),
    ])
}

@Test(arguments: [48, 52])
func recentFilesApplyTheDisplayLimitAfterPrioritizingNameMatches(nameCount: Int) {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let home = "/home"
    let ancestorMatches = (0..<52).map { "/home/Work/\($0).txt" }
    let nameMatches = (0..<nameCount).map { "/home/Projects/work-\($0).txt" }
    let files = (ancestorMatches + nameMatches).enumerated().map { index, path in
        RecentFile(path: path, modificationDate: now.addingTimeInterval(-Double(index)), kind: .file)
    }
    let results = RecentFile.searchResults(Array(files.reversed()), in: home, since: RecentFile.cutoff(at: now))
    let candidates = RecentFile.candidates(matching: "work", in: results, home: home)
    #expect(candidates.map(\.path) == Array((nameMatches + ancestorMatches).prefix(50)))
    let emptyQuery = RecentFile.candidates(matching: " \t", in: results, home: home)
    #expect(emptyQuery.map(\.path) == Array(ancestorMatches.prefix(50)))
}

@Test func recentFilesCanStartDuringAReadWithoutQueueingCursorCommands() async throws {
    try await withWorkspace { root, fileSystem, _ in
        var pane = PaneState(directory: root, fileSystem: fileSystem)
        let pending = pane.beginReload()
        let request = try #require(pending)
        let recent = KeyStroke("e")
        let recentKey = pane.interpret(recent)
        #expect(recentKey == .command(.recentFiles))
        #expect(PaneKeys.interpret(recent, after: [], mode: .textEntry) == .unhandled)
        let effect = pane.handle(.recentFiles)
        guard case .recentFiles = effect else {
            Issue.record("読み込み中に e で最近更新されたファイルの絞り込みが始まらなかった")
            return
        }

        let g = KeyStroke("g")
        _ = pane.interpret(g)
        #expect(pane.pendingKeys.isEmpty)
        pane.apply(request.load())
        let afterRead = pane.interpret(g)
        #expect(afterRead == .pending([g]))
    }
}
