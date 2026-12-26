import Foundation

/// The same editing and thumb keys stay in place across all three pages.
enum KeyboardLayout: CaseIterable {
    case letters, numbers, symbols

    var rows: [[String]] {
        let top = ["escape", "tab", "ctrl", "alt", "cmd", "left", "up", "down", "right", "backspace"]
        let bottom = [self == .letters ? "123" : "ABC", ",", "space", ".", "return"]
        let first, second, third, side: String
        switch self {
        case .letters:
            (first, second, third, side) = ("qwertyuiop", "asdfghjkl", "zxcvbnm", "shift")
        case .numbers:
            (first, second, third, side) = ("1234567890", "-/:;()$&@\"", "[]#?!'=", "#+=")
        case .symbols:
            (first, second, third, side) = ("[]{}#%^*+=", "_\\|~<>€£¥•", "\u{60}-/?!'\"", "123")
        }
        // Retain right Shift on the number page for Mac shortcuts like ⌘⇧4.
        return [top, first.map(String.init), second.map(String.init),
                [side] + third.map(String.init) + ["shift"], bottom]
    }

    private static let shiftedDigits = Dictionary(uniqueKeysWithValues:
        zip("1234567890".map(String.init), "!@#$%^&*()".map(String.init)))

    static func character(_ token: String, shifted: Bool) -> String {
        guard shifted, token.count == 1 else { return token }
        return shiftedDigits[token] ?? token.uppercased()
    }

    static func destination(for token: String) -> Self? {
        switch token {
        case "123": return .numbers
        case "#+=": return .symbols
        case "ABC": return .letters
        default: return nil
        }
    }

    /// The wide thumb keys share edges across the two bottom rows.
    static func width(for token: String) -> CGFloat {
        switch token {
        case "backspace": return 1.4
        case "shift", "123", "ABC", "#+=", "return": return 1.5
        case "space": return 5
        default: return 1
        }
    }
}
