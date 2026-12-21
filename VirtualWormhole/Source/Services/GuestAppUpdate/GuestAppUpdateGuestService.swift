import Foundation
import VMBridge

/// What the host offers to guests whose VirtualBuddyGuest app is out of date.
public struct GuestAppUpdateSource: Sendable {
    /// The build that the host can deliver.
    public let build: GuestAppBuild
    /// Provides a zip archive that has the app bundle at its root, creating it if needed.
    public let archive: @Sendable () async throws -> URL

    public init(build: GuestAppBuild, archive: @escaping @Sendable () async throws -> URL) {
        self.build = build
        self.archive = archive
    }
}

/// How the guest app replaces itself with a build that was delivered by the host.
public struct GuestAppUpdateInstaller: Sendable {
    /// Throw this only when the build itself failed validation. Other staging errors can be retried on reconnect.
    public struct Rejection: LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }

        public init(_ reason: String) { self.reason = reason }
    }

    /// Replaces the running app with an update that's been staged.
    ///
    /// This is called in the middle of the service's work, which the app waits for when it quits, so it must not wait for the app to quit.
    public typealias Apply = @MainActor @Sendable () throws -> Void

    /// The build of the app that's running.
    public let installedBuild: GuestAppBuild
    /// The version of macOS that the app is running on.
    public let systemVersion: OperatingSystemVersion
    /// Unpacks the archive delivered by the host and makes sure that it has the expected build,
    /// returning what applies the update once nothing would be interrupted by the app relaunching.
    public let stage: @Sendable (_ archive: URL, _ build: GuestAppBuild) async throws -> Apply

    public init(installedBuild: GuestAppBuild,
                systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                stage: @escaping @Sendable (_ archive: URL, _ build: GuestAppBuild) async throws -> Apply) {
        self.installedBuild = installedBuild
        self.systemVersion = systemVersion
        self.stage = stage
    }
}

struct GuestAppUpdateRequest: VMMessage {
    enum Action: Codable, Sendable {
        case query
        case download(cdHash: String, transfer: UUID)
        /// The guest couldn't download, stage, or launch the offered build.
        case failed(cdHash: String, reason: String)
    }
    let session: UUID
    let action: Action
}

enum GuestAppUpdateReply: VMMessage {
    case build(GuestAppBuild)
    case sent
    case acknowledged
    case failure(String)
}

/// Updates the VirtualBuddyGuest app over the connection to the host.
///
/// The guest disk image can't be relied on for this, because a virtual machine keeps the image it was started with for as long
/// as it's running, including when its session is saved and restored by a newer version of VirtualBuddy.
/// The guest asks for the host's build every time it connects, which covers every way a guest can end up with an outdated app.
@MainActor
final class GuestAppUpdateGuestService: GuestService {
    static let capability = "guestAppUpdate.v1"
    static let installationDisabled = "guestAppUpdate.disabled"
    /// The first hosts supporting updates can't decode a failure request.
    static let failureReporting = "guestAppUpdate.failure.v1"

    /// Creating the archive and transferring it can take a while on a busy host.
    static let downloadTimeout: Duration = .seconds(600)

    /// Set on the host to offer its build of the guest app.
    var source: GuestAppUpdateSource?
    /// Set on the guest to allow the app to be updated.
    var installer: GuestAppUpdateInstaller?
    /// Whether the guest app is doing something that relaunching it would interrupt.
    var isBusy: () -> Bool = { false }

    override var transferPurpose: TransferIdentity.Purpose? { .guestAppUpdate }

    private struct Incoming {
        let destination: URL
        var task: Task<Void, Error>?
    }
    private var incoming: [UUID: Incoming] = [:]
    private var check: Task<Void, Never>?

    /// An update that's waiting for the app to stop being busy. This outlives the connection, since the staged app remains valid without it.
    private var staged: (build: GuestAppBuild, apply: GuestAppUpdateInstaller.Apply)?
    /// Only builds explicitly rejected by the installer are skipped on subsequent connections.
    private var rejected = Set<String>()

