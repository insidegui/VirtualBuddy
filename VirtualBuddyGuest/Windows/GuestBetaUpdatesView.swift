import SwiftUI
import VirtualCore
import VirtualWormhole
import OSLog

private struct BetaGuest {
    let version: SoftwareVersion
    let build: String?
    let isVirtual: Bool

    init() {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        self.init(
            version: SoftwareVersion(major: os.majorVersion, minor: os.minorVersion, patch: os.patchVersion),
            build: Self.value("kern.osversion"),
            isVirtual: Self.value("hw.model")?.hasPrefix("VirtualMac") == true
        )
    }

    init(version: SoftwareVersion, build: String?, isVirtual: Bool) {
        self.version = version
        self.build = build
        self.isVirtual = isVirtual
    }

    private static func value(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, (1...4096).contains(size) else { return nil }
        var data = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &data, &size, nil, 0) == 0 else { return nil }
        return String(cString: data)
    }

    var hasUpdateSettings: Bool {
        let domain = "com.apple.MobileAsset" as CFString
        return ["MobileAssetAssetAudience", "MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate"].contains {
            CFPreferencesAppValueIsForced($0 as CFString, domain) ||
            CFPreferencesCopyAppValue($0 as CFString, domain) != nil
        }
    }
}

public struct GuestBetaUpdatesView: View {
    private let session: GuestHostSession?
    private let guest: BetaGuest
    private let logger = Logger(subsystem: "codes.rambo.VirtualBuddyGuest", category: "BetaUpdates")
    private let softwareUpdate = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"

    @AppStorage("BetaUpdates.lastReviewed") private var lastReviewed: Data?
    @AppStorage("BetaUpdates.lastCatalog") private var lastCatalog: Data?
    @State private var catalog: BetaProfileCatalog?
    @State private var pending: BetaProfile?
    @State private var message: String?
    @State private var error: String?
    @State private var showRemoval = false
    @State private var working = false
    @State private var operation: Task<Void, Never>?

    public init(session: GuestHostSession) {
        self.init(session: session, guest: BetaGuest())
    }

    private init(session: GuestHostSession?, guest: BetaGuest, catalog: BetaProfileCatalog? = nil) {
        self.session = session
        self.guest = guest
        _catalog = State(initialValue: catalog)
    }

    private var previous: BetaProfile? {
        guard let lastReviewed else { return nil }
        return try? JSONDecoder().decode(BetaProfile.self, from: lastReviewed)
    }

