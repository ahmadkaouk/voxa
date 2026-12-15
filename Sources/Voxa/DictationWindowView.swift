import SwiftUI

// The attribute form `@SwiftUI.State` resolves to a macro the toolchain cannot load.
private typealias DictationViewState<Value> = SwiftUI.State<Value>

/// The window shown while dictating: the words as they are heard, or the voice when the model
/// writes nothing until the end, above a bar with the time, Stop and Cancel. It shrinks to a pill
/// on request, and while English feedback is on its way; then that pill says there were no
/// mistakes, or grows into the review. Dark in both appearances.
struct DictationWindowView: View {
    @ObservedObject var activity: ActivityOverlayModel
    let presentation: IslandPresentation
    var review = ReviewActions()
    var maximumHeight: CGFloat = 680
    var settled = false
    var onReviewHeight: (CGFloat) -> Void = { _ in }
    var onMove: ((CGPoint, CGPoint, Bool) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @DictationViewState private var appeared = false

    private var recording: Bool { presentation == .recording }
    private var hasWords: Bool { !activity.lines.isEmpty }
    private var title: String {
        switch presentation {
        case .reviewing: return "Reviewing your English"
        case .feedback: return "English feedback"
        case .clean: return "No mistakes"
        default: return activity.content.title
        }
    }

    var body: some View {
        if let layout = activity.layout(for: presentation) {
            ZStack(alignment: .bottom) {
                if presentation == .feedback, let content = activity.review {
                    // Mounted before the pill grows, so it can be measured first.
                    FeedbackReviewView(content: content, actions: review, maximumHeight: maximumHeight, settled: settled,
                                       onHeight: onReviewHeight, onMove: onMove)
                        // The text fades in once there is room for it. Only its opacity animates, not its place.
                        .animation(nil, value: layout.isReview)
                        .opacity(layout.isReview ? 1 : 0).allowsHitTesting(layout.isReview)
                        .animation(reduceMotion || settled ? nil : .easeOut(duration: 0.12).delay(0.08), value: layout.isReview)
                }
                content(layout)
            }
                .modifier(DictationShape(size: layout.size, cornerRadius: layout.cornerRadius, layout: layout,
                                         border: contrast == .increased ? 0.5 : 0.16))
                .animation(reduceMotion || settled ? nil : .spring(response: 0.26, dampingFraction: 0.9), value: layout)
                .environment(\.colorScheme, .dark)
                .opacity(appeared && !activity.leaving ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: appeared && !activity.leaving)
                .onAppear { appeared = true }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Voxa: \(title)")
                .accessibilityActions {
                    if recording {
                        Button("Finish dictation", action: activity.onStop)
                        if activity.content.sendShortcut != nil { Button("Finish and send", action: activity.onSend) }
                        Button("Cancel dictation", action: activity.onCancel)
                    }
                }
        }
    }

    /// What was there leaves at once, and the next thing arrives while the shape settles.
    private static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
                                                       removal: .opacity.animation(.easeOut(duration: 0.08)))

