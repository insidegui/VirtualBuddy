import Foundation
import OSLog

/// Owns the interval between commands, including periods when there is no VMController.
@MainActor
public final class VMReservationCoordinator {
    private unowned let library: VMLibraryController
    private let store: VMReservationStore
    private let now: () -> ContinuousClock.Instant
    private let logger = Logger(subsystem: VirtualCoreConstants.subsystemName, category: "Reservations")
    private var deadlines = [UUID: (date: Date, instant: ContinuousClock.Instant)]()
    private var timer: Task<Void, Never>?
    private var draining = Set<UUID>()
    private var preparing = Set<UUID>()
    private var operations = [UUID: [UUID: () -> Void]]()
    private var drained = [UUID: CheckedContinuation<Void, Never>]()
    /// Retry delays belong to one claim generation, even if another build reuses the same VM.
    private var backoff = [UUID: (delay: Duration, until: ContinuousClock.Instant)]()
    @TaskLocal private static var operation: (token: UUID, owned: Bool)?

    public var invalidateHistory: ((UUID) -> Void)?
    public var closeSession: ((VBVirtualMachine) async throws -> Void)?

    init(library: VMLibraryController, root: URL = .applicationSupportDirectory,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.library = library
        self.store = VMReservationStore(libraryURL: library.libraryURL, root: root)
        self.now = now
        schedule()
    }

    deinit { timer?.cancel() }

    private func remaining(_ claim: VMClaim) -> Duration {
        let receipt = claim.receipt
        if let deadline = deadlines[receipt.reservationID], deadline.date == receipt.expiresAt {
            return now().duration(to: deadline.instant)
        }
        let interval = Duration.seconds(min(Double(claim.ttl), receipt.expiresAt.timeIntervalSinceNow))
        deadlines[receipt.reservationID] = (receipt.expiresAt, now() + interval)
        return interval
    }

    /// Both the timer and incoming reservation requests can trigger cleanup.
    private func cleanupDelay(for claim: VMClaim) -> Duration {
        let interval = claim.removing ? Duration.zero : remaining(claim)
        guard let retry = backoff[claim.generation] else { return interval }
        return max(interval, now().duration(to: retry.until))
    }

