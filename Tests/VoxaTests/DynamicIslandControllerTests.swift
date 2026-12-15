#if canImport(XCTest) || VOXA_STANDALONE_TESTS
import AppKit
import SwiftUI
#if !VOXA_STANDALONE_TESTS
import XCTest
@testable import Voxa
#endif

private actor IslandAnalysisGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { opened = true; continuation?.resume(); continuation = nil }
}

private struct IslandTestAnalyzer: FeedbackAnalyzing {
    var gate: IslandAnalysisGate?
    func analyze(_ transcript: String, apiKey: String, knownPatterns: Set<LearningFocus>,
                 context: FeedbackTextContext?) async throws -> FeedbackAnalysis {
        await gate?.wait()
        return .init(feedback: [.init(kind: .grammar, original: transcript,
            suggestion: "Yesterday I went to the office.", explanation: "Use the past tense after yesterday.",
            practicePrompt: "Say what you did yesterday.", focus: .pastTense)],
            natural: [.init(said: transcript, natural: "Yesterday I was at the office.")])
    }
}
private enum IslandCheckError: Error { case missingPanel, missingScreen }

@MainActor
enum DynamicIslandControllerChecks {
    private static func waitFor(file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            try unitExpect(ProcessInfo.processInfo.systemUptime < deadline, file: file, line: line)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func window(for island: DynamicIslandController) -> NSWindow? {
        NSApplication.shared.windows.first {
            ($0.contentView as? NSHostingView<VoxaIslandView>)?.rootView.activity === island.model
        }
    }

    private static let fullSize = DictationLayout.window(lines: 2).windowSize
    private static let reviewingSize = DictationLayout.reviewing.windowSize

    /// The visible shape, without the clear margin the dictation window draws its shadow in.
    private static func shape(_ panel: NSWindow) -> CGRect {
        panel.hasShadow ? panel.frame : panel.frame.insetBy(dx: DictationLayout.margin, dy: DictationLayout.margin)
    }

    private static func expectBottomPlacement(_ panel: NSWindow) throws {
        guard let screen = panel.screen else { throw IslandCheckError.missingScreen }
        try unitEqual(panel.frame.midX, screen.frame.midX)
        // Every state rests on the same line, so the review grows out of the window before it.
        try unitEqual(shape(panel).minY, screen.visibleFrame.minY + 20)
        try unitExpect(screen.visibleFrame.contains(panel.frame))
    }

    private static func makeFeedback(gate: IslandAnalysisGate? = nil) -> FeedbackController {
        let feedback = FeedbackController(client: IslandTestAnalyzer(gate: gate))
        feedback.setEnabled(true)
        return feedback
    }

    private static func makeIsland(feedback: FeedbackController) -> DynamicIslandController {
        let defaults = UserDefaults(suiteName: "com.voxa.island-checks." + UUID().uuidString)!
        return DynamicIslandController(feedback: feedback, defaults: defaults)
    }

    private static func show(_ phase: ActivityOverlayPhase, on island: DynamicIslandController) {
        island.show(phase, content: .init(title: "Fixture", subtitle: nil), level: 0,
            onStart: {}, onCancel: {}, onStop: {})
    }

    private static func analyze(_ feedback: FeedbackController, id: UUID) {
        feedback.analyze(id: id, transcript: "Yesterday I go to the office.", apiKey: "synthetic-island-check")
    }

    static func fastFeedbackResizesTheMountedWindow() async throws {
        let feedback = makeFeedback()
        let island = makeIsland(feedback: feedback)
        defer { island.shutdown() }
        let context = DictationContext(id: UUID(), origin: .manual, settings: .init())
        feedback.updateDictation(.starting(context, requested: nil))
        show(.listening, on: island)
        try await waitFor { window(for: island)?.isVisible == true }
        guard let panel = window(for: island) else { throw IslandCheckError.missingPanel }
        try unitEqual(panel.frame.size, fullSize)
        try expectBottomPlacement(panel)
        // The system shadow would lag behind the window's changing outline.
        try unitExpect(!panel.hasShadow)

        show(.transcribing, on: island)
        try await waitFor { panel.frame.size == fullSize }
        try expectBottomPlacement(panel)
        analyze(feedback, id: context.id)
        try await waitFor { !feedback.isAnalyzing && feedback.hasReview }
        try unitExpect(!feedback.panelVisible)
        feedback.deliveryFinished(id: context.id)
        feedback.updateDictation(.idle)
        island.finishDelivery()
        try unitEqual(island.model.phase, .idle)
        try await waitFor { panel.isVisible && panel.frame.width == FeedbackReviewView.width(for: feedback) && panel.frame.height > 100 }
        try unitExpect(feedback.panelVisible)
        try expectBottomPlacement(panel)
        try unitExpect(panel.hasShadow)
        let reviewFrame = panel.frame
        island.hide() // Repeated idle cleanup preserves an already-visible review.
        try await Task.sleep(for: .milliseconds(100))
        try unitExpect(panel.isVisible)
        try unitEqual(panel.frame, reviewFrame)
        feedback.dismiss()
        try await waitFor { !panel.isVisible }
        await feedback.shutdown()
    }

    static func delayedFeedbackResizesTheWaitingBar() async throws {
        let gate = IslandAnalysisGate()
        let feedback = makeFeedback(gate: gate)
        let island = makeIsland(feedback: feedback)
        defer { island.shutdown() }
        let context = DictationContext(id: UUID(), origin: .manual, settings: .init())
        feedback.updateDictation(.starting(context, requested: nil))
        show(.listening, on: island)
        try await waitFor { window(for: island)?.isVisible == true }
        guard let panel = window(for: island) else { throw IslandCheckError.missingPanel }
        analyze(feedback, id: context.id)
        show(.transcribing, on: island)
        feedback.deliveryFinished(id: context.id)
        feedback.updateDictation(.idle)
        island.finishDelivery()
        try unitEqual(island.model.phase, .idle)
        try unitExpect(island.model.awaitingFeedback)
        try await waitFor { panel.isVisible && panel.frame.size == reviewingSize }
        try expectBottomPlacement(panel)
        await gate.open()
        try await waitFor { feedback.panelVisible && panel.isVisible && panel.frame.width == FeedbackReviewView.width(for: feedback) && panel.frame.height > 100 }
        try expectBottomPlacement(panel)
        feedback.dismiss()
        try await waitFor { !panel.isVisible }
        await feedback.shutdown()
    }

    static func pastedTextWithoutFeedbackHidesTheBar() async throws {
        let feedback = makeFeedback()
        feedback.setEnabled(false)
        let island = makeIsland(feedback: feedback)
        defer { island.shutdown() }
        show(.transcribing, on: island)
        try await waitFor { window(for: island)?.isVisible == true }
        guard let panel = window(for: island) else { throw IslandCheckError.missingPanel }
        island.finishDelivery()
        try unitEqual(island.model.phase, .idle)
        try unitExpect(!island.model.awaitingFeedback)
        try await waitFor { !panel.isVisible }
        // Clipboard restoration finishing must not resurrect a completion bar.
        island.finishDelivery()
        try await Task.sleep(for: .milliseconds(100))
        try unitExpect(!panel.isVisible)
        await feedback.shutdown()
    }

    static func feedbackCreatesAndReopensItsFullWindow() async throws {
        let feedback = makeFeedback()
        let island = makeIsland(feedback: feedback)
        defer { island.shutdown() }
        let context = DictationContext(id: UUID(), origin: .manual, settings: .init())
        feedback.updateDictation(.starting(context, requested: nil))
        analyze(feedback, id: context.id)
        feedback.deliveryFinished(id: context.id)
        feedback.updateDictation(.idle)
        try await waitFor {
            guard let panel = window(for: island) else { return false }
            return panel.isVisible && panel.frame.width == FeedbackReviewView.width(for: feedback) && panel.frame.height > 100
        }
        guard let panel = window(for: island) else { throw IslandCheckError.missingPanel }
        let reviewFrame = panel.frame
        try expectBottomPlacement(panel)
        island.hideAll()
        try unitExpect(!panel.isVisible)
        island.resume()
        try await waitFor { panel.isVisible }
        try unitEqual(panel.frame, reviewFrame)
        // Showing the comparison must grow the native window rather than clip its footer.
        try unitExpect(feedback.toggleComparison())
        try await waitFor { panel.isVisible && panel.frame.height > reviewFrame.height + 10 }
        try expectBottomPlacement(panel)
        try unitEqual(panel.frame.minY, reviewFrame.minY)
        try unitExpect(feedback.toggleComparison())
        try await waitFor { panel.isVisible && panel.frame == reviewFrame }
        // Practice returns to the same host and size.
        feedback.setPracticeActive(true)
        try await waitFor { !panel.isVisible }
        feedback.setPracticeActive(false)
        try await waitFor { panel.isVisible && panel.frame == reviewFrame }
        try expectBottomPlacement(panel)
        await feedback.shutdown()
    }

    private static func click(_ panel: NSWindow, at point: CGPoint) {
        for (type, number) in [(NSEvent.EventType.leftMouseDown, 1), (.leftMouseUp, 2)] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: number, clickCount: 1, pressure: 1) else { continue }
            panel.sendEvent(event)
        }
    }

    /// Opening a fix changes only view-local state, so no controller publication
    /// announces the taller review.
    static func expandingAFixGrowsTheWindowUpward() async throws {
        let feedback = makeFeedback()
        let island = makeIsland(feedback: feedback)
        defer { island.shutdown() }
        let context = DictationContext(id: UUID(), origin: .manual, settings: .init())
        feedback.updateDictation(.starting(context, requested: nil))
        analyze(feedback, id: context.id)
        feedback.deliveryFinished(id: context.id)
        feedback.updateDictation(.idle)
        try await waitFor {
            guard let panel = window(for: island) else { return false }
            return panel.isVisible && panel.frame.width == FeedbackReviewView.width(for: feedback) && panel.frame.height > 100
        }
        guard let panel = window(for: island) else { throw IslandCheckError.missingPanel }
        try await Task.sleep(for: .milliseconds(100))
        let reviewFrame = panel.frame
        try expectBottomPlacement(panel)
        // The first fix sits below the header and the card's column labels.
        let fixRow = CGPoint(x: 100, y: reviewFrame.height - 115)
        click(panel, at: fixRow)
        try await waitFor { panel.frame.height > reviewFrame.height + 10 }
        try await Task.sleep(for: .milliseconds(100))
        try expectBottomPlacement(panel)
        click(panel, at: CGPoint(x: 100, y: panel.frame.height - 115))
        try await waitFor { panel.frame == reviewFrame }
        await feedback.shutdown()
    }

    static func draggedPositionSurvivesFeedbackAndRestart() async throws {
        let suite = "com.voxa.island-position-checks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let feedback = makeFeedback()
        var pointer = CGPoint.zero
        let island = DynamicIslandController(feedback: feedback, defaults: defaults, mouseLocation: { pointer })
        defer { island.shutdown() }
        let context = DictationContext(id: UUID(), origin: .manual, settings: .init())
        feedback.updateDictation(.starting(context, requested: nil))
        show(.listening, on: island)
        try await waitFor { window(for: island)?.isVisible == true }
        guard let panel = window(for: island),
              let host = panel.contentView as? NSHostingView<VoxaIslandView> else { throw IslandCheckError.missingPanel }
        let target = panel.frame.offsetBy(dx: 60, dy: 50)
        // Track a synthetic desktop pointer independently of the moving host.
        // Repeated events and meter updates must neither drift nor reset it.
        pointer = CGPoint(x: panel.frame.minX + 80, y: panel.frame.maxY + 40)
        host.rootView.onMove(CGPoint(x: 20, y: 10), CGPoint(x: 80, y: -40), false)
        host.rootView.onMove(CGPoint(x: 20, y: 10), CGPoint(x: 20, y: 10), false)
        try unitEqual(panel.frame, target)
        island.updateLevel(0.5)
        try await Task.sleep(for: .milliseconds(50))
        try unitEqual(panel.frame, target)
        host.rootView.onMove(CGPoint(x: 20, y: 10), CGPoint(x: 20, y: 10), true)
        try await Task.sleep(for: .milliseconds(50))
        try unitEqual(panel.frame, target)
        show(.transcribing, on: island)
        try await waitFor { panel.frame.size == fullSize }
        try unitEqual(panel.frame, target)
        let anchor = shape(panel)
        analyze(feedback, id: context.id)
        feedback.deliveryFinished(id: context.id)
        feedback.updateDictation(.idle)
        island.hide()
        try await waitFor { panel.isVisible && panel.frame.width == FeedbackReviewView.width(for: feedback) && panel.frame.height > 100 }
        try unitEqual(shape(panel).midX, anchor.midX)
        try unitEqual(shape(panel).minY, anchor.minY)
        island.shutdown()

        let reopened = DynamicIslandController(feedback: feedback, defaults: defaults)
        defer { reopened.shutdown() }
        show(.listening, on: reopened)
        try await waitFor { window(for: reopened)?.isVisible == true }
        guard let restored = window(for: reopened) else { throw IslandCheckError.missingPanel }
        try unitEqual(restored.frame, target)
        await feedback.shutdown()
    }

    static func liveWordsGrowTheWindowAndItsSizeIsRemembered() async throws {
        let suite = "com.voxa.island-size-checks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let feedback = makeFeedback()
        feedback.setEnabled(false)
        let island = DynamicIslandController(feedback: feedback, defaults: defaults)
        defer { island.shutdown() }
        show(.listening, on: island)
        try await waitFor { window(for: island)?.isVisible == true }
        guard let panel = window(for: island) else { throw IslandCheckError.missingPanel }
        let sentence = "So for this problem I would use a hash map to store the numbers I have already seen. "
        island.updateLive(LiveWords(phase: .listening, text: "So for"))
        try unitEqual(island.model.lines.count, 1)
        try await Task.sleep(for: .milliseconds(50))
        try unitEqual(panel.frame.size, fullSize) // Two lines of room from the start.
        for (count, lines) in [(2, 4), (6, 4)] {
            island.updateLive(LiveWords(phase: .listening, text: String(repeating: sentence, count: count)))
            try unitExpect(island.model.lines.count >= lines)
            try await waitFor { panel.frame.size == DictationLayout.window(lines: lines).windowSize }
            try expectBottomPlacement(panel)
        }
        // The session clears its words when it delivers them; the window keeps them while it closes.
        show(.transcribing, on: island)
        let words = island.model.live
        island.updateLive(LiveWords())
        try unitEqual(island.model.live, words)

        // Small: a pill that opens its controls under the pointer, and stays small after a restart.
        show(.listening, on: island)
        try unitExpect(island.model.lines.isEmpty) // A new recording starts empty.
        island.model.onToggleSize()
        try await waitFor { panel.frame.size == DictationLayout.small.windowSize }
        try expectBottomPlacement(panel)
        island.model.hovering = true
        try await waitFor { panel.frame.size == DictationLayout.smallControls.windowSize }
        island.model.hovering = false
        show(.transcribing, on: island)
        try await waitFor { panel.frame.size == DictationLayout.small.windowSize }
        let reopened = DynamicIslandController(feedback: feedback, defaults: defaults)
        try unitExpect(reopened.model.minimized)
        reopened.model.onToggleSize()
        try unitExpect(!DynamicIslandController(feedback: feedback, defaults: defaults).model.minimized)
        reopened.shutdown()

        // A recording that starts while the window fades out must keep it on screen.
        island.hide()
        try await waitFor { island.model.leaving }
        show(.listening, on: island)
        try await Task.sleep(for: .milliseconds(500))
        try unitExpect(panel.isVisible)
        try unitExpect(!island.model.leaving)
        await feedback.shutdown()
    }

    static func wordsWrapWithoutMoving() async throws {
        // Ten points a character makes the arithmetic visible.
        func lines(_ live: LiveWords, _ width: CGFloat, marked: Set<Int> = []) -> [LiveLine] {
            LiveLine.wrap(LiveLine.words(live, marked: marked), width: width, space: 10) { CGFloat($0.count) * 10 }
        }
        func wrap(_ text: String, _ width: CGFloat) -> [[String]] {
            lines(LiveWords(text: text), width).map { $0.words.map(\.text) }
        }
        try unitEqual(wrap("", 100), [])
        try unitEqual(wrap("  one two\nthree ", 100), [["one", "two"], ["three"]])
        try unitEqual(wrap("12345 1234", 100), [["12345", "1234"]]) // Exactly full.
        try unitEqual(wrap("abcdefghijklmnopqrstuvwxyz hi", 100), [["abcdefghij"], ["klmnopqrst"], ["uvwxyz", "hi"]])
        // Adding words, or finishing one, never changes an earlier line.
        let text = "so for this problem I would use a hash map to store the numbers"
        var previous: [LiveLine] = []
        for end in text.indices {
            let lines = lines(LiveWords(text: String(text[..<end])), 160)
            try unitExpect(lines.count >= previous.count)
            try unitEqual(Array(lines.prefix(max(0, previous.count - 1))), Array(previous.dropLast()))
            let words = lines.flatMap(\.words)
            try unitEqual(words.map(\.index), Array(0..<words.count))
            try unitEqual(Set(words.map(\.id)).count, words.count)
            previous = lines
        }

        // A fix keeps the identity of every word that stays, in its own sentence and the next.
        let heard = LiveWords(phase: .listening, text: "How we can avoid this? We use hash map.")
        var fixed = heard
        fixed.fixes = [0: "How can we avoid this?"]
        let before = lines(heard, 10_000)[0].words, after = lines(fixed, 10_000, marked: [0])[0].words
        try unitEqual(after.map(\.text).joined(separator: " "), "How can we avoid this? We use hash map.")
        try unitEqual(after.filter(\.marked).count, 1)
        try unitEqual(after.filter { word in !before.contains { $0.id == word.id } }.map(\.marked), [true])
        try unitEqual(Array(after.suffix(4)), Array(before.suffix(4)))
        try unitExpect(!lines(fixed, 10_000)[0].words.contains(where: \.marked)) // The mark goes, the fix stays.
        let model = ActivityOverlayModel()
        model.beginRecording()
        model.updateLive(heard)
        try unitExpect(!model.lines.flatMap(\.words).contains(where: \.marked))
        model.updateLive(fixed)
        try unitEqual(model.lines.flatMap(\.words).filter(\.marked).count, 1)
        try await waitFor { !model.lines.flatMap(\.words).contains(where: \.marked) }
        try unitEqual(model.lines.flatMap(\.words).map(\.text), after.map(\.text))
        for level in [0.4, 0.4, .nan, 3] { model.recordLevel(level) }
        try unitEqual(Array(model.levels.suffix(4)), [0.4, 0.4, 0, 1]) // Unchanged readings still advance.
        try unitEqual(model.levels.count, ActivityOverlayModel.silence.count)
    }

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("native island: live words grow the window, and its small size is remembered", liveWordsGrowTheWindowAndItsSizeIsRemembered),
        ("native island: live words wrap without moving, and fixes keep their place", wordsWrapWithoutMoving),
        ("native island: recording, processing and fast feedback resize the same window", fastFeedbackResizesTheMountedWindow),
        ("native island: delayed feedback grows from the waiting bar", delayedFeedbackResizesTheWaitingBar),
        ("native island: pasted text hides immediately without feedback", pastedTextWithoutFeedbackHidesTheBar),
        ("native island: feedback creates and reopens its full window", feedbackCreatesAndReopensItsFullWindow),
        ("native island: expanding a fix grows the window upward", expandingAFixGrowsTheWindowUpward),
        ("native island: dragged position survives feedback and app restart", draggedPositionSurvivesFeedbackAndRestart)
    ]
}

