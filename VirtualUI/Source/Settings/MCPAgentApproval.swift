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
    private var attentionRequest: Int?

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
                panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
                panel.delegate = self
                self.panel = panel
                panel.center()
                if !NSApp.isActive {
                    attentionRequest = NSApp.requestUserAttention(.criticalRequest)
                }
                if NSApp.isHidden { NSApp.unhide(nil) }
                panel.makeKeyAndOrderFront(nil)
                NSApp.activate()
                // macOS can leave focus with the requesting app. Keep the prompt visible in that case.
                if !NSApp.isActive { panel.orderFrontRegardless() }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.deny) }
        }
    }

    func windowWillClose(_ notification: Notification) { finish(.deny) }

    private func finish(_ decision: MCPAgentApproval.Decision) {
        guard let continuation else { return }
        self.continuation = nil
        if let attentionRequest {
            NSApp.cancelUserAttentionRequest(attentionRequest)
            self.attentionRequest = nil
        }
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        continuation.resume(returning: decision)
    }
}

private struct MCPAgentDetails: View {
    let agent: MCPAgent
    var pathLineLimit: Int? = 3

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
                .lineLimit(pathLineLimit)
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
                    MCPAgentRow(agent: agent, temporary: false) { remove(agent) }
                }
                ForEach(session.temporaryMCPAgents) { agent in
                    MCPAgentRow(agent: agent, temporary: true) { remove(agent) }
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

    private func remove(_ agent: MCPAgent) {
        do { try session.revokeMCPAgent(agent) }
        catch { self.error = error.localizedDescription }
    }
}

private struct MCPAgentRow: View {
    let agent: MCPAgent
    let temporary: Bool
    let remove: () -> Void

    @State private var showingDetails = false
    @State private var icon: NSImage?
    @State private var bundleIdentifier: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon ?? NSWorkspace.shared.icon(for: .application))
                .resizable()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: agent.displayName).settingsListItemTitle()
                Group {
                    if let identifier = bundleIdentifier ?? agent.signature?.identifier {
                        Text(verbatim: identifier).monospaced()
                    } else {
                        Text("Unverified developer", bundle: #bundle)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer()
            Button {
                showingDetails.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .help(Text("Show details for \(agent.displayName)", bundle: #bundle))
            .accessibilityLabel(Text("Show details for \(agent.displayName)", bundle: #bundle))
            .popover(isPresented: $showingDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: agent.displayName).font(.headline)
                    MCPAgentDetails(agent: agent, pathLineLimit: nil)
                    if temporary {
                        SettingsCaption("This connection only")
                    }
                }
                .padding()
                .frame(width: 380, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            Button("Remove", action: remove)
                .fixedSize()
        }
        .task(id: agent.id) {
            let info = await agent.applicationInfo()
            guard !Task.isCancelled else { return }
            bundleIdentifier = info.bundleIdentifier
            icon = NSWorkspace.shared.icon(forFile: info.iconURL.path)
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
            let codex = MCPAgent(
                executable: URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
                signature: .init(team: "2DC432GLL2", identifier: "codex", distribution: .developerID)
            )
            let claude = MCPAgent(
                executable: URL(filePath: "/usr/local/bin/claude"),
                signature: .init(team: "Q6L2SF6YDW", identifier: "com.anthropic.claude-code", distribution: .developerID)
            )
            try? await session.approveMCPAgent(codex, remember: true) { true }
            try? await session.approveMCPAgent(claude, remember: false) { true }
            try? await session.approveMCPAgent(MCPAgent(executable: URL(filePath: "/usr/bin/python3")), remember: false) { true }
        }
}
#endif
