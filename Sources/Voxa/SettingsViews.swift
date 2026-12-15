import AppKit
import SwiftUI

private typealias SettingsState<Value> = SwiftUI.State<Value>

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, shortcuts, privacy, apiKey
    var id: Self { self }
    var title: String {
        switch self {
        case .general: return "General"
        case .shortcuts: return "Shortcuts"
        case .privacy: return "Privacy"
        case .apiKey: return "API Keys"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .privacy: return "hand.raised"
        case .apiKey: return "key.horizontal"
        }
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let keywords: String
        switch self {
        case .general: keywords = "permissions microphone accessibility input monitoring access system settings"
        case .shortcuts: keywords = "keyboard start stop finish send save feedback cancel close escape"
        case .privacy: keywords = "English feedback practice nearby text context excluded apps data storage retention"
        case .apiKey: keywords = "OpenAI Mistral Voxtral Anthropic Claude English feedback service API key connection credentials storage Keychain"
        }
        return query.isEmpty || (title + " " + keywords).localizedStandardContains(query)
    }
}

struct SettingsShortcutRow: View {
    let title: String
    let detail: String
    let shortcut: String
    var recording = false
    var divider = true
    var onRecord: () -> Void
    var onCancel: () -> Void

    var body: some View {
        SettingsRow(title: title, detail: detail, divider: divider) {
            Button(action: recording ? onCancel : onRecord) {
                Text(shortcut).font(Look.text(13, .semibold))
                    .foregroundStyle(recording ? Look.onLime : Look.ink)
                    .padding(.horizontal, 14).frame(minWidth: 84).frame(height: 32)
                    .background(recording ? Look.lime : Look.inset, in: Capsule())
                    .contentShape(Capsule())
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) shortcut")
            .accessibilityValue(recording ? "Recording shortcut" : shortcut)
            .accessibilityHint(recording ? "Press your new shortcut, or click to cancel." : "Click to change this shortcut.")
            .help(recording ? "Press your new shortcut. Click here to cancel." : "Click the key combination to change it")
        }
    }
}

/// One key per transcription service. English feedback and practice checks always use OpenAI.
struct APIKeySettingsView: View {
    let source: String
    let selectedProvider: TranscriptionProvider
    let configured: (TranscriptionProvider) -> Bool
    @Binding var openAIInput: String
    @Binding var mistralInput: String
    var anthropicInput: Binding<String> = .constant("")
    var feedbackService: FeedbackService = .openAI
    var onFeedbackService: (FeedbackService) -> Void = { _ in }
    var claudeModel: ClaudeModel = .sonnet
    var onClaudeModel: (ClaudeModel) -> Void = { _ in }
    var busy = false
    var saving = false
    var errors: [TranscriptionProvider: String] = [:]
    var onSave: (TranscriptionProvider) -> Void

    var body: some View {
        SettingsPage(title: "API Keys", subtitle: "Connect the services used for dictation and English feedback.") {
            SettingsCard(title: "English feedback",
                         footer: "Writes your reviews, checks Say it again and runs practice. Transcription is set by the Model menu.") {
                SettingsRow(title: "Service", detail: feedbackService == .openAI ? "OpenAI · \(FeedbackClient.model)" : "Anthropic",
                            divider: false) {
                    segments(FeedbackService.allCases, selected: feedbackService, title: \.name, action: onFeedbackService)
                }
                if feedbackService == .anthropic {
                    SettingsRow(title: "Model", detail: claudeModel.detail) {
                        segments(ClaudeModel.allCases, selected: claudeModel, title: \.name, action: onClaudeModel)
                    }
                }
                if !configured(feedbackService.keyProvider) {
                    Text("Add a \(feedbackService.keyProvider.name) key below to use it.")
                        .font(Look.text(13, .medium)).foregroundStyle(Look.wrong)
                        .padding(.bottom, 12)
                }
            }
            keyCard(.openAI, input: $openAIInput,
                    use: "Used for dictation with GPT models, and for English feedback when OpenAI is chosen above.")
            keyCard(.anthropic, input: anthropicInput,
                    use: "Used for English feedback, Say it again and practice when Claude is chosen above. Claude doesn’t transcribe audio.")
            keyCard(.mistral, input: $mistralInput,
                    use: "Used only for dictation with Voxtral.")
        }
    }

