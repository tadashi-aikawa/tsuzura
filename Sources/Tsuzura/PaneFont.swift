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
        var fonts: [TsuzuraConfig.FontTarget: NSFont] = [:]
        for target in TsuzuraConfig.FontTarget.allCases {
            guard let setting = requested[target], let family = setting.family else { continue }
            let size = CGFloat(setting.size ?? (target == .preview ? 12 : 13))
            if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size),
               let name = font.familyName {
                fonts[target] = font
                resolved[target]?.family = name
            } else {
                errors.append("[fonts] の \(target.rawValue).family が見つかりません: \(family)")
                resolved[target]?.family = nil
                if setting.size == nil { resolved[target] = nil }
            }
        }
        let changed = TsuzuraConfig.FontTarget.allCases.filter { settings[$0] != resolved[$0] }
        guard !changed.isEmpty else { return errors }
        settings = resolved
        let editorSize = CGFloat(settings[.editor]?.size ?? 13)
        editor = fonts[.editor] ?? monospaced(ofSize: editorSize)
        editorJumpLabel = monospaced(ofSize: editorSize, weight: .bold)
        lineNumber = monospaced(ofSize: editorSize * 11 / 13, digitsOnly: true)
        preview = fonts[.preview] ?? monospaced(ofSize: CGFloat(settings[.preview]?.size ?? 12))
        let listSize = CGFloat(settings[.list]?.size ?? 13)
        list = fonts[.list] ?? .systemFont(ofSize: listSize)
        listBold = fonts[.list] == nil ? .boldSystemFont(ofSize: listSize) : NSFontManager.shared.convert(list, toHaveTrait: .boldFontMask)
        fileMetadata = monospaced(ofSize: listSize * 12 / 13, digitsOnly: true)
        let height = [list, listBold, fileMetadata].map { $0.ascender - $0.descender + $0.leading }.max() ?? 0
        listRowHeight = settings[.list] == nil ? 26 : max(26, ceil(height) + 10)
        for target in changed {
            NotificationCenter.default.post(name: didChange(target), object: nil)
        }
        return errors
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
