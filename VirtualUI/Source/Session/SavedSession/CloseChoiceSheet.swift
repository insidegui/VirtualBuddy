import SwiftUI
import VirtualCore

/// Introduces saving the state of a virtual machine and asks what closing it should do.
struct CloseChoiceSheet: View {
    struct Result {
        var choice: SessionCloseChoice
        var makeDefault: Bool
    }

    /// The virtual machines this applies to. A single name when closing a window, several when quitting.
    var machines: [String]
    var isQuitting: Bool
    var onFinish: (Result?) -> Void

    @State private var selection = SessionCloseChoice.saveState
    @State private var makeDefault = false

    private var subtitle: String {
        if isQuitting {
            if machines.count == 1, let name = machines.first {
                return "“\(name)” is running."
            }
            return "\(machines.count) virtual machines are running."
        } else {
            return "“\(machines.first ?? "")” is running."
        }
    }

    private var confirmTitle: String {
        selection == .saveState ? "Save State" : "Shut Down"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Header(subtitle: Text(subtitle))

            VStack(spacing: 10) {
                ChoiceCard(
                    symbol: "tray.and.arrow.down.fill",
                    title: "Save State",
                    badge: "Recommended",
                    detail: "Resume your session later, including any unsaved work.",
                    isSelected: selection == .saveState
                ) {
                    selection = .saveState
                }

                ChoiceCard(
                    symbol: "power",
                    title: "Shut Down",
                    badge: nil,
                    detail: "Shut down the guest without saving the session.",
                    isSelected: selection == .shutDown
                ) {
                    selection = .shutDown
                }
            }

            Toggle(isOn: $makeDefault) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set as default")
                    Text("You can change this in General settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("VirtualBuddy saves the session on this Mac. It doesn’t save network connections or the contents of shared folders. A macOS or VirtualBuddy update may prevent you from resuming. To keep a copy of the session, duplicate the virtual machine before you resume.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Button("Cancel") {
                    onFinish(nil)
                }
                .keyboardShortcut(.cancelAction)
                .airGlassButtonStyle()

                Spacer()

                Button(confirmTitle) {
                    onFinish(Result(choice: selection, makeDefault: makeDefault))
                }
                .keyboardShortcut(.defaultAction)
                .airGlassButtonStyle(prominent: true)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 460)
    }

    private struct Header: View {
        var subtitle: Text

        var body: some View {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: 2)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 14))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Save or shut down?")
                        .font(.title2.weight(.semibold))

                    subtitle
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct ChoiceCard: View {
    var symbol: String
    var title: String
    var badge: String?
    var detail: String
    var isSelected: Bool
    var action: () -> Void

    @State private var isHovering = false

    var tint: Color { isSelected ? .accentColor : .secondary }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.headline)

                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isHovering && !isSelected ? 0.09 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12), lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovering = $0 }
    }
}

#if DEBUG
#Preview("Close") {
    CloseChoiceSheet(machines: ["macOS 27 Hackable"], isQuitting: false) { _ in }
}

#Preview("Quit") {
    CloseChoiceSheet(machines: ["macOS 27 Hackable", "Sequoia Test"], isQuitting: true) { _ in }
}
#endif
