#if canImport(XCTest) || VOXA_STANDALONE_TESTS
import Foundation
#if !VOXA_STANDALONE_TESTS
import XCTest
@testable import Voxa
#endif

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
        coach.ingest(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_700), words: 8, seconds: 4, findings: [], used: [])
        try await eventually { coach.error != nil }
        try unitExpect(coach.document.records.count == 3 && memory.document.records.count == 2)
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

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("coach: habits, focus, clean runs and retirement", { try habitsFocusAndRetirement() }),
        ("coach: weekly rates, time spoken and per-habit trends", { try progressRatesAndTrends() }),
        ("coach: storage, failed writes, corruption and privacy", storageRecoveryAndPrivacy),
        ("coach: second-try request and verdict validation", { try secondTryContract() }),
    ]
}

#if !VOXA_STANDALONE_TESTS
final class CoachTests: XCTestCase {
    @MainActor func testHabits() throws { try CoachChecks.habitsFocusAndRetirement() }
    @MainActor func testProgress() throws { try CoachChecks.progressRatesAndTrends() }
    @MainActor func testStorage() async throws { try await CoachChecks.storageRecoveryAndPrivacy() }
    @MainActor func testSecondTry() throws { try CoachChecks.secondTryContract() }
}
#endif
#endif
