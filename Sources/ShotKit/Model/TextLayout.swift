import Foundation
import MonarchKit

/// One piece of recognized text (Vision's observation, usually a line) with where it sits in the
/// picture, Vision style: a box in 0...1 with its origin at the bottom-left. `words` place each
/// word, for selecting text in place; empty when unknown.
public struct RecognizedItem: Sendable, Equatable, Codable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public var words: [RecognizedWord]
    public init(text: String, x: Double, y: Double, width: Double, height: Double, words: [RecognizedWord] = []) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height; self.words = words
    }

    /// The words, or the whole piece as one word when they aren't known.
    public var placedWords: [RecognizedWord] {
        words.isEmpty ? [RecognizedWord(text: text, x: x, y: y, width: width, height: height)] : words
    }
}

/// One recognized word, placed like `RecognizedItem`.
public struct RecognizedWord: Sendable, Equatable, Codable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// Turns recognized pieces into text in reading order: pieces on the same row become one line,
/// rows go top to bottom, big vertical gaps become blank lines, and a line's left offset and
/// the gaps between its pieces become spaces, so columns and indentation survive roughly.
public enum TextLayout {
    public struct Result: Sendable, Equatable {
        public var text: String
        /// Lines that have text (blank separators not counted).
        public var lineCount: Int
    }

    /// Fewer letters than this around a barcode count as "no other text".
    public static let littleText = 12

    /// True when a barcode payload should be copied instead of the text: there is a payload and
    /// next to no other text (a QR code on a poster full of words is more likely the words).
    public static func shouldUsePayload(textCharacters: Int, payloads: Int) -> Bool {
        payloads > 0 && textCharacters < littleText
    }

    public static func compose(_ items: [RecognizedItem]) -> String { layout(items).text }

    public static func layout(_ items: [RecognizedItem]) -> Result {
        struct Piece { var text: String; var minX: Double, maxX: Double, top: Double, bottom: Double }
        struct Row { var pieces: [Piece]; var top: Double; var bottom: Double }

        // Top-down coordinates (y grows downwards) are easier to reason about for reading order.
        let pieces: [Piece] = items.compactMap { item in
            let t = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, item.height > 0 else { return nil }
            return Piece(text: t, minX: item.x, maxX: item.x + max(item.width, 0),
                         top: 1 - (item.y + item.height), bottom: 1 - item.y)
        }
        guard !pieces.isEmpty else { return Result(text: "", lineCount: 0) }

        // Rows: walk the pieces top to bottom; one joins the current row when they overlap
        // vertically by more than half of the smaller height.
        var rows: [Row] = []
        for p in pieces.sorted(by: { ($0.top + $0.bottom) < ($1.top + $1.bottom) }) {
            if var last = rows.last {
                let overlap = min(p.bottom, last.bottom) - max(p.top, last.top)
                let smaller = min(p.bottom - p.top, last.bottom - last.top)
                if overlap > smaller * 0.5 {
                    last.pieces.append(p)
                    last.top = min(last.top, p.top); last.bottom = max(last.bottom, p.bottom)
                    rows[rows.count - 1] = last
                    continue
                }
            }
            rows.append(Row(pieces: [p], top: p.top, bottom: p.bottom))
        }

        // Typical character width, to turn horizontal distances into spaces.
        let charWidths = pieces.map { ($0.maxX - $0.minX) / Double($0.text.count) }.filter { $0 > 0 }.sorted()
        let unit = charWidths.isEmpty ? 0.01 : charWidths[charWidths.count / 2]
        let heights = rows.map { $0.bottom - $0.top }.sorted()
        let typicalHeight = heights[heights.count / 2]
        let leftEdge = pieces.map(\.minX).min() ?? 0

        var out: [String] = []
        var previous: Row?
        var lines = 0
        for row in rows {
            if let prev = previous, row.top - prev.bottom > typicalHeight * 0.6 { out.append("") }
            previous = row
            let sorted = row.pieces.sorted { $0.minX < $1.minX }
            var line = ""
            var prevMax: Double?
            for p in sorted {
                if let pm = prevMax {
                    line += String(repeating: " ", count: min(max(Int(((p.minX - pm) / unit).rounded()), 1), 16))
                }
                line += p.text
                prevMax = max(prevMax ?? p.maxX, p.maxX)
            }
            let indent = Int(((sorted[0].minX - leftEdge) / unit).rounded())
            if indent >= 2 { line = String(repeating: " ", count: min(indent, 24)) + line }
            out.append(line)
            lines += 1
        }
        return Result(text: out.joined(separator: "\n"), lineCount: lines)
    }
}
