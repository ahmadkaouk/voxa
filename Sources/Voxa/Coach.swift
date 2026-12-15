import Combine
import Foundation

/// How a correction relates to a habit, as the feedback model reports it. `id` names a habit the
/// speaker already has; otherwise `title` and `rule` describe a new one.
struct HabitTag: Codable, Equatable, Sendable {
    let id: String?
    let title: String
    let rule: String

    var isValid: Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !title.isEmpty && title.count <= Habit.titleLimit && rule.count <= Habit.ruleLimit
            && (id.map { !$0.isEmpty && $0.count <= Habit.idLimit } ?? true)
    }
}

/// Sent with each feedback request so the model recognises habits it has seen before.
struct HabitHint: Equatable, Sendable {
    let id: String
    let title: String
    let rule: String
}

/// A specific mistake the speaker keeps making, named in plain words, with a few short examples.
struct Habit: Codable, Identifiable, Equatable, Sendable {
    struct Example: Codable, Equatable, Sendable {
        let said: String
        let better: String
        let date: Date
    }
    static let titleLimit = 60, ruleLimit = 160, idLimit = 64, exampleLimit = 5

    let id: String
    var title: String
    var rule: String
    /// Newest first. Short excerpts only, never a whole dictation.
    var examples: [Example]
    let firstSeen: Date
    var fixedAt: Date?

    var isValid: Bool {
        !id.isEmpty && id.count <= Self.idLimit && !title.isEmpty && title.count <= Self.titleLimit
            && rule.count <= Self.ruleLimit && examples.count <= Self.exampleLimit
            && examples.allSatisfy { !$0.said.isEmpty && $0.said.count <= 400 && !$0.better.isEmpty && $0.better.count <= 400 }
    }
}

/// One reviewed dictation: counts and habit ids, never dictated text.
struct CoachRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let words: Int
    /// Recording length, or 0 when unknown.
    let seconds: Double
    let mistakes: Int
    /// Habits corrected in this dictation.
    let slipped: [String]
    /// Habits the speaker got right where they could have slipped.
    let clean: [String]

    var isValid: Bool {
        words > 0 && words <= 100_000 && seconds.isFinite && seconds >= 0 && mistakes >= 0 && mistakes <= 1_000
            && slipped.count <= 64 && clean.count <= 64 && Set(slipped).isDisjoint(with: clean)
    }
}

/// A correction as the coach sees it.
struct CoachFinding: Equatable, Sendable {
    let said: String
    let better: String
    let tag: HabitTag?
}

struct CoachWeek: Equatable, Sendable {
    let start: Date
    let words: Int
    let mistakes: Int
    /// Mistakes per 100 words; nil until there is enough speech to mean something.
    var rate: Double? { words >= CoachDocument.minimumWords ? Double(mistakes) * 100 / Double(words) : nil }
}

enum CoachTrend: Equatable, Sendable {
    case new, better, same, worse, almostFixed

    var label: String {
        switch self {
        case .new: return "New"
        case .better: return "Getting better"
        case .same: return "No change yet"
        case .worse: return "Slipping more"
        case .almostFixed: return "Almost fixed"
        }
    }
    var isGood: Bool { self == .better || self == .almostFixed }
}

/// Everything the coach remembers, and every rule about it. Pure, so it is easy to check.
struct CoachDocument: Codable, Equatable, Sendable {
    static let recordLimit = 3_000, habitLimit = 200, practiceLimit = 1_000
    /// Clean uses in a row that retire a habit.
    static let goal = 5
    /// Corrections before a mistake counts as a habit worth showing.
    static let established = 2
    static let stripLength = 10
    /// Words needed before a rate is shown.
    static let minimumWords = 50

    var version = 1
    var habits: [Habit] = []
    /// Newest first.
    var records: [CoachRecord] = []
    /// The habit the speaker chose to work on; nil lets the coach pick.
    var focus: String?
    /// Finished practice sessions, newest first.
    var practice: [Date] = []

    var isValid: Bool {
        version == 1 && habits.count <= Self.habitLimit && records.count <= Self.recordLimit
            && practice.count <= Self.practiceLimit
            && Set(habits.map(\.id)).count == habits.count && habits.allSatisfy(\.isValid)
            && Set(records.map(\.id)).count == records.count && records.allSatisfy(\.isValid)
    }

