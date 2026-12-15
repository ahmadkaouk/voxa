import AppKit
import AVFoundation
import SwiftUI

private typealias FeedbackViewState<Value> = SwiftUI.State<Value>
private typealias FeedbackViewStateObject<Value: ObservableObject> = SwiftUI.StateObject<Value>

/// English-only review, built to be read at a glance: the top fixes as "You said → Better"
/// pairs beside the whole dictation said more naturally. After Say it again, the same panel
/// shows which fixes landed in the second try.
struct FeedbackReviewView: View {
    @ObservedObject var controller: FeedbackController
    var maximumHeight: CGFloat = 680
    var island = false
    var embeddedInIsland = false
    var onSizeChange: (() -> Void)? = nil
    var onMove: ((CGPoint, CGPoint, Bool) -> Void)? = nil
    /// A review with only fixes, or only a natural version, needs one column.
    static let width: CGFloat = 480
    /// Fixes on the left, the natural version on the right.
    static let wideWidth: CGFloat = 920
    static let fixesWidth: CGFloat = 410
    /// Fixes shown before "smaller fixes"; the model ranks the most important first.
    static let topFixes = 4

    @MainActor static func isSideBySide(_ controller: FeedbackController) -> Bool {
        !controller.fixes.isEmpty && (controller.hasNaturalChanges || controller.retry != nil)
    }

    @MainActor static func width(for controller: FeedbackController) -> CGFloat {
        isSideBySide(controller) ? wideWidth : width
    }

    @FeedbackViewState private var expanded: UUID?
    @FeedbackViewState private var hoveredFix: UUID?
    @FeedbackViewState private var showsSmallerFixes = false
    @FeedbackViewStateObject private var speech = FeedbackSpeech()

    private var fixes: [ReviewFix] { controller.fixes }
    private var visibleFixes: [ReviewFix] { showsSmallerFixes ? fixes : Array(fixes.prefix(Self.topFixes)) }
    private var smallerFixCount: Int { max(0, fixes.count - Self.topFixes) }
    private var naturalText: String { controller.natural.map(\.natural).filter { !$0.isEmpty }.joined(separator: " ") }
    private var sideBySide: Bool { Self.isSideBySide(controller) }
    private var retry: RetryResult? { controller.retry }

