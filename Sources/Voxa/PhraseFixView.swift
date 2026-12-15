import SwiftUI

private typealias PhraseViewState<Value> = SwiftUI.State<Value>

/// Draws one fix at a moment in time. Everything comes from the layout and the timing, so any
/// frame can be drawn on its own, and the last one stays as the note to read.
struct PhraseFixView: View {
    let layout: PhraseLayout
    var timing = PhraseTiming.done
    /// The better word being read aloud; the others step back.
    var spoken: Int?

    private static let weight: CGFloat = 600
    private static let noteWeight: CGFloat = 600

    static func measure(_ text: String, _ size: CGFloat) -> CGFloat {
        let font = Look.measuringFont(size, weight: size == PhraseLayout.noteSize ? noteWeight : weight)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    var body: some View {
        // The highlighter reaches a little past the words, so the canvas does too.
        let bleed: CGFloat = 8
        Canvas { context, _ in
            context.translateBy(x: bleed, y: bleed)
            draw(in: context)
        }
        .frame(width: layout.size.width + 2 * bleed, height: layout.size.height + 2 * bleed)
        .padding(-bleed)
        .accessibilityHidden(true)
    }

    private func draw(in context: GraphicsContext) {
        let move = CGFloat(timing.moved)
        for (index, word) in layout.words.enumerated() {
            let blamed = word.changed && word.from != nil ? timing.blamed : 0
            draw(index, colour: Self.blend(.white, Look.heroWrong, blamed), in: context)
        }
        for ghost in layout.ghosts { draw(ghost, move: move, in: context) }
        for note in layout.notes where !note.struck {
            text(note.text, size: PhraseLayout.noteSize, weight: Self.noteWeight, colour: Look.heroWrong.opacity(timing.moved),
                 at: CGPoint(x: note.origin.x, y: note.origin.y + PhraseLayout.noteHeight / 2), in: context)
        }
        guard timing.marked > 0 else { return }
        // The highlighter sweeps across, and the words under it turn to ink as it passes.
        for mark in layout.marks {
            var swept = context
            let rect = CGRect(x: mark.rect.minX, y: mark.rect.minY, width: mark.rect.width * timing.marked, height: mark.rect.height)
            let shape = Path(roundedRect: rect, cornerRadius: min(8, rect.width / 2), style: .continuous)
            swept.clip(to: shape)
            swept.fill(Path(rect), with: .color(Look.lime))
            for index in mark.words { draw(index, colour: Look.onLime, in: swept) }
        }
    }

    private func draw(_ index: Int, colour: Color, in context: GraphicsContext) {
        let word = layout.words[index]
        let move = CGFloat(timing.moved)
        let middle = layout.lineHeight / 2
        let opacity = spoken.map { $0 == index ? 1 : 0.4 } ?? 1
        guard let from = word.from else {
            // A new word comes up into the gap that opened for it.
            guard move > 0 else { return }
            let point = CGPoint(x: word.to.x, y: word.to.y + middle + 14 * (1 - move))
            text(word.text, size: layout.textSize, weight: Self.weight, colour: colour.opacity(min(1, Double(move)) * opacity),
                 at: point, in: context)
            return
        }
        // Words that trade places pass each other, one above and one below.
        let distance = word.to.x - from.x
        let lift = word.changed && abs(distance) > 8 ? (distance < 0 ? -0.2 : 0.4) * layout.lineHeight : 0
        let arc = sin(min(1, max(0, move)) * .pi) * lift
        text(word.text, size: layout.textSize, weight: Self.weight, colour: colour.opacity(opacity),
             at: CGPoint(x: from.x + distance * move, y: from.y + (word.to.y - from.y) * move + middle + arc), in: context)
    }

    private func draw(_ ghost: PhraseLayout.Ghost, move: CGFloat, in context: GraphicsContext) {
        // A word that stays in the sentence is only noted above it, once the swap is out of the way.
        let noted = min(1, max(0, (Double(move) - 0.6) / 0.35))
        let opacity = ghost.survives ? noted : 1
        guard opacity > 0 else { return }
        let colour = ghost.survives ? Look.heroWrong : Self.blend(.white, Look.heroWrong, timing.blamed)
        let travel = ghost.survives ? 1 : min(1, move)
        let scale = 1 + (PhraseLayout.noteSize / layout.textSize - 1) * travel
        let start = CGPoint(x: ghost.from.x, y: ghost.from.y + layout.lineHeight / 2)
        let end = CGPoint(x: ghost.to.x, y: ghost.to.y + PhraseLayout.noteHeight / 2)
        var moved = context
        moved.translateBy(x: start.x + (end.x - start.x) * travel, y: start.y + (end.y - start.y) * travel)
        if travel < 1 {
            moved.scaleBy(x: scale, y: scale)
            text(ghost.text, size: layout.textSize, weight: Self.weight, colour: colour.opacity(opacity), at: .zero, in: moved)
        } else {
            // Set at its own size once it lands, which keeps small letters open.
            text(ghost.text, size: PhraseLayout.noteSize, weight: Self.noteWeight, colour: colour.opacity(opacity), at: .zero, in: moved)
        }
        let struck = ghost.survives ? noted : timing.blamed
        guard struck > 0 else { return }
        let width = travel < 1 ? ghost.width : Self.measure(ghost.text, PhraseLayout.noteSize)
        let reach: CGFloat = travel < 1 ? 4 / scale : 2
        let thickness = travel < 1 ? max(1.5, 2.6 * scale) / scale : 1.5
        moved.fill(Path(CGRect(x: -reach, y: (travel < 1 ? layout.textSize : PhraseLayout.noteSize) * 0.04 - thickness / 2,
                               width: (width + 2 * reach) * min(1, struck), height: thickness)),
                   with: .color(Look.heroWrong.opacity(opacity)))
    }

    private func text(_ string: String, size: CGFloat, weight: CGFloat, colour: Color, at point: CGPoint, in context: GraphicsContext) {
        context.draw(Text(string).font(Look.display(size, weight: weight)).foregroundColor(colour), at: point, anchor: .leading)
    }

    private static func blend(_ from: Color, _ to: Color, _ amount: Double) -> Color {
        guard amount > 0 else { return from }
        guard amount < 1, let a = NSColor(from).usingColorSpace(.sRGB), let b = NSColor(to).usingColorSpace(.sRGB) else { return to }
        return Color(nsColor: a.blended(withFraction: amount, of: b) ?? b)
    }
}
