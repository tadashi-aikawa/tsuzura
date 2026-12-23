import Foundation
import Testing
@testable import TsuzuraCore

@Test func autoFetchFoldersRequireExplicitDirectories() async throws {
    try await withWorkspace { root, _, home in
        let url = root.appending(component: "config.toml")
        func load(_ setting: String) throws -> TsuzuraConfig {
            try Data("[git]\n\(setting)\n[appearance]\nmode = 'light'".utf8).write(to: url)
            return try TsuzuraConfig.load(from: url, home: home)
        }
        #expect(try load("").autoFetchFolders.isEmpty)
        let link = home.appending(component: "repos")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let config = try load("auto_fetch_folders = ['~/repos', '\(home.path)']")
        #expect(config.errors.isEmpty)
        #expect(config.autoFetchFolders.map(\.path) == [root, home].map { $0.resolvingSymlinksInPath().path })
        for invalid in ["true", "['/']", "['~/repos', 'rel']", "['~/../']", "['~/missing']", "[123]"] {
            let rejected = try load("auto_fetch_folders = \(invalid)")
            #expect(rejected.autoFetchFolders.isEmpty)
            #expect(rejected.errors.count == 1)
            #expect(rejected.appearance == .light)
        }
    }
}

@Test func configLoadsFontFamiliesInOrderAndKeepsValidEntries() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        let toml = """
        [fonts]
        editor = { family = [" Menlo ", "Hiragino Sans"], size = 16 }
        list = { family = ["", "Helvetica", 42, "Hiragino Sans"] }
        preview = { family = [], size = 15 }
        git_diff = { family = ["Monaco"] }
        """
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.fonts == [
            .editor: .init(families: ["Menlo", "Hiragino Sans"], size: 16),
            .list: .init(families: ["Helvetica", "Hiragino Sans"]),
            .preview: .init(size: 15), .gitDiff: .init(family: "Monaco"),
        ])
        let errors = config.errors.map(\.localizedDescription)
        #expect(errors.count == 3)
        #expect(errors.contains { $0.contains("list.family の1件目") })
        #expect(errors.contains { $0.contains("list.family の3件目") })
        #expect(errors.contains { $0.contains("preview.family") })
    }
}

@Test func configLoadsIndependentFonts() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        let toml = """
        [fonts]
        editor = { family = " Menlo ", size = 16 }
        list = { size = 15.5 }
        preview = { family = "Monaco" }
        markdown = { size = 32 }
        git_diff = { size = 8 }
        git_sidebar = { size = 14 }
        git_graph = { size = 17 }
        unknown = false
        """
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.errors.isEmpty)
        #expect(config.fonts == [
            .editor: .init(family: "Menlo", size: 16), .list: .init(size: 15.5),
            .preview: .init(family: "Monaco"), .markdown: .init(size: 32),
            .gitDiff: .init(size: 8), .gitSidebar: .init(size: 14), .gitGraph: .init(size: 17),
        ])
    }
}

@Test(arguments: ["nan", "inf", "-inf", "0", "32.1", "true", "\"16\""])
func invalidFontFieldsKeepValidSiblings(_ invalid: String) async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        let toml = """
        [fonts]
        editor = { family = "Menlo", size = \(invalid) }
        list = { family = " ", size = 16 }
        git_graph = 12
        [appearance]
        mode = "dark"
        """
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.fonts == [.editor: .init(family: "Menlo"), .list: .init(size: 16)])
        #expect(config.appearance == .dark)
        #expect(config.errors.count == 3)
    }
}

@Test func missingConfigUsesDefaultsWithoutCreatingAFile() async throws {
    try await withWorkspace { home, _, _ in
        let url = TsuzuraConfig.fileURL(in: home)
        #expect(url.path == home.path + "/.config/tsuzura/config.toml")
        let config = try TsuzuraConfig.load(from: url, home: home)
        #expect(config.appearance == .system)
        #expect(config.globalHotKey == nil)
        #expect(!FileManager.default.fileExists(atPath: home.appending(component: ".config").path))
    }
}

