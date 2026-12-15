import AppKit
import SwiftUI

private typealias CoachViewState<Value> = SwiftUI.State<Value>

enum CoachTab: String, CaseIterable, Identifiable {
    case today, habits, progress
    var id: Self { self }
    var title: String {
        switch self {
        case .today: return "Today"
        case .habits: return "Habits"
        case .progress: return "Progress"
        }
    }
}

/// Things to talk about for a minute when practising alone.
enum CoachTopics {
    static let all = [
        "Explain how a hash map handles collisions.",
        "Describe a bug you fixed recently and how you found it.",
        "Explain what you are working on this week, and why it matters.",
        "Walk through how you would reverse a linked list.",
        "Describe your ideal working day.",
        "Explain the difference between a process and a thread.",
        "Tell the story of a decision you changed your mind about.",
        "Explain how you would design a URL shortener.",
        "Describe a tool you use every day and what you would improve.",
        "Explain binary search to someone who has never coded.",
        "Ask three questions you would put to a new teammate.",
        "Describe a project you are proud of and your part in it.",
        "Explain when you would choose a queue over a stack.",
        "Give your opinion on remote work, with two reasons.",
        "Explain what happens when you type a web address and press Return.",
        "Describe something you learned this month.",
    ]
}

@MainActor
struct VoxaCoachView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        CoachWindowView(coach: controller.feedback.coach, canPractise: controller.canOpenPractice,
                        canSpeak: controller.canSpeakFreely,
                        feedbackEnabled: controller.preferences.englishFeedbackEnabled,
                        onPractise: controller.startPractice, onSpeakFreely: { controller.startQuietRecording() })
    }
}

/// The coach's home: one habit to work on today, every habit with its recent record, and
/// whether the speaker is improving.
struct CoachWindowView: View {
    @ObservedObject var coach: Coach
    var canPractise = true
    var canSpeak = true
    var feedbackEnabled = true
    var now = Date()
    var onPractise: (Habit) -> Void = { _ in }
    var onSpeakFreely: () -> Void = {}
    @CoachViewState private var tab: CoachTab
    @CoachViewState private var search = ""
    @CoachViewState private var expanded: String?
    @CoachViewState private var topic: Int
    @CoachViewState private var confirmClear = false

    init(coach: Coach, canPractise: Bool = true, canSpeak: Bool = true, feedbackEnabled: Bool = true, now: Date = Date(),
         onPractise: @escaping (Habit) -> Void = { _ in }, onSpeakFreely: @escaping () -> Void = {},
         initialTab: CoachTab = .today, initialExpanded: String? = nil, initialTopic: Int? = nil) {
        self.coach = coach; self.canPractise = canPractise; self.canSpeak = canSpeak
        self.feedbackEnabled = feedbackEnabled; self.now = now
        self.onPractise = onPractise; self.onSpeakFreely = onSpeakFreely
        _tab = .init(initialValue: initialTab)
        _expanded = .init(initialValue: initialExpanded)
        // A different topic each day, without keeping any state.
        let day = Int(now.timeIntervalSinceReferenceDate / 86_400)
        _topic = .init(initialValue: initialTopic ?? abs(day) % CoachTopics.all.count)
    }

