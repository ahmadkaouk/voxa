import AVFoundation
import SwiftUI

private typealias FeedbackViewState<Value> = SwiftUI.State<Value>
private typealias FeedbackViewStateObject<Value: ObservableObject> = SwiftUI.StateObject<Value>

/// Everything the review window draws, taken from the controller once. The window keeps it while
/// it fades out, after the review itself has been cleared.
struct ReviewContent: Equatable {
    struct Fix: Identifiable, Equatable {
        let id: UUID
        let said: String
        let better: String
        let reason: String
        let phrase: PhraseLayout
        /// For a mistake that keeps coming back: how often it went right lately.
        let record: String?
    }

    let fixes: [Fix]
    /// The whole dictation, said more naturally. Empty when it already was.
    let sentences: [NaturalSentence]
    let misheard: [String]
    let showsFullText: Bool
    let coachError: String?
    let fullTextKey: String
    let doneKey: String

    /// Shown at once; the model ranks the most important first.
    static let limit = 3
    static let textWidth: CGFloat = 392

    @MainActor init(_ controller: FeedbackController) {
        let fixes = controller.fixes
        let diffs = fixes.map { PhraseDiff(said: $0.feedback.original, better: $0.feedback.suggestion) }
        let size = PhraseLayout.textSize(for: Array(diffs.prefix(Self.limit)), width: Self.textWidth, measure: PhraseFixView.measure)
        self.fixes = zip(fixes, diffs).map { fix, diff in
            let record = controller.record(for: fix.feedback).map { record in
                record.right == 0 ? "Often missed" : "\(record.right) of \(record.of) right"
            }
            return Fix(id: fix.id, said: fix.feedback.original, better: fix.feedback.suggestion, reason: fix.feedback.explanation,
                       phrase: PhraseLayout(diff, textSize: size, width: Self.textWidth, measure: PhraseFixView.measure),
                       record: record)
        }
        sentences = controller.hasNaturalChanges ? controller.natural.filter { !$0.natural.isEmpty } : []
        misheard = controller.transcriptionIssues.map(\.feedback.original)
        showsFullText = controller.showsFullText
        coachError = controller.coach.error
        fullTextKey = controller.compareHotkey.symbolLabel
        doneKey = controller.saveHotkey.symbolLabel
    }
}

/// What the review window can ask for.
struct ReviewActions {
    var onDone: () -> Void = {}
    var onFullText: () -> Void = {}
    var onRetryCoach: () -> Void = {}

    init() {}
    @MainActor init(_ controller: FeedbackController) {
        onDone = { [weak controller] in _ = controller?.finishReview() }
        onFullText = { [weak controller] in _ = controller?.toggleFullText() }
        onRetryCoach = { [weak controller] in controller?.coach.retry() }
    }
}

/// The mistakes, and nothing else. Each one is the few words that were wrong, in large type, and
/// they put themselves right: words trade places, a missing one drops in, a highlighter runs
/// under what changed. What is left is the sentence to say, with what was said small above it.
struct FeedbackReviewView: View {
    let content: ReviewContent
    var actions = ReviewActions()
    var maximumHeight: CGFloat = 680
    /// Draws the finished state, for pictures and Reduce Motion.
    var settled = false
    var onHeight: (CGFloat) -> Void = { _ in }
    var onMove: ((CGPoint, CGPoint, Bool) -> Void)?
    @FeedbackViewState private var appeared: Date?
    @FeedbackViewState private var showsAll = false
    @FeedbackViewState private var bodyHeight: CGFloat = 0
    @FeedbackViewStateObject private var speech = FeedbackSpeech()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let horizontal: CGFloat = 24
    private static let footerSpace = DictationLayout.footerHeight + DictationLayout.inset

