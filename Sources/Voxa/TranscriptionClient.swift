import Foundation

enum TranscriptionError: LocalizedError, Equatable {
    case authentication, rateLimited, network, timeout
    /// `service` names who refused; `message` is that service's own explanation, cleaned for display.
    case request(status: Int, service: String? = nil, message: String? = nil)
    case invalidResponse, emptyTranscript, invalidAudio, invalidEndpoint

    var errorDescription: String? {
        switch self {
        case .authentication: return "Check your transcription API key."
        case .rateLimited: return "Transcription is rate limited. Try again later."
        case .request(let status, let service, let message):
            let name = service ?? "The transcription service"
            if let message { return "\(name) refused the recording (HTTP \(status)): \(message)" }
            if status == 402 {
                return "\(name) needs credits or a payment method on the account that owns this key (HTTP 402)."
            }
            return service.map { "\($0) transcription failed (HTTP \(status))." } ?? "Transcription request failed (HTTP \(status))."
        case .network: return "Could not connect to the transcription service."
        case .timeout: return "The transcription request timed out."
        case .invalidResponse: return "The transcription service returned an invalid response."
        case .emptyTranscript: return "No speech was detected."
        case .invalidAudio: return "There is no recorded audio to transcribe."
        case .invalidEndpoint: return "The transcription service address is invalid."
        }
    }
}

/// Nonisolated async work: multipart assembly and decoding do not run on the UI actor.
/// The key is passed for each request, never persisted or included in error messages.
struct TranscriptionClient: Sendable {
    static let defaultEndpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    /// Mistral accepts the same multipart request and returns the same `text` field.
    static let defaultMistralEndpoint = URL(string: "https://api.mistral.ai/v1/audio/transcriptions")!
    static let timeout: TimeInterval = 60
    private let endpoint: URL?
    private let mistralEndpoint: URL?
    private let session: URLSession

    init(endpoint: URL? = Self.defaultEndpoint, mistralEndpoint: URL? = Self.defaultMistralEndpoint,
         session: URLSession? = nil) {
        self.endpoint = endpoint
        self.mistralEndpoint = mistralEndpoint
        self.session = session ?? URLSession(configuration: Self.configuration())
    }

    /// The client for the running app, honouring the endpoint overrides used for local testing.
    static func configured(environment: [String: String] = ProcessInfo.processInfo.environment) -> TranscriptionClient {
        TranscriptionClient(endpoint: configuredEndpoint(environment: environment),
                            mistralEndpoint: configuredMistralEndpoint(environment: environment))
    }

    static func configuredEndpoint(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        override(environment["VOXA_OPENAI_TRANSCRIPTIONS_URL"]) ?? defaultEndpoint
    }

    static func configuredMistralEndpoint(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        override(environment["VOXA_MISTRAL_TRANSCRIPTIONS_URL"]) ?? defaultMistralEndpoint
    }

    /// True when neither transcription service has been redirected away from its public API.
    static func usesDefaultEndpoints(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        configuredEndpoint(environment: environment) == defaultEndpoint
            && configuredMistralEndpoint(environment: environment) == defaultMistralEndpoint
            && MistralLiveTranscriber.configuredEndpoint(environment: environment) == MistralLiveTranscriber.defaultEndpoint
    }

    /// nil when unset; an unparsable value stays invalid rather than falling back to a real service.
    static func override(_ raw: String?) -> URL?? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return .some(URL(string: raw))
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return config
    }

    func transcribe(_ audio: Data, model: ModelOption, apiKey: String,
                    timing: TranscriptionTiming? = nil) async throws -> String {
        try Task.checkCancellation()
        guard !audio.isEmpty else { throw TranscriptionError.invalidAudio }
        let model = model.uploadModel
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.utf8.contains(13), !key.utf8.contains(10) else { throw TranscriptionError.authentication }
        let target = model.provider == .mistral ? mistralEndpoint : endpoint
        guard let endpoint = target, ["https", "http"].contains(endpoint.scheme), endpoint.host != nil else {
            throw TranscriptionError.invalidEndpoint
        }
        let boundary = "Voxa-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model.rawValue)\r\n".utf8)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        timing?.prepare(audioBytes: audio.count, multipartBytes: body.count)

        let data: Data
        let response: URLResponse
        do {
            // A redirect must not silently send this audio to a different destination.
            (data, response) = try await session.data(for: request, delegate: TranscriptionTaskDelegate(timing: timing))
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut { throw TranscriptionError.timeout }
            throw TranscriptionError.network
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw TranscriptionError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw TranscriptionError.authentication
        case 429: throw TranscriptionError.rateLimited
        default:
            throw TranscriptionError.request(status: http.statusCode, service: model.provider.name,
                                             message: Self.serviceMessage(data))
        }
        struct Response: Decodable { let text: String }
        guard let parsed = try? JSONDecoder().decode(Response.self, from: data) else {
            throw TranscriptionError.invalidResponse
        }
        let text = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranscriptionError.emptyTranscript }
        return text
    }
}

extension TranscriptionClient {
    /// The explanation in an error reply, in the shapes OpenAI (`error.message`) and Mistral
    /// (`message`, or `detail` as text or a list) use. Anything that looks like a key is hidden,
    /// and the text is kept to one short line. Other bodies, such as HTML, are ignored.
    static func serviceMessage(_ data: Data) -> String? {
        guard data.count <= 65_536, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        func text(_ value: Any?) -> String? {
            if let string = value as? String { return string }
            if let nested = value as? [String: Any] { return text(nested["message"]) ?? text(nested["msg"]) ?? text(nested["detail"]) }
            if let list = value as? [Any] { return list.lazy.compactMap(text).first }
            return nil
        }
        guard var message = text(object["error"]) ?? text(object["message"]) ?? text(object["detail"]) else { return nil }
        message = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for pattern in [#"\b(?:sk|key|api[-_]?key)[-_:][A-Za-z0-9_\-*]{6,}"#, #"\b[A-Za-z0-9_\-]{32,}\b"#] {
            message = message.replacingOccurrences(of: pattern, with: "[hidden]", options: [.regularExpression, .caseInsensitive])
        }
        guard !message.isEmpty else { return nil }
        return message.count > 200 ? String(message.prefix(199)) + "…" : message
    }
}

private final class TranscriptionTaskDelegate: NSObject, URLSessionTaskDelegate {
    private let timing: TranscriptionTiming?

    init(timing: TranscriptionTiming?) { self.timing = timing }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didFinishCollecting metrics: URLSessionTaskMetrics) {
        timing?.collect(metrics)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