    // MARK: Habits

    static func slug(_ title: String) -> String {
        let words = title.lowercased().split { !$0.isLetter && !$0.isNumber }
        return String(words.joined(separator: "-").prefix(Habit.idLimit))
    }

    /// The habit a tag points at: the one it names, or the one its title would create.
    func habitID(for tag: HabitTag) -> String? {
        if let id = tag.id, habits.contains(where: { $0.id == id }) { return id }
        let slug = Self.slug(tag.title)
        return slug.isEmpty ? nil : slug
    }

    func habit(_ id: String?) -> Habit? { id.flatMap { id in habits.first { $0.id == id } } }

    /// Dictations where the habit could be judged, newest first.
    private func relevant(_ id: String) -> [CoachRecord] {
        records.filter { $0.slipped.contains(id) || $0.clean.contains(id) }
    }

    /// The last ten judged dictations, oldest first; true means clean.
    func strip(for id: String) -> [Bool] {
        relevant(id).prefix(Self.stripLength).reversed().map { !$0.slipped.contains(id) }
    }

    func streak(for id: String) -> Int { relevant(id).prefix { !$0.slipped.contains(id) }.count }

    func slips(for id: String) -> Int { records.filter { $0.slipped.contains(id) }.count }

    private func recentSlips(_ id: String) -> Int { records.prefix(60).filter { $0.slipped.contains(id) }.count }

    /// Habits worth working on: corrected at least twice and not yet retired. The focus comes
    /// first, then whatever slipped most lately.
    var active: [Habit] {
        let focus = currentFocus?.id
        return established.sorted { lhs, rhs in
            if (lhs.id == focus) != (rhs.id == focus) { return lhs.id == focus }
            return Self.ranksBefore(lhs, rhs, recent: recentSlips, total: slips)
        }
    }

    private var established: [Habit] {
        habits.filter { $0.fixedAt == nil && slips(for: $0.id) >= Self.established }
    }

    private static func ranksBefore(_ lhs: Habit, _ rhs: Habit, recent: (String) -> Int, total: (String) -> Int) -> Bool {
        let (a, b) = (recent(lhs.id), recent(rhs.id))
        if a != b { return a > b }
        let (c, d) = (total(lhs.id), total(rhs.id))
        return c != d ? c > d : lhs.id < rhs.id
    }

    /// The speaker's choice when it is still open, otherwise the habit that slips most.
    var currentFocus: Habit? {
        let open = established
        if let focus, let chosen = open.first(where: { $0.id == focus }) { return chosen }
        return open.min { Self.ranksBefore($0, $1, recent: recentSlips, total: slips) }
    }

    var fixed: [Habit] {
        habits.filter { $0.fixedAt != nil }.sorted { ($0.fixedAt ?? .distantPast) > ($1.fixedAt ?? .distantPast) }
    }

    /// Open habits first, most corrected first, then retired ones so a relapse reopens them.
    func hints(limit: Int = 16) -> [HabitHint] {
        let open = habits.filter { $0.fixedAt == nil }
            .sorted { Self.ranksBefore($0, $1, recent: recentSlips, total: slips) }
        return (open + fixed).prefix(limit).map { HabitHint(id: $0.id, title: $0.title, rule: $0.rule) }
    }

    // MARK: Changes

