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

    /// nil when the window is hidden or shows a review, which has its own size.
    static func resolve(_ presentation: IslandPresentation, minimized: Bool, hovering: Bool, lines: Int) -> Self? {
        switch presentation {
        case .hidden, .feedback: return nil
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
        case .done: return CGSize(width: Self.pillHeight, height: Self.pillHeight)
        }
    }

    /// The native window, including the margin around the shape.
    var windowSize: CGSize {
        CGSize(width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
    }

    var cornerRadius: CGFloat {
        if case .window = self { return 25 }
        return Self.pillHeight / 2
    }
}

/// Live words broken into lines. A finished line moves only when a fix changes its length.
struct LiveLine: Equatable, Identifiable {
    struct Word: Equatable, Identifiable {
        /// Stays the same while the words around it change.
        let id: Int
        /// Its place among all words.
        var index: Int
        var text: String
        /// Part of a longer run written without spaces.
        var broken = false
        /// Just fixed, and marked for a moment.
        var marked = false
    }
    let id: Int
    var words: [Word]

    /// The words to draw: each sentence as heard, or with its mistakes fixed.
    static func words(_ live: LiveWords, marked: Set<Int> = []) -> [Word] {
        var words: [Word] = []
        for (position, sentence) in SpokenSentence.split(live.text).enumerated() {
            for word in sentence.words(fixed: live.fixes[position]) {
                words.append(Word(id: position * 1_000_000 + word.id * 100, index: 0, text: word.text,
                                  broken: position > 0 && sentence.lead.isEmpty,
                                  marked: word.changed && marked.contains(position)))
            }
        }
        return words
    }

    static func wrap(_ words: [Word], width: CGFloat, space: CGFloat, measure: (String) -> CGFloat) -> [LiveLine] {
        var lines: [LiveLine] = []
        var used: CGFloat = 0
        var count = 0
        func place(_ text: String, of word: Word, _ size: CGFloat, piece: Int? = nil) {
            let word = Word(id: word.id + (piece ?? 0), index: count, text: text, broken: word.broken || piece != nil, marked: word.marked)
            if let last = lines.indices.last, used + space + size <= width {
                lines[last].words.append(word)
                used += space + size
            } else {
                lines.append(.init(id: lines.count, words: [word]))
                used = size
            }
            count += 1
        }
        for word in words {
            let size = measure(word.text)
            guard size > width else { place(word.text, of: word, size); continue }
            // Languages written without spaces, and long links, break wherever the line ends.
            var piece = "", pieceSize: CGFloat = 0, pieces = 0
            for character in word.text {
                let next = measure(piece + String(character))
                if next > width, !piece.isEmpty {
                    place(piece, of: word, pieceSize, piece: pieces)
                    piece = String(character); pieceSize = measure(piece); pieces += 1
                } else { piece.append(character); pieceSize = next }
            }
            if !piece.isEmpty { place(piece, of: word, pieceSize, piece: pieces) }
        }
        return lines
    }
}
