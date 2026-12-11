import Foundation
import Testing
@testable import TsuzuraCore

@Test func markdownPreviewUsesTheMarkdownExtensionAndOneMiBOfValidUTF8() throws {
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    for ext in ["md", "MARKDOWN", "Md", "mdx", "txt"] {
        let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString + "." + ext)
        defer { try? FileManager.default.removeItem(at: url) }
        let markdown = ["md", "MARKDOWN", "Md"].contains(ext)
        #expect(FileTextPreview.isMarkdown(url) == markdown)
        let limit = markdown ? 1_048_576 : 16_384
        let prefix = Data(repeating: 65, count: limit - 1)
        try (prefix + [65]).write(to: url)
        #expect(try !fs.readTextPreview(url).truncated)
        try (prefix + Data("日".utf8)).write(to: url)
        let preview = try fs.readTextPreview(url)
        #expect(preview.truncated && preview.text.utf8.count == prefix.count)
        for invalid: UInt8 in [0, 0xff] {
            try (prefix + [invalid, 65]).write(to: url)
            #expect(throws: CocoaError.self) { try fs.readTextPreview(url) }
        }
    }
}

@Test func previewAndEditorUseTheSameUTF8RulesWithinTheirReadLimits() throws {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString + ".ts")
    defer { try? FileManager.default.removeItem(at: url) }
    let fs = LocalFileSystem { _ in throw CocoaError(.featureUnsupported) }
    let limit = FileTextPreview.byteLimit
    for raw in ["", "let n = 2", "\u{feff}日本\r\n次\r行"] {
        try Data(raw.utf8).write(to: url)
        let preview = try fs.readTextPreview(url)
        #expect(!preview.truncated)
        let editor = try fs.readEditorFile(url)
        #expect(preview.text == editor.text)
    }
    for bytes in [[0x47, 0x40, 0x00, 0x10], [0xc0, 0xaf], [0xe3, 0x81]] as [[UInt8]] {
        try Data(bytes).write(to: url)
        #expect(throws: CocoaError.self) { try fs.readTextPreview(url) }
        #expect(throws: CocoaError.self) { try fs.readEditorFile(url) }
    }
    for scalar in ["é", "日", "𠮷"] {
        for split in 1..<scalar.utf8.count {
            let prefix = String(repeating: "a", count: limit - split)
            try Data((prefix + scalar).utf8).write(to: url)
            let preview = try fs.readTextPreview(url)
            #expect(preview.truncated && preview.text == prefix)
            #expect(try fs.readEditorFile(url).text == prefix + scalar)
        }
    }
    for invalid in [[0xf4, 0x90], [0xe0, 0x80], [0xed, 0xa0], [0xff]] as [[UInt8]] {
        try (Data(repeating: 65, count: limit - invalid.count) + invalid + [65]).write(to: url)
        #expect(throws: CocoaError.self) { try fs.readTextPreview(url) }
    }
    let prefix = Data(repeating: 65, count: limit)
    try prefix.write(to: url)
    #expect(try !fs.readTextPreview(url).truncated)
    try (prefix + [0]).write(to: url)
    #expect(try fs.readTextPreview(url).text.utf8.count == limit)
    #expect(throws: CocoaError.self) { try fs.readEditorFile(url) }
    try Data(repeating: 65, count: EditorFile.limit + 1).write(to: url)
    let largePreview = try fs.readTextPreview(url)
    #expect(largePreview.truncated && largePreview.text.utf8.count == limit)
    #expect(throws: CocoaError.self) { try fs.readEditorFile(url) }
}
