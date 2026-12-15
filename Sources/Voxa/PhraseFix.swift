import CoreGraphics
import Foundation

/// What changes between what was said and the better wording, word by word.
/// A word that only changes place keeps its identity, so it can be seen moving there.
struct PhraseDiff: Equatable {
    /// One edit: the words that go and the words that take their place. Either side can be empty.
    struct Change: Equatable {
        var said: Range<Int>
        var better: Range<Int>
    }

    let said: [String]
    let better: [String]
    /// Left to right, never overlapping.
    let changes: [Change]
    /// For each better word, the said word it was before, when there is one.
    let origin: [Int?]

    /// More separate edits than this in one phrase is a rewrite, shown as a single change.
    static let changeLimit = 3
    /// A word that moved further than this is easier to follow as one word gone and one added.
    private static let reach = 3

    init(said: String, better: String) {
        var before = Self.words(said), after = Self.words(better)
        Self.trim(&before, &after)
        let old = before.map(Self.key), new = after.map(Self.key)
        let matches = Self.alignment(old, new)

        var changes: [Change] = []
        var i = 0, j = 0
        for match in matches + [(old.count, new.count)] {
            if match.0 > i || match.1 > j { changes.append(Change(said: i..<match.0, better: j..<match.1)) }
            i = match.0 + 1; j = match.1 + 1
        }
        changes = Self.joinMoves(changes, old, new)
        if changes.count > Self.changeLimit, let first = changes.first, let last = changes.last {
            changes = [Change(said: first.said.lowerBound..<last.said.upperBound,
                              better: first.better.lowerBound..<last.better.upperBound)]
        }

        var origin = [Int?](repeating: nil, count: new.count)
        var taken = Set<Int>()
        for match in matches { origin[match.1] = match.0; taken.insert(match.0) }
        for change in changes {
            for index in change.better where origin[index] == nil {
                guard let source = change.said.first(where: { !taken.contains($0) && old[$0] == new[index] }) else { continue }
                origin[index] = source; taken.insert(source)
            }
        }
        self.said = before; self.better = after; self.changes = changes; self.origin = origin
    }

    static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Case, apostrophes and punctuation never count as a spoken change.
    private static func key(_ word: String) -> String {
        let spoken = EnglishText.spokenWords(word).joined(separator: " ")
        return spoken.isEmpty ? word : spoken
    }

    /// Punctuation the excerpt happened to start or end with is noise at this size.
    private static func trim(_ before: inout [String], _ after: inout [String]) {
        let marks = CharacterSet(charactersIn: ".,;:…")
        if let last = before.popLast() { before.append(last.trimmingCharacters(in: marks)) }
        if let last = after.popLast() { after.append(last.trimmingCharacters(in: marks)) }
        before.removeAll(where: \.isEmpty); after.removeAll(where: \.isEmpty)
    }

