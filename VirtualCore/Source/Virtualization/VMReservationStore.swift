import Foundation
import CryptoKit
import OSLog

/// The only part of a claim returned to its owner.
public struct VMReservation: Codable, Equatable, Sendable {
    public let reservationID: UUID
    public let vmUUID: UUID
    public let name: String
    public let baseUUID: UUID?
    public let created: Bool
    public internal(set) var expiresAt: Date
}

public enum VMReservationError: LocalizedError {
    case busy, lost, invalid(String)

    public var errorDescription: String? {
        switch self {
        case .busy: "The virtual machine is busy or reserved. Try another machine or wait for it to become available."
        case .lost: "The reservation expired, was released or no longer matches this virtual machine."
        case .invalid(let reason): reason
        }
    }
}

struct ReservationBase: Codable, Equatable, Sendable {
    let id: UUID
    let directory: String

    init(_ base: VBBaseImage) throws {
        id = base.id
        directory = try persistentDirectoryIdentity(base.bundleURL)
        guard try VBBaseImage(bundleURL: base.bundleURL).id == id else { throw VMReservationError.lost }
    }
}

struct VMClaim: Codable, Sendable {
    let requestID: UUID
    let identity: AutomationIdentity
    let url: URL
    let base: ReservationBase?
    let ttl: Int
    var receipt: VMReservation
    var generation = UUID()
    var removing = false

    func verify(_ vm: VBVirtualMachine, store: VBBaseImageStore) throws {
        guard vm.uuid == identity.uuid, try AutomationIdentity(vm) == identity,
              vm.baseImageReference?.id == receipt.baseUUID else { throw VMReservationError.lost }
        if let reference = vm.baseImageReference {
            guard let resolved = try? store.resolve(reference),
                  try ReservationBase(resolved) == base else { throw VMReservationError.lost }
        }
    }
}

/// Serialize the short read/modify/write step across builds sharing a library.
/// Shared operation locks remain held across awaits. A handoff needs the exclusive lock.
final class ReservationLock {
    private let fd: Int32

    init(_ url: URL, exclusive: Bool = true) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            close(descriptor)
            throw VMReservationError.busy
        }
        fd = descriptor
    }

    deinit { close(fd) }
}

@MainActor
final class VMReservationStore {
    struct Journal: Codable {
        var claims = [UUID: VMClaim]()
        // Remember completed acquisition requests without retaining credentials or VM paths.
        var finished = [UUID: Date]()
    }

    let directory: URL
    private var file: URL { directory.appendingPathComponent("Claims.plist") }

    init(libraryURL: URL, root: URL = .applicationSupportDirectory) {
        let path = libraryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        directory = root.appending(path: "VirtualBuddy Reservations/\(key)", directoryHint: .isDirectory)
    }

    /// Identifies one version of the journal file, including versions written by another build.
    private struct Stamp: Equatable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    /// Views ask on every update. Cache either outcome only for the file that produced it.
    private var cached: (stamp: Stamp, result: Result<Journal, VMReservationError>)?
    private static let logger = Logger(subsystem: VirtualCoreConstants.subsystemName, category: "Reservations")

    func read() throws -> Journal {
        let stamp = Stamp(file)
        if let stamp, let cached, stamp == cached.stamp { return try cached.result.get() }
        cached = nil
        let result: Result<Journal, VMReservationError>
        do {
            result = .success(try PropertyListDecoder().decode(Journal.self, from: Data(contentsOf: file)))
        } catch CocoaError.fileReadNoSuchFile {
            return Journal()
        } catch let error as DecodingError {
            // Another build may still own these claims. Leave the journal and any backups intact.
            Self.logger.error("Couldn’t decode the reservation journal: \(String(describing: error), privacy: .private)")
            result = .failure(.invalid("VirtualBuddy can’t read the reservation journal at “\(file.path)”. Use a compatible version of VirtualBuddy or restore the journal from a backup."))
        }
        if let stamp { cached = (stamp, result) }
        return try result.get()
    }

    func update<T>(_ change: (inout Journal) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = try ReservationLock(directory)
        defer { withExtendedLifetime(lock) {} }
        var journal = try read()
        let result = try change(&journal)
        journal.finished = journal.finished.filter { $0.value.timeIntervalSinceNow > -86_400 }
        try DefaultSavedSessionFileSystem().writeDurably(PropertyListEncoder().encode(journal), to: file)
        return result
    }
}