    private var visible: ArraySlice<ReviewContent.Fix> { showsAll ? content.fixes[...] : content.fixes.prefix(ReviewContent.limit) }
    private var hidden: Int { content.fixes.count - visible.count }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if let error = content.coachError { recovery(error).padding(.bottom, 14) }
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, fix in
                        ReviewFixRow(fix: fix, start: start(index), speech: speech).padding(.top, index == 0 ? 0 : 16)
                    }
                    if content.showsFullText { fullText.padding(.top, visible.isEmpty ? 0 : 20).transition(.opacity) }
                }
                .padding(.horizontal, Self.horizontal).padding(.top, 14).padding(.bottom, 18)
                .frame(width: DictationLayout.width, alignment: .leading)
                .background(Color.clear.modifier(IslandMoveHandle(onMove: onMove)))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
            }
            .scrollDisabled(bodyHeight <= bodyLimit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: content.showsFullText)
            footer.padding(.bottom, DictationLayout.inset)
        }
        // As tall as the window is at this moment: the text hangs from the top edge and the bar
        // sits on the bottom one while the shape between them grows.
        .frame(width: DictationLayout.width)
        .onChange(of: min(bodyHeight, bodyLimit)) { if bodyHeight > 0 { onHeight($0 + Self.footerSpace) } }
        .onAppear { if appeared == nil { appeared = Date() } }
        .onDisappear { speech.stop() }
        .onChange(of: content.fixes.first?.id) { _ in showsAll = false; speech.stop(); appeared = Date() }
    }

    private var bodyLimit: CGFloat { max(120, maximumHeight - Self.footerSpace) }

    private func start(_ index: Int) -> Date? {
        guard !settled, !reduceMotion, let appeared else { return nil }
        // Rows opened later have had their moment; they show up finished.
        return index < ReviewContent.limit ? appeared.addingTimeInterval(0.15 + Double(index) * PhraseTiming.stride) : nil
    }

    // MARK: Full text

    private var fullText: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                LookOverline("More natural", color: Look.heroSecondary).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { speech.toggle(content.sentences.map(\.natural).joined(separator: " "), for: Self.wholeText) } label: {
                    Image(systemName: speech.speaking == Self.wholeText ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(Look.stageKey, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speech.speaking == Self.wholeText ? "Stop reading" : "Listen to the natural version")
                .help(speech.speaking == Self.wholeText ? "Stop" : "Listen")
            }
            // What was already natural steps back, so only the sentences worth a look stand out.
            Text(content.sentences.enumerated().reduce(into: AttributedString()) { text, item in
                var sentence = AttributedString((item.offset > 0 ? " " : "") + item.element.natural)
                sentence.foregroundColor = item.element.natural == item.element.said ? Look.heroFaint : .white
                text += sentence
            })
            .font(Look.text(16)).lineSpacing(5).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            if !content.misheard.isEmpty {
                Text("Probably misheard, not counted: \(content.misheard.map { "“\($0)”" }.joined(separator: ", "))")
                    .font(Look.text(13)).foregroundStyle(Look.heroSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, visible.isEmpty ? 4 : 16)
        .overlay(alignment: .top) { if !visible.isEmpty { Rectangle().fill(Look.stageTrack).frame(height: 1) } }
    }
    private static let wholeText = UUID()

    // MARK: Footer

    private var footer: some View {
        StageFooter(onMove: onMove) {
            if hidden > 0 {
                Button { showsAll = true } label: {
                    Text("+\(hidden) more").font(Look.text(13, .medium)).foregroundStyle(.white)
                        .frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Show every mistake")
            } else {
                Text(content.fixes.isEmpty ? "No mistakes" : content.fixes.count == 1 ? "1 mistake" : "\(content.fixes.count) mistakes")
            }
        } commands: {
            if !content.sentences.isEmpty, !content.fixes.isEmpty {
                StageCommand(title: content.showsFullText ? "Hide text" : "Full text", key: content.fullTextKey,
                             color: Look.heroSecondary, action: actions.onFullText)
                    .help("Everything you said, said more naturally")
            }
            StageCommand(title: "Done", key: content.doneKey, action: actions.onDone).help("Close the review")
        }
    }

    private func recovery(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(message).font(Look.text(13)).foregroundStyle(Look.heroSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Try again", action: actions.onRetryCoach)
                .buttonStyle(.plain).font(Look.text(13, .semibold)).foregroundStyle(.white)
        }
    }
}

/// One mistake. Click it to hear the right words, each lighting up as it is said.
private struct ReviewFixRow: View {
    let fix: ReviewContent.Fix
    /// When the words start to move; nil shows them already in place.
    let start: Date?
    @ObservedObject var speech: FeedbackSpeech
    @FeedbackViewState private var hovering = false
    @FeedbackViewState private var finished = false

    private var speaking: Bool { speech.speaking == fix.id }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: finished || start == nil)) { timeline in
            row(timing(at: timeline.date))
        }
        .background(InactiveHover { hovering = $0 })
        .task(id: start) {
            guard let start else { return }
            finished = false
            let rest = start.addingTimeInterval(PhraseTiming.total).timeIntervalSinceNow
            if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
            if !Task.isCancelled { finished = true }
        }
        .help("Click to hear it")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You said: \(fix.said). Better: \(fix.better). \(fix.reason) \(fix.record ?? "")")
        .accessibilityHint("Reads the better wording aloud")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { listen() }
    }

    private func listen() { speech.toggle(fix.phrase.words.map(\.text).joined(separator: " "), for: fix.id) }

    private func row(_ timing: PhraseTiming) -> some View {
        Button(action: listen) {
            VStack(alignment: .leading, spacing: 8) {
                PhraseFixView(layout: fix.phrase, timing: timing, spoken: speaking ? speech.word : nil)
                // The reason comes in with the fix it explains.
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(fix.reason).font(Look.text(14)).lineSpacing(2).foregroundStyle(Look.heroSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let record = fix.record {
                        Text(record).font(Look.text(13, .medium)).foregroundStyle(.white).fixedSize()
                            .opacity(hovering || speaking ? 0 : 1)
                            .help("How often you got this right lately")
                    }
                }
                .opacity(timing.marked)
            }
            // Rows waiting for their turn step back, so there is one place to look at a time.
            .opacity(0.3 + 0.7 * timing.arrived)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: speaking ? "stop.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(Look.stageKey, in: Circle())
                .opacity(hovering || speaking ? 1 : 0).offset(x: 10, y: 5)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .allowsHitTesting(false)
        }
    }

    private func timing(at date: Date) -> PhraseTiming {
        guard let start, !finished else { return .done }
        return PhraseTiming(at: date.timeIntervalSince(start))
    }
}

