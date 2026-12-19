import AppKit

@MainActor
enum GitIcons {
    static let repository = template("git-logo", size: 16)
    static let branch = template("git-branch", size: 11)

    private static func template(_ name: String, size: CGFloat) -> NSImage? {
        // swift run・swift test ではアプリバンドルを組み立てない。
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/\(name).svg")
        let url = Bundle.main.url(forResource: name, withExtension: "svg") ?? source
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return image
    }
}
