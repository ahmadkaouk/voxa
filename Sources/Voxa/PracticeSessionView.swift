import AppKit
import SwiftUI

private typealias PracticeViewState<Value> = SwiftUI.State<Value>

/// Practice is a stage of its own: dark in both appearances, one exercise at a time.
struct PracticeSessionView: View {
    @ObservedObject var session: PracticeSession
    /// The habit's record in real dictations, shown when the session ends.
    var strip: [Bool] = []
    var streak = 0
    @PracticeViewState private var typing = false
    @PracticeViewState private var draft = ""
    @PracticeViewState private var showsHint = false

    private var isListening: Bool { session.phase == .recording || session.phase == .starting }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Group {
                switch session.phase {
                case .loading: status("Writing five quick exercises…")
                case .finished: finished
                default:
                    if session.item == nil { loadFailure }
                    else if session.phase == .result, let check = session.check, let item = session.item { result(check, item) }
                    else if let item = session.item { question(item) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(minWidth: 640, idealWidth: 640, minHeight: 560, idealHeight: 560)
        .background(Look.stage)
        .font(Look.text(15))
        .onChange(of: session.index) { _ in typing = false; draft = ""; showsHint = false }
        .onChange(of: session.isPresented) { _ in typing = false; draft = ""; showsHint = false }
    }

    // MARK: Top bar

    private var topBar: some View {
        ZStack {
            HStack(spacing: 5) {
                ForEach(0..<max(session.items.count, PracticeClient.itemCount), id: \.self) { position in
                    Capsule().fill(segment(position)).frame(width: 30, height: 5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(session.phase == .finished ? "All exercises done"
                                : "Exercise \(min(session.index + 1, max(session.items.count, 1))) of \(max(session.items.count, PracticeClient.itemCount))")
            HStack {
                Text(session.habit?.title ?? "").font(Look.text(13)).foregroundStyle(Look.heroSecondary).lineLimit(1)
                    .frame(maxWidth: 190, alignment: .leading)
                Spacer()
                Button { session.close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(FeedbackIconButtonStyle(size: 32, fill: Look.stageTrack, ink: Look.heroText))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close practice")
            }
        }
        .padding(.horizontal, 20).frame(height: 60)
    }

    private func segment(_ position: Int) -> Color {
        if session.items.isEmpty { return Look.stageTrack }
        if session.phase == .finished || position < session.index { return Look.lime }
        return position == session.index ? Look.heroText : Look.stageTrack
    }

    // MARK: Exercise

    private func question(_ item: PracticeItem) -> some View {
        VStack(spacing: 16) {
            LookOverline(item.label, color: Look.lime)
            if item.kind == .sayItRight {
                Text(item.prompt).font(Look.display(30, weight: 600)).foregroundStyle(Look.heroFaint)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text("It has the mistake in it. Say it the right way.").font(Look.text(12))
                    .foregroundStyle(Look.heroSecondary)
            } else {
                Text(item.prompt).font(Look.display(40)).foregroundStyle(Look.heroText).lineSpacing(-4)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            if showsHint {
                Text("Starts with “\(item.hint)”").font(Look.text(14, .medium)).foregroundStyle(Look.lime)
            }
            if typing && session.canAnswer { typedAnswer }
            else {
                microphone.padding(.top, 14)
                caption
            }
            if let error = session.error {
                Text(error).font(Look.text(13)).foregroundStyle(Look.heroWrong)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 56)
    }

    private var microphone: some View {
        let level = session.level.isFinite ? max(0, min(session.level, 1)) : 0
        return Button { if isListening { session.stop() } else { session.record() } } label: {
            ZStack {
                Circle().strokeBorder(Look.stageTrack, lineWidth: 1).frame(width: 124, height: 124)
                if session.phase == .recording {
                    Circle().fill(Look.lime.opacity(0.2)).frame(width: 92 + 30 * level, height: 92 + 30 * level)
                }
                Circle().fill(isListening ? Look.heroText : Look.lime).frame(width: 88, height: 88)
                if session.isBusy && !isListening {
                    ProgressView().controlSize(.small).colorScheme(.light)
                } else {
                    Image(systemName: isListening ? "stop.fill" : "mic").font(.system(size: isListening ? 24 : 32, weight: .medium))
                        .foregroundStyle(Look.onLime)
                }
            }
            .frame(width: 124, height: 124).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.space, modifiers: [])
        .disabled(!session.canAnswer && !isListening)
        .accessibilityLabel(isListening ? "Stop and check" : "Record your answer")
    }

    @ViewBuilder private var caption: some View {
        switch session.phase {
        case .starting: note("Preparing microphone…")
        case .recording:
            HStack(spacing: 7) {
                note("Listening · \(session.seconds)s of \(PracticeSession.answerLimit)s · press")
                keycap("Space")
                note("to stop")
            }
        case .finishing, .transcribing: note("Transcribing your answer…")
        case .checking: note("Checking…")
        default:
            HStack(spacing: 7) {
                note("Press")
                keycap("Space")
                note("to answer out loud")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Look.text(13)).foregroundStyle(Look.heroSecondary)
    }

    private func keycap(_ text: String) -> some View {
        Text(text).font(Look.text(12, .semibold)).foregroundStyle(Look.heroText)
            .padding(.horizontal, 9).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Look.heroRing, lineWidth: 1))
    }

    private var typedAnswer: some View {
        HStack(spacing: 10) {
            TextField("Type your answer", text: $draft).textFieldStyle(.plain).font(Look.text(16))
                .foregroundStyle(Look.heroText).padding(.horizontal, 16).frame(height: 44)
                .background(Look.stageTrack, in: Capsule())
                .onSubmit { session.submitTyped(draft) }
                .onChange(of: draft) { value in if value.count > 2_000 { draft = String(value.prefix(2_000)) } }
                .accessibilityLabel("Your answer")
            Button("Check") { session.submitTyped(draft) }
                .buttonStyle(LookButtonStyle(kind: .lime, height: 44))
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.top, 14)
    }

    // MARK: Result

    private func result(_ check: PracticeCheck, _ item: PracticeItem) -> some View {
        VStack(spacing: 10) {
            LookOverline(item.label, color: Look.lime)
            Text(item.prompt).font(Look.display(26, weight: 600)).foregroundStyle(Look.heroFaint)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    switch check.outcome {
                    case .right:
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Look.onPill)
                            .frame(width: 18, height: 18).background(Look.pill, in: Circle())
                    case .almost: Circle().strokeBorder(Look.ink, lineWidth: 2).frame(width: 18, height: 18)
                    case .unclear:
                        Image(systemName: "questionmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Look.secondary)
                            .frame(width: 18, height: 18)
                    }
                    Text(check.outcome == .right ? "Right" : check.outcome == .almost ? "Almost" : "Not sure I caught that")
                        .font(Look.display(18)).foregroundStyle(Look.ink)
                }
                if check.outcome == .almost, let better = check.better {
                    let pair = FeedbackPairText(said: session.answer, better: better)
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
                        GridRow {
                            LookOverline("You said")
                            Text(pair.said()).font(Look.text(18))
                        }
                        GridRow {
                            LookOverline("Better")
                            Text(pair.better(size: 18))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(session.answer).font(Look.text(18, .medium))
                        .foregroundStyle(check.outcome == .right ? Look.ink : Look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(check.why).font(Look.text(13)).lineSpacing(2).foregroundStyle(Look.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 26).padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lookCard(radius: 24)
            .textSelection(.enabled)
            .padding(.top, 14)
        }
        .padding(.horizontal, 44)
    }

    // MARK: Finished

    private var finished: some View {
        VStack(spacing: 18) {
            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(session.rightFirstTry)").font(Look.display(112)).foregroundStyle(Look.heroText)
                        Text("/\(session.items.count)").font(Look.display(44)).foregroundStyle(Look.heroFaint)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(session.rightFirstTry) of \(session.items.count) right first try")
                    Text("Right first try").font(Look.text(13, .bold)).foregroundStyle(Look.onLime)
                        .padding(.horizontal, 12).padding(.vertical, 5).background(Look.lime, in: Capsule())
                }
                .frame(width: 190, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(session.items.enumerated()), id: \.offset) { position, item in
                        if position > 0 { Rectangle().fill(Look.stageTrack).frame(height: 1) }
                        finishedRow(item, session.marks.indices.contains(position) ? session.marks[position] : nil)
                    }
                }
            }
            if !strip.isEmpty {
                HStack(spacing: 12) {
                    Text("In your dictations").font(Look.text(12)).foregroundStyle(Look.heroSecondary)
                    DotStrip(values: strip, size: 10, onHero: true)
                    Spacer(minLength: 8)
                    (Text("\(streak) clean in a row.").fontWeight(.bold).foregroundColor(Look.heroText)
                     + Text(" \(CoachDocument.goal) and you move on.").foregroundColor(Look.heroSecondary))
                        .font(Look.text(12))
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                .background(Look.stageCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .padding(.horizontal, 32)
    }

    private func finishedRow(_ item: PracticeItem, _ mark: PracticeSession.Mark?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            switch mark {
            case .first:
                Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Look.onLime)
                    .frame(width: 20, height: 20).background(Look.lime, in: Circle())
            case .later: Circle().strokeBorder(Look.heroSecondary, lineWidth: 2).frame(width: 20, height: 20)
            case .missed: Circle().strokeBorder(Look.heroWrong, lineWidth: 2).frame(width: 20, height: 20)
            case .skipped, nil:
                Image(systemName: "minus").font(.system(size: 10, weight: .heavy)).foregroundStyle(Look.heroRing)
                    .frame(width: 20, height: 20)
            }
            Text(item.answer).font(Look.text(15)).foregroundStyle(Look.heroText).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let label = mark == .later ? "Second try" : mark == .missed ? "Not yet" : mark == .first ? nil : "Skipped" {
                Text(label).font(Look.text(12, .semibold))
                    .foregroundStyle(mark == .missed ? Look.heroWrong : Look.heroSecondary)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    // MARK: Status and footer

    private func status(_ text: String) -> some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.small).colorScheme(.dark)
            note(text)
        }
    }

    private var loadFailure: some View {
        VStack(spacing: 14) {
            Text(session.error ?? "Practice couldn’t be prepared.").font(Look.text(15)).foregroundStyle(Look.heroText)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Try again") { session.load() }.buttonStyle(LookButtonStyle(kind: .lime, height: 44))
        }
        .padding(.horizontal, 56)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            switch session.phase {
            case .finished:
                Spacer()
                Button("One more round") { session.load() }.buttonStyle(LookButtonStyle(kind: .heroOutline, height: 44))
                Button("Back to work") { session.close() }.buttonStyle(LookButtonStyle(kind: .lime, height: 44))
                    .keyboardShortcut(.return, modifiers: [])
            case .result:
                let last = session.index == session.items.count - 1
                Spacer()
                if session.check?.outcome == .right {
                    Button("Try again") { session.tryAgain() }.buttonStyle(LookButtonStyle(kind: .heroOutline, height: 44))
                    Button(last ? "Finish" : "Next") { session.next() }.buttonStyle(LookButtonStyle(kind: .lime, height: 44))
                        .keyboardShortcut(.return, modifiers: [])
                } else {
                    Button(last ? "Finish" : "Next") { session.next() }.buttonStyle(LookButtonStyle(kind: .heroOutline, height: 44))
                    Button { session.tryAgain() } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "mic").font(.system(size: 13, weight: .semibold))
                            Text("Try again")
                        }
                    }
                    .buttonStyle(LookButtonStyle(kind: .lime, height: 44)).keyboardShortcut(.return, modifiers: [])
                }
            default:
                if session.canAnswer {
                    Button("Skip") { session.skip() }.buttonStyle(LookLinkStyle(color: Look.heroSecondary))
                    Spacer()
                    if !showsHint {
                        Button("Show a hint") { showsHint = true }.buttonStyle(LookLinkStyle(color: Look.heroSecondary))
                            .padding(.trailing, 10)
                    }
                    Button(typing ? "Speak instead" : "Type instead") { typing.toggle(); draft = "" }
                        .buttonStyle(LookLinkStyle(color: Look.heroSecondary))
                } else { Spacer() }
            }
        }
        .padding(.horizontal, 24).frame(height: 76)
    }
}

@MainActor
final class PracticeWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var session: PracticeSession?

    func show(_ session: PracticeSession, coach: Coach) {
        self.session = session
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
            window.title = "Practice"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            // The stage has its own close button; the window stays movable by its background.
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = true
            }
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(srgbRed: 0.059, green: 0.059, blue: 0.055, alpha: 1)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.contentView = NSHostingView(rootView: PracticeStage(session: session, coach: coach))
        window?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func hide() { window?.orderOut(nil) }
    func windowWillClose(_ notification: Notification) { session?.close() }
}

/// Feeds the habit's record in real dictations into the session's last screen.
private struct PracticeStage: View {
    @ObservedObject var session: PracticeSession
    @ObservedObject var coach: Coach

    var body: some View {
        let id = session.habit?.id ?? ""
        PracticeSessionView(session: session, strip: coach.document.strip(for: id), streak: coach.document.streak(for: id))
            .ignoresSafeArea()
    }
}
