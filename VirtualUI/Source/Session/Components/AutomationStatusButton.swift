import SwiftUI
import VirtualCore

struct AutomationStatusButton: View {
    let vm: VBVirtualMachine
    private let session = SecuritySettingsSession.shared
    @State private var recent = false

    var body: some View {
        let activity = session.lastAutomationActivity[vm.uuid]
        if session.isSuspended(vm.uuid) {
            Image(systemName: "pause.circle")
                .help("Automation suspended. To resume, grant access in Settings → Security → VM Permissions.")
        } else if session.permission(for: vm) != .off && (session.isMCPAccessEnabled || session.isCommandLineAccessEnabled) {
            Button {
                do { try session.suspendAutomation(for: vm.uuid) }
                catch { NSAlert(error: error).runModal() }
            } label: {
                Label("Suspend Automation", systemImage: recent ? "terminal.fill" : "terminal")
                    .foregroundStyle(recent ? Color.accentColor : Color.primary)
            }
            .help(recent ? "Recent automation activity. Click to suspend." : "Automation allowed. Click to suspend.")
            .task(id: activity) {
                let remaining = (activity?.timeIntervalSinceNow ?? -.infinity) + 8
                recent = remaining > 0
                guard recent else { return }
                try? await Task.sleep(for: .seconds(remaining))
                if !Task.isCancelled { recent = false }
            }
        }
    }
}
