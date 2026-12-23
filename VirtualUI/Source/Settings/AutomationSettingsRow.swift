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
                        SettingsCaption("Agents can use approved virtual machines even when command-line access is off.")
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

            SettingsCaption("vbctl also uses these permissions for screen capture and input.")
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
    @State private var review: Review?
    private var availability = AutomationAvailability()

    private enum Target {
        case library(SecuritySettingsSession.AutomationBatch)
        case newMachines(previous: VMAccess)
    }

    private struct Review: Identifiable {
        let id = UUID()
        let target: Target
        let access: VMAccess
        let scope: AutomationApprovalSheet.Scope
    }

    private var canEdit: Bool { session.isUnlocked && session.canReadGrants }
    private var enabled: Bool { availability.isEnabled(in: session) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Automation Permissions", bundle: #bundle).font(.title2.bold())
            AutomationPermissionDescription()
            let batch = session.automationBatch(in: library)
            HStack {
                Text("Current Virtual Machines", bundle: #bundle).font(.headline)
                Spacer()
                Menu {
                    batchOption("Off", access: .off, batch: batch)
                    batchOption("View", access: .view, batch: batch)
                    batchOption("Control", access: .control, batch: batch)
                } label: {
                    Text("Set All to", bundle: #bundle)
                }
                .fixedSize()
                .disabled(!canEdit || batch.skippedCount == library.virtualMachines.count || (!enabled && !batch.changesAccess(to: .off)))
            }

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
            .frame(height: 250)

            if batch.skippedCount > 0 {
                SettingsCaption("Set All skips virtual machines that are unavailable or have duplicate identifiers.")
            }

            HStack {
                Text("Default for new virtual machines", bundle: #bundle)
                Spacer()
                Picker(selection: Binding {
                    session.defaultAutomationAccess
                } set: { access in
                    select(access, target: .newMachines(previous: session.defaultAutomationAccess))
                }) {
                    AutomationPermissionOptions(current: session.defaultAutomationAccess, enabled: enabled)
                } label: {
                    Text("Default for new virtual machines", bundle: #bundle)
                }
                .labelsHidden()
                .frame(width: 105)
                .disabled(!canEdit || (!enabled && session.defaultAutomationAccess == .off))
            }

            if !session.canReadGrants {
                SettingsCaption("VirtualBuddy couldn’t read permissions. Automation is blocked.")
            } else if !session.isUnlocked {
                SettingsCaption("Unlock Security settings to make changes.")
            } else if !enabled {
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
        .sheet(item: $review) { item in
            AutomationApprovalSheet(scope: item.scope, access: item.access) { skip in
                apply(item.access, target: item.target, review: skip ? .dontShowAgain : .confirmed)
            }
        }
        .alert("Revoke all automation permissions?", isPresented: $forgetting) {
            Button("Cancel", role: .cancel) { }
            Button("Revoke All", role: .destructive) {
                do { try session.forgetAutomationGrants() }
                catch { NSAlert(error: error).runModal() }
            }
        } message: {
            Text("VirtualBuddy will revoke all agent approvals, Xcode project access, and virtual machine permissions. New virtual machines will have automation turned off.", bundle: #bundle)
        }
    }

    private func batchOption(_ title: LocalizedStringKey, access: VMAccess,
                             batch: SecuritySettingsSession.AutomationBatch) -> some View {
        Button { select(access, target: .library(batch)) } label: {
            Text(title, bundle: #bundle)
        }
        .disabled(!batch.changesAccess(to: access) || (!enabled && batch.increasesAccess(to: access)))
    }

    private func select(_ access: VMAccess, target: Target) {
        guard canEdit else { return }
        if !session.skipsAutomationConfirmation {
            switch target {
            case .library(let batch) where batch.increasesAccess(to: access):
                let machines = library.virtualMachines.compactMap { vm -> AutomationApprovalSheet.Machine? in
                    guard let identity = try? AutomationIdentity(vm), batch.increasesAccess(to: access, for: identity) else { return nil }
                    return .init(id: vm.id, name: vm.name, sharing: .init(vm: vm, library: library))
                }
                review = Review(target: target, access: access, scope: .library(machines))
                return
            case .newMachines(let previous) where access.isIncrease(from: previous):
                review = Review(target: target, access: access, scope: .newMachines)
                return
            default: break
            }
        }
        apply(access, target: target, review: .notShown)
    }

    private func apply(_ access: VMAccess, target: Target, review: SecuritySettingsSession.AutomationReview) {
        do {
            switch target {
            case .library(let batch):
                try session.changeAutomationAccess(access, for: batch, in: library, review: review)
            case .newMachines(let previous):
                try session.changeDefaultAutomationAccess(access, replacing: previous, review: review)
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

#if DEBUG
#Preview("Automation Permissions") {
    @Previewable @State var session = SecuritySettingsSession.preview(commandLineAccess: true, mcpAccess: true)
    AutomationPermissions(session: session)
        .environmentObject(VMLibraryController.preview)
        .task { try? await session.unlock() }
}
#endif