    var body: some View {
        VStack(spacing: 0) {
            header
            ViewThatFits(in: .vertical) {
                // Measure the whole review before introducing a scroll viewport.
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView(showsIndicators: false) { content }
            }
            .frame(maxHeight: max(120, maximumHeight - 140))
            .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .frame(width: Self.width(for: controller))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in onSizeChange?() }
        .modifier(FeedbackReadingSurface(embedded: embeddedInIsland))
        .environment(\.controlActiveState, .active)
        .font(Look.text(15))
        .tint(Look.ink)
        .onChange(of: controller.findings.first?.id) { _ in
            expanded = nil; hoveredFix = nil; showsSmallerFixes = false; speech.stop()
        }
        .onChange(of: retry) { _ in expanded = nil; speech.stop() }
        .onDisappear { speech.stop() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(Look.display(26)).foregroundStyle(Look.ink).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(Look.text(13)).foregroundStyle(Look.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .modifier(IslandMoveHandle(onMove: onMove))
            .help(onMove == nil ? "English feedback" : "Drag to move Voxa")
            Button { controller.discardReview() } label: { Image(systemName: "xmark") }
                .buttonStyle(FeedbackIconButtonStyle(size: 32, fill: Look.card))
                .accessibilityLabel("Close feedback").help("Close · \(controller.cancelHotkey.symbolLabel)")
        }
        .padding(.leading, 24).padding(.trailing, 16).padding(.top, 16).padding(.bottom, 12)
    }

    private var title: String {
        if let retry {
            return retry.judged == 0 ? "Not said this time" : "\(retry.fixed) of \(retry.judged) fixed"
        }
        let shown = min(fixes.count, Self.topFixes)
        switch shown {
        case 0: return "Nothing to fix"
        case 1: return "1 thing to fix"
        default: return "\(shown) things to fix"
        }
    }

    private var subtitle: String? {
        if retry != nil { return "on your second try" }
        // Matches the focus tags on the fixes counted in the title.
        let focused = fixes.prefix(Self.topFixes).filter { controller.isFocus($0.feedback) }.count
        switch focused {
        case 0: return nil
        case 1: return fixes.count == 1 ? "it is your focus" : "1 is your focus"
        default: return "\(focused) are your focus"
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if sideBySide {
            // Opening a fix grows only the left card; the right one stays in view.
            HStack(alignment: .top, spacing: 14) {
                leftCard.frame(width: Self.fixesWidth, alignment: .leading)
                rightCard.frame(maxHeight: .infinity, alignment: .top).lookCard(radius: Look.innerRadius, fill: Look.hero)
            }
            .padding(.horizontal, 16).padding(.bottom, 2)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if !fixes.isEmpty || controller.coach.error != nil || !controller.transcriptionIssues.isEmpty { leftCard }
                if controller.hasNaturalChanges {
                    rightCard.lookCard(radius: Look.innerRadius, fill: Look.hero)
                } else if fixes.isEmpty {
                    Text("No mistakes this time.").font(Look.text(13)).foregroundStyle(Look.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var leftCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = controller.coach.error { recovery(error).padding(.bottom, 10) }
            if let retry { outcomes(retry) }
            else {
                if !fixes.isEmpty { fixesList }
                notes
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lookCard(radius: Look.innerRadius)
    }

    // MARK: Fixes

    private var fixesList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                LookOverline("You said").frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: 14, height: 1)
                LookOverline("Better").frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: 14, height: 1)
            }
            .padding(.bottom, 4)
            .accessibilityHidden(true)
            ForEach(Array(visibleFixes.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Rectangle().fill(Look.line).frame(height: 1) }
                fixRow(item)
            }
        }
    }

    private func fixRow(_ item: ReviewFix) -> some View {
        let feedback = item.feedback
        let pair = FeedbackPairText(said: feedback.original, better: feedback.suggestion)
        let open = expanded == item.id
        let focus = controller.isFocus(feedback)
        return VStack(alignment: .leading, spacing: 0) {
            Button { expanded = open ? nil : item.id } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(pair.said()).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Look.faint).frame(width: 14)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(pair.better(size: 15))
                        if focus { FocusPill() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(open ? Look.secondary : Look.faint).frame(width: 14)
                }
                .font(Look.text(15)).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8).padding(.vertical, 11)
                .background(hoveredFix == item.id ? Look.inset : .clear,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(InactiveHover { inside in
                if inside { hoveredFix = item.id } else if hoveredFix == item.id { hoveredFix = nil }
            })
            .accessibilityLabel("You said: \(feedback.original). Better: \(feedback.suggestion)")
            .accessibilityValue(focus ? "Your focus" : "")
            .accessibilityHint(open ? "Hides the reason" : "Shows the reason and other ways to say it")
            if open {
                FeedbackFixDetail(feedback: feedback).padding(.bottom, 10)
            }
        }
        .padding(.horizontal, -8)
    }

