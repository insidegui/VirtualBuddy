//
//  SwiftUIVMView.swift
//  VirtualBuddy
//
//  Created by Guilherme Rambo on 07/04/22.
//

import SwiftUI
import Cocoa
import BuddyUI
import Virtualization
import VirtualCore

/// Controls the input events that are delivered to the virtual machine.
struct VMEventDeliveryMask: OptionSet, Sendable, CustomStringConvertible {
    let rawValue: UInt32

    static let keyboard = VMEventDeliveryMask(rawValue: 1 << 0)
    static let mouse = VMEventDeliveryMask(rawValue: 1 << 1)

    static let all: VMEventDeliveryMask = [.keyboard, .mouse]
    static let none: VMEventDeliveryMask = []

    var description: String {
        guard !isEmpty else { return "<empty>" }

        var elements = [String]()
        if contains(.mouse) { elements.append("mouse") }
        if contains(.keyboard) { elements.append("keyboard") }
        return elements.joined(separator: "|")
    }
}


private extension EnvironmentValues {
    @Entry var virtualMachineEventDeliveryMask = VMEventDeliveryMask.all
}

extension View {
    func virtualMachineEventDeliveryMask(_ mask: VMEventDeliveryMask) -> some View {
        environment(\.virtualMachineEventDeliveryMask, mask)
    }
}

struct SwiftUIVMView: NSViewControllerRepresentable {
    
    typealias NSViewControllerType = VMViewController
    
    @Binding var controllerState: VMController.State
    let captureSystemKeysEnabled: Bool
    var isDFUModeVM: Bool
    var vmECID: UInt64?
    @Binding var automaticallyReconfiguresDisplay: Bool
    var session: VirtualMachineSessionUI?
    var acceptsLocalInput = true
    /// Called with the progress of the shortcuts that toggle input devices when held down.
    /// The shortcuts are only enabled when a handler is provided.
    var onInputToggleHold: ((VMInputToggleHoldEvent) -> Void)? = nil

    func makeNSViewController(context: Context) -> VMViewController {
        let controller = VMViewController()
        controller.vmECID = vmECID
        controller.isDFUModeVM = isDFUModeVM
        controller.captureSystemKeysEnabled = captureSystemKeysEnabled
        controller.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
        session?.machineView = controller.vmView
        return controller
    }
    
    func updateNSViewController(_ nsViewController: VMViewController, context: Context) {
        nsViewController.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay

        nsViewController.vmECID = vmECID
        nsViewController.isDFUModeVM = isDFUModeVM
        nsViewController.vmView.acceptsLocalInput = acceptsLocalInput
        nsViewController.eventDeliveryMask = context.environment.virtualMachineEventDeliveryMask
        nsViewController.inputToggleHoldHandler = onInputToggleHold

        if case .running(let vm) = controllerState {
            nsViewController.virtualMachine = vm
        } else {
            nsViewController.virtualMachine = nil
        }
    }

}

final class VMViewController: NSViewController {

    var isDFUModeVM: Bool = false {
        didSet {
            guard isDFUModeVM != oldValue, isViewLoaded else { return }

            handleDFUTransition(.init(wasInDFU: oldValue, isInDFU: isDFUModeVM))
        }
    }

    var vmECID: UInt64? {
        didSet {
            guard vmECID != nil, vmECID != oldValue, isDFUModeVM, isViewLoaded else { return }

            /// Force update of DFU state to display the ECID.
            handleDFUTransition(.enter)
        }
    }

    var automaticallyReconfiguresDisplay: Bool = true {
        didSet {
            guard #available(macOS 14.0, *), automaticallyReconfiguresDisplay != oldValue else { return }
            vmView.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
        }
    }

    var virtualMachine: VZVirtualMachine? {
        didSet {
            guard virtualMachine !== oldValue else { return }
            vmView.interruptAutomation?()
            vmView.virtualMachine = virtualMachine
        }
    }

    private var canShowDFUView: Bool {
        #if DEBUG
        return ProcessInfo.isSwiftUIPreview || virtualMachine != nil
        #else
        return virtualMachine != nil
        #endif
    }

    var captureSystemKeysEnabled: Bool {
        get { vmView.capturesSystemKeysEnabled }
        set { vmView.capturesSystemKeysEnabled = newValue }
    }

