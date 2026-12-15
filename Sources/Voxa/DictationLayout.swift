import CoreGraphics
import Foundation

/// The shapes the dictation window takes, and the space each one needs. The controller sizes the
/// native window from this, and the view draws to it, so the two cannot disagree.
enum DictationLayout: Equatable {
    /// The full window, with room for this many lines of live words.
    case window(lines: Int)
    /// The small pill, and the same pill under the pointer with its controls.
    case small, smallControls
    /// English feedback is on its way.
    case reviewing
    /// A dictation without mistakes, as wide as its message.
    case clean(width: CGFloat)
    /// The mistakes, as tall as they need.
    case review(height: CGFloat)
    case done

    static let width: CGFloat = 440
    static let lineHeight: CGFloat = 26
    static let visibleLines = 2...4
    static let textWidth: CGFloat = 372
    /// The bars that follow the last word always fit on its line.
    static let cursorWidth: CGFloat = 22
    static let topPadding: CGFloat = 18
    static let footerGap: CGFloat = 14
    static let footerHeight: CGFloat = 40
    static let inset: CGFloat = 6
    static let pillHeight: CGFloat = 44
    /// Clear space around the shape where its shadow is drawn.
    static let margin: CGFloat = 16

    /// nil when the window is hidden. A review keeps the waiting pill until its height is known,
    /// so the pill is what grows into it.
    static func resolve(_ presentation: IslandPresentation, minimized: Bool, hovering: Bool, lines: Int,
                        cleanWidth: CGFloat = 0, reviewHeight: CGFloat? = nil) -> Self? {
        switch presentation {
        case .hidden: return nil
        case .feedback: return reviewHeight.map { .review(height: $0) } ?? .reviewing
        case .clean: return .clean(width: cleanWidth)
        case .recording where minimized: return hovering ? .smallControls : .small
        case .processing where minimized: return .small
        case .recording, .processing:
            return .window(lines: min(max(lines, visibleLines.lowerBound), visibleLines.upperBound))
        case .reviewing: return .reviewing
        case .completion: return .done
        }
    }

    var size: CGSize {
        switch self {
        case .window(let lines):
            return CGSize(width: Self.width, height: Self.topPadding + CGFloat(lines) * Self.lineHeight
                + Self.footerGap + Self.footerHeight + Self.inset)
        case .small: return CGSize(width: 124, height: Self.pillHeight)
        case .smallControls: return CGSize(width: 204, height: Self.pillHeight)
        case .reviewing: return CGSize(width: 136, height: Self.pillHeight)
        case .clean(let width): return CGSize(width: min(max(width, Self.pillHeight), Self.width), height: Self.pillHeight)
        case .review(let height): return CGSize(width: Self.width, height: height)
        case .done: return CGSize(width: Self.pillHeight, height: Self.pillHeight)
        }
    }

    /// The native window, including the margin around the shape.
    var windowSize: CGSize {
        CGSize(width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
    }

    var isReview: Bool { if case .review = self { return true } else { return false } }

    var cornerRadius: CGFloat {
        switch self {
        case .window, .review: return 25
        case .small, .smallControls, .reviewing, .clean, .done: return Self.pillHeight / 2
        }
    }
}

/// Live words broken into lines. Words are only ever added, so a finished line never moves.
struct LiveLine: Equatable, Identifiable {
    struct Word: Equatable, Identifiable {
        let id: Int
        var text: String
        /// Part of a longer run written without spaces.
        var broken = false
    }
    let id: Int
    var words: [Word]

    static func wrap(_ text: String, width: CGFloat, space: CGFloat, measure: (String) -> CGFloat) -> [LiveLine] {
        var lines: [LiveLine] = []
        var used: CGFloat = 0
        var count = 0
        func place(_ word: String, _ size: CGFloat, broken: Bool = false) {
            let word = LiveLine.Word(id: count, text: word, broken: broken)
            if let last = lines.indices.last, used + space + size <= width {
                lines[last].words.append(word)
                used += space + size
            } else {
                lines.append(.init(id: lines.count, words: [word]))
                used = size
            }
            count += 1
        }
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            let size = measure(word)
            guard size > width else { place(word, size); continue }
            // Languages written without spaces, and long links, break wherever the line ends.
            var piece = "", pieceSize: CGFloat = 0
            for character in word {
                let next = measure(piece + String(character))
                if next > width, !piece.isEmpty {
                    place(piece, pieceSize, broken: true)
                    piece = String(character); pieceSize = measure(piece)
                } else { piece.append(character); pieceSize = next }
            }
            if !piece.isEmpty { place(piece, pieceSize, broken: true) }
        }
        return lines
    }
}