    private func segments<Option: Identifiable & Equatable>(_ options: [Option], selected: Option,
                                                           title: KeyPath<Option, String>,
                                                           action: @escaping (Option) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selected
                Button { action(option) } label: {
                    Text(option[keyPath: title]).font(Look.text(13, isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Look.onSolid : Look.secondary)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background(isSelected ? Look.solid : .clear, in: Capsule())
                        .contentShape(Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3).background(Look.inset, in: Capsule())
    }

    private func keyCard(_ provider: TranscriptionProvider, input: Binding<String>, use: String) -> some View {
        let configured = configured(provider)
        let canSave = !busy && source != "env" && !input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return SettingsCard(title: provider == selectedProvider ? "\(provider.name) · current dictation model" : provider.name,
            footer: source == "env"
                ? "\(use) This key comes from \(provider.environmentVariable). Update it in the environment, then restart Voxa."
                : "\(use) Your saved key stays private in macOS Keychain.") {
            SettingsRow(title: "Status", detail: source == "keychain" ? "Stored in macOS Keychain" : "Read from the environment",
                        divider: false) {
                SettingsStatus(text: configured ? "Configured" : "Not configured", good: configured)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(configured ? "Replace API key" : "API key").font(Look.text(14, .semibold)).foregroundStyle(Look.ink)
                HStack(spacing: 10) {
                    SettingsField {
                        SecureField("Paste your \(provider.name) API key", text: input)
                            .accessibilityLabel("\(provider.name) API key")
                            .accessibilityHint(configured ? "A key is saved. Enter a new key to replace it." : "Enter your API key.")
                            .onSubmit { if canSave { onSave(provider) } }
                    }
                    .disabled(busy || source == "env")
                    Button(saving ? "Saving…" : (configured ? "Replace" : "Save")) { onSave(provider) }
                        .buttonStyle(LookButtonStyle(kind: .solid, height: 40)).disabled(!canSave)
                }
                if let error = errors[provider], !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle").font(Look.text(13))
                        .foregroundStyle(Look.wrong).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
        }
    }
}

struct ShortcutsSettingsView: View {
    @ObservedObject var recorder: HotkeyRecorder
    let toggle: HotkeyOption
    let finishAndSubmit: HotkeyOption
    let saveFeedback: HotkeyOption
    let cancel: HotkeyOption
    var compareFeedback = HotkeyOption.defaultCompareFeedback
    var retryFeedback = HotkeyOption.defaultRetryFeedback
    var canEdit = true
    var canSubmit = true

    var body: some View {
        SettingsPage(title: "Shortcuts", subtitle: "Click a key combination, then press your new shortcut.") {
            if let target = recorder.target {
                Text(target == .cancel
                     ? "Release the keys to save. Click the shortcut again to cancel. Escape can be assigned here."
                     : "Release the keys to save. Press Esc or click the shortcut again to cancel.")
                    .font(Look.text(13, .medium)).foregroundStyle(Look.onLime)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Look.lime, in: Capsule())
            }
            SettingsCard(title: "Dictation", footer: canSubmit ? nil : "Finish & Send requires Autopaste.") {
                row("Start / Stop", detail: "Press again to finish and paste.", current: toggle, target: .toggle, divider: false)
                row("Finish & Send", detail: "Paste and press Return while recording.", current: finishAndSubmit, target: .finishAndSubmit)
            }
            SettingsCard(title: "Feedback",
                         footer: "These act only while a recording or a review is showing. Otherwise the keys type normally.") {
                row("Cancel / Close", detail: "Discard dictation or close feedback.", current: cancel, target: .cancel, divider: false)
                row("Done", detail: "Close feedback when you have read it.", current: saveFeedback, target: .saveFeedback)
                row("Compare", detail: "Show or hide your sentences next to the natural version.", current: compareFeedback, target: .compareFeedback)
                row("Say it again", detail: "Record the same idea once more. Nothing is pasted.", current: retryFeedback, target: .retryFeedback)
            }
        }
        .disabled(!canEdit)
    }

    private func row(_ title: String, detail: String, current: HotkeyOption, target: HotkeyRecordingTarget,
                     divider: Bool = true) -> some View {
        SettingsShortcutRow(title: title, detail: detail,
            shortcut: recorder.target == target ? (recorder.preview?.symbolLabel ?? "Type shortcut") : current.symbolLabel,
            recording: recorder.target == target, divider: divider,
            onRecord: { recorder.start(target: target, current: current) }, onCancel: { recorder.stop() })
    }
}

@MainActor
struct VoxaSettingsView: View {
    @ObservedObject var controller: AppController
    @StateObject private var hotkeyRecorder = HotkeyRecorder()
    @SettingsState private var selection: SettingsPane? = .general
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsSidebarLayout(selection: $selection) {
            VStack(spacing: 0) {
                page
                if let error = controller.errorMessage, !error.isEmpty {
                    SettingsBanner(message: error, busy: controller.isBusy) { controller.retrySetup() }
                        .padding(.leading, 18).padding(.trailing, 32).padding(.bottom, 18)
                }
            }
        }
        .onExitCommand {
            if hotkeyRecorder.target != nil { hotkeyRecorder.stop() } else { dismiss() }
        }
        .onAppear {
            configureHotkeyRecorder()
            controller.refreshPermissions()
            if controller.isReady && !controller.isAPIKeySet { selection = .apiKey }
        }
        .onChange(of: selection) { _ in hotkeyRecorder.stop(); controller.apiKeyInput = ""; controller.mistralKeyInput = ""; controller.anthropicKeyInput = "" }
        .onDisappear { hotkeyRecorder.stop(); controller.apiKeyInput = ""; controller.mistralKeyInput = ""; controller.anthropicKeyInput = "" }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hotkeyRecorder.stop()
        }
    }

