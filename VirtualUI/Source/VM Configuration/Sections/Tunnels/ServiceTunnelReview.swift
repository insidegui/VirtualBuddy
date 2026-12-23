import SwiftUI
import VirtualWormhole

/// Describes a service tunnel in full, for the moment the host user decides whether to allow it.
///
/// Nothing is shortened here, unlike in ``ServiceTunnelListItem``: the user approves a tunnel by reading
/// its endpoints, so every character of them has to be on screen.
struct ServiceTunnelDetail: View {
    let tunnel: ServiceTunnel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            endpoint(tunnel.destination, title: "Service on \(tunnel.destinationSideName)")

            endpoint(tunnel.listener, title: "Reachable from \(tunnel.listenerSideName) at")

            if !tunnel.isEnabled {
                Text("This tunnel is turned off.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if tunnel.listener.hasCharactersOutsideASCII || tunnel.destination.hasCharactersOutsideASCII {
                Text("Some characters in this path may look like others. Review the path before approving.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func endpoint(_ endpoint: TunnelEndpoint, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(verbatim: endpoint.address)
                .monospacedDigit()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension ServiceTunnel {
    /// What allowing the tunnel lets the other side do, in terms of the side that's exposed by it.
    var consequence: String {
        if listensOnHost {
            "Connections to \(listener.address) on this Mac go to the virtual machine."
        } else {
            "The virtual machine can access this service on your Mac. The service treats these connections as local."
        }
    }
}

/// Asks the host user to confirm a tunnel requested by the guest before it's approved.
///
/// The sheet is given a copy of the request as it was when the user chose to review it, and approves that copy.
/// What the guest is requesting can change at any time, so approving whatever is currently requested
/// would let the guest replace the tunnel after the user has read it.
struct ServiceTunnelApprovalSheet: View {
    let request: ServiceTunnel
    let allow: (ServiceTunnel) -> Void

    /// Something on this Mac already has the address the tunnel would listen on. A request for such an address
    /// stands out, since apps on this Mac expecting that service are the ones that would reach the virtual machine instead.
    @State private var listenerIsOccupied = false

    @Environment(\.dismiss)
    private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ServiceTunnelDetail(tunnel: request)
                } header: {
                    Text("VirtualBuddyGuest is requesting a service tunnel.")
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    Text(request.consequence)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if listenerIsOccupied {
                        Label("Another process on this Mac is using \(request.listener.address). The tunnel can’t start until the address is free.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Allow this service tunnel?")
            .task {
                guard request.listensOnHost else { return }
                listenerIsOccupied = await request.listener.isOccupied()
            }
            .toolbar {
                /// Declining is the default action, so that pressing Return can't approve a tunnel.
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Allow") {
                        allow(request)
                        dismiss()
                    }
                }
            }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
#Preview("Approval — Host Service") {
    ServiceTunnelApprovalSheet(request: .previewDatabase) { _ in }
}

#Preview("Approval — Long Unix Paths") {
    ServiceTunnelApprovalSheet(request: .previewLongUnixSocket) { _ in }
}

#Preview("Approval — Lookalike Path") {
    ServiceTunnelApprovalSheet(request: .previewLookalikeSocket) { _ in }
}
#endif
