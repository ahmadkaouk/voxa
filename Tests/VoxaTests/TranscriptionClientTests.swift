#if canImport(XCTest) || VOXA_STANDALONE_TESTS
import Foundation
import AVFoundation
#if !VOXA_STANDALONE_TESTS
import XCTest
@testable import Voxa
#endif

private final class HTTPFixture: @unchecked Sendable {
    enum Reply { case response(Int, Data), failure(URLError.Code), pending }
    private var stored: Reply
    private let lock = NSLock()
    private var received: [(URLRequest, Data)] = []
    private var stopped = 0
    init(_ reply: Reply) { stored = reply }
    var reply: Reply {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
    var requests: [(URLRequest, Data)] { lock.lock(); defer { lock.unlock() }; return received }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() { lock.lock(); stopped += 1; lock.unlock() }
    func record(_ request: URLRequest) {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                body.append(contentsOf: bytes.prefix(count))
            }
        }
        lock.lock(); received.append((request, body)); lock.unlock()
    }
}

private final class PipelineAudioDevice: AudioCaptureDevice {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    func start(receive: @escaping (AVAudioPCMBuffer) -> Void,
               configurationChanged: @escaping () -> Void,
               interrupted: @escaping () -> Void) throws {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        buffer.frameLength = 4800
        for channel in 0..<2 {
            for frame in 0..<4800 {
                buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 48_000) * 0.5)
            }
        }
        receive(buffer)
    }
    func stop() {}
}

/// Every URL is intercepted, including unexpected ones, so a missing fixture cannot reach a network.
private final class TranscriptionURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var fixtures: [String: HTTPFixture] = [:]
    static func register(_ fixture: HTTPFixture, host: String) {
        lock.lock(); fixtures[host] = fixture; lock.unlock()
    }
    static func remove(host: String) { lock.lock(); fixtures[host] = nil; lock.unlock() }
    private var fixture: HTTPFixture? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return Self.fixtures[request.url?.host ?? ""]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let fixture else { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return }
        fixture.record(request)
        switch fixture.reply {
        case .response(let status, let data):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
        case .pending: break
        }
    }
    override func stopLoading() { fixture?.stop() }
}

@MainActor
enum TranscriptionClientChecks {
    static func feedbackHTTPContract() async throws {
        let response = try FeedbackChecks.reply(corrections: [FeedbackChecks.wire(FeedbackChecks.lesson)])
        let replies: [HTTPFixture.Reply] = [.response(200, response), .response(401, Data()),
                                          .response(429, Data()), .response(500, Data()),
                                          .response(200, Data("{}".utf8)), .failure(.timedOut), .pending]
        for (index, reply) in replies.enumerated() {
            let host = "\(UUID().uuidString.lowercased()).invalid"
            let fixture = HTTPFixture(reply)
            TranscriptionURLProtocol.register(fixture, host: host)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [TranscriptionURLProtocol.self]
            let transport = URLSession(configuration: configuration)
            defer { transport.invalidateAndCancel(); TranscriptionURLProtocol.remove(host: host) }
            let client = FeedbackClient(endpoint: URL(string: "https://\(host)/v1/chat/completions"), service: .openAI,
                                        session: transport)
            let task = Task { try await client.analyze(FeedbackChecks.lesson.original, apiKey: "fixture-key") }
            if index == 6 {
                try await eventually { fixture.requests.count == 1 }
                task.cancel()
            }
            do {
                let finding = try await task.value
                try unitEqual(index, 0)
                try unitEqual(finding.feedback, [FeedbackChecks.lesson])
            } catch {
                switch index {
                case 1: try unitExpect(error as? FeedbackError == .authentication)
                case 2: try unitExpect(error as? FeedbackError == .rateLimited)
                case 3, 5: try unitExpect(error as? FeedbackError == .network)
                case 4: try unitExpect(error as? FeedbackError == .invalidResponse)
                case 6: try unitExpect(error is CancellationError)
                default: throw error
                }
            }
            try unitEqual(fixture.requests.count, 1)
            try unitEqual(fixture.requests[0].0.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
            let body = try JSONSerialization.jsonObject(with: fixture.requests[0].1) as! [String: Any]
            try unitEqual(body["store"] as? Bool, false)
            try unitEqual(body["model"] as? String, "gpt-6-luna")
            try unitEqual(body["reasoning_effort"] as? String, "low")
            try unitExpect(body["temperature"] == nil)
        }
    }

    private static func withClient(_ reply: HTTPFixture.Reply,
                                   body: (TranscriptionClient, HTTPFixture) async throws -> Void) async throws {
        let host = "\(UUID().uuidString.lowercased()).invalid"
        let fixture = HTTPFixture(reply)
        TranscriptionURLProtocol.register(fixture, host: host)
        let config = TranscriptionClient.configuration()
        config.protocolClasses = [TranscriptionURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); TranscriptionURLProtocol.remove(host: host) }
        try await body(TranscriptionClient(endpoint: URL(string: "https://\(host)/v1/audio/transcriptions")!, session: session), fixture)
    }

