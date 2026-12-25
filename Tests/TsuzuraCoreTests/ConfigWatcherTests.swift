import Foundation
import Testing
@testable import TsuzuraCore

private actor Loads {
    private(set) var all: [ConfigWatcher.Load] = []

    private(set) var failures: [String?] = []

    func append(_ update: ConfigWatcher.Update) {
        all.append(update.load)
        failures.append(update.watchFailure)
    }

    /// `count` 件目が届くのを待つ。
    func wait(for count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> ConfigWatcher.Load {
        let deadline = ContinuousClock.now + .seconds(15)
        while all.count < count {
            try #require(ContinuousClock.now < deadline, "\(all.count)/\(count)件", sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(5))
        }
        return all[count - 1]
    }

    /// 最新の1件がこの大きさになるのを待つ。途中で届く件数は決まらない。
    func wait(forSize expected: Double, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try all.last.map(size) != .some(expected) {
            try #require(ContinuousClock.now < deadline, "\(expected)が届かない", sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private func size(_ load: ConfigWatcher.Load) throws -> Double? { try load.get()?.fonts[.editor]?.size }

private func text(_ size: Int) -> Data { Data("[fonts]\neditor = { size = \(size) }\n".utf8) }

private func withWatcher(delay: DispatchTimeInterval = .milliseconds(50), system: ConfigWatcher.System = ConfigWatcher.System(),
                         prepare: (URL) throws -> Void = { _ in },
                         _ test: (URL, Loads) async throws -> Void) async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    try prepare(root)
    let watcher = ConfigWatcher(url: TsuzuraConfig.fileURL(in: root), home: root, delay: delay, system: system)
    let loads = Loads()
    let task = Task { for await update in watcher.updates { await loads.append(update) } }
    defer { task.cancel() }
    try await test(root, loads)
}

private func makeFolder(_ root: URL) throws {
    try FileManager.default.createDirectory(at: root.appending(path: ".config/tsuzura"), withIntermediateDirectories: true)
}

@Test func configWatcherReadsEverySaveIncludingReplacedFiles() async throws {
    try await withWatcher(prepare: { root in
        try makeFolder(root)
        try text(10).write(to: TsuzuraConfig.fileURL(in: root))
    }) { root, loads in
        let url = TsuzuraConfig.fileURL(in: root)
        #expect(try size(try await loads.wait(for: 1)) == 10)
        // 同じファイルへの上書きと、別名で書いてからの置き換えを、交互に2回ずつ。
        for (i, options) in [Data.WritingOptions.atomic, [], .atomic, []].enumerated() {
            try text(11 + i).write(to: url, options: options)
            #expect(try size(try await loads.wait(for: i + 2)) == Double(11 + i))
        }
        try FileManager.default.removeItem(at: url)
        #expect(try await loads.wait(for: 6).get() == nil)
        try text(20).write(to: url)
        #expect(try size(try await loads.wait(for: 7)) == 20)
        // フォルダごと消して作り直しても、監視を続ける。
        try FileManager.default.removeItem(at: url.deletingLastPathComponent())
        #expect(try await loads.wait(for: 8).get() == nil)
        try makeFolder(root)
        try text(21).write(to: url)
        #expect(try size(try await loads.wait(for: 9)) == 21)
    }
}

@Test func configWatcherWaitsForAConfigCreatedLater() async throws {
    try await withWatcher { root, loads in
        #expect(try await loads.wait(for: 1).get() == nil)
        try makeFolder(root)
        try text(12).write(to: TsuzuraConfig.fileURL(in: root))
        #expect(try size(try await loads.wait(for: 2)) == 12)
    }
}

@Test func configWatcherReadsOnceAfterConsecutiveSaves() async throws {
    try await withWatcher(delay: .milliseconds(500), prepare: { root in
        try makeFolder(root)
        try text(10).write(to: TsuzuraConfig.fileURL(in: root))
    }) { root, loads in
        _ = try await loads.wait(for: 1)
        for i in 11...20 {
            try text(i).write(to: TsuzuraConfig.fileURL(in: root), options: i.isMultiple(of: 2) ? .atomic : [])
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try size(try await loads.wait(for: 2)) == 20)
        try await Task.sleep(for: .milliseconds(800))
        #expect(await loads.all.count == 2)
    }
}

@Test func configWatcherIgnoresOtherFilesInTheSameFolder() async throws {
    try await withWatcher(prepare: makeFolder) { root, loads in
        _ = try await loads.wait(for: 1)
        let other = TsuzuraConfig.fileURL(in: root).deletingLastPathComponent().appending(component: "memo.txt")
        try Data("memo".utf8).write(to: other)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await loads.all.count == 1)
        try text(13).write(to: TsuzuraConfig.fileURL(in: root))
        #expect(try size(try await loads.wait(for: 2)) == 13)
    }
}

@Test func configWatcherReadsASaveWhileOtherFilesKeepChanging() async throws {
    try await withWatcher(delay: .milliseconds(200), prepare: { root in
        try makeFolder(root)
        try text(10).write(to: TsuzuraConfig.fileURL(in: root))
    }) { root, loads in
        _ = try await loads.wait(for: 1)
        let other = TsuzuraConfig.fileURL(in: root).deletingLastPathComponent().appending(component: "other.txt")
        let churn = Task {
            while !Task.isCancelled {
                try? Data("x".utf8).write(to: other)
                try? await Task.sleep(for: .milliseconds(20))
                try? FileManager.default.removeItem(at: other)
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { churn.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        try text(11).write(to: TsuzuraConfig.fileURL(in: root), options: .atomic)
        #expect(try size(try await loads.wait(for: 2)) == 11)
        #expect(!churn.isCancelled)
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool { lock.withLock { on } }
    func turnOn() { lock.withLock { on = true } }
}

@Test func configWatcherReportsANewFailureWhileOtherFilesKeepChanging() async throws {
    let failing = Switch()
    var system = ConfigWatcher.System()
    system.open = { [open = system.open] path in
        guard failing.isOn, path.hasSuffix("/config.toml") else { return open(path) }
        errno = EMFILE
        return -1
    }
    try await withWatcher(delay: .milliseconds(200), system: system, prepare: { root in
        try makeFolder(root)
        try text(10).write(to: TsuzuraConfig.fileURL(in: root))
    }) { root, loads in
        _ = try await loads.wait(for: 1)
        let other = TsuzuraConfig.fileURL(in: root).deletingLastPathComponent().appending(component: "other.txt")
        let churn = Task {
            while !Task.isCancelled {
                try? Data("x".utf8).write(to: other)
                try? await Task.sleep(for: .milliseconds(20))
                try? FileManager.default.removeItem(at: other)
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { churn.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        // 置き換えたファイルだけを監視できない。フォルダの知らせは届き続ける。
        failing.turnOn()
        try text(11).write(to: TsuzuraConfig.fileURL(in: root), options: .atomic)
        #expect(try size(try await loads.wait(for: 2)) == 11)
        #expect(await loads.failures.last == String(cString: strerror(EMFILE)))
    }
}

@Test func configWatcherTreatsAnEmptyFileAsMissing() async throws {
    try await withWatcher(prepare: { root in
        try makeFolder(root)
        try text(10).write(to: TsuzuraConfig.fileURL(in: root))
    }) { root, loads in
        let url = TsuzuraConfig.fileURL(in: root)
        _ = try await loads.wait(for: 1)
        // 上書きの保存で、空にしてから本文を書くまでに間が空く。
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 0)
        #expect(try await loads.wait(for: 2).get() == nil)
        try file.write(contentsOf: text(11))
        try file.close()
        #expect(try size(try await loads.wait(for: 3)) == 11)
    }
}

@Test func configWatcherReadsAgainWhenTheFileChangesDuringTheRead() async throws {
    var system = ConfigWatcher.System()
    system.read = { [read = system.read] url, home in
        let load = read(url, home)
        // 読み終えた直後に、続きが書かれる。
        if (try? size(load)) == 11 { try? text(12).write(to: url) }
        return load
    }
    try await withWatcher(system: system, prepare: { root in
        try makeFolder(root)
        try text(10).write(to: TsuzuraConfig.fileURL(in: root))
    }) { root, loads in
        _ = try await loads.wait(for: 1)
        try text(11).write(to: TsuzuraConfig.fileURL(in: root), options: .atomic)
        #expect(try size(try await loads.wait(for: 2)) == 12)
    }
}

@Test(arguments: [false, true]) func configWatcherFollowsAReplacedParentFolder(swap: Bool) async throws {
    try await withWatcher(prepare: { root in
        for (i, name) in [".config", "next"].enumerated() {
            let folder = root.appending(path: "\(name)/tsuzura")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text(10 + i).write(to: folder.appending(component: "config.toml"))
        }
    }) { root, loads in
        _ = try await loads.wait(for: 1)
        let (current, next) = (root.path + "/.config", root.path + "/next")
        // 中の `tsuzura` と設定ファイルには触れず、途中のフォルダだけを切り替える。2回目は元へ戻す。
        for expected in [11.0, 10] {
            if swap {
                try #require(renamex_np(current, next, UInt32(RENAME_SWAP)) == 0)
            } else {
                try #require(rename(current, root.path + "/old") == 0)
                try #require(rename(next, current) == 0)
                try #require(rename(root.path + "/old", next) == 0)
            }
            try await loads.wait(forSize: expected)
        }
        try text(30).write(to: TsuzuraConfig.fileURL(in: root))
        try await loads.wait(forSize: 30)
    }
}

@Test(arguments: [false, true]) func configWatcherFollowsSymbolicLinks(folder: Bool) async throws {
    try await withWatcher(prepare: { root in
        let manager = FileManager.default
        for (i, name) in ["dotfiles", "others"].enumerated() {
            try manager.createDirectory(at: root.appending(component: name), withIntermediateDirectories: false)
            try text(10 + i).write(to: root.appending(path: "\(name)/config.toml"))
        }
        if folder {
            try manager.createDirectory(at: root.appending(component: ".config"), withIntermediateDirectories: false)
            try manager.createSymbolicLink(atPath: root.path + "/.config/tsuzura", withDestinationPath: "../dotfiles")
        } else {
            try makeFolder(root)
            try manager.createSymbolicLink(atPath: root.path + "/.config/tsuzura/config.toml",
                                           withDestinationPath: root.path + "/dotfiles/config.toml")
        }
    }) { root, loads in
        #expect(try size(try await loads.wait(for: 1)) == 10)
        let target = root.appending(path: "dotfiles/config.toml")
        for (i, options) in [Data.WritingOptions.atomic, [], .atomic].enumerated() {
            try text(20 + i).write(to: target, options: options)
            #expect(try size(try await loads.wait(for: i + 2)) == Double(20 + i))
        }
        // リンクの付け替え。新しいリンクを別名で作って置き換え、リンクの無い瞬間を作らない。
        let link = root.path + (folder ? "/.config/tsuzura" : "/.config/tsuzura/config.toml")
        let next = root.path + (folder ? "/others" : "/others/config.toml")
        try FileManager.default.createSymbolicLink(atPath: link + ".new", withDestinationPath: next)
        try #require(rename(link + ".new", link) == 0)
        #expect(try size(try await loads.wait(for: 5)) == 11)
        try text(30).write(to: root.appending(path: "others/config.toml"), options: .atomic)
        #expect(try size(try await loads.wait(for: 6)) == 30)
    }
}

@Test func configWatcherReportsErrorsAndRecovers() async throws {
    try await withWatcher(prepare: makeFolder) { root, loads in
        let url = TsuzuraConfig.fileURL(in: root)
        #expect(try await loads.wait(for: 1).get() == nil)
        try Data("[fonts\n".utf8).write(to: url)
        let syntax = try await loads.wait(for: 2)
        #expect(throws: TsuzuraConfig.LoadError.self) { try syntax.get() }
        try text(14).write(to: url, options: .atomic)
        #expect(try size(try await loads.wait(for: 3)) == 14)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let denied = try await loads.wait(for: 4)
        #expect(throws: TsuzuraConfig.LoadError.self) { try denied.get() }
        // 権限を戻しただけでも読み直す。
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(try size(try await loads.wait(for: 5)) == 14)
    }
}
