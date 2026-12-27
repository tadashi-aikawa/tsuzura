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
    static private(set) var currentLineNumber = monospaced(ofSize: 11, weight: .semibold, digitsOnly: true)
    static private(set) var list = NSFont.systemFont(ofSize: 13)
    static private(set) var listBold = NSFont.boldSystemFont(ofSize: 13)
    static private(set) var fileMetadata = monospaced(ofSize: 12, digitsOnly: true)
    static private(set) var listRowHeight: CGFloat = 26
    static private(set) var settings: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting] = [:]
    static func didChange(_ target: TsuzuraConfig.FontTarget) -> Notification.Name {
        Notification.Name("TsuzuraPaneFontDidChange.\(target.rawValue)")
    }

    /// テストは、探した回数と見つからない場合をここで見る。
    static var findFont: (_ family: String, _ size: CGFloat) -> NSFont? = {
        NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: $1)
    }

    /// 設定の `family` を、使えるフォントへ解決した結果。
    struct Resolved {
        fileprivate let requested: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting]
        fileprivate var settings: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting]
        fileprivate var fonts: [TsuzuraConfig.FontTarget: [NSFont]] = [:]
        /// 見つからない `family` の理由。
        fileprivate(set) var errors: [String] = []
        /// そのうち、使えるフォントが1つも無い箇所の理由。
        fileprivate(set) var unusable: [String] = []
    }

    /// 反映している設定。見つからない `family` があれば、あとから入れたフォントに気づけるよう `nil` にする。
    private static var applied: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting]? = [:]

    /// 反映している設定と同じなら、フォントを探さずに `nil` を返す。
    static func resolve(_ requested: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting]) -> Resolved? {
        guard requested != applied else { return nil }
        var resolved = Resolved(requested: requested, settings: requested)
        for target in TsuzuraConfig.FontTarget.allCases {
            guard let setting = requested[target], !setting.families.isEmpty else { continue }
            let size = CGFloat(setting.size ?? (target == .preview ? 12 : 13))
            var fonts: [NSFont] = [], names: [String] = [], errors: [String] = []
            for family in setting.families {
                if let font = findFont(family, size), let name = font.familyName {
                    fonts.append(font)
                    names.append(name)
                } else {
                    errors.append("[fonts] の \(target.rawValue).family が見つかりません: \(family)")
                }
            }
            resolved.errors += errors
            if fonts.isEmpty { resolved.unusable += errors } else { resolved.fonts[target] = fonts }
            resolved.settings[target]?.families = names
            if names.isEmpty && setting.size == nil { resolved.settings[target] = nil }
        }
        return resolved
    }

    @discardableResult
    static func configure(_ requested: [TsuzuraConfig.FontTarget: TsuzuraConfig.FontSetting]) -> [String] {
        guard let resolved = resolve(requested) else { return [] }
        apply(resolved)
        return resolved.errors
    }

    // 設定は起動後と、設定ファイルが変わるたびに届く。既存のビューは通知で更新し、新しいビューも同じ解決済みの値を使う。
    static func apply(_ resolved: Resolved) {
        applied = resolved.errors.isEmpty ? resolved.requested : nil
        let fonts = resolved.fonts
        let changed = TsuzuraConfig.FontTarget.allCases.filter { settings[$0] != resolved.settings[$0] }
        guard !changed.isEmpty else { return }
        settings = resolved.settings
        let editorSize = CGFloat(settings[.editor]?.size ?? 13)
        editor = cascade(fonts[.editor] ?? []) ?? monospaced(ofSize: editorSize)
        editorJumpLabel = monospaced(ofSize: editorSize, weight: .bold)
        lineNumber = monospaced(ofSize: editorSize * 11 / 13, digitsOnly: true)
        currentLineNumber = monospaced(ofSize: lineNumber.pointSize, weight: .semibold, digitsOnly: true)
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