    static func multipartAndSuccess() async throws {
        let wav = Data([82, 73, 70, 70, 0, 255, 13, 10, 0, 128])
        try await withClient(.response(200, Data("{\"text\":\"  Bonjour 世界 🌍 \\n\",\"languages\":[\"fr\"]}".utf8))) { client, fixture in
            let text = try await client.transcribe(wav, model: .gptTranscribe, apiKey: "fixture-only-key")
            try unitEqual(text, "Bonjour 世界 🌍")
            try unitEqual(fixture.requests.count, 1)
            let (request, body) = fixture.requests[0]
            try unitEqual(request.httpMethod, "POST")
            try unitEqual(request.url?.path, "/v1/audio/transcriptions")
            try unitEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-only-key")
            try unitEqual(request.timeoutInterval, 60)
            let type = request.value(forHTTPHeaderField: "Content-Type")!
            try unitExpect(type.hasPrefix("multipart/form-data; boundary=Voxa-"))
            let boundary = String(type.split(separator: "=").last!)
            var expected = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-transcribe\r\n".utf8)
            expected.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
            expected.append(wav)
            expected.append(Data("\r\n--\(boundary)--\r\n".utf8))
            try unitEqual(body, expected)
        }
        let config = TranscriptionClient.configuration()
        try unitEqual(config.timeoutIntervalForResource, 60)
        try unitExpect(config.urlCache == nil && config.urlCredentialStorage == nil && config.httpCookieStorage == nil)
        try unitExpect(!config.waitsForConnectivity)
    }

