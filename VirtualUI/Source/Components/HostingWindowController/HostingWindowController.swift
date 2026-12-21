import Cocoa
import SwiftUI
import VirtualCore

let defaultHostingWindowStyleMask: NSWindow.StyleMask = [.titled, .miniaturizable, .resizable, .closable, .fullSizeContentView]

public final class HostingWindowController<Content>: NSWindowController, NSWindowDelegate where Content: View {

    public typealias WindowCloseBlock = ((HostingWindowController<Content>) -> Void)

    /// Invoked shortly before the hosting window controller's window is closed.
    private var onWindowClose: WindowCloseBlock?

    private static func makeDefaultWindow() -> NSWindow {
        HostingWindow(
            contentRect: NSRect(x: 0, y: 0, width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric),
            styleMask: defaultHostingWindowStyleMask,
            backing: .buffered,
            defer: false,
            screen: nil
        )
    }

    /// When `true`, the app runs with the regular activation policy for as long as the window is open,
    /// which allows accessory apps to have a Dock icon and a main menu while showing regular windows.
    public let requiresRegularActivationPolicy: Bool

    private var activationPolicyAssertion: AppActivationPolicyAssertion?

    public init(id: String? = nil, rootView: Content, requiresRegularActivationPolicy: Bool = false, windowFactory: (() -> NSWindow)? = nil, onWindowClose: WindowCloseBlock? = nil) {
        self.requiresRegularActivationPolicy = requiresRegularActivationPolicy

        let window = windowFactory?() ?? Self.makeDefaultWindow()

        if let id {
            window.identifier = .init(id)
        }
        
        super.init(window: window)

        let controller = NSHostingController(
            rootView: rootView
                .environment(\.closeWindow, { [weak self] in self?.close() })
                .environment(\.cocoaWindow, window)
        )
        
        contentViewController = controller
        window.setContentSize(controller.view.fittingSize)
        
        window.isReleasedWhenClosed = false
        window.delegate = self

        self.onWindowClose = onWindowClose
    }
    
    public required init?(coder: NSCoder) {
        fatalError()
    }
    
    public override func showWindow(_ sender: Any?) {
        if requiresRegularActivationPolicy, activationPolicyAssertion == nil {
            activationPolicyAssertion = NSApp.requestRegularActivationPolicy()
        }

        super.showWindow(sender)
        
        window?.center()
    }

    public func windowWillClose(_ notification: Notification) {
        activationPolicyAssertion?.invalidate()
        activationPolicyAssertion = nil

        // A stopped guest can still have a SwiftUI toolbar, a first responder
        // and an old display graph. Release the hosted hierarchy together.
        window?.makeFirstResponder(nil)
        window?.toolbar = nil
        contentViewController = nil
        window?.contentView = nil
        onWindowOcclusionStateChanged = nil
        onWindowClose?(self)
        
        /// Ensures references in the closure are not retained past the lifetime of the window.
        /// Opening a new hosting window controller requires going through ``OpenCocoaWindowAction``,
        /// which sets up the callback again if needed.
        onWindowClose = nil
    }
    
    var viewRendersWindowChrome: Bool = false {
        didSet {
            guard viewRendersWindowChrome != oldValue else { return }
            DispatchQueue.main.async { self.configureChrome() }
        }
    }
    
    private func configureChrome() {
        if viewRendersWindowChrome {
            window?.styleMask.remove(.titled)
            window?.styleMask.insert(.borderless)
            window?.backgroundColor = .clear
            window?.isOpaque = false
        } else {
            window?.styleMask.remove(.borderless)
            window?.styleMask.insert(.titled)
            window?.backgroundColor = .windowBackgroundColor
            window?.isOpaque = true
        }
    }
    
    var onWindowOcclusionStateChanged: ((NSWindow.OcclusionState) -> Void)? = nil
    
