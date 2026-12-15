#if canImport(XCTest) || VOXA_STANDALONE_TESTS
import Foundation
#if !VOXA_STANDALONE_TESTS
import XCTest
@testable import Voxa
#endif

@MainActor
private final class PracticeRecorderFixture: DictationRecording {
    var current = AudioRecorderSnapshot()
    var starts = 0
    var stops = 0
    var cancels = 0
    var limit: TimeInterval?
    var failed = false
    var startGate: PipelineGate?
    func start(id: UUID, limit: TimeInterval, onAudio: (@Sendable (Data) -> Void)?) async throws {
        starts += 1; self.limit = limit
        current = AudioRecorderSnapshot(id: id, phase: .starting)
        await startGate?.wait()
        if failed { throw AudioRecorderError.microphonePermission }
        guard current.id == id, current.phase != .idle else { throw AudioRecorderError.cancelled }
        current.phase = .recording
    }
    func stop(id: UUID) async throws -> Data { stops += 1; return Data([1, 2, 3]) }
    func cancel(id: UUID) async { cancels += 1; if current.id == id { current.phase = .idle } }
    func snapshot() async -> AudioRecorderSnapshot { current }
}

@MainActor
private final class PracticeTranscriberFixture: DictationTranscribing {
    var calls = 0
    var text = "Can we avoid the extra pass?"
    var gate: PipelineGate?
    func transcribe(_ audio: Data, model: ModelOption, apiKey: String, timing: TranscriptionTiming?) async throws -> String {
        calls += 1; await gate?.wait(); return text
    }
}

@MainActor
private final class PracticeCoachFixture: PracticeCoaching {
    var items = CoachChecks.items
    var outcome: PracticeCheck.Outcome = .right
    var failItems = false
    var gate: PipelineGate?
    var requests = 0
    var checked: [String] = []
    func items(for habit: Habit, apiKey: String) async throws -> [PracticeItem] {
        requests += 1
        if failItems { throw FeedbackError.network }
        return items
    }
    func check(_ said: String, item: PracticeItem, habit: Habit, apiKey: String) async throws -> PracticeCheck {
        checked.append(said)
        let result = PracticeCheck(outcome: outcome, better: outcome == .almost ? item.answer : nil, why: "Because of the rule.")
        await gate?.wait()
        return result
    }
}

@MainActor
private final class PracticeFixture {
    let recorder = PracticeRecorderFixture()
    let transcriber = PracticeTranscriberFixture()
    let coach = PracticeCoachFixture()
    var time = 0.0
    var preparations: [Bool] = []
    var permissionGate: PipelineGate?
    var finished = 0
    lazy var session: PracticeSession = {
        let value = PracticeSession(recorder: recorder, transcriber: transcriber, coach: coach,
            clock: DictationClock(now: { [unowned self] in self.time }, pause: { _ in
                try await Task.sleep(nanoseconds: 1_000_000)
            }))
        value.prepare = { [unowned self] microphone in
            self.preparations.append(microphone)
            await self.permissionGate?.wait()
            return PracticeCredentials(apiKey: "fixture", model: .gptTranscribe)
        }
        value.onFinished = { [unowned self] in self.finished += 1 }
        return value
    }()

    func open() async throws {
        try unitExpect(session.open(CoachChecks.habit))
        try await eventually { self.session.phase == .ready }
    }
    func answer(_ text: String = "Can we avoid the extra pass?") async throws {
        session.submitTyped(text)
        try await eventually { self.session.phase == .result }
    }
}

@MainActor
enum CoachChecks {
    static let articles = HabitTag(id: nil, title: "Missing a / the", rule: "Say a for one of many.")
    static let articlesID = "missing-a-the"
    static let also = HabitTag(id: nil, title: "Where “also” goes", rule: "Also comes after can.")
    static let alsoID = "where-also-goes"
    static let habit = Habit(id: "word-order-in-questions", title: "Word order in questions",
        rule: "In a question, can comes before we.",
        examples: [.init(said: "How we can avoid this?", better: "How can we avoid this?", date: Date(timeIntervalSince1970: 1_800_000_000))],
        firstSeen: Date(timeIntervalSince1970: 1_800_000_000), fixedAt: nil)
    static let items = [
        PracticeItem(kind: .sayItRight, label: "Say it right", prompt: "Why we need two pointers here?", answer: "Why do we need two pointers here?"),
        PracticeItem(kind: .change, label: "Ask it as a yes/no question", prompt: "We can avoid the extra pass.", answer: "Can we avoid the extra pass?"),
        PracticeItem(kind: .change, label: "Ask it as a yes/no question", prompt: "The array is already sorted.", answer: "Is the array already sorted?"),
        PracticeItem(kind: .change, label: "Ask how", prompt: "We handle duplicates.", answer: "How do we handle duplicates?"),
        PracticeItem(kind: .use, label: "Use it", prompt: "Ask a teammate what this function returns.", answer: "What does this function return?"),
    ]

