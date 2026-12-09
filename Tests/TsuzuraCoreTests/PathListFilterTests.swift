import Foundation
import Testing
@testable import TsuzuraCore

@Test func fuzzyPathsFollowBothContiguousTiersAndRankByFewestChunks() throws {
    let home = "/Users/x"
    let scripts = home + "/git/toki/scripts/android"
    let sandbox = home + "/git/github.com/foo/git-sandbox"
    let otherSandbox = home + "/git-hoge-sandbox"
    let name = home + "/work/gitsand.txt"
    let ancestor = home + "/gitsand/readme.txt"
    let paths = [scripts, sandbox, otherSandbox, ancestor, name, home + "/sand-git"]
    let candidates = PathListFilter("GITSAND").candidates(in: paths.map { ($0, nil) }, home: home)

    #expect(candidates.map(\.path) == [name, ancestor, sandbox, otherSandbox, scripts])
    try #require(candidates.count == 5)
    #expect(candidates[2].displayPath == "~/git/github.com/foo/git-sandbox")
    #expect(candidates[2].matches == [NSRange(location: 21, length: 3), NSRange(location: 25, length: 4)])
    #expect(highlights(in: candidates[4]) == ["git", "s", "and"])
}

@Test(arguments: [
    ("abc", "a-bc/a-b-c", [NSRange(location: 0, length: 1), NSRange(location: 2, length: 2)]),
    ("abc", "a-bc/a-bc", [NSRange(location: 5, length: 1), NSRange(location: 7, length: 2)]),
    ("abc", "ab/ab/c", [NSRange(location: 3, length: 2), NSRange(location: 6, length: 1)]),
    ("ab cd", "a-b/c-d/a-b/other", [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1),
                                   NSRange(location: 4, length: 1), NSRange(location: 6, length: 1)]),
    ("gi tsand", "git-sand", [NSRange(location: 0, length: 3), NSRange(location: 4, length: 4)]),
    ("ab cd", "ab-x/abc-d", [NSRange(location: 5, length: 3), NSRange(location: 9, length: 1)]),
    ("xy ab cd", "x-y/ab/q/abc-d", [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1),
                                    NSRange(location: 9, length: 3), NSRange(location: 13, length: 1)]),
    ("xy ab", "x-yab/ab", [NSRange(location: 0, length: 1), NSRange(location: 2, length: 3)]),
])
func fuzzyAssignmentsKeepWordsInOrderAndUseTheFewestLatestChunks(query: String, path: String, ranges: [NSRange]) throws {
    let candidate = try #require(PathListFilter(query).candidates(in: [(path, nil)]).first)
    #expect(candidate.displayPath == path)
    #expect(candidate.matches == ranges)
}

@Test func fuzzyPathRankingUsesTheOptimalAssignmentAcrossWords() {
    let paths = ["a-b/cd", "ab-x/abc-d"]
    let candidates = PathListFilter("ab cd").candidates(in: paths.map { ($0, nil) })
    #expect(candidates.map(\.path) == Array(paths.reversed()))
    #expect(candidates.map { $0.matches.count } == [2, 3])
}

@Test func asciiFuzzyPrefilterPreservesUnicodeCharactersThatFoldToASCII() throws {
    let path = "資料/K-ſ"
    let candidate = try #require(PathListFilter("KS").candidates(in: [(path, nil)]).first)
    #expect(highlights(in: candidate) == ["K", "ſ"])
}

@Test func fuzzyPathsPreferContiguousMatchesForIndividualWords() throws {
    let path = "a-b/ab/c-d"
    let result = try #require(PathListFilter("ab cd").candidates(in: [(path, nil)]).first)
    #expect(highlights(in: result) == ["ab", "c", "d"])
    #expect(PathListFilter("ab cd").candidates(in: [("a-b/cd/ab", nil)]).isEmpty)
    #expect(PathListFilter("cd ab").candidates(in: [("ab/c-d", nil)]).isEmpty)
}

@Test func fuzzyPathsMatchCanonicalCharactersAndReturnDisplayedUTF16Ranges() throws {
    let display = "~/📁/カ\u{3099}-イ-ト\u{3099}.txt"
    let candidate = try #require(PathListFilter("ガイド").candidates(
        in: [("/Users/x" + display.dropFirst(), nil)], home: "/Users/x"
    ).first)
    #expect(candidate.displayPath == display)
    #expect(candidate.matches == [
        NSRange(location: 5, length: 2), NSRange(location: 8, length: 1), NSRange(location: 10, length: 2),
    ])
    #expect(highlights(in: candidate) == ["ガ", "イ", "ド"])
}

@Test func fuzzyPathLimitKeepsContiguousTiersAndTheBestFuzzyMatches() {
    let weak = (0..<60).map { "a-b-c/item-\($0)" }
    let better = ["ab-c/other", "a-bc/other"]
    let ancestors = (0..<20).map { "abc/folder-\($0)" }
    let names = (0..<27).map { "name/abc-\($0)" }
    let paths = weak + better + ancestors + names
    let candidates = PathListFilter("abc").candidates(in: paths.map { ($0, nil) })
    #expect(candidates.map(\.path) == names + ancestors + better + [weak[0]])
}

private func highlights(in candidate: PathCandidate) -> [String] {
    candidate.matches.map { (candidate.displayPath as NSString).substring(with: $0) }
}
