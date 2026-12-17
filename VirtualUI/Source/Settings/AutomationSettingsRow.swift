import SwiftUI
import ManagedPreferencesUI
import VirtualCore

struct AutomationSettingsRow: View {
    let session: SecuritySettingsSession
    let commandLineRestricted: Bool

    @ManagedValue(for: .disableMCPAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var mcpRestricted: Bool
    @State private var managing = false
    @State private var copied = false

    var body: some View {
        SettingsRow("Automation:") {
            if #available(macOS 15, *) {
                Toggle("Allow MCP access", isOn: Binding {
                    session.isMCPAccessEnabled && !commandLineRestricted && !mcpRestricted
                } set: { enabled in
                    do { try session.setMCPAccessEnabled(enabled) }
                    catch { NSAlert(error: error).runModal() }
                })
                .disabled(!session.isUnlocked || commandLineRestricted || mcpRestricted)

                if commandLineRestricted || mcpRestricted {
                    ManagedRestrictionBannerView(title: "MCP access is disabled by your organization.")
                } else {
                    SettingsCaption("Any process running as you can use MCP for approved VMs, even with command-line access off.")
                }
            } else {
                SettingsCaption("The MCP server requires macOS 15 or later.")
            }

            HStack {
                Button("VM Permissions…") { managing = true }
                if #available(macOS 15, *), session.isMCPAccessEnabled && !commandLineRestricted && !mcpRestricted {
                    Button(copied ? "Copied" : "Copy MCP Configuration") { copyConfiguration() }
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(for: .seconds(2))
                            if !Task.isCancelled { copied = false }
                        }
                }
            }
            .sheet(isPresented: $managing) { AutomationPermissions(session: session) }

            SettingsCaption("VM permissions also apply to vbctl screenshots and input.")
        }
    }

    private func copyConfiguration() {
        let server: [String: Any] = ["command": CommandLineToolInstaller.bundledToolURL.path, "args": ["mcp"]]
        let configuration = ["mcpServers": ["virtualbuddy": server]]
        do {
            let data = try JSONSerialization.data(withJSONObject: configuration, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

private struct AutomationPermissions: View {
    let session: SecuritySettingsSession
    @EnvironmentObject private var library: VMLibraryController
    @Environment(\.dismiss) private var dismiss
    @State private var review: Review?
    @State private var forgetting = false

    private struct Review {
        let identity: AutomationIdentity
        let access: VMAccess
        let name: String
        let sharing: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("VM Automation Permissions", bundle: #bundle).font(.title2.bold())
            Text("View allows MCP discovery, status and screenshots. Control adds keyboard and pointer input, startup, pause, resume and graceful shutdown.", bundle: #bundle)
            Text("These permissions persist until revoked. They don't limit existing command-line management commands.", bundle: #bundle)
                .foregroundStyle(.secondary)

            List(library.virtualMachines) { vm in
                HStack {
                    VStack(alignment: .leading) {
                        Text(vm.name)
                        Text(vm.uuid.uuidString).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if library.hasIdentifierConflict(vm) {
                        Text("Duplicate identifier", bundle: #bundle).foregroundStyle(.secondary)
                    } else {
                        if let identity = try? AutomationIdentity(vm), session.isAutomationPaused(for: identity) {
                            Text("Paused", bundle: #bundle)
                                .foregroundStyle(.orange)
                                .help(Text("Resume automation from the VM toolbar.", bundle: #bundle))
                        }
                        Picker("Permission", selection: Binding {
                            session.permission(for: vm)
                        } set: { access in
                            select(access, for: vm)
                        }) {
                            Text("Off", bundle: #bundle).tag(VMAccess.off)
                            Text("View", bundle: #bundle).tag(VMAccess.view)
                            Text("Control", bundle: #bundle).tag(VMAccess.control)
                        }
                        .labelsHidden()
                        .frame(width: 105)
                        .disabled(!session.isUnlocked || !session.canReadGrants)
                    }
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if library.virtualMachines.isEmpty {
                    ContentUnavailableView("No Virtual Machines", systemImage: "desktopcomputer")
                }
            }
            .frame(height: 275)

            if !session.canReadGrants {
                SettingsCaption("VirtualBuddy couldn't read permissions. All VM automation is blocked.")
            } else if !session.isUnlocked {
                SettingsCaption("Unlock Security settings to make changes.")
            }

            HStack {
                Button("Revoke All…", role: .destructive) { forgetting = true }
                    .disabled(!session.isUnlocked || (session.canReadGrants && !session.hasGrants))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 580)
        .alert("Revoke All Automation Permissions?", isPresented: $forgetting) {
            Button("Cancel", role: .cancel) { }
            Button("Revoke All", role: .destructive) {
                do { try session.forgetAutomationGrants() }
                catch { NSAlert(error: error).runModal() }
            }
        } message: {
            Text("This includes virtual machines no longer in your library.", bundle: #bundle)
        }
        .alert("Allow Automation?", isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }), presenting: review) { item in
            Button("Cancel", role: .cancel) { }
            Button(item.access == .control ? "Allow Control" : "Allow Viewing") {
                do {
                    guard let vm = library.virtualMachines.first(where: { $0.uuid == item.identity.uuid }),
                          !library.hasIdentifierConflict(vm), try AutomationIdentity(vm) == item.identity else {
                        throw Failure("The virtual machine changed. Review it again.")
                    }
                    try session.setAccess(item.access, for: item.identity)
                } catch { NSAlert(error: error).runModal() }
            }
        } message: { item in
            Text("Any process running as you can use the enabled interfaces to see the screen of “\(item.name)”. Control also gives it access to everything the guest can reach.\n\n\(item.sharing)\n\nSharing settings can change later. Existing tunnel review rules still apply.", bundle: #bundle)
        }
    }

    private func select(_ access: VMAccess, for vm: VBVirtualMachine) {
        do {
            let identity = try AutomationIdentity(vm)
            if access == .off || session.permission(for: vm) == .control {
                try session.setAccess(access, for: identity)
            } else {
                review = Review(identity: identity, access: access, name: vm.name, sharing: sharingSummary(vm))
            }
        } catch { NSAlert(error: error).runModal() }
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
