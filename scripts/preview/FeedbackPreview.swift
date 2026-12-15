import AppKit
import SwiftUI

private struct PreviewFeedback: FeedbackAnalyzing {
    let result: FeedbackAnalysis
    func analyze(_ transcript: String, apiKey: String, knownPatterns: Set<LearningFocus>,
                 context: FeedbackTextContext?) async throws -> FeedbackAnalysis { result }
}

private struct PreviewRetry: RetryChecking {
    let outcomes: [RetryOutcome]
    func check(first: String, fixes: [EnglishFeedback], second: String, apiKey: String) async throws -> RetryResult {
        RetryResult(transcript: second, outcomes: outcomes)
    }
}

private actor PreviewRecorder: DictationRecording {
    func start(id: UUID, limit: TimeInterval, onAudio: (@Sendable (Data) -> Void)?) async throws {}
    func stop(id: UUID) async throws -> Data { Data() }
    func cancel(id: UUID) async {}
    func snapshot() async -> AudioRecorderSnapshot { AudioRecorderSnapshot() }
}

private struct PreviewTranscriber: DictationTranscribing {
    func transcribe(_ audio: Data, model: ModelOption, apiKey: String, timing: TranscriptionTiming?) async throws -> String { "" }
}

private struct PreviewPractice: PracticeCoaching {
    let items: [PracticeItem]
    func items(for habit: Habit, apiKey: String) async throws -> [PracticeItem] { items }
    func check(_ said: String, item: PracticeItem, habit: Habit, apiKey: String) async throws -> PracticeCheck {
        EnglishText.spokenWords(said) == EnglishText.spokenWords(item.answer)
            ? PracticeCheck(outcome: .right, better: nil, why: "The helper word comes before “we”.")
            : PracticeCheck(outcome: .almost, better: item.answer, why: "“Do” comes right after “why”, before “we”.")
    }
}

/// Renders the coach's shipping views with synthetic fixtures. No microphone, credentials,
/// network or user history.
@main
private enum FeedbackPreview {
    static let questions = "word-order-in-questions", articles = "missing-a-the"

