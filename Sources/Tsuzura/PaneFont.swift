import AppKit

@MainActor
enum PaneFont {
    static let gitStatus = monospaced(ofSize: 11, weight: .medium)
    static let jumpLabel = monospaced(ofSize: 13, weight: .bold)
    static let editor = monospaced(ofSize: 13)
    static let preview = monospaced(ofSize: 12)
    static let lineNumber = monospaced(ofSize: 11, digitsOnly: true)
    static let fileMetadata = monospaced(ofSize: 12, digitsOnly: true)

    // macOS 26ではnilが返ると描画で落ちるため、monospacedSystemFontとmonospacedDigitSystemFontを直接使わない。
    // 記述子からOptionalで受け取り、失敗時も本文とタブ幅に同じ等幅フォントを使う。
    static func monospaced(ofSize size: CGFloat, weight: NSFont.Weight = .regular, digitsOnly: Bool = false,
                           load: (NSFontDescriptor, CGFloat) -> NSFont? = NSFont.init(descriptor:size:)) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        let descriptor: NSFontDescriptor?
        if digitsOnly {
            let spacing: [NSFontDescriptor.FeatureKey: Int] = [
                .typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector,
            ]
            descriptor = system.addingAttributes([.featureSettings: [spacing]])
        } else {
            descriptor = system.withDesign(.monospaced)
        }
        if let descriptor, let font = load(descriptor, size) { return font }
        let name = weight == .bold ? "Menlo-Bold" : "Menlo-Regular"
        return CTFontCreateWithName(name as CFString, size, nil) as NSFont
    }
}
