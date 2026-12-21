//
//  VMInstance.swift
//  VirtualCore
//
//  Created by Guilherme Rambo on 12/04/22.
//

import Cocoa
import Foundation
import Virtualization
import Combine
import CryptoKit
import OSLog
import VirtualWormhole
import VMBridge
import VMBridgeVirtualization
import ManagedPreferencesKit

/// A lightweight identity for one boot or restore. Waiting for this run never retains
/// its VM, and a later boot of the same library entry cannot satisfy the wait.
@MainActor
public final class VMRun {
    public enum Phase {
        case active, cleaningUp, guestStopped, forced, saved, failed(Error)
    }

    public fileprivate(set) var phase: Phase = .active
}

@MainActor
public final class VMInstance: NSObject, ObservableObject {

    private let library: VMLibraryController
    private let isolateClipboard: Bool

    private let logger: Logger

    var options = VMSessionOptions.default

    private var _virtualMachine: VZVirtualMachine?
    private var runtimeConfiguration: VZVirtualMachineConfiguration?
    private let instanceID = UUID()
    /// Restore must reconstruct the original displays even when their runtime settings have changed.
    private var initialDisplayDevices: [VBDisplayDevice] = []

    /// The model that was used to construct the virtual machine. When restoring a saved session, its configuration
    /// is the one that was captured when the session was saved rather than the current one.
    private var runtimeModel: VBVirtualMachine

    /// The guest additions image that's attached to the running virtual machine.
    private(set) var guestAdditionsMediaURL: URL?
    var guestAppDiskImage: GuestAdditionsDiskImage?

    /// The model the virtual machine is running with.
    var effectiveModel: VBVirtualMachine { runtimeModel }

    private var sharedFoldersPolicyObservation: ManagedPreferenceObservation?

    private var serviceTunnelPolicyMonitor: ServiceTunnelPolicyMonitor?
    private var serviceTunnelSecurityMonitor: ServiceTunnelSecurityMonitor?
    /// Whether a tunnel the guest requests may be added without review right now. The host's review level is checked on top of this.
    var canAcceptServiceTunnelRequests: () -> Bool = { false }
    /// Called after the saved service tunnels changed, or may be reviewed differently, without the user editing them.
    var onServiceTunnelsChanged: () -> Void = {}

    private var networkAttachmentHelper: VMNetworkAttachmentHelper?

    private var usbDeviceControllerStorage: AnyObject?

    @available(macOS 27.0, *)
    private(set) var usbDeviceController: VMUSBDeviceController? {
        get { usbDeviceControllerStorage as? VMUSBDeviceController }
        set { usbDeviceControllerStorage = newValue }
    }
    
    var virtualMachine: VZVirtualMachine {
        get throws {
            guard let vm = _virtualMachine else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            
            return vm
        }
    }
    
    private(set) var guestSession: HostGuestSession?

    func connectDebugger(to port: UInt32) async throws -> VZVirtioSocketConnection {
        guard let device = try virtualMachine.socketDevices.first as? VZVirtioSocketDevice else {
            throw Failure("The guest communication socket is missing.")
        }
        return try await device.connect(toPort: port)
    }

    @Published private(set) var guestAppearance: GuestAppearanceState?

    func setGuestDarkModeEnabled(_ enabled: Bool) {
        guestSession?.setDarkModeEnabled(enabled)
    }

    func setAutomaticallySyncGuestAppearance(_ enabled: Bool) {
        virtualMachineModel.configuration.automaticallySyncGuestAppearance = enabled
        guestSession?.automaticallySyncAppearance = enabled
    }

    /// Whether the guest app running in the virtual machine is currently connected to the host.
    @Published private(set) var isGuestAppConnected = false

    /// What the user has to do something about for the guest app in the virtual machine to work or be up to date, if anything.
    @Published private(set) var guestAppIssue: GuestAppIssue?

    /// Whether the virtual machine was resumed from a saved session, in which case it's running with the guest disk image
    /// that was attached when the session was saved, which may have an older guest app than the one that's embedded in VirtualBuddy.
    private var isRestoredSession = false

    /// Why the virtual machine was started without the guest disk image that it should've had, `nil` if that's not the case.
    private var guestDiskImageFailure: String?
    private var guestRunTask: Task<Void, Never>?
    private var didHandleStop = false

    deinit { guestRunTask?.cancel() }
    
    private var isLoadingNVRAM = false
    private(set) var isRecoveryBoot = false

    var virtualMachineModel: VBVirtualMachine {
        didSet {
            precondition(oldValue.id == virtualMachineModel.id, "Can't change the virtual machine identity after initializing the controller")
        }
    }
    
    let run = VMRun()
    private let onVMStop: (VMRun, Error?) -> Void
    
    init(with vm: VBVirtualMachine, library: VMLibraryController, isolateClipboard: Bool = false,
         onVMStop: @escaping (VMRun, Error?) -> Void) {
        self.virtualMachineModel = vm
        self.isolateClipboard = isolateClipboard
        self.runtimeModel = vm
        self.library = library
        self.onVMStop = onVMStop
        self.logger = Logger(subsystem: VirtualCoreConstants.subsystemName, category: "VMInstance(\(vm.name))")
    }
    