    var eventDeliveryMask: VMEventDeliveryMask {
        get { vmView.eventDeliveryMask }
        set { vmView.eventDeliveryMask = newValue }
    }

    var inputToggleHoldHandler: ((VMInputToggleHoldEvent) -> Void)? {
        get { vmView.inputToggleHoldHandler }
        set { vmView.inputToggleHoldHandler = newValue }
    }

    fileprivate lazy var vmView: VirtualBuddyVMView = {
        VirtualBuddyVMView(frame: .zero)
    }()
    
    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        
        if #available(macOS 14.0, *) {
            vmView.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
        }

        vmView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vmView)

        NSLayoutConstraint.activate([
            vmView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            vmView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            vmView.topAnchor.constraint(equalTo: view.topAnchor),
            vmView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        
        guard let window = view.window else { return }
        
        window.makeFirstResponder(vmView)
        
        if isDFUModeVM { handleDFUTransition(.enter) }
    }

    enum DFUTransition: Hashable {
        case enter
        case exit
        case invalid

        init(wasInDFU: Bool, isInDFU: Bool) {
            if wasInDFU, !isInDFU {
                self = .exit
            } else if isInDFU, !wasInDFU {
                self = .enter
            } else {
                self = .invalid
            }
        }
    }

    private func handleDFUTransition(_ transition: DFUTransition) {
        switch transition {
        case .enter:
            showDFUView()
        case .exit:
            hideDFUView()
        case .invalid:
            break
        }
    }

    private var currentDFUView: NSView?

    private func showDFUView() {
        currentDFUView?.removeFromSuperview()

        guard canShowDFUView else { return }

        let dfuView = NSHostingView(rootView: DFUStatusView(ecid: vmECID))
        dfuView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dfuView)

        NSLayoutConstraint.activate([
            dfuView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            dfuView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            dfuView.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: 16),
            dfuView.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -16),
            dfuView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            dfuView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func hideDFUView() {
        currentDFUView?.removeFromSuperview()
    }
}

struct DFUStatusView: View {
    var ecid: UInt64?

    @Environment(\.numberDisplayMode)
    private var numberDisplayMode