    override func subscriptions() -> [Subscription] {
        guard isHost else { return [] }
        let requests = connection.requests(of: GuestAppUpdateRequest.self, reply: GuestAppUpdateReply.self)
        return [{ for await request in requests { await self.respond(request) } }]
    }

    override func activate(notifications: Set<String>) {
        guard !isHost, let installer, context.hostCapabilities.contains(Self.capability), let token = session else { return }
        /// A check that was interrupted by a disconnect may still be staging an update.
        let previous = check
        check = schedule {
            await previous?.value
            try self.requireSession(token)
            try await self.checkForUpdate(with: installer, session: token)
        }
    }

    override func invalidate() {
        super.invalidate()
        for entry in incoming.values { entry.task?.cancel() }
        incoming.removeAll()
    }

    override func receiveOffer(_ offer: GuestFileOffer, metadata: TransferIdentity) {
        guard !isHost, let entry = incoming[metadata.operation], entry.task == nil else {
            schedule { await offer.reject() }
            return
        }
        incoming[metadata.operation]?.task = Task { try await offer.receive(entry.destination) }
    }

    /// Applies the staged update, unless there isn't one or the app is busy.
    /// Called again whenever the app stops being busy.
    func applyStagedUpdateIfIdle() {
        guard let staged, !isBusy() else { return }
        logger.notice("Applying guest app update to build \(staged.build.version, privacy: .public)")
        /// An update is only applied once. If the app is somehow still running the next time it connects, the update is downloaded again.
        self.staged = nil
        do {
            try staged.apply()
        } catch {
            log(error)
            guard let token = session else { return }
            schedule { await self.reportFailure(for: staged.build, reason: error.localizedDescription, session: token) }
        }
    }

    // MARK: Guest

