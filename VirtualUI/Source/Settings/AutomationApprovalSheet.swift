import SwiftUI
import VirtualCore

/// A snapshot of the VM's sharing settings at the time the user chose a permission.
struct AutomationSharingSummary {
    enum Clipboard {
        case guestApp, enabled, disabled
    }

    let clipboard: Clipboard
    let folders: Int
    let writableFolders: Int
    let tunnels: Int
    let configuredUSB: Int
    let attachedUSB: Int?
    let microphone: Bool
}

extension AutomationSharingSummary {
    @MainActor
    init(vm: VBVirtualMachine, library: VMLibraryController) {
        let controller = library.activeController(for: vm.id)
        let config = controller?.liveConfiguration ?? vm.configuration
        let folders = config.sharedFolders.filter(\.isEnabled)
        let tunnels = (controller?.virtualMachineModel ?? vm).serviceTunnelSettings.reviewValue ?? []
        let attached: Int?
        if #available(macOS 27, *), let usb = controller?.usbDeviceController {
            attached = usb.devices.filter(\.isAttached).count
        } else {
            attached = nil
        }
        self.init(
            clipboard: config.systemType == .mac ? .guestApp : (config.clipboardSharingEnabled ? .enabled : .disabled),
            folders: folders.count, writableFolders: folders.filter { !$0.isReadOnly }.count,
            tunnels: tunnels.filter(\.isEnabled).count, configuredUSB: config.hardware.usbDevices.count,
            attachedUSB: attached, microphone: config.hardware.soundDevices.contains(where: \.enableInput)
        )
    }
}

struct AutomationApprovalSheet: View {
    let name: String
    let access: VMAccess
    let sharing: AutomationSharingSummary
    let allow: (_ dontShowAgain: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var dontShowAgain = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AutomationSharingRows(sharing: sharing)
                } header: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: name)
                            .font(.title3.bold())
                            .foregroundStyle(.primary)
                        Group {
                            if access == .control {
                                Text("Any process running as you can view this VM’s screen and control its keyboard and pointer. This includes access to files, accounts and services available to the guest.", bundle: #bundle)
                            } else {
                                Text("Any process running as you can view this VM’s screen, including any private information it displays.", bundle: #bundle)
                            }
                        }
                        .font(.body)
                        .fontWeight(.regular)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } footer: {
                    Text("Sharing can change later. Service tunnel review rules still apply.", bundle: #bundle)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    Toggle(isOn: $dontShowAgain) {
                        Text("Don’t show again", bundle: #bundle)
                        Text("Applies to View and Control for every VM on this Mac.", bundle: #bundle)
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Allow Automation?", bundle: #bundle))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Text("Cancel", bundle: #bundle)
                    }
                    .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        allow(dontShowAgain)
                        dismiss()
                    } label: {
                        if access == .control {
                            Text("Allow Control", bundle: #bundle)
                        } else {
                            Text("Allow Viewing", bundle: #bundle)
                        }
                    }
                }
            }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AutomationSharingRows: View {
    let sharing: AutomationSharingSummary

    var body: some View {
        LabeledContent {
            switch sharing.clipboard {
            case .guestApp:
                Text("Can sync with this Mac and other guests", bundle: #bundle)
                    .help(Text("VirtualBuddyGuest can share clipboard contents between the host and virtual machines.", bundle: #bundle))
            case .enabled: Text("Enabled", bundle: #bundle)
            case .disabled: Text("Off", bundle: #bundle)
            }
        } label: {
            Label("Clipboard", systemImage: "clipboard")
        }

        LabeledContent {
            Text("\(sharing.folders) enabled · \(sharing.writableFolders) writable", bundle: #bundle)
        } label: {
            Label("Shared Folders", systemImage: "folder")
        }

        LabeledContent {
            Text("\(sharing.tunnels) enabled", bundle: #bundle)
        } label: {
            Label("Service Tunnels", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
        }

        LabeledContent {
            if let attached = sharing.attachedUSB {
                Text("\(sharing.configuredUSB) configured · \(attached) attached", bundle: #bundle)
            } else {
                Text("\(sharing.configuredUSB) configured", bundle: #bundle)
            }
        } label: {
            Label("USB Devices", systemImage: "cable.connector")
        }

        if sharing.microphone {
            LabeledContent {
                Text("Input configured", bundle: #bundle)
            } label: {
                Label("Microphone", systemImage: "mic")
            }
        }
    }
}

#if DEBUG
#Preview("Allow Control") {
    AutomationApprovalSheet(name: "macOS 27", access: .control, sharing: .init(
        clipboard: .guestApp, folders: 1, writableFolders: 1, tunnels: 3, configuredUSB: 2,
        attachedUSB: nil, microphone: false
    )) { _ in }
}

#Preview("Allow Viewing") {
    AutomationApprovalSheet(name: "Linux Development", access: .view, sharing: .init(
        clipboard: .enabled, folders: 2, writableFolders: 0, tunnels: 0, configuredUSB: 1,
        attachedUSB: 1, microphone: true
    )) { _ in }
}
#endif