    // MARK: Create the Mac Platform Configuration

    private static func loadRestoreImage(from url: URL) async throws -> VZMacOSRestoreImage {
        try await withCheckedThrowingContinuation { continuation in
            VZMacOSRestoreImage.load(from: url) { result in
                continuation.resume(with: result)
            }
        }
    }

    public static func createMacPlatform(for model: VBVirtualMachine, installImageURL: URL?) async throws -> VZMacPlatformConfiguration {
        try await createMacPlatform(for: model, installImageURL: installImageURL, requiresExistingIdentity: false)
    }

    /// - Parameter requiresExistingIdentity: When `true`, the hardware model, machine identifier and auxiliary storage
    /// must already exist. Their absence is an error because generating them would give the guest a different identity.
    static func createMacPlatform(for model: VBVirtualMachine, installImageURL: URL?, requiresExistingIdentity: Bool) async throws -> VZMacPlatformConfiguration {
        if requiresExistingIdentity {
            for url in [model.hardwareModelURL, model.machineIdentifierURL, model.auxiliaryStorageURL] where !FileManager.default.fileExists(atPath: url.path) {
                throw SavedSessionError.missingResource(url.lastPathComponent)
            }
        }

        let image: VZMacOSRestoreImage?

        if let installImageURL = installImageURL {
            image = try await loadRestoreImage(from: installImageURL)
        } else {
            image = nil
        }

        let macPlatform = VZMacPlatformConfiguration()

        let hardwareModel = try model.fetchOrGenerateHardwareModel(with: image)

        macPlatform.hardwareModel = hardwareModel

        macPlatform.auxiliaryStorage = try model.fetchOrGenerateAuxiliaryStorage(hardwareModel: hardwareModel)

        macPlatform.machineIdentifier = try model.fetchOrGenerateMachineIdentifier()

        return macPlatform
    }

    @available(macOS 13.0, *)
    public static func createGenericPlatform(for model: VBVirtualMachine, installImageURL: URL?) async throws -> VZGenericPlatformConfiguration {
        let genericPlatform = VZGenericPlatformConfiguration()
        return genericPlatform
    }

    // MARK: Create the Virtual Machine Configuration and instantiate the Virtual Machine

    public static func makeConfiguration(for model: VBVirtualMachine, installImageURL: URL? = nil) async throws -> VZVirtualMachineConfiguration {
        try await makeRuntimeConfiguration(for: model, installImageURL: installImageURL, restoration: nil).configuration
    }

    struct RuntimeConfiguration {
        let configuration: VZVirtualMachineConfiguration
        let guestAdditionsMediaURL: URL?
        let attachmentFailure: String?
    }

    static func makeRuntimeConfiguration(for model: VBVirtualMachine, installImageURL: URL?, restoration: SavedSessionRestoration?, guestImage: GuestAdditionsDiskImage? = nil) async throws -> RuntimeConfiguration {
        let helper: VirtualMachineConfigurationHelper
        let platform: VZPlatformConfiguration
        let installDevice: [VZStorageDeviceConfiguration]
        switch model.configuration.systemType {
        case .mac:
            helper = MacOSVirtualMachineConfigurationHelper(vm: model, restoration: restoration)
            platform = try await Self.createMacPlatform(for: model, installImageURL: installImageURL, requiresExistingIdentity: restoration != nil)
            installDevice = []
        case .linux:
            helper = LinuxVirtualMachineConfigurationHelper(vm: model)
            platform = try await Self.createGenericPlatform(for: model, installImageURL: nil)
            if let installImageURL {
                installDevice = [try helper.createInstallDevice(installImageURL: installImageURL)]
            } else {
                installDevice = []
            }
        }
        let c = VZVirtualMachineConfiguration()

        if model.configuration.guestAdditionsEnabled, model.guestAppSupport == .full {
            c.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        }
        c.platform = platform
        c.bootLoader = try helper.createBootLoader()
        c.cpuCount = model.configuration.hardware.cpuCount
        c.memorySize = model.configuration.hardware.memorySize
        c.graphicsDevices = helper.createGraphicsDevices()
        c.networkDevices = try model.configuration.vzNetworkDevices
        c.pointingDevices = try model.configuration.vzPointingDevices
        c.keyboards = [helper.createKeyboardConfiguration()]
        c.entropyDevices = helper.createEntropyDevices()
        c.audioDevices = model.configuration.vzAudioDevices
        c.directorySharingDevices = try model.configuration.vzSharedFoldersFileSystemDevices
        if let spiceAgent = helper.createSpiceAgentConsoleDeviceConfiguration() {
            c.consoleDevices = [spiceAgent]
        }
        if #available(macOS 15.0, *) {
            c.usbControllers = helper.createUSBControllers()
        }

