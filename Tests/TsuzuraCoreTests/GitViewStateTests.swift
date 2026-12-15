import Foundation
import Testing
@testable import TsuzuraCore

@Test func gitDiffContentKeepsNormalizationChangesAndEmptySides() {
    #expect(GitDiffContent.text(old: nil, new: "が") != .text(old: nil, new: "か\u{3099}"))
    #expect(GitDiffContent.text(old: "", new: nil) != .text(old: nil, new: ""))
}

@Test func gitViewKeysConsumeUnassignedKeysAndRestrictRepeats() {
    var keys = GitViewKeys()
    for (key, command): (KeyStroke, GitViewKeys.Command) in [
        (KeyStroke("j", modifiers: .shift), .moveRow(1)), (KeyStroke("k", modifiers: .shift), .moveRow(-1)),
        (KeyStroke("j"), .moveFile(1)), (KeyStroke("k"), .moveFile(-1)),
        (KeyStroke("d"), .halfPage(1)), (KeyStroke("u"), .halfPage(-1)),
    ] {
        #expect(keys.interpret(key) == command)
        #expect(keys.interpret(key, isRepeat: true) == command)
    }
    for (key, command): (KeyStroke, GitViewKeys.Command) in [
        (KeyStroke("\r"), .open), (KeyStroke("e"), .open), (KeyStroke("r"), .reload),
        (KeyStroke("q"), .close), (KeyStroke("g", modifiers: .shift), .bottom),
    ] {
        #expect(keys.interpret(key) == command)
        #expect(keys.interpret(key, isRepeat: true) == .consumed)
    }
    for key in ["]", "[", "t", "/", "b", "f", "h", "y", "p", "?", "v", "x", "l"] {
        #expect(keys.interpret(KeyStroke(key)) == .consumed)
        #expect(!keys.isPending)
    }
    #expect(keys.interpret(KeyStroke("d", modifiers: .shift)) == .consumed)
    #expect(keys.interpret(nil) == .consumed)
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
        (KeyStroke("g"), .top), (KeyStroke("t"), .tab(.next)), (KeyStroke("t", modifiers: .shift), .tab(.previous)),
        (KeyStroke("q"), .consumed),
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
    state.setVisibleFiles([2])
    state.moveFile(by: 1)
    #expect(state.fileIndex == 2)
    state.moveFile(by: -1)
    #expect(state.fileIndex == 2)
    state.setVisibleFiles([0, 1, 2])
    state.selectFile(at: 0)
    let previous = state.revision
    state.moveFile(by: -1)
    #expect(state.revision == previous)
    state.moveFile(by: 1, visible: [0, 2])
    #expect(state.file == files[2] && state.revision != previous)
    state.setContent(.binary, for: previous)
    #expect(state.content == nil)
    state.setContent(.text(old: nil, new: "c"), for: state.revision)
    #expect(state.content == .text(old: nil, new: "c"))
    state.moveFile(by: 1)
    #expect(state.file == files[2])
    state.moveFile(by: -1)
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
    state.select(.range(from: "head", to: "new"))
    #expect(state.selection == .commit("head"))
}
