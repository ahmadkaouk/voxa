import AppKit
import Combine
import SwiftUI

/// Application setup, presentation effects, and OS lifecycle wiring. DictationSession owns all
/// recording state.
@MainActor
final class AppController: ObservableObject {
    let session: DictationSession
    let practice: PracticeSession
    let feedback = FeedbackController(coachStore: CoachStore())
    @Published private(set) var preferences = Preferences()
    @Published private(set) var isSettingUp = false
    @Published private(set) var isSavingKey = false
    @Published private(set) var isReady = false
    @Published private(set) var setupError: String?
    @Published private(set) var settingsError: String?
    @Published private(set) var permissions = Permissions.current()
    @Published private(set) var isOpenAIKeySet = false
    @Published private(set) var isMistralKeySet = false
    @Published private(set) var isAnthropicKeySet = false
    @Published private(set) var apiKeyErrors: [TranscriptionProvider: String] = [:]
    @Published var apiKeyInput = ""
    @Published var mistralKeyInput = ""
    @Published var anthropicKeyInput = ""

    private let store: PreferencesStore
    private let keychain: Keychain
    private let mistralKeychain: Keychain
    private let anthropicKeychain: Keychain
    private let hotkeys = GlobalHotkeyBridge()
    private lazy var overlay = DynamicIslandController(feedback: feedback)
    private let practiceWindow = PracticeWindowController()
    private let sounds = DictationSoundController()
    private var subscriptions = Set<AnyCancellable>()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var setupTask: Task<Void, Never>?
    private var keyTask: Task<Void, Never>?
    private var completionPresentation: Task<Void, Never>?
    private var showingOutputCompletion = false
    private var overlayCancelled = false
    private var closing = false
    private var capturingHotkey = false
    /// Practice recordings: never pasted, and without the "output disabled" notice.
    private var quietRecordings = Set<UUID>()
    private var recordingStarted: (id: UUID, at: TimeInterval)?
    private var lastFinishedRecording: UUID?

