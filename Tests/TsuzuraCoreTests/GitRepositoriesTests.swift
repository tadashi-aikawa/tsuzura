import Foundation
import Testing
@testable import TsuzuraCore

@Test func gitRepositoryParentsExpandHomeAndKeepOtherSettings() async throws {
    try await withWorkspace { home, _, _ in
        let file = home.appending(component: "config.toml")
        try Data("""
        [git]
        repository_parents = ["~/git", "relative", 3, "/tmp/projects"]
        [[git.authors]]
        name = "Taro"
        image = "~/taro.webp"
        """.utf8).write(to: file)
        let config = try TsuzuraConfig.load(from: file, home: home)
        #expect(config.gitRepositoryParents.map(\.path) == [home.path + "/git", "/tmp/projects"])
        #expect(config.errors.count == 2)
        #expect(config.gitAuthors.count == 1)
        try Data("[git]\nrepository_parents = '/tmp'".utf8).write(to: file)
        let invalid = try TsuzuraConfig.load(from: file, home: home)
        #expect(invalid.gitRepositoryParents.isEmpty && invalid.errors.count == 1)
    }
}

@Test func gitRepositoriesRankViewsBeforeFoldersAndOnlyScanDirectChildren() async throws {
    try await withWorkspace { home, _, _ in
        let manager = FileManager.default
        func make(_ path: String) throws -> URL {
            let directory = home.appending(path: path, directoryHint: .isDirectory)
            try manager.createDirectory(at: directory.appending(component: ".git"), withIntermediateDirectories: true)
            return directory
        }
        let parent = home.appending(component: "src")
        let current = try make("src/current")
        let previous = try make("src/previous")
        let other = try make("other/project")
        let visited = try make("visited/project")
        let nested = visited.appending(component: "docs", directoryHint: .isDirectory)
        try manager.createDirectory(at: nested, withIntermediateDirectories: false)
        let unseen = try make("src/new")
        _ = try make("src/group/hidden")
        let alias = parent.appending(component: "alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: previous)
        var folders = VisitedFolders()
        folders.record(nested.path, at: Date())
        let link = home.appending(component: "link", directoryHint: .isDirectory)
        try manager.createSymbolicLink(at: link, withDestinationURL: parent)
        let missing = home.appending(component: "missing")
        let history = [current.path, previous.path, missing.path, alias.path, other.path]
        let list = try await GitRepositories.load(history: history, folders: folders, parents: [missing, link])
            .ordered(history: history, views: [], excluding: current.resolvingSymlinksInPath())
        #expect(list.unreadableParents == [missing])
        let all = list.candidates(matching: "", home: home.path)
        #expect(all.map(\.path) == [previous.path, other.path, visited.path, link.path + "/new"])
        if GitWorktree.executable() != nil {
            let reader = try await list.open(link.path + "/new")
            #expect(reader.worktreeRoot.path == unseen.resolvingSymlinksInPath().path)
        }
        #expect(all.allSatisfy { $0.isGitRoot })
        #expect(list.candidates(matching: "visited proj", home: home.path).map(\.displayPath) == ["~/visited/project"])
    }
}

@Test func gitRepositoriesFilterBeforeLimitingAndNeverOpenAnOuterRepository() async throws {
    try await withWorkspace { home, _, _ in
        let manager = FileManager.default
        try manager.createDirectory(at: home.appending(component: ".git"), withIntermediateDirectories: false)
        for i in 0...55 {
            try manager.createDirectory(at: home.appending(path: "repo\(i)/.git"), withIntermediateDirectories: true)
        }
        let list = try await GitRepositories.load(history: [], folders: VisitedFolders(), parents: [home])
        #expect(list.candidates(matching: "", home: home.path).count == 50)
        let target = try #require(list.candidates(matching: "repo55", home: home.path).first)
        #expect(target.path == home.path + "/repo55")
        try manager.removeItem(at: home.appending(path: "repo55/.git"))
        if GitWorktree.executable() != nil {
            await #expect(throws: GitViewError.noWorktree) { _ = try await list.open(target.path) }
        }
    }
}
