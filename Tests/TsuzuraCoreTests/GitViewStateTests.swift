import Foundation
import Testing
@testable import TsuzuraCore

@Test func gitDiffContentKeepsNormalizationChangesAndEmptySides() {
    #expect(GitDiffContent.text(old: nil, new: "が") != .text(old: nil, new: "か\u{3099}"))
    #expect(GitDiffContent.text(old: "", new: nil) != .text(old: nil, new: ""))
}

// parliament の diff-view.spec.ts の本文の見積もりと同じ場面を確かめる。
@Test func gitDiffContentMarksSlowBodiesByLinesAndCharacters() {
    func file(_ additions: Int?, _ deletions: Int) -> GitDiffFile {
        GitDiffFile(path: "a.md", oldPath: nil, rawPath: Data("a.md".utf8), status: .modified, additions: additions,
                    deletions: deletions, binary: false, oldBlob: nil, newBlob: nil, workingCopy: false)
    }
    let small = GitDiffContent.text(old: "a", new: "b")
    // 増減の合計で段階を分け、上限ちょうどはまだ待たずに描く。
    #expect(!small.isSlow(for: file(500, 500)))
    #expect(small.isSlow(for: file(501, 500)))
    #expect(small.isSlow(for: file(2500, 2500)))
    // 1行だけ変えた巨大なファイルを字数で拾う。片側だけなら上限に届かない。
    let big = String(repeating: "x", count: 130 * 1024)
    #expect(GitDiffContent.text(old: big, new: big).isSlow(for: file(1, 1)))
    #expect(!GitDiffContent.text(old: big, new: nil).isSlow(for: file(1, 1)))
    // 字数は UTF-16 で数える。BMP外の文字は2つと数える(JavaScript の length と同じ)。
    let emoji = String(repeating: "🦉", count: 128 * 1024)
    #expect(!GitDiffContent.text(old: nil, new: emoji).isSlow(for: file(1, 0)))
    #expect(GitDiffContent.text(old: nil, new: emoji + "🦉").isSlow(for: file(1, 0)))
    // 本文を持たないものは増減によらず待たない。未追跡は新しい本文の行数で数える。
    #expect(!GitDiffContent.tooLarge.isSlow(for: file(9000, 9000)))
    let lines = String(repeating: "a\n", count: 1001)
    #expect(GitDiffContent.text(old: nil, new: lines).isSlow(for: file(nil, 0)))
    #expect(!GitDiffContent.text(old: nil, new: String(lines.dropFirst(2))).isSlow(for: file(nil, 0)))
}

@Test func gitDiffContentBlocksMarkdownRenderByLineLengthAndLines() {
    // 1行の字数はUTF-16で数え、16,384までは描く。改行は字数に入れない。どちらの側でも断る。
    let edge = String(repeating: "x", count: 16_384)
    #expect(GitDiffContent.text(old: edge, new: edge + "\n" + edge + "\n").markdownRenderBlock == nil)
    #expect(GitDiffContent.text(old: edge + "x", new: "a").markdownRenderBlock == .longLine)
    #expect(GitDiffContent.text(old: nil, new: "a\n" + edge + "x\nb").markdownRenderBlock == .longLine)
    #expect(GitDiffContent.text(old: nil, new: String(repeating: "🦉", count: 8_192)).markdownRenderBlock == nil)
    #expect(GitDiffContent.text(old: nil, new: String(repeating: "🦉", count: 8_192) + "x").markdownRenderBlock == .longLine)
    // CRLFの \r は描画差分が行へ分ける前に外すので数えない。改行に続かない \r は行に残るので数える。
    #expect(GitDiffContent.text(old: nil, new: edge + "\r\n" + edge + "\r\n").markdownRenderBlock == nil)
    #expect(GitDiffContent.text(old: nil, new: edge + "\r").markdownRenderBlock == .longLine)
    #expect(GitDiffContent.text(old: nil, new: edge + "\rx\n").markdownRenderBlock == .longLine)
    #expect(GitDiffContent.text(old: nil, new: String(repeating: "x", count: 16_383) + "\r\r\n").markdownRenderBlock == nil)
    #expect(GitDiffContent.text(old: nil, new: String(repeating: "x", count: 16_384) + "\r\r\n").markdownRenderBlock == .longLine)
    // 行数は片側ごとに数える。末尾の改行は次の行に数えない。
    let lines = String(repeating: "a\n", count: 50_000)
    #expect(GitDiffContent.text(old: lines, new: lines).markdownRenderBlock == nil)
    #expect(GitDiffContent.text(old: lines, new: lines + "b").markdownRenderBlock == .manyLines)
    #expect(GitDiffContent.text(old: String(repeating: "\n", count: 50_001), new: nil).markdownRenderBlock == .manyLines)
    // 長い行は行数より先に理由にする。本文を持たないものは断らない。
    #expect(GitDiffContent.text(old: lines + edge + "x", new: nil).markdownRenderBlock == .longLine)
    #expect(GitDiffContent.tooLarge.markdownRenderBlock == nil)
}

