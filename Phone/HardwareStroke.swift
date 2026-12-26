import Foundation

/// Convert a keyboard press into one of the host's existing atomic input events.
/// UIKit supplies the layout-specific characters. USB keyboard usages identify
/// navigation keys and provide a physical fallback for non-Latin shortcuts.
enum HardwareStroke: Equatable {
    case text(String)
    case key(String, [String])

    var event: [String: Any] {
        switch self {
        case .text(let value): return ["type": "text", "text": value]
        case .key(let name, let modifiers): return ["type": "key", "key": name, "mods": modifiers]
        }
    }

    var repeatable: Bool {
        switch self {
        case .text: return true
        case .key(let name, let modifiers):
            return !modifiers.contains("cmd") && !modifiers.contains("ctrl") &&
                ["left", "right", "up", "down", "backspace", "delete", "space", "pageup", "pagedown"].contains(name)
        }
    }

    private static let special = [
        0x28: "return", 0x29: "escape", 0x2A: "backspace", 0x2B: "tab", 0x2C: "space",
        0x4A: "home", 0x4B: "pageup", 0x4C: "delete", 0x4D: "end", 0x4E: "pagedown",
        0x4F: "right", 0x50: "left", 0x51: "down", 0x52: "up", 0x58: "return"
    ]
    private static let letters = Array("abcdefghijklmnopqrstuvwxyz1234567890")
    private static let punctuation = [0x2D: "-", 0x2E: "=", 0x2F: "[", 0x30: "]", 0x31: "\\",
                                      0x33: ";", 0x34: "'", 0x35: "\u{60}", 0x36: ",", 0x37: ".", 0x38: "/"]

    // UIKit can deliver the same shortcut as a key command or as a raw press.
    // Only remap these exact chords. Other Option combinations still go to macOS.
    static func shortcut(_ input: String, mods: [String], optionShortcuts: Bool) -> Self {
        let name = input == " " ? "space" : input == "\t" ? "tab" : input
        if optionShortcuts {
            if (name == "space" || name == "tab") && mods == ["alt"] { return .key(name, ["cmd"]) }
            if name == "tab" && mods == ["alt", "shift"] { return .key(name, ["cmd", "shift"]) }
        }
        return .key(name, mods)
    }

    static func translate(usage: Int, characters: String, base: String, mods: [String],
                          optionShortcuts: Bool = true) -> Self? {
        if let key = special[usage] { return shortcut(key, mods: mods, optionShortcuts: optionShortcuts) }
        if (0x3A...0x45).contains(usage) { return .key("f\(usage - 0x39)", mods) }
        // Modifier keys never produce a standalone event. The host releases
        // each chord immediately, even when a connection ends mid-keystroke.
        guard usage != 0x39, !(0xE0...0xE7).contains(usage) else { return nil }
        if mods.contains("cmd") || mods.contains("ctrl") || mods.contains("alt") {
            let token = base.lowercased()
            if let first = token.first, token.count == 1, letters.contains(first) || punctuation.values.contains(token) {
                return .key(token, mods)
            }
            if (0x04...0x27).contains(usage) { return .key(String(letters[usage - 4]), mods) }
            if let token = punctuation[usage] { return .key(token, mods) }
            return nil
        }
        guard !characters.isEmpty, characters.unicodeScalars.allSatisfy({
            $0.value >= 0x20 && !(0x7F...0x9F).contains($0.value) && !(0xF700...0xF8FF).contains($0.value)
        }) else { return nil }
        return .text(characters)
    }
}