    /// Smaller fixes and misheard words, kept on one quiet line under the fixes.
    @ViewBuilder private var notes: some View {
        let heard = controller.transcriptionIssues.map { "“\($0.feedback.original)”" }
        if smallerFixCount > 0 || !heard.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if smallerFixCount > 0 {
                    Button { showsSmallerFixes.toggle() } label: {
                        Text(showsSmallerFixes ? "Hide smaller fixes" : "+ \(smallerFixCount) smaller \(smallerFixCount == 1 ? "fix" : "fixes")")
                            .font(Look.text(12, .semibold)).foregroundStyle(Look.ink)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).fixedSize()
                }
                if !heard.isEmpty {
                    Text(heard.count == 1 ? "Not counted: \(heard[0]) was probably misheard."
                                          : "Not counted, probably misheard: \(heard.joined(separator: ", ")).")
                        .font(Look.text(12)).foregroundStyle(Look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .overlay(alignment: .top) { if !fixes.isEmpty { Rectangle().fill(Look.line).frame(height: 1) } }
        }
    }

    // MARK: Second try

    private func outcomes(_ result: RetryResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(zip(fixes, result.outcomes).enumerated()), id: \.element.0.id) { index, entry in
                if index > 0 { Rectangle().fill(Look.line).frame(height: 1) }
                outcomeRow(entry.0.feedback, entry.1)
            }
        }
    }

    private func outcomeRow(_ feedback: EnglishFeedback, _ outcome: RetryOutcome) -> some View {
        let original = FeedbackPairText(said: feedback.original, better: feedback.suggestion)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            switch outcome.status {
            case .fixed:
                Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Look.onPill)
                    .frame(width: 20, height: 20).background(Look.pill, in: Circle())
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(original.better(size: 15))
                    if controller.isFocus(feedback) { FocusPill() }
                }
            case .still:
                Circle().strokeBorder(Look.wrong, lineWidth: 2).frame(width: 20, height: 20)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                VStack(alignment: .leading, spacing: 6) {
                    let pair = outcome.evidence.flatMap { said in outcome.better.map { FeedbackPairText(said: said, better: $0) } } ?? original
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(pair.said()).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.right").font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Look.faint).frame(width: 14)
                        Text(pair.better(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Still there").font(Look.text(12, .bold)).foregroundStyle(Look.wrong)
                }
            case .skipped:
                Image(systemName: "minus").font(.system(size: 10, weight: .heavy)).foregroundStyle(Look.faint)
                    .frame(width: 20, height: 20)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                VStack(alignment: .leading, spacing: 4) {
                    Text(feedback.suggestion).foregroundStyle(Look.secondary)
                    Text("Not said this time").font(Look.text(12)).foregroundStyle(Look.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .font(Look.text(15)).lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityValue(outcome.status == .fixed ? "Fixed" : outcome.status == .still ? "Still there" : "Not said this time")
    }

    /// The second try, with the fixes that landed under the highlighter and what is still wrong underlined.
    private func secondTryText(_ result: RetryResult) -> AttributedString {
        let transcript = result.transcript
        var marks: [(range: Range<String.Index>, status: RetryOutcome.Status)] = []
        for outcome in result.outcomes where outcome.status != .skipped {
            guard let evidence = outcome.evidence, let range = transcript.range(of: evidence),
                  !marks.contains(where: { $0.range.overlaps(range) }) else { continue }
            marks.append((range, outcome.status))
        }
        marks.sort { $0.range.lowerBound < $1.range.lowerBound }
        var text = AttributedString()
        var cursor = transcript.startIndex
        for mark in marks {
            text += Self.heroRun(transcript[cursor..<mark.range.lowerBound])
            var part = AttributedString(String(transcript[mark.range]))
            if mark.status == .fixed {
                part.foregroundColor = Look.onLime
                part.backgroundColor = Look.lime
                part.font = Look.text(18, .semibold)
            } else {
                part.foregroundColor = Look.heroWrong
                part.underlineStyle = Text.LineStyle(pattern: .solid, color: Look.heroWrong)
            }
            text += part
            cursor = mark.range.upperBound
        }
        return text + Self.heroRun(transcript[cursor...])
    }

    private static func heroRun(_ text: Substring) -> AttributedString {
        var run = AttributedString(String(text))
        run.foregroundColor = Look.heroText
        return run
    }

    // MARK: Natural version

    @ViewBuilder private var rightCard: some View {
        if let retry { secondTryBox(retry) } else { naturalBox }
    }

    private var naturalBox: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                LookOverline("Said more naturally", color: Look.lime)
                    .accessibilityAddTraits(.isHeader)
                    .help("Rewritten from scratch where needed · same ideas, same order")
                Spacer(minLength: 8)
                heroSwitch(first: "Clean", second: "Compare", secondSelected: controller.showsComparison,
                           firstLabel: "Show only the natural version", secondLabel: "Compare with what you said")
                listenButton
            }
            if controller.showsComparison { comparison }
            else { naturalParagraph }
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secondTryBox(_ result: RetryResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                LookOverline(controller.showsNaturalInRetry ? "Said more naturally" : "Your second try", color: Look.lime)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if controller.hasNaturalChanges {
                    heroSwitch(first: "Your try", second: "Natural", secondSelected: controller.showsNaturalInRetry,
                               firstLabel: "Show your second try", secondLabel: "Show the natural version")
                    if controller.showsNaturalInRetry { listenButton }
                }
            }
            if controller.showsNaturalInRetry { naturalParagraph }
            else {
                Text(secondTryText(result)).font(Look.text(18)).lineSpacing(6)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var naturalParagraph: some View {
        Text(naturalText).font(Look.text(18)).lineSpacing(5).foregroundStyle(Look.heroText)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private var listenButton: some View {
        Button { speech.toggle(naturalText) } label: {
            Image(systemName: speech.isSpeaking ? "stop.fill" : "speaker.wave.2")
        }
        .buttonStyle(FeedbackIconButtonStyle(size: 28, fill: Look.heroTrack, ink: Look.heroText))
        .accessibilityLabel(speech.isSpeaking ? "Stop reading" : "Listen to the natural version")
        .help(speech.isSpeaking ? "Stop" : "Listen")
    }

    /// Two views of the same card; the second carries the shortcut that flips between them.
    private func heroSwitch(first: String, second: String, secondSelected: Bool,
                            firstLabel: String, secondLabel: String) -> some View {
        HStack(spacing: 2) {
            heroSegment(first, selected: !secondSelected, shortcut: nil, label: firstLabel)
            heroSegment(second, selected: secondSelected, shortcut: controller.compareHotkey.symbolLabel, label: secondLabel)
        }
        .padding(3)
        .background(Look.heroTrack, in: Capsule())
        .fixedSize()
        .help("\(secondLabel) · \(controller.compareHotkey.symbolLabel)")
    }

    private func heroSegment(_ title: String, selected: Bool, shortcut: String?, label: String) -> some View {
        Button { if !selected { controller.toggleComparison() } } label: {
            HStack(spacing: 5) {
                Text(title)
                if let shortcut { Text(shortcut).opacity(0.7) }
            }
            .font(Look.text(12, selected ? .semibold : .medium))
            .foregroundStyle(selected ? Look.heroText : Look.heroSecondary)
            .padding(.horizontal, 11).frame(height: 24)
            .background(selected ? Look.heroControl : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(controller.natural.enumerated()), id: \.offset) { _, pair in
                let unchanged = pair.natural == pair.said
                VStack(alignment: .leading, spacing: 3) {
                    if !unchanged {
                        Text(pair.said).strikethrough(true, color: Look.heroWrong.opacity(0.7))
                            .font(Look.text(13)).foregroundColor(Look.heroFaint)
                    }
                    if !pair.natural.isEmpty {
                        Text(pair.natural).font(Look.text(17, unchanged ? .regular : .medium))
                            .foregroundColor(unchanged ? Look.heroText : Look.lime)
                    }
                }
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(unchanged ? pair.natural : "You said: \(pair.said). More natural: \(pair.natural)")
            }
        }
        .textSelection(.enabled)
    }

    // MARK: Footer and recovery

    /// What saying it again will do, or how the focus fared when it has been done.
    private var retryCaption: String? {
        guard sideBySide else { return nil }
        guard let retry else { return "Same idea, one more time. Nothing is pasted." }
        let focus = zip(fixes, retry.outcomes).filter { controller.isFocus($0.0.feedback) }.map(\.1.status)
        if focus.isEmpty { return nil }
        if focus.allSatisfy({ $0 == .fixed }) { return "Your focus was clean this time." }
        return focus.contains(.still) ? "Your focus slipped again." : nil
    }

    @ViewBuilder private var footer: some View {
        if controller.isRecordingRetry { recordingFooter }
        else if controller.isCheckingRetry { checkingFooter }
        else { reviewFooter }
    }

    /// While the second try is recorded: the review stays readable, with ways to finish or discard it.
    private var recordingFooter: some View {
        HStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 1 / 8)) { timeline in
                let phase = timeline.date.timeIntervalSinceReferenceDate
                Circle().fill(Look.wrong).frame(width: 10, height: 10)
                    .opacity(0.45 + 0.55 * abs(sin(phase * 2.2)))
            }
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
            Text("Listening. Say it again, reading from above if you like.")
                .font(Look.text(13, .medium)).foregroundStyle(Look.ink).lineLimit(1)
            Spacer(minLength: 8)
            Button("Cancel") { controller.onCancelRetry?() }
                .buttonStyle(LookButtonStyle(kind: .outline))
                .help("Discard this try · \(controller.cancelHotkey.symbolLabel)")
            Button { controller.onStopRetry?() } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(Look.onSolid).frame(width: 9, height: 9)
                    Text("Stop and check")
                }
            }
            .buttonStyle(LookButtonStyle(kind: .solid))
            .help("Finish the second try")
        }
        .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording your second try")
    }

    private var checkingFooter: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text("Checking your second try…").font(Look.text(13, .medium)).foregroundStyle(Look.secondary)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 24).frame(height: 70)
    }

    private var reviewFooter: some View {
        HStack(spacing: 14) {
            if controller.canSayItAgain {
                Button { controller.sayItAgain() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold))
                        Text(retry == nil ? "Say it again" : "Try once more")
                        Text(controller.retryHotkey.symbolLabel).font(Look.text(12, .medium))
                            .foregroundStyle(Look.secondary)
                    }
                }
                .buttonStyle(LookButtonStyle(kind: .outline))
                .help("Record the same idea once more. Nothing is pasted.")
                if let retryCaption {
                    Text(retryCaption).font(Look.text(12)).foregroundStyle(Look.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button { controller.finishReview() } label: {
                HStack(spacing: 8) {
                    Text("Done")
                    Text(controller.saveHotkey.symbolLabel).font(Look.text(12, .medium))
                        .foregroundStyle(Look.onSolidFaint)
                }
            }
            .buttonStyle(LookButtonStyle(kind: .solid))
            .help("Close feedback")
        }
        .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 16)
    }

    private func recovery(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(message, systemImage: "exclamationmark.circle").font(Look.text(12))
                .foregroundStyle(Look.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Try again") { controller.coach.retry() }
                .buttonStyle(.plain).font(Look.text(12, .semibold)).foregroundStyle(Look.ink)
                .disabled(controller.coach.isSaving)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .systemOrange).opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension FeedbackPairText {
    /// What was said: context in grey, the wrong words struck through in red.
    var saidText: AttributedString { said() }

    /// The better wording, with the changed words under the highlighter.
    func betterText(size: CGFloat) -> AttributedString { better(size: size) }
}

/// Why a fix is better, and other ways to say it, shown when a fix is opened.
struct FeedbackFixDetail: View {
    let feedback: EnglishFeedback

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(feedback.explanation).font(Look.text(13)).lineSpacing(2)
                .foregroundStyle(Look.ink)
                .padding(.bottom, feedback.alternatives.isEmpty ? 0 : 9)
            ForEach(feedback.alternatives, id: \.wording) { alternative in
                Rectangle().fill(Look.line).frame(height: 1)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(alternative.wording).font(Look.text(14)).foregroundStyle(Look.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(alternative.explanation).font(Look.text(11)).foregroundStyle(Look.secondary)
                        .multilineTextAlignment(.trailing).frame(maxWidth: 150, alignment: .trailing)
                }
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, feedback.alternatives.isEmpty ? 12 : 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Reads the natural version aloud with the Mac's built-in voice; nothing leaves the Mac.
@MainActor
final class FeedbackSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isSpeaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(_ text: String) {
        if isSpeaking { stop(); return }
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        synthesizer.speak(utterance)
        isSpeaking = true
    }

    func stop() {
        guard isSpeaking else { return }
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.isSpeaking = false }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.isSpeaking = false }
    }
}

enum FeedbackInk {
    static let added = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.65, green: 0.87, blue: 0.73, alpha: 1)
            : NSColor(srgbRed: 0.15, green: 0.34, blue: 0.25, alpha: 1)
    }
    static let addedBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.19, green: 0.34, blue: 0.25, alpha: 1)
            : NSColor(srgbRed: 0.85, green: 0.93, blue: 0.85, alpha: 1)
    }
    /// The words that were wrong, struck through next to the better wording.
    static let wrong = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.55, blue: 0.5, alpha: 1)
            : NSColor(srgbRed: 0.70, green: 0.15, blue: 0.12, alpha: 1)
    }
    /// Marks a mistake the speaker has made in earlier sessions.
    static let again = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.96, green: 0.73, blue: 0.44, alpha: 1)
            : NSColor(srgbRed: 0.63, green: 0.30, blue: 0.0, alpha: 1)
    }
}

/// The review is opaque: it has to stay readable over any window.
private struct FeedbackReadingSurface: ViewModifier {
    var embedded = false
    @Environment(\.colorSchemeContrast) private var contrast
    private let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    @ViewBuilder func body(content: Content) -> some View {
        if embedded { content }
        else {
            content.background(Look.ground, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.35 : 0.09), lineWidth: 0.5))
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
