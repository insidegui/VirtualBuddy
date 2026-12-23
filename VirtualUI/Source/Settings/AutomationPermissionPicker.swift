import LocalAuthentication
import SwiftUI
import VirtualCore

struct AutomationPermissionDescription: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("**View** lets agents and scripts take screenshots, record video, and wait for screen changes. **Control** also lets them use the keyboard and pointer.", bundle: #bundle)
            Text("With MCP, agents can list approved virtual machines and check their status and display settings. **Control** also lets agents change display settings, resize windows, and start, pause, resume, or shut down virtual machines.", bundle: #bundle)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct AutomationPermissionOptions: View {
    let current: VMAccess
    let enabled: Bool

    var body: some View {
        Text("Off", bundle: #bundle).tag(VMAccess.off)
        Text("View", bundle: #bundle)
            .selectionDisabled(!enabled && VMAccess.view.isIncrease(from: current))
            .tag(VMAccess.view)
        Text("Control", bundle: #bundle)
            .selectionDisabled(!enabled && VMAccess.control.isIncrease(from: current))
            .tag(VMAccess.control)
    }
}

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
    private var availability = AutomationAvailability()
    @State private var review: Review?
    @State private var pending: Change?

    private struct Change: Identifiable {
        let id = UUID()
        let identity: AutomationIdentity
        let previous: VMAccess
        let access: VMAccess
        var confirmation: SecuritySettingsSession.AutomationReview = .notShown
    }

    private struct Review: Identifiable {
        var id: UUID { change.id }
        let change: Change
        let name: String
        let sharing: AutomationSharingSummary
    }

    var body: some View {
        HStack {
            if library.hasIdentifierConflict(vm) {
                Text("Duplicate identifier", bundle: #bundle).foregroundStyle(.secondary)
            } else if let identity = try? AutomationIdentity(vm), session.canReadGrants {
                let current = session.permission(for: identity)
                let enabled = availability.isEnabled(in: session)
                if session.isAutomationPaused(for: identity) {
                    Text("Paused", bundle: #bundle)
                        .foregroundStyle(.orange)
                        .help(Text("Click Automation in the toolbar to resume.", bundle: #bundle))
                }
                Picker(selection: Binding {
                    session.permission(for: identity)
                } set: { access in
                    select(access, for: identity)
                }) {
                    AutomationPermissionOptions(current: current, enabled: enabled)
                } label: {
                    Text("Automation permission for \(vm.name)", bundle: #bundle)
                }
                .labelsHidden()
                .frame(width: 105)
                .disabled(pending != nil || (!enabled && current == .off) || (context == .securitySettings && !session.isUnlocked))
            } else {
                Text("Unavailable", bundle: #bundle).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $review) { item in
            AutomationApprovalSheet(scope: .machine(name: item.name, sharing: item.sharing), access: item.change.access) { skip in
                var approved = item.change
                approved.confirmation = skip ? .dontShowAgain : .confirmed
                pending = approved
            }
        }
        .task(id: pending?.id) {
            guard let change = pending else { return }
            defer { pending = nil }
            do {
                try await session.changeAutomationAccess(
                    change.access, for: change.identity, replacing: change.previous, in: library,
                    authenticateIfLocked: context == .virtualMachine, review: change.confirmation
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
        let increase = access.isIncrease(from: previous)
        guard !increase || availability.isEnabled(in: session) else { return }
        let change = Change(identity: identity, previous: previous, access: access)
        if increase && !session.skipsAutomationConfirmation {
            review = Review(change: change, name: vm.name, sharing: AutomationSharingSummary(vm: vm, library: library))
        } else {
            pending = change
        }
    }
}
