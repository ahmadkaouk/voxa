import Combine
import Foundation

// Small test boundaries for the three concrete components.
protocol DictationRecording: Sendable {
    /// `onAudio` receives the recording as 16 kHz mono PCM16 while it is captured.
    func start(id: UUID, limit: TimeInterval, onAudio: (@Sendable (Data) -> Void)?) async throws
    func stop(id: UUID) async throws -> Data
    func cancel(id: UUID) async
    func snapshot() async -> AudioRecorderSnapshot
}

protocol DictationTranscribing: Sendable {
    func transcribe(_ audio: Data, model: ModelOption, apiKey: String,
                    timing: TranscriptionTiming?) async throws -> String
}

protocol DictationOutputting: Sendable {
    @MainActor func deliver(_ text: String, mode: OutputModeOption, submitTo: pid_t?,
                           onPasteRead: @escaping @MainActor @Sendable () -> Void) async -> TranscriptOutputOutcome
    @MainActor func copy(_ text: String) async -> TranscriptOutputOutcome
    @MainActor func drain() async
}

extension AudioRecorder: DictationRecording {}
extension TranscriptionClient: DictationTranscribing {}
extension TranscriptOutput: DictationOutputting {}

/// Keys gathered before recording. Transcription uses the selected model's provider; English
/// feedback always uses OpenAI, so with Mistral transcription it has its own, optional key.
struct DictationKeys: Equatable, Sendable {
    let transcription: String
    let feedback: String?

    init(transcription: String, feedback: String?) {
        self.transcription = transcription
        self.feedback = feedback
    }

    /// One key used for both, as with OpenAI transcription.
    init(_ key: String) { self.init(transcription: key, feedback: key) }
}

struct DictationSettings: Equatable {
    var model: ModelOption = .gptTranscribe
    var outputMode: OutputModeOption = .clipboardAutopaste
    var maxRecordingSeconds: TimeInterval = 300
    var englishFeedbackEnabled = false
    var automaticContextEnabled = false
    var contextExcludedBundleIDs: Set<String> = []
    /// Fix mistakes while speaking. Needs a live model.
    var fixesMistakes = false

    var isValid: Bool { maxRecordingSeconds.isFinite && (1...3600).contains(maxRecordingSeconds) }
}

struct DictationContext: Equatable {
    let id: UUID
    let origin: RecordingOrigin
    let settings: DictationSettings
}

enum DictationState: Equatable {
    enum FinishRequest { case stop, cancel }
    case idle
    case starting(DictationContext, requested: FinishRequest?)
    case recording(DictationContext)
    case finishing(DictationContext, discard: Bool)
    case transcribing(DictationContext)
    case delivering(DictationContext)
    case restoringClipboard(DictationContext)
    case failed(id: UUID, message: String)

    var context: DictationContext? {
        switch self {
        case .starting(let context, _), .recording(let context), .finishing(let context, _),
             .transcribing(let context), .delivering(let context), .restoringClipboard(let context): return context
        case .idle, .failed: return nil
        }
    }

    var isBusy: Bool {
        if case .restoringClipboard = self { return false }
        return context != nil
    }
    var isDiscarding: Bool {
        switch self {
        case .starting(_, .cancel), .finishing(_, true): return true
        default: return false
        }
    }
}

