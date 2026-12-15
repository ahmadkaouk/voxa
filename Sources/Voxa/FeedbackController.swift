import Combine
import Foundation

/// One correction in the open review. Reviews are never written to disk; `id` only tells
/// rows apart while the panel is showing.
struct ReviewFix: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let feedback: EnglishFeedback
}

/// What a dictation without mistakes earns: a moment of good news, with the habit it helped.
struct CleanDictation: Equatable, Sendable {
    /// A habit the speaker got right, and how many dictations in a row that makes.
    var habit: String?
    var streak = 0
    /// This was the dictation that retired the habit.
    var retired = false
    /// A more natural version is waiting behind the full-text shortcut.
    var hasMore = false
}

@MainActor
final class FeedbackController: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var findings: [ReviewFix] = []
    /// The whole dictation said more naturally. Shown with the review, never saved.
    @Published private(set) var natural: [NaturalSentence] = []
    /// Opens the whole dictation, said more naturally, under the mistakes.
    @Published private(set) var showsFullText = false
    /// Shown for a moment after a dictation without mistakes, then gone by itself.
    @Published private(set) var clean: CleanDictation?
    @Published private(set) var panelVisible = false
    @Published private(set) var isAnalyzing = false
    @Published private(set) var status: String?
    @Published private(set) var contextAppName: String?
    @Published private(set) var transcript = ""
    @Published private(set) var saveHotkey = HotkeyOption.defaultSaveFeedback
    @Published private(set) var cancelHotkey = HotkeyOption.defaultCancel
    @Published private(set) var compareHotkey = HotkeyOption.defaultCompareFeedback
    let coach: Coach

    private let client: any FeedbackAnalyzing
    private var request: Task<Void, Never>?
    private var generation = UUID()
    private var latestRecording: UUID?
    private var currentRequest: UUID?
    private var delivered: UUID?
    private var busy = false
    private var closed = false
    private var coachSubscription: AnyCancellable?
    private var coachEntry: (id: UUID, date: Date, words: Int, findings: [CoachFinding], used: [String])?
    private var recordingSeconds: (id: UUID, seconds: Double)?
    /// Good news not shown yet, for the dictation in `currentRequest`.
    private var cleanToShow: CleanDictation?
    private var cleanTimer: Task<Void, Never>?
    private let cleanSeconds: Double

    /// The coach keeps nothing on disk unless a store is passed, as the app does.
    init(client: any FeedbackAnalyzing = FeedbackClient.configured(),
         coachStore: any CoachStoring = VolatileCoachStore(), cleanSeconds: Double = 2.6) {
        self.client = client
        self.cleanSeconds = cleanSeconds
        self.coach = Coach(store: coachStore)
        coachSubscription = coach.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func setEnabled(_ value: Bool) {
        guard !closed else { return }
        enabled = value
        if !value {
            generation = UUID()
            request?.cancel(); request = nil
            findings = []; natural = []; showsFullText = false; currentRequest = nil; delivered = nil
            coachEntry = nil
            contextAppName = nil; transcript = ""
            hidePanel(); isAnalyzing = false; status = nil
        }
    }

    func updateShortcuts(save: HotkeyOption, cancel: HotkeyOption, compare: HotkeyOption = .defaultCompareFeedback) {
        saveHotkey = save
        cancelHotkey = cancel
        compareHotkey = compare
    }

    func updateDictation(_ state: DictationState) {
        if case .starting(let context, _) = state { latestRecording = context.id }
        // Includes clipboard restoration: feedback must never interfere with paste-and-submit.
        busy = state.context != nil
        if busy { hidePanel() } else { presentIfReady() }
    }

    /// The length of a finished recording, for time-spoken totals.
    func noteRecording(id: UUID, seconds: Double) { recordingSeconds = (id, seconds) }

    func analyze(id: UUID, transcript: String, apiKey: String, context: FeedbackTextContext? = nil) {
        guard enabled, !closed else { return }
        request?.cancel()
        let token = UUID()
        generation = token
        currentRequest = id; delivered = nil
        hidePanel()
        findings = []; natural = []; showsFullText = false; status = nil; isAnalyzing = true
        coachEntry = nil; cleanToShow = nil
        contextAppName = context?.appName
        self.transcript = transcript
        let client = client
        let habits = coach.hints()
        request = Task { [weak self] in
            do {
                // Habits carry what category history used to: which mistakes matter most.
                let result = try await client.analyze(transcript, apiKey: apiKey, knownPatterns: [],
                                                      habits: habits, context: context)
                guard let self, !self.closed, self.enabled, self.generation == token, !Task.isCancelled else { return }
                self.isAnalyzing = false
                self.request = nil
                let valid = try result.validated(for: transcript)
                let date = Date()
                self.findings = valid.feedback.enumerated().map { index, feedback in
                    ReviewFix(id: index == 0 ? id : UUID(), date: date, feedback: feedback)
                }
                self.natural = valid.natural
                // Nothing analysable, such as another language, is not counted as clean speech.
                if !valid.feedback.isEmpty || !valid.natural.isEmpty {
                    let counted = valid.feedback.filter { $0.kind != .transcriptionIssue }
                    self.coachEntry = (id, date, EnglishText.wordCount(transcript),
                        counted.map { CoachFinding(said: $0.original, better: $0.suggestion, tag: $0.habit) }, valid.used)
                    if counted.isEmpty { self.cleanToShow = CleanDictation(hasMore: self.hasNaturalChanges) }
                }
                self.recordProgressIfReady()
                self.presentIfReady()
            } catch {
                guard let self, !self.closed, self.generation == token, !Task.isCancelled else { return }
                self.isAnalyzing = false
                self.request = nil; self.contextAppName = nil; self.transcript = ""
                // Shown only when opening the menu; no error sound, alert, or dictation failure.
                self.status = (error as? FeedbackError)?.localizedDescription ?? FeedbackError.network.localizedDescription
            }
        }
    }

    func deliveryFinished(id: UUID) {
        guard !closed, currentRequest == id else { return }
        delivered = id
        recordProgressIfReady()
        presentIfReady()
    }

    /// A dictation counts once it has both been delivered and reviewed, whichever comes last.
    private func recordProgressIfReady() {
        guard enabled, !closed, let currentRequest, delivered == currentRequest,
              let entry = coachEntry, entry.id == currentRequest else { return }
        let seconds = recordingSeconds?.id == entry.id ? recordingSeconds?.seconds ?? 0 : 0
        coach.ingest(id: entry.id, date: entry.date, words: entry.words, seconds: seconds,
                     findings: entry.findings, used: entry.used)
        coachEntry = nil
        guard cleanToShow != nil else { return }
        // Praise the habit that moved most: one that was just retired, else the longest clean run.
        let document = coach.document
        let runs = entry.used.compactMap { document.habit($0) }
            .filter { document.slips(for: $0.id) >= CoachDocument.established }
            .map { (habit: $0, streak: document.streak(for: $0.id), retired: $0.fixedAt == entry.date) }
        if let best = runs.max(by: { ($0.retired ? 1 : 0, $0.streak) < ($1.retired ? 1 : 0, $1.streak) }),
           best.retired || best.streak > 1 {
            cleanToShow?.habit = best.habit.title
            cleanToShow?.streak = best.streak
            cleanToShow?.retired = best.retired
        }
    }

    /// How often the speaker lately got right what this correction is about: nil for a mistake
    /// that does not keep coming back.
    func record(for feedback: EnglishFeedback) -> (right: Int, of: Int)? {
        guard let habit = coach.habit(for: feedback.habit), coach.document.slips(for: habit.id) >= CoachDocument.established else { return nil }
        let strip = coach.document.strip(for: habit.id)
        return strip.count > 2 ? (strip.filter { $0 }.count, strip.count) : nil
    }

    /// Whether a correction belongs to the habit the speaker is working on.
    func isFocus(_ feedback: EnglishFeedback) -> Bool { coach.isFocus(feedback.habit) }

    var hasReview: Bool { !findings.isEmpty || hasNaturalChanges }

    /// Even without mistakes, a more natural way to say it is worth showing.
    var hasNaturalChanges: Bool { natural.contains { $0.natural != $0.said } }

    /// Opens or closes the full text. Returns false, so the shortcut passes through, when nothing
    /// of Voxa's is on screen or the dictation was already natural.
    @discardableResult
    func toggleFullText() -> Bool {
        guard enabled, !closed, !busy, hasNaturalChanges, panelVisible || clean != nil else { return false }
        if !panelVisible { showPanel() }
        else if fixes.isEmpty { dismiss() } // The full text is all there is to show.
        else { showsFullText.toggle() }
        return true
    }

    /// Real corrections, most important first. Recognition issues are shown apart and never counted.
    var fixes: [ReviewFix] { findings.filter { $0.feedback.kind != .transcriptionIssue } }
    var transcriptionIssues: [ReviewFix] { findings.filter { $0.feedback.kind == .transcriptionIssue } }

    // MARK: Presentation

    private func presentIfReady() {
        guard enabled, !closed, !busy, !panelVisible, let currentRequest,
              delivered == currentRequest, latestRecording == currentRequest else { return }
        // Only mistakes open the window. Good news comes and goes by itself.
        if !fixes.isEmpty { showPanel() } else if let news = cleanToShow { show(news) }
    }

    func showLatest() {
        guard enabled, !closed, !busy, hasReview, let currentRequest,
              delivered == currentRequest else { return }
        showPanel()
    }

    // Reviews stay visible until an explicit action or a dictation lifecycle change.
    private func showPanel() {
        hideClean()
        if fixes.isEmpty { showsFullText = true }
        panelVisible = true
    }
    private func hidePanel() { panelVisible = false; hideClean() }

    private func show(_ news: CleanDictation) {
        cleanToShow = nil; clean = news
        cleanTimer?.cancel()
        // Long enough to read the habit, or to reach for the full text.
        let seconds = cleanSeconds * (news.habit != nil || news.hasMore ? 1.5 : 1)
        cleanTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
            self?.clean = nil
        }
    }

    private func hideClean() {
        cleanTimer?.cancel(); cleanTimer = nil
        if clean != nil { clean = nil }
    }

    func dismiss() {
        hidePanel(); cleanToShow = nil
        findings = []; natural = []; showsFullText = false; contextAppName = nil; transcript = ""
    }

    /// Revoking context or excluding an app clears any context-bearing pending review.
    func contextPreferencesChanged() {
        guard contextAppName != nil else { return }
        generation = UUID(); request?.cancel(); request = nil
        isAnalyzing = false; coachEntry = nil; currentRequest = nil; delivered = nil
        dismiss()
    }

    /// Closes the review. Nothing is saved by hand: the coach already has what it needs.
    @discardableResult
    func finishReview() -> Bool {
        guard enabled, !closed, !busy, panelVisible, hasReview else { return false }
        dismiss()
        return true
    }

    @discardableResult
    func discardReview() -> Bool { finishReview() }

    func shutdown() async {
        closed = true; generation = UUID()
        request?.cancel(); request = nil
        hidePanel(); cleanToShow = nil
        findings = []; natural = []; showsFullText = false; status = nil; isAnalyzing = false
        coachEntry = nil
        contextAppName = nil; transcript = ""
        // Progress writes finish, but a stalled feedback API cannot delay Quit.
        await coach.finishPendingWrites()
    }
}
