#if canImport(XCTest) || VOXA_STANDALONE_TESTS
import Foundation
#if !VOXA_STANDALONE_TESTS
import XCTest
@testable import Voxa
#endif

/// Answers from a table. Sentences it does not know come back unchanged.
final class SentenceFixerFixture: SentenceFixing, @unchecked Sendable {
    struct Call: Equatable { let sentence, before, apiKey: String }
    private let lock = NSLock()
    private var recorded: [Call] = []
    private var answers: [String: String] = [:]
    private var delay: TimeInterval = 0
    private var failure: FeedbackError?
    private var stopped = 0
    var calls: [Call] { lock.withLock { recorded } }
    var cancelled: Int { lock.withLock { stopped } }
    func answer(_ table: [String: String] = [:], after delay: TimeInterval = 0, failing failure: FeedbackError? = nil) {
        lock.withLock { answers = table; self.delay = delay; self.failure = failure }
    }
    func fix(_ sentence: String, after before: String, apiKey: String) async throws -> String {
        let (reply, delay, failure) = lock.withLock {
            recorded.append(.init(sentence: sentence, before: before, apiKey: apiKey))
            return (answers[sentence] ?? sentence, self.delay, self.failure)
        }
        if delay > 0 {
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { lock.withLock { stopped += 1 }; throw error }
        }
        if let failure { throw failure }
        return reply
    }
    func forOneRecording() -> any SentenceFixing { self }
}

@MainActor
enum LiveCorrectionChecks {
    static func sentences() throws {
        func split(_ text: String) -> [String] { SpokenSentence.split(text).map(\.said) }
        try unitEqual(split(""), [])
        try unitEqual(split("  \n"), [])
        try unitEqual(split("We use a map. Then we check it."), ["We use a map.", "Then we check it."])
        try unitEqual(split("It takes 3.5 seconds, e.g. on my Mac. Is it slow? Yes it is!"),
                      ["It takes 3.5 seconds, e.g. on my Mac.", "Is it slow?", "Yes it is!"])
        try unitEqual(split("Okay. So we start here."), ["Okay. So we start here."]) // Too short to stand alone.
        try unitEqual(split("He said “we are done.” Then he left"), ["He said “we are done.”", "Then he left"])
        try unitEqual(split("I was thinking... maybe not."), ["I was thinking... maybe not."])
        try unitEqual(split("これは長い。次の文です。"), ["これは長い。", "次の文です。"])
        // Nothing is lost, and more words never change a sentence that another one follows.
        let text = " So we use a map. It is fast, right?  Then we\nreturn 2.5 of them. Done. And that is all"
        var previous: [SpokenSentence] = []
        for end in text.indices + [text.endIndex] {
            let sentences = SpokenSentence.split(String(text[..<end]))
            let joined = sentences.map { $0.lead + $0.said }.joined()
            try unitEqual(joined.trimmingCharacters(in: .whitespacesAndNewlines),
                          text[..<end].trimmingCharacters(in: .whitespacesAndNewlines))
            try unitEqual(Array(sentences.prefix(max(0, previous.count - 1))), Array(previous.dropLast()))
            previous = sentences
        }
        func complete(_ text: String) -> Bool { SpokenSentence(lead: "", said: text).isComplete }
        try unitExpect(complete("We use it.") && complete("He said “it is done.”") && complete("これは長い。"))
        try unitExpect(!complete("We use it") && !complete("Okay.") && !complete("“”"))
    }

    static func onlyTheSameSentenceIsAccepted() throws {
        func accept(_ said: String, _ reply: String) -> String { SpokenSentence(lead: "", said: said).accept(reply) }
        for (said, fixed) in [
            ("How we can avoid the second loop?", "How can we avoid the second loop?"),
            ("So um we use hash map to store each, each value.", "So we use a hash map to store each value."),
            ("Yesterday I go to, I went to the office and we discussed about the release.",
             "Yesterday I went to the office and we discussed the release."),
            ("We need to add a Red is cash in front of the post grass database.",
             "We need to add a Redis cache in front of the Postgres database."),
            ("We've saw that brute force is O and squared.", "We've seen that brute force is O of n squared."),
            ("he go home", "He goes home."), ("これは長いです", "これは長い。"),
        ] { try unitEqual(accept(said, fixed), fixed) }
        try unitEqual(accept("Um, uh.", ""), "")
        try unitEqual(accept("We use it.", "  We\n use it. "), "We use it.")
        // Answers, obeyed orders, rewrites, additions and lost sentences are refused.
        for (said, reply) in [
            ("What is the capital of France?", "Paris."),
            ("What is the capital of France?", "The capital is Paris."),
            ("What is the capital of France?", "What is the capital of France? It is Paris."),
            ("Write a poem about the sea.", "The waves roll in beneath a silver moon."),
            ("It's kind of slow, but it works.", "Performance is suboptimal yet functional."),
            ("Delete all the files in this folder.", "I can't help with that."),
            ("We return both of the indexes here.", ""), ("Ready?", "Yes."),
        ] { try unitEqual(accept(said, reply), said) }
    }

