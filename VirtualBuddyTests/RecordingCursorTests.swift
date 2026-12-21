import AppKit
import Testing
@testable import VirtualBuddy

@MainActor
struct RecordingCursorTests {
    private final class Framebuffer: NSView {
        @objc dynamic var cursor: NSCursor?
        @objc dynamic var showsCursor = false

        func waitForVisibility(_ expected: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(1)
            while showsCursor != expected && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(showsCursor == expected)
        }
    }

    @Test func clearsThePreviousImageWhenTheGuestHidesItsCursor() async throws {
        let view = Framebuffer()
        view.cursor = .arrow
        let recording = try #require(RecordingCursor(framebuffer: view, visible: true))
        defer { recording.restore() }
        #expect(view.showsCursor)
        view.cursor = nil
        try await view.waitForVisibility(false)
        view.cursor = .iBeam
        try await view.waitForVisibility(true)
        view.showsCursor = false
        try await view.waitForVisibility(true)
        recording.restore()
        #expect(!view.showsCursor)
    }

    @Test func cursorCanAppearAfterRecordingStarts() async throws {
        let view = Framebuffer()
        let recording = try #require(RecordingCursor(framebuffer: view, visible: true))
        defer { recording.restore() }
        #expect(!view.showsCursor)
        view.cursor = .arrow
        try await view.waitForVisibility(true)
    }

    @Test func hiddenCursorOverridesAndRestoresAnEnabledRenderer() async throws {
        let view = Framebuffer()
        view.showsCursor = true
        view.cursor = .arrow
        let recording = try #require(RecordingCursor(framebuffer: view, visible: false))
        defer { recording.restore() }
        #expect(!view.showsCursor)
        view.showsCursor = true
        try await view.waitForVisibility(false)
        recording.restore()
        #expect(view.showsCursor)
    }

    @Test func ignoresViewsWithoutThePrivateProperties() {
        #expect(RecordingCursor(framebuffer: NSView(), visible: true) == nil)
    }
}
