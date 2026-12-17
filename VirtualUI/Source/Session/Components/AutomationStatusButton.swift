import ManagedPreferencesUI
import SwiftUI
import VirtualCore

struct AutomationStatusButton: View {
    let identity: AutomationIdentity
    private let session = SecuritySettingsSession.shared

    @ManagedValue(for: .disableCommandLineAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var commandLineRestricted: Bool
    @ManagedValue(for: .disableMCPAccess, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var mcpRestricted: Bool

    @State private var showingActivity = false
    @State private var recent = false

    private var enabled: Bool {
        guard !commandLineRestricted else { return false }
        if session.isCommandLineAccessEnabled { return true }
        if #available(macOS 15, *) { return session.isMCPAccessEnabled && !mcpRestricted }
        return false
    }

    var body: some View {
        let access = session.permission(for: identity)
        if enabled && access != .off {
            let paused = session.isAutomationPaused(for: identity)
            let lastRequest = session.recentAutomationRequests(for: identity).first?.date
            Button {
                showingActivity.toggle()
            } label: {
                AutomationIndicator(paused: paused, recent: recent)
            }
            .help(paused ? Text("Automation paused. Show activity or resume automation.", bundle: #bundle)
                          : Text("Show automation activity and controls", bundle: #bundle))
            .popover(isPresented: $showingActivity, arrowEdge: .bottom) {
                AutomationActivityDetail(
                    access: session.permission(for: identity),
                    paused: session.isAutomationPaused(for: identity),
                    requests: session.recentAutomationRequests(for: identity)
                ) {
                    if session.isAutomationPaused(for: identity) {
                        do { try session.resumeAutomation(for: identity) }
                        catch { NSAlert(error: error).runModal() }
                    } else {
                        session.pauseAutomation(for: identity)
                    }
                }
            }
            .task(id: lastRequest) {
                let remaining = (lastRequest?.timeIntervalSinceNow ?? -.infinity) + 8
                recent = remaining > 0
                guard recent else { return }
                try? await Task.sleep(for: .seconds(remaining))
                if !Task.isCancelled { recent = false }
            }
        }
    }
}

private struct AutomationIndicator: View {
    let paused: Bool
    let recent: Bool

    var body: some View {
        Label {
            if paused {
                Text("Automation Paused", bundle: #bundle)
            } else if recent {
                Text("Recent Automation Activity", bundle: #bundle)
            } else {
                Text("Automation", bundle: #bundle)
            }
        } icon: {
            Image(systemName: "terminal")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 17, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    if paused {
                        Image(systemName: "pause.circle.fill")
                            .resizable()
                            .frame(width: 10, height: 10)
                            .foregroundStyle(.black, .orange)
                            .offset(x: 4, y: 2)
                    } else if recent {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: 2)
                    }
                }
        }
        .labelStyle(.iconOnly)
    }
}

private struct AutomationActivityDetail: View {
    let access: VMAccess
    let paused: Bool
    let requests: [AutomationActivity]
    let togglePause: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Automation", bundle: #bundle).font(.headline)
                    Group {
                        if paused {
                            Text("Paused", bundle: #bundle).foregroundStyle(.orange)
                        } else if access == .control {
                            Text("View and Control", bundle: #bundle)
                        } else {
                            Text("View Only", bundle: #bundle)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                }
                Spacer()
                Button(action: togglePause) {
                    Label {
                        if paused {
                            Text("Resume Automation", bundle: #bundle)
                        } else {
                            Text("Pause Automation", bundle: #bundle)
                        }
                    } icon: {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                    }
                }
            }

            Divider()
            AutomationRequestList(requests: requests)
        }
        .frame(width: 330, alignment: .leading)
        .padding()
    }
}

private struct AutomationRequestList: View {
    let requests: [AutomationActivity]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Requests", bundle: #bundle).font(.subheadline.weight(.medium))

            if requests.isEmpty {
                Text("No automation requests for this VM since VirtualBuddy opened.", bundle: #bundle)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(requests) { request in
                            AutomationRequestRow(request: request)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(requests.count, 5)) * 44)

                if requests.contains(where: { $0.source.hasClientName }) {
                    Text("MCP clients report their own names.", bundle: #bundle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AutomationRequestRow: View {
    let request: AutomationActivity

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: request.operation.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(request.operation.title, bundle: #bundle)
                Group {
                    switch request.source {
                    case .commandLine: Text(verbatim: "vbctl")
                    case .mcp(let name?): Text(verbatim: "MCP · \(name)")
                    case .mcp(nil): Text(verbatim: "MCP")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing) {
                if !Calendar.current.isDateInToday(request.date) {
                    Text(request.date, format: .dateTime.month().day())
                }
                Text(request.date, format: .dateTime.hour().minute().second())
            }
            .monospacedDigit()
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        .frame(height: 44)
        .accessibilityElement(children: .combine)
    }
}

private extension AutomationActivity.Source {
    var hasClientName: Bool {
        if case .mcp(.some) = self { return true }
        return false
    }
}

private extension AutomationActivity.Operation {
    var title: LocalizedStringKey {
        switch self {
        case .list: "List VMs"
        case .status: "Check VM Status"
        case .start: "Start VM"
        case .shutdown: "Shut Down VM"
        case .pause: "Pause VM"
        case .resume: "Resume VM"
        case .screenshot: "Screenshot"
        case .key: "Key Press"
        case .type: "Type Text"
        case .move: "Move Pointer"
        case .click: "Click"
        case .drag: "Drag"
        case .scroll: "Scroll"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .status: "info.circle"
        case .start: "power"
        case .shutdown: "poweroff"
        case .pause: "pause.fill"
        case .resume: "play.fill"
        case .screenshot: "camera.viewfinder"
        case .key, .type: "keyboard"
        case .move, .drag: "cursorarrow"
        case .click: "cursorarrow.click"
        case .scroll: "arrow.up.and.down"
        }
    }
}

#if DEBUG
#Preview("Automation Activity") {
    let client = AutomationActivity.Source.mcp(clientName: "Example Client")
    AutomationActivityDetail(access: .control, paused: false, requests: [
        .init(.screenshot, from: client), .init(.key, from: .commandLine), .init(.click, from: client),
        .init(.type, from: client), .init(.status, from: client), .init(.list, from: client)
    ]) {}
}

#Preview("Paused Automation") {
    AutomationActivityDetail(access: .view, paused: true, requests: []) {}
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {} label: { AutomationIndicator(paused: true, recent: false) }
            }
            ToolbarItem(placement: .primaryAction) {
                GuestAppStatusControl(status: .connected)
            }
        }
}
#endif