    private func schedule() {
        timer?.cancel()
        guard let claims = try? store.read().claims else { return }
        if !backoff.isEmpty {
            let generations = Set(claims.values.map(\.generation))
            backoff = backoff.filter { generations.contains($0.key) }
        }
        let intervals = claims.values.compactMap { claim -> Duration? in
            let id = claim.identity.uuid
            guard operations[id] == nil, !draining.contains(id) else { return nil }
            return cleanupDelay(for: claim)
        }
        guard let earliest = intervals.min() else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: max(earliest, .milliseconds(250))) }
            catch { return }
            await self?.expire()
        }
    }

    private func changed(_ id: UUID) {
        invalidateHistory?(id)
        library.objectWillChange.send()
        schedule()
    }

    public func expiration(of vm: VBVirtualMachine) -> Date? {
        guard let claim = try? store.read().claims[vm.uuid] else { return nil }
        // A start can take longer than its TTL. The reply should describe the
        // renewed lease rather than the timestamp from before the wait.
        if operations[vm.uuid] != nil { return Date().addingTimeInterval(Double(claim.ttl)) }
        return claim.receipt.expiresAt
    }

    public func isReserved(_ vm: VBVirtualMachine) -> Bool {
        // Discovery and local controls must also protect VMs whose ownership is unknown.
        guard let journal = try? store.read() else { return true }
        return draining.contains(vm.uuid) || journal.claims[vm.uuid] != nil
    }

    public func requireAccess(to vm: VBVirtualMachine) throws {
        try Task.checkCancellation()
        if let operation = Self.operation {
            if operations[vm.uuid]?[operation.token] != nil { return }
            // Tasks started by a command inherit its token and can outlive it. One that belonged to
            // an owner has lost its claim. Any other is checked like a caller without a command.
            guard !operation.owned else { throw VMReservationError.lost }
        }
        guard !draining.contains(vm.uuid), try store.read().claims[vm.uuid] == nil else {
            throw VMReservationError.busy
        }
    }

    private func available(_ vm: VBVirtualMachine) -> Bool {
        guard !library.isExecuting(vm), !library.isBeingDuplicated(vm), !library.hasIdentifierConflict(vm) else { return false }
        if let controller = library.activeController(for: vm.id) {
            if controller.hasPendingOperation { return false }
            if case .recoveryRequired(let issue) = controller.state, issue.isStopFailure { return false }
        }
        // A different build can have a live guest in this library.
        return (try? ReservationLock(vm.metadataDirectoryURL)) != nil
    }

    private func claim(_ vm: VBVirtualMachine, at url: URL, request: UUID, ttl: Int, created: Bool) throws -> VMClaim {
        let base = try vm.baseImageReference.map { try ReservationBase(library.baseImageStore.resolve($0)) }
        let receipt = VMReservation(reservationID: UUID(), vmUUID: vm.uuid,
                                    name: url.deletingPathExtension().lastPathComponent, baseUUID: base?.id,
                                    created: created, expiresAt: Date().addingTimeInterval(Double(ttl)))
        return try VMClaim(requestID: request, identity: AutomationIdentity(vm), url: url, base: base, ttl: ttl, receipt: receipt)
    }

    private func existing(_ request: UUID, in journal: VMReservationStore.Journal) throws -> VMReservation? {
        guard journal.finished[request] == nil else { throw VMReservationError.lost }
        guard let claim = journal.claims.values.first(where: { $0.requestID == request }) else { return nil }
        _ = try target(of: claim.receipt.reservationID)
        return claim.receipt
    }

    public func reserve(_ candidates: [VBVirtualMachine], allowSaved: Bool, ttl: Int, request: UUID) throws -> VMReservation {
        guard (1...Int(Int32.max)).contains(ttl) else { throw VMReservationError.invalid("Choose a duration from 1 to 2147483647 seconds.") }
        var selected: ReservationLock?
        defer { withExtendedLifetime(selected) {} }
        let result = try store.update { journal in
            if let existing = try existing(request, in: journal) { return existing }
            var seen = Set<UUID>()
            for vm in candidates where seen.insert(vm.uuid).inserted {
                guard journal.claims[vm.uuid] == nil, !draining.contains(vm.uuid), operations[vm.uuid] == nil,
                      let lock = try? ReservationLock(vm.bundleURL), available(vm) else { continue }
                selected = lock
                let current = try VBVirtualMachine(bundleURL: vm.bundleURL, createIfNeeded: false)
                guard current.uuid == vm.uuid, current.baseImageReference?.id == vm.baseImageReference?.id else {
                    throw VMReservationError.lost
                }
                if let issue = current.savedSession?.issue {
                    if candidates.count == 1 { throw VMReservationError.invalid(issue.explanation) }
                    continue
                }
                if current.needsInstall {
                    if candidates.count == 1 { throw VMReservationError.invalid("Finish installing the virtual machine first.") }
                    continue
                }
                guard allowSaved || current.savedSession == nil else { continue }
                let record = try claim(current, at: current.bundleURL, request: request, ttl: ttl, created: false)
                journal.claims[vm.uuid] = record
                return record.receipt
            }
            throw VMReservationError.busy
        }
        changed(result.vmUUID)
        return result
    }

    public func create(from base: VBBaseImage, ttl: Int, request: UUID) async throws -> VMReservation {
        guard VBBaseImage.isSupportedByHost else { throw BaseImageError.requiresNewerSystem }
        guard (1...Int(Int32.max)).contains(ttl) else { throw VMReservationError.invalid("Choose a duration from 1 to 2147483647 seconds.") }
        if let result = try existing(request, in: store.read()) { return result }
        guard preparing.insert(request).inserted else { throw VMReservationError.busy }
        defer { preparing.remove(request) }
        let baseLock = try ReservationLock(base.bundleURL, exclusive: false)
        defer { withExtendedLifetime(baseLock) {} }
        let origin = try ReservationBase(base)
        let destination = try library.urlForNewVirtualMachine(named: "Disposable \(UUID().uuidString.prefix(12))")
        let provisioner = LinkedVMProvisioner()
        let model = try await performOffMainActor { try provisioner.prepare(from: base, at: destination) }
        defer { try? provisioner.fileSystem.remove(model.bundleURL) }
        try Task.checkCancellation()
        guard library.reservations === self, try ReservationBase(base) == origin else { throw VMReservationError.lost }
        let record = try claim(model, at: destination, request: request, ttl: ttl, created: true)
        guard record.base == origin else { throw VMReservationError.lost }
        let lock = try ReservationLock(model.bundleURL)
        defer { withExtendedLifetime(lock) {} }
        let result = try store.update { journal in
            if let previous = try existing(request, in: journal) { return previous }
            guard journal.claims[model.uuid] == nil else { throw VMReservationError.busy }
            journal.claims[model.uuid] = record
            return record.receipt
        }
        guard result == record.receipt else { return result }
        do {
            let vm = try provisioner.publish(model, at: destination)
            try record.verify(vm, store: library.baseImageStore)
            library.didCreateVirtualMachine(vm)
            // A directory URL from the library enumerator may have a trailing slash.
            _ = try verifiedMachine(record)
            changed(vm.uuid)
            return result
        } catch {
            // A failed move may mean the destination belongs to somebody else.
            if FileManager.default.fileExists(atPath: model.bundleURL.path) { try finish(record) }
            else { schedule() }
            throw error
        }
    }

    private func record(_ id: UUID) throws -> VMClaim {
        guard let value = try store.read().claims.values.first(where: { $0.receipt.reservationID == id }),
              !value.removing, !draining.contains(value.identity.uuid),
              operations[value.identity.uuid] != nil || remaining(value) > .zero else { throw VMReservationError.lost }
        return value
    }

    private func verifiedMachine(_ record: VMClaim) throws -> VBVirtualMachine {
        let matches = library.virtualMachines.filter { $0.uuid == record.identity.uuid }
        guard matches.count == 1, let vm = matches.first,
              let current = try? VBVirtualMachine(bundleURL: vm.bundleURL, createIfNeeded: false),
              (try? record.verify(current, store: library.baseImageStore)) != nil else { throw VMReservationError.lost }
        return current
    }

    public func target(of id: UUID) throws -> VBVirtualMachine {
        try verifiedMachine(record(id))
    }

    @discardableResult
    public func renew(_ id: UUID) throws -> VMReservation {
        let claim = try record(id)
        _ = try verifiedMachine(claim)
        let receipt = try refresh(claim).receipt
        schedule()
        return receipt
    }

    private func refresh(_ claim: VMClaim, reset: Bool = false) throws -> VMClaim {
        try store.update { journal in
            let key = claim.identity.uuid
            guard var latest = journal.claims[key], latest.generation == claim.generation, !latest.removing else {
                throw VMReservationError.lost
            }
            if reset { latest.generation = UUID() }
            latest.receipt.expiresAt = Date().addingTimeInterval(Double(latest.ttl))
            journal.claims[key] = latest
            return latest
        }
    }

    /// Close admission before cancelling waits. File operations and input finish
    /// under the old generation before reset, release or local takeover can proceed.
    private func drain(_ key: UUID) async throws {
        guard draining.insert(key).inserted else { throw VMReservationError.busy }
        guard let active = operations[key] else { return }
        for cancel in active.values { cancel() }
        await withCheckedContinuation { drained[key] = $0 }
        if Task.isCancelled {
            draining.remove(key)
            schedule()
            throw CancellationError()
        }
    }

    public func withOperation<Result: Sendable>(on vm: VBVirtualMachine, reservation: UUID? = nil, reset: Bool = false,
                                                 _ work: @escaping @MainActor () async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let key = vm.uuid
        guard !draining.contains(key) else { throw VMReservationError.busy }
        let owner = try reservation.map { try record($0) }
        if let owner {
            _ = try verifiedMachine(owner)
            guard try AutomationIdentity(vm) == owner.identity else { throw VMReservationError.lost }
        } else {
            try requireAccess(to: vm)
        }
        if reset { try await drain(key) }
        defer {
            if reset { draining.remove(key) }
            if owner != nil { schedule() }
        }
        let lock = try ReservationLock(vm.bundleURL, exclusive: reset)
        defer { withExtendedLifetime(lock) {} }
        let admitted = try owner.map { try refresh($0, reset: reset) }
        if admitted == nil, try store.read().claims[key] != nil { throw VMReservationError.busy }
        if reset { invalidateHistory?(key) }
        let token = UUID()
        let task = Task { @MainActor in
            try await Self.$operation.withValue((token, owner != nil)) {
                try Task.checkCancellation()
                return try await work()
            }
        }
        operations[key, default: [:]][token] = { task.cancel() }
        defer {
            if let admitted, !draining.contains(key) || reset {
                do {
                    _ = try refresh(admitted)
                } catch {
                    logger.error("Couldn’t extend reservation after command: \(error.localizedDescription)")
                }
            }
            operations[key]?[token] = nil
            if operations[key]?.isEmpty == true {
                operations[key] = nil
                drained.removeValue(forKey: key)?.resume()
            }
        }
        return try await withTaskCancellationHandler {
            do {
                let value = try await task.value
                // Work can finish without observing cancellation. Classify both paths alike.
                if task.isCancelled { throw CancellationError() }
                return value
            } catch is CancellationError where task.isCancelled && !Task.isCancelled {
                // A reset, release or takeover ended the command, rather than its caller going away.
                throw owner != nil ? VMReservationError.lost : VMReservationError.busy
            }
        } onCancel: { task.cancel() }
    }

    func activeClaim(for vm: VBVirtualMachine) throws -> VMClaim? {
        try requireAccess(to: vm)
        return try store.read().claims[vm.uuid]
    }

    private func finish(_ claim: VMClaim) throws {
        try store.update { journal in
            guard journal.claims[claim.identity.uuid]?.generation == claim.generation else { throw VMReservationError.lost }
            journal.claims[claim.identity.uuid] = nil
            journal.finished[claim.requestID] = Date()
        }
        deadlines[claim.receipt.reservationID] = nil
        changed(claim.identity.uuid)
    }

    public func takeOver(_ vm: VBVirtualMachine) async throws {
        guard let claim = try store.read().claims[vm.uuid] else { return }
        try await relinquish(claim, trash: false)
    }

    public func release(_ id: UUID, keep: Bool, trash: UUID?) async throws {
        let claim = try record(id)
        guard !keep || trash == nil else { throw VMReservationError.invalid("Choose either --keep or --trash.") }
        guard trash == nil || trash == claim.identity.uuid else { throw VMReservationError.lost }
        try await relinquish(claim, trash: trash != nil || (!keep && claim.receipt.created))
    }

    private func relinquish(_ claim: VMClaim, trash: Bool, expired: Bool = false) async throws {
        let key = claim.identity.uuid
        try await drain(key)
        defer { draining.remove(key); schedule() }
        guard let vm = try? verifiedMachine(claim) else {
            guard !trash || expired else { throw VMReservationError.lost }
            return try finish(claim)
        }
        let lock = try ReservationLock(vm.bundleURL)
        defer { withExtendedLifetime(lock) {} }
        guard let current = try store.read().claims[key], current.generation == claim.generation,
              !expired || current.receipt.expiresAt == claim.receipt.expiresAt else { throw VMReservationError.lost }
        guard trash else { return try finish(current) }
        guard available(vm), vm.savedSession == nil else {
            if expired {
                logger.notice("Retained \(vm.name) after its reservation expired.")
                return try finish(current)
            }
            throw VMReservationError.invalid("Shut down the virtual machine without saving it, or use 'release --keep' to keep it.")
        }
        try await closeSession?(vm)
        let checked = try verifiedMachine(current)
        guard available(checked), checked.savedSession == nil else { throw VMReservationError.busy }
        try store.update { journal in
            guard journal.claims[key]?.generation == current.generation else { throw VMReservationError.lost }
            journal.claims[key]?.removing = true
        }
        do {
            try await library.recycle(checked)
            guard !FileManager.default.fileExists(atPath: checked.bundleURL.path),
                  !library.virtualMachines.contains(where: { $0.uuid == key }) else {
                throw VMReservationError.invalid("Couldn’t confirm removal. Check the library and try releasing again.")
            }
        } catch {
            try store.update { journal in
                if journal.claims[key]?.generation == current.generation { journal.claims[key]?.removing = false }
            }
            throw error
        }
        try finish(current)
    }

    public func expire() async {
        defer { schedule() }
        guard let claims = try? store.read().claims else { return }
        for (key, claim) in claims where operations[key] == nil && !draining.contains(key) {
            guard cleanupDelay(for: claim) <= .zero else { continue }
            do {
                try await relinquish(claim, trash: claim.receipt.created || claim.removing, expired: true)
                backoff[claim.generation] = nil
            } catch {
                let delay = min((backoff[claim.generation]?.delay ?? .milliseconds(500)) * 2, .seconds(60))
                backoff[claim.generation] = (delay, now() + delay)
                logger.error("Couldn’t finish reservation for \(claim.receipt.name): \(error.localizedDescription)")
            }
        }
    }
}