@Test func gitViewKeysConsumeUnassignedKeysAndRestrictRepeats() {
    var keys = GitViewKeys()
    for (key, command): (KeyStroke, GitViewKeys.Command) in [
        (KeyStroke("j", modifiers: .shift), .moveRow(1)), (KeyStroke("k", modifiers: .shift), .moveRow(-1)),
        (KeyStroke("j"), .moveSidebar(.next)), (KeyStroke("k"), .moveSidebar(.previous)),
        (KeyStroke("\u{f701}"), .moveSidebar(.next)), (KeyStroke("\u{f700}"), .moveSidebar(.previous)),
        (KeyStroke("\u{f701}", modifiers: .shift), .moveRow(1)), (KeyStroke("\u{f700}", modifiers: .shift), .moveRow(-1)),
        (KeyStroke("\u{f72d}"), .halfPage(2)), (KeyStroke("\u{f72c}"), .halfPage(-2)),
        (KeyStroke("d", modifiers: .control), .halfPage(1)), (KeyStroke("u", modifiers: .control), .halfPage(-1)),
        (KeyStroke("d", modifiers: .command), .halfPage(1)), (KeyStroke("u", modifiers: .command), .halfPage(-1)),
        (KeyStroke("]"), .moveHunk(1)), (KeyStroke("["), .moveHunk(-1)),
    ] {
        #expect(keys.interpret(key) == command)
        #expect(keys.interpret(key, isRepeat: true) == command)
    }
    for (key, command): (KeyStroke, GitViewKeys.Command) in [
        (KeyStroke("\r"), .open), (KeyStroke("r", modifiers: .shift), .reload),
        (KeyStroke("o"), .openFolder), (KeyStroke("z"), .consumed),
        (KeyStroke("r"), .reset), (KeyStroke("e"), .consumed),
        (KeyStroke("f"), .consumed), (KeyStroke("f", modifiers: .shift), .filter),
        (KeyStroke("k", modifiers: .control), .consumed),
        (KeyStroke("\t"), .toggleSidebar),
        (KeyStroke(" "), .staging(.toggle)), (KeyStroke("a"), .staging(.toggleAll)),
        (KeyStroke("d"), .staging(.discard)), (KeyStroke("d", modifiers: .shift), .staging(.discardAll)),
        (KeyStroke("c", modifiers: .shift), .staging(.amend)), (KeyStroke("b", modifiers: .shift), .switchBranch),
        (KeyStroke("c", modifiers: .command), .copySelection),
        (KeyStroke("c"), .staging(.commit)), (KeyStroke("x"), .flipImage), (KeyStroke("m"), .toggleStageSide),
        (KeyStroke("q"), .close), (KeyStroke("g", modifiers: .shift), .moveSidebar(.last)),
    ] {
        #expect(keys.interpret(key) == command)
        #expect(keys.interpret(key, isRepeat: true) == .consumed)
    }
    #expect(keys.interpret(KeyStroke("t")) == .toggleRendered)
    #expect(keys.interpret(KeyStroke("t"), isRepeat: true) == .consumed)
    #expect(keys.interpret(KeyStroke("s")) == .toggleDiffLayout)
    #expect(keys.interpret(KeyStroke("s"), isRepeat: true) == .consumed)
    #expect(keys.interpret(KeyStroke("i")) == .cycleImageMode)
    #expect(keys.interpret(KeyStroke("i"), isRepeat: true) == .consumed)
    #expect(keys.interpret(KeyStroke("b")) == .toggleRefs)
    #expect(keys.interpret(KeyStroke("b"), isRepeat: true) == .consumed)
    for key in ["h", "u", "l"] {
        #expect(keys.interpret(KeyStroke(key)) == .consumed)
        #expect(!keys.isPending)
    }
    #expect(keys.interpret(nil) == .consumed)
}

@Test func gitViewCopiesOnlyPathsAfterY() {
    var keys = GitViewKeys()
    for (key, format): (String, PathCopyFormat) in [("f", .name), ("p", .absolute), ("r", .gitRelative)] {
        #expect(keys.interpret(KeyStroke("y")) == .consumed)
        #expect(keys.isPending)
        #expect(keys.interpret(KeyStroke(key)) == .copyPath(format))
        #expect(!keys.isPending)
        #expect(keys.interpret(KeyStroke(key), isRepeat: true) == .consumed)
    }
    for key in ["y", "q", "o", "\u{1b}"] {
        _ = keys.interpret(KeyStroke("y"))
        #expect(keys.interpret(KeyStroke(key)) == .consumed)
        #expect(!keys.isPending)
    }
    _ = keys.interpret(KeyStroke("y"))
    #expect(keys.interpret(KeyStroke("y"), isRepeat: true) == .consumed)
    #expect(keys.interpret(KeyStroke("f")) == .consumed)
}

@Test func gitViewPickersUsePrefixEvenDuringPush() {
    var keys = GitViewKeys()
    for prefix in [KeyStroke("j", modifiers: .control), KeyStroke("j", modifiers: .command)] {
        for key in ["z", "e", "r", "f", "g", "\u{1b}"] {
            #expect(keys.interpret(prefix) == .consumed)
            keys.keepLeavingPrefix()
            #expect(keys.awaitingPrefixKey && keys.commandLine != nil)
            let expected = QuickSwitch(KeyStroke(key)).map(GitViewKeys.Command.quickSwitch) ?? .consumed
            #expect(keys.interpret(KeyStroke(key)) == expected)
            #expect(!keys.isPending)
        }
    }
}

