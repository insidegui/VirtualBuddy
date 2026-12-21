import AppKit
import Virtualization

/// Draw the guest pointer inside the captured window. ScreenCaptureKit's own
/// cursor is the host pointer, which need not be anywhere near the VM.
@MainActor
final class RecordingCursor: NSObject {
    private let framebuffer: NSView
    private let original: Bool
    private let visible: Bool
    private var active = true

    static func install(in view: VZVirtualMachineView?, visible: Bool) -> RecordingCursor? {
        guard let type = NSClassFromString("_VZFramebufferView"),
              let framebuffer = view?.subviews.first(where: { $0.isKind(of: type) }) else { return nil }
        return RecordingCursor(framebuffer: framebuffer, visible: visible)
    }

    init?(framebuffer: NSView, visible: Bool) {
        // These are private Objective-C properties. If the framework changes,
        // leave the display alone and continue recording without the overlay.
        let signatures = ["cursor": "@16@0:8", "setCursor:": "v24@0:8@16",
                          "showsCursor": "B16@0:8", "setShowsCursor:": "v20@0:8B16"]
        for (name, signature) in signatures {
            guard let method = class_getInstanceMethod(type(of: framebuffer), NSSelectorFromString(name)),
                  let encoding = method_getTypeEncoding(method), String(cString: encoding) == signature else { return nil }
        }
        guard let original = framebuffer.value(forKey: "showsCursor") as? Bool else { return nil }
        self.framebuffer = framebuffer
        self.original = original
        self.visible = visible
        super.init()

        // Virtualization can change its rendering mode when the host pointer
        // enters or leaves the window, even if the guest cursor is unchanged.
        framebuffer.addObserver(self, forKeyPath: "showsCursor", context: nil)
        if visible { framebuffer.addObserver(self, forKeyPath: "cursor", context: nil) }
        update()
    }

    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        // Let the framework finish updating its image view before reconciling.
        Task { @MainActor [weak self] in self?.update() }
    }

    private func update() {
        guard active else { return }
        // With showsCursor set, a nil cursor leaves the last image in place.
        // Turning the renderer off removes it until the guest sends a new one.
        setVisible(visible && framebuffer.value(forKey: "cursor") is NSCursor)
    }

    private func setVisible(_ value: Bool) {
        guard framebuffer.value(forKey: "showsCursor") as? Bool != value else { return }
        framebuffer.setValue(value, forKey: "showsCursor")
    }

    func restore() {
        guard active else { return }
        active = false
        framebuffer.removeObserver(self, forKeyPath: "showsCursor")
        if visible { framebuffer.removeObserver(self, forKeyPath: "cursor") }
        setVisible(original)
    }
}