@Test(arguments: [
    ("[appearance]\nmode = \"dark\"", TsuzuraConfig.Appearance.dark),
    ("[appearance]\nmode = \"light\"", .light),
    ("[appearance]\nmode = \"system\"", .system),
    ("[appearance]\nunknown = true", .system),
    ("[hotkey]\nglobal = \"ctrl+f\"", .system),
])
func configLoadsAppearance(_ toml: String, expected: TsuzuraConfig.Appearance) async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.appearance == expected)
        #expect(config.errors.isEmpty)
    }
}

@Test(arguments: ["appearance = true", "[appearance]\nmode = 42", "[appearance]\nmode = \"night\""])
func invalidAppearanceKeepsOtherSettings(_ toml: String) async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data("\(toml)\n[hotkey]\nglobal = \"ctrl+f\"".utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.appearance == .system)
        #expect(config.globalHotKey == GlobalHotKey("ctrl+f"))
        #expect(config.errors.count == 1)
        #expect(config.errors.first?.localizedDescription.contains("[appearance]") == true)
    }
}

@Test(arguments: ["", "global = \"ctrl+f\"", "[hotkey]\nunknown = \"ctrl+f\""])
func configWithoutHotKeySettingUsesDefaults(_ toml: String) async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.globalHotKey == nil)
    }
}

@Test(arguments: [false, true])
func configLoadsGlobalHotKeyAndIgnoresUnknownKeys(symlink: Bool) async throws {
    try await withWorkspace { home, _, _ in
        let url = TsuzuraConfig.fileURL(in: home)
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = symlink ? home.appending(component: "linked.toml") : url
        let toml = """
        [hotkey]
        global = "ctrl+f"
        unknown = true
        [unused]
        global = 42
        """
        try Data(toml.utf8).write(to: source)
        if symlink { try manager.createSymbolicLink(at: url, withDestinationURL: source) }
        let hotKey = try #require(TsuzuraConfig.load(from: url, home: home).globalHotKey)
        #expect(hotKey.key == .character("f") && hotKey.modifiers == .control)
    }
}

@Test func configRejectsBrokenSymlink() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        let missingTarget = root.appending(component: "missing.toml")
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: missingTarget)
        #expect(throws: TsuzuraConfig.LoadError.file(path: "~/config.toml", reason: "シンボリックリンクのリンク先がありません")) {
            try TsuzuraConfig.load(from: url, home: root)
        }
    }
}

@Test func configRejectsUnreadableFile() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data("[hotkey]\nglobal = \"ctrl+f\"".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(throws: TsuzuraConfig.LoadError.file(path: "~/config.toml", reason: "読み取り権限がありません")) {
            try TsuzuraConfig.load(from: url, home: root)
        }
    }
}

@Test func configRejectsDirectory() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(throws: TsuzuraConfig.LoadError.file(path: "~/config.toml", reason: "パスがフォルダです")) {
            try TsuzuraConfig.load(from: url, home: root)
        }
    }
}

@Test func configSyntaxErrorIncludesLineAndParserDescription() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data("# comment\n[hotkey".utf8).write(to: url)
        do {
            _ = try TsuzuraConfig.load(from: url, home: root)
            Issue.record("TOMLの構文エラーが返りませんでした")
        } catch {
            #expect(error.localizedDescription.hasPrefix("設定ファイルを読めません: ~/config.toml: TOMLの2行目: "))
            #expect(error.localizedDescription.contains("Error while parsing table header"))
        }
    }
}

@Test func configRejectsNonTableHotkeySection() async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data("hotkey = true".utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.errors == [.file(path: "~/config.toml", reason: "[hotkey] がテーブルではありません")])
    }
}

@Test(arguments: ["[hotkey]\nglobal = 42", "[hotkey]\nglobal = \"shift+f\"", "[hotkey]\nglobal = \"\""])
func configRejectsInvalidGlobalHotKey(_ toml: String) async throws {
    try await withWorkspace { root, _, _ in
        let url = root.appending(component: "config.toml")
        try Data(toml.utf8).write(to: url)
        let config = try TsuzuraConfig.load(from: url, home: root)
        #expect(config.errors == [.invalidGlobalHotKey])
    }
}
