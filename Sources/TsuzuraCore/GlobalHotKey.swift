import Foundation

package struct GlobalHotKey: Equatable, Sendable {
    package enum Key: Equatable, Sendable {
        case character(String), function(Int)
        case escape, tab, returnKey, delete, forwardDelete
        case left, right, up, down, home, end, pageUp, pageDown
    }

    package let key: Key
    package let modifiers: KeyStroke.Modifiers

    package init?(_ specification: String) {
        let parts = specification.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard parts.count >= 2, let last = parts.last, let key = Self.parseKey(last) else { return nil }
        var modifiers: KeyStroke.Modifiers = []
        for part in parts.dropLast() {
            let modifier: KeyStroke.Modifiers
            switch part {
            case "cmd": modifier = .command
            case "ctrl": modifier = .control
            case "opt": modifier = .option
            case "shift": modifier = .shift
            default: return nil
            }
            guard modifiers.insert(modifier).inserted else { return nil }
        }
        guard !modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        self.key = key
        self.modifiers = modifiers
    }

    private static func parseKey(_ text: String) -> Key? {
        switch text {
        case "space": return .character(" ")
        case "esc", "escape": return .escape
        case "tab": return .tab
        case "enter", "return": return .returnKey
        case "backspace", "delete": return .delete
        case "forwarddelete": return .forwardDelete
        case "left": return .left
        case "right": return .right
        case "up": return .up
        case "down": return .down
        case "home": return .home
        case "end": return .end
        case "pageup": return .pageUp
        case "pagedown": return .pageDown
        default: break
        }
        if text.utf8.count == 1, let byte = text.utf8.first,
           (97...122).contains(byte) || (48...57).contains(byte) { return .character(text) }
        if text.hasPrefix("f"), let number = Int(text.dropFirst()), (1...12).contains(number), text == "f\(number)" {
            return .function(number)
        }
        return nil
    }
}
