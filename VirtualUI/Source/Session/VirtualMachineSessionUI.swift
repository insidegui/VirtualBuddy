import SwiftUI
import VirtualCore
import ManagedPreferencesUI
import Combine
import AVFoundation
import Virtualization

public final class VirtualMachineSessionUI: ObservableObject {

    public enum WindowSize: Equatable, Sendable {
        case pointAccurate
        case pixelAccurate
        case fitScreen
        case custom(CGSize)
    }

    @Published public var lockProportions = false

    @Published private(set) var eventDeliveryMask = VMEventDeliveryMask.all

    @Published var captureMouseEvents = true
    @Published var captureKeyboardEvents = true
    @Published var showingXcodeDebugSetup = false

    /// Presents the HUD that tells the user when an input device is connected or disconnected,
    /// and about the shortcut that can be held down to do so.
    let inputStatusHUD: VMInputStatusHUDPresenter

    let setWindowAspectRatio = PassthroughSubject<CGSize?, Never>()
    let resizeWindow = PassthroughSubject<WindowSize, Never>()
    let makeWindowKey = PassthroughSubject<Void, Never>()

    public let controller: VMController
    public let virtualMachine: VBVirtualMachine
    public let automationIdentity: AutomationIdentity?

    /// The session can outlive its display, for example when the VM stops.
    @MainActor weak var machineView: VirtualBuddyVMView?