    private func checkForUpdate(with installer: GuestAppUpdateInstaller, session token: UUID) async throws {
        guard staged == nil else { return applyStagedUpdateIfIdle() }

        guard case .build(let offered) = try await request(.query, session: token, timeout: requestTimeout) else {
            throw GuestSessionError.invalidReply
        }

        guard offered.isUpdate(over: installer.installedBuild, on: installer.systemVersion) else { return }
        guard !rejected.contains(offered.cdHash) else {
            // Failure state belongs to the connection, but the validation decision survives it.
            await reportFailure(for: offered, reason: "Previously rejected during validation.", session: token)
            return
        }

        logger.notice("Host offers guest app build \(offered.version, privacy: .public), downloading")

        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualBuddyGuestUpdate-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: archive) }

        do {
            try await download(offered, to: archive, session: token)
            staged = (offered, try await installer.stage(archive, offered))
        } catch {
            try requireSession(token)
            if error is GuestAppUpdateInstaller.Rejection { rejected.insert(offered.cdHash) }
            await reportFailure(for: offered, reason: error.localizedDescription, session: token)
            throw error
        }

        applyStagedUpdateIfIdle()
    }

    private func reportFailure(for build: GuestAppBuild, reason: String, session token: UUID) async {
        guard session == token, !Task.isCancelled, context.hostCapabilities.contains(Self.failureReporting) else { return }
        _ = try? await request(.failed(cdHash: build.cdHash, reason: String(reason.prefix(512))), session: token, timeout: requestTimeout)
    }

    private func download(_ build: GuestAppBuild, to destination: URL, session token: UUID) async throws {
        let transfer = UUID()
        incoming[transfer] = Incoming(destination: destination)
        defer { incoming.removeValue(forKey: transfer)?.task?.cancel() }

        /// The host replies after the transfer has been completed, so the offer must have been received by then.
        guard case .sent = try await request(.download(cdHash: build.cdHash, transfer: transfer), session: token, timeout: Self.downloadTimeout),
              let task = incoming[transfer]?.task else { throw GuestSessionError.invalidReply }

        try await task.value
        try requireSession(token)
    }

    private func request(_ action: GuestAppUpdateRequest.Action, session token: UUID, timeout: Duration) async throws -> GuestAppUpdateReply {
        let reply = try await connection.request(GuestAppUpdateRequest(session: token, action: action), reply: GuestAppUpdateReply.self, timeout: timeout)
        try requireSession(token)
        if case .failure(let reason) = reply { throw GuestSessionError.remote(reason) }
        return reply
    }

    // MARK: Host

    private func respond(_ request: GuestRequest<GuestAppUpdateRequest, GuestAppUpdateReply>) {
        let message = request.payload
        guard isHost, message.session == session, let source, !Task.isCancelled else { return }
        schedule {
            do {
                let reply = try await self.perform(message, source: source)
                try self.requireSession(message.session)
                try await request.reply(reply)
            } catch {
                guard self.session == message.session, !Task.isCancelled else { return }
                if case .download(let hash, _) = message.action, hash == source.build.cdHash {
                    self.context.guestAppUpdateFailed = true
                }
                try? await request.reply(.failure(error.localizedDescription))
                throw error
            }
        }
    }

    private func perform(_ request: GuestAppUpdateRequest, source: GuestAppUpdateSource) async throws -> GuestAppUpdateReply {
        switch request.action {
        case .query:
            return .build(source.build)
        case .download(let cdHash, let transfer):
            guard cdHash == source.build.cdHash else { throw GuestSessionError.remote("This build of the guest app is no longer available.") }
            let archive = try await source.archive()
            try requireSession(request.session)
            try await connection.sendFile(at: archive, metadata: TransferIdentity(session: request.session, operation: transfer, purpose: .guestAppUpdate).metadata)
            return .sent
        case .failed(let cdHash, let reason):
            guard cdHash == source.build.cdHash else { return .acknowledged }
            /// The reason comes from the guest, which is why it's only ever logged, and not in full.
            logger.error("The guest app couldn't install the update to build \(source.build.version, privacy: .public): \(String(reason.prefix(512)), privacy: .public)")
            context.guestAppUpdateFailed = true
            return .acknowledged
        }
    }

    /// Records which build of the guest app has connected, next to the one that the host has.
    /// This is what tells whether an outdated guest app was the cause when something isn't working in a virtual machine.
    func logConnectedGuestAppBuild() {
        let offered = source.map { "build \($0.build.version) (\($0.build.cdHash))" } ?? "no updates"
        let supportsUpdates = context.guestCapabilities.contains(Self.capability) && !context.guestCapabilities.contains(Self.installationDisabled)

        if let build = context.guestAppBuild {
            logger.notice("Guest app connected: build \(build.version, privacy: .public) (\(build.cdHash, privacy: .public)), updates over the connection: \(supportsUpdates, privacy: .public). Host offers \(offered, privacy: .public)")
        } else {
            logger.notice("Guest app connected without reporting its build, updates over the connection: \(supportsUpdates, privacy: .public). Host offers \(offered, privacy: .public)")
        }
    }
}

extension HostGuestSession {
    /// Offers a build of the guest app to guests that connect from now on.
    public func configureGuestAppUpdates(_ source: GuestAppUpdateSource) {
        engine.updates.source = source
    }

    /// Whether the connected guest app is outdated and isn't going to be updated over the connection, while the host is offering updates.
    ///
    /// That's the case for a guest app that's too old to be updated this way, and for one that has
    /// reported that it couldn't install the update. Either can only be updated from the guest disk image.
    public var guestAppCannotBeUpdated: Bool {
        guard engine.isConnected, let source = engine.updates.source else { return false }

        if let build = engine.guestAppBuild, !build.isOutdated(comparedTo: source.build) { return false }
        if !engine.guestCapabilities.contains(GuestAppUpdateGuestService.capability) { return true }
        if engine.guestCapabilities.contains(GuestAppUpdateGuestService.installationDisabled) { return engine.guestAppBuild != nil }

        return engine.guestAppUpdateFailed
    }

    /// The build of the connected guest app, `nil` if it's not connected or too old to report it.
    public var guestAppBuild: GuestAppBuild? { engine.guestAppBuild }
}