    mutating func ingest(id: UUID, date: Date, words: Int, seconds: Double, findings: [CoachFinding], used: [String]) {
        guard words > 0, !records.contains(where: { $0.id == id }) else { return }
        var slipped: [String] = []
        for finding in findings {
            guard let tag = finding.tag, tag.isValid, let key = habitID(for: tag),
                  !finding.said.isEmpty, finding.said.count <= 400, !finding.better.isEmpty, finding.better.count <= 400
            else { continue }
            let example = Habit.Example(said: finding.said, better: finding.better, date: date)
            if let index = habits.firstIndex(where: { $0.id == key }) {
                habits[index].fixedAt = nil
                if !habits[index].examples.contains(where: { $0.said == example.said && $0.better == example.better }) {
                    habits[index].examples = Array(([example] + habits[index].examples).prefix(Habit.exampleLimit))
                }
            } else {
                habits.append(Habit(id: key, title: tag.title.trimmingCharacters(in: .whitespacesAndNewlines),
                                    rule: tag.rule.trimmingCharacters(in: .whitespacesAndNewlines),
                                    examples: [example], firstSeen: date, fixedAt: nil))
            }
            if !slipped.contains(key) { slipped.append(key) }
        }
        let known = Set(habits.map(\.id))
        var clean: [String] = []
        for id in used where known.contains(id) && !slipped.contains(id) && !clean.contains(id) { clean.append(id) }
        let seconds = seconds.isFinite ? max(0, seconds) : 0
        records.append(CoachRecord(id: id, date: date, words: min(words, 100_000), seconds: seconds,
                                   mistakes: min(findings.count, 1_000),
                                   slipped: Array(slipped.prefix(64)), clean: Array(clean.prefix(64))))
        records.sort { $0.date > $1.date }
        if records.count > Self.recordLimit { records.removeLast(records.count - Self.recordLimit) }
        for index in habits.indices where habits[index].fixedAt == nil && streak(for: habits[index].id) >= Self.goal {
            habits[index].fixedAt = date
        }
        if let focus, habit(focus)?.fixedAt != nil { self.focus = nil }
        if habits.count > Self.habitLimit {
            // Keep what was corrected most; one-off mistakes go first.
            let keep = Set(habits.sorted { slips(for: $0.id) > slips(for: $1.id) }.prefix(Self.habitLimit).map(\.id))
            habits.removeAll { !keep.contains($0.id) }
        }
    }

    mutating func recordPractice(at date: Date) {
        practice.insert(date, at: 0)
        if practice.count > Self.practiceLimit { practice.removeLast(practice.count - Self.practiceLimit) }
    }

    // MARK: Progress

    /// The last `count` calendar weeks, oldest first; the last one is the week containing `now`.
    func weeks(_ count: Int = 8, now: Date, calendar: Calendar = .current) -> [CoachWeek] {
        guard count > 0, let current = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: current),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            let inWeek = records.filter { $0.date >= start && $0.date < end }
            return CoachWeek(start: start, words: inWeek.reduce(0) { $0 + $1.words },
                             mistakes: inWeek.reduce(0) { $0 + $1.mistakes })
        }
    }

    func minutesSpoken(since start: Date) -> Int {
        Int((records.filter { $0.date >= start }.reduce(0) { $0 + $1.seconds } / 60).rounded())
    }

    func practiceSessions(since start: Date) -> Int { practice.filter { $0 >= start }.count }

    /// Slips per 1,000 words between two dates; nil without enough speech.
    func slipRate(for id: String, from start: Date, to end: Date) -> Double? {
        let span = records.filter { $0.date >= start && $0.date < end }
        let words = span.reduce(0) { $0 + $1.words }
        guard words >= Self.minimumWords * 4 else { return nil }
        return Double(span.filter { $0.slipped.contains(id) }.count) * 1_000 / Double(words)
    }

    /// The last four weeks against the four before them.
    func trend(for id: String, now: Date, calendar: Calendar = .current) -> (before: Double?, now: Double?, trend: CoachTrend) {
        guard let middle = calendar.date(byAdding: .weekOfYear, value: -4, to: now),
              let start = calendar.date(byAdding: .weekOfYear, value: -8, to: now) else { return (nil, nil, .new) }
        let before = slipRate(for: id, from: start, to: middle)
        let latest = slipRate(for: id, from: middle, to: now.addingTimeInterval(1))
        if streak(for: id) >= Self.goal - 2 { return (before, latest, .almostFixed) }
        guard let before, let latest else { return (before, latest, .new) }
        if latest <= before * 0.8 { return (before, latest, .better) }
        if latest >= before * 1.2 { return (before, latest, .worse) }
        return (before, latest, .same)
    }
}

protocol CoachStoring: Sendable {
    func load() async throws -> CoachDocument
    func save(_ document: CoachDocument) async throws
}

