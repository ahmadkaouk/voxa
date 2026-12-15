import Combine
import Foundation

/// One correction in the open review. Reviews are never written to disk; `id` only tells
/// rows apart while the panel is showing.
struct ReviewFix: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let feedback: EnglishFeedback
}

@MainActor
final class FeedbackController: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var findings: [ReviewFix] = []
    /// The whole dictation said more naturally. Shown with the review, never saved.
    @Published private(set) var natural: [NaturalSentence] = []
    /// Shows each sentence as said above its natural version, instead of the natural text alone.
    @Published private(set) var showsComparison = false
    @Published private(set) var panelVisible = false
    @Published private(set) var isAnalyzing = false
    @Published private(set) var status: String?
    @Published private(set) var contextAppName: String?
    @Published private(set) var transcript = ""
    @Published private(set) var saveHotkey = HotkeyOption.defaultSaveFeedback
    @Published private(set) var cancelHotkey = HotkeyOption.defaultCancel
    @Published private(set) var compareHotkey = HotkeyOption.defaultCompareFeedback
    @Published private(set) var retryHotkey = HotkeyOption.defaultRetryFeedback
    /// How the fixes fared when the speaker said the same thing again. Shown in place of the review.
    @Published private(set) var retry: RetryResult?
    @Published private(set) var isCheckingRetry = false
    /// In a second-try review, shows the natural version instead of the second try.
    @Published private(set) var showsNaturalInRetry = false
    /// The second try is being recorded; the review stays on screen so it can be read aloud.
    @Published private(set) var isRecordingRetry = false
    let coach: Coach
    /// Starts a recording that is never pasted. Returns false when one cannot start now.
    var onSayItAgain: (() -> Bool)?
    /// Finish or discard the second try being recorded.
    var onStopRetry: (() -> Void)?
    var onCancelRetry: (() -> Void)?

    /// The review stays visible from the start of a second try until its verdict arrives.
    var holdsReviewForRetry: Bool { isRecordingRetry || isCheckingRetry }

    private let client: any FeedbackAnalyzing
    private let retryClient: any RetryChecking
    private var request: Task<Void, Never>?
    private var generation = UUID()
    private var latestRecording: UUID?
    private var currentRequest: UUID?
    private var delivered: UUID?
    private var busy = false
    private var practiceActive = false
    private var closed = false
    private var coachSubscription: AnyCancellable?
    private var coachEntry: (id: UUID, date: Date, words: Int, findings: [CoachFinding], used: [String])?
    private var recordingSeconds: (id: UUID, seconds: Double)?
    private var awaitingRetryStart = false
    private var retryRecording: UUID?
    private var retryRequest: Task<Void, Never>?

    /// The coach keeps nothing on disk unless a store is passed, as the app does.
    init(client: any FeedbackAnalyzing = FeedbackClient.configured(),
         coachStore: any CoachStoring = VolatileCoachStore(),
         retryClient: any RetryChecking = RetryClient()) {
        self.client = client
        self.retryClient = retryClient
        self.coach = Coach(store: coachStore)
        coachSubscription = coach.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func setEnabled(_ value: Bool) {
        guard !closed else { return }
        enabled = value
        if !value {
            generation = UUID()
            request?.cancel(); request = nil
            cancelRetry()
            findings = []; natural = []; showsComparison = false; currentRequest = nil; delivered = nil
            coachEntry = nil
            contextAppName = nil; transcript = ""
            hidePanel(); isAnalyzing = false; status = nil
        }
    }

    func updateShortcuts(save: HotkeyOption, cancel: HotkeyOption, compare: HotkeyOption = .defaultCompareFeedback,
                         retry: HotkeyOption = .defaultRetryFeedback) {
        saveHotkey = save
        cancelHotkey = cancel
        compareHotkey = compare
        retryHotkey = retry
    }

    func updateDictation(_ state: DictationState) {
        if case .starting(let context, _) = state {
            if awaitingRetryStart {
                awaitingRetryStart = false
                retryRecording = context.id
            } else if context.id != retryRecording {
                latestRecording = context.id
                cancelRetry()
            }
        }
        // Includes clipboard restoration: feedback must never interfere with paste-and-submit.
        // A second try pastes nothing, so its review stays up to be read while speaking.
        busy = state.context != nil
        isRecordingRetry = busy && state.context?.id == retryRecording && retryRecording != nil
        if busy { if !isRecordingRetry { hidePanel() } }
        else {
            // A second try that ended without words leaves the first review as it was.
            if !isCheckingRetry { retryRecording = nil }
            presentIfReady()
        }
    }

    /// The length of a finished recording, for time-spoken totals.
    func noteRecording(id: UUID, seconds: Double) { recordingSeconds = (id, seconds) }

    func analyze(id: UUID, transcript: String, apiKey: String, context: FeedbackTextContext? = nil) {
        guard enabled, !closed else { return }
        request?.cancel()
        cancelRetry()
        let token = UUID()
        generation = token
        currentRequest = id; delivered = nil
        hidePanel()
        findings = []; natural = []; showsComparison = false; status = nil; isAnalyzing = true
        coachEntry = nil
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
    }

    /// Whether a correction belongs to the habit the speaker is working on.
    func isFocus(_ feedback: EnglishFeedback) -> Bool { coach.isFocus(feedback.habit) }

    var hasReview: Bool { !findings.isEmpty || hasNaturalChanges }

    /// Even without mistakes, a more natural way to say it is worth showing.
    var hasNaturalChanges: Bool { natural.contains { $0.natural != $0.said } }

    /// Flips the right-hand card. Returns false, so the shortcut passes through, when there is
    /// nothing to compare.
    @discardableResult
    func toggleComparison() -> Bool {
        guard enabled, !closed, !busy, panelVisible, hasNaturalChanges else { return false }
        if retry != nil { showsNaturalInRetry.toggle() } else { showsComparison.toggle() }
        return true
    }

    /// Real corrections, most important first. Recognition issues are shown apart and never counted.
    var fixes: [ReviewFix] { findings.filter { $0.feedback.kind != .transcriptionIssue } }
    var transcriptionIssues: [ReviewFix] { findings.filter { $0.feedback.kind == .transcriptionIssue } }

    // MARK: Say it again

    func isRetry(_ id: UUID) -> Bool { id == retryRecording }

    var canSayItAgain: Bool { onSayItAgain != nil && !fixes.isEmpty && !isCheckingRetry }

    /// Records the same idea once more, without pasting it. Returns false, so the shortcut passes
    /// through, when there is no review with fixes to try again.
    @discardableResult
    func sayItAgain() -> Bool {
        guard enabled, !closed, !busy, panelVisible, !fixes.isEmpty, !isCheckingRetry,
              let onSayItAgain else { return false }
        awaitingRetryStart = true
        if !onSayItAgain() { awaitingRetryStart = false }
        return true
    }

    func checkRetry(id: UUID, transcript second: String, apiKey: String) {
        guard enabled, !closed, id == retryRecording, !fixes.isEmpty else { return }
        retryRequest?.cancel()
        let token = generation
        let first = transcript, items = fixes.map(\.feedback)
        isCheckingRetry = true; isAnalyzing = true; status = nil
        retryRequest = Task { [weak self, retryClient] in
            let result = try? await retryClient.check(first: first, fixes: items, second: second, apiKey: apiKey)
            guard let self, !self.closed, self.enabled, self.generation == token, self.retryRecording == id,
                  !Task.isCancelled else { return }
            if let result {
                self.retry = result; self.showsNaturalInRetry = false
            } else {
                // Shown only when opening the menu; the first review comes back untouched.
                self.status = "Your second try couldn’t be checked. Your review is still here."
            }
            self.isCheckingRetry = false; self.isAnalyzing = false
            self.retryRecording = nil; self.retryRequest = nil
            self.presentIfReady()
        }
    }

    private func cancelRetry() {
        if isCheckingRetry { isAnalyzing = false }
        isRecordingRetry = false
        retryRequest?.cancel(); retryRequest = nil
        retry = nil; isCheckingRetry = false; showsNaturalInRetry = false
        retryRecording = nil; awaitingRetryStart = false
    }

    // MARK: Presentation

    private func presentIfReady() {
        guard enabled, !closed, !busy, !practiceActive, !panelVisible, !isCheckingRetry, hasReview, let currentRequest,
              delivered == currentRequest, latestRecording == currentRequest else { return }
        showPanel()
    }

    func showLatest() {
        guard enabled, !closed, !busy, !practiceActive, !isCheckingRetry, hasReview, let currentRequest,
              delivered == currentRequest else { return }
        showPanel()
    }

    // Reviews stay visible until an explicit action or a dictation/practice lifecycle change.
    private func showPanel() { panelVisible = true }
    private func hidePanel() { panelVisible = false }

    func dismiss() {
        hidePanel(); cancelRetry()
        findings = []; natural = []; showsComparison = false; contextAppName = nil; transcript = ""
    }

    /// Revoking context or excluding an app clears any context-bearing pending review.
    func contextPreferencesChanged() {
        guard contextAppName != nil else { return }
        generation = UUID(); request?.cancel(); request = nil
        isAnalyzing = false; coachEntry = nil; currentRequest = nil; delivered = nil
        dismiss()
    }

    func setPracticeActive(_ active: Bool) {
        practiceActive = active
        if active { hidePanel() }
        else { presentIfReady() }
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
        cancelRetry()
        hidePanel()
        findings = []; natural = []; showsComparison = false; status = nil; isAnalyzing = false
        coachEntry = nil
        contextAppName = nil; transcript = ""
        // Progress writes finish, but a stalled feedback API cannot delay Quit.
        await coach.finishPendingWrites()
    }
}