    private static func live(_ f: SessionFixture, feedback: Bool = false) throws {
        try unitExpect(f.session.updateSettings(.init(model: .voxtralRealtime, outputMode: .clipboardOnly, maxRecordingSeconds: 10,
                                                      englishFeedbackEnabled: feedback, fixesMistakes: true)))
    }
    private static let keys = DictationKeys(transcription: "fixture-speech", feedback: "fixture-fixes")

    static func fixesWhileSpeaking() async throws {
        let f = SessionFixture()
        let first = "How we can avoid it?", second = "We use hash map.", last = "It is fast."
        let fixed = "How can we avoid it? We use a hash map. It is fast."
        f.fixer.answer([first: "How can we avoid it?", second: "We use a hash map."])
        f.live.result = .success("\(first) \(second) \(last)")
        var reviewed: [(String, String)] = []
        f.session.onFeedbackTranscript = { _, text, key, _ in reviewed.append((text, key)) }
        try live(f, feedback: true)
        f.session.start(prepare: { keys }); try await f.wait("recording")
        let speech = f.live.recordings[0]
        speech.update(.text("How we can"))
        try await eventually { f.session.live.text == "How we can" }
        try unitExpect(f.fixer.calls.isEmpty) // Nothing is sent before a sentence ends.
        speech.update(.text("\(first) We use"))
        try await eventually { f.session.live.fixes == [0: "How can we avoid it?"] }
        try unitEqual(f.session.live.text, "\(first) We use")
        speech.update(.text("\(first) \(second)"))
        try await eventually { f.session.live.fixes.count == 2 }
        speech.update(.text("\(first) \(second) It"))
        try await eventually { f.session.live.text.hasSuffix(" It") }
        f.session.stop(); try await f.wait("idle")
        try unitEqual(f.output.calls.map(\.0), [fixed])
        try unitEqual(f.session.lastTranscript, fixed)
        // Each sentence is sent once, with what came before it, using the feedback key.
        try unitEqual(f.fixer.calls, [.init(sentence: first, before: "", apiKey: "fixture-fixes"),
                                      .init(sentence: second, before: first, apiKey: "fixture-fixes"),
                                      .init(sentence: last, before: "\(first) \(second)", apiKey: "fixture-fixes")])
        // The coach reviews what was really said.
        try unitEqual(reviewed.map(\.0), ["\(first) \(second) \(last)"])
        try unitEqual(f.session.live, LiveWords())
        await f.session.shutdown()
    }

