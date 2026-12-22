import CoreGraphics

/// One recognized word, Vision style: a box in 0...1 with its origin at the bottom-left.
public struct RecognizedWord: Sendable, Equatable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// Recognized text laid over the picture it came from, for selecting it in place (Live Text
/// style): every character in reading order with a rect in the view's points (top-left origin).
///
/// Rows are built like `TextLayout`'s: pieces that overlap vertically by more than half of the
/// smaller height share a row, rows go top to bottom, pieces left to right. A space sits between
/// words and pieces, a newline after each row. Characters split their word's box evenly.
public struct SelectableText: Sendable {
    public struct Glyph: Sendable, Equatable {
        public var char: Character
        public var rect: CGRect
        public var row: Int
    }

    public private(set) var glyphs: [Glyph] = []
    /// Per row: its glyphs (without the newline after it) and the box around them.
    public private(set) var rows: [(range: Range<Int>, rect: CGRect)] = []
    /// The words' boxes, for drawing where the text is.
    public private(set) var wordRects: [CGRect] = []

    public var isEmpty: Bool { glyphs.isEmpty }
    public var all: Range<Int> { 0..<glyphs.count }

    /// `pieces` are Vision's observations (usually one per line of text), each with its words; a
    /// piece without words counts as one word. `size` is the picture's size in view points.
    public init(pieces: [[RecognizedWord]], size: CGSize) {
        struct Piece { var words: [(String, CGRect)]; var box: CGRect }
        func rect(_ w: RecognizedWord) -> CGRect {
            CGRect(x: w.x * size.width, y: (1 - w.y - w.height) * size.height,
                   width: max(w.width, 0) * size.width, height: max(w.height, 0) * size.height)
        }
        let list: [Piece] = pieces.compactMap { words in
            let kept = words.compactMap { w -> (String, CGRect)? in
                let t = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let r = rect(w)
                return t.isEmpty || r.height <= 0 ? nil : (t, r)
            }
            guard let first = kept.first else { return nil }
            return Piece(words: kept, box: kept.dropFirst().reduce(first.1) { $0.union($1.1) })
        }

        var grouped: [[Piece]] = []
        var spans: [(top: CGFloat, bottom: CGFloat)] = []
        for p in list.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = spans.last {
                let overlap = min(p.box.maxY, last.bottom) - max(p.box.minY, last.top)
                if overlap > min(p.box.height, last.bottom - last.top) * 0.5 {
                    grouped[grouped.count - 1].append(p)
                    spans[spans.count - 1] = (min(last.top, p.box.minY), max(last.bottom, p.box.maxY))
                    continue
                }
            }
            grouped.append([p])
            spans.append((p.box.minY, p.box.maxY))
        }

        for (r, row) in grouped.enumerated() {
            let start = glyphs.count
            let top = spans[r].top, height = spans[r].bottom - spans[r].top
            var lastMax: CGFloat?
            for piece in row.sorted(by: { $0.box.minX < $1.box.minX }) {
                for (text, box) in piece.words.sorted(by: { $0.1.minX < $1.1.minX }) {
                    if let m = lastMax {          // the gap before this word is a space
                        glyphs.append(Glyph(char: " ", rect: CGRect(x: m, y: top, width: max(box.minX - m, 0), height: height), row: r))
                    }
                    wordRects.append(box)
                    let chars = Array(text)
                    let w = box.width / CGFloat(chars.count)
                    for (i, c) in chars.enumerated() {
                        glyphs.append(Glyph(char: c, rect: CGRect(x: box.minX + CGFloat(i) * w, y: top, width: w, height: height), row: r))
                    }
                    lastMax = max(lastMax ?? box.maxX, box.maxX)
                }
            }
            let range = start..<glyphs.count
            let box = glyphs[range].dropFirst().reduce(glyphs[start].rect) { $0.union($1.rect) }
            rows.append((range, box))
            if r < grouped.count - 1 {
                glyphs.append(Glyph(char: "\n", rect: CGRect(x: box.maxX, y: top, width: 0, height: height), row: r))
            }
        }
    }

    // MARK: Hit testing

    /// The row under `p`, or the nearest one above or below it.
    public func row(near p: CGPoint) -> Int? {
        guard !rows.isEmpty else { return nil }
        if let i = rows.firstIndex(where: { p.y >= $0.rect.minY && p.y <= $0.rect.maxY }) { return i }
        return rows.indices.min { distance(p.y, rows[$0].rect) < distance(p.y, rows[$1].rect) }
    }

    private func distance(_ y: CGFloat, _ r: CGRect) -> CGFloat { y < r.minY ? r.minY - y : y - r.maxY }

    /// The caret position (0...glyphs.count) nearest to `p`: before a character when `p` is on
    /// its left half, after it on its right half; a row's start or end beyond its ends.
    public func caret(at p: CGPoint) -> Int {
        guard let r = row(near: p) else { return 0 }
        let range = rows[r].range
        if p.x <= glyphs[range.lowerBound].rect.minX { return range.lowerBound }
        for i in range where p.x < glyphs[i].rect.maxX {
            return p.x > glyphs[i].rect.midX ? i + 1 : i
        }
        return range.upperBound
    }

    /// True when `p` is on recognized text (for the I-beam).
    public func isText(at p: CGPoint) -> Bool {
        wordRects.contains { $0.insetBy(dx: -3, dy: -3).contains(p) }
    }

    /// The word around `p` (a run of non-space characters), or the space under it.
    public func word(at p: CGPoint) -> Range<Int> {
        guard let r = row(near: p) else { return 0..<0 }
        let range = rows[r].range
        guard !range.isEmpty else { return range }
        let i = range.first { p.x < glyphs[$0].rect.maxX } ?? range.upperBound - 1
        let space = glyphs[i].char.isWhitespace
        var lo = i, hi = i + 1
        while lo > range.lowerBound, glyphs[lo - 1].char.isWhitespace == space { lo -= 1 }
        while hi < range.upperBound, glyphs[hi].char.isWhitespace == space { hi += 1 }
        return lo..<hi
    }

    /// The whole row under (or nearest to) `p`.
    public func line(at p: CGPoint) -> Range<Int> {
        guard let r = row(near: p) else { return 0..<0 }
        return rows[r].range
    }

    // MARK: Selection

    public func text(in range: Range<Int>) -> String {
        let r = range.clamped(to: all)
        return String(glyphs[r].map(\.char))
    }

    /// The highlight for `range`: one rect per row it touches.
    public func highlight(_ range: Range<Int>) -> [CGRect] {
        let r = range.clamped(to: all)
        guard !r.isEmpty else { return [] }
        var out: [CGRect] = []
        for row in rows {
            let part = row.range.clamped(to: r)
            guard !part.isEmpty else { continue }
            let a = glyphs[part.lowerBound].rect, b = glyphs[part.upperBound - 1].rect
            out.append(CGRect(x: a.minX, y: row.rect.minY, width: b.maxX - a.minX, height: row.rect.height))
        }
        return out
    }
}
