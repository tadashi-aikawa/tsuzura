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

    @Test func gfOpensThePathUnderTheCursorAndTravelsBack() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let target = try write("one\ntwo", to: root, "lib/my note.md")
            let sibling = try write("sibling", to: root, "src/sibling.md")
            let binary = root.appending(path: "lib/image.bin")
            try Data([0, 1, 2]).write(to: binary)
            let source = try write("""
                sibling.md
                `lib/my note.md` を開く
                https://example.com
                missing.md
                lib/image.bin
                lib
                ()
                """, to: root, "src/source.md")
            @MainActor func shows(_ file: URL) -> Bool { pane.fileJumpTask == nil && pane.fileEditor?.file.url.path == file.path }
            try await open(source, from: pane, in: window)

            // 相対パスは、編集中のファイルのフォルダ、作業ツリーのルートの順に探す。
            try sendEditorKeys("gf", in: window)
            window.sendEvent(try editorKeyEvent("f", [], "f", isARepeat: true, in: window))
            try await waitFor { shows(sibling) }
            window.sendEvent(try editorKeyEvent("f", [], "f", isARepeat: true, in: window))
            #expect(pane.fileEditor?.model.pending.isEmpty == true && browser.panes.count == 1)
            try travel(forward: false, in: window)
            try await waitFor { shows(source) }
            // 読み込みを待たずに Ctrl+O を入力しても、開いてから戻る。
            try sendEditorKeys("2Glgf", in: window)
            try travel(forward: false, in: window)
            try await waitFor { shows(source) && pane.fileEditor?.model.row == 1 }
            try travel(forward: true, in: window)
            try await waitFor { shows(target) }
            try travel(forward: false, in: window)
            try await waitFor { shows(source) }

            try sendEditorKeys("3Ggf", in: window)
            #expect(try status(pane).contains("URLは gx で開けます"))
            try sendEditorKeys("4Ggf", in: window)
            try await waitFor { try status(pane).contains("missing.md が見つかりません") }
            try sendEditorKeys("Ggf", in: window)
            #expect(try status(pane).contains("カーソルの位置にパスがありません"))
            // 待つ間に別のキーを入力したら開かない。
            try sendEditorKeys("gggf", in: window)
            let task = try #require(pane.fileJumpTask)
            try sendEditorKeys("j", in: window)
            await task.value
            #expect(shows(source) && pane.fileEditor?.model.row == 1)

            // 待つ間に外部の変更を読み直したら、古い本文のパスを開かない。
            try sendEditorKeys("gggf", in: window)
            let stale = try #require(pane.fileJumpTask)
            let editor = try #require(pane.fileEditor)
            editor.reload(editor.file)
            await stale.value
            #expect(shows(source) && pane.fileEditor === editor)

            // 編集できないファイルとフォルダは、新しいタブの一覧で開く。
            for (row, path) in [("5", binary.path), ("6", nil)] as [(String, String?)] {
                try sendEditorKeys(row + "Ggf", in: window)
                try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
                #expect(browser.activePane.directoryPath == root.appending(path: "lib").path && browser.activePane.fileEditor == nil)
                if let path { #expect(browser.activePane.previewEntry?.path == path) }
                try sendEditorKeys(":tabc\r", in: window)
                try #require(browser.activePane === pane)
            }

            // 未保存の本文は残し、新しいタブのエディターで開く。開いているファイルならそのエディターへ移る。
            try sendEditorKeys("GiX\u{1b}gggf", in: window)
            try await waitFor { browser.activePane !== pane && browser.activePane.fileEditor?.file.url.path == sibling.path }
            let opened = browser.activePane
            #expect(pane.editorDirty && shows(source))
            try sendEditorKeys("gTgf", in: window)
            try await waitFor { browser.activePane === opened }
            #expect(browser.panes.count == 2)
            try sendEditorKeys(":q\r", in: window)
            #expect(browser.panes.count == 1 && browser.activePane === pane)
        }
    }

    @Test func gfOpensWikiLinksInTheVaultAndTravelsBack() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let note = try write((1...100).map { $0 == 80 ? "## 決めたこと" : "行 \($0)" }.joined(separator: "\n"),
                                 to: root, "projects/ノート.md")
            let near = try write("near", to: root, "notes/same.md")
            let far = try write("# 先頭\n\n# 見出し", to: root, "archive/same.md")
            let image = root.appending(path: "images/face.webp")
            try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: false)
            try Data([0, 1, 2]).write(to: image)
            let source = try write("""
                詳細は [[ノート|別名]] を参照
                [[projects/ノート#決めたこと|別名]]
                [[ノート#無い見出し]]
                [[same#見出し]]
                [[無いノート]]
                [[../../ノート]]
                ![[face.webp]]
                [[#末尾]]
                same.md [[ノート]]
                # 末尾
                """, to: root, "notes/source.md")
            @MainActor func shows(_ file: URL, row: Int) -> Bool {
                pane.fileJumpTask == nil && pane.fileEditor?.file.url.path == file.path && pane.fileEditor?.model.row == row
            }
            @MainActor func back(to row: Int) async throws {
                try travel(forward: false, in: window)
                try await waitFor { shows(source, row: row) }
            }
            try await open(source, from: pane, in: window)

            // Vaultの外では、これまでと同じく編集中のフォルダと作業ツリーのルートからパスとして探す。
            try sendEditorKeys("9Gf[lgf", in: window)
            try await waitFor { try status(pane).contains("ノート が見つかりません") }
            #expect(shows(source, row: 8))
            try FileManager.default.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)

            // 別名の上でも開き、1回の Ctrl+O で戻る。長押しでは続けて実行しない。
            try sendEditorKeys("ggf|lgf", in: window)
            window.sendEvent(try editorKeyEvent("f", [], "f", isARepeat: true, in: window))
            try await waitFor { shows(note, row: 0) }
            #expect(browser.panes.count == 1 && pane.fileEditor?.model.pending.isEmpty == true)
            try await back(to: 0)
            // 見出しの行へ移る。見つからなければ先頭。
            try sendEditorKeys("2Gllgf", in: window)
            try await waitFor { shows(note, row: 79) }
            #expect(try showsCursorWithMargin(pane))
            try await back(to: 1)
            try sendEditorKeys("3Gllgf", in: window)
            try await waitFor { shows(note, row: 0) }
            try await back(to: 2)

            // 同じ名前のファイルが複数あれば、近い順の候補から選ぶ。Escで元の本文へ戻る。
            for cancels in [true, false] {
                try sendEditorKeys("4Gllgf", in: window)
                try await waitFor { pane.isChoosingLocation }
                let list = try candidates(pane)
                #expect(list.numberOfCandidates == 2 && list.selectedPath == near.path)
                #expect(list.selectedCandidate?.displayPath == "notes/same.md")
                #expect(try placeholder(pane) == "同じ名前のファイルを絞り込む")
                #expect(try status(pane).contains("same に当たるファイルが 2 件あります"))
                if cancels {
                    try sendEditorKeys("\u{1b}", in: window)
                    try await waitFor { !pane.isChoosingLocation && !pane.isLoading }
                    #expect(shows(source, row: 3) && window.firstResponder === pane.fileEditor?.textView)
                }
            }
            try await choose("arch", path: far.path, in: window, pane)
            try sendEditorKeys("\r", in: window)
            try await waitFor { shows(far, row: 2) }
            #expect(browser.panes.count == 1)
            try await back(to: 3)

            // 見つからないリンクとVaultの外は、開かずに理由を出す。新しいノートも作らない。
            try sendEditorKeys("5Gllgf", in: window)
            try await waitFor { try status(pane).contains("無いノート がVaultに見つかりません") }
            try sendEditorKeys("6Gllgf", in: window)
            try await waitFor { try status(pane).contains("../../ノート はVaultの外を指しています") }
            #expect(shows(source, row: 5) && browser.panes.count == 1)
            #expect(try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path).sorted()
                == ["same.md", "source.md"])

            // 同じファイルの見出しへは、開き直さずに移る。
            let editor = pane.fileEditor
            try sendEditorKeys("8Gllgf", in: window)
            try await waitFor { shows(source, row: 9) }
            #expect(pane.fileEditor === editor)
            try await back(to: 7)
            // `[[` の外では、同じ行にWikiリンクがあってもパスを開く。
            try sendEditorKeys("9G0gf", in: window)
            try await waitFor { shows(near, row: 0) }
            try await back(to: 8)

            // 編集できないファイルは、パスで開いたときと同じく新しいタブの一覧で示す。
            try sendEditorKeys("7Glllgf", in: window)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            #expect(browser.activePane.fileEditor == nil && browser.activePane.previewEntry?.path == image.path)
            try sendEditorKeys(":tabc\r", in: window)
            try #require(browser.activePane === pane)

            // 未保存の本文は残し、新しいタブの見出しの行で開く。開いているエディターでは未保存の本文から見出しを探す。
            try sendEditorKeys("GoX\u{1b}2Gllgf", in: window)
            try await waitFor { browser.activePane !== pane && browser.activePane.fileEditor?.model.row == 79 }
            let opened = browser.activePane
            #expect(pane.editorDirty && opened.fileEditor?.file.url.path == note.path)
            try sendEditorKeys("ggOX\u{1b}gTgf", in: window)
            try await waitFor { browser.activePane === opened && opened.fileEditor?.model.row == 80 }
            #expect(opened.editorDirty && browser.panes.count == 2)
        }
    }

    @Test func wikiLinksNeverOpenFilesOutsideTheVault() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let fm = FileManager.default
            let vault = root.appending(component: "vault")
            let outside = try write("外", to: root, "外.md")
            let near = try write("near", to: root, "vault/a/same.md")
            _ = try write("far", to: root, "vault/b/same.md")
            let lines = try write((1...30).map { "行 \($0)" }.joined(separator: "\n"), to: root, "vault/a/lines.md")
            try fm.createDirectory(at: vault.appending(component: ".obsidian"), withIntermediateDirectories: false)
            // 同じ名前の通常ファイルでVaultの外とみなすと、`../../外.md` をパスとして開いてしまう。
            _ = try write("", to: root, "vault/a/.obsidian")
            _ = try write("秘密", to: root, "vault/.hidden/secret.md")
            let source = try write("[[../../外.md]]\n[[same]]\n[[lines.md:12]]\n[[.hidden/secret]]", to: root, "vault/a/source.md")
            @MainActor func shows(_ file: URL, row: Int) -> Bool {
                pane.fileJumpTask == nil && pane.fileEditor?.file.url.path == file.path && pane.fileEditor?.model.row == row
            }
            try await open(source, from: pane, in: window)
            try sendEditorKeys("llgf", in: window)
            try await waitFor { try status(pane).contains("../../外.md はVaultの外を指しています") }
            try sendEditorKeys("4Gllgf", in: window)
            try await waitFor { try status(pane).contains(".hidden/secret がVaultに見つかりません") }
            #expect(shows(source, row: 3))

            // 行番号の付いたパスは、gf では先頭、gF ではその行で開く。
            for (key, row) in [("f", 0), ("F", 11)] {
                try sendEditorKeys("3G0llg" + key, in: window)
                try await waitFor { shows(lines, row: row) }
                try travel(forward: false, in: window)
                try await waitFor { shows(source, row: 2) }
            }

            // 候補を出している間に外へのシンボリックリンクへ替わったら、開かずに理由を出し、候補を残す。
            try sendEditorKeys("2G0llgf", in: window)
            try await waitFor { pane.isChoosingLocation }
            #expect(try candidates(pane).selectedPath == near.path)
            try fm.removeItem(at: near)
            try fm.createSymbolicLink(at: near, withDestinationURL: outside)
            for (query, modifiers) in [("", []), ("a/", .control)] as [(String, NSEvent.ModifierFlags)] {
                if !query.isEmpty { try await choose(query, path: near.path, in: window, pane) }
                #expect(try status(pane).contains("same に当たるファイルが 2 件あります"))
                window.sendEvent(try editorKeyEvent("\r", modifiers, "\r", in: window))
                try await waitFor { try status(pane).contains("same は、探したあとにファイルが変わったため開けません") }
                #expect(pane.isChoosingLocation && browser.panes.count == 1 && shows(source, row: 1))
            }

            // Vaultのルートそのものが、外のフォルダへのシンボリックリンクへ替わったとき。
            try sendEditorKeys("\u{1b}", in: window)
            try await waitFor { !pane.isChoosingLocation && !pane.isLoading }
            try fm.removeItem(at: near)
            _ = try write("near", to: root, "vault/a/same.md")
            _ = try write("外", to: root, "other/a/same.md")
            try sendEditorKeys("gf", in: window)
            try await waitFor { pane.isChoosingLocation }
            #expect(try candidates(pane).selectedPath == near.path)
            try fm.moveItem(at: vault, to: root.appending(component: "vault-old"))
            try fm.createSymbolicLink(at: vault, withDestinationURL: root.appending(component: "other"))
            try sendEditorKeys("\r", in: window)
            try await waitFor { try status(pane).contains("same は、探したあとにファイルが変わったため開けません") }
            #expect(pane.isChoosingLocation && browser.panes.count == 1 && shows(source, row: 1))
        }
    }

    /// 見出しを探している間に移動先の本文が変わったら、古い本文の行ではなく、探し直した行へ移る。
    @Test func wikiHeadingsAreSearchedAgainWhenTheTargetChanges() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try FileManager.default.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
            @MainActor func body(_ lines: Int) -> String { String(repeating: "行\n", count: lines) + "# 見出し\n後" }
            let file = try write(body(30), to: root, "a/same.md")
            _ = try write("別", to: root, "b/same.md")
            let source = try write("[[./same#見出し]]\n[[same#見出し]]", to: root, "a/source.md")
            try sendEditorKeys("t", in: window)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            let other = browser.activePane
            try await open(file, from: other, in: window)
            let target = try #require(other.fileEditor)
            try sendEditorKeys("gT", in: window)
            try #require(browser.activePane === pane)
            try await open(source, from: pane, in: window)

            var searches: [Int?] = [], change: (@MainActor () async throws -> Void)?
            pane.findHeading = { link, text in
                let line = link.headingLine(in: text)
                searches.append(line)
                let work = change
                change = nil
                do { try await work?() } catch { Issue.record(error) }
                return line
            }
            @MainActor func follow(choosing: Bool, from old: Int, to new: Int) async throws {
                searches = []
                try sendEditorKeys(choosing ? "2G0llgf" : "gg0llgf", in: window)
                if choosing {
                    try await waitFor { pane.isChoosingLocation }
                    #expect(try candidates(pane).selectedPath == file.path && searches.isEmpty)
                    try sendEditorKeys("\r", in: window)
                }
                try await waitFor { browser.activePane === other }
                #expect(searches == [old, new] && target.model.row == new - 1, "\(searches) \(target.model.row)")
                try sendEditorKeys("gT", in: window)
                try #require(browser.activePane === pane && pane.fileEditor?.file.url.path == source.path)
            }
            // 1件に決まったときと、候補を確定したとき。外部の変更を読み直すと、モデルが替わる。
            for (choosing, lines) in [(false, 30), (true, 40)] {
                let before = target.model
                change = {
                    _ = try write(body(lines + 10), to: root, "a/same.md")
                    other.applicationDidBecomeActive()
                    try await waitFor { target.model !== before }
                }
                try await follow(choosing: choosing, from: lines + 1, to: lines + 11)
            }
            // 同じモデルのまま本文だけが変わったとき。
            let before = target.model
            change = { for key in "ggdd" { _ = target.key(key) } }
            try await follow(choosing: false, from: 51, to: 50)
            #expect(target.model === before && other.editorDirty)
        }
    }

    @Test func wikiHeadingsInTheSameFileWorkWhenTheTextIsSharedUnderAnotherName() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try FileManager.default.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
            let first = try write("[[#末尾]]\n" + String(repeating: "行\n", count: 20) + "# 末尾", to: root, "a.md")
            let second = root.appending(component: "b.md")
            try FileManager.default.linkItem(at: first, to: second)
            try sendEditorKeys("t", in: window)
            try await waitFor { browser.activePane !== pane && !browser.activePane.isLoading }
            let other = browser.activePane
            try await open(first, from: other, in: window)
            try sendEditorKeys("gT", in: window)
            try #require(browser.activePane === pane)
            try await open(second, from: pane, in: window)
            let editor = try #require(pane.fileEditor)
            try #require(editor.document === other.fileEditor?.document && editor.displayURL.path == second.path)
            try #require(editor.file.url.path == first.path)
            try sendEditorKeys("llgf", in: window)
            try await waitFor { pane.fileJumpTask == nil && editor.model.row != 0 }
            #expect(editor.model.row == 21 && browser.activePane === pane && other.fileEditor?.model.row == 0)
        }
    }

    @Test func gfReadsDoubleBracketsAsPathsOutsideMarkdown() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            try FileManager.default.createDirectory(at: root.appending(component: ".obsidian"), withIntermediateDirectories: false)
            let target = try write("a", to: root, "a.txt")
            let script = try write("[[ -f a.txt ]]", to: root, "run.sh")
            try await open(script, from: pane, in: window)
            try sendEditorKeys("fagf", in: window)
            try await waitFor { pane.fileJumpTask == nil && pane.fileEditor?.file.url.path == target.path }
        }
    }

    /// カーソル行が、ペインの上下の端から余裕を残した位置に見えている。
    private func showsCursorWithMargin(_ pane: PaneController) throws -> Bool {
        let editor = try #require(pane.fileEditor)
        let clip = editor.scrollView.contentView.bounds
        let line = try #require(editor.textView.lineFragment(at: editor.model.cursor))
        let margin = CGFloat(VimEditor.scrollContext) * line.height - 1
        return line.minY - clip.minY >= margin && clip.maxY - line.maxY >= margin
    }

    @Test func capitalGFOpensThePathAtTheLineAndTravelsBack() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let long = try write((1...400).map { "line \($0)" }.joined(separator: "\n") + "\n", to: root, "lib/long.md")
            let source = try write("""
                lib/long.md:200
                lib/long.md:300:5
                lib/long.md
                ../lib/long.md:9999
                missing.md:3
                source.md:2
                """, to: root, "src/source.md")
            @MainActor func shows(_ file: URL, row: Int) -> Bool {
                pane.fileJumpTask == nil && pane.fileEditor?.file.url.path == file.path && pane.fileEditor?.model.row == row
            }
            try await open(source, from: pane, in: window)

            // 相対パスは gf と同じ順に探す。長押しでは続けて実行しない。
            try sendEditorKeys("gF", in: window)
            try await waitFor { shows(long, row: 199) }
            #expect(try showsCursorWithMargin(pane))
            #expect(browser.panes.count == 1 && !pane.editorDirty)
            // 1回の Ctrl+O で元の行へ戻り、Ctrl+I で指定した行へ進む。
            try travel(forward: false, in: window)
            try await waitFor { shows(source, row: 0) }
            try travel(forward: true, in: window)
            try await waitFor { shows(long, row: 199) }
            try travel(forward: false, in: window)
            try await waitFor { shows(source, row: 0) }

            // 桁は読み捨て、行が無ければ gf と同じ、行が多すぎれば最後の行へ移る。
            for (row, target) in [(1, 299), (2, 0), (3, 399)] {
                try sendEditorKeys("\(row + 1)GgF", in: window)
                try await waitFor { shows(long, row: target) }
                try travel(forward: false, in: window)
                try await waitFor { shows(source, row: row) }
            }
            // gf は行を見ない。
            try sendEditorKeys("gggf", in: window)
            try await waitFor { shows(long, row: 0) }
            try travel(forward: false, in: window)
            try await waitFor { shows(source, row: 0) }

            try sendEditorKeys("5GgF", in: window)
            try await waitFor { try status(pane).contains("missing.md が見つかりません") }
            #expect(shows(source, row: 4))

            // 編集中のファイル自身なら、本文を変えずにその行へ移る。Ctrl+O で戻れる。
            try sendEditorKeys("6GgF", in: window)
            try await waitFor { shows(source, row: 1) }
            try travel(forward: false, in: window)
            #expect(shows(source, row: 5))

            // 未保存の本文は残し、新しいタブで指定の行を開く。
            try sendEditorKeys("ggOX\u{1b}jgF", in: window)
            try await waitFor { browser.activePane !== pane && browser.activePane.fileEditor?.model.row == 199 }
            let opened = browser.activePane
            #expect(pane.editorDirty && opened.fileEditor?.file.url.path == long.path)
            #expect(try showsCursorWithMargin(opened))
            // 開いているエディターへ移るときは、そこにある未保存の変更も残す。
            try sendEditorKeys("x", in: window)
            let edited = opened.fileEditor?.model.text
            try sendEditorKeys("gTjgF", in: window)
            try await waitFor { browser.activePane === opened && opened.fileEditor?.model.row == 299 }
            #expect(opened.editorDirty && opened.fileEditor?.model.text == edited && browser.panes.count == 2)
            #expect(try showsCursorWithMargin(opened))
            try travel(forward: false, in: window)
            #expect(opened.fileEditor?.model.row == 199)
        }
    }

    @Test func editURLsOpenTheFileAtTheLine() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let lines = (1...400).map { "line \($0)" }
            let long = try write(lines.joined(separator: "\n"), to: root, "lib/long.md")
            let binary = root.appending(path: "lib/image.bin")
            try Data([0, 1, 2]).write(to: binary)

            browser.open(.edit(long.path, line: 200))
            try await waitFor { pane.fileEditor?.model.row == 199 }
            let editor = try #require(pane.fileEditor)
            #expect(try showsCursorWithMargin(pane))

            // 開いているエディターでは本文を変えずにカーソルだけを移し、Ctrl+O で戻れる。
            try sendEditorKeys("x", in: window)
            browser.open(.edit(long.path, line: 9999))
            await pane.externalOpenTask?.value
            #expect(pane.fileEditor === editor && editor.model.row == 399 && pane.editorDirty)
            #expect(editor.model.text.contains("\nine 200\n"))
            try travel(forward: false, in: window)
            #expect(editor.model.row == 199)
            // 行の指定が無ければ、カーソルを動かさない。
            browser.open(.edit(long.path))
            await pane.externalOpenTask?.value
            #expect(editor.model.row == 199 && pane.editorDirty)

            // 別のタブの一覧で受けても、開いているエディターへ移る。
            try sendEditorKeys(":tabnew\r", in: window)
            let listing = browser.activePane
            try #require(listing !== pane)
            try await waitFor { !listing.isLoading }
            browser.open(.edit(long.path, line: 300))
            try await waitFor { browser.activePane === pane && editor.model.row == 299 }
            #expect(pane.editorDirty && listing.fileEditor == nil)
            #expect(try showsCursorWithMargin(pane))
            try sendEditorKeys("gt", in: window)

            // 編集できないファイルは、行を捨ててカーソルを合わせるだけ。
            browser.open(.edit(binary.path, line: 3))
            try await waitFor { try status(listing).contains("このファイルはエディターで開けません") }
            #expect(listing.fileEditor == nil && listing.previewEntry?.path == binary.path)
        }
    }

    @Test func editURLsOpenTheLineFromTheGraph() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let long = try write((1...400).map { "line \($0)" }.joined(separator: "\n"), to: root, "lib/long.md")
            _ = try await openGraph(browser, window)
            let graph = browser.activePane
            browser.open(.edit(long.path, line: 200))
            try await waitFor { browser.activePane.fileEditor?.model.row == 199 }
            let opened = browser.activePane
            #expect(opened !== graph)
            #expect(try showsCursorWithMargin(opened))
            try sendEditorKeys("gT", in: window)
            try #require(browser.activePane === graph)
            browser.open(.edit(long.path, line: 300))
            try await waitFor { browser.activePane === opened && opened.fileEditor?.model.row == 299 }
        }
    }

    /// 入力の途中で行つきのURLが届いても、打っていない文字を本文に足さない。
    @Test(arguments: [false, true], [false, true])
    func editURLsKeepTheTextWhileTyping(fromGraph: Bool, shared: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let file = try write("  one\ntwo\n  three\nfour", to: root, "src/a.txt")
            if fromGraph {
                let graph = try await openGraph(browser, window)
                try await waitFor { graph.state.selectedPath == "src/a.txt" }
                try sendEditorKeys("\r", in: window)
                try await waitFor { browser.activePane.fileEditor != nil }
            } else {
                try await open(file, from: browser.activePane, in: window)
            }
            let pane = browser.activePane
            let editor = try #require(pane.fileEditor)
            #expect((pane.gitView != nil) == fromGraph)
            let other = try write("1\n2\n3", to: root, "lib/b.txt")
            let another = try write("1\n2\n3", to: root, "lib/c.txt")
            if shared {
                try sendEditorKeys(":tabnew\r", in: window)
                let listing = browser.activePane
                try await waitFor { !listing.isLoading && listing.previewEntry?.path == file.path }
                try sendEditorKeys("\r", in: window)
                try await waitFor { listing.fileEditor != nil }
                while browser.activePane !== pane { try sendEditorKeys("gT", in: window) }
                try #require(editor.document.views.count == 2)
            }

            for keys in ["3iX", "3oX", "3ix\u{7f}", "o", "3o", "vj", "Vj", "2d", "3", "\"", "/tw", ":3"] {
                try sendEditorKeys("gg" + keys, in: window)
                let text = editor.model.text, inserting = editor.model.mode == .insert
                browser.open(.edit(file.path, line: 3))
                await pane.externalOpenTask?.value
                #expect(browser.activePane === pane && pane.fileEditor === editor, "\(keys)")
                #expect(editor.model.text == text && editor.textView.string == text, "\(keys)")
                #expect(editor.model.row == 2 && editor.model.mode == (inserting ? .insert : .normal), "\(keys)")
                #expect(window.firstResponder === editor.textView, "\(keys)")
                // 続けて打った文字は、移った行に1回だけ入る。
                if inserting {
                    try sendEditorKeys("Y\u{1b}", in: window)
                    #expect(editor.model.text.count(where: { $0 == "Y" }) == 1 && editor.model.row == 2, "\(keys)")
                    try sendEditorKeys("u", in: window)
                }
                #expect(!editor.model.dirty, "\(keys)")
            }

            // シンボリックリンクで届いても同じ。一覧から開いたエディターは別のファイルと同じく移動を止める。
            let alias = root.appending(path: "lib/alias.txt")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
            try sendEditorKeys("gg3iX", in: window)
            let typed = editor.model.text
            browser.open(.edit(alias.path, line: 3))
            await pane.externalOpenTask?.value
            #expect(browser.activePane === pane && pane.fileEditor === editor && editor.model.mode == .insert)
            #expect(editor.model.text == typed && editor.model.row == (fromGraph ? 2 : 0))
            try sendEditorKeys("\u{1b}u", in: window)
            #expect(!editor.model.dirty)

            // 別のファイルのURLでは、一覧から開いたエディターは移動を止める。Gitビューのエディターは、打った分だけを残して離れる。
            var opened: [String: FileEditorView] = [:]
            for keys in ["3iX", "3oX", "o"] {
                for request in [ExternalOpenRequest.edit(other.path, line: 2), .edit(other.path, line: 3), .edit(another.path), .reveal(another.path)] {
                    try sendEditorKeys("gg" + keys, in: window)
                    let text = editor.model.text
                    browser.open(request)
                    await pane.externalOpenTask?.value
                    #expect((browser.activePane !== pane) == fromGraph)
                    if fromGraph {
                        switch request {
                        case .edit(let path, let line):
                            // 初めてのファイルはエディターが開くまで待つ。2回目からは、同じエディターへ移る。
                            try await waitFor { browser.activePane.fileEditor?.file.url.path == path }
                            let reached = try #require(browser.activePane.fileEditor)
                            #expect(opened[path] == nil || opened[path] === reached, "\(keys)")
                            opened[path] = reached
                            if let line { #expect(reached.model.row == line - 1, "\(keys)") }
                            #expect(window.firstResponder === reached.textView, "\(keys)")
                        case .reveal(let path):
                            try await waitFor { !browser.activePane.isLoading && browser.activePane.previewEntry?.path == path }
                            #expect(browser.activePane.fileEditor == nil)
                        case .view: Issue.record("このテストではメディアを開かない")
                        }
                    }
                    #expect(pane.fileEditor === editor && editor.model.text == text && editor.textView.string == text, "\(keys)")
                    #expect(editor.model.mode == (fromGraph && shared ? .normal : .insert))
                    while browser.activePane !== pane { try sendEditorKeys("gT", in: window) }
                    if editor.model.mode == .insert { try sendEditorKeys("\u{1b}", in: window) }
                    try sendEditorKeys("u", in: window)
                    #expect(!editor.model.dirty, "\(keys)")
                }
            }
            #expect(opened.count == (fromGraph ? 2 : 0))
        }
    }

    @Test func activationReloadKeepsTheRequestedLine() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let lines = (1...400).map { "line \($0)" }
            let long = try write(lines.joined(separator: "\n"), to: root, "lib/long.md")
            browser.open(.edit(long.path))
            try await waitFor { pane.fileEditor != nil }
            let editor = try #require(pane.fileEditor)

            // 開いているファイルを外で書き換えてから行を指定すると、読み直しは後から届く。
            _ = try write((["added"] + lines + ["last"]).joined(separator: "\n"), to: root, "lib/long.md")
            browser.open(.edit(long.path, line: 200))
            await pane.externalOpenTask?.value
            #expect(editor.model.row == 199)
            pane.applicationDidBecomeActive()
            try await waitFor { editor.model.lineCount == 402 }
            #expect(editor.model.row == 199 && editor.model.text.hasPrefix("added\n"))
            #expect(try showsCursorWithMargin(pane))

            // カーソルを動かしたあとは、今までどおり文字の位置を保つ。
            try sendEditorKeys("j", in: window)
            let offset = editor.model.cursor
            _ = try write((["added", "more"] + lines).joined(separator: "\n"), to: root, "lib/long.md")
            pane.applicationDidBecomeActive()
            try await waitFor { editor.model.text.hasPrefix("added\nmore\n") }
            #expect(editor.model.cursor == offset)
        }
    }

    @Test func gxInTheEditorOpensPathsAndURLsInTheDefaultApplication() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let source = try write("https://example.com/a を見る\n34.txt\nsrc\nmissing.md\na b.txt", to: root, "src/source.md")
            let spaced = try write("text", to: root, "src/a b.txt")
            var opened: [URL] = []
            pane.openExternally = { opened.append($0) }
            try await open(source, from: pane, in: window)
            try sendEditorKeys("gx", in: window)
            window.sendEvent(try editorKeyEvent("x", [], "x", isARepeat: true, in: window))
            #expect(opened.map(\.absoluteString) == ["https://example.com/a"])
            try sendEditorKeys("jgx", in: window)
            try await waitFor { opened.count == 2 }
            try sendEditorKeys("jgx", in: window)
            try await waitFor { opened.count == 3 }
            try sendEditorKeys("jgx", in: window)
            try await waitFor { try status(pane).contains("missing.md が見つかりません") }
            // 空白を含む名前は選択して開ける。
            try sendEditorKeys("jVgx", in: window)
            try await waitFor { opened.count == 4 }
            #expect(opened.dropFirst().map(\.path) == [root.appending(component: "34.txt").path,
                                                       root.appending(component: "src").path, spaced.path])
            #expect(pane.fileEditor?.file.url.path == source.path && !pane.editorDirty && browser.panes.count == 1)
            #expect(pane.fileEditor?.model.mode == .normal)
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
            try quickSwitch("f", in: window)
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
            try quickSwitch("f", in: window)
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
            try quickSwitch("f", in: window)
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

    @Test(arguments: [":q\r", ":wq\r", "xZZ", "xZQ"])
    func quittingAFileOpenedFromTheGraphClosesItsTab(_ keys: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let first = root.appending(component: "33.txt"), second = root.appending(component: "34.txt")
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try quickSwitch("f", in: window)
            try await choose("33.txt", path: first.path, in: window, pane)
            try sendEditorKeys("\r", in: window)
            try await waitFor { browser.activePane.fileEditor?.file.url.path == first.path }
            let opened = browser.activePane
            #expect(opened !== pane && browser.panes.count == 3)
            // 同じペインで切り替えても、一覧を通していないことは変わらない。
            try quickSwitch("f", in: window)
            try await choose("34.txt", path: second.path, in: window, opened)
            try sendEditorKeys("\r", in: window)
            try await waitFor { opened.fileEditor?.file.url.path == second.path }

            try sendEditorKeys(keys, in: window)
            try await waitFor { browser.panes.count == 2 }
            #expect(browser.activePane === pane && pane.gitView === graph && window.firstResponder === graph)
            if keys == ":q\r" {
                // 閉じたキーを長押ししても、元のタブでは何も開かない。
                window.sendEvent(try editorKeyEvent("\r", [], "\r", isARepeat: true, in: window))
                #expect(browser.panes.count == 2 && pane.fileEditor == nil)
            }
        }
    }

    @Test func quittingReturnsToTheUnsavedEditorOrKeepsTheListingInTheLastTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let target = root.appending(component: "34.txt")
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys("x", in: window)
            for last in [false, true] {
                try quickSwitch("f", in: window)
                try await choose("34.txt", path: target.path, in: window, pane)
                try sendEditorKeys("\r", in: window)
                try await waitFor { browser.activePane.fileEditor?.file.url.path == target.path }
                let opened = browser.activePane
                if last {
                    try sendEditorKeys("gT:q!\rgt", in: window)
                    try sendEditorKeys("gT:tabc\r", in: window)
                    try await waitFor { browser.panes.count == 1 }
                    #expect(browser.activePane === opened && opened.fileEditor != nil)
                }
                // 未保存なら閉じない。
                try sendEditorKeys("x:q\r", in: window)
                #expect(browser.activePane === opened && opened.fileEditor != nil)
                try sendEditorKeys(":q!\r", in: window)
                if last {
                    #expect(browser.activePane === opened && opened.fileEditor == nil && window.firstResponder === opened.table)
                    try await waitFor { !opened.isLoading }
                    #expect(opened.previewEntry?.path == target.path)
                } else {
                    #expect(browser.panes.count == 1 && browser.activePane === pane)
                    #expect(pane.editorDirty && window.firstResponder === pane.fileEditor?.textView)
                }
            }
        }
    }

    @Test func quittingTheRightPaneKeepsTheOtherPaneUntilItShowsAListing() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let target = root.appending(component: "34.txt")
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            for listed in [false, true] {
                try quickSwitch("f", in: window)
                try await choose("34.txt", path: target.path, in: window, pane)
                window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
                try await waitFor { browser.activePane.fileEditor?.file.url.path == target.path }
                let right = browser.activePane
                #expect(right !== pane && right.workspace === pane.workspace)
                if listed {
                    // 一覧を表示したあとは、開き直したファイルを閉じても一覧へ戻る。
                    try sendEditorKeys(" o", in: window)
                    try await waitFor { !right.isLoading && right.previewEntry?.path == target.path }
                    #expect(right.fileEditor == nil && browser.panes.count == 2)
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { right.fileEditor != nil }
                }
                try sendEditorKeys(":q\r", in: window)
                #expect(browser.panes.count == (listed ? 2 : 1) && browser.activePane === (listed ? right : pane))
                #expect(pane.fileEditor != nil && (!listed || right.fileEditor == nil))
            }
        }
    }

    @Test(arguments: [("\r", "\r"), ("s", "\u{13}")])
    func quittingAFileSplitFromTheListingClosesItsPane(_ key: String, _ characters: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let listing = browser.activePane
            // 2回目は、同じファイルを先に開いたエディターと本文を共有する。
            for shared in [false, true] {
                if shared {
                    try sendEditorKeys("t", in: window)
                    try await waitFor { !browser.activePane.isLoading }
                    try sendEditorKeys("\r", in: window)
                    try await waitFor { browser.activePane.fileEditor != nil }
                    try sendEditorKeys("gT", in: window)
                    try #require(browser.activePane === listing)
                }
                let count = browser.panes.count
                window.sendEvent(try editorKeyEvent(key, .control, characters, in: window))
                try await waitFor { browser.activePane !== listing && browser.activePane.fileEditor != nil }
                #expect(browser.panes.count == count + 1)
                try sendEditorKeys(":q\r", in: window)
                #expect(browser.panes.count == count && browser.activePane === listing)
                #expect(listing.fileEditor == nil && window.firstResponder === listing.table)
            }
        }
    }

    /// 同じファイルをほかのタブでも編集していれば、未保存でも閉じて、変更はそちらに残す。
    @Test(arguments: [":q\r", ":wq\r", "ZQ"])
    func quittingASharedFileClosesItsPaneAndKeepsTheOtherEditor(_ keys: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let target = try repository(pane).appending(component: "34.txt")
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            try quickSwitch("f", in: window)
            try await choose("34.txt", path: target.path, in: window, pane)
            window.sendEvent(try editorKeyEvent("\r", .control, "\r", in: window))
            try await waitFor { browser.activePane.fileEditor?.file.url.path == target.path }
            let right = browser.activePane
            try sendEditorKeys("x:tabnew\r", in: window)
            let other = browser.activePane
            try await waitFor { !other.isLoading }
            try sendEditorKeys("\r", in: window)
            let editor = try #require(other.fileEditor)
            #expect(editor.model.text == "ext" && other.editorDirty)

            try sendEditorKeys("gT", in: window)
            try #require(browser.activePane === right)
            try sendEditorKeys(keys, in: window)
            try await waitFor { browser.panes.count == 2 }
            #expect(browser.activePane === pane && window.firstResponder === pane.fileEditor?.textView)
            #expect(other.fileEditor === editor && editor.model.text == "ext" && other.editorDirty == (keys != ":wq\r"))
            // 一覧から開いた側は、最後のエディターになっても一覧へ戻る。
            try sendEditorKeys("gt:q!\r", in: window)
            #expect(browser.panes.count == 2 && browser.activePane === other && other.fileEditor == nil)
        }
    }

    /// 保存を待つ間に移った先のペインやタブを、閉じずに操作中のまま残す。
    @Test(arguments: [false, true]) func savingAndQuittingInTheBackgroundKeepsTheActivePane(tab: Bool) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            let root = try repository(pane)
            let target = root.appending(component: "34.txt")
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            if tab { try sendEditorKeys("x", in: window) }
            try quickSwitch("f", in: window)
            try await choose("34.txt", path: target.path, in: window, pane)
            window.sendEvent(try editorKeyEvent("\r", tab ? [] : .control, "\r", in: window))
            try await waitFor { browser.activePane.fileEditor?.file.url.path == target.path }
            let opened = browser.activePane
            try sendEditorKeys("x:wq\r", in: window)
            #expect(opened.savingEditor)
            #expect(pane.focusOpenEditor?(try #require(pane.fileEditor?.file.url), nil) === pane)
            #expect(browser.activePane === pane && opened.savingEditor)
            try await waitFor { browser.panes.count == 1 }
            #expect(browser.activePane === pane && pane.fileEditor != nil && window.firstResponder === pane.fileEditor?.textView)
            #expect(try String(contentsOf: target, encoding: .utf8) == "ext")
        }
    }

    @Test func quittingAnExternalFileOpenedOverTheGraphClosesItsTab() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            let listing = browser.activePane
            _ = try await openGraph(browser, window)
            let pane = browser.activePane
            pane.open(path: root.appending(component: "34.txt").path, edit: true)
            try await waitFor { browser.activePane.fileEditor != nil }
            try sendEditorKeys(":q\r", in: window)
            #expect(browser.panes.count == 2 && browser.activePane === pane)

            // 一覧で受けたファイルでは、その一覧を残す。
            try sendEditorKeys("gT", in: window)
            listing.open(path: root.appending(component: "34.txt").path, edit: true)
            try await waitFor { listing.fileEditor != nil }
            try sendEditorKeys(":q\r", in: window)
            #expect(browser.panes.count == 2 && browser.activePane === listing && listing.fileEditor == nil)
        }
    }

    @Test(arguments: ["ZZ", "ZQ"]) func shiftZClosesTheListingAndTheGraphOnce(_ keys: String) async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            _ = try repository(pane)
            let second = try #require(keys.last).lowercased()
            let hold = { (key: String) in
                for _ in 0..<3 {
                    window.sendEvent(try editorKeyEvent(key, .shift, key.uppercased(), isARepeat: true, in: window))
                }
            }
            try sendEditorKeys("tt", in: window)
            #expect(browser.panes.count == 3)
            // 1打目の長押しでは閉じず、2打目の長押しで残りのタブを閉じない。
            try sendEditorKeys("Z", in: window)
            try hold("z")
            #expect(browser.panes.count == 3)
            try sendEditorKeys(String(keys.suffix(1)), in: window)
            try hold(second)
            #expect(browser.panes.count == 2)

            try sendEditorKeys("gT", in: window)
            try await waitFor { !browser.activePane.isLoading }
            _ = try await openGraph(browser, window)
            #expect(browser.panes.count == 3)
            try sendEditorKeys(keys, in: window)
            try hold(second)
            #expect(browser.panes.count == 2 && browser.activePane === pane && pane.gitView == nil)
        }
    }

    @Test func holdingShiftZKeepsTheEditorAndItsUnsavedText() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let pane = browser.activePane
            try sendEditorKeys("\r", in: window)
            try await waitFor { pane.fileEditor != nil }
            for count in ["", "2"] {
                try sendEditorKeys("x" + count + "Z", in: window)
                for _ in 0..<3 { window.sendEvent(try editorKeyEvent("z", .shift, "Z", isARepeat: true, in: window)) }
                #expect(pane.fileEditor != nil && pane.editorDirty && !pane.savingEditor)
                try sendEditorKeys("\u{1b}", in: window)
            }
            // : の入力では、同じ文字の繰り返しを受け付ける。
            try sendEditorKeys(":Z", in: window)
            window.sendEvent(try editorKeyEvent("z", .shift, "Z", isARepeat: true, in: window))
            #expect(pane.fileEditor?.model.pending == ":ZZ")
        }
    }

    @Test func shiftZEnteredWhileOpeningFromTheGraphIsForgotten() async throws {
        try await withBrowser(fixtureExtension: "txt") { browser, window in
            let root = try repository(browser.activePane)
            _ = try write("example", to: root, "src/example.txt")
            let graph = try await openGraph(browser, window)
            let pane = browser.activePane
            try await waitFor { graph.state.selectedPath == "src/example.txt" }
            try sendEditorKeys("\rZ", in: window)
            #expect(pane.fileEditor == nil && graph.keys.isPending)
            try await waitFor { pane.fileEditor != nil }
            try sendEditorKeys(":q\rZ", in: window)
            #expect(browser.activePane === pane && pane.gitView === graph && pane.fileEditor == nil)
            try sendEditorKeys("Z", in: window)
            #expect(browser.activePane !== pane)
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
            try quickSwitch("f", in: window)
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
                if git { try quickSwitch("f", in: window) }
                else { try sendEditorKeys("f", in: window) }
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
