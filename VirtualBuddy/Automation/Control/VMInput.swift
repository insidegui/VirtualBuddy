import AppKit
import Carbon.HIToolbox
import VirtualUI

/// A complete gesture. No key or button is left down between client requests.
enum VMInput: Codable, Sendable {
    enum Button: String, Codable, CaseIterable, Sendable { case left, right, middle }

    struct Pixel: Codable, Sendable {
        let x: Int
        let y: Int
    }

    case key(String)
    case type(String)
    case move(Pixel)
    case click(Pixel, button: Button, count: Int, modifiers: [VMKeyStroke.Modifier])
    case drag(from: Pixel, to: Pixel)
    case scroll(dx: Int32, dy: Int32)

    var devices: Set<VMInputDevice> {
        switch self {
        case .key, .type: [.keyboard]
        case .click(_, _, _, let modifiers) where !modifiers.isEmpty: [.keyboard, .pointingDevice]
        default: [.pointingDevice]
        }
    }
}

struct VMKeyStroke: Equatable, Sendable {
    static let maximumTextBytes = 4096

    enum Modifier: String, Sendable, Codable, CaseIterable {
        case command, shift, option, control

        var code: UInt16 {
            switch self {
            case .command: UInt16(kVK_Command)
            case .shift: UInt16(kVK_Shift)
            case .option: UInt16(kVK_Option)
            case .control: UInt16(kVK_Control)
            }
        }

        var flags: NSEvent.ModifierFlags {
            // flagsChanged identifies which side of the keyboard changed.
            switch self {
            case .command: [.command, .init(rawValue: UInt(NX_DEVICELCMDKEYMASK))]
            case .shift: [.shift, .init(rawValue: UInt(NX_DEVICELSHIFTKEYMASK))]
            case .option: [.option, .init(rawValue: UInt(NX_DEVICELALTKEYMASK))]
            case .control: [.control, .init(rawValue: UInt(NX_DEVICELCTLKEYMASK))]
            }
        }
    }

    let code: UInt16
    var modifiers: [Modifier] = []

    /// Physical ANSI keys. Only the guest knows its active keyboard layout.
    private static let characters: [Character: VMKeyStroke] = {
        var keys = [Character: VMKeyStroke]()
        func row(_ normal: String, _ shifted: String, _ codes: [Int]) {
            precondition(normal.count == shifted.count && normal.count == codes.count)
            for ((base, upper), code) in zip(zip(normal, shifted), codes) {
                keys[base] = Self(code: UInt16(code))
                keys[upper] = Self(code: UInt16(code), modifiers: [.shift])
            }
        }
        row("`1234567890-=", "~!@#$%^&*()_+", [
            kVK_ANSI_Grave, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
            kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0, kVK_ANSI_Minus, kVK_ANSI_Equal
        ])
        row("qwertyuiop[]\\", "QWERTYUIOP{}|", [
            kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_R, kVK_ANSI_T, kVK_ANSI_Y,
            kVK_ANSI_U, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_Backslash
        ])
        row("asdfghjkl;'", "ASDFGHJKL:\"", [
            kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
            kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_Semicolon, kVK_ANSI_Quote
        ])
        row("zxcvbnm,./", "ZXCVBNM<>?", [
            kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_B, kVK_ANSI_N,
            kVK_ANSI_M, kVK_ANSI_Comma, kVK_ANSI_Period, kVK_ANSI_Slash
        ])
        keys[" "] = Self(code: UInt16(kVK_Space))
        keys["\t"] = Self(code: UInt16(kVK_Tab))
        for newline: Character in ["\n", "\r", "\r\n"] { keys[newline] = Self(code: UInt16(kVK_Return)) }
        return keys
    }()

    private static let named: [String: Int] = [
        "return": kVK_Return, "space": kVK_Space, "tab": kVK_Tab, "escape": kVK_Escape,
        "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12
    ]

    static func chord(_ chord: String) throws -> Self {
        let parts = chord.lowercased().components(separatedBy: "+")
        let key = parts.last ?? ""
        var stroke: Self
        if let code = named[key] {
            stroke = Self(code: UInt16(code))
        } else if key.count == 1, let character = key.first, let value = characters[character] {
            stroke = value
        } else {
            throw ControlError(.failure, "Unknown key. Use a key such as a, return, or command+shift+4.")
        }
        for name in parts.dropLast() {
            guard let modifier = Modifier(rawValue: name), !stroke.modifiers.contains(modifier) else {
                throw ControlError(.failure, "Use command, option, control and shift at most once each.")
            }
            stroke.modifiers.append(modifier)
        }
        return stroke
    }

    static func typing(_ text: String) throws -> [Self] {
        guard !text.isEmpty, text.utf8.count <= maximumTextBytes else {
            throw ControlError(.failure, "Supply between 1 and 4096 bytes of text.")
        }
        return try text.map { character in
            guard let stroke = characters[character] else {
                throw ControlError(.unsupported, "Typing supports printable US ASCII, Tab and Return.")
            }
            return stroke
        }
    }
}
