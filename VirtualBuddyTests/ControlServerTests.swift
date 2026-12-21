import Foundation
import Testing
@testable import VirtualBuddy

/// Runs the control server on a socket of its own and talks to it the way the command-line tool does.
/// The tests are hosted by the app, so the test process is the code the server expects on the other end.
@MainActor
struct ControlServerTests {
    private final class Recorder {
        var requests = [ControlRequest]()
        var recordings = [VMInteractionService.FileRecording]()
        var cancellations = 0
        var isAuthorized = true
    }

    private let directory = URL(fileURLWithPath: "/private/tmp/vbctl-tests-\(UUID().uuidString.prefix(8))")
    private var socketURL: URL { directory.appendingPathComponent("control.sock") }

    private func withServer(
        _ recorder: Recorder,
        handler: @escaping @MainActor (ControlRequest, _ report: @escaping ControlRequestHandler.Report) async throws -> ControlPayload,
        _ body: (ControlServer) async throws -> Void
    ) async throws {
        let server = ControlServer(socketURL: socketURL, runtimeDirectory: directory) {
            guard recorder.isAuthorized else { throw ControlError(.accessDisabled, "Command-line access is turned off.") }
        } handler: { request, recording, report, reply in
            recorder.requests.append(request)
            if let recording { recorder.recordings.append(recording) }
            try await reply(handler(request, report))
        }
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        try server.start()
        try await body(server)
    }

    private func connect() throws -> ControlConnection {
        try #require(try ControlConnection.open(socketURL), "Nothing is listening on the socket")
    }

