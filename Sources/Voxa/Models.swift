import Foundation

enum RecordingOrigin {
    case manual
    case hotkeyToggle
}

/// A service Voxa keeps an API key for. OpenAI and Mistral transcribe; OpenAI or Anthropic (Claude)
/// handle English feedback, Say it again and practice, whichever `FeedbackService` is chosen.
enum TranscriptionProvider: String, CaseIterable, Identifiable, Sendable {
    case openAI, mistral, anthropic

    var id: String { rawValue }
    var name: String {
        switch self {
        case .openAI: return "OpenAI"
        case .mistral: return "Mistral"
        case .anthropic: return "Anthropic"
        }
    }
    var environmentVariable: String {
        switch self {
        case .openAI: return "OPENAI_API_KEY"
        case .mistral: return "MISTRAL_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        }
    }
}

/// Who writes English feedback, checks a second try and runs practice.
enum FeedbackService: String, CaseIterable, Identifiable, Sendable {
    case openAI = "openai"
    case anthropic

    var id: String { rawValue }
    var name: String { self == .openAI ? "OpenAI" : "Claude" }
    /// The key it needs.
    var keyProvider: TranscriptionProvider { self == .openAI ? .openAI : .anthropic }

    static func fromRawOrDefault(_ raw: String) -> FeedbackService { FeedbackService(rawValue: raw) ?? .openAI }
}

/// Which Claude model writes feedback. All three take the same request.
enum ClaudeModel: String, CaseIterable, Identifiable, Sendable {
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"
    case opus = "claude-opus-5-5"

    var id: String { rawValue }
    var name: String {
        switch self {
        case .sonnet: return "Sonnet 5.5"
        case .haiku: return "Haiku 5.5"
        case .opus: return "Opus 5.5"
        }
    }
    var detail: String {
        switch self {
        case .sonnet: return "Fast and careful. A good default."
        case .haiku: return "Fastest and cheapest. May miss subtler fixes."
        case .opus: return "Most careful, slower, about twice Sonnet's price."
        }
    }
    /// Server-side fallback on a safety decline. Haiku 5.5 has none.
    var fallsBack: Bool { self != .haiku }

    static func fromRawOrDefault(_ raw: String) -> ClaudeModel { ClaudeModel(rawValue: raw) ?? .sonnet }
}

/// The feedback service and Claude model currently chosen in Settings, read by every feedback
/// request as it starts.
final class FeedbackServiceSetting: @unchecked Sendable {
    static let shared = FeedbackServiceSetting()
    private let lock = NSLock()
    private var stored = FeedbackService.openAI
    private var storedModel = ClaudeModel.sonnet
    var current: FeedbackService {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
    var claudeModel: ClaudeModel {
        get { lock.lock(); defer { lock.unlock() }; return storedModel }
        set { lock.lock(); storedModel = newValue; lock.unlock() }
    }
}

enum ModelOption: String, CaseIterable, Identifiable, Sendable {
    case gptTranscribe = "gpt-transcribe"
    case gpt4oMiniTranscribe = "gpt-4o-mini-transcribe"
    case voxtralSmallTranscribe = "voxtral-small-transcribe-3-0"
    case voxtralRealtime = "voxtral-mini-transcribe-realtime-3"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gptTranscribe:
            return "GPT-Transcribe"
        case .gpt4oMiniTranscribe:
            return "GPT-4o Mini Transcribe"
        case .voxtralSmallTranscribe:
            return "Voxtral Small Transcribe 3 (Mistral)"
        case .voxtralRealtime:
            return "Voxtral Mini Realtime 3 (Mistral, live)"
        }
    }

    /// Transcribes while the speaker talks, instead of after the recording ends.
    var isLive: Bool { self == .voxtralRealtime }

    /// The model that takes a finished recording: for a live model, the one that steps in when the
    /// live connection fails, and the one that hears spoken practice answers.
    var uploadModel: ModelOption { self == .voxtralRealtime ? .voxtralSmallTranscribe : self }

    var provider: TranscriptionProvider {
        switch self {
        case .gptTranscribe, .gpt4oMiniTranscribe: return .openAI
        case .voxtralSmallTranscribe, .voxtralRealtime: return .mistral
        }
    }

    static func fromRawOrDefault(_ raw: String) -> ModelOption {
        ModelOption(rawValue: raw) ?? .gptTranscribe
    }
}

enum OutputModeOption: String, CaseIterable, Identifiable {
    case clipboardAutopaste = "clipboard_autopaste"
    case clipboardOnly = "clipboard_only"
    case none = "none"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .clipboardAutopaste:
            return "Autopaste (Keep Clipboard)"
        case .clipboardOnly:
            return "Clipboard Only"
        case .none:
            return "None"
        }
    }

    static func fromRawOrDefault(_ raw: String) -> OutputModeOption {
        OutputModeOption(rawValue: raw) ?? .clipboardAutopaste
    }
}
