import SwiftUI
import VirtualCore

struct TakeOverVMButton: View {
    @EnvironmentObject private var library: VMLibraryController
    let vm: VBVirtualMachine

    var body: some View {
        Button {
            Task {
                do { try await library.reservations.takeOver(vm) }
                catch { NSApp.presentError(error) }
            }
        } label: {
            Label("Take Over", systemImage: "lock.open")
        }
        .help("End the automation reservation and keep this virtual machine.")
    }
}