    var body: some View {
        VStack(spacing: 22) {
            VStack {
                Image(systemName: "cpu")
                    .imageScale(.large)
                Text("DFU Mode Active")
            }
            .font(.system(.largeTitle, design: .rounded))

            VStack(spacing: 8) {
                Text("This virtual machine is running in DFU mode.")
                    .font(.system(.title2, design: .rounded, weight: .medium))

                if let ecid {
                    HStack(spacing: 0) {
                        Text("ECID: ")
                            .font(.headline)

                        Text("\(ecid.formatted(mode: numberDisplayMode))")
                            .textSelection(.enabled)
                            .font(.headline.weight(.regular).monospaced())
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension VMEventDeliveryMask {
    var allowsMouseEvents: Bool { contains(.mouse) }
    var allowsKeyboardEvents: Bool { contains(.keyboard) }
}

final class VirtualBuddyVMView: VZVirtualMachineView {
    var interruptAutomation: (@MainActor () -> Void)?

    var eventDeliveryMask = VMEventDeliveryMask.all {
        willSet {
            if !newValue.isSuperset(of: eventDeliveryMask) { interruptAutomation?() }
        }
        didSet {
            guard eventDeliveryMask != oldValue else { return }

            if oldValue.allowsKeyboardEvents != eventDeliveryMask.allowsKeyboardEvents {
                if eventDeliveryMask.allowsKeyboardEvents {
                    window?.makeFirstResponder(self)
                } else {
                    window?.makeFirstResponder(nextResponder)
                }

                updateCaptureSystemKeysState()
            }

            if oldValue.allowsMouseEvents != eventDeliveryMask.allowsMouseEvents {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    // Direct automation events still use the user’s keyboard and mouse toggles.
    var acceptsLocalInput = true {
        didSet {
            guard acceptsLocalInput != oldValue else { return }
            if !acceptsLocalInput, window?.firstResponder === self { window?.makeFirstResponder(nil) }
            updateCaptureSystemKeysState()
        }
    }

    var capturesSystemKeysEnabled: Bool = false {
        didSet {
            guard capturesSystemKeysEnabled != oldValue else { return }
            updateCaptureSystemKeysState()
        }
    }

    private func updateCaptureSystemKeysState() {
        /// We only want to enable capture system keys when the explicit setting is enabled and when keyboard event capture is also enabled.
        capturesSystemKeys = acceptsLocalInput && capturesSystemKeysEnabled && eventDeliveryMask.contains(.keyboard)

        UILog("eventDeliveryMask = \(eventDeliveryMask); capturesSystemKeysEnabled = \(capturesSystemKeysEnabled); capturesSystemKeys = \(capturesSystemKeys)")
    }

    // MARK: Input Toggle Shortcuts

    /// Called with the progress of the shortcuts that toggle input devices when held down.
    /// The shortcuts are only enabled when a handler is set.
    var inputToggleHoldHandler: ((VMInputToggleHoldEvent) -> Void)? {
        didSet {
            inputToggleHoldRecognizer.handler = inputToggleHoldHandler
            updateInputToggleMonitoring()
        }
    }

    private lazy var inputToggleHoldRecognizer = VMInputToggleHoldRecognizer()

    private var inputToggleEventMonitor: Any?

    private func updateInputToggleMonitoring() {
        let shouldMonitor = window != nil && inputToggleHoldHandler != nil

        guard shouldMonitor != (inputToggleEventMonitor != nil) else { return }

        if shouldMonitor {
            startInputToggleMonitoring()
        } else {
            stopInputToggleMonitoring()
        }
    }

    private func startInputToggleMonitoring() {
        /// The shortcuts must be recognized even when the view is not the first responder, which is the case when
        /// keyboard events are not being delivered to the guest, so the events are observed before they're dispatched.
        inputToggleEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            self?.observeInputToggleEvent(event)
            return event
        }

        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification, object: window)
    }

    private func stopInputToggleMonitoring() {
        if let inputToggleEventMonitor {
            NSEvent.removeMonitor(inputToggleEventMonitor)
            self.inputToggleEventMonitor = nil
        }

        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)

        inputToggleHoldRecognizer.reset()
    }

    private func observeInputToggleEvent(_ event: NSEvent) {
        guard let window, event.window === window, window.isKeyWindow else { return }

        switch event.type {
        case .flagsChanged:
            /// Modifier keys pressed while a mouse button is down are part of a click or drag in the guest.
            inputToggleHoldRecognizer.modifiersChanged(to: NSEvent.pressedMouseButtons == 0 ? event.modifierFlags : [])
        default:
            /// Any other key or mouse button means the modifier keys are being held down for something else.
            inputToggleHoldRecognizer.interrupt()
        }
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        inputToggleHoldRecognizer.reset()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { interruptAutomation?() }
        super.viewWillMove(toWindow: newWindow)

        stopInputToggleMonitoring()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        updateInputToggleMonitoring()
    }

    // MARK: Event Filtering

    override var acceptsFirstResponder: Bool {
        guard acceptsLocalInput, eventDeliveryMask.allowsKeyboardEvents else { return false }
        return super.acceptsFirstResponder
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard eventDeliveryMask.allowsMouseEvents else { return false }
        return super.acceptsFirstMouse(for: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard acceptsLocalInput, eventDeliveryMask.allowsMouseEvents else { return nil }
        return super.hitTest(point)
    }

    override func isMousePoint(_ point: NSPoint, in rect: NSRect) -> Bool {
        guard eventDeliveryMask.allowsMouseEvents else { return false }
        return super.isMousePoint(point, in: rect)
    }

    override func mouseDown(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.mouseDragged(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.mouseExited(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.mouseMoved(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.rightMouseDown(with: event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.rightMouseDragged(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.rightMouseUp(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.otherMouseDown(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.otherMouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.otherMouseUp(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.smartMagnify(with: event)
    }

    override func rotate(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.rotate(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        guard eventDeliveryMask.allowsMouseEvents else { return }
        super.cursorUpdate(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard eventDeliveryMask.allowsKeyboardEvents else { return }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        guard eventDeliveryMask.allowsKeyboardEvents else { return }
        super.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard eventDeliveryMask.allowsKeyboardEvents else { return }
        super.flagsChanged(with: event)
    }
}

#if DEBUG
#Preview("VM View - DFU") {
    SwiftUIVMView(
        controllerState: .constant(.starting(nil)),
        captureSystemKeysEnabled: false,
        isDFUModeVM: true,
        vmECID: 7788022887768653863,
        automaticallyReconfiguresDisplay: .constant(false)
    )
}
#endif