    /// The longest run of words both sides share, in order.
    private static func alignment(_ old: [String], _ new: [String]) -> [(Int, Int)] {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        var length = [[Int]](repeating: [Int](repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in old.indices.reversed() {
            for j in new.indices.reversed() {
                length[i][j] = old[i] == new[j] ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = [], i = 0, j = 0
        while i < old.count, j < new.count {
            if old[i] == new[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if length[i + 1][j] >= length[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }

    /// "we can" to "can we" reads as one swap, not as a word removed here and added there, and
    /// "that we receive" to "we get" as one new ending, not as a word dropped and another changed.
    private static func joinMoves(_ changes: [Change], _ old: [String], _ new: [String]) -> [Change] {
        var joined: [Change] = []
        for change in changes {
            if let last = joined.last, change.said.lowerBound - last.said.upperBound <= reach {
                let gone = Set(old[last.said]), added = Set(new[last.better])
                let moved = !gone.isDisjoint(with: new[change.better]) || !added.isDisjoint(with: old[change.said])
                let dropped = last.better.isEmpty || change.better.isEmpty
                if moved || dropped && change.said.lowerBound - last.said.upperBound <= 1 {
                    joined[joined.count - 1] = Change(said: last.said.lowerBound..<change.said.upperBound,
                                                      better: last.better.lowerBound..<change.better.upperBound)
                    continue
                }
            }
            joined.append(change)
        }
        return joined
    }
}

/// Where every word of one fix sits before, during and after it is put right.
///
/// The big line always ends as the sentence to say. What was said ends small, right above the
/// words it was replaced by. Pure geometry, so the window can be sized before anything is drawn.
struct PhraseLayout: Equatable {
    /// Baselines are implied: `y` is the top of a word's line.
    struct Spot: Equatable { var x: CGFloat; var y: CGFloat }

    /// A word of the better wording. `from` is where the same word was said, if it was.
    struct Word: Equatable {
        let text: String
        let width: CGFloat
        let from: Spot?
        let to: Spot
        let changed: Bool
        let change: Int?
    }
    /// A word that was said inside a change. It ends small, as part of the note above.
    struct Ghost: Equatable {
        let text: String
        let width: CGFloat
        let from: Spot
        let to: Spot
        /// The word lives on in the better wording, so only a copy of it leaves.
        let survives: Bool
        let change: Int
    }
    /// The highlighter behind the new words, one per line they cover.
    struct Mark: Equatable {
        let rect: CGRect
        /// Indices of the better words it covers.
        let words: Range<Int>
        let change: Int
    }
    /// The small line above a change: the words said there, or "missing" when nothing was.
    struct Note: Equatable {
        let text: String
        let origin: Spot
        let width: CGFloat
        let struck: Bool
        let change: Int
    }
    let words: [Word]
    let ghosts: [Ghost]
    let marks: [Mark]
    let notes: [Note]
    let size: CGSize
    let textSize: CGFloat
    let lineHeight: CGFloat

    static let noteSize: CGFloat = 14
    static let noteHeight: CGFloat = 19
    static let missing = "missing"
    /// How far the highlighter reaches past its words.
    static let markInset: CGFloat = 5

    /// `measure` returns the width of a string at a type size, in the weight that will be drawn.
    init(_ diff: PhraseDiff, textSize: CGFloat, width: CGFloat, measure: (String, CGFloat) -> CGFloat) {
        let space = measure(" ", textSize), noteSpace = measure(" ", Self.noteSize)
        let lineHeight = (textSize * 1.3).rounded(.up)
        self.textSize = textSize; self.lineHeight = lineHeight

        func wrap(_ words: [String], extra: (Int) -> CGFloat) -> (places: [(x: CGFloat, row: Int)], widths: [CGFloat], rows: Int) {
            var places: [(x: CGFloat, row: Int)] = [], widths: [CGFloat] = [], x: CGFloat = 0, row = 0
            for (index, word) in words.enumerated() {
                let size = measure(word, textSize)
                let lead = extra(index)
                if x > 0, x + lead + size > width { x = 0; row += 1 } else if x > 0 { x += lead }
                places.append((x, row)); widths.append(size)
                x += size + space
            }
            return (places, widths, words.isEmpty ? 0 : row + 1)
        }
        let wrappedBefore = wrap(diff.said) { _ in 0 }
        // The highlighter needs a little air where it starts and ends.
        let lit = diff.changes.map { Self.lit($0, count: diff.better.count) }
        let edges = Set(lit.flatMap { [$0.lowerBound, $0.upperBound] })
        let wrappedAfter = wrap(diff.better) { edges.contains($0) ? Self.markInset : 0 }
        // Only lines with a note above them need room for one.
        let noted = Set(lit.map { $0.isEmpty ? 0 : wrappedAfter.places[$0.lowerBound].row })
        var tops: [CGFloat] = [], bottom: CGFloat = 0
        for row in 0..<max(wrappedBefore.rows, wrappedAfter.rows, 1) {
            let top = bottom + (noted.contains(row) ? Self.noteHeight + (row > 0 ? 2 : 0) : row > 0 ? 4 : 0)
            tops.append(top); bottom = top + lineHeight
        }
        size = CGSize(width: width, height: bottom)
        let before = (spots: wrappedBefore.places.map { Spot(x: $0.x, y: tops[$0.row]) }, widths: wrappedBefore.widths)
        let after = (spots: wrappedAfter.places.map { Spot(x: $0.x, y: tops[$0.row]) }, widths: wrappedAfter.widths)

        func change(ofBetter index: Int) -> Int? { diff.changes.firstIndex { $0.better.contains(index) } }
        words = diff.better.indices.map { index in
            let owner = change(ofBetter: index)
            return Word(text: diff.better[index], width: after.widths[index], from: diff.origin[index].map { before.spots[$0] },
                        to: after.spots[index], changed: owner != nil, change: owner)
        }

        var marks: [Mark] = [], notes: [Note] = [], ghosts: [Ghost] = []
        let survivors = Set(diff.origin.compactMap { $0 })
        for (number, change) in diff.changes.enumerated() {
            let run = lit[number]
            var first: CGRect?
            var start = run.lowerBound
            for index in run where index + 1 == run.upperBound || after.spots[index + 1].y != after.spots[index].y {
                let left = after.spots[start].x, right = after.spots[index].x + after.widths[index]
                let rect = CGRect(x: left - Self.markInset, y: after.spots[index].y,
                                  width: right - left + 2 * Self.markInset, height: lineHeight)
                marks.append(Mark(rect: rect, words: start..<index + 1, change: number))
                first = first ?? rect
                start = index + 1
            }
            let home = first ?? CGRect(x: 0, y: Self.noteHeight, width: 0, height: lineHeight)
            let text = change.said.isEmpty ? Self.missing : diff.said[change.said].joined(separator: " ")
            let noteWidth = measure(text, Self.noteSize)
            let y = home.minY - Self.noteHeight
            // Centred over the change, inside the window, and clear of the note before it.
            let centred = max(0, min(home.midX - noteWidth / 2, width - noteWidth))
            let taken = notes.last { $0.origin.y == y }.map { $0.origin.x + $0.width + 12 } ?? 0
            let origin = Spot(x: max(centred, taken), y: y)
            notes.append(Note(text: text, origin: origin, width: noteWidth, struck: !change.said.isEmpty, change: number))
            var x = origin.x
            for index in change.said {
                ghosts.append(Ghost(text: diff.said[index], width: before.widths[index], from: before.spots[index],
                                    to: Spot(x: x, y: y), survives: survivors.contains(index), change: number))
                x += measure(diff.said[index], Self.noteSize) + noteSpace
            }
        }
        self.marks = marks; self.notes = notes; self.ghosts = ghosts
    }

    /// The words under the highlighter. When a word was only dropped, its two neighbours light up:
    /// together they are what to say instead.
    private static func lit(_ change: PhraseDiff.Change, count: Int) -> Range<Int> {
        guard change.better.isEmpty else { return change.better }
        return max(0, change.better.lowerBound - 1)..<min(count, change.better.upperBound + 1)
    }

    /// The largest size at which every phrase stays on one line, so a review reads as one set.
    static func textSize(for diffs: [PhraseDiff], width: CGFloat, sizes: [CGFloat] = [30, 27, 24, 22],
                         measure: (String, CGFloat) -> CGFloat) -> CGFloat {
        sizes.first { size in
            diffs.allSatisfy { max(measure($0.said.joined(separator: " "), size),
                                   measure($0.better.joined(separator: " "), size) + 4 * markInset) <= width }
        } ?? sizes.last ?? 22
    }
}

/// When each part of a fix happens, in seconds from the moment the phrase is on screen.
struct PhraseTiming: Equatable {
    /// The phrase as it was said, long enough to recognise it.
    static let read = 0.2
    static let blame = 0.12
    static let move = 0.28
    static let mark = 0.16
    /// The next phrase starts while this one settles.
    static let stride = 0.26
    static let total = read + blame + move + mark

    /// 0 to 1: the phrase gets its turn, the wrong words turn red, the words move, and the
    /// highlighter runs under them.
    let arrived: Double
    let blamed: Double
    let moved: Double
    let marked: Double

    static let start = PhraseTiming(arrived: 0, blamed: 0, moved: 0, marked: 0)
    static let done = PhraseTiming(arrived: 1, blamed: 1, moved: 1, marked: 1)

    private init(arrived: Double, blamed: Double, moved: Double, marked: Double) {
        self.arrived = arrived; self.blamed = blamed; self.moved = moved; self.marked = marked
    }

    init(at time: Double) {
        func part(_ start: Double, _ length: Double) -> Double { min(1, max(0, (time - start) / length)) }
        arrived = Self.easeOut(part(0, 0.14))
        blamed = Self.easeOut(part(Self.read, Self.blame))
        moved = Self.spring(part(Self.read + Self.blame, Self.move))
        marked = Self.easeOut(part(Self.read + Self.blame + Self.move * 0.7, Self.mark))
    }

    static func easeOut(_ value: Double) -> Double { 1 - pow(1 - value, 3) }

    /// Quick, then soft, and lands exactly. The overshoot is too small to close a word gap.
    static func spring(_ value: Double) -> Double {
        guard value > 0 else { return 0 }
        guard value < 1 else { return 1 }
        let settle = 1 - exp(-6.5 * value) * cos(value * 5)
        // Blend into the exact end so nothing jumps on the last frame.
        let end = value * value * value * value
        return settle * (1 - end) + end
    }
}