/// Keeps the coach in memory only: the default wherever nothing should reach the disk.
actor VolatileCoachStore: CoachStoring {
    private var document: CoachDocument
    init(_ document: CoachDocument = CoachDocument()) { self.document = document }
    func load() -> CoachDocument { document }
    func save(_ document: CoachDocument) { self.document = document }
}

/// Habit names, rules and a few short examples, plus text-free counts. No audio or whole dictations.
actor CoachStore: CoachStoring {
    private let url: URL

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Voxa", isDirectory: true).appendingPathComponent("coach.json")) {
        self.url = url
    }

    func load() throws -> CoachDocument {
        guard FileManager.default.fileExists(atPath: url.path) else { return CoachDocument() }
        let document = try JSONDecoder().decode(CoachDocument.self, from: Data(contentsOf: url))
        guard document.isValid else { throw FeedbackError.invalidResponse }
        return document
    }

    func save(_ document: CoachDocument) throws {
        guard document.isValid else { throw FeedbackError.invalidResponse }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(document).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The coach's memory on the main actor. Changes show at once and are written behind them;
/// a failed write keeps them in memory until Retry.
@MainActor
final class Coach: ObservableObject {
    @Published private(set) var document = CoachDocument()
    @Published private(set) var ready = false
    @Published private(set) var isSaving = false
    @Published private(set) var error: String?

    private let store: any CoachStoring
    private var queued: [(inout CoachDocument) -> Void] = []
    private var dirty = false
    private var task: Task<Void, Never>?

    init(store: any CoachStoring = VolatileCoachStore()) {
        self.store = store
        retry()
    }

    var focus: Habit? { document.currentFocus }

    func hints() -> [HabitHint] { document.hints() }

    /// The habit a correction belongs to, once the coach knows it.
    func habit(for tag: HabitTag?) -> Habit? {
        guard let tag, tag.isValid else { return nil }
        return document.habit(document.habitID(for: tag))
    }

    func isFocus(_ tag: HabitTag?) -> Bool {
        guard let focus, let tag, tag.isValid else { return false }
        return document.habitID(for: tag) == focus.id
    }

    func ingest(id: UUID, date: Date, words: Int, seconds: Double, findings: [CoachFinding], used: [String]) {
        mutate { $0.ingest(id: id, date: date, words: words, seconds: seconds, findings: findings, used: used) }
    }

    func setFocus(_ id: String?) { mutate { $0.focus = id } }

    func recordPractice(at date: Date = Date()) { mutate { $0.recordPractice(at: date) } }

    func clear() {
        guard ready else { return }
        queued = []
        mutate { $0 = CoachDocument() }
    }

    func retry() {
        guard !isSaving else { return }
        error = nil
        if ready { flush(); return }
        isSaving = true
        task = Task { [weak self, store] in
            do {
                let loaded = try await store.load()
                guard let self else { return }
                self.document = loaded; self.ready = true; self.isSaving = false; self.task = nil
                let waiting = self.queued
                self.queued = []
                waiting.forEach(self.mutate)
            } catch {
                guard let self else { return }
                self.isSaving = false; self.task = nil
                self.error = "Your coach history couldn’t be opened. The existing file has been left untouched."
            }
        }
    }

    private func mutate(_ change: @escaping (inout CoachDocument) -> Void) {
        guard ready else {
            // Bounded even when storage stays unavailable.
            if queued.count < 200 { queued.append(change) }
            return
        }
        var next = document
        change(&next)
        guard next != document, next.isValid else { return }
        document = next
        dirty = true
        flush()
    }

    private func flush() {
        guard ready, dirty, !isSaving, error == nil else { return }
        dirty = false; isSaving = true
        let snapshot = document
        task = Task { [weak self, store] in
            do {
                try await store.save(snapshot)
                guard let self else { return }
                self.isSaving = false; self.task = nil
                self.flush()
            } catch {
                guard let self else { return }
                self.isSaving = false; self.task = nil; self.dirty = true
                self.error = "Your progress couldn’t be saved. Retry to keep it."
            }
        }
    }

    func finishPendingWrites() async {
        while let task { await task.value }
    }
}