    @ViewBuilder private func content(_ layout: DictationLayout) -> some View {
        switch layout {
        case .window(let lines): window(lines: lines).transition(Self.swap)
        case .small, .smallControls: pill(controls: layout == .smallControls).transition(Self.swap)
        case .reviewing: reviewing.transition(Self.swap)
        case .clean:
            if let news = activity.clean {
                CleanPill(news: news, settled: settled).contentShape(Rectangle())
                    .onTapGesture { if news.hasMore { review.onFullText() } }
                    .modifier(handle).transition(Self.swap)
            }
        case .review: EmptyView()
        case .done:
            Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Look.lime)
                .frame(width: layout.size.width, height: layout.size.height)
                .modifier(handle).help(title).accessibilityLabel(title)
                .transition(Self.swap)
        }
    }

    // MARK: Full window

    private func window(lines: Int) -> some View {
        VStack(spacing: DictationLayout.footerGap) {
            ZStack(alignment: .topLeading) {
                Color.clear.modifier(handle)
                if hasWords {
                    LiveWordsView(activity: activity, visible: lines, recording: recording)
                        .opacity(recording ? 1 : 0.45)
                        .allowsHitTesting(false).transition(.opacity)
                } else {
                    VoiceWaveform(levels: recording ? activity.levels : ActivityOverlayModel.silence)
                        .frame(width: DictationLayout.textWidth) // Clear of the button beside it.
                        .allowsHitTesting(false).transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hasWords)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: recording)
            .padding(.horizontal, 22)
            .frame(height: CGFloat(lines) * DictationLayout.lineHeight)
            footer
        }
        .padding(.top, DictationLayout.topPadding)
        .padding(.bottom, DictationLayout.inset)
        .frame(width: DictationLayout.width)
        .overlay(alignment: .topTrailing) {
            if recording {
                Button(action: activity.onToggleSize) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Look.heroSecondary)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(7)
                .help("Make the window small").accessibilityLabel("Make the window small")
            }
        }
    }

    /// Long custom shortcuts leave the bar rather than push the buttons out of the window.
    private var footer: some View {
        ViewThatFits(in: .horizontal) { footer(keys: true); footer(keys: false) }
    }

    private func footer(keys: Bool) -> some View {
        StageFooter(onMove: onMove) {
            StatusDot(color: recording ? Look.recording : Look.lime, pulses: !recording)
            if recording {
                ElapsedTime(since: activity.startedAt)
                if activity.live.phase == .lost {
                    Text("· Not live")
                        .help("Still recording. Voxa will transcribe it when you stop.")
                }
            } else { Text(activity.content.sending ? "Sending" : "Finishing") }
        } commands: {
            if recording {
                StageCommand(title: "Stop", key: keys ? activity.content.stopShortcut : "", action: activity.onStop)
                    .accessibilityLabel("Finish dictation").help("Finish dictation and insert text")
                if let key = activity.content.sendShortcut {
                    StageCommand(title: "Send", key: keys ? key : "", action: activity.onSend)
                        .accessibilityLabel("Finish and send").help("Finish, insert the text and press Return")
                }
                StageCommand(title: "Cancel", key: keys ? activity.content.cancelShortcut : "", color: Look.heroSecondary, action: activity.onCancel)
                    .accessibilityLabel("Cancel dictation").help("Discard this recording")
            }
        }
    }

    // MARK: Pills

    private func pill(controls: Bool) -> some View {
        HStack(spacing: 8) {
            if controls {
                round("xmark", label: "Cancel dictation", help: "Discard this recording · \(activity.content.cancelShortcut)",
                      action: activity.onCancel)
            }
            HStack(spacing: 12) {
                VoiceBars(level: recording ? activity.level : 0, heights: [12, 18, 24, 16, 22, 14, 10])
                ElapsedTime(since: activity.startedAt, until: recording ? nil : activity.finishedAt)
                    .font(Look.text(13, .medium)).foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { if recording { activity.onToggleSize() } }
            .modifier(handle)
            .help("\(title) · Click to show the full window")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Show the full window").accessibilityAddTraits(.isButton)
            .accessibilityAction { if recording { activity.onToggleSize() } }
            if controls {
                round("stop.fill", label: "Finish dictation", help: "Finish dictation and insert text", color: Look.recording,
                      action: activity.onStop)
            }
        }
        .padding(.horizontal, controls ? 8 : 0)
        .frame(height: DictationLayout.pillHeight)
        .background(InactiveHover { activity.hovering = $0 })
        .onDisappear { activity.hovering = false }
    }

    private func round(_ symbol: String, label: String, help: String, color: Color = .white,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
                .frame(width: 28, height: 28).background(Look.stageKey, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(PressedButtonStyle()).accessibilityLabel(label).help(help)
    }

    private var reviewing: some View {
        HStack(spacing: 10) {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { timeline in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle().fill(Look.lime).frame(width: 5, height: 5)
                            .opacity(0.35 + 0.65 * (0.5 + 0.5 * sin(time * 4 - Double(index))))
                    }
                }
            }
            Text("Reviewing").font(Look.text(13, .medium)).foregroundStyle(.white).fixedSize()
        }
        .frame(maxWidth: .infinity).frame(height: DictationLayout.pillHeight)
        .modifier(handle).help(title)
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
    }

    private var handle: IslandMoveHandle { IslandMoveHandle(onMove: onMove) }
}

/// The bar along the bottom of the window: what is going on, then what can be done about it.
struct StageFooter<Status: View, Commands: View>: View {
    var onMove: ((CGPoint, CGPoint, Bool) -> Void)?
    @ViewBuilder var status: Status
    @ViewBuilder var commands: Commands

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 8) { status }
                .font(Look.text(13)).foregroundStyle(Look.heroSecondary).lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .modifier(IslandMoveHandle(onMove: onMove))
            commands
        }
        .padding(.leading, 16).padding(.trailing, 6)
        .frame(height: DictationLayout.footerHeight)
        .background(Look.stage, in: UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 19,
                                                           bottomTrailingRadius: 19, topTrailingRadius: 12))
        .padding(.horizontal, DictationLayout.inset)
    }
}

/// A command in that bar, next to the key that does the same.
struct StageCommand: View {
    let title: String
    let key: String
    var color: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).font(Look.text(13, .medium)).foregroundStyle(color)
                if !key.isEmpty {
                    Text(key).font(Look.text(12, .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Look.stageKey, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .fixedSize()
            .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
        }
        .buttonStyle(PressedButtonStyle())
    }
}

