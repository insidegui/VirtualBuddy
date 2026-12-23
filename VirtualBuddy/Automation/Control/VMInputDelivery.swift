import AppKit
import AVFoundation
import Virtualization
import VirtualUI

extension VMInput.Pixel {
    func location(display: CGSize, bounds: CGRect, flipped: Bool) throws -> CGPoint {
        guard x >= 0, y >= 0, CGFloat(x) < display.width, CGFloat(y) < display.height, !bounds.isEmpty else {
            throw ControlError(.failure, "Choose a point inside the current \(Int(display.width)) × \(Int(display.height)) display.")
        }

        let frame = AVMakeRect(aspectRatio: display, insideRect: bounds)
        let dx = (CGFloat(x) + 0.5) * frame.width / display.width
        let dy = (CGFloat(y) + 0.5) * frame.height / display.height
        return CGPoint(x: frame.minX + dx, y: flipped ? frame.minY + dy : frame.maxY - dy)
    }
}

/// Calls the VM's own responders directly. Never enqueue an event on the host or route it to the key window.
@MainActor
struct VMInputDelivery {
    private let session: VirtualMachineSessionUI
    private let action: VMInput
    private let machine: VZVirtualMachine
    private let view: VZVirtualMachineView
    private let window: NSWindow
    private let display: VZGraphicsDisplay
    private let size: CGSize
    private let frame: CGRect

    init(session: VirtualMachineSessionUI, action: VMInput) throws {
        guard let view = session.displayView(requiring: action.devices),
              let window = view.window, let machine = view.virtualMachine,
              let display = machine.graphicsDevices.first?.displays.first else {
            throw ControlError(.invalidState, "Wait for the display and input devices to be ready.")
        }
        self.session = session
        self.action = action
        self.view = view
        self.window = window
        self.machine = machine
        self.display = display
        self.size = display.sizeInPixels
        self.frame = view.convert(view.bounds, to: nil)
    }

    func send(timeout: Double?, validate: () throws -> Void = {}) async throws {
        let start = ContinuousClock.now

        var interrupted = false
        var release: (() -> Void)?
        let restoreHandler = session.onAutomationInterruption {
            interrupted = true
            let cleanup = release
            release = nil
            cleanup?()
        }
        defer {
            restoreHandler()
            release?()
        }

        func checkTarget() throws {
            try Task.checkCancellation()
            try validate()
            if let timeout, start.duration(to: .now) >= .seconds(timeout) {
                throw ControlError(.timedOut, "Stopped sending input after the timeout. Some events may have been delivered.")
            }
            guard !interrupted, session.displayView(requiring: action.devices) === view,
                  view.window === window, view.virtualMachine === machine else {
                throw ControlError(.invalidState, "The virtual machine stopped accepting input.")
            }
            if action.devices.contains(.pointingDevice), display.sizeInPixels != size || view.convert(view.bounds, to: nil) != frame {
                throw ControlError(.invalidState, "The display changed during the gesture.")
            }
        }

        try checkTarget()
        switch action {
        case .key(let chord):
            try press(VMKeyStroke.chord(chord))
        case .type(let text):
            // Validate the entire string before sending the first key.
            let strokes = try VMKeyStroke.typing(text)
            for (index, stroke) in strokes.enumerated() {
                if index > 0 {
                    try await Task.sleep(for: .milliseconds(12))
                    try checkTarget()
                }
                try press(stroke)
            }
        case .move(let pixel):
            view.mouseMoved(with: try mouse(.mouseMoved, at: location(pixel)))
        case .click(let pixel, let button, let count, let modifiers):
            guard VMInput.clickCount.contains(count) else { throw ControlError(.failure, "Choose a click count from 1 to 3.") }
            guard Set(modifiers).count == modifiers.count else { throw ControlError(.failure, "Specify each modifier only once.") }
            let point = try location(pixel)
            view.mouseMoved(with: try mouse(.mouseMoved, at: point))

            // The virtual keyboard and pointer deliver reports independently. Give the
            // guest a lead-in and hold time, just as with a physical modifier-click.
            let held = try pressModifiers(modifiers)
            release = { releaseModifiers(held.releases) }
            if !modifiers.isEmpty {
                try await Task.sleep(for: .milliseconds(35))
                try checkTarget()
            }
            for click in 1...count {
                if click > 1 {
                    try await Task.sleep(for: .milliseconds(60))
                    try checkTarget()
                }
                try clickButton(button, at: point, count: click, flags: held.flags)
            }
            if !modifiers.isEmpty {
                try await Task.sleep(for: .milliseconds(35))
            }
        case .drag(let from, let to):
            let start = try location(from)
            let end = try location(to)
            var up = try mouse(.leftMouseUp, at: start, count: 1)
            view.mouseMoved(with: try mouse(.mouseMoved, at: start))
            view.mouseDown(with: try mouse(.leftMouseDown, at: start, count: 1))
            release = { if view.virtualMachine === machine { view.mouseUp(with: up) } }
            for step in 1...24 {
                try await Task.sleep(for: .milliseconds(12))
                try checkTarget()
                let t = CGFloat(step) / 24
                let point = CGPoint(x: start.x + t * (end.x - start.x), y: start.y + t * (end.y - start.y))
                up = try mouse(.leftMouseUp, at: point, count: 1)
                view.mouseDragged(with: try mouse(.leftMouseDragged, at: point, count: 1))
            }
        case .scroll(let dx, let dy):
            guard VMInput.scrollDelta.contains(Int(dx)), VMInput.scrollDelta.contains(Int(dy)), dx != 0 || dy != 0 else {
                throw ControlError(.failure, "Specify a nonzero scroll delta of up to 4096 pixels per axis.")
            }
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { throw Self.eventError }
            view.scrollWheel(with: event)
        }
    }

