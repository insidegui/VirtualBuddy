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
        let sharesClipboard = controller?.clipboardSharingEnabled ?? vm.clipboardSharingEnabled
        let folders = config.sharedFolders.filter(\.isEnabled)
        let tunnels = (controller?.virtualMachineModel ?? vm).serviceTunnelSettings.reviewValue ?? []
        let attached: Int?
        if #available(macOS 27, *), let usb = controller?.usbDeviceController {
            attached = usb.devices.filter(\.isAttached).count
        } else {
            attached = nil
        }
        self.init(
            clipboard: sharesClipboard ? (config.systemType == .mac ? .guestApp : .enabled) : .disabled,
            folders: folders.count, writableFolders: folders.filter { !$0.isReadOnly }.count,
            tunnels: tunnels.filter(\.isEnabled).count, configuredUSB: config.hardware.usbDevices.count,
            attachedUSB: attached, microphone: config.hardware.soundDevices.contains(where: \.enableInput)
        )
    }
}

struct AutomationApprovalSheet: View {
    struct Machine: Identifiable {
        let id: VBVirtualMachine.ID
        let name: String
        let sharing: AutomationSharingSummary
    }

    enum Scope {
        case machine(name: String, sharing: AutomationSharingSummary)
        case library([Machine])
        case newMachines
    }

