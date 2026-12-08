import AppKit
import Carbon.HIToolbox
import TsuzuraCore

extension KeyStroke {
    @MainActor
    init?(event: NSEvent) {
        guard let layout = ASCIIKeyboardLayout(), let key = layout.key(for: event.keyCode) else { return nil }
        // .functionは矢印キーにも立つ。文字と組み合わせる修飾キーだけをCoreへ渡す。
        var modifiers: Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if modifiers.contains(.shift), let shifted = layout.key(for: event.keyCode, shifted: true),
           shifted == "=" || shifted == ":" || shifted == "?" {
            self.init(shifted, modifiers: modifiers.subtracting(.shift))
        } else {
            self.init(key == "\u{3}" ? "\r" : key, modifiers: modifiers)
        }
    }
}

@MainActor
struct ASCIIKeyboardLayout {
    private let data: Data
    private let keyboardType: UInt32

    init?() {
        // IMEの合成中の文字には依存せず、現在のASCII配列で修飾なしの文字を引く。
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        keyboardType = UInt32(LMGetKbdType())
    }

    func keyCode(for key: String) -> UInt16? {
        // 英数字の列を優先する。テンキーにも同じ文字を割り当てられるため。
        (0..<128).first { self.key(for: $0) == key }
    }

    func key(for keyCode: UInt16, shifted: Bool = false) -> String? {
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), shifted ? UInt32(shiftKey >> 8) : 0, keyboardType,
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey,
                                  characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}
