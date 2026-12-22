import OCRKit
import CoreGraphics
import Foundation
import MonarchCore
import ShotKit

/// Selecting recognized text in place: reading order, carets, words, rows and highlights.
struct SelectableTextTests {
    /// A word at `x`...`x + w` on a row whose top is `top` (top-down input, Vision output), in a 100 × 100 picture.
    private func word(_ t: String, _ x: Double, top: Double, w: Double, h: Double = 0.1) -> RecognizedWord {
        RecognizedWord(text: t, x: x, y: 1 - top - h, width: w, height: h)
    }
    private let size = CGSize(width: 100, height: 100)

    private var twoRows: SelectableText {
        SelectableText(pieces: [[word("world", 0.6, top: 0.3, w: 0.25)],                                  // second row
                                [word("hello", 0.1, top: 0.1, w: 0.25), word("there", 0.4, top: 0.1, w: 0.25)]],
                       size: size)
    }

    func testReadingOrderAndAllText() {
        let t = twoRows
        expect(t.text(in: t.all) == "hello there\nworld")
        expect(t.rows.count == 2)
        expect(t.wordRects.count == 3)
    }

    func testCaretAndRanges() {
        let t = twoRows
        expect(t.caret(at: CGPoint(x: 0, y: 15)) == 0)                     // left of the row: its start
        expect(t.caret(at: CGPoint(x: 99, y: 15)) == 11)                   // right of it: its end
        expect(t.caret(at: CGPoint(x: 13, y: 15)) == 1)                    // the right half of "h"
        let from = t.caret(at: CGPoint(x: 41, y: 15)), to = t.caret(at: CGPoint(x: 99, y: 35))
        expect(t.text(in: from..<to) == "there\nworld")
        expect(t.text(in: t.word(at: CGPoint(x: 50, y: 15))) == "there")
        expect(t.text(in: t.line(at: CGPoint(x: 70, y: 38))) == "world")
        expect(t.caret(at: CGPoint(x: 70, y: 95)) == t.caret(at: CGPoint(x: 70, y: 35)))   // below everything: the last row
    }

    func testHighlightOnePerRow() {
        let t = twoRows
        let h = t.highlight(t.all)
        expect(h.count == 2)
        expect(abs(h[0].minX - 10) < 0.01 && abs(h[0].maxX - 65) < 0.01)
        expect(t.highlight(3..<3).isEmpty)
        expect(t.isText(at: CGPoint(x: 20, y: 15)) && !t.isText(at: CGPoint(x: 20, y: 60)))
    }

    func testEmptyPieces() {
        let t = SelectableText(pieces: [[word("  ", 0.1, top: 0.1, w: 0.2)], []], size: size)
        expect(t.isEmpty && t.caret(at: .zero) == 0 && t.text(in: 0..<5) == "")
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SelectableTextTests: Suite {
    static var tests: [Test<SelectableTextTests>] { [
        ("testReadingOrderAndAllText", SelectableTextTests.testReadingOrderAndAllText),
        ("testCaretAndRanges", SelectableTextTests.testCaretAndRanges),
        ("testHighlightOnePerRow", SelectableTextTests.testHighlightOnePerRow),
        ("testEmptyPieces", SelectableTextTests.testEmptyPieces),
    ] }
}