    let scope: Scope
    let access: VMAccess
    let allow: (_ dontShowAgain: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var dontShowAgain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            switch scope {
            case .machine(_, let sharing):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Shared with this virtual machine", bundle: #bundle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    AutomationSharingList(sharing: sharing)
                    sharingNote
                }
            case .library(let machines):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Review sharing settings before granting access.", bundle: #bundle)
                    ScrollViewReader { proxy in
                        SettingsItemList(maximumHeight: 240) {
                            ForEach(machines) { machine in
                                AutomationSharingRow(machine: machine) { proxy.scrollTo(machine.id) }
                            }
                        }
                    }
                    sharingNote
                }
            case .newMachines:
                SettingsCaption("This applies only to virtual machines you create or duplicate from now on.")
            }

            footer
        }
        .padding(20)
        .frame(width: 510)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sharingNote: some View {
        Text("Sharing settings may change later. Tunnel review rules still apply.", bundle: #bundle)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var title: Text {
        switch scope {
        case .machine(let name, _): Text("Allow automation of “\(name)”?", bundle: #bundle)
        case .library: Text("Change access for all virtual machines?", bundle: #bundle)
        case .newMachines: Text("Allow automation for new virtual machines?", bundle: #bundle)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(.tint)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                title
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Group {
                    switch (scope, access) {
                    case (.machine, .control):
                        Text("Agents and scripts can control this virtual machine and record its screen. They can use its files, accounts, and services.", bundle: #bundle)
                    case (.machine, _):
                        Text("Agents and scripts can view and record this virtual machine’s screen.", bundle: #bundle)
                    case (_, .control):
                        Text("Agents and scripts can control these virtual machines and record their screens. They can access files, accounts, and services.", bundle: #bundle)
                    case (.library, _):
                        Text("Agents and scripts can view and record screens. Virtual machines with Control will switch to View.", bundle: #bundle)
                    default:
                        Text("Agents and scripts can view and record the screens of new virtual machines and access files, accounts, and services.", bundle: #bundle)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $dontShowAgain) {
                Text("Don’t show again", bundle: #bundle)
            }
            .toggleStyle(.checkbox)

            Spacer(minLength: 16)

            Button(role: .cancel) { dismiss() } label: {
                Text("Cancel", bundle: #bundle)
            }
            .keyboardShortcut(.cancelAction)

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
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }
}

private struct AutomationSharingRow: View {
    let machine: AutomationApprovalSheet.Machine
    let reveal: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                    expanded.toggle()
                    if expanded { reveal() }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.forward")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? (layoutDirection == .rightToLeft ? -90 : 90) : 0))
                        .accessibilityHidden(true)
                    Text(verbatim: machine.name)
                        .settingsListItemTitle()
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(machine.name)
                    Spacer(minLength: 8)
                    AutomationSharingIcons(sharing: machine.sharing)
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed", bundle: #bundle))

            if expanded {
                // Give the self-sizing sheet one target height, even while the details fade in.
                AutomationSharingList(sharing: machine.sharing)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }
}

private struct AutomationSharingIcons: View {
    let sharing: AutomationSharingSummary

    var body: some View {
        HStack(spacing: 12) {
            if sharing.clipboard != .disabled {
                indicator("clipboard", label: sharing.clipboard == .guestApp
                          ? Text("Clipboard via VirtualBuddyGuest", bundle: #bundle)
                          : Text("Clipboard", bundle: #bundle))
                    .imageScale(.small)
            }
            if sharing.folders > 0 {
                indicator("folder", count: sharing.folders,
                          label: Text("Shared folders (\(sharing.folders)), writable (\(sharing.writableFolders))", bundle: #bundle))
            }
            if sharing.tunnels > 0 {
                indicator("point.bottomleft.forward.to.point.topright.scurvepath", count: sharing.tunnels,
                          label: Text("Service tunnels (\(sharing.tunnels))", bundle: #bundle))
            }
            if sharing.configuredUSB > 0 {
                indicator("cable.connector", count: sharing.configuredUSB,
                          label: Text("Configured USB devices (\(sharing.configuredUSB))", bundle: #bundle))
            }
            if sharing.microphone {
                indicator("mic", label: Text("Microphone", bundle: #bundle))
            }
            if sharing.clipboard == .disabled && sharing.folders == 0 && sharing.tunnels == 0 &&
                sharing.configuredUSB == 0 && !sharing.microphone {
                Text("No sharing", bundle: #bundle)
                    .font(.callout)
            }
        }
        .foregroundStyle(.secondary)
    }

    private func indicator(_ symbol: String, count: Int? = nil, label: Text) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if let count {
                Text(count, format: .number).font(.callout.monospacedDigit())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct AutomationSharingList: View {
    let sharing: AutomationSharingSummary

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
            row("Clipboard", systemImage: "clipboard") {
                switch sharing.clipboard {
                case .guestApp:
                    Text("Via guest app", bundle: #bundle)
                        .help(Text("VirtualBuddyGuest can share the Clipboard with this Mac and other guests.", bundle: #bundle))
                case .enabled: Text("On", bundle: #bundle)
                case .disabled: Text("Off", bundle: #bundle)
                }
            }

            separator

            row("Shared Folders", systemImage: "folder") {
                if sharing.folders == 0 {
                    Text("None", bundle: #bundle)
                } else if sharing.writableFolders == 0 {
                    Text("\(sharing.folders) read-only", bundle: #bundle)
                } else if sharing.writableFolders == sharing.folders {
                    Text("\(sharing.folders) writable", bundle: #bundle)
                } else {
                    Text("\(sharing.folders), \(sharing.writableFolders) writable", bundle: #bundle)
                }
            }

            separator

            row("Service Tunnels", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath") {
                if sharing.tunnels == 0 {
                    Text("None", bundle: #bundle)
                } else {
                    Text(sharing.tunnels, format: .number)
                }
            }

            separator

            row("USB Devices", systemImage: "cable.connector") {
                if sharing.configuredUSB == 0 {
                    Text("None", bundle: #bundle)
                } else if let attached = sharing.attachedUSB, attached > 0 {
                    if attached == sharing.configuredUSB {
                        Text("\(attached) attached", bundle: #bundle)
                    } else {
                        Text("\(sharing.configuredUSB), \(attached) attached", bundle: #bundle)
                    }
                } else {
                    Text(sharing.configuredUSB, format: .number)
                }
            }

            if sharing.microphone {
                separator

                row("Microphone", systemImage: "mic") {
                    Text("On", bundle: #bundle)
                }
            }
        }
        .padding(.horizontal, 12)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.separator)
        }
    }

    private var separator: some View {
        Divider().gridCellUnsizedAxes(.horizontal)
    }

    private func row(_ title: LocalizedStringKey, systemImage: String, @ViewBuilder value: () -> some View) -> some View {
        GridRow {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title, bundle: #bundle)
            value()
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .gridColumnAlignment(.trailing)
        }
        .padding(.vertical, 7)
    }
}

#if DEBUG
#Preview("Allow Control") {
    AutomationApprovalSheet(scope: .machine(name: "macOS 27", sharing: .init(
        clipboard: .guestApp, folders: 1, writableFolders: 1, tunnels: 3, configuredUSB: 2,
        attachedUSB: nil, microphone: false
    )), access: .control) { _ in }
}

#Preview("Allow Viewing") {
    AutomationApprovalSheet(scope: .machine(name: "Linux Development", sharing: .init(
        clipboard: .enabled, folders: 2, writableFolders: 0, tunnels: 0, configuredUSB: 1,
        attachedUSB: 1, microphone: true
    )), access: .view) { _ in }
}

#Preview("Allow All") {
    let machines: [AutomationApprovalSheet.Machine] = [
        .init(id: "mac", name: "macOS 27", sharing: .init(
            clipboard: .guestApp, folders: 1, writableFolders: 1, tunnels: 3, configuredUSB: 2,
            attachedUSB: 1, microphone: true
        )),
        .init(id: "linux", name: "Linux Development", sharing: .init(
            clipboard: .enabled, folders: 2, writableFolders: 0, tunnels: 0, configuredUSB: 0,
            attachedUSB: nil, microphone: false
        )),
        .init(id: "isolated", name: "Isolated", sharing: .init(
            clipboard: .disabled, folders: 0, writableFolders: 0, tunnels: 0, configuredUSB: 0,
            attachedUSB: nil, microphone: false
        ))
    ]
    AutomationApprovalSheet(scope: .library(machines), access: .control) { _ in }
}

#Preview("New Virtual Machines") {
    AutomationApprovalSheet(scope: .newMachines, access: .view) { _ in }
}
#endif