    static func slip(_ tag: HabitTag?, _ said: String = "use hash map", _ better: String = "use a hash map") -> CoachFinding {
        CoachFinding(said: said, better: better, tag: tag)
    }

    // MARK: Habits

    static func habitsFocusAndRetirement() throws {
        var document = CoachDocument()
        var minute = 0
        func dictate(_ findings: [CoachFinding] = [], used: [String] = []) {
            minute += 1
            document.ingest(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60),
                            words: 100, seconds: 30, findings: findings, used: used)
        }
        // One correction is remembered, so the model can recognise it, but is not yet a habit to show.
        dictate([slip(articles)])
        try unitEqual(document.habits.map(\.id), [articlesID])
        try unitExpect(document.active.isEmpty && document.currentFocus == nil)
        try unitEqual(document.hints().map(\.id), [articlesID])
        // Corrected twice: a habit, and with nothing else to work on, the focus.
        dictate([slip(articles)])
        try unitEqual(document.active.map(\.id), [articlesID])
        try unitEqual(document.currentFocus?.id, articlesID)
        try unitEqual(document.habit(articlesID)?.examples.count, 1) // The same excerpt is kept once.
        // A known id keeps the habit's own name; an invented id falls back to the title.
        dictate([slip(HabitTag(id: articlesID, title: "Renamed by the model", rule: "Other"), "return index", "return the index")])
        try unitEqual(document.habit(articlesID)?.title, articles.title)
        try unitEqual(document.habit(articlesID)?.examples.map(\.said), ["return index", "use hash map"])
        dictate([slip(HabitTag(id: "made-up", title: also.title, rule: also.rule), "also can sort", "can also sort")])
        try unitEqual(document.habits.map(\.id), [articlesID, alsoID])
        // A malformed tag and an untagged fix still count as mistakes, without creating habits.
        dictate([slip(HabitTag(id: nil, title: " ", rule: "")), slip(nil)])
        try unitEqual(document.habits.count, 2)
        try unitEqual(document.records.first?.mistakes, 2)
        try unitExpect(document.records.first?.slipped.isEmpty == true)
        // Only the newest few excerpts are kept.
        for index in 0..<7 { dictate([slip(articles, "store in set \(index)", "store in a set \(index)")]) }
        try unitEqual(document.habit(articlesID)?.examples.count, Habit.exampleLimit)
        try unitEqual(document.habit(articlesID)?.examples.first?.said, "store in set 6")
        try unitEqual(document.slips(for: articlesID), 10)
        // Clean uses are judged dictations; ones that never touched the habit are not.
        for _ in 0..<4 { dictate(used: [articlesID, "nobody-has-this"]) }
        dictate()
        try unitEqual(document.streak(for: articlesID), 4)
        try unitEqual(document.strip(for: articlesID), Array(repeating: false, count: 6) + Array(repeating: true, count: 4))
        try unitExpect(document.records.allSatisfy { !$0.clean.contains("nobody-has-this") })
        // A slip breaks the run; five clean in a row retire the habit.
        dictate([slip(articles)], used: [articlesID])
        try unitEqual(document.streak(for: articlesID), 0)
        try unitExpect(document.records.first?.clean.isEmpty == true) // Slipped wins over used.
        for _ in 0..<CoachDocument.goal - 1 { dictate(used: [articlesID]) }
        try unitExpect(document.habit(articlesID)?.fixedAt == nil)
        dictate(used: [articlesID])
        try unitExpect(document.habit(articlesID)?.fixedAt != nil)
        try unitExpect(document.active.isEmpty && document.currentFocus == nil)
        try unitEqual(document.fixed.map(\.id), [articlesID])
        // Retired habits are still sent, so a relapse reopens them.
        try unitEqual(document.hints().map(\.id), [alsoID, articlesID])
        dictate([slip(articles)])
        try unitExpect(document.habit(articlesID)?.fixedAt == nil)
        try unitEqual(document.currentFocus?.id, articlesID)
        // The speaker's own choice wins while that habit is open, then the coach picks again.
        dictate([slip(also, "also will work", "will also work")])
        document.focus = alsoID
        try unitEqual(document.currentFocus?.id, alsoID)
        try unitEqual(document.active.map(\.id), [alsoID, articlesID])
        for _ in 0..<CoachDocument.goal { dictate(used: [alsoID]) }
        try unitExpect(document.focus == nil)
        try unitEqual(document.currentFocus?.id, articlesID)
        // Nothing is counted twice, and silence is not a dictation.
        let count = document.records.count, known = document.records[0].id
        document.ingest(id: known, date: Date(), words: 100, seconds: 1, findings: [slip(articles)], used: [])
        document.ingest(id: UUID(), date: Date(), words: 0, seconds: 1, findings: [], used: [])
        try unitEqual(document.records.count, count)
        // The request stays small however many habits there are.
        for index in 0..<30 { dictate([slip(HabitTag(id: nil, title: "Habit number \(index)", rule: ""), "x \(index)", "y \(index)")]) }
        try unitEqual(document.hints().count, 16)
        try unitExpect(document.isValid)
    }

    static func progressRatesAndTrends() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))! // A Wednesday.
        let day: TimeInterval = 86_400
        var document = CoachDocument()
        func add(daysAgo: Double, words: Int, mistakes: Int, seconds: Double = 90, slipped: [String] = [], clean: [String] = []) {
            document.records.append(CoachRecord(id: UUID(), date: now.addingTimeInterval(-daysAgo * day), words: words,
                                               seconds: seconds, mistakes: mistakes, slipped: slipped, clean: clean))
            document.records.sort { $0.date > $1.date }
        }
        add(daysAgo: 0.5, words: 120, mistakes: 3)
        add(daysAgo: 1, words: 80, mistakes: 3)
        add(daysAgo: 8, words: 40, mistakes: 4)  // Too little speech to mean anything.
        add(daysAgo: 15, words: 100, mistakes: 5)
        let weeks = document.weeks(3, now: now, calendar: calendar)
        try unitEqual(weeks.map(\.rate), [5.0, nil, 3.0])
        try unitEqual(weeks.last?.start, calendar.date(from: DateComponents(year: 2026, month: 11, day: 23)))
        try unitEqual(document.minutesSpoken(since: weeks[2].start), 3)
        try unitEqual(document.minutesSpoken(since: weeks[0].start), 6)
        document.recordPractice(at: now.addingTimeInterval(-day))
        document.recordPractice(at: now.addingTimeInterval(-9 * day))
        try unitEqual(document.practiceSessions(since: weeks[2].start), 1)
        try unitExpect(document.weeks(0, now: now, calendar: calendar).isEmpty)

        // The last four weeks against the four before them, in slips per 1,000 words.
        func trend(before: Int, latest: Int, clean: Int = 0) -> (before: Double?, now: Double?, trend: CoachTrend) {
            document = CoachDocument()
            for index in 0..<4 { add(daysAgo: 30 + Double(index), words: 100, mistakes: 1, slipped: index < before ? ["h"] : []) }
            for index in 0..<4 { add(daysAgo: 10 + Double(index), words: 100, mistakes: 1, slipped: index < latest ? ["h"] : []) }
            for index in 0..<clean { add(daysAgo: 0.1 * Double(index + 1), words: 100, mistakes: 0, clean: ["h"]) }
            return document.trend(for: "h", now: now, calendar: calendar)
        }
        let better = trend(before: 4, latest: 1)
        try unitEqual(better.before, 10); try unitEqual(better.now, 2.5); try unitEqual(better.trend, .better)
        try unitEqual(trend(before: 2, latest: 2).trend, .same)
        try unitEqual(trend(before: 1, latest: 3).trend, .worse)
        try unitEqual(trend(before: 3, latest: 3, clean: 3).trend, .almostFixed)
        document = CoachDocument()
        add(daysAgo: 2, words: 500, mistakes: 1, slipped: ["h"])
        try unitEqual(document.trend(for: "h", now: now, calendar: calendar).trend, .new)
        try unitExpect(document.slipRate(for: "h", from: now.addingTimeInterval(-60 * day), to: now.addingTimeInterval(-30 * day)) == nil)
    }

    // MARK: Storage

    static func storageRecoveryAndPrivacy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("voxa-coach-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("coach.json")
        let store = CoachStore(url: url)
        try unitEqual(try await store.load(), CoachDocument())
        var document = CoachDocument()
        document.ingest(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000), words: 12, seconds: 5,
                        findings: [slip(articles)], used: [])
        try await store.save(document)
        try unitEqual(try await store.load(), document)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        try unitEqual(permissions?.int16Value, 0o600)
        // Only the habit, its short excerpt and counts reach the disk.
        let text = try String(contentsOf: url, encoding: .utf8)
        try unitExpect(text.contains("use a hash map") && text.contains(articles.title))
        try unitExpect(!text.contains("transcript") && !text.contains("apiKey"))
        // A damaged or invalid file is never overwritten or half-read.
        try Data("{ not json".utf8).write(to: url)
        do { _ = try await store.load(); try unitExpect(false) } catch is DecodingError {}
        var invalid = CoachDocument()
        invalid.records = [CoachRecord(id: UUID(), date: Date(), words: 0, seconds: 0, mistakes: 0, slipped: [], clean: [])]
        do { try await store.save(invalid); try unitExpect(false) } catch let error as FeedbackError { try unitEqual(error, .invalidResponse) }
        try unitEqual(try String(contentsOf: url, encoding: .utf8), "{ not json")

        // Changes made before the history has loaded are kept and applied in order.
        let memory = MemoryCoach()
        memory.document = document
        let coach = Coach(store: memory)
        let id = UUID()
        coach.ingest(id: id, date: Date(timeIntervalSince1970: 1_800_000_600), words: 20, seconds: 9, findings: [slip(articles)], used: [])
        try unitExpect(!coach.ready && coach.document.records.isEmpty)
        try await eventually { coach.ready && !coach.isSaving }
        try unitEqual(coach.document.records.count, 2)
        try unitEqual(coach.focus?.id, articlesID)
        try unitExpect(coach.isFocus(articles) && !coach.isFocus(also) && !coach.isFocus(nil))
        try unitEqual(memory.document, coach.document)
        // A failed write keeps the change in memory and is retried on request, once.
        memory.failSave = true
        coach.recordPractice(at: Date(timeIntervalSince1970: 1_800_000_700))
        try await eventually { coach.error != nil }
        try unitExpect(coach.document.practice.count == 1 && memory.document.practice.isEmpty)
        coach.setFocus(articlesID) // Queued behind the failure, not lost.
        memory.failSave = false
        coach.retry()
        try await eventually { coach.error == nil && !coach.isSaving }
        try unitEqual(memory.document, coach.document)
        try unitEqual(memory.document.focus, articlesID)
        // An unchanged document is not written again.
        let writes = memory.writes
        coach.setFocus(articlesID)
        await coach.finishPendingWrites()
        try unitEqual(memory.writes, writes)
        coach.clear()
        await coach.finishPendingWrites()
        try unitEqual(memory.document, CoachDocument())

        // History that cannot be opened is left alone until Retry works.
        let broken = MemoryCoach()
        broken.failLoad = true; broken.document = document
        let waiting = Coach(store: broken)
        try await eventually { waiting.error != nil }
        waiting.ingest(id: UUID(), date: Date(), words: 5, seconds: 1, findings: [], used: [])
        waiting.clear() // Not before the history is known.
        try unitExpect(!waiting.ready && broken.writes == 0)
        broken.failLoad = false
        waiting.retry()
        try await eventually { waiting.ready && !waiting.isSaving }
        try unitEqual(waiting.document.records.count, 2)
    }

    // MARK: Contracts

    static func reply(_ object: [String: Any]) throws -> Data {
        let content = try JSONSerialization.data(withJSONObject: object)
        return try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop",
            "message": ["content": String(decoding: content, as: UTF8.self)]]]])
    }

    static func input(_ body: Data) throws -> [String: Any] {
        let request = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        try unitEqual(request["store"] as? Bool, false)
        let messages = request["messages"] as! [[String: String]]
        return try JSONSerialization.jsonObject(with: Data(messages[1]["content"]!.utf8)) as! [String: Any]
    }

    static func secondTryContract() throws {
        let fix = FeedbackChecks.lesson, second = "Yesterday I went to office."
        let sent = try input(RetryClient.requestBody(first: fix.original, fixes: [fix], second: second))
        try unitEqual(Set(sent.keys), ["first", "second", "fixes"])
        try unitEqual(sent["fixes"] as? [[String: String]], [["said": fix.original, "better": fix.suggestion]])
        func result(_ status: String, _ evidence: Any, _ better: Any) -> [String: Any] {
            ["status": status, "evidence": evidence, "better": better]
        }
        func parse(_ results: [[String: Any]], fixes: Int) throws -> [RetryOutcome] {
            try RetryClient.parse(reply(["results": results]), fixes: fixes, second: second).outcomes
        }
        try unitEqual(try parse([result("fixed", "I went", NSNull()), result("still", "to office", "to the office"),
                                 result("skipped", "to office", "anything")], fixes: 3),
                      [RetryOutcome(status: .fixed, evidence: "I went", better: nil),
                       RetryOutcome(status: .still, evidence: "to office", better: "to the office"),
                       RetryOutcome(status: .skipped, evidence: nil, better: nil)])
        // Words that were never said are dropped; the verdict stays.
        try unitEqual(try parse([result("fixed", "I walked", "ignored"), result("still", "at office", "at the office"),
                                 result("still", "to office", "to office.")], fixes: 3),
                      [RetryOutcome(status: .fixed, evidence: nil, better: nil),
                       RetryOutcome(status: .still, evidence: nil, better: nil),
                       RetryOutcome(status: .still, evidence: "to office", better: nil)])
        // One verdict per fix, or none at all.
        do { _ = try parse([result("fixed", NSNull(), NSNull())], fixes: 2); try unitExpect(false) }
        catch let error as FeedbackError { try unitEqual(error, .invalidResponse) }
        let outcome = RetryResult(transcript: second, outcomes: try parse([result("fixed", "I went", NSNull()),
            result("still", "to office", "to the office"), result("skipped", NSNull(), NSNull())], fixes: 3))
        try unitExpect(outcome.fixed == 1 && outcome.judged == 2)
    }

    static func practiceContracts() throws {
        let sent = try input(PracticeClient.itemsBody(habit))
        try unitEqual(sent["habit"] as? [String: String], ["title": habit.title, "rule": habit.rule])
        try unitEqual(sent["examples"] as? [[String: String]], [["said": "How we can avoid this?", "better": "How can we avoid this?"]])
        func wire(_ item: PracticeItem) -> [String: Any] {
            ["kind": item.kind.rawValue, "label": item.label, "prompt": item.prompt, "answer": item.answer]
        }
        let same = PracticeItem(kind: .change, label: "Change it", prompt: "We ship today.", answer: "we ship today")
        try unitExpect(!same.isValid && items.allSatisfy(\.isValid))
        // A malformed or repeated exercise is dropped on its own, and a session stops at five.
        let extra = PracticeItem(kind: .use, label: "Use it", prompt: "Ask when the review is due.", answer: "When is the review due?")
        let parsed = try PracticeClient.parseItems(reply(["items": ([same, items[0]] + items + [extra]).map(wire)]))
        try unitEqual(parsed, items)
        do { _ = try PracticeClient.parseItems(reply(["items": [items[0], items[1], same].map(wire)])); try unitExpect(false) }
        catch let error as FeedbackError { try unitEqual(error, .invalidResponse) }
        try unitEqual(items[0].hint, "Why do…")
        try unitEqual(PracticeItem(kind: .use, label: "Use it", prompt: "Agree.", answer: "Yes.").hint, "Yes.")

        let item = items[1], said = "We can avoid the extra pass?"
        let check = try input(PracticeClient.checkBody(said, item: item, habit: habit))
        try unitEqual(check["said"] as? String, said)
        try unitEqual((check["exercise"] as? [String: String])?["answer"], item.answer)
        func judged(_ outcome: String, _ better: Any, why: String = "Start with can.") throws -> PracticeCheck {
            try PracticeClient.parseCheck(reply(["outcome": outcome, "better": better, "why": why]), said: said, item: item)
        }
        try unitEqual(try judged("right", "ignored"), PracticeCheck(outcome: .right, better: nil, why: "Start with can."))
        try unitEqual(try judged("almost", "Can we avoid it?").better, "Can we avoid it?")
        // "Almost" always shows something better: the known answer when the model's changes nothing.
        try unitEqual(try judged("almost", NSNull()).better, item.answer)
        try unitEqual(try judged("almost", "we can avoid the extra pass").better, item.answer)
        try unitEqual(try judged("unclear", "ignored").better, nil)
        do { _ = try judged("right", NSNull(), why: " "); try unitExpect(false) }
        catch let error as FeedbackError { try unitEqual(error, .invalidResponse) }
    }

    // MARK: Practice session

    static func typedPracticeAndMarks() async throws {
        let f = PracticeFixture()
        try await f.open()
        try unitEqual(f.preparations, [false]) // Writing exercises never asks for the microphone.
        try unitExpect(!f.session.open(habit))  // One session at a time.
        try unitEqual(f.session.marks, Array(repeating: nil, count: 5))
        // Right at once.
        try await f.answer()
        try unitExpect(f.session.check?.outcome == .right && f.session.answer == "Can we avoid the extra pass?")
        try unitEqual(f.session.marks[0], .first)
        f.session.next()
        try unitExpect(f.session.index == 1 && f.session.phase == .ready && f.session.check == nil)
        // Not right, then right: counted, but never as a first try.
        f.coach.outcome = .almost
        try await f.answer("We can avoid the extra pass?")
        try unitEqual(f.session.marks[1], .missed)
        try unitEqual(f.session.check?.better, items[1].answer)
        f.session.tryAgain()
        try unitExpect(f.session.phase == .ready && f.session.answer.isEmpty)
        f.coach.outcome = .right
        try await f.answer()
        try unitEqual(f.session.marks[1], .later)
        f.session.next()
        // An answer that could not be judged is never held against the speaker.
        f.coach.outcome = .unclear
        try await f.answer("Hmm")
        try unitExpect(f.session.marks[2] == nil)
        f.session.tryAgain()
        f.coach.outcome = .right
        try await f.answer("Is the array already sorted?")
        try unitEqual(f.session.marks[2], .first)
        f.session.next()
        // Skipping, and empty answers that go nowhere.
        f.session.submitTyped("   ")
        try unitExpect(f.session.phase == .ready && f.coach.checked.count == 5)
        f.session.skip()
        try unitEqual(f.session.marks[3], .skipped)
        try await f.answer("What does this function return?")
        try unitEqual(f.finished, 0)
        f.session.next()
        try unitExpect(f.session.phase == .finished && f.session.item == nil)
        try unitEqual(f.session.rightFirstTry, 3)
        try unitEqual(f.finished, 1)
        // Another round starts clean and is counted on its own, even when left early.
        f.session.load()
        try await eventually { f.session.phase == .ready }
        try unitExpect(f.session.marks.allSatisfy { $0 == nil } && f.session.index == 0 && f.coach.requests == 2)
        try await f.answer()
        f.session.close()
        try unitEqual(f.finished, 2)
        try unitExpect(!f.session.isPresented && f.session.items.isEmpty && f.session.habit == nil)
        // Opened and closed without an answer: not a practice session.
        try await f.open()
        f.session.skip()
        f.session.close()
        try unitEqual(f.finished, 2)
        await f.session.shutdown()
    }

    static func spokenAnswersAndLimit() async throws {
        let f = PracticeFixture()
        try await f.open()
        // Speaking asks for the microphone, with a short limit, and nothing is ever pasted.
        f.session.record()
        try await eventually { f.session.phase == .recording }
        try unitEqual(f.preparations, [false, true])
        try unitEqual(f.recorder.limit, TimeInterval(PracticeSession.answerLimit))
        f.session.stop()
        try await eventually { f.session.phase == .result }
        try unitExpect(f.recorder.stops == 1 && f.transcriber.calls == 1 && f.session.answer == f.transcriber.text)
        try unitEqual(f.session.marks[0], .first)
        f.session.next()
        // An answer that runs long stops by itself.
        f.session.record()
        try await eventually { f.session.phase == .recording }
        f.time = Double(PracticeSession.answerLimit) + 1
        try await eventually { f.session.phase == .result }
        try unitEqual(f.recorder.stops, 2)
        f.session.next()
        // Stopping during the permission prompt never starts a recording afterwards.
        let prompt = PipelineGate()
        f.permissionGate = prompt
        f.session.record()
        try await eventually { prompt.entered }
        f.session.stop()
        prompt.open()
        try await eventually { f.session.phase == .ready }
        try unitEqual(f.recorder.starts, 2)
        f.permissionGate = nil
        // A microphone failure is reported and can be retried.
        f.recorder.failed = true
        f.session.record()
        try await eventually { f.session.phase == .failed }
        try unitExpect(f.session.error != nil && f.session.canAnswer)
        f.recorder.failed = false
        f.session.tryAgain()
        try unitExpect(f.session.phase == .ready && f.session.error == nil)
        // Closing mid-recording releases the microphone and ignores whatever comes back.
        let slow = PipelineGate()
        f.transcriber.gate = slow
        f.session.record()
        try await eventually { f.session.phase == .recording }
        let cancels = f.recorder.cancels
        f.session.close()
        await f.session.shutdown()
        try unitExpect(f.recorder.cancels > cancels && !f.session.isPresented && f.session.phase == .ready)
        slow.open()
        try await Task.sleep(nanoseconds: 20_000_000)
        try unitExpect(f.session.check == nil && f.session.answer.isEmpty)
    }

    static func practiceLoadFailureAndRecovery() async throws {
        let f = PracticeFixture()
        f.coach.failItems = true
        try unitExpect(f.session.open(habit))
        try await eventually { f.session.phase == .failed }
        try unitExpect(f.session.item == nil && f.session.error != nil && !f.session.canAnswer)
        f.session.record(); f.session.submitTyped("Anything"); f.session.skip(); f.session.next()
        try unitExpect(f.session.phase == .failed && f.recorder.starts == 0 && f.coach.checked.isEmpty)
        f.coach.failItems = false
        f.session.load()
        try await eventually { f.session.phase == .ready }
        try unitExpect(f.session.items == items && f.session.error == nil)
        // A slow reply for a closed session never reopens it.
        f.session.close()
        try unitEqual(f.finished, 0)
        await f.session.shutdown()
    }

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("coach: habits, focus, clean runs and retirement", { try habitsFocusAndRetirement() }),
        ("coach: weekly rates, time spoken and per-habit trends", { try progressRatesAndTrends() }),
        ("coach: storage, failed writes, corruption and privacy", storageRecoveryAndPrivacy),
        ("coach: second-try request and verdict validation", { try secondTryContract() }),
        ("coach: practice exercise and answer contracts", { try practiceContracts() }),
        ("coach: typed practice, marks and counting sessions", typedPracticeAndMarks),
        ("coach: spoken answers, limits, permission and release", spokenAnswersAndLimit),
        ("coach: practice that cannot be prepared, and recovery", practiceLoadFailureAndRecovery),
    ]
}

#if !VOXA_STANDALONE_TESTS
final class CoachTests: XCTestCase {
    @MainActor func testHabits() throws { try CoachChecks.habitsFocusAndRetirement() }
    @MainActor func testProgress() throws { try CoachChecks.progressRatesAndTrends() }
    @MainActor func testStorage() async throws { try await CoachChecks.storageRecoveryAndPrivacy() }
    @MainActor func testSecondTry() throws { try CoachChecks.secondTryContract() }
    @MainActor func testPracticeContracts() throws { try CoachChecks.practiceContracts() }
    @MainActor func testTypedPractice() async throws { try await CoachChecks.typedPracticeAndMarks() }
    @MainActor func testSpokenPractice() async throws { try await CoachChecks.spokenAnswersAndLimit() }
    @MainActor func testPracticeLoadFailure() async throws { try await CoachChecks.practiceLoadFailureAndRecovery() }
}
#endif
#endif
