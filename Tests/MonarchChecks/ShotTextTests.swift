import Foundation
import MonarchCore

/// Screenshot pins (zoom math) and text recognition (reading order).
struct ShotTextTests {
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

    func testZoomKeepsAnchorFixed() {
        let frame = CGRect(x: 100, y: 200, width: 400, height: 300)
        let r = PinZoom.zoom(frame: frame, base: frame.size, currentZoom: 1, factor: 2, around: CGPoint(x: 200, y: 350))
        expect(r.zoom == 2 && r.frame.size == CGSize(width: 800, height: 600))
        // The anchor sat at 25% across and 50% up: still there.
        expect(abs((200 - r.frame.minX) / r.frame.width - 0.25) < 1e-9)
        expect(abs((350 - r.frame.minY) / r.frame.height - 0.5) < 1e-9)
    }

    func testZoomClampsAndKeepsAspect() {
        let base = CGSize(width: 400, height: 200)
        let frame = CGRect(origin: .zero, size: base)
        let big = PinZoom.zoom(frame: frame, base: base, currentZoom: 3.9, factor: 2, around: .zero)
        expect(big.zoom == 4 && big.frame.size == CGSize(width: 1600, height: 800))
        let small = PinZoom.zoom(frame: frame, base: base, currentZoom: 0.3, factor: 0.1, around: CGPoint(x: 999, y: -5))
        expect(small.zoom == 0.25 && small.frame.width / small.frame.height == 2)
    }

    func testScrollFactorAndOpacity() {
        expect(PinZoom.factor(scrollDelta: 0, precise: true) == 1)
        expect(PinZoom.factor(scrollDelta: 5, precise: false) > 1 && PinZoom.factor(scrollDelta: -5, precise: false) < 1)
        expect(PinZoom.factor(scrollDelta: 1000, precise: true) == 2)
        expect(PinZoom.opacity(0.3, scrollDelta: -100, precise: true) == 0.2)
        expect(PinZoom.opacity(0.95, scrollDelta: 50, precise: true) == 1)
    }
}
