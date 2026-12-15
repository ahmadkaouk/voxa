import AppKit
import SwiftUI

private struct PreviewFeedback: FeedbackAnalyzing {
    let result: FeedbackAnalysis
    func analyze(_ transcript: String, apiKey: String, knownPatterns: Set<LearningFocus>,
                 context: FeedbackTextContext?) async throws -> FeedbackAnalysis { result }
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
        return document
    }

    static func fix(_ said: String, _ better: String, _ why: String, kind: FeedbackKind = .grammar,
                    habit: String? = nil) -> EnglishFeedback {
        EnglishFeedback(kind: kind, original: said, suggestion: better, explanation: why, practicePrompt: "",
                        habit: habit.map { HabitTag(id: $0, title: $0, rule: "") })
    }
    static func result(_ fixes: [EnglishFeedback], _ natural: [(String, String)], used: [String] = []) -> FeedbackAnalysis {
        FeedbackAnalysis(feedback: fixes, natural: natural.map { NaturalSentence(said: $0.0, natural: $0.1) }, used: used)
    }
    /// What was said is the first half of each natural pair, joined.
    static let reviews: [(name: String, analysis: FeedbackAnalysis)] = [
        ("one", result([fix("How we can avoid", "How can we avoid", "In a question, can comes before we.", habit: questions)],
                       [("How we can avoid the second loop?", "How can we avoid the second loop?")])),
        ("two", result([fix("discussed about the change", "discussed the change", "Discuss already means talk about."),
                        fix("We've saw", "We've seen", "After have, say seen.")],
                       [("We discussed about the change.", "We discussed the change."), ("We've saw it works.", "We've seen that it works.")])),
        // The README picture.
        ("three", result([fix("How we can avoid", "How can we avoid", "In a question, can comes before we.", habit: questions),
                          fix("We use hash map", "We use a hash map", "One of many hash maps, so say a.", habit: articles),
                          fix("discussed about the change", "discussed the change", "Discuss already means talk about.")],
                         [("How we can avoid the second loop?", "How can we avoid the second loop?"),
                          ("We use hash map to store each value.", "We store each value in a hash map."),
                          ("We discussed about the change.", "We discussed the change.")])),
        ("long", result([
            fix("I don't know what is the problem", "I don't know what the problem is", "After I don't know, keep the normal order.", habit: "questions-inside-a-sentence"),
            fix("We use hash map", "We use a hash map", "One of many hash maps, so say a.", habit: articles),
            fix("one time", "once", "Once is the natural way to say it.", kind: .phrasing),
            fix("two request", "two requests", "Two or more: add s."),
            EnglishFeedback(kind: .transcriptionIssue, original: "cash the value", suggestion: "cache the value",
                            explanation: FeedbackClient.misheardExplanation, practicePrompt: ""),
        ], [("I don't know what is the problem here.", "I don't know what the problem is here."),
            ("We use hash map to store each value, and every lookup is fast.", "We store each value in a hash map, so every lookup is fast."),
            ("Then we go through the array one time.", "Then we only go through the array once."),
            ("It looks good to me.", "It looks good to me."),
            ("The page makes two request and then we cash the value.", "The page makes two requests, then we cache the value.")])),
        ("wide", result([fix("if total is different than target", "if the total doesn't match the target", "Doesn't match is the natural way to say it.", kind: .phrasing),
                         fix("It depends of the size of input that we receive", "It depends on the size of the input we get", "Depend goes with on.")],
                        [("So if total is different than target, we stop.", "So if the total doesn't match the target, we stop."),
                         ("It depends of the size of input that we receive.", "It depends on the size of the input we get.")])),
        ("clean", result([], [("It looks good to me.", "It looks good to me.")])),
        ("clean-habit", result([], [("How can we test it?", "How can we test it?")], used: [questions])),
        ("clean-text", result([], [("If I change this, I will have an element that is smaller.", "If I change this, I get a smaller element.")])),
    ]

    // MARK: Screens

    @MainActor static func run() async throws {
        let now = Date()
        try await dictation(now: now)
        try await reviewWindows(now: now)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "-dark" : ""
            let coach = Coach(store: VolatileCoachStore(document(now: now)))
            for _ in 0..<200 where !coach.ready { try await Task.sleep(nanoseconds: 5_000_000) }
            for tab in CoachTab.allCases {
                let view = CoachWindowView(coach: coach, now: now, initialTab: tab,
                                           initialExpanded: tab == .habits ? articles : nil, initialTopic: 0)
                try await render(view.frame(width: 860, height: tab == .habits ? 860 : 700),
                                 name: "coach-\(tab.rawValue)" + suffix, scheme: scheme)
            }
        }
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
            model.content = .init(title: "Listening", subtitle: nil, cancelShortcut: HotkeyOption.defaultCancel.symbolLabel,
                                  stopShortcut: HotkeyOption.optionF.symbolLabel,
                                  sendShortcut: HotkeyOption.defaultFinishAndSubmit.symbolLabel)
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
        try await shot("connection-lost", model(words(16), lost: true))
        let copies = model(words(16)); copies.content.sendShortcut = nil
        try await shot("without-send", copies)
        let long = model(words(16), lost: true)
        long.content = .init(title: "Listening", subtitle: nil, cancelShortcut: "⌃⌥⌘Esc", stopShortcut: "⌃⌥⇧Space", sendShortcut: "⌃⌥⇧Return")
        try await shot("long-shortcuts", long)
        try await shot("finishing", model(said), .processing)
        let sending = model(said); sending.content.sending = true
        try await shot("sending", sending, .processing)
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

    @MainActor static func review(_ analysis: FeedbackAnalysis, now: Date) async throws -> FeedbackController {
        let controller = FeedbackController(client: PreviewFeedback(result: analysis),
                                            coachStore: VolatileCoachStore(document(now: now)), cleanSeconds: 60)
        for _ in 0..<200 where !controller.coach.ready { try await Task.sleep(nanoseconds: 5_000_000) }
        controller.setEnabled(true)
        let id = UUID()
        controller.updateDictation(.starting(.init(id: id, origin: .manual, settings: .init()), requested: nil))
        controller.analyze(id: id, transcript: analysis.natural.map(\.said).joined(separator: " "), apiKey: "synthetic-preview")
        controller.deliveryFinished(id: id); controller.updateDictation(.idle)
        for _ in 0..<200 where controller.isAnalyzing { try await Task.sleep(nanoseconds: 5_000_000) }
        guard controller.panelVisible || controller.clean != nil else { throw FeedbackError.invalidResponse }
        return controller
    }

    /// The review and the good-news pill in the shipping window, on a light and a dark desktop.
    @MainActor static func reviewWindows(now: Date) async throws {
        for (name, analysis) in reviews {
            let controller = try await review(analysis, now: now)
            try await stage(controller, name: "review-" + name)
            guard controller.hasNaturalChanges, controller.toggleFullText() else { continue }
            try await stage(controller, name: "review-" + name + "-full-text")
        }
    }

    @MainActor static func stage(_ controller: FeedbackController, name: String) async throws {
        let model = ActivityOverlayModel()
        let state: IslandPresentation = controller.panelVisible ? .feedback : .clean
        model.review = ReviewContent(controller); model.clean = controller.clean
        let view = DictationWindowView(activity: model, presentation: state, maximumHeight: 640, settled: true,
                                       onReviewHeight: { model.reviewHeight = $0 }).padding(24)
        // Measure first; the picture is then taken at its final size.
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting; window.orderBack(nil)
        for _ in 0..<200 where state == .feedback && model.reviewHeight == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 200_000_000)
        window.orderOut(nil); window.close()
        guard let size = model.layout(for: state)?.size else { throw FeedbackError.invalidResponse }
        for dark in [false, true] {
            try await render(view.frame(width: size.width + 48, height: size.height + 48).background(Color(white: dark ? 0.2 : 0.86)),
                             name: name + (dark ? "-dark" : ""), scheme: dark ? .dark : .light)
        }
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
