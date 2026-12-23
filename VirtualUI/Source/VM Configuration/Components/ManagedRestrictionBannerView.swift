import SwiftUI

struct ManagedRestrictionBannerView: View {
    var title: LocalizedStringResource

    @State private var isShowingHelp = false

    var body: some View {
        Button {
            isShowingHelp.toggle()
        } label: {
            Label(title, systemImage: "lock.shield")
                .font(.headline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .airGlassEffect(.regular.tint(.purple), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .alert("Managed Preferences", isPresented: $isShowingHelp) {
            Button("OK") { isShowingHelp = false }
        } message: {
            Text("For more information about this restriction, contact your system administrator.")
        }
    }
}

#if DEBUG
#Preview {
    ManagedRestrictionBannerView(title: "Your organization has turned off USB passthrough.")
        .frame(width: 400, height: 400)
        .padding()
}
#endif
