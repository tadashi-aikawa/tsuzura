import AppKit
import Carbon.HIToolbox
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor private func candidates(_ pane: PaneController) throws -> PathCompletionList {
    try #require(pane.view.subviews.compactMap { $0 as? PathCompletionList }.first)
}

@MainActor private func placeholder(_ pane: PaneController) throws -> String? {
    try #require(pane.view.subviews.compactMap { $0 as? PathField }.first).placeholderString
}

/// 候補の入力欄に語を入れ、目的の候補が選ばれるまで待つ。
@MainActor private func choose(_ query: String, path: String, in window: NSWindow, _ pane: PaneController) async throws {
    let input = try #require(window.firstResponder as? NSTextView)
    try #require(input.isFieldEditor && pane.isChoosingLocation)
    input.insertText(query, replacementRange: input.selectedRange())
    try await waitFor { pane.selectedLocationPreview?.entry.path == path }
}

@MainActor private func open(_ file: URL, from pane: PaneController, in window: NSWindow) async throws {
    try sendEditorKeys("i", in: window)
    let input = try #require(window.firstResponder as? NSTextView)
    input.insertText(file.path, replacementRange: input.selectedRange())
    try sendEditorKeys("\r", in: window)
    try await waitFor { !pane.isLoading && pane.previewEntry?.path == file.path }
    try sendEditorKeys("\r", in: window)
    try await waitFor { pane.fileEditor != nil }
}

@MainActor private func quickSwitch(_ key: String, in window: NSWindow) throws {
    window.sendEvent(try editorKeyEvent("j", .control, "\n", in: window))
    try sendEditorKeys(key, in: window)
}

@MainActor private func travel(forward: Bool, in window: NSWindow) throws {
    window.sendEvent(try editorKeyEvent(forward ? "i" : "o", .control, forward ? "\t" : "\u{0f}", in: window))
}