/// The waiting pill's happy ending: no mistakes, and the habit that is getting better.
struct CleanPill: View {
    let news: CleanDictation
    var settled = false
    @FeedbackViewState private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size: CGFloat = 13

    static func title(_ news: CleanDictation) -> String { news.retired ? "Habit fixed" : "No mistakes" }
    static func detail(_ news: CleanDictation) -> String? {
        guard let habit = news.habit else { return nil }
        return news.retired ? habit : "\(news.streak) in a row: \(habit)"
    }

    static func width(_ news: CleanDictation) -> CGFloat {
        func measure(_ text: String, _ weight: CGFloat) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: Look.measuringFont(size, weight: weight)]).width.rounded(.up) + 1
        }
        let width = 16 + 18 + 9 + measure(title(news), 600) + (detail(news).map { 9 + measure($0, 400) } ?? 0) + 20
        return (width / 2).rounded(.up) * 2 // Even, so the centred pill lands on whole points.
    }

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().fill(Look.lime)
                CheckStroke().trim(from: 0, to: drawn || settled || reduceMotion ? 1 : 0)
                    .stroke(Look.onLime, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .frame(width: 8, height: 6)
            }
            .frame(width: 18, height: 18)
            .scaleEffect(drawn || settled || reduceMotion ? 1 : 0.4)
            Text(Self.title(news)).font(Look.text(Self.size, .semibold)).foregroundStyle(.white).fixedSize()
            if let detail = Self.detail(news) {
                Text(detail).font(Look.text(Self.size)).foregroundStyle(Look.heroSecondary).lineLimit(1)
            }
        }
        .padding(.leading, 16).padding(.trailing, 18)
        .frame(height: DictationLayout.pillHeight)
        .onAppear { withAnimation(.spring(response: 0.35, dampingFraction: 0.62).delay(0.08)) { drawn = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([Self.title(news), Self.detail(news)].compactMap { $0 }.joined(separator: ". "))
    }

    private struct CheckStroke: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            return path
        }
    }
}

/// Reads better wording aloud with the Mac's built-in voice, word by word; nothing leaves the Mac.
@MainActor
final class FeedbackSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    /// What is being read, and the index of the word being said.
    @Published private(set) var speaking: UUID?
    @Published private(set) var word: Int?
    private let synthesizer = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// `text` has single spaces between words, so a spoken range maps back to one of them.
    func toggle(_ text: String, for id: UUID) {
        let again = speaking == id
        stop()
        guard !again, !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        // A little slower than natural, so each word can be heard.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        current = utterance; speaking = id
        synthesizer.speak(utterance)
    }

    func stop() {
        guard speaking != nil else { return }
        current = nil; speaking = nil; word = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated static func word(at location: Int, in text: String) -> Int {
        (text as NSString).substring(to: min(max(0, location), (text as NSString).length)).filter { $0 == " " }.count
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance), index = Self.word(at: range.location, in: utterance.speechString)
        Task { @MainActor [weak self] in
            guard let self, let current = self.current, ObjectIdentifier(current) == id else { return }
            self.word = index
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended(utterance) }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended(utterance) }

    private nonisolated func ended(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            // A newer reading must not be ended by the one it replaced.
            guard let self, let current = self.current, ObjectIdentifier(current) == id else { return }
            self.current = nil; self.speaking = nil; self.word = nil
        }
    }
}

struct FeedbackIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var size: CGFloat = 28
    var fill: Color = Look.card
    var ink: Color = Look.ink
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Look.text(11, .semibold)).foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(fill.opacity(configuration.isPressed ? 0.7 : 1), in: Circle())
            .contentShape(Circle()).opacity(isEnabled ? 1 : 0.3)
    }
}
