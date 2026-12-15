import Foundation

/// One recording being transcribed while it is spoken.
protocol LiveTranscribing: AnyObject, Sendable {
    /// Queues 16 kHz mono PCM16 in order. Audio spoken before the connection is ready is kept.
    func append(_ pcm: Data)
    /// Call once all audio has been appended. Returns the whole transcript.
    func finish() async throws -> String
    /// Closes the connection. Safe to call at any time, and more than once.
    func cancel()
}

enum LiveTranscriptionUpdate: Equatable, Sendable {
    /// Everything heard so far.
    case text(String)
    /// The connection is gone. The recording continues and is uploaded when it ends.
    case lost
}

protocol LiveTranscriptionStarting: Sendable {
    func start(model: ModelOption, apiKey: String,
               onUpdate: @escaping @Sendable (LiveTranscriptionUpdate) -> Void) -> any LiveTranscribing
}

/// The text messages of one WebSocket. Closing it ends a pending `receive()` with an error.
protocol LiveSocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

/// Mistral's realtime transcription. The key goes only in the request header; neither it nor any
/// text is logged.
struct MistralLiveTranscriber: LiveTranscriptionStarting {
    static let defaultEndpoint = URL(string: "wss://api.mistral.ai/v1/audio/transcriptions/realtime")!
    /// How long the model listens ahead before writing a word. Mistral's recommended balance.
    static let streamingDelay = 480

    struct Limits: Sendable {
        /// From opening the connection until the service accepts audio.
        var connect: TimeInterval = 10
        /// From the end of the recording until the transcript is complete.
        var finish: TimeInterval = 5
    }

    private let limits: Limits
    private let connect: @Sendable (ModelOption, String) throws -> any LiveSocket

    init(limits: Limits = Limits(), connect: @escaping @Sendable (ModelOption, String) throws -> any LiveSocket) {
        self.limits = limits
        self.connect = connect
    }

    init(endpoint: URL? = Self.defaultEndpoint, limits: Limits = Limits()) {
        self.init(limits: limits) { model, key in
            try WebSocketConnection(request: Self.request(endpoint: endpoint, model: model, apiKey: key))
        }
    }

    /// The transcriber for the running app, honouring the endpoint override used for local testing.
    static func configured(environment: [String: String] = ProcessInfo.processInfo.environment) -> MistralLiveTranscriber {
        MistralLiveTranscriber(endpoint: configuredEndpoint(environment: environment))
    }

    static func configuredEndpoint(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        TranscriptionClient.override(environment["VOXA_MISTRAL_REALTIME_URL"]) ?? defaultEndpoint
    }

    func start(model: ModelOption, apiKey: String,
               onUpdate: @escaping @Sendable (LiveTranscriptionUpdate) -> Void) -> any LiveTranscribing {
        MistralLiveTranscription(limits: limits, connect: { [connect] in try connect(model, apiKey) }, onUpdate: onUpdate)
    }

    static func request(endpoint: URL?, model: ModelOption, apiKey: String) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.utf8.contains(13), !key.utf8.contains(10) else { throw TranscriptionError.authentication }
        guard let endpoint, ["wss", "ws"].contains(endpoint.scheme), endpoint.host != nil,
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw TranscriptionError.invalidEndpoint
        }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "model", value: model.rawValue)]
        guard let url = components.url else { throw TranscriptionError.invalidEndpoint }
        var request = URLRequest(url: url, timeoutInterval: WebSocketConnection.lifetime)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }
}

/// Audio goes out and words come back on one connection, for one recording.
private final class MistralLiveTranscription: LiveTranscribing {
    private let limits: MistralLiveTranscriber.Limits
    private let audio: AsyncStream<Data>.Continuation
    private let work: Task<String, Error>

    init(limits: MistralLiveTranscriber.Limits, connect: @escaping @Sendable () throws -> any LiveSocket,
         onUpdate: @escaping @Sendable (LiveTranscriptionUpdate) -> Void) {
        self.limits = limits
        // Unbounded, so a slow connection loses no speech. The recording limit bounds the total.
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        audio = continuation
        work = Task {
            do {
                return try await Self.run(limits: limits, connect: connect, audio: stream, onUpdate: onUpdate)
            } catch {
                if !Task.isCancelled { onUpdate(.lost) }
                throw error
            }
        }
    }

    func append(_ pcm: Data) { audio.yield(pcm) }

    func finish() async throws -> String {
        audio.finish()
        return try await withTaskCancellationHandler {
            try await Self.limit(limits.finish, onTimeout: { self.cancel() }) { [work] in try await work.value }
        } onCancel: { cancel() }
    }

    func cancel() {
        work.cancel()
        audio.finish()
    }

    deinit { cancel() }

