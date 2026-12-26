import AppKit
import TsuzuraCore

@MainActor struct ListApplications {
    var preferred: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    var candidates: (URL) -> [URL] = { NSWorkspace.shared.urlsForApplications(toOpen: $0) }
    var name: (URL) -> String = { FileManager.default.displayName(atPath: $0.path) }
    var icon: (URL) -> NSImage = { NSWorkspace.shared.icon(forFile: $0.path) }
    var open: (URL, URL) -> Void = { file, app in
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
            if error != nil { Task { @MainActor in NSSound.beep() } }
        }
    }
    var reveal: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }

    func addOpenWith(to menu: ShortcutMenu, file: URL, enabled: Bool, open: @escaping @MainActor (URL) -> Void) {
        let item = menu.addItem(withTitle: "このアプリで開く", action: nil, keyEquivalent: "")
        item.isEnabled = false
        guard enabled else { return }
        let first = preferred(file)
        // 既定がない場合だけ、親項目を無効にするか決めるために候補の有無を先に調べる。
        let fallback = first == nil ? candidates(file) : nil
        guard fallback?.isEmpty != true else { return }
        let submenu = ShortcutMenu(title: item.title)
        submenu.populateOnFirstOpen = { menu in
            @MainActor func add(_ url: URL, title: String) {
                let image = icon(url).copy() as? NSImage
                image?.size = NSSize(width: 16, height: 16)
                menu.addCommand(title) { open(url) }.image = image
            }
            var seen = Set<URL>()
            if let first {
                seen.insert(first.standardizedFileURL)
                add(first, title: name(first))
            }
            let others = (fallback ?? candidates(file)).filter { seen.insert($0.standardizedFileURL).inserted }
                .map { (url: $0, title: name($0)) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if first != nil && !others.isEmpty { menu.addItem(.separator()) }
            for app in others { add(app.url, title: app.title) }
        }
        item.submenu = submenu
        item.isEnabled = true
    }
}

@MainActor enum ListContextMenu {
    static func make(entry: FileEntry?, state: PaneState, inGit: Bool, applications: ListApplications,
                     canReveal: Bool, enabled: (PaneCommand) -> Bool, perform: @escaping @MainActor (PaneCommand) -> Void,
                     open: @escaping @MainActor (URL) -> Void, reveal: @escaping @MainActor () -> Void) -> ShortcutMenu {
        let menu = ShortcutMenu(title: "")
        func add(_ title: String, _ keys: ListShortcut, _ command: PaneCommand,
                 checked: Bool = false, to parent: ShortcutMenu? = nil) {
            let item = (parent ?? menu).addCommand(title, vim: keys.vim, keyEquivalent: keys.key,
                modifiers: keys.modifiers, enabled: enabled(command)) { perform(command) }
            item.state = checked ? .on : .off
        }
        if let entry {
            let selecting = state.isSelecting
            add("開く", .open, .open)
            add("右に開く", .right, .openInSplit(.columns))
            add("下に開く", .down, .openInSplit(.rows))
            add("既定のアプリで開く", .external, .openExternally)
            applications.addOpenWith(to: menu, file: entry.url, enabled: enabled(.openExternally), open: open)
            menu.addItem(.separator())
            add("切り取り", .cut, .cut)
            add("コピー", selecting ? .copySelected : .copy, .copy)
            add("貼り付け", .paste, .paste)
            menu.addItem(.separator())
            // 選択モードでは y の1打でコピーするので、yf などのキーは使えない。
            add("名前をコピー", selecting ? .none : .name, .copyPath(.name))
            add("絶対パスをコピー", selecting ? .none : .absolute, .copyPath(.absolute))
            if inGit { add("相対パスをコピー", selecting ? .none : .relative, .copyPath(.gitRelative)) }
            menu.addItem(.separator())
            add("名前を変更", .rename, .rename)
            add("ゴミ箱に入れる", selecting ? .trashSelected : .trash, .trash)
        } else {
            add("新規作成", .create, .create)
            add("新規フォルダ", .folder, .createFolder)
            add("貼り付け", .paste, .paste)
            menu.addItem(.separator())
            let sort = ShortcutMenu(title: "並べ替え")
            let item = menu.addItem(withTitle: sort.title, action: nil, keyEquivalent: "")
            item.submenu = sort
            item.isEnabled = enabled(.sort(.standard))
            add("標準", .standard, .sort(.standard), checked: state.sortOrder == .standard, to: sort)
            add("更新の新しい順", .newest, .sort(.newestFirst), checked: state.sortOrder == .newestFirst, to: sort)
            add("更新の古い順", .oldest, .sort(.oldestFirst), checked: state.sortOrder == .oldestFirst, to: sort)
            add("隠しファイルを表示", .hidden, .toggleHidden, checked: state.showsHiddenFiles)
        }
        menu.addItem(.separator())
        menu.addCommand("Finderで表示", enabled: canReveal, perform: reveal)
        return menu
    }
}