    /// Fails the test instead of hanging when the server never answers.
    private func receive(from connection: ControlConnection) async throws -> ControlReply {
        try await withThrowingTaskGroup(of: ControlReply.self) { group in
            group.addTask { try await connection.receive() }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                connection.close()
                throw CocoaError(.userCancelled)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func exchange(_ request: ControlRequest) async throws -> [ControlReply] {
        let socket = try connect()
        defer { socket.close() }
        try await socket.send(request)
        var replies = [ControlReply]()
        while true {
            let reply = try await receive(from: socket)
            replies.append(reply)
            if case .event = reply { continue }
            return replies
        }
    }

    private func message(_ reply: ControlReply?) -> String? {
        guard case .success(.message(let text)) = reply else { return nil }
        return text
    }

    private func failure(_ reply: ControlReply?) -> ControlError? {
        guard case .failure(let error) = reply else { return nil }
        return error
    }

    @Test func refusesTimeoutsThatCannotBeRepresentedBeforeRunningTheCommand() async throws {
        let recorder = Recorder()
        try await withServer(recorder) { _, _ in
            .message("Done")
        } _: { _ in
            // JSON can't carry infinity or NaN, so those never reach the server.
            for timeout in [Double.infinity, .nan] {
                #expect(throws: ControlError.self) { try ControlProtocol.validateTimeout(timeout) }
            }
            for timeout in [1e21, 0, -1, ControlProtocol.maximumTimeout + 1] {
                let replies = try await exchange(ControlRequest(command: .library, timeout: timeout))
                #expect(failure(replies.last)?.code == .failure)
            }
            #expect(recorder.requests.isEmpty)

            let replies = try await exchange(ControlRequest(command: .library, timeout: ControlProtocol.maximumTimeout))
            #expect(message(replies.last) == "Done")
        }
    }

    @Test func answersWithProgressAndThenTheResult() async throws {
        let recorder = Recorder()
        try await withServer(recorder) { request, report in
            await report("Working…")
            return .message("Done in \(request.timeout ?? 0)")
        } _: { _ in
            let replies = try await exchange(ControlRequest(command: .library, timeout: 5))
            #expect(replies.count == 2)
            guard case .event("Working…") = replies.first else {
                Issue.record("Progress should come before the result" as Comment)
                return
            }
            #expect(message(replies.last) == "Done in 5.0")
            #expect(recorder.requests.count == 1)

            var attributes = stat()
            #expect(lstat(socketURL.path, &attributes) == 0)
            #expect(attributes.st_mode & 0o777 == 0o600)
            #expect(lstat(directory.path, &attributes) == 0)
            #expect(attributes.st_mode & 0o777 == 0o700)
        }
    }

    @Test func screenshotLargerThanTheControlMessageLimit() async throws {
        let data = Data(repeating: 0x89, count: (1 << 20) + 7)
        try await withServer(Recorder()) { request, _ in
            guard case .screenshot("Test", false) = request.command else { throw CocoaError(.coderReadCorrupt) }
            return .screen(ControlScreen(fingerprint: UUID(), timedOut: false, guestAppConnected: false, readiness: .display, png: data))
        } _: { _ in
            let socket = try connect()
            defer { socket.close() }
            try await socket.send(ControlRequest(command: .screenshot(vm: "Test")))
            guard case .screen(let screen, let count) = try await receive(from: socket) else {
                Issue.record("Expected the screenshot length." as Comment)
                return
            }
            #expect(screen.png == nil)
            #expect(screen.fingerprint != nil)
            #expect(count == data.count)
            let received = try await socket.readScreenData(byteCount: count)
            #expect(received == data)
        }
    }

    @Test(arguments: [false, true])
    func fileRecordingTransferIsCompleteAndNeverOverwritesAnExistingFile(existing: Bool) async throws {
        let bytes = Data(repeating: 42, count: ControlRecording.chunkSize * 2 + 19)
        let output = directory.appendingPathComponent("movie.mp4")
        let original = Data("original".utf8)
        try await withServer(Recorder()) { _, _ in
            let scratch = directory.appendingPathComponent("scratch")
            try bytes.write(to: scratch)
            let handle = try FileHandle(forReadingFrom: scratch)
            try FileManager.default.removeItem(at: scratch)
            return .recording(.init(width: 800, height: 600, startedAt: Date(), duration: 20, fps: 5,
                                    byteCount: bytes.count, contents: handle))
        } _: { _ in
            let socket = try connect()
            defer { socket.close() }
            try await socket.send(ControlRequest(command: .recordToFile(vm: "Test", duration: 20, fps: 5)))
            guard case .success(.recording(let movie)) = try await receive(from: socket) else {
                Issue.record("Expected a movie header" as Comment)
                return
            }
            #expect(movie.byteCount == bytes.count)
            #expect(movie.contents == nil)
            if existing {
                try original.write(to: output)
                await #expect(throws: ControlError.self) { try await socket.saveRecording(movie, to: output) }
                #expect(try Data(contentsOf: output) == original)
            } else {
                try await socket.saveRecording(movie, to: output)
                #expect(try Data(contentsOf: output) == bytes)
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(!files.contains { $0.hasPrefix(".vbctl-") })
        }
    }

    @Test func interruptFinishesOnlyItsOwnRecordingAndKeepsTheReplyOpen() async throws {
        let recorder = Recorder()
        let bytes = Data(repeating: 42, count: ControlRecording.chunkSize + 17)
        try await withServer(recorder) { _, report in
            let recording = try #require(recorder.recordings.last)
            await report("Recording")
            while !recording.finishRequested { try await Task.sleep(for: .milliseconds(10)) }
            try Task.checkCancellation()
            let scratch = directory.appendingPathComponent("scratch")
            try bytes.write(to: scratch)
            return .recording(.init(width: 800, height: 600, startedAt: Date(), duration: 2, fps: 30,
                                    byteCount: bytes.count, contents: try FileHandle(forReadingFrom: scratch)))
        } _: { _ in
            let first = try connect()
            defer { first.close() }
            let other = try connect()
            defer { other.close() }
            for socket in [first, other] {
                try await socket.send(ControlRequest(command: .recordToFile(vm: "booted", duration: 60, fps: 30)))
                guard case .event = try await receive(from: socket) else {
                    Issue.record("Expected recording progress" as Comment)
                    return
                }
            }
            try await first.requestRecordingFinish()
            guard case .success(.recording(let movie)) = try await receive(from: first) else {
                Issue.record("Expected a finalized recording" as Comment)
                return
            }
            #expect(recorder.recordings.map(\.finishRequested) == [true, false])
            #expect(movie.duration == 2)
            let destination = directory.appendingPathComponent("partial.mp4")
            try await first.saveRecording(movie, to: destination)
            #expect(try Data(contentsOf: destination) == bytes)
        }
    }

    @Test func disconnectStillCancelsAfterAnEarlyFinishRequest() async throws {
        let recorder = Recorder()
        try await withServer(recorder) { _, report in
            defer { if Task.isCancelled { recorder.cancellations += 1 } }
            let recording = try #require(recorder.recordings.last)
            while !recording.finishRequested { try await Task.sleep(for: .milliseconds(10)) }
            await report("Finishing")
            try await Task.sleep(for: .seconds(60))
            return .message("Unexpected reply")
        } _: { _ in
            let socket = try connect()
            try await socket.send(ControlRequest(command: .recordToFile(vm: "Test", duration: 60, fps: 30)))
            try await socket.requestRecordingFinish()
            guard case .event("Finishing") = try await receive(from: socket) else {
                Issue.record("Expected an early finish" as Comment)
                return
            }
            socket.close()
            let deadline = ContinuousClock.now + .seconds(5)
            while recorder.cancellations == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(recorder.cancellations == 1)
        }
    }

    @Test func truncatedRecordingIsNeverPublished() async throws {
        try await withServer(Recorder()) { _, _ in
            let scratch = directory.appendingPathComponent("scratch")
            try Data("partial".utf8).write(to: scratch)
            return .recording(.init(width: 800, height: 600, startedAt: Date(), duration: 20, fps: 5,
                                    byteCount: 100, contents: try FileHandle(forReadingFrom: scratch)))
        } _: { _ in
            let socket = try connect()
            defer { socket.close() }
            try await socket.send(ControlRequest(command: .recordToFile(vm: "Test", duration: 20, fps: 5)))
            guard case .success(.recording(let movie)) = try await receive(from: socket) else {
                Issue.record("Expected a movie header" as Comment)
                return
            }
            let output = directory.appendingPathComponent("movie.mp4")
            await #expect(throws: ControlError.self) { try await socket.saveRecording(movie, to: output) }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func reportsFailuresWithTheirCode() async throws {
        try await withServer(Recorder()) { request, _ in
            if case .open = request.command { throw ControlError(.notFound, "No such virtual machine.") }
            throw CocoaError(.fileNoSuchFile)
        } _: { _ in
            let missing = try await exchange(ControlRequest(command: .open(vm: "Tahoe")))
            #expect(failure(missing.last) == ControlError(.notFound, "No such virtual machine."))
            let other = try await exchange(ControlRequest(command: .library))
            #expect(failure(other.last)?.code == .failure)
        }
    }

    @Test func checksTheSettingForEveryRequestAndRefusesOtherVersions() async throws {
        let recorder = Recorder()
        try await withServer(recorder) { _, _ in .message("Done") } _: { _ in
            let allowed = try await exchange(ControlRequest(command: .library))
            #expect(message(allowed.last) == "Done")

            recorder.isAuthorized = false
            let refused = try await exchange(ControlRequest(command: .library))
            #expect(failure(refused.last)?.code == .accessDisabled)

            recorder.isAuthorized = true
            var newer = ControlRequest(command: .library)
            newer.version = ControlProtocol.version + 1
            let mismatched = try await exchange(newer)
            #expect(failure(mismatched.last)?.code == .incompatibleVersion)

            let socket = try connect()
            defer { socket.close() }
            try await socket.send(["command": "from another version"])
            let unreadable = try await receive(from: socket)
            #expect(failure(unreadable)?.code == .incompatibleVersion)

            #expect(recorder.requests.count == 1)
        }
    }

    @Test func stopsWaitingWhenTheToolGoesAway() async throws {
        let recorder = Recorder()
        try await withServer(recorder) { _, report in
            await report("Waiting…")
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                recorder.cancellations += 1
                throw error
            }
            return .message("Too late")
        } _: { _ in
            let socket = try connect()
            try await socket.send(ControlRequest(command: .library))
            _ = try await receive(from: socket)
            socket.close()

            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while recorder.cancellations == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(recorder.cancellations == 1)
        }
    }

    @Test(arguments: [
        ControlCommand.screenshot(vm: "Test"),
        .recordToFile(vm: "Test", duration: 60, fps: 30),
        .capture(vm: "Test", request: .record(duration: 5, fps: 10)),
        .capture(vm: "Test", request: .observe(duration: 2, fps: 3, recent: false)),
        .input(vm: "Test", action: .key("return"), observe: .init(until: .changed))
    ])
    func revokingAccessCancelsAnInFlightRequest(_ command: ControlCommand) async throws {
        let recorder = Recorder()
        let server = ControlServer(socketURL: socketURL, runtimeDirectory: directory, permissionCheck: { _ in
            { recorder.isAuthorized }
        }, authorize: {}) { _, _, report, reply in
            await report("Waiting")
            defer { if Task.isCancelled { recorder.cancellations += 1 } }
            try await Task.sleep(for: .seconds(60))
            try await reply(.message("Unexpected reply"))
        }
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        try server.start()
        let socket = try connect()
        defer { socket.close() }
        try await socket.send(ControlRequest(command: command))
        _ = try await receive(from: socket)
        recorder.isAuthorized = false
        server.reauthorize()
        await #expect(throws: (any Error).self) { try await receive(from: socket) }
        #expect(recorder.cancellations == 1)
        #expect(server.isListening)
    }

    @Test func aSecondListenerCannotReplaceALiveEndpoint() async throws {
        try await withServer(Recorder()) { _, _ in .message("Original") } _: { _ in
            let duplicate = ControlServer(socketURL: socketURL, runtimeDirectory: directory, authorize: {}) { _, _, _, reply in
                try await reply(.message("Unexpected"))
            }
            defer { duplicate.stop() }
            #expect(throws: POSIXError.self) { try duplicate.start() }
            let result = try await exchange(.init(command: .library))
            #expect(message(result.last) == "Original")
        }
    }

    @Test func closesTheSocketWhenItStopsAndCanStartAgain() async throws {
        let recorder = Recorder()
        try await withServer(recorder) { _, _ in .message("Done") } _: { server in
            #expect(server.isListening)
            server.stop()
            #expect(!server.isListening)
            #expect(!FileManager.default.fileExists(atPath: socketURL.path))
            #expect(try ControlConnection.open(socketURL) == nil)

            try server.start()
            let replies = try await exchange(ControlRequest(command: .library))
            #expect(message(replies.last) == "Done")
        }
    }
}
