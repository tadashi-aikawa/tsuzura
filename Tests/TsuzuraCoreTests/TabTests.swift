import Foundation
import Testing
@testable import TsuzuraCore

@Test func tabsInsertOnTheRightWrapAndPreferTheLeftWhenClosing() {
    var tabs = TabList(first: "A")
    tabs.insert("C")
    tabs.previous()
    tabs.insert("B")
    #expect(tabs.items == ["A", "B", "C"])
    #expect(tabs.active == "B")
    tabs.close(at: tabs.selectedIndex)
    #expect(tabs.active == "A")
    tabs.previous()
    #expect(tabs.active == "C")
    tabs.next()
    #expect(tabs.active == "A")
    tabs.select(1)
    #expect(tabs.active == "C")
    tabs.select(0)
    tabs.close(at: 0)
    tabs.close(at: 0)
    #expect(tabs.items == ["C"] && tabs.active == "C")
}

@Test(arguments: [
    (["~/a/one.md", "~/a/two.md"], [nil, nil]),
    (["~/a/CLAUDE.md", "~/b/two.md", "~/c/CLAUDE.md"], ["a", nil, "c"]),
    // 親フォルダ名も同じなら、違いが出る階層までさかのぼる。
    (["~/a/src/index.ts", "~/b/src/index.ts", "~/b/lib/index.ts"], ["a/src", "b/src", "lib"]),
    (["~/x.md", "~/a/x.md", "/x.md", "/a/x.md"], ["~", "~/a", "/", "/a"]),
    (["~/src/x.md", "~/a/src/x.md"], ["~/src", "a/src"]),
    // 同じファイルどうしは見分けようがないので添えない。
    (["~/a/x.md", "~/a/x.md"], [nil, nil]),
    (["~/a/X.md", "~/b/x.md"], [nil, nil]),
    ([], []),
] as [([String], [String?])])
func foldersDistinguishFilesWithTheSameName(paths: [String], folders: [String?]) {
    #expect(distinguishingFolders(of: paths) == folders)
}

@Test func movingAndClosingTabsPreservesTheSelectedItem() {
    var tabs = TabList(first: "A")
    tabs.insert("B")
    tabs.insert("C")
    tabs.moveSelected(to: 0)
    #expect(tabs.items == ["C", "A", "B"] && tabs.active == "C")
    tabs.next()
    #expect(tabs.active == "A")
    tabs.moveSelected(to: 2)
    #expect(tabs.items == ["C", "B", "A"] && tabs.active == "A")
    tabs.previous()
    tabs.moveSelected(to: -1)
    tabs.moveSelected(to: 3)
    #expect(tabs.items == ["C", "B", "A"] && tabs.active == "B")
    tabs.close(at: 2)
    #expect(tabs.active == "B" && tabs.selectedIndex == 1)
    tabs.close(at: 0)
    #expect(tabs.items == ["B"] && tabs.active == "B")
}

@Test func tabKeysRespectSelectionTextEntryAndPendingReads() throws {
    let t = KeyStroke("t"), shifted = KeyStroke("t", modifiers: .shift), g = KeyStroke("g")
    #expect(PaneKeys.interpret(t, after: [], mode: .navigation, isSelecting: true) == .command(.tab(.new)))
    #expect(PaneKeys.interpret(t, after: [], mode: .textEntry) == .unhandled)
    #expect(PaneKeys.interpret(t, after: [g], mode: .textEntry) == .unhandled)
    #expect(PaneKeys.interpret(shifted, after: [g], mode: .navigation, isSelecting: true) == .command(.tab(.previous)))
    #expect(TabCommand.shortcut(KeyStroke("t", modifiers: .command)) == .new)
    #expect(TabCommand.shortcut(KeyStroke("t", modifiers: [.command, .shift])) == .reopen)
    #expect(TabCommand.shortcut(KeyStroke("]", modifiers: [.command, .shift])) == .next)
    #expect(TabCommand.shortcut(KeyStroke("[", modifiers: [.command, .shift])) == .previous)
    #expect(TabCommand.shortcut(KeyStroke("[", modifiers: .command)) == nil)
    for number in 1...9 {
        #expect(TabCommand.shortcut(KeyStroke(String(number), modifiers: .command)) == .number(number))
    }
    #expect(TabCommand.shortcut(KeyStroke("0", modifiers: .command)) == nil)
    #expect(TabCommand.shortcut(KeyStroke("1", modifiers: [.command, .shift])) == nil)
    #expect(TabCommand.shortcut(KeyStroke("1")) == nil)

    let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    var pane = PaneState(directory: folder, fileSystem: LocalFileSystem { _ in throw CocoaError(.featureUnsupported) })
    let request = pane.beginReload()
    let read = try #require(request)
    #expect(pane.interpret(g) == .pending([g]))
    #expect(pane.interpret(t) == .command(.tab(.next)))
    guard case .tab(.next) = pane.handle(.tab(.next)) else { Issue.record("読み込み中にgtを破棄した"); return }
    #expect(pane.interpret(g) == .pending([g]))
    pane.apply(read.load())
    #expect(pane.interpret(shifted) == .command(.tab(.previous)))

    let child = folder.appending(component: "child", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    let navigation = pane.navigate(to: .directory(child))
    pane.apply(navigation.load())
    guard case .readHistory(let history) = pane.handle(.back) else { Issue.record("履歴を戻れない"); return }
    #expect(pane.interpret(g) == .pending([g]))
    _ = pane.apply(history.load())
    #expect(pane.interpret(t) == .command(.tab(.next)))
}

@Test func tabCommandsInListAndEditor() {
    for (text, action) in [("tabnew", TabCommand.new), ("tabc", .close)] {
        var keys = PanePrefixKeys()
        let editor = VimEditor("abc")
        for character in ":" + text {
            #expect(keys.interpret(KeyStroke(String(character)), mode: .navigation) == .consumed)
            #expect(editor.key(character) == nil)
        }
        #expect(keys.commandLine == ":" + text)
        #expect(keys.interpret(KeyStroke("\r"), mode: .navigation) == .paneCommand(.tab(action)))
        #expect(editor.key("\r") == .tab(action))
    }
    let editor = VimEditor("abc")
    editor.key("g")
    #expect(editor.key("t") == .tab(.next))
    editor.key("g")
    #expect(editor.key("T") == .tab(.previous))
    for character in "2gtvgT\u{1b}igt" { #expect(editor.key(character) == nil) }
    #expect(editor.text == "gtabc")
}
