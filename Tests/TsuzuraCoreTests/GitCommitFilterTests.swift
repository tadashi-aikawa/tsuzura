import Foundation
import Testing
@testable import TsuzuraCore

// parliamentの commit-graph-filter.spec.ts と同じ場面を確かめる。
@Test func gitCommitFilterMatchesSubjectAuthorAndHashPrefix() {
    let commits = [
        ("abc1234aaaa", "Add parser", "Tadashi"),
        ("de0f567bbbb", "fix: README", "Neo"),
        ("add9999cccc", "docs: 画像を並べる", "迅雷"),
    ].map { GitCommitGraph.Commit(hash: $0.0, parents: [], at: "", author: $0.2, subject: $0.1) }
    func hits(_ query: String) -> [String]? {
        GitCommitFilter.hits(in: commits, query: query).map { hits in commits.map(\.hash).filter(hits.contains) }
    }
    // 語が無ければ絞り込まない。
    #expect(hits("") == nil)
    #expect(hits("  `` ") == nil)
    // 件名と作者は大文字・小文字を区別しない部分一致。語はすべて満たす。
    #expect(hits("ADD") == ["abc1234aaaa"])
    #expect(hits("readme neo") == ["de0f567bbbb"])
    #expect(hits("readme tadashi") == [])
    #expect(hits("画像 迅雷") == ["add9999cccc"])
    // hashは4字以上の前方一致。短い16進の語はhashの頭で当てない。
    #expect(hits("de") == [])
    #expect(hits("add9") == ["add9999cccc"])
    #expect(hits("de0f") == ["de0f567bbbb"])
    // 語の前後のバッククォートは外す。本文は照合しない。
    #expect(hits("`abc1234`") == ["abc1234aaaa"])
    // 重なりは外す前の語で見る(parliamentの parseQuickSearchTerms と同じ)。
    #expect(GitCommitFilter.terms("`a` A b  `a` a") == ["a", "a", "b"])
}

@Test func gitCommitFilterTreatsOnlyHexOfCommitLengthsAsHashes() {
    #expect(GitCommitFilter.hash("ABC1234") == "abc1234")
    #expect(GitCommitFilter.hash(" `abc1234` ") == "abc1234")
    #expect(GitCommitFilter.hash("abc123") == nil)
    #expect(GitCommitFilter.hash(String(repeating: "a", count: 40)) != nil)
    #expect(GitCommitFilter.hash(String(repeating: "a", count: 41)) == nil)
    #expect(GitCommitFilter.hash(String(repeating: "a", count: 64)) != nil)
    #expect(GitCommitFilter.hash("abc1234 fix") == nil)
    #expect(GitCommitFilter.hash("abcdefg") == nil)
}