@Test func gitViewClosesAfterShiftZOnlyWithASecondPress() {
    var keys = GitViewKeys()
    let z = KeyStroke("z", modifiers: .shift)
    for second in [z, KeyStroke("q", modifiers: .shift)] {
        #expect(keys.interpret(z) == .consumed)
        #expect(keys.interpret(z, isRepeat: true) == .consumed)
        #expect(keys.interpret(second) == .close)
        #expect(!keys.isPending)
    }
    for key in ["z", "q", "j", "\u{1b}"] {
        _ = keys.interpret(z)
        #expect(keys.interpret(KeyStroke(key)) == .consumed)
        #expect(!keys.isPending)
    }
}

@Test func gitViewHoldingGReleasesPrefixBeforeTheNextMovement() {
    var keys = GitViewKeys()
    #expect(keys.interpret(KeyStroke("g")) == .consumed)
    #expect(keys.isPending)
    for _ in 0..<3 {
        #expect(keys.interpret(KeyStroke("g"), isRepeat: true) == .consumed)
        #expect(!keys.isPending)
    }
    #expect(keys.interpret(KeyStroke("j", modifiers: .shift)) == .moveRow(1))
}

@Test func gitViewPrefixesKeepTabAndLayoutCommandsSeparate() {
    var keys = GitViewKeys()
    for (key, command): (KeyStroke, GitViewKeys.Command) in [
        (KeyStroke("g"), .moveSidebar(.first)), (KeyStroke("t"), .tab(.next)), (KeyStroke("t", modifiers: .shift), .tab(.previous)),
        (KeyStroke("q"), .consumed), (KeyStroke("?"), .keymap),
    ] {
        #expect(keys.interpret(KeyStroke("g")) == .consumed)
        #expect(keys.isPending)
        #expect(keys.interpret(key) == command)
        #expect(!keys.isPending)
    }
    for (input, command): (String, GitViewKeys.Command) in [
        (":q", .close), (":tabnew", .tab(.new)), (":tabc", .tab(.close)),
    ] {
        for character in input { #expect(keys.interpret(KeyStroke(String(character))) == .consumed) }
        #expect(keys.commandLine == input)
        #expect(keys.interpret(KeyStroke("\r")) == command)
        #expect(!keys.isPending)
    }
    for (key, axis): (String, SplitAxis) in [("v", .columns), ("s", .rows)] {
        #expect(keys.interpret(KeyStroke("w", modifiers: .control)) == .consumed)
        #expect(keys.interpret(KeyStroke(key)) == .layout(.split(axis)))
    }
}

@Test func gitViewKeysSeparateLeavingFromChangingTheView() {
    let leaving: [GitViewKeys.Command] = [.openFolder, .quickSwitch(.gitRepositories), .quickSwitch(.descendants),
                                          .tab(.new), .tab(.next), .tab(.previous)]
    let staying: [GitViewKeys.Command] = [.open, .close, .tab(.close), .layout(.split(.columns)), .moveRow(1), .reload,
                                          .push, .staging(.commit), .copyPath(.absolute), .keymap, .consumed]
    for command in leaving { #expect(command.leavesGitView) }
    for command in staying { #expect(!command.leavesGitView) }

    // 別のタブを開く操作にならない入力の途中は、次の1打へ持ち越さない。
    var keys = GitViewKeys()
    for key in [KeyStroke("z", modifiers: .shift), KeyStroke("y"), KeyStroke("w", modifiers: .control)] {
        _ = keys.interpret(key)
        #expect(keys.isPending)
        keys.keepLeavingPrefix()
        #expect(!keys.isPending)
    }
    _ = keys.interpret(KeyStroke("g"))
    keys.keepLeavingPrefix()
    #expect(keys.interpret(KeyStroke("z")) == .quickSwitch(.gitRepositories))
    for character in ":tabnew" {
        _ = keys.interpret(KeyStroke(String(character)))
        keys.keepLeavingPrefix()
    }
    #expect(keys.interpret(KeyStroke("\r")) == .tab(.new))
}

@Test func gitViewPinTogglesAndIsDroppedWhenItLeavesTheGraph() {
    func graph(_ hashes: [String], refs: [(String, String)], tags: [(String, String)] = []) -> GitCommitGraph {
        let commits = hashes.enumerated().map { i, hash in
            GitCommitGraph.Commit(hash: hash, parents: i + 1 < hashes.count ? [hashes[i + 1]] : [], at: "", author: "", subject: "")
        }
        return GitCommitGraph(head: hashes.first, branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                              refs: refs.map { GitCommitGraph.Ref(ref: $0.0, hash: $0.1) }, remoteRefsTruncated: false,
                              unpushed: [], tags: tags.map { GitCommitGraph.Ref(ref: $0.0, hash: $0.1) },
                              tagsTruncated: false, tagsUnavailable: false, dirtyCount: 0)
    }
    var state = GitViewState()
    state.reload(graph(["c2", "c1"], refs: [("refs/heads/main", "c2"), ("refs/heads/far", "c0")], tags: [("refs/tags/v1", "c1")]))
    let revision = state.revision
    // 同じものを押すと外し、ほかを押すと付け替える。選択と差分の番号は動かさない。
    var pins: [GitGraphPin?] = []
    for pin: GitGraphPin in [.branch("refs/heads/main"), .branch("refs/tags/v1"), .commit("c1"), .commit("c1")] {
        let toggled = state.togglePin(pin)
        #expect(toggled)
        pins.append(state.pin)
    }
    #expect(pins == [.branch("refs/heads/main"), .branch("refs/tags/v1"), .commit("c1"), nil])
    #expect(state.revision == revision)
    // 読み込んだコミットの外と、無いものは固定しない。
    for pin: GitGraphPin in [.branch("refs/heads/far"), .branch("refs/heads/none"), .commit("c0")] {
        let toggled = state.togglePin(pin)
        #expect(!toggled)
    }
    #expect(state.pin == nil)
    // Escは範囲の起点を先に外し、起点が無ければ固定を外す。
    state.togglePin(.commit("c2"))
    state.select(.commit("c2"))
    let ranged = state.toggleRange()
    let cancelled = state.cancelRange()
    #expect(ranged && cancelled && state.pin == .commit("c2"))
    let again = state.cancelRange()
    let released = state.releasePin()
    #expect(!again && released && state.pin == nil)
    let releasedTwice = state.releasePin()
    #expect(!releasedTwice)
    // 読み直しで残っていれば保ち、消えたか先端が外へ出たら外す。
    state.togglePin(.branch("refs/heads/main"))
    state.reload(graph(["c3", "c2", "c1"], refs: [("refs/heads/main", "c3")]))
    #expect(state.pin == .branch("refs/heads/main"))
    state.reload(graph(["c3", "c2"], refs: [("refs/heads/main", "c9")]))
    #expect(state.pin == nil)
    state.togglePin(.commit("c2"))
    state.reload(graph(["c3", "c2"], refs: []))
    #expect(state.pin == .commit("c2"))
    state.reload(graph(["c3"], refs: []))
    #expect(state.pin == nil)
}

@Test func gitViewRenderedMarkdownTogglesOnlyOnMarkdownAndSurvivesMoves() {
    let commits = [GitCommitGraph.Commit(hash: "head", parents: [], at: "", author: "", subject: "")]
    let graph = GitCommitGraph(head: "head", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    let files = ["README.MD", "docs/a.markdown", "main.swift", "notes.md.txt"].map {
        GitDiffFile(path: $0, oldPath: nil, rawPath: Data($0.utf8), status: .modified, additions: 1, deletions: 1,
                    binary: false, oldBlob: nil, newBlob: nil, workingCopy: true)
    }
    var state = GitViewState()
    #expect(state.prefersRendered && !state.fileIsMarkdown)
    // ファイルを選ぶ前は切り替えない。
    #expect(!state.toggleRendered() && state.prefersRendered)
    state.reload(graph)
    state.setFiles(files, for: state.revision)
    #expect(state.fileIsMarkdown)
    let revision = state.revision
    #expect(state.toggleRendered() && !state.prefersRendered)
    // 本文を取り直さないので、古い要求の判定に使う番号も進めない。
    #expect(state.revision == revision)
    state.selectFile(at: 1)
    #expect(state.fileIsMarkdown && !state.prefersRendered)
    for index in [2, 3] {
        state.selectFile(at: index)
        #expect(!state.fileIsMarkdown && !state.toggleRendered() && !state.prefersRendered)
    }
    state.moveRow(by: 1)
    #expect(state.selection == .commit("head"))
    state.setFiles(files, for: state.revision)
    #expect(state.fileIsMarkdown && !state.prefersRendered)
    #expect(state.toggleRendered() && state.prefersRendered)
}

@Test func gitViewImagesAreShownSideBySideAndSVGTogglesWithT() {
    let commits = [GitCommitGraph.Commit(hash: "head", parents: [], at: "", author: "", subject: "")]
    let graph = GitCommitGraph(head: "head", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    // 改名はどちらかの版が画像なら並べる。
    let files = [("a.PNG", nil), ("b.svg", nil), ("c.txt", "c.webp"), ("d.svg", "d.txt"), ("e.txt", nil)].map {
        GitDiffFile(path: $0.0, oldPath: $0.1, rawPath: Data($0.0.utf8), status: $0.1 == nil ? .modified : .renamed,
                    additions: 0, deletions: 0, binary: true, oldBlob: nil, newBlob: nil, workingCopy: false)
    }
    #expect(files.map(\.isImage) == [true, true, true, true, false])
    #expect(files.map(\.isSVG) == [false, true, false, true, false])
    var state = GitViewState()
    state.reload(graph)
    state.setFiles(files, for: state.revision)
    // SVG以外の画像は t を受けない。
    #expect(state.fileShowsImage && !state.toggleRendered() && state.prefersRendered)
    state.selectFile(at: 1)
    // SVGは本文が届くまでソース差分を出せるかが分からないので、t を受けない。
    #expect(!state.toggleRendered() && state.prefersRendered)
    state.setContent(.text(old: "a", new: "b"), for: state.revision)
    let document = state.document
    #expect(state.fileShowsImage && state.toggleRendered() && !state.fileShowsImage)
    #expect(state.document > document)
    // ソース差分へ切り替えている間も、SVG以外の画像は並べる。
    state.selectFile(at: 2)
    #expect(state.fileShowsImage && !state.prefersRendered)
    state.selectFile(at: 3)
    state.setContent(.text(old: "a", new: "b"), for: state.revision)
    #expect(!state.fileShowsImage && state.toggleRendered() && state.fileShowsImage)
    state.selectFile(at: 4)
    #expect(!state.fileShowsImage)

    // ソース差分を出せないSVGは、ソース差分へ切り替えている間も並べ、t で共有の値を変えない。
    state.selectFile(at: 1)
    state.setContent(.text(old: "a", new: "b"), for: state.revision)
    #expect(state.toggleRendered() && !state.prefersRendered)
    let faces = GitImagePair(old: .bytes(1), new: .bytes(5_000_000))
    state.setContent(.tooLarge, svgFaces: faces, for: state.revision)
    #expect(state.svgIsSourceless && state.fileShowsImage && state.svgFaces == faces)
    #expect(!state.toggleRendered() && !state.prefersRendered)
    // 本文が同じでも、新旧の大きさが替われば文書を進め、画像を読み直させる。
    let shown = state.document
    state.setContent(.tooLarge, svgFaces: GitImagePair(old: .bytes(1), new: .bytes(1_000_000)), for: state.revision)
    #expect(state.document > shown)
    state.setContent(.text(old: "a", new: "b"), svgFaces: faces, for: state.revision)
    #expect(!state.svgIsSourceless && !state.fileShowsImage)
    // 本文を捨てたら、新旧も捨てる。
    state.selectFile(at: 0)
    #expect(state.svgFaces == nil)
}

// 差分の強調と交互に切り替えは、新旧が両方とも在り、上限の内にある画像のときだけ選べる。
@Test func gitViewImagePairIsComparableOnlyWhenBothVersionsAreShown() {
    let commits = [GitCommitGraph.Commit(hash: "head", parents: [], at: "", author: "", subject: "")]
    let graph = GitCommitGraph(head: "head", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    let files = ["a.png", "b.svg", "c.md"].map {
        GitDiffFile(path: $0, oldPath: nil, rawPath: Data($0.utf8), status: .modified,
                    additions: 0, deletions: 0, binary: true, oldBlob: nil, newBlob: nil, workingCopy: false)
    }
    var state = GitViewState()
    state.reload(graph)
    state.setFiles(files, for: state.revision)
    #expect(state.imagePair == nil)
    let both = GitImagePair(old: .bytes(10), new: .bytes(20))
    state.setContent(.image(old: .bytes(10), new: .bytes(20)), for: state.revision)
    #expect(state.imagePair == both && both.comparable(limit: 20) && !both.comparable(limit: 19))
    #expect(!GitImagePair(old: .absent, new: .bytes(1)).comparable(limit: 10))
    #expect(!GitImagePair(old: .bytes(1), new: .unreadable).comparable(limit: 10))
    // SVGは画像として並べている間だけ、別に調べた新旧を使う。
    state.selectFile(at: 1)
    state.setContent(.text(old: "a", new: "b"), svgFaces: both, for: state.revision)
    #expect(state.imagePair == both)
    #expect(state.toggleRendered() && state.imagePair == nil)
    state.selectFile(at: 2)
    #expect(state.imagePair == nil)
    #expect(GitImageMode.pair.next == .highlight && GitImageMode.highlight.next == .flip && GitImageMode.flip.next == .pair)
}

@Test func gitViewOutlineKeepsTheTreeSelectionAndIgnoresStaleDocuments() {
    let graph = GitCommitGraph(head: nil, branch: nil, defaultBranch: nil, commits: [], hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    let path = "dir/note.md"
    let file = GitDiffFile(path: path, oldPath: nil, rawPath: Data(path.utf8), status: .modified, additions: 1,
                           deletions: 1, binary: false, oldBlob: nil, newBlob: nil, workingCopy: true)
    var state = GitViewState()
    state.reload(graph)
    state.setFiles([file], for: state.revision)
    state.setContent(.text(old: "", new: "# A"), for: state.revision)
    state.selectFolder(firstFile: 0, depth: 1)
    #expect(state.selectedPath == "dir")
    let document = state.document
    state.setHeadings(["🍎Apple APPLE"], document: document)
    #expect(state.headingMatches("apple") == ["0": [2, 7, 8, 13]])
    let shown = state.showOutline(true)
    #expect(shown)
    #expect(state.activeFolder == nil && state.selectedPath == path)
    _ = state.showOutline(false)
    #expect(state.selectedPath == "dir")
    _ = state.showOutline(true)
    #expect(state.outline == .shown)
    state.setContent(.text(old: "", new: "本文"), for: state.revision)
    state.setHeadings(["Apple"], document: document)
    #expect(state.headingMatches("apple").isEmpty)
    #expect(state.outline == .unavailable && state.selectedPath == "dir")
}

@Test func gitViewExpandedFoldsBelongToTheShownMarkdownBody() {
    let commits = [GitCommitGraph.Commit(hash: "head", parents: [], at: "", author: "", subject: "")]
    let graph = GitCommitGraph(head: "head", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    let files = ["a.md", "b.md", "main.swift"].map {
        GitDiffFile(path: $0, oldPath: nil, rawPath: Data($0.utf8), status: .modified, additions: 1, deletions: 1,
                    binary: false, oldBlob: nil, newBlob: nil, workingCopy: true)
    }
    var state = GitViewState()
    func expand(_ key: String, document: Int? = nil, expanded: Int? = nil) -> Bool {
        state.expandFold(key, document: document ?? state.document, expanded: expanded ?? state.expandedFolds.count)
    }
    state.reload(graph)
    state.setFiles(files, for: state.revision)
    // 本文が届く前のクリックは受け取らない。
    #expect(!expand("3"))
    state.setContent(.text(old: "a", new: "b"), for: state.revision)
    // 替わる前の文書へのクリックと、同じキーの2回目は断る。
    #expect(!expand("3", document: state.document - 1))
    // 続けてクリックした2つ目の区間は、1つ目が開く前の開き方で上限を数えているので断る(2段目のレビューの6)。
    let judged = state.expandedFolds.count
    #expect(expand("3", expanded: judged))
    #expect(!expand("4:0", expanded: judged))
    #expect(state.expandedFolds == ["3"])
    #expect(expand("4:0"))
    #expect(!expand("3"))
    #expect(state.expandedFolds == ["3", "4:0"])
    // t でソース差分にしても保つ。ソース差分の間は開かない。描き方が替わると文書の番号は進む。
    let rendered = state.document
    let toSource = state.toggleRendered()
    #expect(toSource && state.expandedFolds == ["3", "4:0"] && state.document > rendered)
    #expect(!expand("5"))
    let toRendered = state.toggleRendered()
    #expect(toRendered)
    // 同じ本文の読み直しでは保ち、文書の番号も進めない。本文が替わると捨てる。
    let sameBody = state.document
    state.setContent(.text(old: "a", new: "b"), for: state.revision)
    #expect(state.expandedFolds == ["3", "4:0"] && state.document == sameBody)
    state.setContent(.text(old: "a", new: "c"), for: state.revision)
    #expect(state.expandedFolds.isEmpty && state.document > sameBody)
    #expect(!expand("3", document: sameBody, expanded: 0))
    #expect(expand("3"))
    state.selectFile(at: 1)
    #expect(state.expandedFolds.isEmpty)
    // Markdownでないファイルでは開かない。
    state.selectFile(at: 2)
    state.setContent(.text(old: "a", new: "b"), for: state.revision)
    #expect(!expand("3"))
}

// 2段目のレビュー(2周目)の2・3: 一覧も開いた区間も同じまま本文だけが替わっても、文書の番号は進む。
// 開いた区間が空から空に変わる場合も、替わる前の本文で数えた開く要求を受けない。
@Test func gitViewDocumentAdvancesWhenOnlyTheBodyChanges() {
    let commits = [GitCommitGraph.Commit(hash: "head", parents: [], at: "", author: "", subject: "")]
    let graph = GitCommitGraph(head: "head", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                               refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                               tagsUnavailable: false, dirtyCount: 1)
    let files = [GitDiffFile(path: "a.md", oldPath: nil, rawPath: Data("a.md".utf8), status: .modified, additions: 1,
                             deletions: 1, binary: false, oldBlob: nil, newBlob: nil, workingCopy: true)]
    var state = GitViewState()
    state.reload(graph)
    let listed = state.document
    state.setFiles(files, for: state.revision)
    #expect(state.document > listed)
    let empty = state.document
    state.setContent(.text(old: "x0", new: "x1"), for: state.revision)
    let first = state.document
    #expect(first > empty && state.expandedFolds.isEmpty)
    // 自動更新で一覧も行とファイルも同じ(GitViewは一覧を渡し直さない)。本文だけが替わる。
    let revision = state.revision
    state.setContent(.text(old: "x0", new: "x2"), for: state.revision)
    #expect(state.revision == revision && state.document > first && state.expandedFolds.isEmpty)
    let stale = state.expandFold("1", document: first, expanded: 0)
    #expect(!stale)
    let current = state.expandFold("1", document: state.document, expanded: 0)
    #expect(current)
    // 行とファイルを移っても進む。
    let before = state.document
    state.selectFile(at: 0)
    state.moveRow(by: 0)
    state.reload(graph)
    #expect(state.document > before)
}

@Test func gitViewSelectionFollowsVisibleOrderAndDiscardsStaleRequests() {
    let commits = ["new", "head"].map { GitCommitGraph.Commit(hash: $0, parents: [], at: "", author: "", subject: "") }
    func graph(_ dirty: Int) -> GitCommitGraph {
        GitCommitGraph(head: "head", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                       refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                       tagsUnavailable: false, dirtyCount: dirty)
    }
    let files = ["dir/a", "dir/b", "c"].map {
        GitDiffFile(path: $0, oldPath: nil, rawPath: Data($0.utf8), status: .added, additions: 1, deletions: 0, binary: false,
                    oldBlob: nil, newBlob: nil, workingCopy: true)
    }
    var state = GitViewState()
    state.reload(graph(0))
    #expect(state.selection == .commit("head"))
    state.moveRow(by: 1)
    #expect(state.selection == .commit("head"))
    state = GitViewState()
    state.reload(graph(1))
    let stale = state.revision
    state.moveRow(by: -1)
    #expect(state.selection == .uncommitted && state.revision == stale)
    state.moveRow(by: 1)
    #expect(state.selection == .commit("new"))
    state.select(.uncommitted)
    state.setFiles(files, for: stale)
    #expect(state.file == nil)
    state.setFiles(files, for: state.revision)
    #expect(state.file == files[0])
    let implicit = state.revision
    state.setContent(.deferred, for: implicit)
    state.requestDeferredContent()
    state.setContent(.binary, for: implicit)
    #expect(state.revision > implicit && state.content == nil)
    #expect(state.matchingFile("dir/", direction: .forward, from: 0, inFolder: true) == 0)
    #expect(state.matchingFile("dir/", direction: .backward, from: 0, inFolder: true) == 1)
    state.moveFile(.last)
    #expect(state.fileIndex == 2)
    state.moveFile(.first)
    #expect(state.fileIndex == 0)
    state.selectFolder(firstFile: 0, depth: 1)
    state.setVisibleFiles([])
    state.moveFile(.last)
    state.moveFile(.first)
    #expect(state.selectedFolder != nil && state.fileIndex == 0)
    state.setVisibleFiles([0, 1])
    state.moveFile(.last)
    #expect(state.selectedFolder == nil && state.fileIndex == 1)
    state.setVisibleFiles([2])
    #expect(state.matchingFile("dir/", direction: .forward, from: 0, inFolder: true) == nil)
    #expect(state.matchingFile("c", direction: .backward, from: 2, inFolder: false) == 2)
    state.moveFile(.next)
    #expect(state.fileIndex == 2)
    state.moveFile(.previous)
    #expect(state.fileIndex == 2)
    state.setVisibleFiles([0, 1, 2])
    state.selectFile(at: 0)
    let previous = state.revision
    state.moveFile(.previous)
    #expect(state.revision == previous)
    state.setVisibleFiles([0, 2])
    state.moveFile(.next)
    state.setVisibleFiles([0, 1, 2])
    #expect(state.file == files[2] && state.revision != previous)
    state.setContent(.binary, for: previous)
    #expect(state.content == nil)
    state.setContent(.text(old: nil, new: "c"), for: state.revision)
    #expect(state.content == .text(old: nil, new: "c"))
    state.moveFile(.next)
    #expect(state.file == files[2])
    state.moveFile(.previous)
    #expect(state.file == files[1] && state.content == nil)
    let beforeReload = state.revision
    state.reload(graph(1))
    state.setFiles(files, for: beforeReload)
    #expect(state.files.isEmpty)
    state.reload(graph(1))
    state.setFiles([files[1], files[2]], for: state.revision)
    #expect(state.fileIndex == 0 && state.file == files[1])
    state.setContent(.binary, for: beforeReload)
    #expect(state.content == nil)
    state.reload(graph(0))
    #expect(state.selection == .commit("head"))
    #expect(state.file == nil)
}

@Test func gitViewRangeMovesOneEndFromTheAnchorAndFallsBackToSingleRows() throws {
    // d ← c ← b ← a(ルート)。e は b から分かれた枝。表示順は d, e, c, b, a。
    let commits = [("d", ["c"]), ("e", ["b"]), ("c", ["b"]), ("b", ["a"]), ("a", [])].map {
        GitCommitGraph.Commit(hash: $0.0, parents: $0.1, at: "", author: "", subject: "")
    }
    func graph(_ commits: [GitCommitGraph.Commit], dirty: Int = 1) -> GitCommitGraph {
        GitCommitGraph(head: "d", branch: nil, defaultBranch: nil, commits: commits, hasMore: false,
                       refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                       tagsUnavailable: false, dirtyCount: dirty)
    }
    func range(_ anchor: String, _ edge: String) -> GitViewSelection? {
        GitCommitRange(anchor: anchor, edge: edge, commits: commits).map(GitViewSelection.range)
    }
    var state = GitViewState()
    state.reload(graph(commits))
    // 未コミット変更の行は範囲の端にしない。
    var accepted = state.toggleRange()
    #expect(!accepted && state.rangeAnchor == nil)
    state.moveRow(by: 1)
    accepted = state.toggleRange()
    #expect(accepted && state.rangeAnchor == "d")
    var revision = state.revision
    state.moveRow(by: 2)
    #expect(state.selection == range("d", "c") && state.current == .commit("c") && state.revision > revision)
    #expect(state.rangeRows == ["d", "c"])
    // 祖先でない行では、下の行を比較元にする。共通の祖先 b から d までなので c も含み、比較元の e は含めない。
    state.moveRow(by: -1)
    #expect(state.selection == range("d", "e") && state.rangeRows == ["d", "c"])
    // 起点の行と未コミット変更の行では、起点を残したまま1件の選択になる。
    state.moveRow(by: -1)
    #expect(state.selection == .commit("d") && state.rangeAnchor == "d")
    state.moveRow(by: -1)
    #expect(state.selection == .uncommitted && state.rangeAnchor == "d" && state.rangeRows.isEmpty)
    state.moveRow(by: 1)
    state.moveRow(by: 4)
    #expect(state.selection == range("d", "a") && state.rangeRows == ["d", "c", "b", "a"])
    // ルートが下の端なら空のツリーから比べる。
    if case .range(let value)? = state.selection { #expect(value.from == nil && value.inclusive) }
    // 端では止まる。
    revision = state.revision
    state.moveRow(by: 1)
    #expect(state.revision == revision)
    // 自動更新で両端が残れば範囲と起点を保つ。
    state.reload(graph(commits), keepingFiles: true)
    #expect(state.selection == range("d", "a") && state.rangeAnchor == "d" && state.revision == revision)
    // Esc と v は起点を外し、動かした端の1件の選択にする。
    accepted = state.cancelRange()
    #expect(accepted && state.selection == .commit("a") && state.rangeAnchor == nil)
    accepted = state.cancelRange()
    #expect(!accepted)
    state.moveRow(by: -1)
    #expect(state.selection == .commit("b"))
    // Shift+クリックは今いる行を起点にする。続けてShift+クリックすると同じ起点のまま端を動かす。
    state.extend(to: .commit("d"))
    #expect(state.selection == range("b", "d") && state.rangeAnchor == "b" && state.current == .commit("d"))
    state.extend(to: .commit("e"))
    #expect(state.selection == range("b", "e") && state.rangeRows == ["e", "b"])
    // Shiftなしのクリックは起点を外す。
    state.select(.commit("c"))
    #expect(state.selection == .commit("c") && state.rangeAnchor == nil)
    // 未コミット変更の行からShift+クリックしても範囲にしない。
    state.select(.uncommitted)
    state.extend(to: .commit("c"))
    #expect(state.selection == .commit("c") && state.rangeAnchor == nil)
    accepted = state.toggleRange() && state.toggleRange()
    #expect(accepted && state.rangeAnchor == nil && state.selection == .commit("c"))
    // 起点か端がグラフから消えたら、範囲を捨てて最初の選択へ戻る。
    state.extend(to: .commit("e"))
    state.reload(graph(commits.filter { $0.hash != "e" }), keepingFiles: true)
    #expect(state.selection == .uncommitted && state.rangeAnchor == nil)
    // 起点だけを置いた状態で起点が消えたときも外す。
    state.reload(graph(commits))
    state.select(.commit("e"))
    accepted = state.toggleRange()
    #expect(accepted && state.rangeAnchor == "e")
    state.reload(graph(commits.filter { $0.hash != "e" }, dirty: 0))
    #expect(state.rangeAnchor == nil && state.selection == .commit("d"))
    // 取得上限の外のHEADは起点にしない。Shift+クリックはクリックした行の1件の選択にする。
    var outside = GitViewState()
    outside.reload(GitCommitGraph(head: "z", branch: nil, defaultBranch: nil, commits: commits, hasMore: true,
                                  refs: [], remoteRefsTruncated: false, unpushed: [], tags: [], tagsTruncated: false,
                                  tagsUnavailable: false, dirtyCount: 0))
    #expect(outside.selection == .commit("z"))
    #expect(!outside.toggleRange() && outside.rangeAnchor == nil)
    outside.extend(to: .commit("c"))
    #expect(outside.rangeAnchor == nil && outside.selection == .commit("c"))
}

@Test func gitViewRangeKeys() {
    var keys = GitViewKeys()
    #expect(keys.interpret(KeyStroke("v")) == .toggleRange)
    #expect(keys.interpret(KeyStroke("\u{1b}")) == .cancelRange)
    #expect(keys.interpret(KeyStroke("v"), isRepeat: true) == .consumed)
}

// parliamentの `commit-graph.spec.ts` の範囲の3場面を写した。比較元と差分に含む行がparliamentと同じになる。
@Test func commitRangeMatchesParliamentCommitGraphRange() throws {
    func row(_ hash: String, _ parents: String...) -> GitCommitGraph.Commit {
        GitCommitGraph.Commit(hash: hash, parents: parents, at: "", author: "", subject: "")
    }
    // 履歴の上を終点にし、下の行の変更から含める。
    let line = [row("D", "C"), row("C", "B"), row("B", "A"), row("A")]
    let down = try #require(GitCommitRange(anchor: "D", edge: "B", commits: line))
    #expect(down.to == "D" && down.from == "A" && down.start == "B" && down.inclusive)
    #expect(down.rows(in: line) == ["D", "C", "B"])
    #expect(GitCommitRange(anchor: "D", edge: "D", commits: line) == nil)
    #expect(GitCommitRange(anchor: "worktree", edge: "D", commits: line) == nil)

    // マージの第1親から比較し、別枝でも終点から到達できる行だけを含める。
    let merged = [row("D", "M"), row("X", "A"), row("M", "B", "C"), row("C", "A"), row("B", "A"), row("A")]
    let merge = try #require(GitCommitRange(anchor: "D", edge: "M", commits: merged))
    #expect(merge.from == "B" && merge.start == "M" && merge.inclusive)
    #expect(merge.rows(in: merged) == ["D", "M", "C"])
    let side = try #require(GitCommitRange(anchor: "D", edge: "X", commits: merged))
    #expect(side.to == "D" && side.from == "X" && !side.inclusive)

    // ルートは空のツリーから比較し、表示の外の第1親はhashで指す。
    let root = try #require(GitCommitRange(anchor: "A", edge: "B", commits: [row("B", "A"), row("A")]))
    #expect(root.from == nil && root.start == "A")
    #expect(root.rows(in: [row("B", "A"), row("A")]) == ["B", "A"])
    let outside = try #require(GitCommitRange(anchor: "A", edge: "B", commits: [row("B", "A"), row("A", "outside")]))
    #expect(outside.from == "outside" && outside.start == "A")
}
