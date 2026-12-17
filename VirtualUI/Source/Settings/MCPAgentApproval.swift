import AppKit
import SwiftUI
import VirtualCore

public struct MCPAgentApproval: View {
    public enum Decision: Sendable { case deny, once, always }

    let agent: MCPAgent
    let answer: (Decision) -> Void
    @State private var remember = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Allow “\(agent.name)” to use VirtualBuddy?", bundle: #bundle)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("This agent can view or control virtual machines according to your automation permissions.", bundle: #bundle)
                }
            }
            MCPAgentDetails(agent: agent)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quinary, in: RoundedRectangle(cornerRadius: 8))
            if agent.canRemember {
                Toggle("Always allow this agent", isOn: $remember)
                    .toggleStyle(.checkbox)
            } else if agent.isSharedRuntime {
                SettingsCaption("Other scripts can use this program. Access ends when this connection closes.")
            } else {
                SettingsCaption("VirtualBuddy can’t verify the developer. Only allow this connection if you started it.")
            }
            HStack {
                Spacer()
                Button(role: .cancel) { answer(.deny) } label: {
                    Text("Don’t Allow", bundle: #bundle)
                }
                .keyboardShortcut(.cancelAction)
                Button { answer(remember ? .always : .once) } label: {
                    if remember {
                        Text("Always Allow", bundle: #bundle)
                    } else {
                        Text("Allow Once", bundle: #bundle)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 488)
        .fixedSize(horizontal: false, vertical: true)
    }

    @MainActor public static func request(for agent: MCPAgent) async -> Decision {
        await AgentApprovalWindow().present(agent)
    }
}

/// An agent can launch VirtualBuddy when it has no visible windows. Don't block the main
/// run loop while the user decides, so disconnects and permission changes dismiss the prompt.
@MainActor
private final class AgentApprovalWindow: NSObject, NSWindowDelegate {
    private var continuation: CheckedContinuation<MCPAgentApproval.Decision, Never>?
    private var panel: NSPanel?

    func present(_ agent: MCPAgent) async -> MCPAgentApproval.Decision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else { finish(.deny); return }
                let content = MCPAgentApproval(agent: agent) { [weak self] in self?.finish($0) }
                let panel = NSPanel(contentViewController: NSHostingController(rootView: content))
                panel.styleMask = [.titled, .closable]
                panel.title = String(localized: "MCP Access", bundle: #bundle)
                panel.isReleasedWhenClosed = false
                panel.hidesOnDeactivate = false
                panel.delegate = self
                self.panel = panel
                panel.center()
                NSApp.activate()
                panel.makeKeyAndOrderFront(nil)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.deny) }
        }
    }

    func windowWillClose(_ notification: Notification) { finish(.deny) }

    private func finish(_ decision: MCPAgentApproval.Decision) {
        guard let continuation else { return }
        self.continuation = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        continuation.resume(returning: decision)
    }
}

private struct MCPAgentDetails: View {
    let agent: MCPAgent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let signature = agent.signature {
                Text(verbatim: agent.developer ?? signature.team)
                Text(verbatim: signature.identifier)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            } else {
                Text("Unverified developer", bundle: #bundle)
            }
            Text(verbatim: agent.path)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .help(agent.path)
        }
        .textSelection(.enabled)
    }
}

struct MCPAgentSettings: View {
    let session: SecuritySettingsSession
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MCP Agents", bundle: #bundle).font(.headline)
            SettingsItemList(maximumHeight: 320) {
                if session.approvedMCPAgents.isEmpty && session.temporaryMCPAgents.isEmpty {
                    Text("No approved agents", bundle: #bundle)
                        .settingsListItemTitle()
                }
                ForEach(session.approvedMCPAgents) { agent in
                    row(agent, temporary: false)
                }
                ForEach(session.temporaryMCPAgents) { agent in
                    row(agent, temporary: true)
                }
            }
            .disabled(!session.isUnlocked)
            if !session.isUnlocked {
                SettingsCaption("Unlock Security settings to make changes.")
            } else if session.allowsAnyMCPAgent {
                SettingsCaption("All agents can connect. Turn off “Allow any agent” to use this list.")
            } else {
                SettingsCaption("VirtualBuddy asks before a new agent accesses your virtual machines. Removing an agent ends its access.")
            }
            if let error { Text(verbatim: error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ agent: MCPAgent, temporary: Bool) -> some View {
        HStack {
            Image(nsImage: NSWorkspace.shared.icon(forFile: agent.executable.path))
                .resizable()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: agent.name).settingsListItemTitle()
                if temporary {
                    Text("This connection only", bundle: #bundle).font(.callout).foregroundStyle(.secondary)
                }
                MCPAgentDetails(agent: agent)
            }
            Spacer()
            Button("Remove") {
                do { try session.revokeMCPAgent(agent) }
                catch { self.error = error.localizedDescription }
            }
            .fixedSize()
        }
    }
}

#if DEBUG
private let exampleAgent = MCPAgent(
    executable: URL(filePath: "/Applications/Coding.app/Contents/MacOS/coding"),
    developer: "Developer ID Application: Example (1234567890)",
    signature: .init(team: "1234567890", identifier: "com.example.coding", distribution: .developerID)
)

#Preview("Agent Approval") {
    MCPAgentApproval(agent: exampleAgent) { _ in }
}

#Preview("Shared Runtime") {
    MCPAgentApproval(agent: MCPAgent(executable: URL(filePath: "/usr/local/bin/python3"), isSharedRuntime: true)) { _ in }
}

#Preview("Approved Agents") {
    @Previewable @State var session = SecuritySettingsSession.preview(mcpAccess: true)
    MCPAgentSettings(session: session)
        .task {
            try? await session.unlock()
            try? await session.approveMCPAgent(exampleAgent, remember: true) { true }
            try? await session.approveMCPAgent(MCPAgent(executable: URL(filePath: "/usr/bin/python3")), remember: false) { true }
        }
}
#endif
