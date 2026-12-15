#if canImport(XCTest) || VOXA_STANDALONE_TESTS
import Foundation
import Network
#if !VOXA_STANDALONE_TESTS
import XCTest
@testable import Voxa
#endif

/// A scripted service: tests push its messages and read what the client sent.
private final class SocketFixture: LiveSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [Result<String, Error>] = []
    private var waiting: CheckedContinuation<String, Error>?
    private var messages: [String] = []
    private var isClosed = false

    var sent: [String] { lock.withLock { messages } }
    var closed: Bool { lock.withLock { isClosed } }
    var audio: [Data] {
        sent.compactMap { message in
            let object = (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any]
            return object?["type"] as? String == "input_audio.append"
                ? (object?["audio"] as? String).flatMap { Data(base64Encoded: $0) } : nil
        }
    }

    func reply(_ message: String) { deliver(.success(message)) }
    func fail(_ error: Error = TranscriptionError.network) { deliver(.failure(error)) }
    private func deliver(_ result: Result<String, Error>) {
        lock.lock()
        let continuation = waiting
        waiting = nil
        if continuation == nil { inbox.append(result) }
        lock.unlock()
        continuation?.resume(with: result)
    }

    func send(_ text: String) async throws {
        try lock.withLock {
            guard !isClosed else { throw TranscriptionError.network }
            messages.append(text)
        }
    }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty { let next = inbox.removeFirst(); lock.unlock(); continuation.resume(with: next); return }
            if isClosed { lock.unlock(); continuation.resume(throwing: TranscriptionError.network); return }
            waiting = continuation
            lock.unlock()
        }
    }
    func close() {
        lock.lock()
        isClosed = true
        let continuation = waiting
        waiting = nil
        lock.unlock()
        continuation?.resume(throwing: TranscriptionError.network)
    }
}

private final class UpdateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [LiveTranscriptionUpdate] = []
    var all: [LiveTranscriptionUpdate] { lock.withLock { values } }
    func add(_ update: LiveTranscriptionUpdate) { lock.withLock { values.append(update) } }
}

/// A live service for session checks, driven from the main actor.
final class SessionLiveFixture: LiveTranscriptionStarting, @unchecked Sendable {
    final class Recording: LiveTranscribing, @unchecked Sendable {
        let model: ModelOption
        let apiKey: String
        let update: @Sendable (LiveTranscriptionUpdate) -> Void
        private let result: Result<String, Error>
        private let lock = NSLock()
        private var pcm = Data()
        private var cancels = 0
        init(model: ModelOption, apiKey: String, result: Result<String, Error>,
             update: @escaping @Sendable (LiveTranscriptionUpdate) -> Void) {
            self.model = model; self.apiKey = apiKey; self.result = result; self.update = update
        }
        var audio: Data { lock.withLock { pcm } }
        var cancelled: Bool { lock.withLock { cancels > 0 } }
        func append(_ new: Data) { lock.withLock { pcm.append(new) } }
        func finish() async throws -> String { try result.get() }
        func cancel() { lock.withLock { cancels += 1 } }
    }
    private let lock = NSLock()
    private var started: [Recording] = []
    private var next: Result<String, Error> = .success("live words")
    var recordings: [Recording] { lock.withLock { started } }
    var result: Result<String, Error> {
        get { lock.withLock { next } }
        set { lock.withLock { next = newValue } }
    }
    func start(model: ModelOption, apiKey: String,
               onUpdate: @escaping @Sendable (LiveTranscriptionUpdate) -> Void) -> any LiveTranscribing {
        let recording = Recording(model: model, apiKey: apiKey, result: result, update: onUpdate)
        lock.withLock { started.append(recording) }
        return recording
    }
}

/// A WebSocket service on this Mac only, to check the real URLSession transport.
private final class LoopbackService: @unchecked Sendable {
    let listener: NWListener
    private let queue = DispatchQueue(label: "voxa-loopback")
    private let lock = NSLock()
    private var received: [String] = []
    private var authorization: String?
    var messages: [String] { lock.withLock { received } }
    var key: String? { lock.withLock { authorization } }

