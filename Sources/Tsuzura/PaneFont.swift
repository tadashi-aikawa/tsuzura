import AppKit
import TsuzuraCore

@MainActor
enum PaneFont {
    static let gitStatus = monospaced(ofSize: 11, weight: .medium)
    static let jumpLabel = monospaced(ofSize: 13, weight: .bold)
    static private(set) var editorJumpLabel = jumpLabel
    static let defaultEditor = monospaced(ofSize: 13)
    static let defaultPreview = monospaced(ofSize: 12)
    static let position = monospaced(ofSize: 11, digitsOnly: true)
    static private(set) var editor = defaultEditor
    static private(set) var preview = defaultPreview
    static private(set) var lineNumber = position
    static private(set) var list = NSFont.systemFont(ofSize: 13)
    static private(set) var listBold = NSFont.boldSystemFont(ofSize: 13)
    static private(set) var fileMetadata = monospaced(ofSize: 12, digitsOnly: true)
    static private(set) var listRowHeight: CGFloat = 26
    static private(set) var settings: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting] = [:]
    static func didChange(_ target: TsuzuraConfig.FontTarget) -> Notification.Name {
        Notification.Name("TsuzuraPaneFontDidChange.\(target.rawValue)")
    }

    // 設定は起動後に一度届く。既存のビューは通知で更新し、新しいビューも同じ解決済みの値を使う。
    @discardableResult
    static func configure(_ requested: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting]) -> [String] {
        var errors: [String] = []
        var resolved = requested
        var fonts: [TsuzuraConfig.FontTarget: [NSFont]] = [:]
        for target in TsuzuraConfig.FontTarget.allCases {
            guard let setting = requested[target], !setting.families.isEmpty else { continue }
            let size = CGFloat(setting.size ?? (target == .preview ? 12 : 13))
            var names: [String] = []
            for family in setting.families {
                guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size),
                      let name = font.familyName else {
                    errors.append("[fonts] の \(target.rawValue).family が見つかりません: \(family)")
                    continue
                }
                names.append(name)
                fonts[target, default: []].append(font)
            }
            resolved[target]?.families = names
            if names.isEmpty && setting.size == nil { resolved[target] = nil }
        }
        let changed = TsuzuraConfig.FontTarget.allCases.filter { settings[$0] != resolved[$0] }
        guard !changed.isEmpty else { return errors }
        settings = resolved
        let editorSize = CGFloat(settings[.editor]?.size ?? 13)
        editor = cascade(fonts[.editor] ?? []) ?? monospaced(ofSize: editorSize)
        editorJumpLabel = monospaced(ofSize: editorSize, weight: .bold)
        lineNumber = monospaced(ofSize: editorSize * 11 / 13, digitsOnly: true)
        preview = cascade(fonts[.preview] ?? []) ?? monospaced(ofSize: CGFloat(settings[.preview]?.size ?? 12))
        let listSize = CGFloat(settings[.list]?.size ?? 13)
        let regular = fonts[.list] ?? [.systemFont(ofSize: listSize)]
        let bold = fonts[.list]?.map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
            ?? [.boldSystemFont(ofSize: listSize)]
        list = cascade(regular) ?? .systemFont(ofSize: listSize)
        listBold = cascade(bold) ?? .boldSystemFont(ofSize: listSize)
        fileMetadata = monospaced(ofSize: listSize * 12 / 13, digitsOnly: true)
        // 同じ行でベースラインの上と下に最も広い領域を使う書体が異なることがある。
        let rowFonts = regular + bold + [fileMetadata]
        let height = (rowFonts.map(\.ascender).max() ?? 0) - (rowFonts.map(\.descender).min() ?? 0)
            + (rowFonts.map(\.leading).max() ?? 0)
        listRowHeight = settings[.list] == nil ? 26 : max(26, ceil(height) + 10)
        for target in changed {
            NotificationCenter.default.post(name: didChange(target), object: nil)
        }
        return errors
    }

    // 文字ごとのフォント選択はCore Textに任せ、本文や入力中の文字列を分割しない。
    private static func cascade(_ fonts: [NSFont]) -> NSFont? {
        guard let first = fonts.first, fonts.count > 1 else { return fonts.first }
        let fallbacks = fonts.dropFirst().map(\.fontDescriptor)
        let descriptor = first.fontDescriptor.addingAttributes([.cascadeList: fallbacks])
        return NSFont(descriptor: descriptor, size: first.pointSize) ?? first
    }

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