@MainActor
struct DictationClock {
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var pause: (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// The sole owner of dictation state, including asynchronous recording preparation.
@MainActor
final class DictationSession: ObservableObject {
    @Published private(set) var state: DictationState = .idle
    @Published private(set) var settings: DictationSettings
    @Published private(set) var level = 0.0
    @Published private(set) var lastTranscript: String?
    @Published private(set) var lastOutcome: TranscriptOutputOutcome?
    /// What a live model has heard so far in this recording. Cleared when the recording is over.
    @Published private(set) var live = LiveWords()

    // Observers enqueue independent work; neither callback is awaited by dictation.
    var onFeedbackTranscript: ((UUID, String, String, FeedbackTextContext?) -> Void)?
    var onDeliveryFinished: ((UUID) -> Void)?

    private let recorder: any DictationRecording
    private let transcriber: any DictationTranscribing
    private let liveTranscriber: any LiveTranscriptionStarting
    private let fixer: any SentenceFixing
    /// How long a finished recording waits for the last fixes before it is pasted as heard.
    private let fixLimit: TimeInterval
    private var recordingFixer: (any SentenceFixing)?
    private var corrections: SentenceCorrections?
    private let output: any DictationOutputting
    private let clock: DictationClock
    private let timingLog: DictationTimingLog?
    private let textContext: any TextContextCapturing
    private var contextCapture: (id: UUID, capture: TextContextCapture)?
    private var currentTiming: DictationTiming?
    private var workflow: Task<Void, Never>?
    private var recordingMonitor: Task<Void, Error>?
    private var submitTarget: pid_t?
    private var shuttingDown = false

    init(settings: DictationSettings = DictationSettings(),
         recorder: any DictationRecording = AudioRecorder(),
         transcriber: any DictationTranscribing = TranscriptionClient(),
         liveTranscriber: any LiveTranscriptionStarting = MistralLiveTranscriber(),
         fixer: any SentenceFixing = SentenceFixClient(client: FeedbackClient(claudeModel: .haiku)),
         fixLimit: TimeInterval = 2,
         output: any DictationOutputting = TranscriptOutput(),
         clock: DictationClock? = nil,
         timingLog: DictationTimingLog? = nil,
         textContext: (any TextContextCapturing)? = nil) {
        self.settings = settings
        self.recorder = recorder
        self.transcriber = transcriber
        self.liveTranscriber = liveTranscriber
        self.fixer = fixer
        self.fixLimit = fixLimit
        self.output = output
        self.clock = clock ?? DictationClock()
        self.timingLog = timingLog
        self.textContext = textContext ?? AccessibilityTextContext()
    }

    @discardableResult
    func updateSettings(_ settings: DictationSettings) -> Bool {
        // Each active workflow already owns an immutable settings snapshot.
        // Updating the defaults here only affects the next recording.
        guard !shuttingDown, settings.isValid else { return false }
        if !settings.automaticContextEnabled || !settings.englishFeedbackEnabled ||
            settings.contextExcludedBundleIDs != self.settings.contextExcludedBundleIDs {
            clearTextContext()
        }
        self.settings = settings
        return true
    }

    /// Enter starting before permission/credential work, so stop requests cannot be lost.
    /// `output` overrides where this one recording goes; practice recordings pass `.none`, which
    /// also skips nearby-text capture and fixes.
    @discardableResult
    func start(origin: RecordingOrigin = .manual, output: OutputModeOption? = nil,
               prepare: @escaping @MainActor () async throws -> DictationKeys) -> UUID? {
        guard !shuttingDown, !state.isBusy else { return nil }
        let id = UUID()
        lastOutcome = nil
        submitTarget = nil
        guard settings.isValid else {
            state = .failed(id: id, message: AudioRecorderError.invalidLimit.localizedDescription)
            return nil
        }
        var snapshot = settings
        if let output {
            snapshot.outputMode = output
            snapshot.automaticContextEnabled = false
            snapshot.fixesMistakes = false // Practice is about what the speaker really said.
        }
        let context = DictationContext(id: id, origin: origin, settings: snapshot)
        // Chosen together with the key that `prepare` loads.
        recordingFixer = snapshot.fixesMistakes && snapshot.model.isLive ? fixer.forOneRecording() : nil
        clearTextContext()
        if snapshot.englishFeedbackEnabled && snapshot.automaticContextEnabled,
           let capture = textContext.start(excluding: snapshot.contextExcludedBundleIDs) {
            contextCapture = (id, capture)
        }
        let timing = timingLog.map { _ in DictationTiming(id: id, now: clock.now) }
        currentTiming = timing
        level = 0
        live = LiveWords()
        state = .starting(context, requested: nil)
        workflow = Task { await self.run(context, timing: timing, prepare: prepare) }
        return id
    }

    func toggle(prepare: @escaping @MainActor () async throws -> DictationKeys) {
        switch state {
        case .idle, .restoringClipboard, .failed: start(origin: .hotkeyToggle, prepare: prepare)
        case .starting, .recording: stop()
        default: break
        }
    }

    func stop() {
        guard !shuttingDown else { return }
        switch state {
        case .starting(let context, nil):
            currentTiming?.mark(.stopRequested)
            state = .starting(context, requested: .stop)
        case .recording(let context):
            currentTiming?.mark(.stopRequested)
            state = .finishing(context, discard: false)
            recordingMonitor?.cancel()
        default: break
        }
    }

    /// Finish & Send is available only while recording with automatic paste enabled.
    @discardableResult
    func stopAndSubmit(to targetPID: pid_t) -> Bool {
        guard !shuttingDown, targetPID != getpid(), case .recording(let context) = state,
              context.settings.outputMode == .clipboardAutopaste else { return false }
        submitTarget = targetPID
        stop()
        return true
    }

    /// Recording-only cancellation, including capture still starting or releasing its device.
    @discardableResult
    func cancel() -> Bool {
        guard !shuttingDown else { return false }
        switch state {
        case .starting(let context, _):
            clearTextContext()
            state = .starting(context, requested: .cancel)
        case .recording(let context), .finishing(let context, _):
            clearTextContext()
            state = .finishing(context, discard: true)
            recordingMonitor?.cancel()
        default: return false
        }
        return true
    }

    @discardableResult
    func copyLastTranscript() async -> TranscriptOutputOutcome? {
        guard !shuttingDown, let text = lastTranscript else { return nil }
        // Return the explicit copy result to its caller; it must not overwrite session completion.
        return await output.copy(text)
    }

    /// Invalidate completions immediately, then await capture release and any clipboard cleanup.
    func shutdown() async {
        shuttingDown = true
        clearTextContext()
        state = .idle
        workflow?.cancel()
        recordingMonitor?.cancel()
        await workflow?.value
        await output.drain()
        await timingLog?.drain()
        workflow = nil
        currentTiming = nil
        level = 0
        live = LiveWords()
    }

    private func ensureCurrent(_ context: DictationContext) throws {
        try Task.checkCancellation()
        guard !shuttingDown, state.context?.id == context.id else { throw CancellationError() }
    }

    private func clearTextContext() {
        contextCapture?.capture.cancel()
        contextCapture = nil
    }

    private func startLiveTranscription(_ context: DictationContext, apiKey: String) -> (any LiveTranscribing)? {
        guard context.settings.model.isLive else { return nil }
        live = LiveWords(phase: .listening)
        return liveTranscriber.start(model: context.settings.model, apiKey: apiKey) { [weak self] update in
            // The main queue keeps updates in order, which separate tasks would not promise.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(update, for: context) }
            }
        }
    }

    private func receive(_ update: LiveTranscriptionUpdate, for context: DictationContext) {
        guard !shuttingDown, state.context?.id == context.id, live.phase == .listening else { return }
        switch update {
        case .text(let text):
            live.text = text
            corrections?.hear(text)
            showFixes()
        case .lost: live.phase = .lost
        }
    }

    private func startFixing(_ context: DictationContext, apiKey: String?) {
        guard let recordingFixer else { return }
        corrections = SentenceCorrections(fixer: recordingFixer, apiKey: apiKey ?? "", now: clock.now) { [weak self] in
            guard let self, !self.shuttingDown, self.state.context?.id == context.id else { return }
            self.showFixes()
        }
    }

    private func showFixes() {
        guard let corrections, live.phase != .off else { return }
        var next = live
        next.fixes = corrections.fixes(in: live.text)
        next.fixesFailing = corrections.isFailing
        if next != live { live = next }
    }

    /// The transcript to paste. Feedback still gets what the speaker really said.
    private func fixed(_ said: String, timing: DictationTiming?) async -> String {
        guard let corrections else { return said }
        // The final transcript can differ slightly from the words shown so far.
        live.text = said
        let text = await corrections.finish(said, within: fixLimit)
        timing?.mark(.fixesFinished)
        timing?.fixes = corrections.report
        if live.phase != .off { showFixes() }
        return text
    }

    /// A live transcript is already nearly complete here. If its connection failed, the finished
    /// recording is uploaded instead, so a dropped connection never costs the speaker their words.
    private func transcript(of audio: Data, live: (any LiveTranscribing)?, context: DictationContext,
                            apiKey: String, timing: DictationTiming?) async throws -> String {
        if let live {
            do { return try await live.finish() }
            catch TranscriptionError.emptyTranscript { throw TranscriptionError.emptyTranscript }
            catch { try ensureCurrent(context) }
        }
        return try await transcriber.transcribe(audio, model: context.settings.model.uploadModel, apiKey: apiKey,
                                                timing: timing?.transcription)
    }

    private func waitForRecordingToFinish(_ context: DictationContext) async throws {
        guard case .recording = state else { return }
        let deadline = clock.now() + context.settings.maxRecordingSeconds
        // One monitor per recording keeps meter polling separate from the workflow. Stop can
        // interrupt its sleep without cancelling WAV finalization, transcription, or delivery.
        let monitor = Task {
            while case .recording = self.state {
                let snapshot = await self.recorder.snapshot()
                try self.ensureCurrent(context)
                guard case .recording = self.state else { break }
                guard snapshot.id == context.id else { throw AudioRecorderError.staleSession }
                if snapshot.phase == .failed { throw CaptureFailure(message: snapshot.error ?? "Audio capture failed.") }
                guard snapshot.phase == .recording || snapshot.phase == .finished else { throw AudioRecorderError.noAudio }
                self.level = snapshot.level
                if snapshot.phase == .finished || self.clock.now() >= deadline {
                    self.currentTiming?.mark(.stopRequested)
                    self.state = .finishing(context, discard: false)
                    break
                }
                try await self.clock.pause(0.05)
            }
        }
        recordingMonitor = monitor
        defer { recordingMonitor = nil }
        do { try await monitor.value }
        catch is CancellationError {
            try ensureCurrent(context)
            // Only an explicit recording command may interrupt polling and continue this workflow.
            guard monitor.isCancelled, case .finishing = state else { throw CancellationError() }
        }
    }

    private func run(_ context: DictationContext, timing: DictationTiming?,
                     prepare: @MainActor () async throws -> DictationKeys) async {
        var captureReleased = false
        var liveTranscription: (any LiveTranscribing)?
        var fixing: SentenceCorrections?
        var timingOutcome = DictationTiming.Outcome.cancelled
        defer {
            liveTranscription?.cancel()
            // A newer recording may already have its own fixes.
            if let used = fixing { used.cancel(); if corrections === used { corrections = nil } }
            if contextCapture?.id == context.id { clearTextContext() }
            if let report = timing?.report(outcome: timingOutcome) { timingLog?.append(report) }
        }
        do {
            try ensureCurrent(context)
            if state.isDiscarding { throw CancellationError() }
            let keys = try await prepare()
            let apiKey = keys.transcription
            try ensureCurrent(context)
            if state.isDiscarding { throw CancellationError() }
            // Stopping during a permission prompt must not capture speech after the prompt closes.
            if case .starting(_, .stop) = state { throw CancellationError() }
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranscriptionError.authentication
            }
            // Connecting starts alongside the microphone; speech is queued until both are ready.
            corrections = nil
            startFixing(context, apiKey: keys.feedback)
            fixing = corrections
            let live = startLiveTranscription(context, apiKey: apiKey)
            liveTranscription = live
            let onAudio: (@Sendable (Data) -> Void)? = live.map { live in { @Sendable pcm in live.append(pcm) } }
            try await recorder.start(id: context.id, limit: context.settings.maxRecordingSeconds,
                                     onAudio: onAudio)
            try ensureCurrent(context)
            switch state {
            case .starting(_, .cancel): state = .finishing(context, discard: true)
            case .starting(_, .stop): state = .finishing(context, discard: false)
            case .starting: state = .recording(context)
            default: throw CancellationError()
            }

            try await waitForRecordingToFinish(context)
            try ensureCurrent(context)
            if state.isDiscarding { throw CancellationError() }
            let audio: Data
            do {
                timing?.mark(.finalizationStarted)
                defer { timing?.mark(.finalizationFinished) }
                audio = try await recorder.stop(id: context.id)
            }
            try ensureCurrent(context)
            if state.isDiscarding { throw CancellationError() }
            level = 0
            state = .transcribing(context)
            let response: String
            do {
                timing?.mark(.transcriptionStarted)
                defer { timing?.mark(.transcriptionFinished) }
                response = try await transcript(of: audio, live: live, context: context, apiKey: apiKey, timing: timing)
            }
            try ensureCurrent(context)
            guard case .transcribing = state else { throw CancellationError() }
            let said = response.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !said.isEmpty else { throw TranscriptionError.emptyTranscript }
            let text = await fixed(said, timing: timing)
            try ensureCurrent(context)
            // Release the recorder's cached WAV before delivery can make capture available again.
            await recorder.cancel(id: context.id)
            captureReleased = true
            try ensureCurrent(context)
            lastTranscript = text
            state = .delivering(context)
            if context.settings.englishFeedbackEnabled {
                let captured = contextCapture?.id == context.id ? contextCapture?.capture.take() : nil
                clearTextContext()
                // An empty key reports "add an OpenAI key" in the feedback status, not a dictation failure.
                onFeedbackTranscript?(context.id, said, keys.feedback ?? "", captured)
            }
            timing?.mark(.deliveryStarted)
            let submitTo = submitTarget
            let outcome = await output.deliver(text, mode: context.settings.outputMode, submitTo: submitTo, onPasteRead: { [weak self] in
                timing?.mark(.pasteRead)
                guard submitTo == nil, let self, !self.shuttingDown, self.state.context?.id == context.id,
                      case .delivering = self.state else { return }
                self.state = .restoringClipboard(context)
            })
            timing?.mark(.outputFinished)
            timingOutcome = outcome.isFailure ? .failed : .completed
            if !shuttingDown { onDeliveryFinished?(context.id) }
            // A newer recording may already own the session. Cleanup must not change it or
            // release its recorder; shutdown still waits for all queued output through drain().
            guard !shuttingDown, state.context?.id == context.id else { return }
            lastOutcome = outcome
            self.live = LiveWords()
            state = outcome.isFailure ? .failed(id: context.id, message: outcome.message) : .idle
        } catch {
            let cancelledTask = error is CancellationError
            timingOutcome = (cancelledTask || state.isDiscarding) ? .cancelled : .failed
            // start/stop failures also pass through explicit cleanup before a retry is enabled.
            if !captureReleased { await recorder.cancel(id: context.id) }
            guard !shuttingDown, state.context?.id == context.id else { return }
            level = 0
            self.live = LiveWords()
            state = (state.isDiscarding || cancelledTask) ? .idle : .failed(id: context.id, message: error.localizedDescription)
        }
    }
}

/// The words a live model has written for the current recording.
struct LiveWords: Equatable {
    enum Phase { case off, listening, lost }
    /// `.off` when the model transcribes only after the recording ends.
    var phase = Phase.off
    /// As heard.
    var text = ""
    /// Fixed sentences, by their position in `text`.
    var fixes: [Int: String] = [:]
    var fixesFailing = false
}

private struct CaptureFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
