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
    @State private var forgetting = false
    private var availability = AutomationAvailability()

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
                    AutomationPermissionPicker(vm: vm, session: session, context: .securitySettings)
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
            } else if !availability.isEnabled(in: session) {
                SettingsCaption("Enable MCP or command-line access in Security settings before granting access to a VM.")
            }

            HStack {
                Button("Revoke All…", role: .destructive) { forgetting = true }
                    .disabled(!session.isUnlocked || (session.canReadGrants && !session.hasGrants))
                if session.skipsAutomationConfirmation {
                    Button("Show Confirmations Again") {
                        do { try session.restoreAutomationConfirmations() }
                        catch { NSAlert(error: error).runModal() }
                    }
                    .disabled(!session.isUnlocked)
                }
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
    }
}