    @ViewBuilder private var page: some View {
        switch selection ?? .general {
        case .general:
            GeneralSettingsView(permissions: controller.permissions, canRequestMicrophone: !controller.isBusy,
                onRequestMicrophone: controller.requestMicrophonePermission)
        case .shortcuts:
            ShortcutsSettingsView(recorder: hotkeyRecorder, toggle: controller.toggleHotkey,
                finishAndSubmit: controller.finishAndSubmitHotkey, saveFeedback: controller.saveFeedbackHotkey,
                cancel: controller.cancelHotkey, compareFeedback: controller.compareFeedbackHotkey,
                retryFeedback: controller.retryFeedbackHotkey,
                canEdit: !controller.isBusy && controller.isReady,
                canSubmit: controller.outputMode == .clipboardAutopaste)
        case .privacy:
            PrivacySettingsView(excludedApps: controller.preferences.contextExcludedApps,
                transcriptionProvider: controller.model.provider, feedbackService: controller.feedbackService,
                canEdit: controller.canEditDictationSettings,
                onExclude: controller.excludeContextApp, onAllow: controller.allowContextApp)
        case .apiKey:
            APIKeySettingsView(source: controller.apiKeySource, selectedProvider: controller.model.provider,
                configured: controller.isKeySet, openAIInput: $controller.apiKeyInput,
                mistralInput: $controller.mistralKeyInput, anthropicInput: $controller.anthropicKeyInput,
                feedbackService: controller.feedbackService, onFeedbackService: controller.setFeedbackService,
                claudeModel: controller.claudeModel, onClaudeModel: controller.setClaudeModel,
                busy: controller.isBusy, saving: controller.isSavingKey,
                errors: controller.apiKeyErrors, onSave: controller.saveAPIKey(for:))
        }
    }

    private func configureHotkeyRecorder() {
        hotkeyRecorder.onCommit = { target, hotkey in
            switch target {
            case .toggle: controller.setToggleHotkey(hotkey)
            case .finishAndSubmit: controller.setFinishAndSubmitHotkey(hotkey)
            case .saveFeedback: controller.setSaveFeedbackHotkey(hotkey)
            case .cancel: controller.setCancelHotkey(hotkey)
            case .compareFeedback: controller.setCompareFeedbackHotkey(hotkey)
            case .retryFeedback: controller.setRetryFeedbackHotkey(hotkey)
            }
        }
        hotkeyRecorder.onCaptureStateChanged = { controller.setHotkeyCaptureEnabled($0) }
    }
}

