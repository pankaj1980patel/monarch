import CoreGraphics
import Foundation
import MonarchCore
import ShotKit

/// Screenshot annotations: model, hit testing, shift constraints, arrowheads, freehand, undo.
struct AnnotationTests {
    private func box(_ kind: AnnotationKind, _ x: Double, _ y: Double, _ x2: Double, _ y2: Double) -> Annotation {
        Annotation(kind: kind, points: [CGPoint(x: x, y: y), CGPoint(x: x2, y: y2)], color: AnnotationStyle.colors[0], width: 4)
    }
    private func step(_ x: Double, _ y: Double) -> Annotation {
        Annotation(kind: .step, points: [CGPoint(x: x, y: y)], color: AnnotationStyle.colors[0], width: 4)
    }

    func testKeysPickTools() {
        expect(AnnotationKind.forKey("a") == .arrow && AnnotationKind.forKey("A") == .arrow)
        expect(AnnotationKind.forKey("x") == .pixelate && AnnotationKind.forKey("b") == .blur)
        expect(AnnotationKind.forKey("z") == nil)
        expect(Set(AnnotationKind.allCases.map(\.key)).count == AnnotationKind.allCases.count)   // no clashes
        func r(_ c: String, _ code: UInt16 = 0, cmd: Bool = false, shift: Bool = false) -> AnnotationKeyIntent? {
            AnnotationKeyIntent.resolve(chars: c, keyCode: code, command: cmd, shift: shift, option: false, control: false)
        }
        expect(r("r") == .tool(.rectangle))
        expect(r("z", cmd: true) == .undo && r("z", cmd: true, shift: true) == .redo)
        expect(r("c", cmd: true) == .copy && r("s", cmd: true) == .save)
        expect(r("p", cmd: true) == .pin && r("t", cmd: true) == .copyAllText)
        expect(r("t", cmd: true, shift: true) == .selectText)
        // The actions' single keys, and the tools that moved to make room (text I, pen D, ellipse E).
        expect(r("t") == .selectText && r("T") == .selectText && r("o") == .copyAllText)
        expect(r("c") == .copy && r("s") == .save && r("p") == .pin && r("j") == .scrollCapture)
        expect(r("i") == .tool(.text) && r("d") == .tool(.pen) && r("e") == .tool(.ellipse))
        let actionKeys: Set<Character> = ["t", "o", "c", "s", "p", "j"]
        expect(AnnotationKind.allCases.allSatisfy { !actionKeys.contains($0.key) })     // no tool hidden behind an action
        expect(r("", 36) == .returnCopy && r("", 53) == .escape && r("", 51) == .delete && r("", 117) == .delete)
        expect(r("q", cmd: true) == nil && r("1") == nil)
    }

