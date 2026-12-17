import LocalAuthentication
import MacDebugHost
import SwiftUI
import UniformTypeIdentifiers
import VirtualCore
import ManagedPreferencesUI

struct DeveloperSettingsView: View {
    @Binding var isEnabled: Bool
    let securitySession: SecuritySettingsSession
    var keys: any RegistrationKeyStore = XcodeProvisioningController.shared.keys
    var cache: DebugSymbolCache = VirtualBuddyDebugging.symbolCache

    @ManagedValue(for: .disableDeveloperFeatures, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var developerFeaturesDisabled: Bool

    var body: some View {
        SettingsPane {
            SettingsRow("Xcode debugging:") {
                Toggle("Enable developer features", isOn: developerFeaturesDisabled ? .constant(false) : $isEnabled)
                    .disabled(developerFeaturesDisabled)

                if developerFeaturesDisabled {
                    ManagedRestrictionBannerView(title: "Developer features are disabled by your organization.")
                } else {
                    SettingsCaption("Run and debug macOS apps from Xcode in your virtual machines.")
                }
            }

            if isEnabled && !developerFeaturesDisabled {
                SettingsDivider()
                if #available(macOS 15, *) {
                    AgentDebuggingSettings(session: securitySession)
                    SettingsDivider()
                }
                DeviceRegistrationSettings(keys: keys)
            }
            DebugCacheSettings(showWhenEmpty: isEnabled && !developerFeaturesDisabled, cache: cache)
        }
        .task { cache.reload() }
    }
}

@available(macOS 15, *)
private struct AgentDebuggingSettings: View {
    let session: SecuritySettingsSession
    private var availability = AutomationAvailability()
    @State private var working = false
    @State private var choosing = false
    @State private var error: String?
    @State private var commandsEnabled = CustomLLDBCommands.isEnabled
    @State private var needsRestart = false

    var body: some View {
        SettingsRow("Coding agents:") {
            Toggle("Allow agents to set up Xcode debugging", isOn: Binding {
                session.allowsDebugSetup
            } set: { enabled in
                change { try await session.setDebugSetupEnabled(enabled) }
            })
            SettingsCaption("Any process using MCP under your account can create personal Xcode schemes and run apps on virtual machines it can control.")
            if session.allowsDebugSetup {
                Toggle("Allow all project folders", isOn: Binding {
                    session.allowsAllProjectFolders
                } set: { allowed in
                    change { try await session.setAllowsAllProjectFolders(allowed) }
                })

                if session.allowsAllProjectFolders {
                    SettingsCaption("Agents can use any Xcode project on this Mac. Xcode can run scripts included in a project.")
                } else {
                    SettingsItemList(maximumHeight: 120) {
                        if session.projectFolders.isEmpty {
                            Text("No project folders")
                                .settingsListItemTitle()
                        } else {
                            ForEach(session.projectFolders, id: \.url) { folder in
                                HStack {
                                    Image(systemName: "folder")
                                        .accessibilityHidden(true)
                                    Text(folder.url.path)
                                        .settingsListItemTitle()
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(folder.url.path)
                                    Spacer(minLength: 0)
                                    Button("Remove") { change { try await session.removeProjectFolder(folder) } }
                                        .fixedSize()
                                }
                            }
                        }
                    }
                    Button("Add Project Folder…") { choosing = true }
                }
                if !availability.allowsMCP(in: session) {
                    SettingsCaption("Turn on MCP access in Security settings.")
                }
                if !commandsEnabled {
                    Button("Turn On Custom LLDB Commands") {
                        change {
                            try VBSettings.current.requireDeveloperFeatures()
                            try CustomLLDBCommands.enable()
                            commandsEnabled = true
                            needsRestart = true
                        }
                    }
                    SettingsCaption("This Xcode setting applies to all projects.")
                }
                if needsRestart { SettingsCaption("Quit and reopen Xcode to apply the change.") }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(working)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            change { try await session.addProjectFolder(result.get()) }
        }
        .onAppear { session.reload() }
    }

    private func change(_ operation: @escaping @MainActor () async throws -> Void) {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

#if DEBUG
#Preview("Coding Agents") {
    @Previewable @State var session = SecuritySettingsSession.preview(mcpAccess: true)
    if #available(macOS 15, *) {
        SettingsPane {
            AgentDebuggingSettings(session: session)
        }
        .task {
            try? await session.setDebugSetupEnabled(true)
            try? await session.addProjectFolder(FileManager.default.homeDirectoryForCurrentUser)
            try? await session.addProjectFolder(FileManager.default.temporaryDirectory)
        }
    }
}

#Preview("All Project Folders") {
    @Previewable @State var session = SecuritySettingsSession.preview(mcpAccess: true)
    if #available(macOS 15, *) {
        SettingsPane {
            AgentDebuggingSettings(session: session)
        }
        .task {
            try? await session.setDebugSetupEnabled(true)
            try? await session.setAllowsAllProjectFolders(true)
        }
    }
}

#Preview("Developer Settings") {
    @Previewable @State var enabled = true
    @Previewable @State var session = SecuritySettingsSession.preview(mcpAccess: true)
    @Previewable @State var keys = PreviewRegistrationKeys()
    @Previewable @State var cache = DebugSymbolCache(
        root: URL.temporaryDirectory.appending(path: UUID().uuidString),
        helperURL: URL.temporaryDirectory.appending(path: "preview-symbol-helper")
    )
    DeveloperSettingsView(isEnabled: $enabled, securitySession: session, keys: keys, cache: cache)
        .task { try? await session.setDebugSetupEnabled(true) }
}
#endif