enum HotkeyRecordingTarget: Equatable {
    case toggle
    case finishAndSubmit
    case saveFeedback
    case cancel
    case compareFeedback
    case retryFeedback
}

final class HotkeyRecorder: ObservableObject {
    @Published private(set) var target: HotkeyRecordingTarget?
    @Published private(set) var preview: HotkeyOption?

    var onCommit: ((HotkeyRecordingTarget, HotkeyOption) -> Void)?
    var onCaptureStateChanged: ((Bool) -> Void)?

    private var localMonitor: Any?
    private var recordedModifiers: HotkeyModifiers = []
    private var recordedKeyCodes: Set<UInt16> = []
    private var keyDisplayOverrides: [UInt16: String] = [:]
    private var pendingHotkey: HotkeyOption?

    func start(target: HotkeyRecordingTarget, current: HotkeyOption) {
        stop()

        self.target = target
        preview = nil
        onCaptureStateChanged?(true)

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            // A nil result consumes the event, including Escape; don't forward it
            // to the Settings window's cancel action or its focused text field.
            return self.handle(event)
        }
    }

    func stop() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }

        let wasRecording = target != nil
        target = nil
        preview = nil
        recordedModifiers = []
        recordedKeyCodes.removeAll()
        keyDisplayOverrides.removeAll()
        pendingHotkey = nil

        if wasRecording {
            onCaptureStateChanged?(false)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard target != nil else {
            return event
        }

        switch event.type {
        case .keyDown:
            if event.keyCode == KeyCode.escape && event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty
                && target != .cancel {
                stop()
                return nil
            }

            guard !event.isARepeat, !HotkeyOption.isModifierKeyCode(event.keyCode) else {
                return nil
            }

            recordedModifiers = HotkeyModifiers(eventFlags: event.modifierFlags)
            recordedKeyCodes.insert(event.keyCode)
            keyDisplayOverrides[event.keyCode] = HotkeyOption.displayName(
                forKeyCode: event.keyCode,
                characters: event.charactersIgnoringModifiers
            )
            updatePendingHotkey()
            return nil

        case .keyUp:
            guard !HotkeyOption.isModifierKeyCode(event.keyCode) else {
                return nil
            }

            recordedModifiers = HotkeyModifiers(eventFlags: event.modifierFlags)
            recordedKeyCodes.remove(event.keyCode)
            if recordedKeyCodes.isEmpty && recordedModifiers.isEmpty {
                commitPendingHotkey()
            }
            return nil

        case .flagsChanged:
            recordedModifiers = HotkeyModifiers(eventFlags: event.modifierFlags)
            if recordedKeyCodes.isEmpty && recordedModifiers.isEmpty {
                commitPendingHotkey()
            } else {
                updatePendingHotkey()
            }
            return nil

        default:
            return event
        }
    }

    private func updatePendingHotkey() {
        let sortedKeyCodes = recordedKeyCodes.sorted()
        if sortedKeyCodes.isEmpty {
            if let modifierOnly = HotkeyOption.modifierOnly(recordedModifiers) {
                preview = modifierOnly
                pendingHotkey = modifierOnly
            }
            return
        }

        let keyDisplays = sortedKeyCodes.map { keyCode in
            keyDisplayOverrides[keyCode] ?? HotkeyOption.displayName(forKeyCode: keyCode, characters: nil)
        }

        let hotkey = HotkeyOption(
            keyCodes: sortedKeyCodes,
            modifiers: recordedModifiers,
            keyDisplays: keyDisplays
        )
        preview = hotkey
        pendingHotkey = hotkey
    }

    private func commitPendingHotkey() {
        guard let pendingHotkey else {
            stop()
            return
        }

        commit(pendingHotkey)
    }

    private func commit(_ hotkey: HotkeyOption) {
        guard let target else {
            return
        }

        stop()
        onCommit?(target, hotkey)
    }
}
