import SwiftUI
import VirtualCore

struct VMAutomationConfigurationSection: View {
    let vm: VBVirtualMachine
    let session: SecuritySettingsSession

    @EnvironmentObject private var library: VMLibraryController
    @Environment(\.vmConfigurationContext) private var context
    private var availability = AutomationAvailability()
    @AppStorage("config.automation.collapsed") private var collapsed = true

    init(vm: VBVirtualMachine, session: SecuritySettingsSession? = nil) {
        self.vm = vm
        self.session = session ?? .shared
    }

    private var summary: String {
        guard session.canReadGrants, !library.hasIdentifierConflict(vm), let identity = try? AutomationIdentity(vm) else {
            return String(localized: "Unavailable", bundle: #bundle)
        }
        guard availability.isEnabled(in: session) else {
            return String(localized: "Off in Settings", bundle: #bundle)
        }
        let paused = session.isAutomationPaused(for: identity)
        switch session.permission(for: identity) {
        case .off: return String(localized: "Off", bundle: #bundle)
        case .view: return paused ? String(localized: "View · Paused", bundle: #bundle) : String(localized: "View", bundle: #bundle)
        case .control: return paused ? String(localized: "Control · Paused", bundle: #bundle) : String(localized: "Control", bundle: #bundle)
        }
    }

    var body: some View {
        ConfigurationSection(context == .live ? nil : $collapsed, collapsingDisabled: context == .live) {
            HStack {
                Text("MCP and vbctl access", bundle: #bundle)
                Spacer()
                AutomationPermissionPicker(vm: vm, session: session, context: .virtualMachine)
            }

            AutomationAccessNote(session: session)

            if !session.canReadGrants {
                Text("VirtualBuddy couldn’t read permissions. Automation is blocked.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            } else if library.hasIdentifierConflict(vm) {
                Text("To allow automation, choose Resolve Conflict in the library.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            } else if availability.isEnabled(in: session) {
                AutomationPermissionDescription()
                    .foregroundStyle(.secondary)

                Label {
                    Text("Changes apply immediately on this Mac. For vbctl, these permissions apply only to screen capture, screen waits, and input.", bundle: #bundle)
                } icon: {
                    Image(systemName: session.isUnlocked ? "lock.open" : "lock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        } header: {
            SummaryHeader("Automation", systemImage: "terminal", summary: summary)
        }
    }
}

private struct AutomationAccessNote: View {
    let session: SecuritySettingsSession

    private var availability = AutomationAvailability()

    var body: some View {
        let cli = availability.allowsCommandLine(in: session)
        let mcp = availability.allowsMCP(in: session)
        if !cli || !mcp {
            VStack(alignment: .leading, spacing: 6) {
                if availability.commandLineRestricted {
                    ManagedRestrictionBannerView(title: "Your organization has turned off command-line and MCP access.")
                } else if #available(macOS 15, *) {
                    if availability.mcpRestricted {
                        ManagedRestrictionBannerView(title: "Your organization has turned off MCP access.")
                        if !cli {
                            Text("To use vbctl, turn on command-line access.", bundle: #bundle)
                        }
                    } else if !cli && !mcp {
                        Text("MCP and command-line access are off. Turn on either to allow automation.", bundle: #bundle)
                    } else if !cli {
                        Text("Command-line access is off. MCP is on.", bundle: #bundle)
                    } else {
                        Text("MCP is off. Command-line access is on.", bundle: #bundle)
                    }
                } else {
                    Text("MCP requires macOS 15 or later.", bundle: #bundle)
                    if !cli {
                        Text("To use vbctl, turn on command-line access.", bundle: #bundle)
                    }
                }

                OpenSecuritySettingsButton()
                    .buttonStyle(.link)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#if DEBUG
#Preview("Automation Permissions") {
    VMAutomationConfigurationSection(vm: .previewBlurHash, session: .preview(commandLineAccess: true))
        .environmentObject(VMLibraryController.preview)
        .environment(\.vmConfigurationContext, .live)
        .font(.system(size: 12))
        .padding(20)
        .frame(width: 500)
}

#Preview("Automation Disabled") {
    VMAutomationConfigurationSection(vm: .previewBlurHash, session: .preview())
        .environmentObject(VMLibraryController.preview)
        .environment(\.vmConfigurationContext, .live)
        .font(.system(size: 12))
        .padding(20)
        .frame(width: 500)
}
#endif