    private var choices: [BetaProfile] {
        catalog?.matches(version: guest.version, build: guest.build) ?? []
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "gear.badge")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("macOS \(guest.version.shortDescription)").font(.title2.bold())
                    if let build = guest.build { Text("Build \(build)").foregroundStyle(.secondary) }
                }

                Spacer()

                Button("Open Software Update") {
                    openSettings()
                }
            }
            .padding(20)
            Divider()
            Form {
                Section {
                    if !guest.isVirtual {
                        Text("Beta profiles are only available in a virtual machine.")
                    } else if let session, session.betaProfileSession == nil {
                        Text(session.isConnected ? "Update VirtualBuddy on the host to get beta profiles." : "Connect to VirtualBuddy to get beta profiles.")
                    } else if choices.isEmpty, !working, error == nil {
                        Text("No beta profiles are available for this build.")
                    }
                    ForEach(choices) { rule in
                        LabeledContent {
                            Button("Review Profile…") { pending = rule }
                                .disabled(working)
                        } label: {
                            Text(rule.targetMajor > guest.version.major ? "Upgrade to \(rule.name)" : rule.name)
                            if let previous, message == nil {
                                if previous.sha384 == rule.sha384 {
                                    Text("You’ve reviewed this profile. If you installed it, open Software Update.")
                                } else if previous.targetMajor == rule.targetMajor {
                                    Text("A different profile is available for this beta.")
                                }
                            }
                        }
                    }
                    if let message {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message)
                            deviceManagementButton
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                } header: {
                    HStack {
                        Text("Beta Profiles")
                        Spacer()
                        if working { ProgressView().controlSize(.small) }
                        Button("Refresh Profiles", systemImage: "arrow.clockwise") { load(refresh: true) }
                            .labelStyle(.iconOnly)
                            .help("Refresh Profiles")
                            .disabled(working || !guest.isVirtual || session?.betaProfileSession == nil)
                    }
                } footer: {
                    Text("Apple determines which updates are available for this build of macOS.")
                }

                if let previous {
                    Section {
                        LabeledContent("Last reviewed", value: previous.name)
                        if let catalog, !catalog.profiles.contains(where: { $0.sha384 == previous.sha384 }) {
                            Text("This profile is no longer offered. Remove it if it’s installed.")
                        }
                        Button("Forget Choice") { lastReviewed = nil }
                            .help("Forget this choice and leave any installed profile in place.")
                    }
                }

                Section {
                    Text("In System Settings > General > Device Management, select “\(BetaProfileSettings.name)” and remove it.")
                        .fixedSize(horizontal: false, vertical: true)
                    deviceManagementButton
                } header: {
                    Text("How to Remove the Profile")
                }
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 530, idealWidth: 560, minHeight: 430, idealHeight: 500)
        .onChange(of: session?.betaProfileSession, initial: true) { _, _ in load(refresh: false) }
        .onDisappear { operation?.cancel() }
        .alert("Review \(pending?.name ?? "Beta") Profile?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { rule in
            Button("Continue") { review(rule) }
                .disabled(session == nil)
            Button("Cancel", role: .cancel) {}
        } message: { rule in
            Text(reviewMessage(rule))
        }
    }

    private func reviewMessage(_ rule: BetaProfile) -> String {
        var text = "The host Mac will request this profile without sending your Apple Account or virtual machine details to the catalog. Before installing it, check that System Settings shows this signer.\n\n\(BetaProfileSignature.publisher)\n\nThe profile changes update checks for everyone who uses this virtual machine. You can remove it in Device Management."
        if guest.hasUpdateSettings || previous.map({ $0.sha384 != rule.sha384 }) == true {
            text += "\n\nCheck for conflicting profiles or manual update settings first. Installing this profile may replace an earlier VirtualBuddy profile."
        }
        return text
    }

    private func openSettings() {
        let url = URL(string: softwareUpdate)!
        if !NSWorkspace.shared.open(url) { error = "Open Software Update in System Settings." }
    }

    private var deviceManagementButton: some View {
        Button("Open Device Management") {
            let url = URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")!
            if !NSWorkspace.shared.open(url) { error = "In System Settings, click General, then click Device Management." }
        }
        .buttonStyle(.link)
    }

    private func load(refresh: Bool) {
        guard let session else { return }
        operation?.cancel()
        pending = nil
        catalog = nil
        working = false
        error = nil
        message = nil
        guard guest.isVirtual, let token = session.betaProfileSession else { return }
        perform(token) {
            let bytes = try await session.fetchBetaProfile(.catalog(refresh: refresh), session: token)
            let next = try BetaProfileCatalog.verified(bytes, replacing: lastCatalog)
            lastCatalog = bytes
            catalog = next
            logger.info("Verified beta catalog revision \(next.revision) with \(choices.count) matching profiles.")
        }
    }

    private func review(_ rule: BetaProfile) {
        guard let session, let token = session.betaProfileSession, let catalog, choices.contains(rule), !working else { return }
        perform(token) {
            let bytes = try await session.fetchBetaProfile(.profile(id: rule.id, revision: catalog.revision, sha384: rule.sha384), session: token)
            let current = BetaGuest()
            guard current.isVirtual, let lastCatalog,
                  try BetaProfileCatalog.verified(lastCatalog) == catalog,
                  catalog.matches(version: current.version, build: current.build).contains(rule) else {
                throw BetaProfileError.stale
            }
            try rule.verify(bytes)
            try Task.checkCancellation()
            guard session.betaProfileSession == token else { throw BetaProfileError.stale }
            try Self.openProfile(bytes)
            lastReviewed = try JSONEncoder().encode(rule)
            message = "In Device Management, double-click “\(BetaProfileSettings.name)” to review and install it. Then open Software Update."
            logger.info("Opened verified beta profile \(rule.sha384, privacy: .public) for review.")
        }
    }

    private func perform(_ token: UUID, action: @escaping @MainActor () async throws -> Void) {
        working = true
        error = nil
        message = nil
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { working = false } }
            do {
                try await action()
            } catch {
                guard !Task.isCancelled, session?.betaProfileSession == token else { return }
                self.error = error.localizedDescription
                logger.error("Beta profiles: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func openProfile(_ data: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = directory.appending(path: "VirtualBuddy Beta Updates.mobileconfig")
        do {
            try data.write(to: url, options: .withoutOverwriting)
            guard NSWorkspace.shared.open(url) else { throw BetaProfileError.invalid("macOS couldn’t open the beta profile.") }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        // Launch Services returns before System Settings has copied the profile.
        Task {
            try? await Task.sleep(for: .seconds(600))
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

#if DEBUG
extension GuestBetaUpdatesView {
    fileprivate static func preview(
        isVirtual: Bool = true,
        session: GuestHostSession? = nil,
        catalog: BetaProfileCatalog? = nil
    ) -> some View {
        GuestBetaUpdatesView(
            session: session,
            guest: BetaGuest(version: SoftwareVersion(major: 26, minor: 5), build: "25F71", isVirtual: isVirtual),
            catalog: catalog
        )
        .defaultAppStorage(UserDefaults(suiteName: "codes.rambo.VirtualBuddyGuest.BetaUpdatesPreview")!)
        .frame(width: 560, height: 500)
    }
}

#Preview("Available Profiles") {
    let source = BetaProfile.Source(min: SoftwareVersion(major: 26), maxExclusive: SoftwareVersion(major: 27))
    let profiles = [26, 27].map { major in
        BetaProfile(
            id: "macos-\(major)-developer-beta",
            targetMajor: major,
            channel: "devbeta",
            source: source,
            signedProfile: Data([UInt8(major)])
        )
    }
    GuestBetaUpdatesView.preview(catalog: BetaProfileCatalog(revision: 1, profiles: profiles, expiresAt: nil))
}

#Preview("Host Disconnected") {
    GuestBetaUpdatesView.preview(session: GuestHostSession())
}

#Preview("Outside a Virtual Machine") {
    GuestBetaUpdatesView.preview(isVirtual: false)
}
#endif
