import SwiftUI
import VirtualCore

/// A virtual machine as it's shown in the sheets about identifier conflicts.
struct IdentifierConflictMachine: Identifiable {
    var id: VBVirtualMachine.ID { vm.id }
    var vm: VBVirtualMachine
    /// Where the virtual machine is stored, which is what tells apart copies that have the same name.
    var location: String
}

/// Explains that virtual machines in the library can't be told apart and asks which one should get a new identifier.
struct ResolveIdentifierConflictSheet: View {
    /// The virtual machines that have the same identifier.
    var machines: [IdentifierConflictMachine]
    /// Finishes with the virtual machine that gets a new identifier, or `nil` if the user cancelled.
    var onFinish: (VBVirtualMachine?) -> Void

    @State private var selection: VBVirtualMachine.ID

    /// - Parameter initialSelection: The virtual machine the user asked to fix the conflict from.
    init(machines: [IdentifierConflictMachine], initialSelection: VBVirtualMachine.ID, onFinish: @escaping (VBVirtualMachine?) -> Void) {
        self.machines = machines
        self.onFinish = onFinish
        self._selection = State(initialValue: initialSelection)
    }

    private var keepsUsingOthers: String {
        machines.count == 2
            ? "Xcode schemes and scripts you’ve already set up keep using the other one."
            : "Xcode schemes and scripts you’ve already set up keep using the others."
    }

    var body: some View {
        IdentifierConflictSheetLayout(
            symbol: "exclamationmark.triangle.fill",
            title: "Can’t Tell These Apart",
            subtitle: "\(machines.count == 2 ? "Both" : "These") virtual machines have the same identifier.",
            confirmTitle: "Give New Identifier",
            onCancel: { onFinish(nil) },
            onConfirm: { onFinish(machines.first { $0.id == selection }?.vm) }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose which one gets a new identifier:")
                    .font(.headline)

                ForEach(machines) { machine in
                    IdentifierConflictMachineCard(machine: machine, accessory: .selection(isSelected: machine.id == selection)) {
                        selection = machine.id
                    }
                }

                Text(keepsUsingOthers)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("VirtualBuddy tells virtual machines apart by an internal identifier, and a copy made in Finder keeps the one from its original. Until each has its own, features like Xcode debugging and vbctl can’t tell which one you mean. Nothing inside the virtual machine changes.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Asks whether a virtual machine opened from outside the library can get a new identifier,
/// which it needs in order to be told apart from the ones in the library.
struct AddCopyIdentifierConflictSheet: View {
    /// The virtual machine that's being opened.
    var copy: IdentifierConflictMachine
    /// The virtual machines in the library that have the same identifier.
    var existing: [IdentifierConflictMachine]
    /// Finishes with whether the user agreed.
    var onFinish: (Bool?) -> Void

    var body: some View {
        IdentifierConflictSheetLayout(
            symbol: "plus.square.on.square",
            title: "Add as a Separate Virtual Machine?",
            subtitle: "It has the same identifier as one that’s already in your library.",
            confirmTitle: "Add and Open",
            onCancel: { onFinish(false) },
            onConfirm: { onFinish(true) }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                IdentifierConflictMachineCard(machine: copy, accessory: .tag("Gets New Identifier"))

                ForEach(existing) { machine in
                    IdentifierConflictMachineCard(machine: machine, accessory: .none)
                }
            }

            Text("VirtualBuddy tells virtual machines apart by an internal identifier, and a copy made in Finder keeps the one from its original. Giving this one a new identifier lets you use both. Nothing inside the virtual machine changes.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Components

private struct IdentifierConflictSheetLayout<Content: View>: View {
    var symbol: String
    var title: String
    var subtitle: String
    var confirmTitle: String
    var onCancel: () -> Void
    var onConfirm: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: 2)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 14))

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title2.weight(.semibold))

                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            content

            Divider()

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .airGlassButtonStyle()

                Spacer()

                Button(confirmTitle, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .airGlassButtonStyle(prominent: true)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 460)
    }
}

private struct IdentifierConflictMachineCard: View {
    enum Accessory {
        case none
        /// Says what happens to the virtual machine.
        case tag(String)
        /// The virtual machine is one of the options the user picks from.
        case selection(isSelected: Bool)
    }

    var machine: IdentifierConflictMachine
    var accessory: Accessory
    var action: (() -> Void)?

    @State private var isHovering = false

    private var isSelected: Bool {
        if case .selection(true) = accessory { true } else { false }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    var body: some View {
        if let action {
            Button(action: action) { card }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .onHover { isHovering = $0 }
        } else {
            card
                .accessibilityElement(children: .combine)
        }
    }

    private var card: some View {
        HStack(alignment: .center, spacing: 12) {
            VMArtworkView(virtualMachine: machine.vm, alwaysUseBlurHash: true, iconSize: 18)
                .aspectRatio(contentMode: .fill)
                .frame(width: 64, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(machine.vm.name)
                    .font(.headline)
                    .lineLimit(1)

                Text(machine.location)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            switch accessory {
            case .none:
                EmptyView()
            case .tag(let title):
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
            case .selection(let isSelected):
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Color.primary.opacity(isHovering && !isSelected ? 0.09 : 0.05)))
        .overlay(shape.strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12), lineWidth: isSelected ? 1.5 : 1))
        .contentShape(shape)
    }
}

#if DEBUG
#Preview("Resolve") {
    ResolveIdentifierConflictSheet(
        machines: [
            IdentifierConflictMachine(vm: .preview, location: "In your library"),
            IdentifierConflictMachine(vm: .previewLinux, location: "/Volumes/Rambo/StandaloneVMTest"),
        ],
        initialSelection: VBVirtualMachine.previewLinux.id
    ) { _ in }
}

#Preview("Add Copy") {
    AddCopyIdentifierConflictSheet(
        copy: IdentifierConflictMachine(vm: .preview, location: "/Volumes/Rambo/StandaloneVMTest"),
        existing: [IdentifierConflictMachine(vm: .preview, location: "In your library")]
    ) { _ in }
}
#endif
