import Foundation
import Testing
@testable import TsuzuraCore

@Test(arguments: [(3_600, 4.0), (3_601, 2.0), (86_400, 2.0), (86_401, 0.5), (604_800, 0.5), (604_801, 0.25)])
func visitScoreChangesAtTheSpecifiedBoundaries(age: Int, coefficient: Double) {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var folders = VisitedFolders()
    let lastOpened = now.addingTimeInterval(-Double(age))
    for _ in 0..<3 { folders.record("/folder", at: lastOpened) }
    #expect(folders.entries.first?.score(at: now) == 3 * coefficient)
}

@Test func visitedCandidatesRankByScoreAndExcludeCurrentFolder() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var folders = VisitedFolders()
    for _ in 0..<20 { folders.record("/home/frequent", at: now.addingTimeInterval(-700_000)) }
    folders.record("/home", at: now)
    folders.record("/home/current", at: now)
    folders.record("/home/new", at: now.addingTimeInterval(-2))
    folders.record("/home-other/old", at: now.addingTimeInterval(-7_000))
    let candidates = folders.candidates(matching: "", excluding: "/home/current", home: "/home", at: now)
    #expect(candidates.map(\.displayPath) == ["~/frequent", "~", "~/new", "/home-other/old"])
}

@Test func visitedCandidatesMatchOrderedWordsInTheNameAndAlongThePath() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var folders = VisitedFolders()
    let shared = "/home/work/owlery/shared"
    let guide = "/home/work/owlery/" + "ガイド".decomposedStringWithCanonicalMapping
    for path in [shared, shared + "/tasks", "/home/shared/owlery", guide] { folders.record(path, at: now) }
    func matching(_ query: String) -> [String] {
        folders.candidates(matching: query, excluding: "/current", home: "/home", at: now).map(\.path)
    }
    #expect(matching(" OWL  sh\t") == [shared, shared + "/tasks"])
    #expect(matching("owl tasks") == [shared + "/tasks"])
    #expect(matching("owlery/sh") == [shared, shared + "/tasks"])
    #expect(matching("owlery/shared/") == [shared + "/tasks"])
    #expect(matching("sh owl") == ["/home/shared/owlery"])
    #expect(matching("owl ガイ") == [guide])
    #expect(matching("owl ガイド".decomposedStringWithCanonicalMapping) == [guide])
    #expect(matching("owl sh missing").isEmpty)
}

@Test func visitedCandidatesKeepScoreOrderWithinEachMatchPriority() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let home = "/home"
    let nameMatches = ["/home/Projects/workspace", "/home/work"]
    let ancestorMatches = ["/Volumes/Work/notes", "/home/Work/notes"]
    var folders = VisitedFolders()
    for _ in 0..<5 { folders.record(ancestorMatches[0], at: now.addingTimeInterval(-7_000)) }
    for _ in 0..<4 { folders.record(ancestorMatches[1], at: now.addingTimeInterval(-7_000)) }
    for _ in 0..<3 { folders.record(nameMatches[0], at: now.addingTimeInterval(-7_000)) }
    folders.record(nameMatches[1], at: now)

    let candidates = folders.candidates(matching: "work", excluding: "/current", home: home, at: now)
    #expect(candidates.map(\.path) == nameMatches + ancestorMatches)
    #expect(candidates.map(\.matches) == [
        [NSRange(location: 11, length: 4)],
        [NSRange(location: 2, length: 4)],
        [NSRange(location: 9, length: 4)],
        [NSRange(location: 2, length: 4)],
    ])
}

@Test func visitedRootsPrecedeHigherScoresBeforeTheDisplayLimit() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var folders = VisitedFolders()
    for i in 0..<55 { folders.record("/home/folder-\(i)", at: now) }
    folders.record("/home/current", at: now)
    folders.record("/home/repo", at: now.addingTimeInterval(-700_000))
    folders.record("/home/worktree", at: now.addingTimeInterval(-7_000))
    let roots = Set(["/home/repo", "/home/worktree", "/home/current"].map { Data($0.utf8) })
    let results = folders.candidates(matching: "", excluding: "/home/current", home: "/home", at: now, gitRoots: roots)
    #expect(results.count == 50)
    #expect(results.filter(\.isGitRoot).map(\.displayPath) == ["~/worktree", "~/repo"])
    #expect(results.prefix(3).map(\.displayPath) == ["~/worktree", "~/repo", "~/folder-0"])
}

@Test func visitedRootsRespectMatchQualityAndPathBytes() {
    let now = Date()
    var folders = VisitedFolders()
    let paths = ["/home/abc", "/home/abc/repo", "/home/a-bc", "/home/ab-c", "/home/a-b-c"]
    let roots = Set([paths[1], paths[3], paths[4], "/home/ガ"].map { Data($0.utf8) })
    for path in paths.reversed() { folders.record(path, at: now) }
    folders.record("/home/カ\u{3099}", at: now)
    let results = folders.candidates(matching: "abc", excluding: "/", home: "/home", at: now, gitRoots: roots)
    #expect(results.map(\.path) == [paths[0], paths[1], paths[3], paths[2], paths[4]])
    let kana = folders.candidates(matching: "ガ", excluding: "/", home: "/home", at: now, gitRoots: roots)
    #expect(kana.first?.isGitRoot == false)
}