/// The newest lines, with the voice bars where the next word will go.
private struct LiveWordsView: View {
    @ObservedObject var activity: ActivityOverlayModel
    let visible: Int
    let recording: Bool
    /// The newest words stay grey for a moment, so the eye finds where it is.
    private static let freshWords = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lines = activity.lines
        let first = max(0, lines.count - visible)
        let words = lines.reduce(0) { $0 + $1.words.count }
        ZStack(alignment: .topLeading) {
            // One line above the visible ones stays mounted, so it slides away instead of vanishing.
            ForEach(lines.suffix(visible + 1)) { line in
                HStack(spacing: ActivityOverlayModel.wordSpacing) {
                    ForEach(line.words) { word in
                        Text(word.text).fixedSize()
                            .foregroundStyle(recording && !word.broken && word.id >= words - Self.freshWords
                                ? Look.heroSecondary : .white)
                            .transition(.opacity)
                    }
                    if recording, line.id == lines.count - 1 {
                        VoiceBars(level: activity.level, heights: [12, 18, 14]).frame(height: 18).transition(.opacity)
                    }
                }
                .frame(height: DictationLayout.lineHeight)
                .offset(y: CGFloat(line.id - first) * DictationLayout.lineHeight)
            }
        }
        .font(Look.text(18, .medium))
        .frame(width: DictationLayout.textWidth, height: CGFloat(visible) * DictationLayout.lineHeight, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: lines)
        .mask(alignment: .bottom) {
            VStack(spacing: 0) {
                LinearGradient(colors: [first > 0 ? .clear : .black, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: DictationLayout.lineHeight)
                Color.black
            }
            .padding(.trailing, -DictationLayout.cursorWidth)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heard so far").accessibilityValue(activity.live.text)
    }
}

/// The last few seconds of the speaker's voice, newest on the right.
private struct VoiceWaveform: View {
    let levels: [Double]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(levels.indices, id: \.self) { index in
                if index > 0 { Spacer(minLength: 0) }
                Capsule().fill(.white).opacity(0.4 + 0.6 * levels[index])
                    .frame(width: 3, height: 3 + 41 * levels[index])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.linear(duration: 0.05), value: levels)
        .accessibilityHidden(true)
    }
}

/// Lime bars that move with the voice and rest as dots.
private struct VoiceBars: View {
    let level: Double
    let heights: [CGFloat]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || level <= 0.015)) { timeline in
            HStack(spacing: 3) {
                ForEach(heights.indices, id: \.self) { index in
                    Capsule().fill(Look.lime).frame(width: 3, height: Self.height(index: index, maximum: heights[index],
                        level: level, time: reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate))
                }
            }
        }
        .accessibilityHidden(true)
    }

    static func height(index: Int, maximum: CGFloat, level: Double, time: TimeInterval) -> CGFloat {
        guard level.isFinite, level > 0.015 else { return 4 }
        let motion = 0.35 + 0.65 * abs(sin(time * 7 + Double(index) * 1.4))
        return 4 + (maximum - 4) * min(1, level).squareRoot() * motion
    }
}

private struct StatusDot: View {
    let color: Color
    let pulses: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion || !pulses)) { timeline in
            Circle().fill(color).frame(width: 7, height: 7)
                .opacity(pulses && !reduceMotion ? 0.6 + 0.4 * sin(timeline.date.timeIntervalSinceReferenceDate * 6) : 1)
        }
        .accessibilityHidden(true)
    }
}

private struct ElapsedTime: View {
    let since: Date?
    var until: Date?
    var body: some View {
        TimelineView(.periodic(from: since ?? .now, by: 1)) { timeline in
            let seconds = max(0, Int((until ?? timeline.date).timeIntervalSince(since ?? timeline.date)))
            Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
        }
        .accessibilityHidden(true)
    }
}

private struct PressedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The dark shape at one moment of its growth. Only its size and corners animate: it is laid out
/// again at every step, so it stays on the bottom edge even when the native window changes size
/// in the same moment.
private struct DictationShape: ViewModifier, Animatable {
    var size: CGSize
    var cornerRadius: CGFloat
    let layout: DictationLayout
    let border: Double

    var animatableData: AnimatablePair<CGSize.AnimatableData, CGFloat> {
        get { .init(size.animatableData, cornerRadius) }
        set { size.animatableData = newValue.first; cornerRadius = newValue.second }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: max(0, cornerRadius), style: .circular)
        content
            .frame(width: max(1, size.width), height: max(1, size.height), alignment: .bottom)
            .background(Look.stageCard)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(border), lineWidth: 1).allowsHitTesting(false))
            .background(shape.fill(Look.stageCard).shadow(color: .black.opacity(0.32), radius: 7, y: 3))
            .animation(nil, value: layout)
    }
}