    /// With a `refusal`, answers the handshake with that raw HTTP response instead.
    init(refusal: String? = nil) throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        if refusal == nil {
            let options = NWProtocolWebSocket.Options()
            let store: @Sendable (String?) -> Void
            let box = AuthorizationBox()
            store = { box.value = $0 }
            options.setClientRequestHandler(queue) { _, headers in
                store(headers.first { $0.name.lowercased() == "authorization" }?.value)
                return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
            }
            parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                self.send(#"{"type":"session.created","session":{}}"#, on: connection)
                self.read(connection, box: box)
            }
        } else {
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { _, _, _, _ in
                    connection.send(content: Data(refusal!.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: queue)
    }

    private final class AuthorizationBox: @unchecked Sendable { var value: String? }

    func endpoint() async throws -> URL {
        try await eventually { (self.listener.port?.rawValue ?? 0) != 0 }
        return URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)/v1/audio/transcriptions/realtime")!
    }

    private func send(_ text: String, on connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
    }

    private func read(_ connection: NWConnection, box: AuthorizationBox) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil, let data, !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            self.lock.withLock { self.received.append(text); self.authorization = box.value }
            if text.contains("input_audio.append") { self.send(#"{"type":"transcription.text.delta","text":" Hello"}"#, on: connection) }
            if text.contains("input_audio.end") {
                self.send(#"{"type":"transcription.done","text":" Hello there.","segments":[],"language":"en"}"#, on: connection)
            }
            self.read(connection, box: box)
        }
    }

    func stop() { listener.cancel() }
}

@MainActor
enum LiveTranscriptionChecks {
    private static func open(_ socket: SocketFixture, limits: MistralLiveTranscriber.Limits = .init(),
                             log: UpdateLog = UpdateLog()) -> any LiveTranscribing {
        MistralLiveTranscriber(limits: limits, connect: { _, _ in socket })
            .start(model: .voxtralRealtime, apiKey: "fixture-key") { log.add($0) }
    }

    private static func error(_ live: any LiveTranscribing) async -> Error? {
        do { _ = try await live.finish(); return nil } catch { return error }
    }

    static func protocolOrderAndText() async throws {
        let socket = SocketFixture(), log = UpdateLog()
        let live = open(socket, log: log)
        // Speech from before the connection is ready waits, in order.
        live.append(Data([1, 2])); live.append(Data([3, 4]))
        try await Task.sleep(nanoseconds: 20_000_000)
        try unitExpect(socket.sent.isEmpty)
        socket.reply(#"{"type":"session.created","session":{"model":"fixture"}}"#)
        try await eventually { socket.audio.count == 2 }
        let update = try JSONSerialization.jsonObject(with: Data(socket.sent[0].utf8)) as? [String: Any]
        let session = update?["session"] as? [String: Any]
        let format = session?["audio_format"] as? [String: Any]
        try unitEqual(update?["type"] as? String, "session.update")
        try unitEqual(format?["encoding"] as? String, "pcm_s16le")
        try unitEqual(format?["sample_rate"] as? Int, 16_000)
        try unitEqual(session?["target_streaming_delay_ms"] as? Int, 480)
        try unitExpect(session?["language"] == nil)
        live.append(Data([5, 6]))
        socket.reply(#"{"type":"session.updated","session":{}}"#)
        for part in ["So", " for", " this", "."] { socket.reply(#"{"type":"transcription.text.delta","text":"\#(part)"}"#) }
        socket.reply(#"{"type":"something.new","text":"ignored"}"#)
        try await eventually { log.all.count == 4 && socket.audio.count == 3 }
        try unitEqual(log.all, [.text("So"), .text("So for"), .text("So for this"), .text("So for this.")])
        try unitEqual(socket.audio, [Data([1, 2]), Data([3, 4]), Data([5, 6])])
        try unitExpect(!socket.sent.contains { $0.contains("input_audio.end") })
        let finishing = Task { try await live.finish() }
        try await eventually { socket.sent.last == #"{"type":"input_audio.end"}"# }
        socket.reply(#"{"type":"transcription.text.delta","text":" Done."}"#)
        socket.reply(#"{"type":"transcription.done","text":" So for this. Done.\n","segments":[],"language":"en","model":"fixture"}"#)
        let transcript = try await finishing.value
        try unitEqual(transcript, "So for this. Done.")
        try await eventually { socket.closed }
        try unitExpect(!log.all.contains(.lost))
    }

    static func failuresAndLimits() async throws {
        // A refused session explains itself, without leaking anything that looks like a key.
        var socket = SocketFixture(), log = UpdateLog()
        var live = open(socket, log: log)
        socket.reply(#"{"type":"error","error":{"message":"Bad key sk-fixture-secret-123","code":3051}}"#)
        try await eventually { log.all == [.lost] }
        let failure1 = await error(live)
        try unitEqual(failure1 as? TranscriptionError,
                      .request(status: 400, service: "Mistral", message: "Bad key [hidden]"))
        try unitExpect(socket.closed)

        // Dropped while speaking: reported at once, and finishing does not wait.
        socket = SocketFixture(); log = UpdateLog()
        live = open(socket, log: log)
        socket.reply(#"{"type":"session.created"}"#)
        socket.reply(#"{"type":"transcription.text.delta","text":"Half"}"#)
        try await eventually { log.all == [.text("Half")] }
        socket.fail()
        try await eventually { log.all == [.text("Half"), .lost] }
        live.append(Data([1])) // Late audio is harmless.
        let failure2 = await error(live)
        try unitEqual(failure2 as? TranscriptionError, .network)

        // No session, and no transcript after the end of the recording.
        socket = SocketFixture(); log = UpdateLog()
        live = open(socket, limits: .init(connect: 0.05, finish: 5), log: log)
        try await eventually { log.all == [.lost] }
        let failure3 = await error(live)
        try unitEqual(failure3 as? TranscriptionError, .timeout)
        try unitExpect(socket.closed && socket.sent.isEmpty)
        socket = SocketFixture()
        live = open(socket, limits: .init(connect: 5, finish: 0.05))
        socket.reply(#"{"type":"session.created"}"#)
        let failure4 = await error(live)
        try unitEqual(failure4 as? TranscriptionError, .timeout)
        try await eventually { socket.closed }

        // Silence is an answer, not a connection problem.
        socket = SocketFixture()
        live = open(socket)
        socket.reply(#"{"type":"session.created"}"#)
        socket.reply(#"{"type":"transcription.done","text":"  "}"#)
        let failure5 = await error(live)
        try unitEqual(failure5 as? TranscriptionError, .emptyTranscript)
        socket = SocketFixture()
        live = open(socket)
        socket.reply("not json")
        let failure6 = await error(live)
        try unitEqual(failure6 as? TranscriptionError, .invalidResponse)

        // Cancelling closes the connection without reporting a loss.
        socket = SocketFixture(); log = UpdateLog()
        live = open(socket, log: log)
        socket.reply(#"{"type":"session.created"}"#)
        try await eventually { socket.sent.count == 1 }
        live.cancel(); live.cancel()
        try await eventually { socket.closed }
        let cancelled = await error(live)
        try unitExpect(cancelled != nil)
        try unitExpect(log.all.isEmpty && !socket.sent.contains { $0.contains("input_audio.end") })
    }

    static func requestAndConfiguration() async throws {
        let request = try MistralLiveTranscriber.request(endpoint: MistralLiveTranscriber.defaultEndpoint,
                                                         model: .voxtralRealtime, apiKey: " fixture-key\n")
        try unitEqual(request.url?.absoluteString,
            "wss://api.mistral.ai/v1/audio/transcriptions/realtime?model=voxtral-mini-transcribe-realtime-3")
        try unitEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        for (endpoint, key, expected) in [(MistralLiveTranscriber.defaultEndpoint as URL?, " ", TranscriptionError.authentication),
                                          (MistralLiveTranscriber.defaultEndpoint, "a\nb", .authentication),
                                          (nil, "key", .invalidEndpoint),
                                          (URL(string: "https://example.invalid/x"), "key", .invalidEndpoint)] {
            do { _ = try MistralLiveTranscriber.request(endpoint: endpoint, model: .voxtralRealtime, apiKey: key); try unitExpect(false) }
            catch let error as TranscriptionError { try unitEqual(error, expected) }
        }
        try unitEqual(MistralLiveTranscriber.configuredEndpoint(environment: [:]), MistralLiveTranscriber.defaultEndpoint)
        let override = ["VOXA_MISTRAL_REALTIME_URL": "ws://localhost:8766/live"]
        try unitEqual(MistralLiveTranscriber.configuredEndpoint(environment: override), URL(string: "ws://localhost:8766/live"))
        try unitExpect(!TranscriptionClient.usesDefaultEndpoints(environment: override))
        try unitExpect(ModelOption.voxtralRealtime.isLive && ModelOption.allCases.filter(\.isLive).count == 1)
        try unitEqual(ModelOption.voxtralRealtime.provider, .mistral)
        try unitEqual(ModelOption.voxtralRealtime.uploadModel, .voxtralSmallTranscribe)
        for model in ModelOption.allCases where !model.isLive { try unitEqual(model.uploadModel, model) }
    }

    static func webSocketTransport() async throws {
        let service = try LoopbackService()
        defer { service.stop() }
        let endpoint = try await service.endpoint(), log = UpdateLog()
        let live = MistralLiveTranscriber(endpoint: endpoint).start(model: .voxtralRealtime, apiKey: "fixture-key") { log.add($0) }
        live.append(Data([1, 2, 3, 4]))
        try await eventually { log.all == [.text(" Hello")] }
        let transcript = try await live.finish()
        try unitEqual(transcript, "Hello there.")
        try unitEqual(service.key, "Bearer fixture-key")
        try unitEqual(service.messages.count, 3)
        try unitEqual(service.messages.last, #"{"type":"input_audio.end"}"#)

        for (response, expected) in [
            ("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n", TranscriptionError.authentication),
            ("HTTP/1.1 429 Too Many Requests\r\nContent-Length: 0\r\n\r\n", .rateLimited),
            ("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n", .request(status: 403, service: "Mistral"))
        ] {
            let refusing = try LoopbackService(refusal: response)
            defer { refusing.stop() }
            let refused = MistralLiveTranscriber(endpoint: try await refusing.endpoint())
                .start(model: .voxtralRealtime, apiKey: "fixture-key") { _ in }
            let failure7 = await error(refused)
        try unitEqual(failure7 as? TranscriptionError, expected)
        }
    }

    static func sessionShowsWordsAndPastesThem() async throws {
        let f = SessionFixture()
        try unitExpect(f.session.updateSettings(.init(model: .voxtralRealtime, outputMode: .clipboardOnly)))
        try await f.record()
        let live = f.live.recordings[0]
        try unitEqual(live.model, .voxtralRealtime)
        try unitEqual(live.apiKey, "fixture-key")
        try unitEqual(f.session.live, LiveWords(phase: .listening, text: ""))
        f.recorder.onAudio?(Data([7, 8]))
        try unitEqual(live.audio, Data([7, 8]))
        live.update(.text("live")); live.update(.text("live words"))
        try await eventually { f.session.live.text == "live words" }
        f.session.stop()
        try await f.wait("idle")
        try unitEqual(f.output.calls.map(\.0), ["live words"])
        try unitExpect(f.transcriber.calls.isEmpty) // Nothing is uploaded after a live transcript.
        try unitEqual(f.session.live, LiveWords())
        try unitExpect(live.cancelled)
        // Words arriving late must not appear in the next recording.
        try await f.record()
        live.update(.text("stale"))
        try await Task.sleep(nanoseconds: 20_000_000)
        try unitEqual(f.session.live, LiveWords(phase: .listening, text: ""))
        f.session.cancel()
        try await f.wait("idle")
        try unitExpect(f.live.recordings[1].cancelled)
        try unitEqual(f.session.live, LiveWords())
        try unitEqual(f.output.calls.count, 1)
        // Other models never open a live connection.
        try unitExpect(f.session.updateSettings(.init(model: .voxtralSmallTranscribe, outputMode: .clipboardOnly)))
        try await f.record()
        try unitExpect(f.recorder.onAudio == nil)
        try unitEqual(f.session.live.phase, .off)
        f.session.stop(); try await f.wait("idle")
        try unitEqual(f.live.recordings.count, 2)
        await f.session.shutdown()
    }

    static func sessionUploadsWhenTheConnectionFails() async throws {
        let f = SessionFixture()
        try unitExpect(f.session.updateSettings(.init(model: .voxtralRealtime, outputMode: .clipboardOnly)))
        f.live.result = .failure(TranscriptionError.network)
        try await f.record()
        f.live.recordings[0].update(.text("half a"))
        f.live.recordings[0].update(.lost)
        try await eventually { f.session.live.phase == .lost }
        try unitEqual(f.session.live.text, "half a")
        try unitEqual(f.session.state.context != nil, true) // The recording itself goes on.
        f.session.stop()
        try await f.wait("idle")
        try unitEqual(f.transcriber.calls.map(\.1), [.voxtralSmallTranscribe])
        try unitEqual(f.transcriber.calls.map(\.0), [Data([1, 2, 3])])
        try unitEqual(f.output.calls.map(\.0), ["hello world"])
        // When the upload fails too, its reason is the one shown.
        f.transcriber.error = .authentication
        try await f.record(); f.session.stop(); try await f.wait("failed")
        try unitEqual(f.output.calls.count, 1)
        // Silence is not retried.
        f.live.result = .failure(TranscriptionError.emptyTranscript)
        try await f.record(); f.session.stop(); try await f.wait("failed")
        try unitEqual(f.transcriber.calls.count, 2)
        await f.session.shutdown()
    }

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("live: message order, queued speech and accumulated words", protocolOrderAndText),
        ("live: refused, dropped, stalled, silent and cancelled connections", failuresAndLimits),
        ("live: request, endpoint override and model roles", requestAndConfiguration),
        ("live: real WebSocket transport and refused handshakes on localhost", webSocketTransport),
        ("live: session shows the words, then pastes them without an upload", sessionShowsWordsAndPastesThem),
        ("live: session uploads the recording when the connection fails", sessionUploadsWhenTheConnectionFails),
    ]
}

#if !VOXA_STANDALONE_TESTS
final class LiveTranscriptionTests: XCTestCase {
    func testProtocolOrderAndText() async throws { try await LiveTranscriptionChecks.protocolOrderAndText() }
    func testFailuresAndLimits() async throws { try await LiveTranscriptionChecks.failuresAndLimits() }
    func testRequestAndConfiguration() async throws { try await LiveTranscriptionChecks.requestAndConfiguration() }
    func testWebSocketTransport() async throws { try await LiveTranscriptionChecks.webSocketTransport() }
    func testSessionShowsWordsAndPastesThem() async throws { try await LiveTranscriptionChecks.sessionShowsWordsAndPastesThem() }
    func testSessionUploadsWhenTheConnectionFails() async throws { try await LiveTranscriptionChecks.sessionUploadsWhenTheConnectionFails() }
}
#endif
#endif