    @MainActor static func main() {
        _ = NSApplication.shared
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { fputs("Preview failed: \(error)\n", stderr); exit(1) }
        }
        RunLoop.main.run()
    }

    // MARK: Fixtures

    /// Eight weeks of reviewed dictations: fewer mistakes each week, and five habits at different stages.
    static func document(now: Date) -> CoachDocument {
        let day: TimeInterval = 86_400
        func habit(_ id: String, _ title: String, _ rule: String, _ examples: [(String, String, Double)],
                   fixed: Double? = nil) -> Habit {
            Habit(id: id, title: title, rule: rule,
                  examples: examples.map { .init(said: $0.0, better: $0.1, date: now.addingTimeInterval(-$0.2 * day)) },
                  firstSeen: now.addingTimeInterval(-56 * day), fixedAt: fixed.map { now.addingTimeInterval(-$0 * day) })
        }
        var document = CoachDocument()
        document.habits = [
            habit(questions, "Word order in questions", "In a question, “can”, “do” or “is” comes before “we”, “you” or “it”.",
                  [("How we can avoid this?", "How can we avoid this?", 1), ("Why we need two pointers here?", "Why do we need two pointers here?", 3)]),
            habit(articles, "Missing a / the", "Say “a” for one of many, and “the” for the one we both know.",
                  [("We use hash map.", "We use a hash map.", 0), ("store it in set", "store it in a set", 1),
                   ("return index of the pair", "return the index of the pair", 2)]),
            habit("where-also-goes", "Where “also” goes", "“Also” comes after “can”, “is” or “will”, not before.",
                  [("We also can sort it.", "We can also sort it.", 2)]),
            habit("how-to-as-a-question", "“How to…?” as a question", "Ask with “How do I…?”, not “How to…?”.",
                  [("How to deploy this?", "How do I deploy this?", 4)]),
            habit("questions-inside-a-sentence", "Questions inside a sentence", "After “I don’t know”, keep the normal order: what it is.",
                  [("I don’t know what is the problem.", "I don’t know what the problem is.", 1)]),
            habit("discuss-not-discuss-about", "Discuss, not discuss about", "Use “discuss” without “about”.",
                  [("We discussed about the API change.", "We discussed the API change.", 20)], fixed: 15),
            habit("once-not-one-time", "Once, not one time", "“Once” is the natural way to say “one time”.",
                  [("We go through the array one time.", "We go through the array once.", 30)], fixed: 24),
        ]
        // Oldest first; true is clean. These are each habit's ten newest judged dictations.
        let strips: [String: [Bool]] = [
            questions: [false, false, true, false, true, true, false, true, true, true],
            articles: [false, true, false, false, true, false, true, false, true, false],
            "where-also-goes": [true, false, true, true, false, true, true, false, true, true],
            "how-to-as-a-question": [true, true, false, true, true, true, false, true, true, true],
            "questions-inside-a-sentence": [false, true, true, false, false, true, false, true, false, true],
        ]
        // Slips in each earlier week, oldest first, for the per-habit trend.
        let earlier: [String: [Int]] = [
            questions: [9, 9, 9, 9, 6, 5, 5], articles: [10, 9, 10, 9, 10, 10, 10],
            "where-also-goes": [4, 4, 4, 4, 2, 2, 1], "how-to-as-a-question": [3, 3, 3, 3, 1, 0, 1],
            "questions-inside-a-sentence": [5, 5, 4, 5, 5, 4, 5],
        ]
        let mistakes = [44, 46, 41, 38, 39, 33, 31, 29]
        for week in 0..<8 {
            for index in 0..<10 {
                let date = now.addingTimeInterval(-Double(7 - week) * 7 * day - Double(index) * 0.4 * day - 60)
                var slipped: [String] = [], clean: [String] = []
                for (id, strip) in strips {
                    if week == 7 {
                        // index 0 is the newest record; strips run oldest first.
                        if strip[9 - index] { clean.append(id) } else { slipped.append(id) }
                    } else if index < (earlier[id]?[week] ?? 0) { slipped.append(id) }
                }
                document.records.append(CoachRecord(id: UUID(), date: date, words: 100, seconds: 288,
                    mistakes: mistakes[week] / 10 + (index < mistakes[week] % 10 ? 1 : 0),
                    slipped: slipped.sorted(), clean: clean.sorted()))
            }
        }
        document.records.sort { $0.date > $1.date }
        document.focus = questions
        document.practice = (0..<4).map { now.addingTimeInterval(-Double($0) * 0.5 * day - 600) }
        return document
    }

    static let transcript = "How we can avoid the second loop? We use hash map to store each value. We've saw that every lookup takes constant time, so we go through the array one time. Then we cash the value."
    static let second = "How can we avoid the second loop? We keep each value in hash map. We've seen that every lookup takes constant time, so we go through the array once."

    static var analysis: FeedbackAnalysis {
        func fix(_ said: String, _ better: String, _ why: String, kind: FeedbackKind = .grammar,
                 focus: LearningFocus? = nil, habit: HabitTag? = nil, alternatives: [SpokenAlternative] = []) -> EnglishFeedback {
            EnglishFeedback(kind: kind, original: said, suggestion: better, explanation: why,
                            practicePrompt: "Say a new sentence with it.", alternatives: alternatives, focus: focus, habit: habit)
        }
        return FeedbackAnalysis(feedback: [
            fix("How we can avoid", "How can we avoid", "In a question, can comes before we.", focus: .questionOrder,
                habit: HabitTag(id: questions, title: "Word order in questions", rule: ""),
                alternatives: [SpokenAlternative(wording: "Is there a way to avoid", explanation: "softer")]),
            fix("We use hash map", "We use a hash map", "One of many hash maps, so say a.", focus: .articles,
                habit: HabitTag(id: articles, title: "Missing a / the", rule: "")),
            fix("We've saw", "We've seen", "After have, use seen, not saw.", focus: .verbForm),
            fix("one time", "once", "Once is the natural way to say one time.", kind: .phrasing),
            fix("every lookup takes", "each lookup takes", "Each fits better when you mean one at a time.", kind: .phrasing),
            EnglishFeedback(kind: .transcriptionIssue, original: "cash the value", suggestion: "cache the value",
                            explanation: FeedbackClient.misheardExplanation, practicePrompt: ""),
        ], natural: [
            NaturalSentence(said: "How we can avoid the second loop?", natural: "How can we avoid the second loop?"),
            NaturalSentence(said: "We use hash map to store each value.", natural: "We store each value in a hash map."),
            NaturalSentence(said: "We've saw that every lookup takes constant time, so we go through the array one time.",
                            natural: "Since every lookup takes constant time, we only go through the array once."),
            NaturalSentence(said: "Then we cash the value.", natural: "Then we cache the value."),
        ])
    }

    static let items = [
        PracticeItem(kind: .sayItRight, label: "Say it right", prompt: "Why we need two pointers here?",
                     answer: "Why do we need two pointers here?"),
        PracticeItem(kind: .change, label: "Ask it as a yes/no question", prompt: "We can avoid the extra pass.",
                     answer: "Can we avoid the extra pass?"),
        PracticeItem(kind: .change, label: "Ask it as a yes/no question", prompt: "The array is already sorted.",
                     answer: "Is the array already sorted?"),
        PracticeItem(kind: .change, label: "Ask how", prompt: "We handle duplicates.", answer: "How do we handle duplicates?"),
        PracticeItem(kind: .use, label: "Use it", prompt: "Ask a teammate what this function returns.",
                     answer: "What does this function return?"),
    ]

    static let outcomes = [
        RetryOutcome(status: .fixed, evidence: "How can we avoid", better: nil),
        RetryOutcome(status: .still, evidence: "each value in hash map", better: "each value in a hash map"),
        RetryOutcome(status: .fixed, evidence: "We've seen", better: nil),
        RetryOutcome(status: .fixed, evidence: "once", better: nil),
        RetryOutcome(status: .skipped, evidence: nil, better: nil),
    ]

    // MARK: Screens

    @MainActor static func run() async throws {
        let now = Date()
        try await dictation(now: now)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "-dark" : ""
            let review = try await review(now: now)
            try await render(FeedbackReviewView(controller: review), name: "review" + suffix, scheme: scheme)
            try await sayItAgain(review)
            try await render(FeedbackReviewView(controller: review), name: "review-second-try" + suffix, scheme: scheme)

            let coach = Coach(store: VolatileCoachStore(document(now: now)))
            for _ in 0..<200 where !coach.ready { try await Task.sleep(nanoseconds: 5_000_000) }
            for tab in CoachTab.allCases {
                let view = CoachWindowView(coach: coach, now: now, initialTab: tab,
                                           initialExpanded: tab == .habits ? articles : nil, initialTopic: 0)
                try await render(view.frame(width: 860, height: tab == .habits ? 860 : 700),
                                 name: "coach-\(tab.rawValue)" + suffix, scheme: scheme)
            }
        }
        try await practice(now: now)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "-dark" : ""
            for pane in SettingsPane.allCases {
                let page = SettingsSidebarLayout(selection: .constant(pane)) {
                    switch pane {
                    case .general:
                        GeneralSettingsView(permissions: Permissions(microphone: .authorized, accessibility: true, inputMonitoring: false),
                                            onRequestMicrophone: {}, onOpenSettings: { _ in })
                    case .shortcuts:
                        ShortcutsSettingsView(recorder: HotkeyRecorder(), toggle: .defaultToggle,
                            finishAndSubmit: .defaultFinishAndSubmit, saveFeedback: .defaultSaveFeedback, cancel: .defaultCancel)
                    case .privacy:
                        PrivacySettingsView(excludedApps: [.init(bundleID: "example.private", name: "Private workspace")],
                                            onExclude: { _ in }, onAllow: { _ in })
                    case .apiKey:
                        APIKeySettingsView(source: "keychain", selectedProvider: .openAI, configured: { $0 != .mistral },
                            openAIInput: .constant(""), mistralInput: .constant(""), feedbackService: .anthropic, claudeModel: .sonnet, onSave: { _ in })
                    }
                }.frame(width: 820, height: pane == .general ? 620 : 760)
                try await render(page, name: "settings-\(pane.rawValue)" + suffix, scheme: scheme)
            }
        }
        let empty = Coach(store: VolatileCoachStore())
        for _ in 0..<200 where !empty.ready { try await Task.sleep(nanoseconds: 5_000_000) }
        for tab in CoachTab.allCases {
            try await render(CoachWindowView(coach: empty, now: now, initialTab: tab, initialTopic: 0).frame(width: 860, height: 620),
                             name: "coach-\(tab.rawValue)-empty", scheme: .light)
        }
    }

    /// Every state of the dictation window, on a light desktop.
    @MainActor static func dictation(now: Date) async throws {
        let said = "So for this problem, I would use a hash map to store the numbers I have already seen. Then for each number, "
            + "I check if its complement is in the map. If it is, I return both indexes, so we only go through the list once."
        func model(_ words: String? = nil, speaking: Bool = true, lost: Bool = false) -> ActivityOverlayModel {
            let model = ActivityOverlayModel()
            model.beginRecording()
            model.startedAt = now.addingTimeInterval(-42)
            model.content = .init(title: "Listening", subtitle: nil, cancelShortcut: "esc", stopShortcut: "⌥ F")
            for index in 0..<60 {
                let wave = abs(sin(Double(index) * 0.55)) * abs(sin(Double(index) * 0.13 + 0.4))
                model.recordLevel(speaking ? 0.08 + 0.8 * wave : 0)
            }
            if speaking { model.level = 0.6 }
            if let words { model.updateLive(LiveWords(phase: lost ? .lost : .listening, text: words)) }
            return model
        }
        func words(_ count: Int) -> String { said.split(separator: " ").prefix(count).joined(separator: " ") }
        func shot(_ name: String, _ model: ActivityOverlayModel, _ state: IslandPresentation = .recording) async throws {
            let view = DictationWindowView(activity: model, presentation: state).padding(24).background(Color(white: 0.86))
            try await render(view, name: "dictation-" + name, scheme: .light)
        }
        try await shot("waiting", model(speaking: false))
        try await shot("voice", model())
        try await shot("words-1-line", model(words(7)))
        try await shot("words-3-lines", model(words(22)))
        try await shot("words-long", model(said))
        try await shot("no-spaces", model("これは日本語の文章で、単語の間に空白がないので、行の終わりで折り返す必要があります。"))
        let mistakes = "So for this problem we uses a Red is cash. How we can avoid the second loop? We check if the"
        var fixing = LiveWords(phase: .listening, text: mistakes)
        try await shot("fix-before", model(mistakes))
        let fixed = model(mistakes)
        fixing.fixes = [0: "So for this problem we use a Redis cache."]
        fixed.updateLive(fixing)
        try await Task.sleep(for: .seconds(ActivityOverlayModel.markDuration + 0.2))
        fixing.fixes[1] = "How can we avoid the second loop?"
        fixed.updateLive(fixing)
        try await shot("fix-marked", fixed)
        try await Task.sleep(for: .seconds(ActivityOverlayModel.markDuration + 0.2))
        try await shot("fix-settled", fixed)
        let phrase = model(mistakes)
        fixing.fixes[1] = nil
        phrase.updateLive(fixing)
        try await shot("fix-phrase", phrase)
        let failing = model(words(16))
        failing.updateLive(LiveWords(phase: .listening, text: words(16), fixesFailing: true))
        try await shot("fix-failing", failing)
        try await shot("connection-lost", model(words(16), lost: true))
        try await shot("finishing", model(said), .processing)
        try await shot("finishing-no-words", model(), .processing)
        let small = model(words(12)); small.minimized = true
        try await shot("small", small)
        let controls = model(words(12)); controls.minimized = true; controls.hovering = true
        try await shot("small-controls", controls)
        let finishing = model(speaking: false); finishing.minimized = true; finishing.finishedAt = now
        try await shot("small-finishing", finishing, .processing)
        try await shot("reviewing", model(), .reviewing)
        try await shot("done", model(), .completion)
    }

    /// One session from the first exercise to the summary, with a miss that is fixed on the second try.
    @MainActor static func practice(now: Date) async throws {
        let document = document(now: now)
        let session = PracticeSession(recorder: PreviewRecorder(), transcriber: PreviewTranscriber(),
                                      coach: PreviewPractice(items: items))
        session.prepare = { _ in PracticeCredentials(apiKey: "synthetic-preview", model: .gptTranscribe) }
        func settle() async throws {
            for _ in 0..<200 where session.isBusy { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        func shot(_ name: String) async throws {
            let view = PracticeSessionView(session: session, strip: document.strip(for: questions),
                                           streak: document.streak(for: questions)).frame(width: 640, height: 560)
            try await render(view, name: "practice-" + name, scheme: .light)
        }
        guard let habit = document.habit(questions), session.open(habit) else { throw FeedbackError.invalidResponse }
        try await settle()
        try await shot("say-it-right")
        session.submitTyped("Why we do need two pointers here?"); try await settle()
        try await shot("almost")
        session.tryAgain(); session.submitTyped(items[0].answer); try await settle()
        try await shot("right")
        session.next()
        try await shot("question")
        for item in items.dropFirst() {
            session.submitTyped(item.answer); try await settle()
            session.next()
        }
        guard session.phase == .finished else { throw FeedbackError.invalidResponse }
        try await shot("finished")
        session.close()
    }

    @MainActor static func review(now: Date) async throws -> FeedbackController {
        let controller = FeedbackController(client: PreviewFeedback(result: analysis),
                                            coachStore: VolatileCoachStore(document(now: now)),
                                            retryClient: PreviewRetry(outcomes: outcomes))
        for _ in 0..<200 where !controller.coach.ready { try await Task.sleep(nanoseconds: 5_000_000) }
        controller.setEnabled(true)
        controller.onSayItAgain = { true }
        let id = UUID()
        controller.updateDictation(.starting(.init(id: id, origin: .manual, settings: .init()), requested: nil))
        controller.analyze(id: id, transcript: transcript, apiKey: "synthetic-preview")
        controller.deliveryFinished(id: id); controller.updateDictation(.idle)
        for _ in 0..<200 where controller.isAnalyzing { try await Task.sleep(nanoseconds: 5_000_000) }
        guard controller.panelVisible else { throw FeedbackError.invalidResponse }
        return controller
    }

    @MainActor static func sayItAgain(_ controller: FeedbackController) async throws {
        guard controller.sayItAgain() else { throw FeedbackError.invalidResponse }
        let id = UUID()
        controller.updateDictation(.starting(.init(id: id, origin: .manual, settings: .init()), requested: nil))
        controller.updateDictation(.recording(.init(id: id, origin: .manual, settings: .init())))
        try await render(FeedbackReviewView(controller: controller), name: "review-recording-second-try", scheme: .light)
        controller.checkRetry(id: id, transcript: second, apiKey: "synthetic-preview")
        controller.updateDictation(.idle)
        for _ in 0..<200 where controller.isCheckingRetry { try await Task.sleep(nanoseconds: 5_000_000) }
        guard controller.panelVisible, controller.retry != nil else { throw FeedbackError.invalidResponse }
    }

    @discardableResult @MainActor
    static func render<V: View>(_ content: V, name: String, scheme: ColorScheme) async throws -> CGSize {
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        // ImageRenderer omits AppKit-backed scroll views. Lay out an actual hosting view instead.
        let hosting = NSHostingView(rootView: content.environment(\.colorScheme, scheme))
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSApp.appearance
        window.backgroundColor = .clear
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(nanoseconds: 150_000_000)
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw FeedbackError.invalidResponse }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw FeedbackError.invalidResponse }
        let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).appendingPathComponent(name + ".png")
        try png.write(to: url)
        print("\(url.path) · \(Int(size.width))×\(Int(size.height)) pt")
        return size
    }
}
