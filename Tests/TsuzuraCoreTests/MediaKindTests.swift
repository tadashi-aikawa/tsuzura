import Foundation
import Testing
@testable import TsuzuraCore

@Test(arguments: [
    ("a.mp4", MediaKind.player), ("a.MOV", .player), ("a.m4v", .player), ("a.mp3", .player), ("a.wav", .player),
    ("a.m4a", .player), ("a.ogg", .player), ("a.flac", .player),
    ("a.png", .quickLook), ("a.JPG", .quickLook), ("a.webp", .quickLook), ("a.gif", .quickLook), ("a.svg", .webImage),
    ("a.heic", .quickLook), ("a.avif", .quickLook), ("a.usdz", .quickLook), ("a.stl", .quickLook),
    ("a.webm", .webVideo), ("a.glb", .webModel),
]) func mediaFilesHaveAKind(_ name: String, _ kind: MediaKind) {
    #expect(MediaKind(URL(filePath: "/tmp/" + name)) == kind)
}

@Test(arguments: [
    "a.ts", "a.mts", "a.md", "a.html", "a.pdf", "a.swift", "a.json", "a.gltf", "a.zip", "a.app", "a.blend", "a.fbx",
    "a.mkv", "a.m3u8", "png", ".png", "a",
]) func otherFilesAreNotMedia(_ name: String) {
    #expect(MediaKind(URL(filePath: "/tmp/" + name)) == nil)
}

@Test(.timeLimit(.minutes(1))) func onlyRegularFilesAreReadAsMedia() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fileSystem = LocalFileSystem(recycle: { $0 })
    let file = root.appending(path: "a.glb"), link = root.appending(path: "link.glb"), pipe = root.appending(path: "pipe.glb")
    try Data("glb".utf8).write(to: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    try #require(mkfifo(pipe.path, 0o600) == 0)
    for url in [file, link] {
        #expect(MediaKind(url, in: fileSystem) == .webModel)
        #expect(try fileSystem.readRegularFile(url) == Data("glb".utf8))
    }
    for url in [pipe, root, root.appending(path: "missing.glb")] {
        #expect(MediaKind(url, in: fileSystem) == nil)
        #expect(throws: (any Error).self) { try fileSystem.readRegularFile(url) }
    }
}