    private static var eventError: ControlError { ControlError(.failure, "AppKit couldn't create the input event.") }

    private func location(_ pixel: VMInput.Pixel) throws -> CGPoint {
        let point = try pixel.location(display: size, bounds: view.bounds, flipped: view.isFlipped)
        return view.convert(point, to: nil)
    }

    private func clickButton(_ button: VMInput.Button, at point: CGPoint, count: Int, flags: NSEvent.ModifierFlags) throws {
        switch button {
        case .left:
            let up = try mouse(.leftMouseUp, at: point, count: count, flags: flags)
            view.mouseDown(with: try mouse(.leftMouseDown, at: point, count: count, flags: flags))
            view.mouseUp(with: up)
        case .right:
            let up = try mouse(.rightMouseUp, at: point, count: count, flags: flags)
            view.rightMouseDown(with: try mouse(.rightMouseDown, at: point, count: count, flags: flags))
            view.rightMouseUp(with: up)
        case .middle:
            let up = try mouse(.otherMouseUp, at: point, count: count, flags: flags)
            view.otherMouseDown(with: try mouse(.otherMouseDown, at: point, count: count, flags: flags))
            view.otherMouseUp(with: up)
        }
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, count: Int = 0, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try Self.mouseEvent(type, at: point, count: count, flags: flags, windowNumber: window.windowNumber)
    }

    static func mouseEvent(
        _ type: NSEvent.EventType, at point: CGPoint, count: Int, flags: NSEvent.ModifierFlags, windowNumber: Int
    ) throws -> NSEvent {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 0
        ) else { throw Self.eventError }
        // The AppKit constructor sets buttonNumber to zero even for right and other
        // events. Keep its window coordinates and set the physical button explicitly.
        let button: CGMouseButton
        switch type {
        case .rightMouseDown, .rightMouseUp: button = .right
        case .otherMouseDown, .otherMouseUp: button = .center
        default: return event
        }
        guard let cg = event.cgEvent else { throw Self.eventError }
        cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
        guard let result = NSEvent(cgEvent: cg), result.buttonNumber == Int(button.rawValue) else { throw Self.eventError }
        return result
    }

    private func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: code
        ) else { throw Self.eventError }
        return event
    }

    private func press(_ stroke: VMKeyStroke) throws {
        let held = try pressModifiers(stroke.modifiers)
        defer { releaseModifiers(held.releases) }
        let down = try key(.keyDown, stroke.code, held.flags)
        let up = try key(.keyUp, stroke.code, held.flags)
        view.keyDown(with: down)
        view.keyUp(with: up)
    }

    /// Prepare all release events before pressing the first modifier.
    private func pressModifiers(_ modifiers: [VMKeyStroke.Modifier]) throws -> (flags: NSEvent.ModifierFlags, releases: [NSEvent]) {
        var flags = NSEvent.ModifierFlags()
        var down = [NSEvent]()
        var up = [NSEvent]()
        for modifier in modifiers {
            up.append(try key(.flagsChanged, modifier.code, flags))
            flags.formUnion(modifier.flags)
            down.append(try key(.flagsChanged, modifier.code, flags))
        }
        for event in down { view.flagsChanged(with: event) }
        return (flags, up)
    }

    private func releaseModifiers(_ events: [NSEvent]) {
        guard view.virtualMachine === machine else { return }
        for event in events.reversed() { view.flagsChanged(with: event) }
    }
}
