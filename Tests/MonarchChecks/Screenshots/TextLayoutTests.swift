import OCRKit
import CoreGraphics
import Foundation
import MonarchCore
import ShotKit

/// Text recognition: laying recognized items out as text (reading order, paragraphs, columns).
struct TextLayoutTests {
    private func item(_ t: String, _ x: Double, top: Double, w: Double = 0.3, h: Double = 0.03) -> RecognizedItem {
        RecognizedItem(text: t, x: x, y: 1 - top - h, width: w, height: h)   // top-down input, Vision output
    }

    func testRowsTopToBottom() {
        let items = [item("second", 0.1, top: 0.14), item("first", 0.1, top: 0.10), item("third", 0.1, top: 0.18)]
        expect(TextLayout.compose(items) == "first\nsecond\nthird")
    }

    func testSameRowLeftToRight() {
        let items = [item("world", 0.157, top: 0.10, w: 0.05), item("hello", 0.1, top: 0.101, w: 0.05)]
        expect(TextLayout.compose(items) == "hello world")
    }

    func testParagraphBreakAndIndent() {
        let items = [item("A", 0.1, top: 0.10, w: 0.01), item("B", 0.1, top: 0.14, w: 0.01),     // tight
                     item("C", 0.1, top: 0.25, w: 0.01),                                         // big gap
                     item("D", 0.14, top: 0.29, w: 0.01)]                                        // indented 4 chars
        let r = TextLayout.layout(items)
        expect(r.text == "A\nB\n\nC\n    D")
        expect(r.lineCount == 4)
    }

    func testColumnGapKeepsSpaces() {
        let items = [item("Name", 0.1, top: 0.1, w: 0.04), item("Qty", 0.3, top: 0.1, w: 0.03)]
        let line = TextLayout.compose(items)
        expect(line.hasPrefix("Name") && line.hasSuffix("Qty") && line.count > 10)
    }

    func testEmptyAndBlank() {
        expect(TextLayout.compose([]) == "")
        expect(TextLayout.layout([item("  ", 0, top: 0)]).lineCount == 0)
    }

    func testPayloadChoice() {
        expect(TextLayout.shouldUsePayload(textCharacters: 0, payloads: 1))
        expect(!TextLayout.shouldUsePayload(textCharacters: 200, payloads: 1))
        expect(!TextLayout.shouldUsePayload(textCharacters: 0, payloads: 0))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension TextLayoutTests: Suite {
    static var tests: [Test<TextLayoutTests>] { [
        ("testPayloadChoice", TextLayoutTests.testPayloadChoice),
        ("testRowsTopToBottom", TextLayoutTests.testRowsTopToBottom),
        ("testSameRowLeftToRight", TextLayoutTests.testSameRowLeftToRight),
        ("testParagraphBreakAndIndent", TextLayoutTests.testParagraphBreakAndIndent),
        ("testColumnGapKeepsSpaces", TextLayoutTests.testColumnGapKeepsSpaces),
        ("testEmptyAndBlank", TextLayoutTests.testEmptyAndBlank),

    ] }
}
