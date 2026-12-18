import Foundation
import VMBridge

public enum BetaProfileRequest: Codable, Sendable, Equatable {
    case catalog(refresh: Bool)
    case profile(id: String, revision: Int, sha384: String)
}

public enum BetaProfileRequestError: String, Codable, LocalizedError, Sendable {
    case unavailable, stale, invalid, tooLarge, expired

    public var errorDescription: String? {
        switch self {
        case .unavailable: "Beta profiles are unavailable. Check the connection to the host and its internet access."
        case .stale: "The selection has changed. Refresh profiles and try again."
        case .invalid: "VirtualBuddy couldn’t verify the beta profile or catalog."
        case .tooLarge: "The beta profile or catalog is too large."
        case .expired: "The beta profile catalog has expired. Refresh profiles to check for an update."
        }
    }
}

public typealias BetaProfileProvider = @Sendable (BetaProfileRequest) async throws -> Data

struct FetchBetaProfile: VMMessage {
    let session: UUID
    let request: BetaProfileRequest
}

enum FetchBetaProfileReply: VMMessage {
    case data(Data)
    case failure(BetaProfileRequestError)
}

@MainActor
final class BetaEnrollmentGuestService: GuestService {
    static let capability = "betaEnrollment.v1"
    var provider: BetaProfileProvider?
    var availableSession: UUID? {
        guard !isHost, isConnected, context.hostCapabilities.contains(Self.capability) else { return nil }
        return session
    }

    override func subscriptions() -> [Subscription] {
        guard isHost else { return [] }
        let requests = connection.requests(of: FetchBetaProfile.self, reply: FetchBetaProfileReply.self)
        return [{ for await request in requests { await self.handle(request) } }]
    }

    private func handle(_ message: GuestRequest<FetchBetaProfile, FetchBetaProfileReply>) {
        let token = message.payload.session
        guard isConnected, token == session, let provider, !Task.isCancelled else { return }
        schedule { [self] in
            let reply: FetchBetaProfileReply
            do {
                let data = try await provider(message.payload.request)
                try requireSession(token)
                let inline = FetchBetaProfileReply.data(data)
                reply = try await GuestPayloadIO.fits(inline) ? inline : .failure(.tooLarge)
            } catch {
                reply = .failure(error as? BetaProfileRequestError ?? .unavailable)
            }
            try requireSession(token)
            try await message.reply(reply)
        }
    }

    func fetch(_ request: BetaProfileRequest, session token: UUID) async throws -> Data {
        guard token == availableSession else { throw BetaProfileRequestError.unavailable }
        let reply = try await connection.request(FetchBetaProfile(session: token, request: request),
                                                 reply: FetchBetaProfileReply.self, timeout: requestTimeout)
        try requireSession(token)
        switch reply {
        case .data(let bytes): return bytes
        case .failure(let error): throw error
        }
    }
}