private func write(_ text: String, to root: URL, _ path: String) throws -> URL {
    let file = root.appending(path: path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct EditorSwitchTests {
    @Test func savedEditorSwitchesInPlaceAndTravelsBetweenFiles() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let first = try write((1...40).map { "一行 \($0)" }.joined(separator: "\n"), to: root, "src/first.md")
            let second = try write("a\nb\nc\nd", to: root, "lib/second.md")
            try await open(first, from: pane, in: window)
            try sendEditorKeys("30G", in: window)

            try quickSwitch("f", in: window)
            // 空欄のまま起点が決まっても、入力欄のフォーカスを失わない。
            try await waitFor { try status(pane).hasSuffix("　39 件") }
            #expect(try placeholder(pane) == "ファイルとフォルダを絞り込む")
            #expect(pane.isChoosingLocation && (window.firstResponder as? NSTextView)?.isFieldEditor == true)
            try await choose("second", path: second.path, in: window, pane)
            #expect(try candidates(pane).selectedCandidate?.displayPath == "lib/second.md")
            let list = try #require(try candidates(pane).documentView as? FileTableView)
            window.contentView?.layoutSubtreeIfNeeded()
            try await waitFor { mark(in: list, row: 0)?.stringValue == "?" }
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor?.file.url.path == second.path }
            #expect(browser.panes.count == 1 && window.firstResponder === pane.fileEditor?.textView)
            try sendEditorKeys("3G", in: window)

            // ファイル内のジャンプを使い切ってから前のファイルへ戻る。
            try travel(forward: false, in: window)
            #expect(pane.fileEditor?.file.url.path == second.path && pane.fileEditor?.model.row == 0)
            try travel(forward: false, in: window)
            try await waitFor { pane.fileEditor?.file.url.path == first.path }
            #expect(pane.fileEditor?.model.row == 29)
            try travel(forward: false, in: window)
            #expect(pane.fileEditor?.model.row == 0)
            try travel(forward: true, in: window)
            #expect(pane.fileEditor?.model.row == 29 && pane.fileEditor?.file.url.path == first.path)
            try travel(forward: true, in: window)
            try await waitFor { pane.fileEditor?.file.url.path == second.path }
            #expect(pane.fileEditor?.model.row == 0)
            try travel(forward: true, in: window)
            #expect(pane.fileEditor?.model.row == 2)

            // 未保存の間は前のファイルへ移らず、本文を残す。
            try sendEditorKeys("ggx", in: window)
            try travel(forward: false, in: window)
            try travel(forward: false, in: window)
            try travel(forward: false, in: window)
            #expect(pane.fileEditor?.file.url.path == second.path)
            #expect(try status(pane).contains("編集中のファイルを先に保存してください"))
            try sendEditorKeys("u:q\r", in: window)
            try await waitFor { !pane.isLoading }
            #expect(pane.directoryPath == second.deletingLastPathComponent().path && pane.previewEntry?.path == second.path)
        }
    }

    @Test func travelSkipsMissingFiles() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let files = try ["one", "two", "three"].map { try write($0, to: root, "\($0)/\($0).md") }
            try await open(files[0], from: pane, in: window)
            for file in files.dropFirst() {
                try quickSwitch("f", in: window)
                try await choose(file.lastPathComponent, path: file.path, in: window, pane)
                try sendEditorKeys("\r", in: window)
                try await waitFor { pane.fileEditor?.file.url.path == file.path }
            }
            try FileManager.default.removeItem(at: files[1])
            try travel(forward: false, in: window)
            try await waitFor { pane.fileEditor?.file.url.path == files[0].path }
            try FileManager.default.removeItem(at: files[2])
            try travel(forward: true, in: window)
            try await waitFor { try status(pane).contains("次のファイルを開けません") }
            #expect(pane.fileEditor?.file.url.path == files[0].path && browser.panes.count == 1)
        }
    }

    @Test func repeatedAndCountedTravelMatchesSingleSteps() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let files = try ["one", "two", "three", "four"].map { try write($0, to: root, "\($0)/\($0).md") }
            @MainActor func shows(_ index: Int) -> Bool { pane.fileJumpTask == nil && pane.fileEditor?.file.url.path == files[index].path }
            try await open(files[0], from: pane, in: window)
            for (index, file) in files.enumerated().dropFirst() {
                try quickSwitch("f", in: window)
                try await choose(file.lastPathComponent, path: file.path, in: window, pane)
                try sendEditorKeys("\r", in: window)
                try await waitFor { shows(index) }
            }
            // 読み込みを待たずに続けて入力しても、1回ずつ入力したときと同じだけ移る。
            for (forward, count, index) in [(false, 2, 1), (true, 5, 3), (false, 9, 0), (true, 3, 3)] {
                for _ in 0..<count { try travel(forward: forward, in: window) }
                try await waitFor { shows(index) }
            }
            try travel(forward: false, in: window)
            try travel(forward: true, in: window)
            try await waitFor { shows(3) }
            // 途中の消えたファイルは回数に数えない。
            try FileManager.default.removeItem(at: files[2])
            try sendEditorKeys("2", in: window)
            try travel(forward: false, in: window)
            try await waitFor { shows(0) }

            // 読み込み中にタブを移ったら取り消し、戻ったあとの入力へ持ち越さない。
            try sendEditorKeys(":tabnew\r", in: window)
            try sendEditorKeys("gT", in: window)
            try #require(browser.activePane === pane)
            try travel(forward: true, in: window)
            let task = try #require(pane.fileJumpTask)
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: UInt16(kVK_Tab))))
            #expect(browser.activePane !== pane && pane.fileJumpTask == nil)
            await task.value
            #expect(shows(0))
            try sendEditorKeys("gT", in: window)
            try travel(forward: true, in: window)
            try await waitFor { shows(1) }

            // 戻る先がすべて消えていても、続けて入力した逆方向の移動は受け付ける。
            try FileManager.default.removeItem(at: files[0])
            try travel(forward: false, in: window)
            try travel(forward: true, in: window)
            try await waitFor { shows(3) }
        }
    }

    @Test func graphSearchBeforeTheGraphArrivesListsSymbolicLinks() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let link = root.appending(component: "link.md")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(component: "34.txt"))
            try sendEditorKeys("gl", in: window)
            try await waitFor { browser.activePane.gitView != nil }
            let pane = browser.activePane
            try sendEditorKeys("f", in: window)
            try await choose("link", path: link.path, in: window, pane)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            #expect(browser.activePane.fileEditor == nil && browser.activePane.previewEntry?.path == link.path)
        }
    }

    @Test(arguments: [false, true])
    func graphSearchKeepsThePinnedBranchForSaving(switchesBeforeOpening: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(component: "34.txt")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            let first = try #require(view.graph?.commits.first { $0.parents.isEmpty }?.hash)
            try #require(view.selectCommit(first, pin: .branch("refs/heads/main")))
            await view.diffLoading?.value
            try sendEditorKeys("f", in: window)
            try await choose("34.txt", path: file.path, in: window, pane)
            if switchesBeforeOpening { try git(root, "switch", "-qc", "another") }
            let count = browser.panes.count
            try sendEditorKeys("\r", in: window)
            guard !switchesBeforeOpening else {
                try await waitFor { pane.statusMessage == "main のworktreeを確認できません" }
                #expect(browser.panes.count == count && !pane.isChoosingLocation)
                return
            }
            try await waitFor { browser.activePane.fileEditor != nil }
            let opened = browser.activePane
            #expect(opened.fileEditor?.file.gitReader?.expectedBranch == "refs/heads/main")
            // 同じパスを普通のファイルとして開き直したあとでも、戻ると保存先の条件が戻る。
            for name in ["33.txt", "34.txt"] {
                try quickSwitch("f", in: window)
                try await choose(name, path: root.appending(component: name).path, in: window, opened)
                try sendEditorKeys("\r", in: window)
                try await waitFor { opened.fileEditor?.file.url.lastPathComponent == name }
                #expect(opened.fileEditor?.file.gitReader == nil)
            }
            try sendEditorKeys("2", in: window)
            try travel(forward: false, in: window)
            try await waitFor { opened.fileEditor?.file.gitReader?.expectedBranch == "refs/heads/main" }
            #expect(opened.fileEditor?.file.url.path == file.path)
            try git(root, "switch", "-qc", "another")
            try sendEditorKeys("x:w!\r", in: window)
            try await waitFor { !opened.savingEditor && opened.statusMessage.contains("main のworktree") }
            #expect(opened.editorDirty)
            #expect(try String(contentsOf: file, encoding: .utf8) == "text")
        }
    }

    @Test func pullDuringConfirmationKeepsTheInput() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            _ = try await openGraph(browser, window)
            let pane = browser.activePane
            let operations = pane.operations, count = browser.panes.count
            try sendEditorKeys("f", in: window)
            try await choose("34.txt", path: root.appending(component: "34.txt").path, in: window, pane)
            try #require(operations.reserve("test", action: .pull))
            try sendEditorKeys("\r", in: window)
            try operations.beginPull(root)
            operations.finishSync("test", pullStarted: true, checkout: false, refresh: false)
            try await waitFor { try status(pane).contains("pullと重なったため開けません") }
            #expect(pane.isChoosingLocation && browser.panes.count == count)
        }
    }

    @Test func sharedEditorsTravelAndReopenHistoryInTheCurrentPane() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let first = browser.activePane
            let root = try repository(first)
            let file = root.appending(component: "34.txt")
            try await open(file, from: first, in: window)
            let left = try #require(first.fileEditor)
            try command("v", code: 9, in: window)
            let second = browser.activePane
            try await waitFor { !second.isLoading }
            try sendEditorKeys("\r", in: window)
            let right = try #require(second.fileEditor)
            try quickSwitch("r", in: window)
            try sendEditorKeys("\r", in: window)
            try await waitFor { !second.isChoosingLocation }
            #expect(browser.activePane === second && window.firstResponder === right.textView)
            try quickSwitch("f", in: window)
            let next = root.appending(component: "33.txt")
            try await choose("33.txt", path: next.path, in: window, second)
            try sendEditorKeys("\r", in: window)
            try await waitFor { second.fileEditor?.file.url.path == next.path }
            try travel(forward: false, in: window)
            try await waitFor { second.fileEditor?.file.url.path == file.path }
            #expect(browser.activePane === second)
            try sendEditorKeys("x", in: window)
            #expect(left.textView.string == "ext")
        }
    }

    @Test func modifiedEnterFindsAnEditorInAnotherTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let file = URL(filePath: pane.directoryPath).appending(component: "34.txt")
            try await open(file, from: pane, in: window)
            try sendEditorKeys(":tabnew\r", in: window)
            let listing = browser.activePane
            try await waitFor { listing !== pane && !listing.isLoading }
            try sendEditorKeys("f", in: window)
            try await choose("34.txt", path: file.path, in: window, listing)
            window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
            try await waitFor { browser.activePane === pane }
            #expect(browser.panes.count == 2 && !listing.isChoosingLocation)
        }
    }

    @Test func ignoredFileSearchesItsFolderAndUneditableFileOpensAListing() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try Data("build/\n".utf8).write(to: root.appending(component: ".gitignore"))
            let ignored = try write("x", to: root, "build/output.txt")
            let binary = root.appending(path: "build/image.bin")
            try Data([0, 1, 2]).write(to: binary)
            try await open(ignored, from: pane, in: window)
            try quickSwitch("f", in: window)
            try await choose("image", path: binary.path, in: window, pane)
            #expect(try candidates(pane).selectedCandidate?.displayPath == "image.bin")
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            #expect(browser.activePane.fileEditor == nil && browser.activePane.previewEntry?.path == binary.path)
            #expect(pane.fileEditor?.file.url.path == ignored.path)
        }
    }

    @Test func spaceOOpensTheFolderInPlaceOrInANewTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let file = try write("text", to: root, "src/file.txt")
            try await open(file, from: pane, in: window)
            try sendEditorKeys(" o", in: window)
            window.sendEvent(try editorKeyEvent("o", [], "o", isARepeat: true, in: window))
            #expect(pane.fileEditor == nil && window.firstResponder === pane.table && browser.panes.count == 1)
            #expect(pane.directoryPath == file.deletingLastPathComponent().path && pane.previewEntry?.path == file.path)

            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys("x o", in: window)
            let listing = browser.activePane
            try #require(listing !== pane)
            try await waitFor { !listing.isLoading }
            #expect(listing.directoryPath == file.deletingLastPathComponent().path && listing.previewEntry?.path == file.path)
            #expect(pane.fileEditor?.model.text == "ext" && pane.editorDirty)
        }
    }

    @Test func spaceOInGitEditorOpensTheEditedFolderInANewTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = try write("example", to: root, "src/example.txt")
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { graph.state.selectedPath == "src/example.txt" }
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys(" o", in: window)
            let listing = browser.activePane
            try #require(listing !== pane)
            try await waitFor { !listing.isLoading }
            #expect(listing.directoryPath == file.deletingLastPathComponent().path && listing.previewEntry?.path == file.path)
            #expect(pane.fileEditor != nil && pane.gitView === graph)
        }
    }

    @Test func gitEditorSwitchesOverTheGraphAndRestoresItsWorktree() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = try write("example", to: root, "src/example.txt")
            let other = root.appending(component: "34.txt")
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { graph.state.selectedPath == "src/example.txt" }
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            #expect(pane.fileEditor?.file.gitReader != nil)
            try quickSwitch("f", in: window)
            try await choose("34.txt", path: other.path, in: window, pane)
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor?.file.url.path == other.path }
            try travel(forward: false, in: window)
            try await waitFor { pane.fileEditor?.file.url.path == file.path }
            #expect(pane.fileEditor?.file.gitReader != nil && browser.activePane === pane)
            try sendEditorKeys(":q\r", in: window)
            #expect(pane.gitView === graph && window.firstResponder === graph)
        }
    }

    @Test func graphSearchesTheSelectedWorktree() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let side = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: side) }
            try git(root, "worktree", "add", "-q", "-b", "side", side.path)
            _ = try write("side", to: side, "only/side.md")
            let view = try await openGraph(browser, window)
            let pane = browser.activePane
            try sendEditorKeys("K", in: window)
            await view.diffLoading?.value
            try #require(view.state.selection?.isWorkingTree == true)
            try sendEditorKeys("f", in: window)
            let target = side.resolvingSymlinksInPath().path + "/only/side.md"
            #expect(try placeholder(pane) == "Gitルートの配下を絞り込む")
            try await choose("side.md", path: target, in: window, pane)
            #expect(try candidates(pane).selectedCandidate?.displayPath == "only/side.md")
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor?.file.url.path == target }
            #expect(browser.activePane !== pane && browser.activePane.gitView == nil)
        }
    }

    @Test(arguments: [NSEvent.ModifierFlags.command, .control], ["f", "i", "z", "r"])
    func modifiedEnterOpensTheListingChoiceOnTheRight(_ modifier: NSEvent.ModifierFlags, _ key: String) async throws {
        let visits = VisitedFolderStore()
        try await withBrowser(fixtureExtension: "txt", visitedFolders: visits, keyWindowCheck: { _ in true }) { browser, window in
            let pane = browser.activePane
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let file = try write("target", to: root, "folder/target.txt")
            let folder = file.deletingLastPathComponent()
            visits.record(folder.path)
            pane.operations.editorHistory.record(file.path)
            try sendEditorKeys(key, in: window)
            if key == "i" {
                let input = try #require(window.firstResponder as? NSTextView)
                input.insertText(folder.path, replacementRange: input.selectedRange())
            } else {
                try await choose(key == "z" ? "folder" : "target", path: key == "z" ? folder.path : file.path, in: window, pane)
            }
            let event = try editorKeyEvent("\r", modifier, "\r", in: window)
            if modifier == .command { #expect(window.performKeyEquivalent(with: event)) } else { window.sendEvent(event) }
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            let right = browser.activePane
            #expect(right.workspace === pane.workspace && browser.panes.count == 2 && !pane.isChoosingLocation)
            try await waitFor { right.directoryPath == folder.path && !right.isLoading }
            if key == "r" { try await waitFor { right.fileEditor?.file.url.path == file.path } }
            else { #expect(right.fileEditor == nil) }
            #expect(pane.directoryPath == root.path && window.firstResponder === right.preferredResponder)
            if key == "f" { #expect(right.previewEntry?.path == file.path) }
            // 離すまでの繰り返しで、開いたペインの項目を開かない。
            window.sendEvent(try editorKeyEvent("\r", modifier, "\r", isARepeat: true, in: window))
            #expect(browser.activePane === right && (right.fileEditor != nil) == (key == "r"))
        }
    }

    @Test func modifiedEnterKeepsTheUnsavedEditorOnTheLeft() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let file = try write("target", to: root, "folder/target.txt")
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys("x", in: window)
            try quickSwitch("f", in: window)
            try await choose("target", path: file.path, in: window, pane)
            window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
            try await waitFor { browser.activePane.fileEditor?.file.url.path == file.path }
            let right = browser.activePane
            #expect(right !== pane && right.workspace === pane.workspace && pane.fileEditor?.model.text == "ext")

            // すでに開いているファイルでは分割せず、そのエディターへ移る。
            try sendEditorKeys("\u{1b}", in: window)
            try quickSwitch("r", in: window)
            let first = try #require(pane.fileEditor?.file.url)
            try await choose(first.lastPathComponent, path: first.path, in: window, right)
            window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
            try await waitFor { browser.activePane === pane }
            #expect(browser.panes.count == 2 && !right.isChoosingLocation)
        }
    }

    @Test func modifiedEnterKeepsTheInputWhenThePaneCannotSplit() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let target = root.appending(component: "34.txt")
            window.setContentSize(NSSize(width: 550, height: 500))
            for git in [false, true] {
                if git {
                    window.setContentSize(NSSize(width: 1120, height: 700))
                    _ = try await openGraph(browser, window)
                }
                let pane = browser.activePane
                let count = browser.panes.count
                try sendEditorKeys("f", in: window)
                try await choose("34.txt", path: target.path, in: window, pane)
                window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
                try await waitFor { try status(pane).contains(git ? "Gitビューは分割できません" : "左右に分割する幅が足りません") }
                #expect(pane.isChoosingLocation && browser.panes.count == count)
                try sendEditorKeys("\u{1b}", in: window)
            }
        }
    }

    @Test(.enabled(if: GrepSearch.executable(command: nil, home: FileManager.default.homeDirectoryForCurrentUser) != nil))
    func modifiedEnterOpensTheGrepMatchOnTheRight() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            pane.grepCommand = GrepSearch.executable(command: nil, home: FileManager.default.homeDirectoryForCurrentUser)?.path
            let root = URL(filePath: pane.directoryPath, directoryHint: .isDirectory)
            let file = try write("a\nb\nneedle\n", to: root, "folder/target.txt")
            let size = window.contentLayoutRect.size
            window.setContentSize(NSSize(width: 550, height: 500))
            try sendEditorKeys("F", in: window)
            try await choose("needle", path: file.path, in: window, pane)
            // 検索が終わって件数を表示し直しても、分割を断った理由を残す。
            try await waitFor {
                window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
                return try status(pane).contains("左右に分割する幅が足りません　1 件")
            }
            #expect(pane.isChoosingLocation && browser.panes.count == 1)
            window.setContentSize(size)
            try await waitFor {
                window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
                return browser.activePane !== pane
            }
            #expect(browser.activePane.workspace === pane.workspace)
            #expect(browser.activePane.fileEditor?.file.url.path == file.path && browser.activePane.fileEditor?.model.row == 2)
        }
    }
}
