import AppKit
import Carbon.HIToolbox
import TsuzuraCore

extension NSEvent {
    @MainActor var editorRedoEquivalent: NSEvent? {
        guard modifierFlags.contains(.command), KeyStroke(event: self) == KeyStroke("r", modifiers: .command) else { return nil }
        // 挿入と検索の入力中も、Ctrl+R と同じイベントを入力コンテキストへ渡す。
        return NSEvent.keyEvent(with: .keyDown, location: locationInWindow,
            modifierFlags: modifierFlags.subtracting(.command).union(.control), timestamp: timestamp,
            windowNumber: windowNumber, context: nil, characters: "\u{12}", charactersIgnoringModifiers: "r",
            isARepeat: isARepeat, keyCode: keyCode)
    }

    @MainActor var editorEscapeEquivalent: NSEvent {
        guard modifierFlags.contains(.control), KeyStroke(event: self) == KeyStroke("[", modifiers: .control) else { return self }
        // 検索欄と IME の未確定文字にも、本物の Esc と同じ入力経路を通す。
        return NSEvent.keyEvent(with: .keyDown, location: locationInWindow, modifierFlags: [], timestamp: timestamp,
            windowNumber: windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: isARepeat, keyCode: UInt16(kVK_Escape)) ?? self
    }
}

extension KeyStroke {
    @MainActor
    init?(jumpEvent event: NSEvent) {
        // Optionで直接打てる記号も照合する。IMEの入力コンテキストには渡さない。
        if event.modifierFlags.contains(.option), event.modifierFlags.intersection([.command, .control]).isEmpty,
           let characters = event.characters, !characters.isEmpty {
            self.init(characters)
        } else {
            self.init(event: event, editor: true)
        }
    }

    var editorNumberCharacter: Character? {
        guard modifiers == .command else { return nil }
        switch key {
        case "a": return "\u{01}"
        case "x": return "\u{18}"
        default: return nil
        }
    }

    var editorJumpCharacter: Character? {
        guard modifiers == .command || modifiers == .control else { return nil }
        switch PaneKeys.interpret(self, after: [], mode: .navigation) {
        case .command(.back): return "\u{0f}"
        case .command(.forward): return "\t"
        default: return nil
        }
    }

    var editorCharacter: Character? {
        if modifiers == .control { return editorHalfPageCharacter ?? ["r": "\u{12}", "[": "\u{1b}"][key] }
        if modifiers == .shift { return key.uppercased().first }
        // CoreのCtrl+Iには、Tabキーを押したときの文字を渡さない。
        return modifiers.isEmpty && key != "\t" ? key.first : nil
    }

    @MainActor
    init?(event: NSEvent, editor: Bool = false) {
        self.init(keyCode: event.keyCode, flags: event.modifierFlags, editor: editor)
    }

    @MainActor
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, editor: Bool = false) {
        // .functionは矢印キーにも立つ。文字と組み合わせる修飾キーだけをCoreへ渡す。
        var modifiers: Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        let historyArrow = modifiers == .command && [kVK_LeftArrow, kVK_RightArrow].contains(Int(keyCode))
        if !editor || modifiers.isEmpty || historyArrow {
            switch Int(keyCode) {
            case kVK_UpArrow: self.init("\u{f700}", modifiers: modifiers); return
            case kVK_DownArrow: self.init("\u{f701}", modifiers: modifiers); return
            case kVK_LeftArrow: self.init("\u{f702}", modifiers: modifiers); return
            case kVK_RightArrow: self.init("\u{f703}", modifiers: modifiers); return
            case kVK_Delete: self.init("\u{7f}", modifiers: modifiers); return
            case kVK_ForwardDelete where !editor: self.init("\u{f728}", modifiers: modifiers); return
            case kVK_F2 where !editor: self.init("\u{f705}", modifiers: modifiers); return
            case kVK_Home where !editor: self.init("\u{f729}", modifiers: modifiers); return
            case kVK_End where !editor: self.init("\u{f72b}", modifiers: modifiers); return
            case kVK_PageUp where !editor: self.init("\u{f72c}", modifiers: modifiers); return
            case kVK_PageDown where !editor: self.init("\u{f72d}", modifiers: modifiers); return
            default: break
            }
        }
        guard let layout = ASCIIKeyboardLayout(), let key = layout.key(for: keyCode) else { return nil }
        if modifiers.contains(.shift), let shifted = layout.key(for: keyCode, shifted: true),
           editor || shifted == "=" || shifted == ":" || shifted == "?" {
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
