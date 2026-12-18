import Foundation
import VirtualWormhole
import CryptoKit

final class BetaProfileDownload: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    static func fetch(_ request: URLRequest, limit: Int) async throws -> Data {
        var request = request
        request.timeoutInterval = 20
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: BetaProfileDownload())
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw BetaProfileError.unavailable
        }
        guard response.expectedContentLength <= limit else { throw BetaProfileRequestError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw BetaProfileRequestError.tooLarge }
            data.append(byte)
        }
        return data
    }
}

actor BetaProfileStore {
    typealias IndexLoader = @Sendable (Bool) async throws -> Data
    typealias FileLoader = @Sendable (BetaProfile) async throws -> Data

    static let shared: BetaProfileStore = {
        let environment = VBAPIClient.Environment.current
        let root = URL.applicationSupportDirectory.appending(path: "VirtualBuddy/BetaProfiles")
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["VB_BETA_PROFILE_CATALOG"] {
            let index = URL(filePath: path)
            let namespace = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            return BetaProfileStore(directory: root.appending(path: "Local-" + namespace), development: true) { _ in
                try Data(contentsOf: index)
            } file: { rule in
                try Data(contentsOf: index.deletingLastPathComponent().appending(path: "BetaProfiles/" + rule.fileName))
            }
        }
        #endif
        return BetaProfileStore(directory: root.appending(path: environment.baseURL.host() ?? "unknown"),
                                development: environment != .production) { refresh in
            try await VBAPIClient(environment: environment).fetchBetaProfiles(skipCache: refresh)
        } file: { rule in
            guard let url = URL(string: rule.url) else { throw BetaProfileRequestError.invalid }
            return try await BetaProfileDownload.fetch(URLRequest(url: url), limit: rule.size)
        }
    }()

    private let directory: URL
    private let development: Bool
    private let index: IndexLoader
    private let file: FileLoader
    private var last: BetaProfileCatalog?
    private var freshUntil = Date.distantPast
    private var refreshTask: Task<BetaProfileCatalog, Error>?
    private var downloads: [String: Task<Data, Error>] = [:]

    init(directory: URL, development: Bool = false, index: @escaping IndexLoader, file: @escaping FileLoader) {
        self.directory = directory
        self.development = development
        self.index = index
        self.file = file
    }

    func handle(_ request: BetaProfileRequest) async throws -> Data {
        do {
            switch request {
            case .catalog(let refresh):
                let current = try await catalog(refresh: refresh)
                try Task.checkCancellation()
                return try current.encoded()
            case let .profile(id, revision, digest):
                let current = try await catalog(refresh: false)
                guard revision == current.revision,
                      let rule = current.profiles.first(where: { $0.id == id && $0.sha384 == digest }) else {
                    throw BetaProfileRequestError.stale
                }
                try Task.checkCancellation()
                let bytes = try await download(rule)
                try Task.checkCancellation()
                guard current == last else { throw BetaProfileRequestError.stale }
                try current.validate()
                try rule.verify(bytes)
                return bytes
            }
        } catch let error as BetaProfileRequestError {
            throw error
        } catch BetaProfileError.expired {
            throw BetaProfileRequestError.expired
        } catch BetaProfileError.stale {
            throw BetaProfileRequestError.stale
        } catch BetaProfileError.unavailable, is URLError, is CocoaError {
            throw BetaProfileRequestError.unavailable
        } catch {
            throw BetaProfileRequestError.invalid
        }
    }

    private func catalog(refresh: Bool) async throws -> BetaProfileCatalog {
        if let refreshTask { return try await refreshTask.value }
        if !refresh, let last, freshUntil > Date(), (try? last.validate()) != nil { return last }
        let task = Task { try await self.loadCatalog(refresh: refresh) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func loadCatalog(refresh: Bool) async throws -> BetaProfileCatalog {
        let url = directory.appending(path: "index.json")
        let cached = last == nil && FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        let data: Data
        do {
            data = try await index(refresh)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
            guard let bytes = try last?.encoded() ?? cached else { throw error }
            let verified = try BetaProfileCatalog.verified(bytes)
            last = verified
            return verified
        }
        let current = try BetaProfileCatalog.verified(data, development: development, replacing: cached)
        if let last { try current.requireSuccessor(of: last) }
        if current != last {
            let encoded = try current.encoded()
            if cached != encoded {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try encoded.write(to: url, options: .atomic)
            }
            last = current
        }
        freshUntil = Date().addingTimeInterval(30)
        return current
    }

    private func download(_ rule: BetaProfile) async throws -> Data {
        let url = directory.appending(path: rule.fileName)
        if let data = try? Data(contentsOf: url), (try? rule.verify(data)) != nil { return data }
        if let task = downloads[rule.sha384] { return try await task.value }
        let task = Task {
            let data = try await file(rule)
            try rule.verify(data)
            try data.write(to: url, options: .atomic)
            return data
        }
        downloads[rule.sha384] = task
        defer { downloads[rule.sha384] = nil }
        return try await task.value
    }
}
