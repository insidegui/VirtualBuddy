import ManagedPreferencesUI
import SwiftUI
import VirtualCore

struct VMAutomationConfigurationSection: View {
    let vm: VBVirtualMachine
    let session: SecuritySettingsSession

    @EnvironmentObject private var library: VMLibraryController
    @Environment(\.vmConfigurationContext) private var context
    @AppStorage("config.automation.collapsed") private var collapsed = true

    init(vm: VBVirtualMachine, session: SecuritySettingsSession? = nil) {
        self.vm = vm
        self.session = session ?? .shared
    }

    private var summary: String {
        guard session.canReadGrants, !library.hasIdentifierConflict(vm), let identity = try? AutomationIdentity(vm) else {
            return String(localized: "Unavailable", bundle: #bundle)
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

            if !session.canReadGrants {
                Text("VirtualBuddy couldn’t read automation permissions. Access is blocked.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            } else if library.hasIdentifierConflict(vm) {
                Text("Resolve the duplicate VM identifier in the library before allowing automation.", bundle: #bundle)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("View allows screenshots. Control adds keyboard and pointer input. Other vbctl commands are unaffected.", bundle: #bundle)
                    Text("With View, MCP can also find this VM and check its status. Control lets MCP start, pause, resume or shut it down.", bundle: #bundle)
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                AutomationAccessNote(session: session)
            }
        } header: {
            SummaryHeader("Automation", systemImage: "terminal", summary: summary)
        }
    }
}

private struct AutomationAccessNote: View {
    let session: SecuritySettingsSession

    @ManagedValue(for: .disableCommandLineAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var commandLineRestricted: Bool
    @ManagedValue(for: .disableMCPAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var mcpRestricted: Bool

    var body: some View {
        if commandLineRestricted {
            ManagedRestrictionBannerView(title: "Your organization has disabled command-line and MCP access.")
        } else if #available(macOS 15, *), mcpRestricted {
            ManagedRestrictionBannerView(title: "Your organization has disabled MCP access.")
        }

        VStack(alignment: .leading, spacing: 4) {
            if !commandLineRestricted {
                if #available(macOS 15, *), !mcpRestricted {
                    switch (session.isMCPAccessEnabled, session.isCommandLineAccessEnabled) {
                    case (false, false): Text("MCP and vbctl are off. Enable either in Settings → Security.", bundle: #bundle)
                    case (true, false): Text("MCP is on. Enable vbctl separately in Settings → Security.", bundle: #bundle)
                    case (false, true): Text("vbctl is on. Enable MCP separately in Settings → Security.", bundle: #bundle)
                    case (true, true): Text("MCP and vbctl are both enabled in Settings → Security.", bundle: #bundle)
                    }
                } else if !session.isCommandLineAccessEnabled {
                    Text("Enable command-line access in Settings → Security.", bundle: #bundle)
                }
            }
            Label {
                Text("Changes to this permission apply immediately on this Mac.", bundle: #bundle)
            } icon: {
                Image(systemName: session.isUnlocked ? "lock.open" : "lock")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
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
#endif