    public func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let state = window?.occlusionState else { return }
        onWindowOcclusionStateChanged?(state)
    }
    
    public func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [
            .autoHideDock,
            .autoHideMenuBar,
            .autoHideToolbar,
            .fullScreen
        ]
    }

    var confirmBeforeClosingCallback: () async -> Bool {
        get {
            guard let hostingWindow = window as? HostingWindow else {
                preconditionFailure("confirmBeforeClosing can't be used with custom window types in HostingWindowController")
            }
            return hostingWindow.confirmBeforeClosingCallback
        }
        set {
            precondition(window is HostingWindow, "confirmBeforeClosing can't be used with custom window types in HostingWindowController")
            (window as? HostingWindow)?.confirmBeforeClosingCallback = newValue
        }
    }
    
}

extension HostingWindowController: WindowChromeConsumer { }

protocol WindowChromeConsumer: AnyObject {
    var viewRendersWindowChrome: Bool { get set }
    var onWindowOcclusionStateChanged: ((NSWindow.OcclusionState) -> Void)? { get set }
    var confirmBeforeClosingCallback: () async -> Bool { get set }
}

@MainActor
protocol AlternativeWindowClosing: AnyObject {
    func confirmAlternativeClose() async -> Bool
}

final class HostingWindow: VBRestorableWindow {
    
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var confirmBeforeClosingCallback: () async -> Bool = { true }

    weak var alternativeCloseDelegate: (any AlternativeWindowClosing)?

    override func performClose(_ sender: Any?) {
        /// This addresses a weird issue introduced after #257 where for some reason `VMController`
        /// was being retained by a SwiftUI button when closing a VM window using Command+W
        /// after opening multiple VM windows.
        /// The button that was retaining the controller though a closure context was one of
        /// the toolbar buttons, and for some reason not going directly through our `close()`
        /// implementation here was triggering the leak :(
        close()
    }

    /// Repeated requests to close while one is waiting for its confirmation (which may involve saving) are ignored.
    private var isWaitingForCloseConfirmation = false

    override func close() {
        // The title-bar close button calls close() directly, bypassing performClose(_:).
        // Resolve the gesture synchronously, before asynchronous confirmation loses its event context.
        close(usingAlternativeAction: isOptionClickOnCloseButton)
    }

    private var isOptionClickOnCloseButton: Bool {
        guard alternativeCloseDelegate != nil,
              let event = NSApp.currentEvent,
              event.window === self,
              event.type == .leftMouseUp || event.type == .leftMouseDown,
              event.modifierFlags.contains(.option),
              let button = standardWindowButton(.closeButton),
              button.isEnabled, !button.isHiddenOrHasHiddenAncestor else { return false }

        // A modifier held during another action must not change how this window closes.
        let location = button.convert(event.locationInWindow, from: nil)
        return button.bounds.contains(location)
    }

    func performAlternativeClose() {
        close(usingAlternativeAction: true)
    }

    private func close(usingAlternativeAction: Bool) {
        guard !isWaitingForCloseConfirmation else { return }
        guard !usingAlternativeAction || attachedSheet == nil else { return }
        isWaitingForCloseConfirmation = true

        Task { @MainActor in
            await confirmAndClose(usingAlternativeAction: usingAlternativeAction)
        }
    }

    /// A caller removing the document must wait for the actual window close.
    func closeAndWait() async {
        guard !isWaitingForCloseConfirmation, attachedSheet == nil else { return }
        isWaitingForCloseConfirmation = true
        await confirmAndClose(usingAlternativeAction: false)
    }

    private func confirmAndClose(usingAlternativeAction: Bool) async {
        defer { isWaitingForCloseConfirmation = false }
        if usingAlternativeAction, let alternativeCloseDelegate {
            guard await alternativeCloseDelegate.confirmAlternativeClose() else { return }
        } else {
            guard await confirmBeforeClosingCallback() else { return }
        }
        #if DEBUG
        // ReplayKit can keep the last captured NSWindow alive after close.
        // Verify that our controllers are released and the window is empty,
        // even if another framework still owns the AppKit window.
        if VBMemoryLeakDebugAssertions._vb_debugAssertionsEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak owner = windowController, weak content = contentViewController] in
                assert(owner == nil, "The hosting window controller was retained after close.")
                assert(content == nil, "The hosted view controller was retained after close.")
                assert(self?.contentViewController == nil && self?.toolbar == nil, "A closed window still hosts its session.")
            }
        }
        #endif
        // Automation can close a window without another AppKit event.
        autoreleasepool { super.close() }
    }
}
