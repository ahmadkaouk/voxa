import AppKit
import CoreText
import SwiftUI

/// The coach's look: an off-white ground, one ink card per screen, and a lime highlighter on
/// the words that got better. Shared by the review and the Coach window.
enum Look {
    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        })
    }

    static let ground = dynamic(0xF1F1EE, 0x141413)
    static let card = dynamic(0xFFFFFF, 0x1F1F1D)
    /// A well inside a card.
    static let inset = dynamic(0xF1F1EE, 0x2A2A27)
    static let ink = dynamic(0x0F0F0E, 0xF4F4F1)
    static let secondary = dynamic(0x5C5C57, 0xA8A8A3)
    /// Arrows and hollow dots: shapes, never text.
    static let faint = dynamic(0x8F8F89, 0x6E6E68)
    static let line = dynamic(0xEDEDE8, 0x2E2E2B)
    static let wrong = dynamic(0xC8321F, 0xFF8B7E)

    static let lime = Color(nsColor: rgb(0xD6F74C))
    static let onLime = Color(nsColor: rgb(0x0F0F0E))
    static let onLimeFaint = Color(nsColor: rgb(0x4A5A12))

    /// The hero card stays dark in both appearances; in dark mode it lifts off the ground instead.
    static let hero = dynamic(0x0F0F0E, 0x2A2A27)
    static let heroText = Color.white
    static let heroSecondary = Color(nsColor: rgb(0xA8A8A3))
    static let heroFaint = Color(nsColor: rgb(0x9B9B96))
    static let heroTrack = dynamic(0x2A2A27, 0x3D3D39)
    static let heroControl = dynamic(0x4A4A45, 0x55554F)
    static let heroRing = Color(nsColor: rgb(0x6E6E68))
    static let heroWrong = Color(nsColor: rgb(0xFF8B7E))

    /// The dictation window is a dark stage in both appearances.
    static let stage = Color(nsColor: rgb(0x0F0F0E))
    static let stageTrack = Color(nsColor: rgb(0x2A2A27))
    static let stageCard = Color(nsColor: rgb(0x1C1C1A))
    static let stageKey = Color(nsColor: rgb(0x3D3D39))
    static let recording = Color(nsColor: rgb(0xFF5B4D))

    /// Solid buttons and the focus pill: ink on light, near-white on dark.
    static let solid = dynamic(0x0F0F0E, 0xF4F4F1)
    static let onSolid = dynamic(0xFFFFFF, 0x0F0F0E)
    static let onSolidFaint = dynamic(0xC9C9C4, 0x5C5C57)
    static let pill = dynamic(0x0F0F0E, 0xD6F74C)
    static let onPill = dynamic(0xD6F74C, 0x0F0F0E)

    // MARK: Type

    private static let family = "Inter"
    private static let registered: Bool = {
        var url = Bundle.main.url(forResource: "Inter", withExtension: "ttf", subdirectory: "Fonts")
        #if SWIFT_PACKAGE
        // swift run and SwiftPM tests use the generated resource bundle instead.
        url = url ?? Bundle.module.url(forResource: "Inter", withExtension: "ttf", subdirectory: "Fonts")
        #endif
        guard let url else { return false }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return NSFontManager.shared.availableFontFamilies.contains(family)
    }()

    /// Headlines and big numbers. Falls back to the bold system font when the bundled face is missing.
    static func display(_ size: CGFloat, weight: CGFloat = 700) -> Font {
        guard let font = face(size, weight: weight) else {
            return .system(size: size, weight: weight >= 650 ? .bold : .semibold)
        }
        return Font(font)
    }

    /// The same face for measuring text outside SwiftUI.
    static func measuringFont(_ size: CGFloat, weight: CGFloat) -> NSFont {
        face(size, weight: weight) ?? .systemFont(ofSize: size, weight: weight >= 450 ? .medium : .regular)
    }

    private static func face(_ size: CGFloat, weight: CGFloat) -> NSFont? {
        guard registered else { return nil }
        // Variation axes are addressed by their four-character tags.
        let axes: [NSNumber: NSNumber] = [
            0x7767_6874: NSNumber(value: Double(weight)),                   // wght
            0x6F70_737A: NSNumber(value: Double(min(32, max(14, size)))),   // opsz
        ]
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .variation: axes])
        return NSFont(descriptor: descriptor, size: size)
    }

    /// Body text in the same face, so every word Voxa draws itself shares one voice. Optical size
    /// follows the point size, which keeps small labels open and legible.
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let value: CGFloat
        switch weight {
        case .ultraLight, .thin: value = 200
        case .light: value = 300
        case .medium: value = 500
        case .semibold: value = 600
        case .bold: value = 700
        case .heavy, .black: value = 800
        default: value = 400
        }
        guard registered else { return .system(size: size, weight: weight) }
        return display(size, weight: value)
    }

    static let radius: CGFloat = 28
    static let innerRadius: CGFloat = 22
}

/// The small capitals above a card's content.
struct LookOverline: View {
    let text: String
    var color: Color = Look.secondary

    init(_ text: String, color: Color = Look.secondary) { self.text = text; self.color = color }

    var body: some View {
        Text(text).font(Look.text(11, .semibold)).tracking(1.2).textCase(.uppercase)
            .foregroundStyle(color).lineLimit(1).fixedSize()
    }
}