    private static func run(limits: MistralLiveTranscriber.Limits, connect: () throws -> any LiveSocket,
                            audio: AsyncStream<Data>,
                            onUpdate: @escaping @Sendable (LiveTranscriptionUpdate) -> Void) async throws -> String {
        let socket = try connect()
        return try await withTaskCancellationHandler {
            defer { socket.close() }
            // The service refuses anything sent before it announces the session.
            try await limit(limits.connect, onTimeout: { socket.close() }) {
                while true {
                    switch try Event(await socket.receive()) {
                    case .created: return
                    case .failed(let error): throw error
                    default: continue
                    }
                }
            }
            try await socket.send(sessionUpdate)
            return try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    for await pcm in audio {
                        try await socket.send(#"{"type":"input_audio.append","audio":"\#(pcm.base64EncodedString())"}"#)
                    }
                    try Task.checkCancellation()
                    try await socket.send(#"{"type":"input_audio.end"}"#)
                    return nil
                }
                group.addTask {
                    var text = ""
                    while true {
                        switch try Event(await socket.receive()) {
                        case .delta(let new):
                            // Each delta brings its own spacing and never changes earlier text.
                            text += new
                            onUpdate(.text(text))
                        case .done(let transcript): return transcript
                        case .failed(let error): throw error
                        case .created, .other: continue
                        }
                    }
                }
                defer {
                    // Closing first lets the other half stop waiting on the connection.
                    socket.close()
                    group.cancelAll()
                }
                while let result = try await group.next() {
                    guard let transcript = result else { continue } // All audio is sent; keep listening.
                    let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { throw TranscriptionError.emptyTranscript }
                    return text
                }
                throw TranscriptionError.network
            }
        } onCancel: { socket.close() }
    }

    /// The language is left out, so the model detects it as the upload models do.
    private static let sessionUpdate = #"{"type":"session.update","session":{"audio_format":{"encoding":"pcm_s16le","sample_rate":"#
        + "\(Int(AudioWAVEncoder.sampleRate))" + #"},"target_streaming_delay_ms":"# + "\(MistralLiveTranscriber.streamingDelay)}}"

    /// Throws `.timeout` after `seconds`. `onTimeout` must make `work` end, as it is always awaited.
    private static func limit<Value: Sendable>(_ seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void,
                                               _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value?.self) { group in
            group.addTask { try await work() }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            guard let value = first else { onTimeout(); throw TranscriptionError.timeout }
            return value
        }
    }

    private enum Event {
        case created, delta(String), done(String), failed(TranscriptionError), other

        /// Unknown events are ignored, so a service addition cannot break a recording.
        init(_ message: String) throws {
            struct Wire: Decodable { let type: String; let text: String? }
            let data = Data(message.utf8)
            guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw TranscriptionError.invalidResponse }
            switch wire.type {
            case "session.created": self = .created
            case "transcription.text.delta": self = wire.text.map(Event.delta) ?? .other
            case "transcription.done":
                guard let text = wire.text else { throw TranscriptionError.invalidResponse }
                self = .done(text)
            case "error":
                self = .failed(.request(status: 400, service: TranscriptionProvider.mistral.name,
                                        message: TranscriptionClient.serviceMessage(data)))
            default: self = .other
            }
        }
    }
}

/// URLSession's WebSocket, with its failures turned into transcription errors.
final class WebSocketConnection: LiveSocket {
    /// The longest recording, with room to finish. URLSession's own timeouts would otherwise end a
    /// long recording or a long pause; the transcription has its own limits for connecting and finishing.
    static let lifetime: TimeInterval = 3_900
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(request: URLRequest) {
        let configuration = TranscriptionClient.configuration()
        configuration.timeoutIntervalForRequest = Self.lifetime
        configuration.timeoutIntervalForResource = Self.lifetime
        session = URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1_024 * 1_024 // The final message repeats a long transcript.
        task.resume()
    }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw failure(error) }
    }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let text): return text
            case .data(let data): return String(decoding: data, as: UTF8.self)
            @unknown default: throw TranscriptionError.invalidResponse
            }
        } catch { throw failure(error) }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }

    private func failure(_ error: Error) -> Error {
        if let error = error as? TranscriptionError { return error }
        if Task.isCancelled { return CancellationError() }
        // A refused handshake still carries the service's HTTP status.
        switch (task.response as? HTTPURLResponse)?.statusCode {
        case 401?: return TranscriptionError.authentication
        case 429?: return TranscriptionError.rateLimited
        case let status? where status >= 300:
            return TranscriptionError.request(status: status, service: TranscriptionProvider.mistral.name)
        default: return (error as? URLError)?.code == .timedOut ? TranscriptionError.timeout : TranscriptionError.network
        }
    }

    /// A redirect must not silently send this audio to a different destination.
    private final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
