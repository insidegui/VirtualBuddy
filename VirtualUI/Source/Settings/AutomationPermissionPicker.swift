import LocalAuthentication
import SwiftUI
import VirtualCore

/// Both settings surfaces use the same review, identity checks and host Keychain grant.
struct AutomationPermissionPicker: View {
    enum Context {
        case securitySettings
        case virtualMachine
    }

    let vm: VBVirtualMachine
    let session: SecuritySettingsSession
    let context: Context

    @EnvironmentObject private var library: VMLibraryController
    @State private var review: Change?
    @State private var pending: Change?

    private struct Change: Identifiable {
        let id = UUID()
        let identity: AutomationIdentity
        let previous: VMAccess
        let access: VMAccess
        let name: String
        let sharing: String
    }

    var body: some View {
        HStack {
            if library.hasIdentifierConflict(vm) {
                Text("Duplicate identifier", bundle: #bundle).foregroundStyle(.secondary)
            } else if let identity = try? AutomationIdentity(vm), session.canReadGrants {
                if session.isAutomationPaused(for: identity) {
                    Text("Paused", bundle: #bundle)
                        .foregroundStyle(.orange)
                        .help(Text("Resume automation from the VM toolbar.", bundle: #bundle))
                }
                Picker(selection: Binding {
                    session.permission(for: identity)
                } set: { access in
                    select(access, for: identity)
                }) {
                    Text("Off", bundle: #bundle).tag(VMAccess.off)
                    Text("View", bundle: #bundle).tag(VMAccess.view)
                    Text("Control", bundle: #bundle).tag(VMAccess.control)
                } label: {
                    Text("Automation permission for \(vm.name)", bundle: #bundle)
                }
                .labelsHidden()
                .frame(width: 105)
                .disabled(pending != nil || (context == .securitySettings && !session.isUnlocked))
            } else {
                Text("Unavailable", bundle: #bundle).foregroundStyle(.secondary)
            }
        }
        .alert("Allow Automation?", isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }), presenting: review) { item in
            Button("Cancel", role: .cancel) { }
            Button(item.access == .control ? "Allow Control" : "Allow Viewing") {
                pending = item
            }
        } message: { item in
            Text("Any process running as you can use the enabled interfaces to see the screen of “\(item.name)”. Control also gives it access to everything the guest can reach.\n\n\(item.sharing)\n\nSharing settings can change later. Existing tunnel review rules still apply.", bundle: #bundle)
        }
        .task(id: pending?.id) {
            guard let change = pending else { return }
            defer { pending = nil }
            do {
                try await session.changeAutomationAccess(
                    change.access, for: change.identity, replacing: change.previous, in: library,
                    authenticateIfLocked: context == .virtualMachine
                )
            } catch is CancellationError {
                return
            } catch let error as LAError where error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
                return
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func select(_ access: VMAccess, for identity: AutomationIdentity) {
        let previous = session.permission(for: identity)
        guard previous != access, pending == nil else { return }
        let requiresReview = access != .off && previous != .control
        let change = Change(identity: identity, previous: previous, access: access, name: vm.name,
                            sharing: requiresReview ? sharingSummary(vm) : "")
        if requiresReview {
            review = change
        } else {
            pending = change
        }
    }

    private func sharingSummary(_ vm: VBVirtualMachine) -> String {
        let controller = library.activeController(for: vm.id)
        let config = controller?.liveConfiguration ?? vm.configuration
        let folders = config.sharedFolders.filter(\.isEnabled)
        let tunnels = (controller?.virtualMachineModel ?? vm).serviceTunnelSettings.reviewValue ?? []
        var lines = [
            config.systemType == .mac ? "VirtualBuddyGuest can sync the host clipboard with this and other guests."
                : (config.clipboardSharingEnabled ? "Clipboard sharing is configured." : "Clipboard sharing is off."),
            "\(folders.count) enabled shared folders (\(folders.filter { !$0.isReadOnly }.count) writable)",
            "\(tunnels.filter(\.isEnabled).count) enabled service tunnels",
            "\(config.hardware.usbDevices.count) configured USB devices"
        ]
        if #available(macOS 27, *), let usb = controller?.usbDeviceController {
            lines.append("\(usb.devices.filter(\.isAttached).count) attached USB devices")
        }
        if config.hardware.soundDevices.contains(where: \.enableInput) { lines.append("Microphone input is configured.") }
        return lines.joined(separator: "\n")
    }
}