        let bootDevice = try await helper.createBootBlockDevice()
        var additionalBlockDevices = try await helper.createAdditionalBlockDevices()
        var attachedImage: URL?
        var attachmentFailure: String?
        if let url = await helper.guestAdditionsMediaURL(preparedImage: guestImage) {
            do {
                additionalBlockDevices.append(try VZVirtioBlockDeviceConfiguration.guestAdditionsDisk(imageURL: url))
                attachedImage = url
            } catch {
                // A restored VM requires exactly the storage devices it was saved with.
                if restoration != nil { throw error }
                attachmentFailure = error.localizedDescription
            }
        }

        c.storageDevices = installDevice + [bootDevice] + additionalBlockDevices

        return RuntimeConfiguration(configuration: c, guestAdditionsMediaURL: attachedImage, attachmentFailure: attachmentFailure)
    }

    private func createVirtualMachine(restoration: SavedSessionRestoration?) async throws {
        logger.debug(#function)

        await stopGuestCommunication()
        let installImage: URL?
        if options.bootOnInstallDevice, restoration == nil {
            installImage = virtualMachineModel.metadata.installImageURL
        } else {
            installImage = nil
        }

        /// A restored virtual machine is constructed from the configuration that was captured when the session was saved,
        /// so that later changes to the settings can't make it differ from the saved memory.
        var model = virtualMachineModel
        model.configuration = virtualMachineModel.configuration.forRun(restoring: restoration?.configuration,
                                                                       isolateClipboard: isolateClipboard)

        let runtime = try await Self.makeRuntimeConfiguration(for: model, installImageURL: installImage, restoration: restoration, guestImage: guestAppDiskImage)
        let config = runtime.configuration

        do {
            try config.validate()

            logger.info("Configuration validated")
        } catch {
            logger.fault("Invalid configuration: \(String(describing: error))")
            
            throw Failure("Failed to validate configuration: \(String(describing: error))")
        }

        runtimeModel = model
        initialDisplayDevices = model.configuration.hardware.displayDevices
        guestAdditionsMediaURL = runtime.guestAdditionsMediaURL
        isRestoredSession = restoration != nil
        guestDiskImageFailure = runtime.attachmentFailure ?? missingGuestDiskReason(for: model)
        logGuestDiskImage()
        updateGuestAppIssue(isConnected: false, cannotBeUpdated: false)

        networkAttachmentHelper?.stop()

        let virtualMachine = VZVirtualMachine(configuration: config)
        didHandleStop = false
        _virtualMachine = virtualMachine
        runtimeConfiguration = config
        sharedFoldersPolicyObservation = VirtualBuddyManagedPreferences.schema.reader()
            .observeChanges(for: .disableSharedFolders) { [weak self] in
                self?.enforceSharedFoldersPolicy()
            }
        enforceSharedFoldersPolicy()
        networkAttachmentHelper = VMNetworkAttachmentHelper(
            virtualMachine: virtualMachine,
            configuration: config,
            logger: logger
        )
    }

    private func startGuestCommunication() throws {
        guard runtimeModel.configuration.guestAdditionsEnabled,
              runtimeModel.guestAppSupport == .full else { return }
        let vm = try virtualMachine
        guard let device = vm.socketDevices.first as? VZVirtioSocketDevice else {
            throw Failure("The guest communication socket device is unavailable.")
        }
        let session = HostGuestSession(connection: .host(socketDevice: device, port: GuestCommunication.port),
                                       clipboardSharingEnabled: runtimeModel.configuration.clipboardSharingEnabled)
        if !isRecoveryBoot, runtimeModel.configuration.systemType == .mac {
            session.configureBetaProfiles { request in
                try await BetaProfileStore.shared.handle(request)
            }
        }
        /// A guest that's using the embedded guest app is kept up to date over the connection,
        /// which also reaches guests that are running with an outdated guest disk image.
        if runtimeModel.configuration.systemType == .mac,
           case .embedded = runtimeModel.configuration.guestAppDiskImageSource,
           !VirtualBuddyManagedPreferences.guestAppDisabled,
           let source = GuestAppUpdateSource.embedded
        {
            session.configureGuestAppUpdates(source)
        }
        let tunnelPolicy = ServiceTunnelPolicyMonitor()
        /// Tunnels the policy no longer allows are stopped, and ones it allows again are started, without restarting the virtual machine.
        tunnelPolicy.onChange = { [weak session] _ in session?.reloadTunnels() }
        serviceTunnelPolicyMonitor = tunnelPolicy
        let tunnelSecurity = ServiceTunnelSecurityMonitor()
        /// Tunnels that now need a review are stopped, and ones that no longer do are started, the same way.
        tunnelSecurity.onChange = { [weak self, weak session] in
            session?.reloadTunnels()
            self?.onServiceTunnelsChanged()
        }
        serviceTunnelSecurityMonitor = tunnelSecurity
        session.configureTunnels(device: device) { [weak self] in
            guard let self else { return [] }
            /// The review level is read here as well, for the same reason as the policy.
            do { return try virtualMachineModel.runnableServiceTunnels() }
            catch {
                logger.error("Unable to verify tunnel settings: \(error.localizedDescription, privacy: .public)")
                return []
            }
        } policy: {
            /// Read when it's applied, so that enforcement never depends on having noticed a change.
            VirtualBuddyManagedPreferences.serviceTunnelPolicy()
        } acceptProposal: { [weak self] tunnel in
            guard let self, canAcceptServiceTunnelRequests(), virtualMachineModel.acceptProposedServiceTunnel(tunnel) else { return false }
            logger.notice("Added a service tunnel requested by the guest without review")
            onServiceTunnelsChanged()
            return true
        }
        session.automaticallySyncAppearance = virtualMachineModel.configuration.automaticallySyncGuestAppearance
        guestAppearance = session.appearance
        session.onNotification = { [weak self] name in
            self?.logger.debug("Guest system notification: \(name, privacy: .public)")
        }
        session.onDesktopPicture = { [weak self] picture in
            guard let self, let image = NSImage(data: picture.content) else { return }
            do {
                let url = self.virtualMachineModel.metadataFileURL(VBVirtualMachine.thumbnailFileName)
                try picture.content.write(to: url, options: .atomic)
                if let hash = image.blurHash(numberOfComponents: (Int.vbBlurHashSize, Int.vbBlurHashSize)) {
                    self.virtualMachineModel.metadata.backgroundHash = BlurHashToken(value: hash, size: .vbBlurHashSize)
                }
                try self.virtualMachineModel.saveMetadata()
            } catch {
                self.logger.error("Error saving guest desktop picture: \(error, privacy: .public)")
            }
        }
        session.onSystemInformation = { [weak self] information in
            guard let self, !self.isRecoveryBoot else { return }
            do {
                try self.virtualMachineModel.recordGuestSystemInformation(information)
            } catch {
                self.logger.error("Error saving guest system information: \(error, privacy: .public)")
            }
        }
        guestSession = session
        guestRunTask = session.start()
        observeGuestConnection(in: session)
    }

    private func missingGuestDiskReason(for model: VBVirtualMachine) -> String? {
        guard guestAdditionsMediaURL == nil,
              model.configuration.systemType == .mac,
              model.configuration.guestAdditionsEnabled,
              model.guestAppSupport != .unsupported,
              !VirtualBuddyManagedPreferences.guestAppDisabled
        else { return nil }

        if isRestoredSession { return "This session was saved without the “Guest” disk." }
        if case .installFailed(let error) = guestAppDiskImage?.state {
            return GuestAdditionsDiskImage.failureReason(error)
        }

        return "The guest disk image is missing."
    }

    /// Records which guest disk image the virtual machine is running with.
    ///
    /// The guest app updates itself from this image, so this is what tells whether an outdated guest app was given an outdated image.
    private func logGuestDiskImage() {
        guard let url = guestAdditionsMediaURL else {
            if let guestDiskImageFailure {
                logger.error("Guest disk image is not attached: \(guestDiskImageFailure, privacy: .public)")
            } else {
                logger.info("Guest disk image is not attached")
            }
            return
        }

        let origin = isRestoredSession ? "preserved by the saved session" : "current"
        let logger = self.logger

        /// Hashing the image is only done for the sake of the log, so it stays out of the way of starting the virtual machine.
        Task.detached(priority: .utility) {
            // The URL can still cache the modification date of an image we replaced at this path.
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let modified = (attributes?[.modificationDate] as? Date)?.formatted(.iso8601) ?? "unknown"
            let digest = (try? Data(contentsOf: url, options: .mappedIfSafe)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "unavailable"

            logger.notice("Guest disk image attached (\(origin, privacy: .public)): \(url.path, privacy: .public), modified \(modified, privacy: .public), SHA-256 \(digest, privacy: .public)")
        }
    }

    private func updateGuestAppIssue(isConnected: Bool, cannotBeUpdated: Bool) {
        let issue = GuestAppIssue.resolve(
            isConnected: isConnected,
            cannotBeUpdated: cannotBeUpdated,
            isRestoredSession: isRestoredSession,
            diskImageFailure: guestDiskImageFailure
        )

        guard issue != guestAppIssue else { return }

        switch issue {
        case .needsRestartToUpdate:
            logger.notice("The connected guest app is outdated and can't be updated over the connection. This session was restored with the guest disk image it was saved with, so the virtual machine has to be restarted to update it")
        case .needsManualUpdate:
            logger.notice("The connected guest app is outdated and can't be updated over the connection, even though the current guest disk image is attached. It has to be installed from the guest disk")
        case .diskImageUnavailable, nil:
            break
        }

        guestAppIssue = issue
    }

    private func observeGuestConnection(in session: HostGuestSession) {
        let (isConnected, cannotBeUpdated) = withObservationTracking {
            (session.isConnected, session.guestAppCannotBeUpdated)
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.guestSession === session else { return }
                self.observeGuestConnection(in: session)
            }
        }

        isGuestAppConnected = isConnected
        updateGuestAppIssue(isConnected: isConnected, cannotBeUpdated: cannotBeUpdated)
    }

    func stopGuestCommunication() async {
        let session = guestSession
        guestSession = nil
        serviceTunnelPolicyMonitor = nil
        serviceTunnelSecurityMonitor = nil
        guestAppearance = nil
        isGuestAppConnected = false
        updateGuestAppIssue(isConnected: false, cannotBeUpdated: false)
        guestRunTask?.cancel()
        await session?.stop()
        guestRunTask = nil
    }

    func startVM() async throws {
        try await bootstrap()

        do {
            let vm = try ensureVM()

            let configuration = virtualMachineModel.configuration
            let startOptions: VZVirtualMachineStartOptions

            switch configuration.systemType {
            case .mac:
                let macOptions = VZMacOSVirtualMachineStartOptions(options: options)
                if #available(macOS 27.0, *),
                   let provisioning = MacOSVirtualMachineConfigurationHelper.createProvisioningOptions(for: virtualMachineModel)
                {
                    try macOptions.setGuestProvisioning(provisioning)
                }
                startOptions = macOptions
                isRecoveryBoot = macOptions.startUpFromMacOSRecovery
            case .linux:
                startOptions = VZVirtualMachineStartOptions()
            }

            enforceSharedFoldersPolicy()
            networkAttachmentHelper?.enforcePolicy()
            try runtimeConfiguration.require("The virtual machine configuration is unavailable.")
                .validateMicrophonePolicy(preferences: VirtualBuddyManagedPreferences.schema.reader())
            try await vm.start(options: startOptions)
            enforceSharedFoldersPolicy()

            networkAttachmentHelper?.startMonitoringHostInterfaces()
            startUSBDeviceMonitoring(for: vm)

            #if DEBUG
            VBDebugUtil.debugVirtualMachine(afterStart: vm)
            #endif
        } catch {
            await stopGuestCommunication()
            library.unregisterBootedVM(self)
            throw error
        }
    }

    private func bootstrap(restoration: SavedSessionRestoration? = nil) async throws {
        try await createVirtualMachine(restoration: restoration)

        let vm = try ensureVM()

        vm.delegate = self
        try startGuestCommunication()

        library.registerBootedVM(self)

        #if DEBUG
        VBDebugUtil.debugVirtualMachine(beforeStart: vm)
        #endif
    }

    func pause() async throws {
        logger.debug(#function)

        let vm = try ensureVM()
        
        try await vm.pause()
    }
    
    func resume() async throws {
        logger.debug(#function)

        let vm = try ensureVM()
        
        enforceSharedFoldersPolicy()
        networkAttachmentHelper?.enforcePolicy()
        if #available(macOS 27.0, *) { await usbDeviceController?.enforcePolicy() }
        try runtimeConfiguration.require("The virtual machine configuration is unavailable.")
            .validateMicrophonePolicy(preferences: VirtualBuddyManagedPreferences.schema.reader())
        try await vm.resume()
        enforceSharedFoldersPolicy()
    }

    var hasReconfigurableDisplay: Bool {
        guard #available(macOS 14.0, *), let vm = _virtualMachine else { return false }
        return !vm.graphicsDevices.flatMap(\.displays).isEmpty
    }

    /// The framework validates the request before it becomes the session's saved preference.
    func updateDisplay(_ requested: VBDisplayDevice) throws {
        guard #available(macOS 14.0, *) else {
            throw Failure("Changing display settings while running requires macOS 14 or later.")
        }
        let vm = try ensureVM()
        guard vm.state == .running || vm.state == .paused else {
            throw Failure("Display settings can't be changed in the virtual machine's current state.")
        }
        let devices = runtimeModel.configuration.hardware.displayDevices
        guard let index = devices.firstIndex(where: { $0.id == requested.id }) else {
            throw Failure("The display is no longer available in this session.")
        }
        let displays = vm.graphicsDevices.flatMap(\.displays)
        guard displays.indices.contains(index) else {
            throw Failure("The display is unavailable in this virtual machine.")
        }
        let updated = try requested.validatedLiveDisplay(replacing: devices[index], guestType: runtimeModel.configuration.systemType)
        if !updated.automaticallyReconfiguresDisplay {
            let configuration = updated.runtimeDisplayConfiguration(for: runtimeModel.configuration.systemType)
            try displays[index].reconfigure(configuration: configuration)
        }
        runtimeModel.configuration.hardware.displayDevices[index] = updated
        virtualMachineModel.configuration.hardware.displayDevices = runtimeModel.configuration.hardware.displayDevices
    }

    var hasSharedFoldersDevice: Bool { sharedFoldersDevice != nil }

    private var sharedFoldersDevice: VZVirtioFileSystemDevice? {
        _virtualMachine?.directorySharingDevices
            .compactMap { $0 as? VZVirtioFileSystemDevice }
            .first { $0.tag == VBSharedFolder.virtualBuddyShareName }
    }

    /// Persists before committing the live change. There are no suspension points between validation,
    /// persistence, and updating the runtime model used by the next saved-session capture.
    func updateSharedFolders(_ folders: [VBSharedFolder], persist: () throws -> Void) throws {
        guard !VirtualBuddyManagedPreferences.sharedFoldersDisabled else {
            throw Failure("Shared folders are disabled by your organization.")
        }
        let vm = try ensureVM()
        guard vm.state == .running || vm.state == .paused, let device = sharedFoldersDevice else {
            throw Failure("Shared folders can't be changed in the virtual machine's current state.")
        }

        var configuration = runtimeModel.configuration
        configuration.sharedFolders = folders
        let share = try configuration.makeSharedFoldersShare(preferences: VirtualBuddyManagedPreferences.schema.reader())
        try persist()
        device.share = share
        runtimeModel.configuration.sharedFolders = folders
        virtualMachineModel.configuration.sharedFolders = folders
    }

    private func enforceSharedFoldersPolicy() {
        guard let device = sharedFoldersDevice else { return }
        if VirtualBuddyManagedPreferences.sharedFoldersDisabled {
            device.share = nil
            logger.notice("Host folder sharing disconnected by DisableSharedFolders")
        } else {
            do {
                device.share = try runtimeModel.configuration.makeSharedFoldersShare(preferences: VirtualBuddyManagedPreferences.schema.reader())
            } catch {
                device.share = nil
                logger.error("Unable to restore shared folders: \(error, privacy: .public)")
            }
        }
    }

    func stop() throws {
        logger.debug(#function)

        let vm = try ensureVM()
        
        try vm.requestStop()
    }
    
    func forceStop() async throws {
        logger.debug(#function)

        let vm = try ensureVM()
        
        run.phase = .forced
        await stopGuestCommunication()
        do {
            try await vm.stop()
        } catch {
            if !didHandleStop { run.phase = .active }
            try? startGuestCommunication()
            throw error
        }

        networkAttachmentHelper?.stop()
        stopUSBDeviceMonitoring()
        removeWorkingGuestAdditionsMedia()

        library.unregisterBootedVM(self)
    }

    /// The MAC belongs to the configuration used at boot, but the attachment can change at runtime.
    var liveNetwork: VMLiveNetwork? {
        guard let machine = _virtualMachine, let configuration = runtimeConfiguration else { return nil }
        let devices = machine.networkDevices
        guard devices.count == configuration.networkDevices.count else { return nil }
        let adapters = zip(configuration.networkDevices, devices).map { config, device in
            let attachment = device.attachment
            return VMLiveNetwork.Device(
                macAddress: config.macAddress.string.uppercased(),
                isAttached: attachment != nil,
                isNAT: attachment is VZNATNetworkDeviceAttachment
            )
        }
        return VMLiveNetwork(instanceID: instanceID, devices: adapters)
    }

    /// Replaces every supported network attachment on the running VM.
    ///
    /// Automatic bridge configurations remain pinned to the interface selected when the VM was
    /// created. This avoids unexpectedly moving the guest's MAC address to a different network.
    func reconnectNetwork() throws {
        guard let networkAttachmentHelper else {
            throw Failure("The virtual machine's network attachment manager is unavailable.")
        }

        try networkAttachmentHelper.reconnectAll()
    }

    var activeBridgeInterfaceIdentifiers: Set<String> {
        networkAttachmentHelper?.bridgeInterfaceIdentifiers ?? []
    }

    var hasBridgedNetworkAttachments: Bool {
        networkAttachmentHelper?.hasBridgedAttachments == true
    }

    func changeBridgeInterface(to interfaceIdentifier: String) throws {
        guard let networkAttachmentHelper else {
            throw Failure("The virtual machine's network attachment manager is unavailable.")
        }

        try networkAttachmentHelper.changeBridgeInterface(to: interfaceIdentifier)
    }

    // MARK: Saved Sessions

    /// Eligibility determined from the configuration the virtual machine is actually running with.
    var runtimeSaveEligibility: SavedSessionEligibility {
        guard let runtimeConfiguration else { return .supported }

        var eligibility = SavedSessionEligibility.evaluate(runtimeConfiguration: runtimeConfiguration)

        if #available(macOS 27.0, *), usbDeviceController?.devices.contains(where: \.isAttached) == true {
            eligibility.issues.append(.usbDeviceAttached)
        }

        return eligibility
    }

    /// Pauses the virtual machine if it's running.
    /// - Returns: `true` if the virtual machine was running, `false` if it was already paused.
    func pauseForSaving() async throws -> Bool {
        let vm = try ensureVM()

        switch vm.state {
        case .running:
            try await pause()
            return true
        case .paused:
            return false
        default:
            throw Failure("The virtual machine can't be saved in its current state.")
        }
    }

    /// Describes everything that has to be captured for the virtual machine's session. Must be called while the virtual machine is paused.
    func makeSavedSessionCapturePlan(wasPausedBeforeSave: Bool) throws -> SavedSessionCapturePlan {
        var model = runtimeModel
        // Live resolution and density are device state, not the configuration used to construct the VM.
        model.configuration.hardware.displayDevices = initialDisplayDevices
        let runtimeConfiguration = try runtimeConfiguration.require("The virtual machine configuration is unavailable.")

        var resources = [SavedSessionCapturePlan.ResourceSource]()

        for device in model.configuration.hardware.storageDevices where device.isEnabled {
            if case .customImage = device.backing {
                throw SavedSessionError.notEligible(.externalDiskImage(device.displayName))
            }

            /// For a disk image that's linked to a base image this is its overlay, which holds everything that can change.
            let url = model.diskImageURL(for: device)

            resources.append(.init(id: device.id, role: .disk, sourceURL: url, workingPath: url.lastPathComponent))
        }

        resources.append(.init(id: "auxiliaryStorage", role: .auxiliaryStorage, sourceURL: model.auxiliaryStorageURL, workingPath: model.auxiliaryStorageURL.lastPathComponent))
        resources.append(.init(id: "machineIdentifier", role: .machineIdentifier, sourceURL: model.machineIdentifierURL, workingPath: model.machineIdentifierURL.lastPathComponent))
        resources.append(.init(id: "hardwareModel", role: .hardwareModel, sourceURL: model.hardwareModelURL, workingPath: model.hardwareModelURL.lastPathComponent))

        if let guestAdditionsMediaURL {
            resources.append(.init(id: "guestAdditionsMedia", role: .guestAdditionsMedia, sourceURL: guestAdditionsMediaURL, workingPath: SavedSessionLayout.guestAdditionsMediaWorkingPath))
        }

        let screenshotURL = [VBVirtualMachine.screenshotFileName, VBVirtualMachine.thumbnailFileName]
            .map { virtualMachineModel.metadataFileURL($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }

        return SavedSessionCapturePlan(
            resources: resources,
            configuration: model.configuration,
            runtimeDescription: SavedSessionRuntimeDescription(configuration: runtimeConfiguration),
            screenshotSourceURL: screenshotURL,
            wasPausedBeforeSave: wasPausedBeforeSave,
            memorySize: runtimeConfiguration.memorySize,
            liveDisplayDevices: runtimeModel.configuration.hardware.displayDevices == initialDisplayDevices
                ? nil : runtimeModel.configuration.hardware.displayDevices
        )
    }

    func saveMachineState(to url: URL) async throws {
        let vm = try ensureVM()

        logger.debug("Saving machine state to \(url.path)")

        try await vm.saveMachineStateTo(url: url)
    }

    /// Stops the virtual machine and releases it after its session has been saved. Only the framework's stop is
    /// used because the saved session already holds everything that matters.
    func tearDownAfterSave() async throws {
        let vm = try ensureVM()

        run.phase = .saved
        do {
            try await vm.stop()
        } catch {
            if !didHandleStop { run.phase = .active }
            throw error
        }

        await releaseStoppedVirtualMachine()
    }

    /// Releases a virtual machine that's not running anymore.
    func releaseStoppedVirtualMachine() async {
        didHandleStop = true
        networkAttachmentHelper?.stop()
        stopUSBDeviceMonitoring()
        await stopGuestCommunication()
        library.unregisterBootedVM(self)
        sharedFoldersPolicyObservation = nil
        _virtualMachine = nil
        runtimeConfiguration = nil
        initialDisplayDevices = []
        removeWorkingGuestAdditionsMedia()
    }

    /// Constructs the virtual machine from a saved session and restores its memory and device state, leaving it paused.
    ///
    /// Nothing is generated or replaced during restoration: the identity and storage have been installed by the saved session
    /// transaction and the configuration is the one that was captured when the session was saved.
    func restoreSession(_ preparation: SavedSessionRestorePreparation, onConstructed: (VZVirtualMachine) -> Void) async throws {
        if preparation.guestAdditionsMediaURL != nil, VirtualBuddyManagedPreferences.guestAppDisabled {
            throw SavedSessionError.policyBlocksResume("The guest app disk image was attached when this session was saved, but it's now disabled by your organization. Discard the saved session to start this virtual machine.")
        }

        let restoration = SavedSessionRestoration(
            configuration: preparation.configuration,
            guestAdditionsMediaURL: preparation.guestAdditionsMediaURL
        )

        try await bootstrap(restoration: restoration)

        do {
            let vm = try ensureVM()
            let configuration = try runtimeConfiguration.require("The virtual machine configuration is unavailable.")

            if let difference = SavedSessionRuntimeDescription(configuration: configuration).firstDifference(from: preparation.manifest.runtimeDescription) {
                throw SavedSessionError.configurationChanged(difference)
            }

            try configuration.validateSaveRestoreSupport()

            /// Policies that can't be applied to a session that's already running have to be found out now, while the saved session is still intact.
            do {
                try configuration.validateMicrophonePolicy(preferences: VirtualBuddyManagedPreferences.schema.reader())
            } catch {
                throw SavedSessionError.policyBlocksResume("Microphone input is disabled by your organization, but it was enabled when this session was saved and can't be turned off without restarting. Discard the saved session to start this virtual machine without microphone input.")
            }

            onConstructed(vm)

            enforceSharedFoldersPolicy()

            logger.debug("Restoring state from \(preparation.stateFileURL.path)")

            try await vm.restoreMachineStateFrom(url: preparation.stateFileURL)

            // Virtualization restores the current display state from the memory image. Restore our
            // preferences separately so automatic resizing and subsequent saves use the live edits.
            if let displays = preparation.manifest.liveDisplayDevices {
                runtimeModel.configuration.hardware.displayDevices = try runtimeModel.configuration
                    .restoringLiveDisplays(displays)
                virtualMachineModel.configuration.hardware.displayDevices = runtimeModel.configuration.hardware.displayDevices
            }

            logger.log("Restored machine state, virtual machine is paused")
        } catch {
            await releaseStoppedVirtualMachine()

            logger.error("VM state restoration failed: \(error, privacy: .public)")

            throw error
        }
    }

    /// Resumes a virtual machine whose state was restored, then reconnects everything that depends on the guest running.
    func resumeRestoredSession() async throws {
        let vm = try ensureVM()

        try await resume()

        await stopGuestCommunication()
        try startGuestCommunication()

        networkAttachmentHelper?.startMonitoringHostInterfaces()
        startUSBDeviceMonitoring(for: vm)

        #if DEBUG
        VBDebugUtil.debugVirtualMachine(afterStart: vm)
        #endif
    }

    /// Reconnects the services that were stopped when the virtual machine was torn down for saving
    /// but wasn't actually released.
    func restartGuestCommunication() async {
        await stopGuestCommunication()
        do {
            try startGuestCommunication()
        } catch {
            logger.error("Failed to restart guest communication: \(error, privacy: .public)")
        }
    }

    func removeWorkingGuestAdditionsMedia() {
        try? SavedSessionStorage(bundleURL: virtualMachineModel.bundleURL).removeWorkingMedia()
        guestAdditionsMediaURL = nil
    }

    private func ensureVM() throws -> VZVirtualMachine {
        guard let vm = _virtualMachine else {
            let e = Failure("The virtual machine instance is not available.")

            DispatchQueue.main.async {
                self.onVMStop(self.run, e)
            }
            
            throw e
        }
        
        return vm
    }

    private func startUSBDeviceMonitoring(for virtualMachine: VZVirtualMachine) {
        guard #available(macOS 27.0, *) else { return }

        usbDeviceController?.stop()

        let controller = VMUSBDeviceController(
            virtualMachine: virtualMachine,
            configuredDevices: runtimeModel.configuration.hardware.usbDevices,
            logger: logger
        )
        usbDeviceController = controller
        controller.start()
    }

    private func stopUSBDeviceMonitoring() {
        guard #available(macOS 27.0, *) else { return }

        usbDeviceController?.stop()
        usbDeviceController = nil
    }
    
}

// MARK: - VZVirtualMachineDelegate

extension VMInstance: VZVirtualMachineDelegate {
    
    public nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        MainActor.assumeIsolated {
            guard virtualMachine === self._virtualMachine else { return }
            handleGuestStopped(with: error)
        }
    }

    public nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        MainActor.assumeIsolated {
            guard virtualMachine === self._virtualMachine else { return }
            handleGuestStopped(with: nil)
        }
    }
    
    public nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, networkDevice: VZNetworkDevice, attachmentWasDisconnectedWithError error: Error) {
        MainActor.assumeIsolated {
            networkAttachmentHelper?.attachmentWasDisconnected(
                in: virtualMachine,
                networkDevice: networkDevice,
                error: error
            )
        }
    }

    private func handleGuestStopped(with error: Error?) {
        networkAttachmentHelper?.stop()
        stopUSBDeviceMonitoring()

        guard !didHandleStop else { return }
        didHandleStop = true
        if case .active = run.phase { run.phase = .cleaningUp }

        if let error {
            logger.error("Guest stopped with error: \(String(describing: error), privacy: .public)")
        } else {
            logger.debug("Guest stopped")
        }

        Task { [self] in
            await stopGuestCommunication()
            removeWorkingGuestAdditionsMedia()
            library.unregisterBootedVM(self)
            if case .cleaningUp = run.phase {
                run.phase = error.map(VMRun.Phase.failed) ?? .guestStopped
            }
            onVMStop(run, error)
        }
    }
    
}

extension NSApplication {
    
    func entitlementValue<V>(for entitlement: String) -> V? {
        guard let task = SecTaskCreateFromSelf(nil) else {
            assertionFailure("SecTaskCreateFromSelf returned nil")
            return nil
        }
        
        return SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) as? V
    }
    
    func hasEntitlement(_ entitlement: String) -> Bool {
        entitlementValue(for: entitlement) == true
    }
    
}

extension VZMacOSVirtualMachineStartOptions {
    convenience init(options: VMSessionOptions) {
        self.init()

        startUpFromMacOSRecovery = options.bootInRecoveryMode

        if options.bootInDFUMode,
           VBMacConfiguration.appBuildAllowsDFUMode,
           self.responds(to: NSSelectorFromString("_setForceDFU:"))
        {
            _forceDFU = true
            startUpFromMacOSRecovery = false
        }
    }
}