@Test func gitViewFilterHidesUnmatchedRowsAndMovesAmongHits() {
    let commits = (0..<6).map { i in
        GitCommitGraph.Commit(hash: "c\(i)000000", parents: i == 5 ? [] : ["c\(i + 1)000000"], at: "",
                              author: "", subject: i.isMultiple(of: 2) ? "even \(i)" : "odd \(i)")
    }
    let graph = GitCommitGraph(head: "c0000000", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    var state = GitViewState()
    state.reload(graph)
    #expect(state.selection == .uncommitted && state.visibleRows == state.rows)
    // 絞り込み中は未コミット変更の行も隠す。選んでいた行が隠れても、選択と差分はそのまま。
    let revision = state.revision
    state.setFilter("odd")
    #expect(state.visibleRows == [.commit("c1000000"), .commit("c3000000"), .commit("c5000000")])
    #expect(state.selection == .uncommitted && state.revision == revision)
    // 隠れた行から J は下の当たりへ移る。見えている行だけを巡り、端で止まる。
    state.moveRow(by: 1)
    #expect(state.selection == .commit("c1000000"))
    state.moveRow(by: 1)
    #expect(state.selection == .commit("c3000000"))
    state.moveRow(by: 2)
    #expect(state.selection == .commit("c3000000"))
    state.moveRow(by: -1)
    #expect(state.selection == .commit("c1000000"))
    // 隠れた行から K は上の当たりへ移る。
    state.setFilter("")
    state.moveRow(by: 1)
    #expect(state.selection == .commit("c2000000"))
    state.setFilter("odd")
    state.moveRow(by: -1)
    #expect(state.selection == .commit("c1000000"))
    // 範囲の端も、見えている行だけを動く。
    let anchored = state.toggleRange()
    #expect(anchored)
    state.moveRow(by: 1)
    #expect(state.current == .commit("c3000000") && state.rangeAnchor == "c1000000")
    // グラフを取り直しても語を残し、新しいグラフで照合し直す。
    state.reload(graph, keepingFiles: true)
    #expect(state.filterQuery == "odd" && state.filterHits == ["c1000000", "c3000000", "c5000000"])
}

@Test func gitViewFilterEnterSelectsTheFirstHitOrTheHash() {
    let commits = ["abc1234aaaa", "abc1234bbbb", "fedcba9cccc"].enumerated().map { i, hash in
        GitCommitGraph.Commit(hash: hash, parents: [], at: "", author: "", subject: "commit \(i)")
    }
    let graph = GitCommitGraph(head: "fedcba9cccc", branch: nil, defaultBranch: nil, commits: commits, hasMore: true,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 0)
    var state = GitViewState()
    state.reload(graph)
    func submit(_ query: String) -> GitViewState.FilterSubmit {
        state.setFilter(query)
        return state.submitFilter()
    }
    #expect(submit("") == .none)
    #expect(submit("nothing") == .none)
    #expect(state.selection == .commit("fedcba9cccc"))
    // 当たった先頭の行を選び、範囲の起点を外す。語は残す。
    let anchored = state.toggleRange()
    #expect(anchored)
    #expect(submit("commit") == .selected)
    #expect(state.selection == .commit("abc1234aaaa") && state.rangeAnchor == nil && state.filterQuery == "commit")
    // hashの形の語は、件名に同じ並びがあってもhashとして開き、語を消す。
    #expect(submit("`FEDCBA9`") == .selected)
    #expect(state.selection == .commit("fedcba9cccc") && state.filterQuery == "" && state.filterHits == nil)
    // 読み込んだコミットに無いhashと、複数に当たるhashは選ばない。
    #expect(submit("1234567") == .missingHash("1234567"))
    #expect(state.filterQuery == "1234567")
    #expect(submit("abc1234") == .ambiguousHash("abc1234"))
    #expect(state.selection == .commit("fedcba9cccc"))
    #expect(submit("abc1234b") == .selected)
    #expect(state.selection == .commit("abc1234bbbb"))
    // 7字に満たない16進は語として照合し、hashの頭の当たりの先頭を選ぶ。
    #expect(submit("abc123") == .selected)
    #expect(state.selection == .commit("abc1234aaaa"))
}

@Test func gitViewSeparatesTreeSearchFromTheCommitFilter() {
    var keys = GitViewKeys()
    #expect(keys.interpret(KeyStroke("/")) == .search(.forward))
    #expect(keys.interpret(KeyStroke("?")) == .search(.backward))
    #expect(keys.interpret(KeyStroke("n")) == .repeatSearch(reverse: false))
    #expect(keys.interpret(KeyStroke("n", modifiers: .shift)) == .repeatSearch(reverse: true))
    #expect(keys.interpret(KeyStroke("p")) == .consumed)
    #expect(keys.interpret(KeyStroke("p", modifiers: .shift)) == .push)
    #expect(keys.interpret(KeyStroke("p", modifiers: .shift), isRepeat: true) == .consumed)
    let first = keys.interpret(KeyStroke("f", modifiers: .shift))
    // 長押しの続きでは開き直さない。
    let repeated = keys.interpret(KeyStroke("f", modifiers: .shift), isRepeat: true)
    #expect(first == .filter && repeated == .consumed)
}
