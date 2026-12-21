import AppKit
import Testing
import VirtualCore
@testable import VirtualUI

@MainActor
struct WindowResizingTests {
    @Test func sizesReferToContentAndConfiguredPixelsEvenWithAutomaticResizing() throws {
        let window = VBRestorableWindow(contentRect: CGRect(x: 20, y: 50, width: 600, height: 400),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.toolbar = NSToolbar()
        window.contentMinSize = CGSize(width: 400, height: 400)
        let screen = try #require(window.screen)
        let content = try #require(window.contentView)
        let display = VBDisplayDevice(width: 1024, height: 800, automaticallyReconfiguresDisplay: true)

        window.resize(to: .custom(CGSize(width: 640, height: 480)), for: display)
        #expect(content.bounds.size == CGSize(width: 640, height: 480))
        #expect(window.frame.height > content.bounds.height)

        window.resize(to: .pixelAccurate, for: display)
        let available = window.contentRect(forFrameRect: screen.visibleFrame)
        #expect(content.bounds.width == min(1024 / screen.backingScaleFactor, available.width))
        #expect(content.bounds.height == min(800 / screen.backingScaleFactor, available.height))

        window.resize(to: .custom(CGSize(width: 1, height: 1)), for: display)
        #expect(content.bounds.size == window.contentMinSize)
        window.resize(to: .custom(CGSize(width: Int.max, height: Int.max)), for: display)
        #expect(content.bounds.size == available.size)
    }
}
