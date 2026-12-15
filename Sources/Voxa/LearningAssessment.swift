import Foundation

/// Stable categories keep repeated observations comparable without retaining dictated text.
enum LearningFocus: String, Codable, CaseIterable, Sendable {
    case pastTense = "past_tense", agreement, articles, prepositions
    case questionOrder = "question_order", verbForm = "verb_form", plurals, sentenceStructure = "sentence_structure"
    case politeRequests = "polite_requests", givingReasons = "giving_reasons"
    case connectingIdeas = "connecting_ideas", expressingUncertainty = "expressing_uncertainty"

    var label: String {
        switch self {
        case .pastTense: return "Past tense"
        case .agreement: return "Subject–verb agreement"
        case .articles: return "Articles"
        case .prepositions: return "Prepositions"
        case .questionOrder: return "Question word order"
        case .verbForm: return "Verb forms"
        case .plurals: return "Singular and plural"
        case .sentenceStructure: return "Sentence structure"
        case .politeRequests: return "Polite requests"
        case .givingReasons: return "Giving reasons"
        case .connectingIdeas: return "Connecting ideas"
        case .expressingUncertainty: return "Expressing uncertainty"
        }
    }

    var isGrammar: Bool {
        switch self {
        case .politeRequests, .givingReasons, .connectingIdeas, .expressingUncertainty: return false
        default: return true
        }
    }
}

struct FeedbackAnalysis: Equatable, Sendable {
    let feedback: [EnglishFeedback]
    /// The whole dictation said more naturally, piece by piece.
    let natural: [NaturalSentence]
    /// Habits the speaker got right in this dictation, where they could have slipped.
    let used: [String]

    init(feedback: [EnglishFeedback], natural: [NaturalSentence] = [], used: [String] = []) {
        self.feedback = feedback; self.natural = natural; self.used = used
    }

    func validated(for transcript: String) throws -> Self {
        Self(feedback: try EnglishFeedback.validated(feedback, for: transcript),
             natural: NaturalSentence.validated(natural, for: transcript), used: used)
    }
}
