import SwiftUI
import VirtualCore
import VirtualWormhole
import ManagedPreferencesUI

/// Toolbar indicator for the status of the VirtualBuddyGuest app in a running virtual machine.
struct GuestAppStatusControl: View {
    var status: GuestAppConnectionStatus
    /// Whether the guest app is outdated and can only be updated by restarting the virtual machine.
    var needsRestartToUpdate = false
    var clipboardSharingEnabled = true
    var appearance: GuestAppearanceState? = nil
    var automaticallySyncAppearance: Binding<Bool> = .constant(false)
    var setDarkModeEnabled: (Bool) -> Void = { _ in }

    @State private var isShowingDetail = false

    var body: some View {
        Button {
            isShowingDetail.toggle()
        } label: {
            Label {
                Text(status.title)
            } icon: {
                Image(.guestSymbol)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .opacity(status == .connected ? 1 : 0.6)
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(needsRestartToUpdate ? .orange : status.indicatorColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: 2)
                    }
            }
            .labelStyle(.iconOnly)
        }
        .help(needsRestartToUpdate ? "VirtualBuddyGuest Needs an Update" : status.title)
        .task(id: needsRestartToUpdate) {
            /// The restart is easy to miss behind the indicator alone, so the explanation is brought up when it becomes needed.
            if needsRestartToUpdate { isShowingDetail = true }
        }
        .popover(isPresented: $isShowingDetail, arrowEdge: .bottom) {
            GuestAppStatusDetail(
                status: status,
                needsRestartToUpdate: needsRestartToUpdate,
                clipboardSharingEnabled: clipboardSharingEnabled,
                isDarkModeEnabled: appearance?.isDarkModeEnabled,
                isUpdatingAppearance: appearance?.isUpdating ?? false,
                appearanceError: appearance?.errorMessage,
                automaticallySyncAppearance: automaticallySyncAppearance,
                setDarkModeEnabled: setDarkModeEnabled
            )
        }
    }
}

private struct GuestAppStatusDetail: View {
    var status: GuestAppConnectionStatus
    var needsRestartToUpdate = false
    var clipboardSharingEnabled = true
    var isDarkModeEnabled: Bool? = nil
    var isUpdatingAppearance = false
    var appearanceError: String? = nil
    var automaticallySyncAppearance: Binding<Bool> = .constant(false)
    var setDarkModeEnabled: (Bool) -> Void = { _ in }

    @ManagedValue(for: .disableGuestApp, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var guestAppMountingDisabled: Bool

    private var showsInstallTutorial: Bool { status == .disconnected || status == .unknown }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(status.indicatorColor)
                    .frame(width: 8, height: 8)

                Text(status.title)
                    .font(.headline)
            }

            Text(status.explanation)
                .foregroundStyle(.secondary)

            if needsRestartToUpdate {
                GuestAppRestartToUpdateNotice()
            }

            if status == .connected || status == .disconnected {
                LabeledContent("Clipboard Sharing", value: clipboardSharingEnabled ? "On" : "Off")
            }

            if status == .connected {
                Divider()

                GuestAppearanceControls(
                    isDarkModeEnabled: isDarkModeEnabled,
                    isUpdating: isUpdatingAppearance,
                    errorMessage: appearanceError,
                    automaticallySync: automaticallySyncAppearance,
                    setDarkModeEnabled: setDarkModeEnabled
                )
            }

            if showsInstallTutorial {
                Divider()

                if guestAppMountingDisabled {
                    ManagedRestrictionBannerView(title: "Guest app mounting is disabled by your organization.")
                } else {
                    installTutorial
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 300, alignment: .leading)
        .padding()
    }

    private static let installSteps = [
        "Open a Finder window in the virtual machine.",
        "Select the “Guest” disk in the Finder sidebar.",
        "Double-click the VirtualBuddyGuest app icon."
    ]