    func testHitTesting() {
        let line = box(.line, 0, 0, 100, 0)
        expect(line.hits(CGPoint(x: 50, y: 3), tolerance: 4))
        expect(!line.hits(CGPoint(x: 50, y: 12), tolerance: 4))
        expect(!line.hits(CGPoint(x: 120, y: 0), tolerance: 4))
        let rect = box(.rectangle, 10, 10, 110, 60)
        expect(rect.hits(CGPoint(x: 10, y: 30), tolerance: 4))            // on the border
        expect(!rect.hits(CGPoint(x: 60, y: 35), tolerance: 4))           // inside an outline: no
        expect(!rect.hits(CGPoint(x: 200, y: 35), tolerance: 4))
        let marker = box(.highlight, 10, 10, 110, 60)
        expect(marker.hits(CGPoint(x: 60, y: 35), tolerance: 4))          // filled: anywhere inside
        let ellipse = box(.ellipse, 0, 0, 100, 60)
        expect(ellipse.hits(CGPoint(x: 100, y: 30), tolerance: 4))
        expect(!ellipse.hits(CGPoint(x: 50, y: 30), tolerance: 4))
        expect(!ellipse.hits(CGPoint(x: 98, y: 58), tolerance: 4))        // corner of the box, off the curve
        expect(step(50, 50).hits(CGPoint(x: 55, y: 55), tolerance: 4))
        expect(!step(50, 50).hits(CGPoint(x: 90, y: 90), tolerance: 4))
        var pen = box(.pen, 0, 0, 0, 0)
        pen.points = [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 50)]
        expect(pen.hits(CGPoint(x: 52, y: 25), tolerance: 4) && !pen.hits(CGPoint(x: 25, y: 25), tolerance: 4))
        var text = Annotation(kind: .text, points: [CGPoint(x: 20, y: 20)], color: AnnotationStyle.colors[0], width: 4, text: "Hi", size: CGSize(width: 40, height: 20))
        expect(text.hits(CGPoint(x: 30, y: 30), tolerance: 2) && !text.hits(CGPoint(x: 100, y: 30), tolerance: 2))
        text.size = .zero
        expect(text.bounds.width > 0)                                     // estimated when not measured
    }

    func testTopmostWins() {
        var d = AnnotationDocument()
        let a = d.add(box(.highlight, 0, 0, 100, 100))
        let b = d.add(box(.highlight, 20, 20, 80, 80))
        expect(d.hit(at: CGPoint(x: 50, y: 50)) == b)
        expect(d.hit(at: CGPoint(x: 5, y: 5)) == a)
        expect(d.hit(at: CGPoint(x: 300, y: 5)) == nil)
    }

    func testShiftConstraints() {
        let s = CGPoint(x: 10, y: 10)
        let a = AnnotationMath.constrain(.arrow, start: s, end: CGPoint(x: 110, y: 20))      // ~6 deg → horizontal
        expect(abs(a.y - 10) < 0.001 && a.x > 100)
        let d = AnnotationMath.constrain(.line, start: s, end: CGPoint(x: 70, y: 60))        // ~40 deg → 45
        expect(abs((d.x - 10) - (d.y - 10)) < 0.001)
        expect(abs(hypot(d.x - 10, d.y - 10) - hypot(60, 50)) < 0.001)                        // same length
        let sq = AnnotationMath.constrain(.rectangle, start: s, end: CGPoint(x: 110, y: -20))
        expect(sq == CGPoint(x: 110, y: -90))                                                 // longer side, directions kept
        expect(AnnotationMath.constrain(.ellipse, start: s, end: s) == s)
        expect(AnnotationMath.constrain(.pen, start: s, end: CGPoint(x: 3, y: 4)) == CGPoint(x: 3, y: 4))
    }

    func testArrowHead() throws {
        expect(AnnotationMath.arrowHead(from: .zero, to: CGPoint(x: 0.5, y: 0), width: 4) == nil)
        let h = try require(AnnotationMath.arrowHead(from: .zero, to: CGPoint(x: 100, y: 0), width: 4))
        expect(h.tip == CGPoint(x: 100, y: 0))
        expect(h.left.x < 100 && h.right.x < 100 && abs(h.left.y + h.right.y) < 0.001 && h.left.y != h.right.y)
        expect(h.shaftEnd.x < 100 && h.shaftEnd.x > h.left.x)
        let tiny = try require(AnnotationMath.arrowHead(from: .zero, to: CGPoint(x: 10, y: 0), width: 8))
        expect(hypot(tiny.left.x - 10, tiny.left.y) <= 6.01)                                  // short arrows get small heads
    }

    func testFreehand() throws {
        let line = (0...20).map { CGPoint(x: Double($0), y: 0.1 * Double($0 % 2)) }
        let s = Freehand.simplify(line, tolerance: 0.5)
        expect(s.count == 2 && s.first == line.first && s.last == line.last)
        let corner = [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 50)]
        expect(Freehand.simplify(corner, tolerance: 1).count == 3)                            // the corner survives
        expect(Freehand.simplify([CGPoint.zero], tolerance: 1).count == 1)
        expect(Freehand.accepts(CGPoint(x: 1, y: 0), after: nil))
        expect(!Freehand.accepts(CGPoint(x: 1, y: 0), after: .zero) && Freehand.accepts(CGPoint(x: 2, y: 0), after: .zero))
        expect(Freehand.curve([]) == nil)
        let dot = try require(Freehand.curve([CGPoint(x: 3, y: 3)]))
        expect(dot.segments.isEmpty)
        let c = try require(Freehand.curve(corner))
        expect(c.start == corner[0] && c.segments.last?.end == corner[3] && c.segments.count == 4)
    }

    func testStepNumbering() {
        var d = AnnotationDocument()
        let a = d.add(step(10, 10)), b = d.add(step(20, 20)), c = d.add(step(30, 30))
        d.add(box(.arrow, 0, 0, 5, 5))
        expect(d.items.filter { $0.kind == .step }.map(\.number) == [1, 2, 3])
        d.remove(b)
        expect(d.item(a)?.number == 1 && d.item(c)?.number == 2)                              // no gap
        expect(d.nextStepNumber == 3)
        let e = d.add(step(40, 40))
        expect(d.item(e)?.number == 3)
        expect(!d.remove(999))
    }

    func testUndoRedo() {
        var d = AnnotationDocument()
        expect(!d.canUndo && !d.undo() && !d.redo())
        let a = d.add(box(.rectangle, 0, 0, 10, 10))
        d.add(step(5, 5))
        expect(d.items.count == 2 && d.canUndo)
        d.undo()
        expect(d.items.count == 1 && d.canRedo)
        d.redo()
        expect(d.items.count == 2 && !d.canRedo)
        d.undo(); d.undo()
        expect(d.isEmpty)
        d.redo()
        d.add(box(.line, 0, 0, 1, 1))                                                          // new work drops the redo list
        expect(!d.canRedo)
        // One drag = one undo step: checkpoint once, move many times without recording.
        var m = AnnotationDocument()
        let id = m.add(box(.rectangle, 0, 0, 10, 10))
        m.checkpoint()
        for _ in 0..<5 { m.translate(id, by: CGSize(width: 2, height: 1), record: false) }
        expect(m.item(id)?.rect.origin == CGPoint(x: 10, y: 5))
        m.undo()
        expect(m.item(id)?.rect.origin == .zero)
        _ = a
        m.forgetHistory()
        expect(!m.canUndo)
        for _ in 0..<100 { m.add(step(1, 1)) }
        var n = 0
        while m.undo() { n += 1 }
        expect(n == 60)                                                                        // history is capped
    }

    func testMoveAndReplace() throws {
        var d = AnnotationDocument()
        let id = d.add(box(.arrow, 0, 0, 10, 10))
        d.translate(id, by: CGSize(width: 5, height: -3))
        expect(d.item(id)?.points == [CGPoint(x: 5, y: -3), CGPoint(x: 15, y: 7)])
        var a = try require(d.item(id)); a.color = AnnotationStyle.colors[4]
        d.replace(a)
        expect(d.item(id)?.color == AnnotationStyle.colors[4])
        d.undo(); d.undo()
        expect(d.item(id)?.color == AnnotationStyle.colors[0] && d.item(id)?.points[0] == .zero)    }

    func testStyleRoundTrip() throws {
        let style = try JSONDecoder().decode(AnnotationStyle.self, from: JSONEncoder().encode(AnnotationStyle(colorIndex: 4, sizeIndex: 2)))
        expect(style.color == AnnotationStyle.colors[4] && style.width == 8)
        expect(AnnotationStyle(colorIndex: 99, sizeIndex: -3).clamped() == AnnotationStyle(colorIndex: 5, sizeIndex: 0))
    }

    func testBoundsCoverStrokes() {
        let a = box(.arrow, 10, 10, 60, 40)
        expect(a.redrawBounds.contains(a.bounds) && a.redrawBounds.width > a.bounds.width)
        let s = step(30, 30)
        expect(s.bounds.midX == 30 && s.bounds.width == s.stepRadius * 2)
        expect(AnnotationKind.pixelate.isEffect && AnnotationKind.blur.isEffect && !AnnotationKind.arrow.isEffect)
        // A pen stroke only redraws near its newest points; other kinds redraw whole.
        var pen = box(.pen, 0, 0, 0, 0)
        pen.points = (0..<50).map { CGPoint(x: Double($0) * 10, y: 0) }
        let tail = pen.tailRedrawBounds(4)
        expect(pen.redrawBounds.contains(tail) && tail.width < pen.redrawBounds.width / 4 && tail.maxX == pen.redrawBounds.maxX)
        expect(a.tailRedrawBounds(4) == a.redrawBounds)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension AnnotationTests: Suite {
    static var tests: [Test<AnnotationTests>] { [
        ("testKeysPickTools", AnnotationTests.testKeysPickTools),
        ("testHitTesting", AnnotationTests.testHitTesting),
        ("testTopmostWins", AnnotationTests.testTopmostWins),
        ("testShiftConstraints", AnnotationTests.testShiftConstraints),
        ("testArrowHead", AnnotationTests.testArrowHead),
        ("testFreehand", AnnotationTests.testFreehand),
        ("testStepNumbering", AnnotationTests.testStepNumbering),
        ("testUndoRedo", AnnotationTests.testUndoRedo),
        ("testMoveAndReplace", AnnotationTests.testMoveAndReplace),
        ("testStyleRoundTrip", AnnotationTests.testStyleRoundTrip),
        ("testBoundsCoverStrokes", AnnotationTests.testBoundsCoverStrokes),
    ] }
}
