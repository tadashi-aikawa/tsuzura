import Foundation
import Testing
@testable import TsuzuraCore

@Test func gitViewGraphHeightKeepsBothMinimums() {
    let gap = GitViewSplit.gap
    let graph = GitViewSplit.minimumGraphHeight, upper = GitViewSplit.minimumUpperHeight
    // 既定は240、低いGitビューでは上段と半分ずつ。
    #expect(GitViewSplit().graph(in: 1_000) == 240)
    #expect(GitViewSplit().graph(in: 307) == 150)
    #expect(GitViewSplit(graphHeight: 500).graph(in: 1_000) == 500)
    #expect(GitViewSplit(graphHeight: 10).graph(in: 1_000) == graph)
    #expect(GitViewSplit(graphHeight: 990).graph(in: 1_000) == 1_000 - gap - upper)
    // ちょうど収まる高さでは、どちらも最小になる。
    #expect(GitViewSplit(graphHeight: 500).graph(in: graph + gap + upper) == graph)
    // 両方の最小が収まらない低さでは、最小の比で分けてどちらも0にしない。
    let low = graph + upper + gap - 20
    let split = GitViewSplit(graphHeight: 500).graph(in: low)
    #expect(split > 0 && split < low - gap)
    #expect(GitViewSplit().graph(in: 0) == 0)
}

@Test func gitViewSplitRejectsBrokenValues() {
    #expect(GitViewSplit.validated(320.5) == 320.5)
    for value in [nil, .nan, .infinity, -1, 0, 100_001] as [Double?] { #expect(GitViewSplit.validated(value) == nil) }
}