#if VOXA_ISLAND_TEST_RUNNER
@main
private enum DynamicIslandChecksRunner {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                for (name, check) in DynamicIslandControllerChecks.all {
                    try await check()
                    print("PASS: \(name)")
                }
                print("All \(DynamicIslandControllerChecks.all.count) native island checks passed (synthetic text; no microphone or API)")
                exit(0)
            } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
        }
        app.run()
    }
}
#endif

#if !VOXA_STANDALONE_TESTS
@MainActor
final class DynamicIslandControllerTests: XCTestCase {
    func testFastFeedbackResizesMountedWindow() async throws { try await DynamicIslandControllerChecks.fastFeedbackResizesTheMountedWindow() }
    func testDelayedFeedbackResizesWaitingBar() async throws { try await DynamicIslandControllerChecks.delayedFeedbackResizesTheWaitingBar() }
    func testPastedTextWithoutFeedbackHidesBar() async throws { try await DynamicIslandControllerChecks.pastedTextWithoutFeedbackHidesTheBar() }
    func testFeedbackCreatesAndReopensWindow() async throws { try await DynamicIslandControllerChecks.feedbackCreatesAndReopensItsFullWindow() }
    func testExpandingAFixGrowsWindowUpward() async throws { try await DynamicIslandControllerChecks.expandingAFixGrowsTheWindowUpward() }
    func testLiveWordsGrowTheWindow() async throws { try await DynamicIslandControllerChecks.liveWordsGrowTheWindowAndItsSizeIsRemembered() }
    func testWordsWrapWithoutMoving() async throws { try await DynamicIslandControllerChecks.wordsWrapWithoutMoving() }
    func testDraggedPositionSurvivesRestart() async throws { try await DynamicIslandControllerChecks.draggedPositionSurvivesFeedbackAndRestart() }
}
#endif
#endif