@Test func pathMatchesUseTheDisplayedPathAfterAbbreviatingHome() throws {
    let home = "/Users/テスト"
    let path = home + "/src/app/src"
    func ranges(_ query: String) throws -> [NSRange] {
        let candidate = try #require(PathListFilter(query)
            .candidates(in: [(path, nil)], home: home).first)
        #expect(candidate.displayPath == "~/src/app/src")
        return candidate.matches
    }
    #expect(try ranges("src") == [NSRange(location: 10, length: 3)])
    #expect(try ranges("SRC src") == [NSRange(location: 2, length: 3), NSRange(location: 10, length: 3)])
    #expect(try ranges("~/src src") == [NSRange(location: 0, length: 5), NSRange(location: 10, length: 3)])
    #expect(try ranges("~ src app") == [
        NSRange(location: 0, length: 1), NSRange(location: 2, length: 3), NSRange(location: 6, length: 3),
    ])
    #expect(PathListFilter("テスト").candidates(in: [(path, nil)], home: home).isEmpty)
    let decomposed = "ガイド".decomposedStringWithCanonicalMapping
    let guide = try #require(PathListFilter("ガイ")
        .candidates(in: [(home + "/" + decomposed, nil)], home: home).first)
    #expect((guide.displayPath as NSString).substring(with: try #require(guide.matches.first)) == "ガイ")
}

@Test func visitedHistoryKeeps500HighestScoringFoldersAndShowsAtMost50() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var folders = VisitedFolders()
    folders.record("/pruned", at: now.addingTimeInterval(-700_000))
    for _ in 0..<20 { folders.record("/frequent", at: now.addingTimeInterval(-700_000)) }
    for number in 0..<499 { folders.record("/recent/\(number)", at: now) }
    #expect(folders.entries.count == 500)
    #expect(!folders.entries.contains { $0.path == "/pruned" })
    let candidates = folders.candidates(matching: "", excluding: "/current", home: "/home", at: now)
    #expect(candidates.count == 50)
    #expect(candidates.first?.path == "/frequent")
}

@Test func visitedHistoryKeepsNewestVisitEvenWhenEveryOtherFolderScoresHigher() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var folders = VisitedFolders()
    for number in 0..<500 {
        for _ in 0..<(number == 0 ? 2 : 3) { folders.record("/prior/\(number)", at: now) }
    }
    folders.record("/new", at: now)
    #expect(folders.entries.count == 500)
    #expect(folders.entries.first { $0.path == "/new" }?.count == 1)
    #expect(!folders.entries.contains { $0.path == "/prior/0" })
}

@Test func successfulReloadRecordsFolderAfterItsInitialReadFails() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let folder = root.appending(component: "later", directoryHint: .isDirectory)
        var pane = PaneState(directory: folder, fileSystem: fileSystem)
        let first = pane.beginReload()
        let failed = try #require(first?.load())
        try #require(failed.error != nil)
        pane.apply(failed)
        let failedVisit = pane.takeVisitedPath()
        #expect(failedVisit == nil)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let retry = pane.beginReload()
        let successful = try #require(retry?.load())
        try #require(successful.error == nil)
        pane.apply(successful)
        let successfulVisit = pane.takeVisitedPath()
        #expect(successfulVisit == folder.path)
    }
}

@Test func paneRecordsAcceptedSuccessfulVisitsOnceAndSkipsReloadsAndFailures() async throws {
    try await withWorkspace { root, fileSystem, _ in
        let child = root.appending(component: "child", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        var pane = PaneState(directory: root, fileSystem: fileSystem)
        let initialRequest = pane.beginReload()
        let initial = try #require(initialRequest)
        let initialAccepted = pane.apply(initial.load())
        #expect(initialAccepted)
        let startupVisit = pane.takeVisitedPath()
        #expect(startupVisit == root.path)
        let refreshRequest = pane.beginReload()
        let refresh = try #require(refreshRequest)
        let refreshAccepted = pane.apply(refresh.load())
        #expect(refreshAccepted)
        let refreshVisit = pane.takeVisitedPath()
        #expect(refreshVisit == nil)
        let sameFolder = pane.navigate(to: PathDestination.directory(root))
        let sameFolderAccepted = pane.apply(sameFolder.load())
        #expect(sameFolderAccepted)
        let sameFolderVisit = pane.takeVisitedPath()
        #expect(sameFolderVisit == nil)

        let absent = root.appending(component: "missing", directoryHint: .isDirectory)
        let stale = pane.navigate(to: PathDestination.directory(child))
        let failed = pane.navigate(to: PathDestination.directory(absent))
        let staleAccepted = pane.apply(stale.load())
        #expect(!staleAccepted)
        let failureAccepted = pane.apply(failed.load())
        #expect(failureAccepted)
        let failedVisit = pane.takeVisitedPath()
        #expect(failedVisit == nil)
        let next = pane.navigate(to: PathDestination.directory(child))
        let nextAccepted = pane.apply(next.load())
        #expect(nextAccepted)
        let childVisit = pane.takeVisitedPath()
        #expect(childVisit == child.path)
    }
}
