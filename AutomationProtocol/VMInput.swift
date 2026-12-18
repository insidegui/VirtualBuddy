import Foundation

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
    case click(Pixel, button: Button, count: Int, modifiers: [Modifier])
    case drag(from: Pixel, to: Pixel)
    case scroll(dx: Int32, dy: Int32)

    enum Modifier: String, Sendable, Codable, CaseIterable {
        case command, shift, option, control
    }
}
