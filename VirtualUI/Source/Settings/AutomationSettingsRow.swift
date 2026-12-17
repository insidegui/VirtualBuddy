import SwiftUI
import ManagedPreferencesUI
import VirtualCore

struct AutomationSettingsRow: View {
    let session: SecuritySettingsSession
    let commandLineRestricted: Bool

    @ManagedValue(for: .disableMCPAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var mcpRestricted: Bool
    @State private var managing = false
    @State private var managingAgents = false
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
                    ManagedRestrictionBannerView(title: "Your organization has turned off MCP access.")
                } else {
                    if session.isMCPAccessEnabled {
                        HStack {
                            Toggle("Allow any agent", isOn: Binding {
                                session.allowsAnyMCPAgent
                            } set: { enabled in
                                do { try session.setAllowsAnyMCPAgent(enabled) }
                                catch { NSAlert(error: error).runModal() }
                            })
                            Spacer()
                            Button("Manage Agents…") { managingAgents = true }
                        }
                        .disabled(!session.isUnlocked || !session.canReadGrants)
                        .sheet(isPresented: $managingAgents) { MCPAgentSettings(session: session) }
                        if session.allowsAnyMCPAgent {
                            SettingsCaption("Any process running under your account can use MCP with approved virtual machines.")
                        } else {
                            SettingsCaption("VirtualBuddy asks before a new agent accesses your virtual machines.")
                        }
                    } else {
                        SettingsCaption("Let agents use approved virtual machines, even when command-line access is off.")
                    }
                }
            } else {
                SettingsCaption("MCP requires macOS 15 or later.")
            }

            HStack {
                Button("Manage Permissions…") { managing = true }
                    .disabled(!session.isUnlocked)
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

            SettingsCaption("vbctl uses these permissions for screen capture and input.")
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
            Text("Automation Permissions", bundle: #bundle).font(.title2.bold())
            AutomationPermissionDescription()
            Text("Permissions last until you revoke them. Other vbctl commands aren’t affected.", bundle: #bundle)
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
                SettingsCaption("VirtualBuddy couldn’t read permissions. Automation is blocked.")
            } else if !session.isUnlocked {
                SettingsCaption("Unlock Security settings to make changes.")
            } else if !availability.isEnabled(in: session) {
                SettingsCaption("To grant access, turn on MCP or command-line access in Security settings.")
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
            Text("This clears agent approvals, access to Xcode projects, and permissions for all virtual machines.", bundle: #bundle)
        }
    }
}

#if DEBUG
#Preview("Automation Permissions") {
    AutomationPermissions(session: .preview(commandLineAccess: true, mcpAccess: true))
        .environmentObject(VMLibraryController.preview)
}
#endif
