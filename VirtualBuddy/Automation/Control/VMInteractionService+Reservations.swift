import Foundation
import VirtualCore

extension VMInteractionService {
    var reservations: VMReservationCoordinator { automation.library.reservations }

    func target(_ reference: String, reservation: UUID?) throws -> VBVirtualMachine {
        guard let reservation else { return try automation.virtualMachine(matching: reference) }
        let vm = try reservations.target(of: reservation)
        if UUID(uuidString: reference) == vm.uuid { return vm }
        guard let resolved = try? automation.virtualMachine(matching: reference),
              resolved.uuid == vm.uuid, resolved.id == vm.id else { throw VMReservationError.lost }
        return vm
    }

    func reserve(_ references: [String], base: String?, create: Bool, ttl: Int, requestID: UUID) async throws -> VMReservation {
        guard references.isEmpty == (base != nil), !create || base != nil, ttl > 0 else {
            throw ControlError(.failure, "Choose one or more VMs or one base, and a positive idle timeout. Creation requires a base.")
        }
        await reservations.expire()
        try Task.checkCancellation()
        let library = automation.library
        let candidates: [VBVirtualMachine]
        if let base {
            guard VBBaseImage.isSupportedByHost else { throw BaseImageError.requiresNewerSystem }
            let image = try BaseImageReference.resolve(base, in: library.baseImages, name: \.name, uuid: \.id, path: \.bundleURL.path)
            guard library.baseImages.filter({ $0.id == image.id }).count == 1 else {
                throw ControlError(.ambiguous, "Multiple base images share that UUID.")
            }
            if create { return try await reservations.create(from: image, ttl: ttl, request: requestID) }
            candidates = library.virtualMachines.filter { $0.baseImageReference?.id == image.id }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            guard !candidates.isEmpty else { throw ControlError(.notFound, "No virtual machines are linked to that base image.") }
        } else {
            candidates = try references.map { try automation.virtualMachine(matching: $0) }
        }
        return try reservations.reserve(candidates, allowSaved: references.count == 1, ttl: ttl, request: requestID)
    }
}

extension ControlError {
    init(_ error: VMReservationError) {
        let code: Code = switch error {
        case .busy: .busy
        case .lost: .reservationLost
        case .invalid: .invalidState
        }
        self.init(code, error.localizedDescription)
    }
}