    @ViewBuilder
    private var installTutorial: some View {
        Text("Install VirtualBuddyGuest")
            .font(.subheadline.weight(.medium))

        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.installSteps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Text(step)
                }
            }
        }

        if status == .disconnected {
            Text("If VirtualBuddyGuest is already installed, make sure it’s running in the virtual machine.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Shown when the guest app can't be updated while the virtual machine is running.
private struct GuestAppRestartToUpdateNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Guest App Update")

                Spacer()

                Image(systemName: "arrow.triangle.2.circlepath")
                    .accessibilityHidden(true)
                    .foregroundStyle(.tertiary)
            }
            .font(.headline.weight(.medium))

            Text("Shut down this virtual machine, then start it again in VirtualBuddy.")

            Text("Restarting macOS won’t install the update. After this update, the new version can update itself automatically without restarting.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct GuestAppearanceControls: View {
    var isDarkModeEnabled: Bool?
    var isUpdating: Bool
    var errorMessage: String?
    @Binding var automaticallySync: Bool
    var setDarkModeEnabled: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Guest Appearance")
                .font(.subheadline.weight(.medium))

            Toggle("Dark Mode", isOn: Binding(
                get: { isDarkModeEnabled ?? false },
                set: setDarkModeEnabled
            ))
            .disabled(isDarkModeEnabled == nil || automaticallySync || isUpdating)

            Toggle("Automatically Sync with Host", isOn: $automaticallySync)
                .disabled(isDarkModeEnabled == nil)

            if isDarkModeEnabled == nil {
                Text("Appearance controls require an up-to-date VirtualBuddyGuest app running in the virtual machine.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if automaticallySync {
                Text("The guest follows your Mac’s appearance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .toggleStyle(.checkbox)
    }
}

private extension GuestAppConnectionStatus {
    var title: String {
        switch self {
        case .disabled: "VirtualBuddyGuest Is Disabled"
        case .unknown: "VirtualBuddyGuest"
        case .disconnected: "VirtualBuddyGuest Is Not Connected"
        case .connected: "VirtualBuddyGuest Is Connected"
        }
    }

    var explanation: String {
        switch self {
        case .disabled:
            "VirtualBuddyGuest is turned off for this virtual machine. To use it, shut down the virtual machine, then turn on “Enable VirtualBuddyGuest App” in the Guest App settings."
        case .unknown:
            "This virtual machine uses a legacy version of VirtualBuddyGuest. It mounts shared folders automatically, but can’t report its status to VirtualBuddy."
        case .disconnected:
            "VirtualBuddyGuest mounts shared folders automatically when it’s running in the virtual machine."
        case .connected:
            "Shared folders are mounted automatically."
        }
    }

    var indicatorColor: Color {
        switch self {
        case .disabled, .unknown: .gray
        case .disconnected: .orange
        case .connected: .green
        }
    }
}

#if DEBUG
#Preview("Connected") {
    GuestAppStatusDetail(status: .connected, isDarkModeEnabled: true)
}

#Preview("Clipboard Sharing Off") {
    GuestAppStatusDetail(status: .connected, clipboardSharingEnabled: false, isDarkModeEnabled: false)
}

#Preview("Syncing Appearance") {
    GuestAppStatusDetail(status: .connected, isDarkModeEnabled: true, automaticallySyncAppearance: .constant(true))
}

#Preview("Older Guest") {
    GuestAppStatusDetail(status: .connected)
}

#Preview("Shut Down to Update") {
    GuestAppStatusDetail(status: .connected, needsRestartToUpdate: true, isDarkModeEnabled: true)
}

#Preview("Not Connected") {
    GuestAppStatusDetail(status: .disconnected)
}

#Preview("Legacy") {
    GuestAppStatusDetail(status: .unknown)
}

#Preview("Disabled") {
    GuestAppStatusDetail(status: .disabled)
}

#Preview("Toolbar Control") {
    HStack {
        GuestAppStatusControl(status: .connected)
        GuestAppStatusControl(status: .connected, needsRestartToUpdate: true)
        GuestAppStatusControl(status: .disconnected)
        GuestAppStatusControl(status: .unknown)
        GuestAppStatusControl(status: .disabled)
    }
    .padding()
}
#endif
