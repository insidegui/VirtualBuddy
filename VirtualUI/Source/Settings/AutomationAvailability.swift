import ManagedPreferencesUI
import SwiftUI
import VirtualCore

/// The toolbar and both permission editors must reflect managed restrictions as they change.
@MainActor
struct AutomationAvailability: DynamicProperty {
    @ManagedValue(for: .disableCommandLineAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    var commandLineRestricted: Bool
    @ManagedValue(for: .disableMCPAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    var mcpRestricted: Bool

    func allowsCommandLine(in session: SecuritySettingsSession) -> Bool {
        !commandLineRestricted && session.isCommandLineAccessEnabled
    }

    func allowsMCP(in session: SecuritySettingsSession) -> Bool {
        if #available(macOS 15, *) {
            return !commandLineRestricted && !mcpRestricted && session.isMCPAccessEnabled
        }
        return false
    }

    func isEnabled(in session: SecuritySettingsSession) -> Bool {
        allowsCommandLine(in: session) || allowsMCP(in: session)
    }
}