    private var document: CoachDocument { coach.document }
    private var focus: Habit? { document.currentFocus }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let error = coach.error { banner(error) }
                    switch tab {
                    case .today: today
                    case .habits: habits
                    case .progress: progress
                    }
                }
                .frame(maxWidth: 780, alignment: .leading)
                .padding(.horizontal, 44).padding(.top, 4).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Look.ground)
        .font(Look.text(14))
        .frame(minWidth: 720, idealWidth: 860, minHeight: 560, idealHeight: 700, alignment: .topLeading)
        .onChange(of: tab) { _ in expanded = nil }
        .alert("Clear your coach history?", isPresented: $confirmClear) {
            Button("Clear history", role: .destructive) { coach.clear() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes your habits, their examples and your progress from this Mac. It can’t be undone.") }
    }

    // MARK: Top bar

    private var topBar: some View {
        ZStack {
            HStack(spacing: 2) {
                ForEach(CoachTab.allCases) { item in
                    Button { tab = item } label: {
                        Text(item.title).font(Look.text(13, tab == item ? .semibold : .medium))
                            .foregroundStyle(tab == item ? Look.onSolid : Look.secondary)
                            .padding(.horizontal, 18).frame(height: 30)
                            .background(tab == item ? Look.solid : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            .padding(4)
            .background(Look.card, in: Capsule())
            .shadow(color: .black.opacity(0.07), radius: 9, y: 4)
            if tab == .habits {
                HStack {
                    Spacer()
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Look.secondary)
                        TextField("Search examples", text: $search).textFieldStyle(.plain).font(Look.text(13))
                    }
                    .padding(.horizontal, 13).frame(width: 176, height: 34)
                    .background(Look.card, in: Capsule())
                }
                .padding(.trailing, 20)
            }
        }
        .frame(height: 68)
    }

    // MARK: Today

    @ViewBuilder private var today: some View {
        if let focus { focusCard(focus) } else { emptyFocus }
        HStack(alignment: .top, spacing: 16) {
            speakCard.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).lookCard()
            upNextCard.frame(width: 300).frame(maxHeight: .infinity, alignment: .topLeading).lookCard()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func focusCard(_ focus: Habit) -> some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 0) {
                LookOverline("Your focus", color: Look.lime)
                Text(focus.title).font(Look.display(40)).foregroundStyle(Look.heroText)
                    .lineSpacing(-4).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                    .accessibilityAddTraits(.isHeader)
                if let example = focus.examples.first {
                    let pair = FeedbackPairText(said: example.said, better: example.better)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(pair.said(onHero: true)).font(Look.text(16))
                        Text(pair.better(size: 22, weight: .semibold, onHero: true))
                    }
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 22)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("You said: \(example.said). Better: \(example.better)")
                }
                if !focus.rule.isEmpty {
                    Text(focus.rule).font(Look.text(13)).lineSpacing(2).foregroundStyle(Look.heroSecondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                }
                HStack(spacing: 20) {
                    Button { onPractise(focus) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "mic").font(.system(size: 14, weight: .semibold))
                            Text("Practise · 2 min")
                        }
                    }
                    .buttonStyle(LookButtonStyle(kind: .lime, height: 46)).disabled(!canPractise)
                    Button("Change focus") { tab = .habits }
                        .buttonStyle(LookLinkStyle(color: Look.heroSecondary))
                }
                .padding(.top, 26)
            }
            Spacer(minLength: 0)
            GoalRing(value: document.streak(for: focus.id), goal: CoachDocument.goal)
        }
        .padding(.horizontal, 34).padding(.vertical, 32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lookCard(fill: Look.hero)
    }

    private var emptyFocus: some View {
        VStack(alignment: .leading, spacing: 10) {
            LookOverline("Your focus", color: Look.lime)
            Text(coach.ready ? "No habit yet" : "Opening your history…").font(Look.display(40)).foregroundStyle(Look.heroText)
            Text(feedbackEnabled
                 ? "Keep dictating. When the same mistake shows up twice, it appears here as a habit to work on."
                 : "Turn on English feedback in the menu bar. When the same mistake shows up twice, it appears here.")
                .font(Look.text(14)).lineSpacing(3).foregroundStyle(Look.heroSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 34).padding(.vertical, 32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lookCard(fill: Look.hero)
    }

    private var speakCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            LookOverline("Speak freely")
            Text(CoachTopics.all[topic % CoachTopics.all.count]).font(Look.display(21, weight: 600))
                .foregroundStyle(Look.ink).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            Text("One minute. You get a review and nothing is pasted.").font(Look.text(13))
                .foregroundStyle(Look.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            HStack(spacing: 18) {
                Button(action: onSpeakFreely) {
                    HStack(spacing: 8) {
                        Image(systemName: "mic").font(.system(size: 13, weight: .semibold))
                        Text("Start talking")
                    }
                }
                .buttonStyle(LookButtonStyle(kind: .outline)).disabled(!canSpeak)
                .help(canSpeak ? "Starts recording. Press your dictation shortcut to finish." : "Turn on English feedback to use this")
                Button("Another topic") { topic = (topic + 1) % CoachTopics.all.count }.buttonStyle(LookLinkStyle())
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 26).padding(.vertical, 24)
    }

    private var upNextCard: some View {
        let next = Array(document.active.filter { $0.id != focus?.id }.prefix(2))
        return VStack(alignment: .leading, spacing: 0) {
            LookOverline("Up next")
            if next.isEmpty {
                Text("Nothing else yet.").font(Look.text(14)).foregroundStyle(Look.secondary).padding(.top, 12)
            }
            ForEach(Array(next.enumerated()), id: \.element.id) { index, habit in
                if index > 0 { Rectangle().fill(Look.line).frame(height: 1) }
                Button { tab = .habits; expanded = habit.id } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(habit.title).font(Look.text(16, .semibold)).foregroundStyle(Look.ink)
                        Text(record(habit)).font(Look.text(12)).foregroundStyle(Look.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 12)
    }

    private func record(_ habit: Habit) -> String {
        let strip = document.strip(for: habit.id)
        return "Clean in \(strip.filter { $0 }.count) of your last \(strip.count)"
    }

    // MARK: Habits

    private func matches(_ habit: Habit) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return ([habit.title, habit.rule] + habit.examples.flatMap { [$0.said, $0.better] })
            .contains { $0.localizedStandardContains(query) }
    }

    @ViewBuilder private var habits: some View {
        let active = document.active.filter(matches), fixed = document.fixed.filter(matches)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Habits").font(Look.display(34)).foregroundStyle(Look.ink).accessibilityAddTraits(.isHeader)
            Text(active.count + fixed.count == 0 ? "From your dictations"
                 : "\(active.count + fixed.count) found in your dictations")
                .font(Look.text(13)).foregroundStyle(Look.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        if active.isEmpty && fixed.isEmpty {
            Text(search.isEmpty ? "Nothing yet. A mistake becomes a habit here once it has shown up twice."
                                : "No habit matches. Try another word or clear the search.")
                .font(Look.text(14)).foregroundStyle(Look.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(26).lookCard()
        }
        if !active.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    LookOverline("You said").frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 14, height: 1)
                    LookOverline("Better").frame(maxWidth: .infinity, alignment: .leading)
                    LookOverline("Last 10").frame(width: 132, alignment: .trailing)
                }
                .padding(.bottom, 2).accessibilityHidden(true)
                ForEach(Array(active.enumerated()), id: \.element.id) { index, habit in
                    if index > 0 { Rectangle().fill(Look.line).frame(height: 1) }
                    habitRow(habit)
                }
            }
            .padding(.horizontal, 26).padding(.top, 18).padding(.bottom, 8)
            .lookCard()
        }
        if !fixed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                LookOverline("Fixed").padding(.bottom, 2)
                ForEach(Array(fixed.enumerated()), id: \.element.id) { index, habit in
                    if index > 0 { Rectangle().fill(Look.line).frame(height: 1) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Look.onPill)
                            .frame(width: 20, height: 20).background(Look.pill, in: Circle())
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(habit.examples.first?.better ?? habit.title).font(Look.text(15, .medium))
                                .foregroundStyle(Look.ink)
                            Text(habit.title).font(Look.text(12)).foregroundStyle(Look.secondary)
                        }
                        Spacer(minLength: 8)
                        if let date = habit.fixedAt {
                            Text("Fixed \(date.formatted(.dateTime.month(.abbreviated).day()))")
                                .font(Look.text(12)).foregroundStyle(Look.secondary)
                        }
                    }
                    .padding(.vertical, 11)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 6)
            .lookCard()
        }
        if !document.habits.isEmpty || !document.records.isEmpty {
            Button("Clear coach history…") { confirmClear = true }
                .buttonStyle(LookLinkStyle()).padding(.horizontal, 6).disabled(!coach.ready)
        }
    }

    private func habitRow(_ habit: Habit) -> some View {
        let open = expanded == habit.id
        let pair = habit.examples.first.map { FeedbackPairText(said: $0.said, better: $0.better) }
        let strip = document.strip(for: habit.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button { expanded = open ? nil : habit.id } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        if let pair { Text(pair.said()) }
                        HStack(spacing: 8) {
                            Text(habit.title).font(Look.text(12, .semibold)).foregroundStyle(Look.ink)
                            if habit.id == focus?.id { FocusPill(text: "Focus", showsIcon: false) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Look.faint).frame(width: 14)
                    Group { if let pair { Text(pair.better(size: 15)) } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 6) {
                        DotStrip(values: strip)
                        Text("\(strip.filter { $0 }.count) clean").font(Look.text(12)).foregroundStyle(Look.secondary)
                    }
                    .frame(width: 132, alignment: .trailing)
                    // Dots have no baseline of their own; sit them on the sentence's line.
                    .alignmentGuide(.firstTextBaseline) { $0[.top] + 13 }
                }
                .font(Look.text(15)).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 13).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(habit.title)
            .accessibilityHint(open ? "Hides the details" : "Shows the rule, your examples and practice")
            if open { habitDetail(habit).padding(.bottom, 14) }
        }
    }

    private func habitDetail(_ habit: Habit) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !habit.rule.isEmpty {
                Text(habit.rule).font(Look.text(14)).lineSpacing(2).foregroundStyle(Look.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(habit.examples.prefix(3).enumerated()), id: \.offset) { index, example in
                    let pair = FeedbackPairText(said: example.said, better: example.better)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(example.date, format: .dateTime.month(.abbreviated).day())
                            .font(Look.text(12)).foregroundStyle(Look.secondary).frame(width: 52, alignment: .leading)
                        Text(pair.said() + AttributedString("  →  ") + pair.better(size: 13, weight: .regular))
                            .font(Look.text(13)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Look.line).frame(height: 1) } }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 18) {
                Button { onPractise(habit) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mic").font(.system(size: 12, weight: .semibold))
                        Text("Practise this")
                    }
                }
                .buttonStyle(LookButtonStyle(kind: .solid, height: 36)).disabled(!canPractise)
                if habit.id != focus?.id {
                    Button("Make it my focus") { coach.setFocus(habit.id) }.buttonStyle(LookLinkStyle())
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.inset, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .textSelection(.enabled)
    }

    // MARK: Progress

    private static func rate(_ value: Double) -> String { String(format: "%.1f", value) }

    @ViewBuilder private var progress: some View {
        let weeks = document.weeks(8, now: now)
        let rated = weeks.compactMap { week in week.rate.map { (week, $0) } }
        let weekStart = weeks.last?.start ?? now
        HStack(alignment: .bottom, spacing: 34) {
            VStack(alignment: .leading, spacing: 0) {
                LookOverline("Mistakes per 100 words", color: Look.lime)
                Text(rated.last.map { Self.rate($0.1) } ?? "–").font(Look.display(104)).foregroundStyle(Look.heroText)
                    .padding(.top, 2).accessibilityAddTraits(.isHeader)
                if let first = rated.first, let last = rated.last, rated.count > 1, first.1 != last.1 {
                    let down = last.1 < first.1
                    HStack(spacing: 6) {
                        Image(systemName: down ? "arrow.down" : "arrow.up").font(.system(size: 11, weight: .heavy))
                        Text("\(down ? "Down" : "Up") from \(Self.rate(first.1))").font(Look.text(13, .bold))
                    }
                    .foregroundStyle(down ? Look.onLime : Look.heroText)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(down ? Look.lime : Look.heroControl, in: Capsule())
                    .padding(.top, 10)
                    Text("over the last \(rated.count) weeks with enough speech").font(Look.text(12))
                        .foregroundStyle(Look.heroSecondary).padding(.top, 8)
                } else {
                    Text(rated.isEmpty ? "This fills in after a few reviewed dictations."
                                       : "A trend appears after a second week.")
                        .font(Look.text(12)).foregroundStyle(Look.heroSecondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                }
            }
            .frame(width: 236, alignment: .leading)
            bars(weeks)
        }
        .padding(.horizontal, 34).padding(.vertical, 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lookCard(fill: Look.hero)

        HStack(spacing: 16) {
            tile("\(document.minutesSpoken(since: weekStart)) min", "spoken this week")
            let sessions = document.practiceSessions(since: weekStart)
            tile("\(sessions) \(sessions == 1 ? "session" : "sessions")", "of practice this week")
            tile("\(document.fixed.count) \(document.fixed.count == 1 ? "habit" : "habits")", "fixed so far")
        }

        let active = Array(document.active.prefix(6))
        if !active.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    LookOverline("Habit").frame(maxWidth: .infinity, alignment: .leading)
                    LookOverline("Slips per 1,000 words").frame(width: 190, alignment: .leading)
                    LookOverline("Trend").frame(width: 130, alignment: .trailing)
                }
                .padding(.bottom, 2).accessibilityHidden(true)
                ForEach(Array(active.enumerated()), id: \.element.id) { index, habit in
                    let trend = document.trend(for: habit.id, now: now)
                    if index > 0 { Rectangle().fill(Look.line).frame(height: 1) }
                    HStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Text(habit.title).font(Look.text(15, .semibold)).foregroundStyle(Look.ink).lineLimit(1)
                            if habit.id == focus?.id { FocusPill(text: "Focus", showsIcon: false) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 6) {
                            Text(trend.before.map { "\(Int($0.rounded()))" } ?? "–").foregroundStyle(Look.secondary)
                            Image(systemName: "arrow.right").font(.system(size: 10, weight: .medium)).foregroundStyle(Look.faint)
                            Text(trend.now.map { "\(Int($0.rounded()))" } ?? "–").fontWeight(.bold).foregroundStyle(Look.ink)
                        }
                        .font(Look.text(15)).frame(width: 190, alignment: .leading)
                        LookTag(text: trend.trend.label, highlighted: trend.trend.isGood).frame(width: 130, alignment: .trailing)
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 26).padding(.top, 18).padding(.bottom, 8)
            .lookCard()
        }
    }

    private func bars(_ weeks: [CoachWeek]) -> some View {
        let top = max(weeks.compactMap(\.rate).max() ?? 1, 0.1)
        return HStack(alignment: .bottom, spacing: 10) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { index, week in
                let latest = index == weeks.count - 1
                VStack(spacing: 6) {
                    Text(week.rate.map(Self.rate) ?? " ").font(Look.text(11, latest ? .bold : .regular))
                        .foregroundStyle(latest ? Look.lime : Look.heroSecondary)
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(latest ? Look.lime : Look.heroControl)
                        .frame(height: week.rate.map { max(6, 130 * $0 / top) } ?? 6)
                        .opacity(week.rate == nil ? 0.5 : 1)
                    Text(latest ? "Now" : week.start.formatted(.dateTime.month(.abbreviated).day()))
                        .font(Look.text(11, latest ? .bold : .regular))
                        .foregroundStyle(latest ? Look.heroText : Look.heroFaint).lineLimit(1).fixedSize()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mistakes per 100 words by week")
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Look.display(30)).foregroundStyle(Look.ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(Look.text(12)).foregroundStyle(Look.secondary)
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lookCard(radius: Look.innerRadius)
        .accessibilityElement(children: .combine)
    }

    private func banner(_ message: String) -> some View {
        HStack {
            Label(message, systemImage: "exclamationmark.triangle").font(Look.text(13)).foregroundStyle(Look.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Retry") { coach.retry() }.disabled(coach.isSaving)
        }
        .padding(14)
        .background(Color(nsColor: .systemOrange).opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
