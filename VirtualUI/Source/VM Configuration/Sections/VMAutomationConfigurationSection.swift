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
            return String(localized: "Disabled in Settings", bundle: #bundle)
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
                Text("VirtualBuddy couldn’t read automation permissions. Access is blocked.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            } else if library.hasIdentifierConflict(vm) {
                Text("Resolve the duplicate VM identifier in the library before allowing automation.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            } else if availability.isEnabled(in: session) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("View allows screenshots. Control adds keyboard and pointer input. Other vbctl commands are unaffected.", bundle: #bundle)
                    Text("With View, MCP can also find this VM and check its status. Control lets MCP start, pause, resume or shut it down.", bundle: #bundle)
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Label {
                    Text("Changes to this permission apply immediately on this Mac.", bundle: #bundle)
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
                    ManagedRestrictionBannerView(title: "Your organization has disabled command-line and MCP access.")
                } else if #available(macOS 15, *) {
                    if availability.mcpRestricted {
                        ManagedRestrictionBannerView(title: "Your organization has disabled MCP access.")
                        if !cli {
                            Text("Command-line access is off. Enable vbctl to allow automation.", bundle: #bundle)
                        }
                    } else if !cli && !mcp {
                        Text("MCP and vbctl are off. Enable either one before granting access to this VM.", bundle: #bundle)
                    } else if !cli {
                        Text("MCP is on. Command-line access for vbctl is off.", bundle: #bundle)
                    } else {
                        Text("Command-line access for vbctl is on. MCP is off.", bundle: #bundle)
                    }
                } else {
                    Text("MCP requires macOS 15 or later.", bundle: #bundle)
                    if !cli {
                        Text("Command-line access is off. Enable vbctl to allow automation.", bundle: #bundle)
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
