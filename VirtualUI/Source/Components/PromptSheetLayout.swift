import SwiftUI

/// The layout of sheets that explain something and ask the user to go ahead with it: a symbol next to a title, what there is to say, and the buttons.
struct PromptSheetLayout<Content: View>: View {
    var symbol: String
    var title: String
    var subtitle: String
    var confirmTitle: String
    var isConfirmDisabled = false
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
                    .disabled(isConfirmDisabled)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 460)
    }
}