    init() {
        let recorder = AudioRecorder()
        session = DictationSession(recorder: recorder,
                                   transcriber: TranscriptionClient.configured(),
                                   liveTranscriber: MistralLiveTranscriber.configured(),
                                   fixer: SentenceFixClient.configured(),
                                   timingLog: DictationTimingLog.configured())
        practice = PracticeSession(recorder: recorder)
        store = PreferencesStore()
        keychain = Keychain(provider: .openAI)
        mistralKeychain = Keychain(provider: .mistral)
        anthropicKeychain = Keychain(provider: .anthropic)
        practice.prepare = { [weak self] microphone in
            guard let self, !self.closing, self.session.state.context == nil else { throw CancellationError() }
            let model = self.model
            let keys: DictationKeys
            if microphone { keys = try await self.recordingPreparation()() }
            else {
                let check = try await self.storedKey(self.feedbackService.keyProvider,
                                                     source: self.preferences.apiKeySource, required: true)
                keys = DictationKeys(transcription: check ?? "", feedback: check)
            }
            // Answers are checked by the feedback service, whichever service transcribes them.
            guard let checkKey = keys.feedback else { throw FeedbackError.authentication }
            return PracticeCredentials(apiKey: checkKey, model: model, transcriptionKey: keys.transcription)
        }
        practice.onFinished = { [weak self] in self?.feedback.coach.recordPractice() }
        practice.$isPresented.removeDuplicates().sink { [weak self] visible in
            guard let self else { return }
            self.feedback.setPracticeActive(visible)
            if visible {
                self.completionPresentation?.cancel(); self.overlay.hideAll()
                self.practiceWindow.show(self.practice, coach: self.feedback.coach)
            } else { self.practiceWindow.hide() }
            self.objectWillChange.send()
        }.store(in: &subscriptions)
        practice.$phase.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.objectWillChange.send()
                self.present(self.session.state, level: self.session.level)
            }
        }.store(in: &subscriptions)
        session.onFeedbackTranscript = { [weak self] id, text, key, context in
            guard let self else { return }
            if self.feedback.isRetry(id) { self.feedback.checkRetry(id: id, transcript: text, apiKey: key) }
            else { self.feedback.analyze(id: id, transcript: text, apiKey: key, context: context) }
        }
        feedback.onSayItAgain = { [weak self] in self?.startQuietRecording() ?? false }
        feedback.onStopRetry = { [weak self] in self?.session.stop() }
        feedback.onCancelRetry = { [weak self] in _ = self?.session.cancel() }
        session.onDeliveryFinished = { [weak self] id in self?.feedback.deliveryFinished(id: id) }
        _ = overlay // Start observing feedback before any analysis can finish.
        feedback.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        hotkeys.onSaveFeedback = { [weak self] in
            guard let self, self.isReady, !self.closing, !self.capturingHotkey else { return false }
            return self.feedback.finishReview()
        }
        hotkeys.onDiscardFeedback = { [weak self] in
            guard let self, self.isReady, !self.closing, !self.capturingHotkey else { return false }
            return self.feedback.discardReview()
        }
        hotkeys.onCompareFeedback = { [weak self] in
            guard let self, self.isReady, !self.closing, !self.capturingHotkey else { return false }
            return self.feedback.toggleComparison()
        }
        hotkeys.onRetryFeedback = { [weak self] in
            guard let self, self.isReady, !self.closing, !self.capturingHotkey else { return false }
            return self.feedback.sayItAgain()
        }
        hotkeys.onCancelDictation = { [weak self] in
            guard let self, self.isReady, !self.closing, !self.capturingHotkey else { return false }
            // Hide immediately, including while the recorder releases its device.
            let wasCancelled = self.overlayCancelled
            self.overlayCancelled = true
            guard self.session.cancel() else { self.overlayCancelled = wasCancelled; return false }
            self.overlay.hide()
            return true
        }
        hotkeys.onFinishAndSubmit = { [weak self] in
            guard let self, self.canStart,
                  let target = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
            return self.session.stopAndSubmit(to: target)
        }
        hotkeys.onToggleActivated = { [weak self] in
            guard let self, self.canStart else { return }
            self.session.toggle(prepare: self.recordingPreparation())
        }
        session.$state.removeDuplicates().scan((DictationState.idle, DictationState.idle)) { ($0.1, $1) }
            .sink { [weak self] previous, next in
                guard let self else { return }
                if case .starting = next, previous.context?.id != next.context?.id { self.overlayCancelled = false }
                if let finished = previous.context?.id, next.context == nil { self.lastFinishedRecording = finished }
                let now = ProcessInfo.processInfo.systemUptime
                if case .recording(let context) = next, self.recordingStarted?.id != context.id {
                    self.recordingStarted = (context.id, now)
                } else if case .recording(let context) = previous, let started = self.recordingStarted, started.id == context.id {
                    self.feedback.noteRecording(id: context.id, seconds: now - started.at)
                    self.recordingStarted = nil
                }
                self.feedback.updateDictation(next)
                self.objectWillChange.send() // MenuBarExtra's symbol also observes this controller.
                if case .recording = next { self.sounds.play(.listeningStarted) }
                if case .transcribing = next { self.sounds.play(.recordingEnded) }
                if case .failed = next { self.sounds.play(.error) }
                if case .idle = next, previous.isDiscarding { self.sounds.play(.recordingEnded) }
                self.present(next, level: self.session.level)
            }.store(in: &subscriptions)
        session.$level.sink { [weak self] level in
            guard let self, self.isReady, !self.closing,
                  case .recording = self.session.state else { return }
            self.overlay.updateLevel(level)
        }.store(in: &subscriptions)
        session.$live.removeDuplicates().sink { [weak self] words in
            guard let self, self.isReady, !self.closing else { return }
            self.overlay.updateLive(words)
        }.store(in: &subscriptions)
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.refreshPermissions() }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidWakeNotification] {
            observe(workspace, name) { $0.refreshPermissions() }
        }
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification] {
            observe(workspace, name) { controller in
                controller.hotkeys.resetForSystemInterruption()
                controller.session.cancel()
                controller.practice.close()
            }
        }
        retrySetup()
    }

    var isBusy: Bool { session.state.isBusy || practice.isBusy || isSettingUp || isSavingKey }
    var canEditDictationSettings: Bool { isReady && !practice.isBusy && !isSettingUp && !isSavingKey && !closing }
    private var canStart: Bool { isReady && !isSettingUp && !isSavingKey && !closing && !capturingHotkey && !practice.isPresented && !practice.isBusy }
    var canOpenPractice: Bool { canStart && session.state.context == nil }
    func showPractice() { if practice.isPresented { practiceWindow.show(practice, coach: feedback.coach) } }
    /// Two minutes of spoken exercises on one habit; with none given, on the current focus.
    func startPractice(_ habit: Habit? = nil) {
        guard canOpenPractice, let habit = habit ?? feedback.coach.focus else { return }
        practice.open(habit)
    }
    var toggleHotkey: HotkeyOption { HotkeyOption.fromRawOrDefault(preferences.toggleHotkey) }
    var finishAndSubmitHotkey: HotkeyOption { HotkeyOption.fromRawOrDefault(preferences.finishAndSubmitHotkey, fallback: .defaultFinishAndSubmit) }
    var saveFeedbackHotkey: HotkeyOption { HotkeyOption.fromRawOrDefault(preferences.saveFeedbackHotkey, fallback: .defaultSaveFeedback) }
    var cancelHotkey: HotkeyOption { HotkeyOption.fromRawOrDefault(preferences.cancelHotkey, fallback: .defaultCancel) }
    var compareFeedbackHotkey: HotkeyOption {
        HotkeyOption.fromRawOrDefault(preferences.compareFeedbackHotkey, fallback: .defaultCompareFeedback)
    }
    var retryFeedbackHotkey: HotkeyOption {
        HotkeyOption.fromRawOrDefault(preferences.retryFeedbackHotkey, fallback: .defaultRetryFeedback)
    }
    var model: ModelOption { session.settings.model }
    var outputMode: OutputModeOption { session.settings.outputMode }
    var maxRecordingSeconds: UInt64 { preferences.maxRecordingSeconds }
    var apiKeySource: String { preferences.apiKeySource }
    /// Whether the selected model can transcribe: its provider has a key.
    var isAPIKeySet: Bool { isKeySet(model.provider) }
    var feedbackService: FeedbackService { FeedbackService.fromRawOrDefault(preferences.feedbackService) }
    var claudeModel: ClaudeModel { ClaudeModel.fromRawOrDefault(preferences.claudeModel) }
    func isKeySet(_ provider: TranscriptionProvider) -> Bool {
        switch provider {
        case .openAI: return isOpenAIKeySet
        case .mistral: return isMistralKeySet
        case .anthropic: return isAnthropicKeySet
        }
    }
    private func keychain(for provider: TranscriptionProvider) -> Keychain {
        switch provider {
        case .openAI: return keychain
        case .mistral: return mistralKeychain
        case .anthropic: return anthropicKeychain
        }
    }
    /// The key for `provider`, or nil. Only the selected provider's Keychain errors are reported,
    /// so an unused provider can never block setup or recording.
    private func storedKey(_ provider: TranscriptionProvider, source: String, required: Bool) async throws -> String? {
        let store = keychain(for: provider)
        if required { return try await store.value(source: source) }
        return (try? await store.value(source: source)) ?? nil
    }
    private func setKeyPresence(_ provider: TranscriptionProvider, _ present: Bool) {
        switch provider {
        case .openAI: isOpenAIKeySet = present
        case .mistral: isMistralKeySet = present
        case .anthropic: isAnthropicKeySet = present
        }
    }
    var errorMessage: String? {
        if case .failed(_, let message) = session.state { return message }
        return setupError ?? settingsError
    }
    var menuBarSymbol: String {
        if setupError != nil { return "exclamationmark.triangle" }
        switch session.state {
        case .idle, .starting, .recording, .restoringClipboard: return "waveform"
        case .finishing, .transcribing: return "waveform.and.mic"
        case .delivering: return "square.and.arrow.up"
        case .failed: return "exclamationmark.triangle"
        }
    }

    func retrySetup() {
        guard !isBusy, !closing else { return }
        isSettingUp = true; isReady = false; setupError = nil; settingsError = nil
        hotkeys.stop()
        setupTask = Task {
            defer { isSettingUp = false }
            do {
                let loaded = try store.load()
                preferences = loaded
                FeedbackServiceSetting.shared.current = FeedbackService.fromRawOrDefault(loaded.feedbackService)
                FeedbackServiceSetting.shared.claudeModel = ClaudeModel.fromRawOrDefault(loaded.claudeModel)
                feedback.setEnabled(loaded.englishFeedbackEnabled)
                _ = session.updateSettings(loaded.dictation)
                try CaptureGuard.check()
                let selected = ModelOption.fromRawOrDefault(loaded.model).provider
                var keysFound: [TranscriptionProvider: Bool] = [:]
                for provider in TranscriptionProvider.allCases {
                    keysFound[provider] = try await storedKey(provider, source: loaded.apiKeySource,
                                                            required: provider == selected) != nil
                }
                try Task.checkCancellation()
                guard !closing else { return }
                for (provider, found) in keysFound { setKeyPresence(provider, found) }
                isReady = true
                updateHotkeyBindings()
                refreshPermissions()
                present(session.state, level: session.level)
            } catch {
                guard !closing else { return }
                setupError = error.localizedDescription
                overlay.hideAll()
            }
        }
    }

    private func recordingPreparation() -> @MainActor () async throws -> DictationKeys {
        let source = preferences.apiKeySource
        let provider = model.provider
        let feedbackProvider = feedbackService.keyProvider
        return { [weak self] in
            guard let self, !self.closing else { throw CancellationError() }
            try CaptureGuard.check()
            defer { self.permissions = Permissions.current() }
            try await Permissions.requestMicrophone()
            try Task.checkCancellation()
            guard let key = try await self.storedKey(provider, source: source, required: true) else {
                self.setKeyPresence(provider, false)
                throw TranscriptionError.authentication
            }
            // Feedback uses its own service's key; without it, feedback reports that, not dictation.
            let feedback = provider == feedbackProvider ? key
                : try await self.storedKey(feedbackProvider, source: source, required: false)
            try Task.checkCancellation()
            try CaptureGuard.check() // Another copy may have launched during a prompt.
            return DictationKeys(transcription: key, feedback: feedback)
        }
    }

    func startRecording() {
        guard canStart else { return }
        session.start(prepare: recordingPreparation())
    }

    var canSpeakFreely: Bool { canStart && preferences.englishFeedbackEnabled && !session.state.isBusy }

    /// A recording for practice: reviewed like any dictation, but never pasted or copied.
    @discardableResult
    func startQuietRecording() -> Bool {
        guard canStart, preferences.englishFeedbackEnabled, !session.state.isBusy,
              let id = session.start(output: OutputModeOption.none, prepare: recordingPreparation()) else { return false }
        quietRecordings = [id]
        return true
    }
    func setHotkeyCaptureEnabled(_ enabled: Bool) {
        capturingHotkey = enabled
        hotkeys.setEnabled(!enabled)
    }

    private func update(duringDictation: Bool = false, _ change: (inout Preferences) -> Void) {
        guard canEditDictationSettings, duringDictation || !session.state.isBusy else { return }
        var next = preferences
        change(&next)
        do {
            try store.save(next)
            _ = session.updateSettings(next.dictation)
            let hotkeysChanged = next.toggleHotkey != preferences.toggleHotkey || next.finishAndSubmitHotkey != preferences.finishAndSubmitHotkey
                || next.saveFeedbackHotkey != preferences.saveFeedbackHotkey || next.cancelHotkey != preferences.cancelHotkey
                || next.compareFeedbackHotkey != preferences.compareFeedbackHotkey
                || next.retryFeedbackHotkey != preferences.retryFeedbackHotkey
            if !next.automaticContextEnabled || next.contextExcludedApps != preferences.contextExcludedApps {
                feedback.contextPreferencesChanged()
            }
            preferences = next
            FeedbackServiceSetting.shared.current = FeedbackService.fromRawOrDefault(next.feedbackService)
            FeedbackServiceSetting.shared.claudeModel = ClaudeModel.fromRawOrDefault(next.claudeModel)
            feedback.setEnabled(next.englishFeedbackEnabled)
            settingsError = nil
            // Non-shortcut edits leave physical key tracking alone.
            if hotkeysChanged {
                updateHotkeyBindings()
                present(session.state, level: session.level)
            }
        } catch { settingsError = error.localizedDescription }
    }
    private func updateHotkeyBindings() {
        hotkeys.updateBindings(toggle: toggleHotkey, finishAndSubmit: finishAndSubmitHotkey,
                               saveFeedback: saveFeedbackHotkey, cancel: cancelHotkey, compareFeedback: compareFeedbackHotkey,
                               retryFeedback: retryFeedbackHotkey)
        feedback.updateShortcuts(save: saveFeedbackHotkey, cancel: cancelHotkey, compare: compareFeedbackHotkey,
                                 retry: retryFeedbackHotkey)
    }

    private func acceptsShortcut(_ value: HotkeyOption, replacing title: String) -> Bool {
        let bindings = [("Start / Stop", toggleHotkey), ("Finish & Send", finishAndSubmitHotkey),
                        ("Done", saveFeedbackHotkey), ("Cancel / Close", cancelHotkey),
                        ("Compare", compareFeedbackHotkey), ("Say it again", retryFeedbackHotkey)]
        if let conflict = bindings.first(where: { $0.0 != title && value.overlaps($0.1) }) {
            settingsError = "Choose a shortcut that doesn’t overlap \(conflict.0)."; return false
        }
        return true
    }

    func setToggleHotkey(_ value: HotkeyOption) {
        guard acceptsShortcut(value, replacing: "Start / Stop") else { return }
        update { $0.toggleHotkey = value.persistedValue }
    }
    func setFinishAndSubmitHotkey(_ value: HotkeyOption) {
        guard value.isValidForSubmit else {
            settingsError = "Finish & Send needs one key plus a modifier, such as Option + G."; return
        }
        guard acceptsShortcut(value, replacing: "Finish & Send") else { return }
        update { $0.finishAndSubmitHotkey = value.persistedValue }
    }
    func setSaveFeedbackHotkey(_ value: HotkeyOption) {
        guard value.isValidForSubmit else {
            settingsError = "Done needs one key plus a modifier, such as Command + S."; return
        }
        guard acceptsShortcut(value, replacing: "Done") else { return }
        update { $0.saveFeedbackHotkey = value.persistedValue }
    }
    func setCancelHotkey(_ value: HotkeyOption) {
        guard value.isValidForCancel else {
            settingsError = "Cancel / Close needs Escape or one key plus a modifier."; return
        }
        guard acceptsShortcut(value, replacing: "Cancel / Close") else { return }
        update { $0.cancelHotkey = value.persistedValue }
    }
    func setCompareFeedbackHotkey(_ value: HotkeyOption) {
        guard value.isValidForSubmit else {
            settingsError = "Compare needs one key plus a modifier, such as Command + D."; return
        }
        guard acceptsShortcut(value, replacing: "Compare") else { return }
        update { $0.compareFeedbackHotkey = value.persistedValue }
    }
    func setRetryFeedbackHotkey(_ value: HotkeyOption) {
        guard value.isValidForSubmit else {
            settingsError = "Say it again needs one key plus a modifier, such as Command + R."; return
        }
        guard acceptsShortcut(value, replacing: "Say it again") else { return }
        update { $0.retryFeedbackHotkey = value.persistedValue }
    }
    func setModel(_ value: ModelOption) { update(duringDictation: true) { $0.model = value.rawValue } }
    func setOutputMode(_ value: OutputModeOption) { update(duringDictation: true) { $0.outputMode = value.rawValue } }
    func setMaxRecordingSeconds(_ value: UInt64) { update(duringDictation: true) { $0.maxRecordingSeconds = value } }
    func setEnglishFeedbackEnabled(_ value: Bool) { update(duringDictation: true) { $0.englishFeedbackEnabled = value } }
    func setAutomaticContextEnabled(_ value: Bool) { update(duringDictation: true) { $0.automaticContextEnabled = value } }
    func setFixMistakesEnabled(_ value: Bool) { update(duringDictation: true) { $0.fixMistakesEnabled = value } }
    /// What is missing before mistakes can be fixed while speaking, or nil.
    var fixMistakesRequirement: String? {
        if !model.isLive { return "needs a live model" }
        return isKeySet(feedbackService.keyProvider) ? nil : "needs your \(feedbackService.keyProvider.name) key"
    }
    func excludeContextApp(_ app: ContextExcludedApp) {
        update(duringDictation: true) {
            if !$0.contextExcludedApps.contains(where: { $0.bundleID == app.bundleID }) { $0.contextExcludedApps.append(app) }
        }
    }
    func allowContextApp(_ bundleID: String) {
        update(duringDictation: true) { $0.contextExcludedApps.removeAll { $0.bundleID == bundleID } }
    }

    func setFeedbackService(_ value: FeedbackService) { update(duringDictation: true) { $0.feedbackService = value.rawValue } }
    func setClaudeModel(_ value: ClaudeModel) { update(duringDictation: true) { $0.claudeModel = value.rawValue } }

    func saveAPIKey(for provider: TranscriptionProvider = .openAI) {
        guard !isBusy, !closing else { return }
        let key: String
        switch provider {
        case .openAI: key = apiKeyInput
        case .mistral: key = mistralKeyInput
        case .anthropic: key = anthropicKeyInput
        }
        let source = preferences.apiKeySource
        let store = keychain(for: provider)
        isSavingKey = true; apiKeyErrors[provider] = nil
        keyTask = Task {
            do {
                try await store.save(key, source: source)
                guard !closing else { return }
                switch provider {
                case .openAI: apiKeyInput = ""
                case .mistral: mistralKeyInput = ""
                case .anthropic: anthropicKeyInput = ""
                }
                setKeyPresence(provider, true)
            } catch { if !closing { apiKeyErrors[provider] = error.localizedDescription } }
            isSavingKey = false
            if !closing, apiKeyErrors[provider] == nil { retrySetup() }
        }
    }

    func copyLastTranscript() {
        Task { _ = await session.copyLastTranscript() }
    }

    func refreshPermissions() {
        guard !closing else { return }
        permissions = Permissions.current()
        if isReady {
            hotkeys.restart()
            hotkeys.setEnabled(!capturingHotkey)
        }
    }

    func requestMicrophonePermission() async {
        guard !isBusy, !closing else { return }
        // Declining the prompt is a permission choice; the row then offers System Settings.
        try? await Permissions.requestMicrophone()
        guard !closing else { return }
        permissions = Permissions.current()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (AppController) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if let self, !self.closing { action(self) } }
        }
        observers.append((center, token))
    }

    private func show(_ phase: ActivityOverlayPhase, title: String, level: Double = 0) {
        guard !closing, isReady else { return }
        overlay.show(phase, content: ActivityOverlayContent(title: title, subtitle: phase == .idle ? toggleHotkey.label : nil,
                     cancelShortcut: cancelHotkey.symbolLabel, stopShortcut: toggleHotkey.symbolLabel),
                     level: level, onStart: { [weak self] in self?.startRecording() },
                     onCancel: { [weak self] in self?.session.cancel() },
                     onStop: { [weak self] in self?.session.stop() })
    }

    private func present(_ state: DictationState, level: Double) {
        guard isReady, !closing, !practice.isPresented, !practice.isBusy else { overlay.hideAll(); return }
        overlay.resume()
        guard !overlayCancelled, !state.isDiscarding else { overlay.hide(); return }
        // Repeated idle updates must not restart the output-disabled notice.
        if showingOutputCompletion {
            if case .idle = state, session.lastOutcome?.showsCompletion == true { return }
        }
        completionPresentation?.cancel()
        showingOutputCompletion = false
        switch state {
        case .starting(_, let requested):
            if requested == nil { show(.listening, title: "Preparing microphone…") }
            else { show(.transcribing, title: "Finishing recording…") }
        case .recording: show(.listening, title: "Listening", level: level)
        case .finishing: show(.transcribing, title: "Finishing recording…")
        case .transcribing, .delivering: show(.transcribing, title: "Transcribing")
        case .restoringClipboard:
            overlay.finishDelivery()
        case .failed: overlay.hide()
        case .idle:
            if let outcome = session.lastOutcome {
                switch outcome {
                case .paste, .copied:
                    overlay.finishDelivery()
                    return
                default: break
                }
                if outcome == .disabled, let id = lastFinishedRecording, quietRecordings.contains(id) {
                    overlay.finishDelivery()
                    return
                }
                if outcome.showsCompletion {
                    showCompletion(title: outcome.message)
                    return
                }
            }
            overlay.hide()
        }
    }

    private func showCompletion(title: String) {
        showingOutputCompletion = true
        show(.outputting, title: title)
        completionPresentation = Task {
            do { try await Task.sleep(nanoseconds: 900_000_000) } catch { return }
            guard !closing else { return }
            switch session.state {
            case .idle, .restoringClipboard: overlay.hide()
            default: break
            }
        }
    }

    func shutdown() async {
        guard !closing else { return }
        closing = true
        hotkeys.stop()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        completionPresentation?.cancel(); setupTask?.cancel(); keyTask?.cancel()
        overlay.shutdown()
        practiceWindow.hide()
        await practice.shutdown()
        await feedback.shutdown()
        await session.shutdown()
        await setupTask?.value
        await keyTask?.value
        apiKeyInput = ""; mistralKeyInput = ""; anthropicKeyInput = ""
    }
    func quit() { NSApplication.shared.terminate(nil) }
}

@MainActor
final class VoxaAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let controller = AppController()
    private var terminationRequested = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !terminationRequested {
            terminationRequested = true
            Task {
                await controller.shutdown()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}
