import AppKit
import Carbon.HIToolbox
import Testing
@testable import VirtualBuddy

struct VMInputTests {
    @Test func printableUSKeyboard() throws {
        let printable = String((32...126).map { Character(Unicode.Scalar($0)!) })
        let strokes = try VMKeyStroke.typing(printable)
        #expect(strokes.count == 95)
        #expect(Set(strokes.map { Int($0.code) + ($0.modifiers.contains(.shift) ? 256 : 0) }).count == 95)
        #expect(try VMKeyStroke.typing("A!\t\r\n") == [
            VMKeyStroke(code: UInt16(kVK_ANSI_A), modifiers: [.shift]),
            VMKeyStroke(code: UInt16(kVK_ANSI_1), modifiers: [.shift]),
            VMKeyStroke(code: UInt16(kVK_Tab)),
            VMKeyStroke(code: UInt16(kVK_Return))
        ])
    }

    @Test func keyboardShortcuts() throws {
        #expect(try VMKeyStroke.chord("Command+Shift+G") == VMKeyStroke(code: UInt16(kVK_ANSI_G), modifiers: [.command, .shift]))
        #expect(try VMKeyStroke.chord("option+left") == VMKeyStroke(code: UInt16(kVK_LeftArrow), modifiers: [.option]))
        #expect(try VMKeyStroke.chord("control+space") == VMKeyStroke(code: UInt16(kVK_Space), modifiers: [.control]))
        for invalid in ["", "command", "command+", "option++a", "shift+shift+f", "unknown+g", "unknown"] {
            #expect(throws: ControlError.self) { try VMKeyStroke.chord(invalid) }
        }
    }

    @Test func unsupportedInputFailsBeforeTyping() {
        for invalid in ["", "abc🙂", "abc\u{1B}", String(repeating: "x", count: VMKeyStroke.maximumTextBytes + 1)] {
            #expect(throws: ControlError.self) { try VMKeyStroke.typing(invalid) }
        }
    }

    @Test func pixelsMapToCentersInsideTheDisplayedImage() throws {
        let display = CGSize(width: 1600, height: 1200)
        let wide = CGRect(x: 10, y: 30, width: 1000, height: 600)
        let tall = CGRect(x: 0, y: 0, width: 800, height: 900)
        let first = VMInput.Pixel(x: 0, y: 0)
        let last = VMInput.Pixel(x: 1599, y: 1199)
        #expect(try first.location(display: display, bounds: wide, flipped: false) == CGPoint(x: 110.25, y: 629.75))
        #expect(try last.location(display: display, bounds: wide, flipped: false) == CGPoint(x: 909.75, y: 30.25))
        #expect(try first.location(display: display, bounds: tall, flipped: true) == CGPoint(x: 0.25, y: 150.25))
        #expect(try last.location(display: display, bounds: tall, flipped: true) == CGPoint(x: 799.75, y: 749.75))
        for (x, y) in [(-1, 0), (0, -1), (1600, 0), (0, 1200)] {
            #expect(throws: ControlError.self) { try VMInput.Pixel(x: x, y: y).location(display: display, bounds: wide, flipped: false) }
        }
    }

    @MainActor
    @Test func appKitEventsCarryThePhysicalButtonAndWindowLocation() throws {
        let window = NSWindow(contentRect: CGRect(x: 20, y: 50, width: 600, height: 400), styleMask: .titled, backing: .buffered, defer: false)
        let point = CGPoint(x: 123, y: 234)
        for (type, button) in [(NSEvent.EventType.leftMouseDown, 0), (.rightMouseDown, 1), (.otherMouseDown, 2)] {
            let event = try VMInputDelivery.mouseEvent(type, at: point, count: 2, flags: .shift, windowNumber: window.windowNumber)
            #expect(event.type == type)
            #expect(event.buttonNumber == button)
            #expect(event.windowNumber == window.windowNumber)
            #expect(event.locationInWindow == point)
            #expect(event.modifierFlags.contains(.shift))
            #expect(event.clickCount == 2)
        }
    }
}
