import Testing
@testable import TsuzuraCore

private let validBindings: [(String, KeyStroke.Modifiers, GlobalHotKey.Key)] = [
    ("ctrl+opt+space", [.control, .option], .character(" ")),
    (" Shift + cMd + A ", [.shift, .command], .character("a")),
    ("opt+9", [.option], .character("9")),
    ("ctrl+f1", [.control], .function(1)),
    ("cmd+f12", [.command], .function(12)),
    ("shift+ctrl+f12", [.shift, .control], .function(12)),
    ("cmd+shift+left", [.command, .shift], .left),
    ("ctrl+enter", [.control], .returnKey),
]

@Test(arguments: validBindings)
func globalHotKeyParsesModifiersAndKey(specification: String, modifiers: KeyStroke.Modifiers, key: GlobalHotKey.Key) throws {
    let binding = try #require(GlobalHotKey(specification))
    #expect(binding.modifiers == modifiers)
    #expect(binding.key == key)
}

@Test(arguments: ["", "space", "f1", "f12", "shift+a", "shift+space", "shift+f1", "shift+f12",
                  "cmd", "+a", "ctrl+", "ctrl++a", "ctrl+ctrl+a", "alt+a",
                  "ctrl+a+b", "ctrl+猫", "ctrl+ab", "ctrl+f0", "ctrl+f13", "ctrl+f01"])
func globalHotKeyRejectsInvalidSpecifications(_ specification: String) {
    #expect(GlobalHotKey(specification) == nil)
}