    static func mistralRouting() async throws {
        let openAIHost = "\(UUID().uuidString.lowercased()).invalid", mistralHost = "\(UUID().uuidString.lowercased()).invalid"
        let openAI = HTTPFixture(.response(200, Data("{\"text\":\"from openai\"}".utf8)))
        let mistral = HTTPFixture(.response(200, Data("{\"text\":\" from mistral \",\"language\":\"en\",\"segments\":[]}".utf8)))
        TranscriptionURLProtocol.register(openAI, host: openAIHost)
        TranscriptionURLProtocol.register(mistral, host: mistralHost)
        let config = TranscriptionClient.configuration()
        config.protocolClasses = [TranscriptionURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            TranscriptionURLProtocol.remove(host: openAIHost); TranscriptionURLProtocol.remove(host: mistralHost)
        }
        let client = TranscriptionClient(endpoint: URL(string: "https://\(openAIHost)/v1/audio/transcriptions")!,
                                         mistralEndpoint: URL(string: "https://\(mistralHost)/v1/audio/transcriptions")!,
                                         session: session)
        try unitEqual(try await client.transcribe(Data([1, 2]), model: .voxtralSmallTranscribe, apiKey: "fixture-mistral"),
                      "from mistral")
        try unitEqual(openAI.requests.count, 0)
        try unitEqual(mistral.requests.count, 1)
        let (request, body) = mistral.requests[0]
        try unitEqual(request.url?.path, "/v1/audio/transcriptions")
        try unitEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-mistral")
        try unitExpect(body.range(of: Data("name=\"model\"\r\n\r\nvoxtral-small-transcribe-3-0\r\n".utf8)) != nil)
        try unitEqual(try await client.transcribe(Data([1]), model: .gptTranscribe, apiKey: "fixture-openai"), "from openai")
        try unitEqual(openAI.requests.count, 1)
        try unitEqual(mistral.requests.count, 1)
        let unset = TranscriptionClient(endpoint: URL(string: "https://\(openAIHost)/v1/audio/transcriptions")!,
                                        mistralEndpoint: nil, session: session)
        do { _ = try await unset.transcribe(Data([1]), model: .voxtralSmallTranscribe, apiKey: "fixture-mistral"); try unitExpect(false) }
        catch { try unitEqual(error as? TranscriptionError, .invalidEndpoint) }
        try unitEqual(openAI.requests.count, 1) // never falls back to the other provider
        // A refusal names the service and passes on its own explanation, in Mistral's shapes too.
        for (body, message) in [(#"{"object":"error","message":"No credits left in this\n workspace.","type":"payment_required"}"#,
                                 Optional("No credits left in this workspace.")),
                                (#"{"detail":[{"msg":"Payment required"}]}"#, "Payment required"),
                                ("", nil)] {
            mistral.reply = .response(402, Data(body.utf8))
            do { _ = try await client.transcribe(Data([1]), model: .voxtralSmallTranscribe, apiKey: "fixture-mistral"); try unitExpect(false) }
            catch { try unitEqual(error as? TranscriptionError, .request(status: 402, service: "Mistral", message: message)) }
        }
        try unitEqual(TranscriptionError.request(status: 402, service: "Mistral").errorDescription,
            "Mistral needs credits or a payment method on the account that owns this key (HTTP 402).")
        try unitEqual(TranscriptionError.request(status: 402, service: "Mistral", message: "No credits.").errorDescription,
            "Mistral refused the recording (HTTP 402): No credits.")
        // Keys quoted back in an error never reach the screen, and long text is cut to one line.
        try unitEqual(TranscriptionClient.serviceMessage(Data(#"{"message":"Bad key sk-proj-abcdef123456 for org"}"#.utf8)),
                      "Bad key [hidden] for org")
        try unitEqual(TranscriptionClient.serviceMessage(Data(#"{"message":"\#(String(repeating: "a ", count: 150))"}"#.utf8))?.count, 200)
        try unitEqual(ModelOption.voxtralSmallTranscribe.provider, .mistral)
        try unitEqual(ModelOption.gptTranscribe.provider, .openAI)
        try unitEqual(ModelOption.gpt4oMiniTranscribe.provider, .openAI)
    }

    static func responseErrors() async throws {
        let cases: [(Int, String, TranscriptionError)] = [
            (401, "secret body must not be shown", .authentication), (403, "", .authentication),
            (429, "", .rateLimited), (400, "", .request(status: 400, service: "OpenAI")),
            (500, "<html>Bad gateway</html>", .request(status: 500, service: "OpenAI")),
            (307, "", .request(status: 307, service: "OpenAI")),
            (400, #"{"error":{"message":"Invalid file format.","type":"invalid_request_error"}}"#,
             .request(status: 400, service: "OpenAI", message: "Invalid file format.")), (200, "not JSON", .invalidResponse),
            (200, "{}", .invalidResponse), (200, "{\"text\":\" \\n\"}", .emptyTranscript),
        ]
        for (status, data, expected) in cases {
            try await withClient(.response(status, Data(data.utf8))) { client, fixture in
                do { _ = try await client.transcribe(Data([1]), model: .gptTranscribe, apiKey: "fixture-key"); try unitExpect(false) }
                catch { try unitEqual(error as? TranscriptionError, expected) }
                try unitEqual(fixture.requests.count, 1) // no automatic retries
            }
        }
    }

    static func transportAndValidation() async throws {
        for (code, expected) in [(URLError.timedOut, TranscriptionError.timeout), (.notConnectedToInternet, .network)] {
            try await withClient(.failure(code)) { client, fixture in
                do { _ = try await client.transcribe(Data([1]), model: .gptTranscribe, apiKey: "fixture-key"); try unitExpect(false) }
                catch { try unitEqual(error as? TranscriptionError, expected) }
                try unitEqual(fixture.requests.count, 1)
            }
        }
        try await withClient(.failure(.badURL)) { client, fixture in
            for key in ["", " \n", "bad\r\nheader"] {
                do { _ = try await client.transcribe(Data([1]), model: .gptTranscribe, apiKey: key); try unitExpect(false) }
                catch { try unitEqual(error as? TranscriptionError, .authentication) }
            }
            do { _ = try await client.transcribe(Data(), model: .gptTranscribe, apiKey: "fixture-key"); try unitExpect(false) }
            catch { try unitEqual(error as? TranscriptionError, .invalidAudio) }
            try unitEqual(fixture.requests.count, 0)
        }
        let invalid = TranscriptionClient(endpoint: URL(string: "file:///tmp/not-a-service")!)
        do { _ = try await invalid.transcribe(Data([1]), model: .gptTranscribe, apiKey: "fixture-key"); try unitExpect(false) }
        catch { try unitEqual(error as? TranscriptionError, .invalidEndpoint) }
    }

    static func cancellation() async throws {
        try await withClient(.pending) { client, fixture in
            let request = Task { try await client.transcribe(Data([1]), model: .gptTranscribe, apiKey: "fixture-key") }
            try await eventually { fixture.requests.count == 1 }
            request.cancel()
            do { _ = try await request.value; try unitExpect(false) }
            catch { try unitExpect(error is CancellationError) }
            try await eventually { fixture.stopCount == 1 }
        }
    }

    static func integratedPipeline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("voxa-network-timing-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let logURL = directory.appendingPathComponent("timings.jsonl")
        try await withClient(.response(200, Data("{\"text\":\"Fixture dictation\"}".utf8))) { client, fixture in
            let recorder = AudioRecorder(makeDevice: { PipelineAudioDevice() })
            var copied: String?
            let output = TranscriptOutput(copy: { copied = $0; return true })
            let session = DictationSession(settings: .init(outputMode: .clipboardOnly), recorder: recorder,
                                           transcriber: client, output: output, timingLog: DictationTimingLog(url: logURL))
            session.start(prepare: { DictationKeys("fixture-key") })
            try await eventually { if case .recording = session.state { return true }; return false }
            session.stop()
            try await eventually { !session.state.isBusy }
            try unitEqual(session.state, .idle)
            try unitEqual(session.lastOutcome, .copied)
            try unitEqual(copied, "Fixture dictation")
            try unitEqual(fixture.requests.count, 1)
            let body = fixture.requests[0].1
            let header = Data("Content-Type: audio/wav\r\n\r\n".utf8)
            guard let range = body.range(of: header) else { try unitExpect(false); return }
            let wav = body[range.upperBound..<(range.upperBound + 3244)]
            try unitEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
            try unitEqual(await recorder.snapshot().phase, .idle) // completed WAV cache was released
            await session.shutdown()
            let logged = try Data(contentsOf: logURL)
            let report = try JSONDecoder().decode(DictationTiming.Report.self, from: logged)
            try unitEqual(report.outcome, .completed)
            try unitEqual(report.transcription?.audioBytes, 3244)
            try unitEqual(report.transcription?.multipartBytes, body.count)
            // This intercepted request never establishes TLS; unavailable phases stay absent.
            for transaction in report.transcription?.transactions ?? [] {
                try unitExpect(transaction.milliseconds["tls"] == nil)
            }
            let json = String(decoding: logged, as: UTF8.self)
            for privateValue in ["fixture-key", "Fixture dictation", fixture.requests[0].0.url!.absoluteString,
                                 "Authorization", "Content-Disposition", "RIFF"] {
                try unitExpect(!json.contains(privateValue))
            }
        }
    }

    /// Claude gets the same request in its own shape, and its reply reaches the same parser.
    static func claudeFeedbackContract() async throws {
        let content = try FeedbackClient.structuredContent(FeedbackChecks.reply(corrections: [FeedbackChecks.wire(FeedbackChecks.lesson)]))
        func claudeReply(_ stop: String, text: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "type": "message", "role": "assistant", "model": "claude-opus-5-5", "stop_reason": stop,
                "content": [["type": "thinking", "thinking": "", "signature": "sig"], ["type": "text", "text": text]]])
        }
        let cases: [(HTTPFixture.Reply, FeedbackError?)] = [
            (.response(200, try claudeReply("end_turn", text: String(decoding: content, as: UTF8.self))), nil),
            (.response(200, try claudeReply("max_tokens", text: "{")), .incompleteResponse),
            (.response(200, try claudeReply("refusal", text: "")), .invalidResponse),
            (.response(400, Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low."}}"#.utf8)),
             .service(name: "Claude", status: 400, message: "Your credit balance is too low.")),
            (.response(401, Data(#"{"type":"error","error":{"message":"invalid x-api-key"}}"#.utf8)), .authentication),
            (.response(529, Data(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#.utf8)), .network),
        ]
        for (reply, expected) in cases {
            let host = "\(UUID().uuidString.lowercased()).invalid"
            let fixture = HTTPFixture(reply)
            TranscriptionURLProtocol.register(fixture, host: host)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [TranscriptionURLProtocol.self]
            let transport = URLSession(configuration: configuration)
            defer { transport.invalidateAndCancel(); TranscriptionURLProtocol.remove(host: host) }
            let client = FeedbackClient(endpoint: nil, anthropicEndpoint: URL(string: "https://\(host)/v1/messages"),
                                        service: .anthropic, claudeModel: .sonnet, session: transport)
            do {
                let analysis = try await client.analyze(FeedbackChecks.lesson.original, apiKey: "fixture-claude")
                try unitExpect(expected == nil)
                try unitEqual(analysis.feedback, [FeedbackChecks.lesson])
            } catch { try unitEqual(error as? FeedbackError, expected) }
            try unitEqual(fixture.requests.count, 1)
            let request = fixture.requests[0].0
            try unitEqual(request.url?.path, "/v1/messages")
            try unitEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-claude")
            try unitExpect(request.value(forHTTPHeaderField: "Authorization") == nil)
            try unitEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
            try unitEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
            let body = try JSONSerialization.jsonObject(with: fixture.requests[0].1) as! [String: Any]
            try unitEqual(Set(body.keys), ["model", "max_tokens", "system", "messages", "output_config", "fallbacks"])
            try unitEqual(body["model"] as? String, "claude-sonnet-5-5")
            try unitEqual(body["fallbacks"] as? String, "default")
            let system = (body["system"] as! [[String: Any]])[0]
            try unitEqual(system["text"] as? String, FeedbackClient.instructions)
            try unitEqual(system["cache_control"] as? [String: String], ["type": "ephemeral"])
            let user = (body["messages"] as! [[String: Any]])[0]
            let input = try JSONSerialization.jsonObject(with: Data((user["content"] as! String).utf8)) as! [String: Any]
            try unitEqual(input["transcript"] as? String, FeedbackChecks.lesson.original)
            let output = body["output_config"] as! [String: Any]
            try unitEqual(output["effort"] as? String, "low")
            let format = output["format"] as! [String: Any]
            try unitEqual(format["type"] as? String, "json_schema")
            // Claude takes anyOf where the OpenAI schema lists several types.
            let schema = String(decoding: try JSONSerialization.data(withJSONObject: format["schema"]!), as: UTF8.self)
            try unitExpect(!schema.contains(#""type":["#))
        }
        // The other requests share the translation: a second try and a practice check.
        for body in [try RetryClient.requestBody(first: "a", fixes: [FeedbackChecks.lesson], second: "b"),
                     try PracticeClient.checkBody("x", item: CoachChecks.items[0], habit: CoachChecks.habit)] {
            let claude = try JSONSerialization.jsonObject(with: FeedbackClient.anthropicBody(fromChat: body)) as! [String: Any]
            let text = String(decoding: try JSONSerialization.data(withJSONObject: claude), as: UTF8.self)
            try unitExpect(!text.contains(#""type":["#) && text.contains(#""anyOf""#))
        }
        // Sentence fixes always use Haiku, and keep the service their recording started with.
        let host = "\(UUID().uuidString.lowercased()).invalid"
        let fixture = HTTPFixture(.response(200, try claudeReply("end_turn", text: #"{"fixed":"How can we avoid it?"}"#)))
        TranscriptionURLProtocol.register(fixture, host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TranscriptionURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel(); TranscriptionURLProtocol.remove(host: host) }
        let chosen = FeedbackServiceSetting.shared.current
        defer { FeedbackServiceSetting.shared.current = chosen }
        FeedbackServiceSetting.shared.current = .anthropic
        let fixer = SentenceFixClient(client: FeedbackClient(endpoint: URL(string: "https://\(host)/openai"),
            anthropicEndpoint: URL(string: "https://\(host)/v1/messages"), claudeModel: .haiku, session: transport)).forOneRecording()
        FeedbackServiceSetting.shared.current = .openAI
        let fixed = try await fixer.fix("How we can avoid it?", after: "It is slow.", apiKey: "fixture-claude")
        try unitEqual(fixed, "How can we avoid it?")
        try unitEqual(fixture.requests.map { $0.0.url?.path }, ["/v1/messages"])
        let sent = try JSONSerialization.jsonObject(with: fixture.requests[0].1) as! [String: Any]
        try unitEqual(sent["model"] as? String, "claude-haiku-5-5")
        try unitExpect(sent["fallbacks"] == nil)
        try unitEqual((sent["system"] as! [[String: Any]])[0]["text"] as? String, SentenceFixClient.instructions)
        let message = (sent["messages"] as! [[String: Any]])[0]["content"] as! String
        try unitEqual(try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: String],
                      ["before": "It is slow.", "sentence": "How we can avoid it?"])
        // Haiku 5.5 has no server-side fallback, so neither the field nor its beta is sent.
        let chat = try RetryClient.requestBody(first: "a", fixes: [FeedbackChecks.lesson], second: "b")
        let haiku = try JSONSerialization.jsonObject(with: FeedbackClient.anthropicBody(fromChat: chat, model: .haiku)) as! [String: Any]
        try unitEqual(haiku["model"] as? String, "claude-haiku-5-5")
        try unitExpect(haiku["fallbacks"] == nil)
        let opus = try JSONSerialization.jsonObject(with: FeedbackClient.anthropicBody(fromChat: chat, model: .opus)) as! [String: Any]
        try unitEqual(opus["fallbacks"] as? String, "default")
        try unitEqual(ClaudeModel.fromRawOrDefault("unknown"), .sonnet)
        try unitEqual(FeedbackService.fromRawOrDefault("anthropic"), .anthropic)
        try unitEqual(FeedbackService.fromRawOrDefault("unknown"), .openAI)
        try unitEqual(FeedbackService.anthropic.keyProvider.environmentVariable, "ANTHROPIC_API_KEY")
    }

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("feedback: HTTP contract, authentication, rate limits, timeout and cancellation", feedbackHTTPContract),
        ("feedback: Claude request shape, reply translation and its own error messages", claudeFeedbackContract),
        ("transcription: multipart bytes, Unicode response and request limits", multipartAndSuccess),
        ("transcription: Voxtral goes to Mistral with its own key, GPT models to OpenAI", mistralRouting),
        ("transcription: HTTP, malformed and empty responses without retries", responseErrors),
        ("transcription: transport failures and input validation", transportAndValidation),
        ("transcription: URLSession cancellation", cancellation),
        ("pipeline: native recorder through URLSession and serialized output", integratedPipeline),
    ]
}

#if !VOXA_STANDALONE_TESTS
final class TranscriptionClientTests: XCTestCase {
    func testFeedbackHTTPContract() async throws { try await TranscriptionClientChecks.feedbackHTTPContract() }
    func testClaudeFeedbackContract() async throws { try await TranscriptionClientChecks.claudeFeedbackContract() }
    func testMultipartAndSuccess() async throws { try await TranscriptionClientChecks.multipartAndSuccess() }
    func testMistralRouting() async throws { try await TranscriptionClientChecks.mistralRouting() }
    func testResponseErrors() async throws { try await TranscriptionClientChecks.responseErrors() }
    func testTransportAndValidation() async throws { try await TranscriptionClientChecks.transportAndValidation() }
    func testCancellation() async throws { try await TranscriptionClientChecks.cancellation() }
    func testIntegratedPipeline() async throws { try await TranscriptionClientChecks.integratedPipeline() }
}
#endif
#endif