/// Marks the habit the speaker is working on.
struct FocusPill: View {
    var text = "Your focus"
    var showsIcon = true

    var body: some View {
        HStack(spacing: 5) {
            if showsIcon { Image(systemName: "scope").font(.system(size: 9.5, weight: .bold)) }
            Text(text).font(Look.text(11, .bold))
        }
        .foregroundStyle(Look.onPill)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(Look.pill, in: Capsule())
        .fixedSize()
    }
}

/// A quiet label for a state, such as a trend.
struct LookTag: View {
    let text: String
    var highlighted = false

    var body: some View {
        Text(text).font(Look.text(12, highlighted ? .bold : .semibold))
            .foregroundStyle(highlighted ? Look.onLime : Look.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(highlighted ? Look.lime : Look.inset, in: Capsule())
            .fixedSize()
    }
}

/// The last dictations where a habit could be judged, oldest first: filled is clean, hollow slipped.
struct DotStrip: View {
    let values: [Bool]
    var size: CGFloat = 9
    var onHero = false

    var body: some View {
        HStack(spacing: size * 0.45) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, clean in
                if clean { Circle().fill(onHero ? Look.lime : Look.ink).frame(width: size, height: size) }
                else {
                    Circle().strokeBorder(onHero ? Look.heroRing : Look.faint, lineWidth: 1.5)
                        .frame(width: size, height: size)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clean in \(values.filter { $0 }.count) of the last \(values.count)")
    }
}

/// Clean uses in a row, out of the number that retires a habit. Drawn on the hero card.
struct GoalRing: View {
    let value: Int
    let goal: Int
    var diameter: CGFloat = 168

    var body: some View {
        let fraction = goal > 0 ? min(1, max(0, Double(value) / Double(goal))) : 0
        ZStack {
            Circle().inset(by: 7).stroke(Look.heroTrack, lineWidth: 14)
            Circle().inset(by: 7).trim(from: 0, to: fraction)
                .stroke(Look.lime, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(min(value, goal))").font(Look.display(48)).foregroundStyle(Look.heroText)
                    Text("/\(goal)").font(Look.display(22)).foregroundStyle(Look.heroFaint)
                }
                Text("clean in a row").font(Look.text(12)).foregroundStyle(Look.heroSecondary)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(min(value, goal)) of \(goal) clean in a row")
    }
}

struct LookButtonStyle: ButtonStyle {
    enum Kind { case solid, lime, outline, heroOutline }
    var kind: Kind = .solid
    var height: CGFloat = 40
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Look.text(height >= 44 ? 15 : height >= 38 ? 14 : 13, kind == .lime ? .bold : .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, height >= 44 ? 22 : height >= 38 ? 18 : 14).frame(height: height)
            .background(background, in: Capsule())
            .overlay { if let border { CapsuleRing().fill(border, style: FillStyle(eoFill: true)) } }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
    }

    private var foreground: Color {
        switch kind {
        case .solid: return Look.onSolid
        case .lime: return Look.onLime
        case .outline: return Look.ink
        case .heroOutline: return Look.heroText
        }
    }
    private var background: Color {
        switch kind {
        case .solid: return Look.solid
        case .lime: return Look.lime
        case .outline, .heroOutline: return .clear
        }
    }
    private var border: Color? {
        switch kind {
        case .outline: return Look.ink
        case .heroOutline: return Look.heroRing
        case .solid, .lime: return nil
        }
    }
}

/// A capsule outline drawn as a filled ring, which stays clean where a stroked capsule's ends do not.
struct CapsuleRing: Shape {
    var lineWidth: CGFloat = 1.5

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .circular)
        let inner = rect.insetBy(dx: lineWidth, dy: lineWidth)
        path.addRoundedRect(in: inner, cornerSize: CGSize(width: inner.height / 2, height: inner.height / 2),
                            style: .circular)
        return path
    }
}

/// A plain text button in the secondary colour.
struct LookLinkStyle: ButtonStyle {
    var color: Color = Look.secondary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Look.text(13, .medium)).foregroundStyle(color)
            .opacity(configuration.isPressed ? 0.6 : 1).contentShape(Rectangle())
    }
}

extension View {
    func lookCard(radius: CGFloat = Look.radius, fill: Color = Look.card) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension FeedbackPairText {
    /// What was said: context in grey, the wrong words struck through in red.
    func said(onHero: Bool = false) -> AttributedString {
        said.reduce(into: AttributedString()) { text, run in
            var part = AttributedString(run.text)
            if run.changed {
                let red = onHero ? Look.heroWrong : Look.wrong
                part.foregroundColor = red
                part.strikethroughStyle = Text.LineStyle(pattern: .solid, color: red)
            } else {
                part.foregroundColor = onHero ? Look.heroFaint : Look.secondary
            }
            text += part
        }
    }

    /// The better wording, with the changed words under the highlighter.
    func better(size: CGFloat, weight: Font.Weight = .medium, onHero: Bool = false) -> AttributedString {
        better.reduce(into: AttributedString()) { text, run in
            var part = AttributedString(run.text)
            part.font = Look.text(size, run.changed ? .semibold : weight)
            if run.changed {
                part.foregroundColor = Look.onLime
                part.backgroundColor = Look.lime
            } else {
                part.foregroundColor = onHero ? Look.heroText : Look.ink
            }
            text += part
        }
    }
}