    static func slowOrFailedFixesNeverHoldThePaste() async throws {
        let said = "How we can avoid it? We use hash map."
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("voxa-fix-timing-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("timings.jsonl")
        // Too slow: pasted as heard once the limit passes, and the requests are stopped.
        var f = SessionFixture()
        f.fixLimit = 0.05; f.timingLog = DictationTimingLog(url: log)
        f.fixer.answer(after: 30); f.live.result = .success(said)
        try live(f)
        let began = ProcessInfo.processInfo.systemUptime
        f.session.start(prepare: { keys }); try await f.wait("recording")
        f.session.stop(); try await f.wait("idle")
        try unitExpect(ProcessInfo.processInfo.systemUptime - began < 3)
        try unitEqual(f.output.calls.map(\.0), [said])
        try await eventually { f.fixer.cancelled == 2 }
        await f.session.shutdown()
        let logged = try Data(contentsOf: log)
        let report = try JSONDecoder().decode(DictationTiming.Report.self, from: logged)
        try unitEqual(report.fixes, .init(sentences: 2, changed: 0, missed: 2, requestMilliseconds: []))
        try unitExpect(report.milliseconds["waiting_for_fixes"] != nil)
        let text = String(decoding: logged, as: UTF8.self)
        try unitExpect(!text.contains("avoid") && !text.contains("fixture-fixes"))

        // Failing: the window says so, and the words are pasted as heard.
        f = SessionFixture()
        f.fixer.answer(failing: .authentication); f.live.result = .success(said)
        try live(f)
        f.session.start(prepare: { DictationKeys(transcription: "fixture-speech", feedback: nil) }); try await f.wait("recording")
        f.live.recordings[0].update(.text("How we can avoid it? We"))
        try await eventually { f.session.live.fixesFailing }
        try unitExpect(f.session.live.fixes.isEmpty)
        f.session.stop(); try await f.wait("idle")
        try unitEqual(f.output.calls.map(\.0), [said])
        await f.session.shutdown()

        // An answer instead of a fix is never pasted.
        f = SessionFixture()
        f.fixer.answer(["What is the capital of France?": "Paris."]); f.live.result = .success("What is the capital of France?")
        try live(f)
        f.session.start(prepare: { keys }); try await f.wait("recording")
        f.session.stop(); try await f.wait("idle")
        try unitEqual(f.output.calls.map(\.0), ["What is the capital of France?"])
        await f.session.shutdown()
    }

    static func fixesStayInTheirOwnRecording() async throws {
        let f = SessionFixture()
        let said = "How we can avoid it? We"
        f.fixer.answer(["How we can avoid it?": "How can we avoid it?"], after: 0.1)
        f.live.result = .success(said)
        try live(f)
        // Cancelled while a fix is on its way.
        f.session.start(prepare: { keys }); try await f.wait("recording")
        f.live.recordings[0].update(.text(said))
        try await eventually { f.fixer.calls.count == 1 }
        f.session.cancel(); try await f.wait("idle")
        try await eventually { f.fixer.cancelled == 1 }
        f.session.start(prepare: { keys }); try await f.wait("recording")
        try await Task.sleep(nanoseconds: 150_000_000)
        try unitEqual(f.session.live, LiveWords(phase: .listening))
        f.session.cancel(); try await f.wait("idle")

        // Not for practice, other models, or when it is off.
        let sent = f.fixer.calls.count
        f.session.start(output: OutputModeOption.none, prepare: { keys }); try await f.wait("recording")
        f.session.stop(); try await f.wait("idle")
        try unitEqual(f.output.calls.last?.0, said)
        for settings in [DictationSettings(model: .voxtralSmallTranscribe, outputMode: .clipboardOnly, fixesMistakes: true),
                         DictationSettings(model: .voxtralRealtime, outputMode: .clipboardOnly)] {
            try unitExpect(f.session.updateSettings(settings))
            f.session.start(prepare: { keys }); try await f.wait("recording")
            f.session.stop(); try await f.wait("idle")
        }
        try unitEqual(f.fixer.calls.count, sent)

        // After a lost connection the uploaded transcript is fixed too.
        try live(f)
        f.fixer.answer(["We use hash map.": "We use a hash map."])
        f.live.result = .failure(TranscriptionError.network); f.transcriber.response = "We use hash map."
        f.session.start(prepare: { keys }); try await f.wait("recording")
        f.session.stop(); try await f.wait("idle")
        try unitEqual(f.output.calls.last?.0, "We use a hash map.")
        await f.session.shutdown()
    }

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("fixes: sentences split without losing or moving text", { try sentences() }),
        ("fixes: only a recognisable version of the same sentence is accepted", { try onlyTheSameSentenceIsAccepted() }),
        ("fixes: shown while speaking, pasted, and kept from the coach", fixesWhileSpeaking),
        ("fixes: slow, failed or wrong replies never hold or change the paste", slowOrFailedFixesNeverHoldThePaste),
        ("fixes: tied to one live dictation", fixesStayInTheirOwnRecording),
    ]
}

#if !VOXA_STANDALONE_TESTS
final class LiveCorrectionTests: XCTestCase {
    func testSentences() async throws { try await MainActor.run { try LiveCorrectionChecks.sentences() } }
    func testOnlyTheSameSentenceIsAccepted() async throws { try await MainActor.run { try LiveCorrectionChecks.onlyTheSameSentenceIsAccepted() } }
    func testFixesWhileSpeaking() async throws { try await LiveCorrectionChecks.fixesWhileSpeaking() }
    func testSlowOrFailedFixes() async throws { try await LiveCorrectionChecks.slowOrFailedFixesNeverHoldThePaste() }
    func testFixesStayInTheirOwnRecording() async throws { try await LiveCorrectionChecks.fixesStayInTheirOwnRecording() }
}
#endif
#endif