    @MainActor
    public func setWindowMinimized(_ minimized: Bool) async throws -> Bool {
        guard let window = hostWindow, window.attachedSheet == nil,
              !window.styleMask.contains(.fullScreen), window.styleMask.contains(.miniaturizable),
              window.isVisible || window.isMiniaturized else { return false }
        if minimized != window.isMiniaturized {
            if minimized { window.miniaturize(nil) }
            else { window.deminiaturize(nil) }
        }
        // AppKit may return as soon as the Dock animation starts.
        let deadline = ContinuousClock.now + .seconds(5)
        while window.isMiniaturized != minimized || (!minimized && !window.isVisible) {
            guard hostWindow === window, ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
        return hostWindow === window
    }

    /// Use the session's configured resolution even when the guest is following the window.
    @MainActor
    public func windowDimensions(resizingTo size: WindowSize?) -> (size: CGSize, backingScaleFactor: CGFloat, minimized: Bool)? {
        guard let window = hostWindow as? VBRestorableWindow else { return nil }
        if let size {
            guard window.isVisible, !window.isMiniaturized, !window.styleMask.contains(.fullScreen),
                  window.attachedSheet == nil, window.screen != nil,
                  let display = controller.liveConfiguration.hardware.displayDevices.first else { return nil }
            window.resize(to: size, for: display)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        return (window.contentRect(forFrameRect: window.frame).size, window.backingScaleFactor, window.isMiniaturized)
    }

    /// Nest gesture cleanup inside longer observations. Restore the original view's
    /// handler when the operation ends, even if the window now has another view.
    @MainActor
    public func onAutomationInterruption(_ handler: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        guard let view = machineView else { return {} }
        let previous = view.interruptAutomation
        view.interruptAutomation = {
            handler()
            previous?()
        }
        return { [weak view] in view?.interruptAutomation = previous }
    }

    @MainActor
    public func displayView(requiring devices: Set<VMInputDevice> = []) -> VZVirtualMachineView? {
        guard let view = machineView, case .running(let vm) = controller.state,
              view.virtualMachine === vm, vm.state == .running, view.window != nil, !controller.options.bootInDFUMode
        else { return nil }

        // The session changes first. Wait until SwiftUI has also updated the view.
        for device in devices {
            guard eventDeliveryMask.contains(device.deliveryMask), view.eventDeliveryMask.contains(device.deliveryMask) else { return nil }
        }
        return view
    }

    /// What the session is waiting for while the window stays open, when that isn't visible in the controller state.
    @Published private(set) var activity: SessionActivity?

    /// The window that presents this session. Alerts are presented as sheets on it.
    weak var hostWindow: NSWindow? {
        didSet {
            (oldValue as? HostingWindow)?.alternativeCloseDelegate = nil
            (hostWindow as? HostingWindow)?.alternativeCloseDelegate = self
        }
    }

    /// Decides what closing the session involves. Repeated requests to close join the one that's already in progress.
    private(set) var closer: SessionCloseCoordinator!
    private var prompts: SessionAlertPrompts!

    private var cancellables = Set<AnyCancellable>()

    @MainActor
    public convenience init(with virtualMachine: VBVirtualMachine, library: VMLibraryController, options: VMSessionOptions?) {
        self.init(controller: VMController(with: virtualMachine, library: library, options: options))
    }

    @MainActor
    public init(controller: VMController) {
        self.controller = controller
        self.virtualMachine = controller.virtualMachineModel
        self.automationIdentity = try? AutomationIdentity(controller.virtualMachineModel)
        self.inputStatusHUD = VMInputStatusHUDPresenter()

        self.prompts = SessionAlertPrompts(ui: self)
        self.closer = SessionCloseCoordinator(controller: controller, prompts: prompts)

        $lockProportions.dropFirst().removeDuplicates().sink { [weak self] newValue in
            guard let self = self else { return }

            guard let display = self.controller.liveConfiguration.hardware.displayDevices.first else {
                assertionFailure("VM doesn't have a display")
                return
            }

            let ratio = newValue ? CGSize(width: display.width, height: display.height) : nil

            self.setWindowAspectRatio.send(ratio)
        }
        .store(in: &cancellables)

        controller.$virtualMachineModel
            .map(\.configuration.hardware.displayDevices)
            .removeDuplicates()
            .sink { [weak self] displays in
                guard let self, self.lockProportions, let display = displays.first else { return }
                self.setWindowAspectRatio.send(CGSize(width: display.width, height: display.height))
            }
            .store(in: &cancellables)

        $captureMouseEvents.sink { [weak self] captureMouse in
            if captureMouse {
                self?.eventDeliveryMask.insert(.mouse)
            } else {
                self?.eventDeliveryMask.remove(.mouse)
            }
        }
        .store(in: &cancellables)

        $captureKeyboardEvents.sink { [weak self] captureKeyboard in
            if captureKeyboard {
                self?.eventDeliveryMask.insert(.keyboard)
            } else {
                self?.eventDeliveryMask.remove(.keyboard)
            }
        }
        .store(in: &cancellables)

        $captureMouseEvents.dropFirst().removeDuplicates().sink { [weak self] captureMouse in
            self?.inputStatusHUD.statusChanged(for: .pointingDevice, isConnected: captureMouse)
        }
        .store(in: &cancellables)

        $captureKeyboardEvents.dropFirst().removeDuplicates().sink { [weak self] captureKeyboard in
            self?.inputStatusHUD.statusChanged(for: .keyboard, isConnected: captureKeyboard)
        }
        .store(in: &cancellables)
    }

    /// Responds to the user holding down the shortcut that toggles an input device.
    @MainActor
    func handleInputToggleHold(_ event: VMInputToggleHoldEvent) {
        switch event {
        case .began(let device, let remaining):
            inputStatusHUD.holdBegan(
                for: device,
                isConnected: eventDeliveryMask.contains(device.deliveryMask),
                remaining: remaining
            )
        case .cancelled:
            inputStatusHUD.holdCancelled()
        case .completed(let device):
            switch device {
            case .keyboard: captureKeyboardEvents.toggle()
            case .pointingDevice: captureMouseEvents.toggle()
            }
        }
    }

    @MainActor
    public func update(with newOptions: VMSessionOptions?) {
        guard let newOptions else { return }

        if newOptions != controller.options {
            /// If we're trying to launch a virtual machine with custom options and those don't match the current options,
            /// we must ensure that the VM is not currently running/paused, otherwise changing the options won't have any effect.
            /// If the VM is currently not in a state where options can be changed, then the user will be prompted to shut it down before doing so.
            guard controller.canStart else {
                let alert = NSAlert()
                alert.messageText = "Virtual Machine Already in Use"
                alert.informativeText = "\"\(virtualMachine.name)\" is already in use. Please shut down the virtual machine before starting it with the new options."
                alert.addButton(withTitle: "OK")
                alert.runModal()
                return
            }
        }

        /// The VM is currently in a state where it's safe to change the options, just update the options for the controller.
        controller.options = newOptions

        /// This takes care of booting when the session is already open and a deep link that wants auto-boot is activated.
        if newOptions.autoBoot, controller.canStart {
            Task { await startOrResume() }
        }
    }

    @MainActor
    func setActivity(_ activity: SessionActivity?) {
        self.activity = activity
    }

    @MainActor
    private var liveConfigurationWindowID: String { "live-configuration-\(controller.id)" }

    @MainActor
    private var liveServiceTunnelsWindowID: String { "live-service-tunnels-\(controller.id)" }

    /// Owned by the windows that edit the service tunnels, so that the saved tunnels are read again
    /// the next time one of them is opened after they've all been closed.
    private weak var liveServiceTunnelsModel: VMLiveServiceTunnelsModel?

    @MainActor
    private func sharedLiveServiceTunnelsModel() -> VMLiveServiceTunnelsModel {
        if let liveServiceTunnelsModel { return liveServiceTunnelsModel }

        let model = VMLiveServiceTunnelsModel(controller: controller)
        liveServiceTunnelsModel = model
        return model
    }

    @MainActor
    func openLiveConfiguration() {
        guard controller.canEditLiveConfiguration else { return }

        let tunnels = sharedLiveServiceTunnelsModel()

        openLiveWindow(id: liveConfigurationWindowID) { [controller] in
            VMLiveConfigurationView(controller: controller, tunnels: tunnels)
        }
    }

    /// Opens a window that only has the service tunnels from the live configuration,
    /// which is where the tunnels requested by the guest are reviewed.
    @MainActor
    public func openLiveServiceTunnels() {
        guard controller.canEditLiveConfiguration else { return }

        let tunnels = sharedLiveServiceTunnelsModel()

        openLiveWindow(id: liveServiceTunnelsWindowID) { [controller] in
            VMLiveServiceTunnelsView(controller: controller, model: tunnels)
        }
    }

    @MainActor
    private func openLiveWindow<Content: View>(id: String, @ViewBuilder content: @escaping () -> Content) {
        OpenCocoaWindowAction.default(id: id) { [weak self] in
            content()
                .onWindowKeyChange { [weak self] isKey in
                    VirtualMachineSessionUIManager.shared.focusedSessionChanged.send(
                        isKey ? self.map(WeakReference.init) : nil
                    )
                }
        }
    }

    @MainActor
    func closeLiveConfigurationWindows() {
        OpenCocoaWindowAction.default.close(id: liveConfigurationWindowID)
        OpenCocoaWindowAction.default.close(id: liveServiceTunnelsWindowID)
    }

    @MainActor
    public func bringToFront() {
        makeWindowKey.send()
    }

    deinit {
        VBMemoryLeakDebugAssertions.vb_objectIsBeingReleased(self)
    }
}

public struct VirtualMachineWindowCommands: View {
    @EnvironmentObject private var manager: VirtualMachineSessionUIManager

    @State private var focusedSessionReference: WeakReference<VirtualMachineSessionUI>?
    private var focusedSession: VirtualMachineSessionUI? { focusedSessionReference?.object }

    @AppStorage("vm.window.proportions.locked")
    private var lockProportions = false

    public init() { }

    public var body: some View {
        Group {
            Toggle("Lock Proportions", isOn: $lockProportions)

            Button("Point Accurate") {
                focusedSession?.resizeWindow.send(.pointAccurate)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("Pixel Accurate") {
                focusedSession?.resizeWindow.send(.pixelAccurate)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("Fit Screen") {
                focusedSession?.resizeWindow.send(.fitScreen)
            }
            .keyboardShortcut("3", modifiers: .command)
        }
        .disabled(focusedSession == nil)
        .onReceive(manager.focusedSessionChanged) { ref in
            focusedSessionReference = ref
            ref?.object?.lockProportions = lockProportions
        }
        .onChange(of: lockProportions) { _, newValue in
            focusedSession?.lockProportions = newValue
        }

        Divider()
    }

}

public struct VirtualMachineGuestCommands: View {
    @EnvironmentObject private var library: VMLibraryController
    @EnvironmentObject private var manager: VirtualMachineSessionUIManager

    @State private var focusedSessionReference: WeakReference<VirtualMachineSessionUI>?
    private var focusedSession: VirtualMachineSessionUI? { focusedSessionReference?.object }

    public init() { }

    public var body: some View {
        Group {
            if let session = focusedSession {
                if library.reservations.isReserved(session.virtualMachine) {
                    TakeOverVMButton(vm: session.virtualMachine)
                } else {
                    VirtualMachineGuestActions(session: session)
                        .id(ObjectIdentifier(session.controller))
                }
            } else {
                /// Dummy item for when session is not available.
                Button {
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
            }
        }
        .disabled(focusedSession == nil)
        .onReceive(manager.focusedSessionChanged) { ref in
            focusedSessionReference = ref
        }
    }
}

@MainActor
private final class WeakVMControllerObserver: ObservableObject {
    private(set) weak var controller: VMController?

    private var cancellable: AnyCancellable?

    init(controller: VMController) {
        self.controller = controller
        self.cancellable = controller.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
    }
}

private struct VirtualMachineGuestActions: View {
    /// Commands are installed in the app-wide main menu and may outlive the session window.
    /// This observer forwards updates without retaining the VM controller.
    @StateObject private var observer: WeakVMControllerObserver

    @State private var actionTask: Task<Void, Never>?

    private var controller: VMController? { observer.controller }

    /// Held weakly for the same reason as the controller.
    private let sessionReference: WeakReference<VirtualMachineSessionUI>
    private var session: VirtualMachineSessionUI? { sessionReference.object }

    init(session: VirtualMachineSessionUI) {
        sessionReference = WeakReference(session)
        _observer = StateObject(wrappedValue: WeakVMControllerObserver(controller: session.controller))
    }

    var body: some View {
        Group {
            if controller?.state.isRunning == true {
                stopButton
                    .modifier { button in
                        if #available(macOS 15.0, *) {
                            button.modifierKeyAlternate(.option) {
                                forceStopButton
                            }
                        } else {
                            button
                        }
                    }
            } else {
                Button { [observer] in
                    runGuestAction {
                        guard let controller = observer.controller else { return }

                        if controller.canResume {
                            try await controller.resume()
                        } else {
                            await session?.startOrResume()
                        }
                    }
                } label: {
                    Label(controller?.state.isSaved == true ? "Resume" : "Start", systemImage: "play.fill")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(actionTask != nil || !((controller?.canStart == true) || (controller?.canResume == true)))
            }

            Button { [observer] in
                runGuestAction {
                    guard let controller = observer.controller else { return }
                    try await controller.pause()
                }
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .disabled(actionTask != nil || controller?.canPause != true)

            if controller?.saveEligibility.isApplicable != false {
                Button {
                    runGuestAction {
                        await session?.saveAndClose()
                    }
                } label: {
                    Label("Save & Close", systemImage: "tray.and.arrow.down.fill")
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(actionTask != nil || controller?.state.canSaveAndClose != true)
            }

            Divider()

            Button {
                session?.forceStopAndClose()
            } label: {
                Label("Force Stop & Close…", systemImage: "stop.circle.fill")
            }
            .disabled(actionTask != nil || !(controller?.state.isRunning == true || controller?.state.isPaused == true))

            Divider()

            Button {
                session?.openLiveConfiguration()
            } label: {
                Label("Virtual Machine Settings…", systemImage: "gearshape")
            }
            .disabled(controller?.canEditLiveConfiguration != true)

            if let vm = controller?.virtualMachineModel {
                XcodeDebugSetupButton(vm: vm) {
                    session?.bringToFront()
                    session?.showingXcodeDebugSetup = true
                }
            }

            Divider()

            VirtualMachineNetworkCommands(observer: observer)

            if #available(macOS 27.0, *) {
                VirtualMachineUSBCommands(observer: observer)
            }
        }
    }

    private var stopButton: some View {
        Button { [observer] in
            runGuestAction {
                guard let controller = observer.controller else { return }
                try await controller.stop()
            }
        } label: {
            Label("Shut Down", systemImage: "power")
        }
        .disabled(actionTask != nil)
    }

    private var forceStopButton: some View {
        Button {
            runGuestAction {
                await session?.forceStopAfterConfirmation()
            }
        } label: {
            Label("Force Stop…", systemImage: "stop.circle.fill")
        }
        .disabled(actionTask != nil)
    }

    private func runGuestAction(_ action: @escaping @MainActor () async throws -> Void) {
        actionTask = Task { @MainActor in
            defer { actionTask = nil }

            do {
                try await action()
            } catch {
                NSApp.presentError(error)
            }
        }
    }
}

private struct VirtualMachineNetworkCommands: View {
    @ManagedValue(for: .disableBridgedNetworking, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var bridgedNetworkingDisabled: Bool

    @ObservedObject var observer: WeakVMControllerObserver

    private var controller: VMController? { observer.controller }

    var body: some View {
        Menu {
            Button { [observer] in
                performNetworkAction {
                    guard let controller = observer.controller else { return }
                    try controller.reconnectNetwork()
                }
            } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }
            .disabled(controller?.canReconnectNetwork != true)

            Divider()

            if bridgedNetworkingDisabled {
                Text("Bridged networking is disabled by your organization.")
            }

            let availableInterfaces = controller?.availableBridgeInterfaces ?? []

            if availableInterfaces.isEmpty {
                Button {
                } label: {
                    Label("No Host Interfaces Available", systemImage: "network.slash")
                }
                .disabled(true)
            } else {
                ForEach(availableInterfaces) { interface in
                    Button { [observer] in
                        performNetworkAction {
                            guard let controller = observer.controller else { return }
                            try controller.changeBridgeInterface(to: interface.id)
                        }
                    } label: {
                        Label(
                            interfaceDisplayName(interface),
                            systemImage: isActive(interface) ? "checkmark" : "network"
                        )
                    }
                    .disabled(bridgedNetworkingDisabled || controller?.canChangeBridgeInterface != true || isActive(interface))
                }
            }
        } label: {
            Label("Network", systemImage: "network")
        }
    }

    private func isActive(_ interface: VBNetworkDeviceInterface) -> Bool {
        controller?.activeBridgeInterfaceIdentifiers == [interface.id]
    }

    private func interfaceDisplayName(_ interface: VBNetworkDeviceInterface) -> String {
        guard interface.name != interface.id else { return interface.name }
        return "\(interface.name) (\(interface.id))"
    }

    private func performNetworkAction(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            NSApp.presentError(error)
        }
    }
}

@available(macOS 27.0, *)
private struct VirtualMachineUSBCommands: View {
    @ManagedValue(for: .disableUSBPassthrough, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var usbPassthroughDisabled: Bool

    @ObservedObject var observer: WeakVMControllerObserver

    @State private var actionDeviceID: VMUSBDeviceController.Device.ID?

    private var controller: VMController? { observer.controller }
    private var deviceController: VMUSBDeviceController? { controller?.usbDeviceController }
    private var isGuestActive: Bool {
        controller?.state.isRunning == true || controller?.state.isPaused == true
    }

    var body: some View {
        Menu {
            if usbPassthroughDisabled {
                Text("USB passthrough is disabled by your organization.")
            }
            if let registrationErrorMessage = deviceController?.registrationErrorMessage {
                Button {
                } label: {
                    Label("USB Access Unavailable", systemImage: "exclamationmark.triangle")
                }
                .disabled(true)
                .help(registrationErrorMessage)
            } else if let devices = deviceController?.devices, !devices.isEmpty {
                ForEach(devices) { device in
                    Button {
                        toggleAttachment(for: device)
                    } label: {
                        Label {
                            if let productName = device.productName {
                                Text(productName)
                            } else {
                                Text("USB Device")
                            }
                        } icon: {
                            Image(systemName: device.isAttached ? "checkmark" : "cable.connector")
                        }
                    }
                    .disabled(actionDeviceID != nil || device.isBusy || (usbPassthroughDisabled && !device.isAttached))
                    .help(device.errorMessage ?? usbIdentifierDescription(for: device))
                }
            } else {
                Button {
                } label: {
                    Label("No USB Devices Available", systemImage: "cable.connector.slash")
                }
                .disabled(true)

                Button {
                } label: {
                    Text("Grant access from the menu bar")
                }
                .disabled(true)
            }
        } label: {
            Label("USB Devices", systemImage: "cable.connector")
        }
        .disabled(!isGuestActive || deviceController == nil)
    }

    private func toggleAttachment(for device: VMUSBDeviceController.Device) {
        guard let deviceController else { return }

        actionDeviceID = device.id

        Task { @MainActor in
            defer { actionDeviceID = nil }

            do {
                try await deviceController.toggleAttachment(for: device.id)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    private func usbIdentifierDescription(for device: VMUSBDeviceController.Device) -> String {
        String(
            format: "Vendor 0x%04X, Product 0x%04X",
            device.vendorID,
            device.productID
        )
    }
}
