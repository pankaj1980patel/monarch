import CoreGraphics
import Foundation
import MonarchCore

struct WindowHandlingTests {
    private let area = CGRect(x: 0, y: 25, width: 1440, height: 875)

    func testGapsConfig() throws {
        expect(AppConfiguration().gaps == .zero && !AppConfiguration().dragToSnap)
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"gaps":{"inner":8},"dragToSnap":true}"#.utf8))
        expect(c.gaps == Gaps(outer: 0, inner: 8) && c.dragToSnap && c.validate().isEmpty)
        let bad = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"gaps":{"outer":-1,"inner":101}}"#.utf8))
        expect(bad.validate().count == 2)
        expect(bad.withDefaultsForOutOfRange().gaps == .zero && bad.gaps.clamped == Gaps(outer: 0, inner: 100))
        let old = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        expect(old.gaps == .zero && !old.dragToSnap)
    }

    func testSnapGaps() {
        let g = Gaps(outer: 10, inner: 7)
        let l = Geometry.rect(for: UnitRect(0, 0, 0.5, 1), in: area, gaps: g)
        let r = Geometry.rect(for: UnitRect(0.5, 0, 0.5, 1), in: area, gaps: g)
        expect(l.minX == area.minX + 10 && r.maxX == area.maxX - 10)           // outer at the screen edges
        expect(l.minY == area.minY + 10 && l.maxY == area.maxY - 10)
        expect(r.minX - l.maxX == 7)                                          // exactly inner between
        // Maximize: outer only. Zero gaps: unchanged from before.
        expect(Geometry.rect(for: UnitRect(0, 0, 1, 1), in: area, gaps: g) == area.insetBy(dx: 10, dy: 10))
        expect(Geometry.rect(for: UnitRect(0, 0, 0.5, 1), in: area, gaps: .zero) == Geometry.rect(for: UnitRect(0, 0, 0.5, 1), in: area))
        // Odd inner and thirds: still exact.
        for inner in [1.0, 5.0, 13.0] {
            let gg = Gaps(outer: 3, inner: inner)
            let a = Geometry.rect(for: UnitRect(0, 0, 1.0 / 3, 1), in: area, gaps: gg)
            let b = Geometry.rect(for: UnitRect(1.0 / 3, 0, 2.0 / 3, 1), in: area, gaps: gg)
            expect(b.minX - a.maxX == CGFloat(inner))
            let tl = Geometry.rect(for: UnitRect(0, 0, 0.5, 0.5), in: area, gaps: gg)
            let bl = Geometry.rect(for: UnitRect(0, 0.5, 0.5, 0.5), in: area, gaps: gg)
            expect(bl.minY - tl.maxY == CGFloat(inner))
        }
        // The ½ → ⅓ → ⅔ cycle is decided by timing, not by frames, so gapped frames cycle as before.
        let h = WindowHistory()
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0) == 0 && h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0.5) == 1)
    }

    func testArrangeGaps() {
        let g = Gaps(outer: 12, inner: 6)
        for n in 1...9 {
            let fs = ArrangeLayout.frames(count: n, in: area, gaps: g)
            expect(fs.count == n)
            let a = area.insetBy(dx: 12, dy: 12)
            expect(fs.map(\.minX).min() == a.minX && fs.map(\.maxX).max() == a.maxX)
            expect(fs.map(\.minY).min() == a.minY && fs.map(\.maxY).max() == a.maxY)
            // No two windows overlap or are closer than inner (horizontally or vertically).
            for i in 0..<n { for j in (i + 1)..<n {
                let x = fs[i].intersection(fs[j].insetBy(dx: -5.9, dy: -5.9))
                expect(x.isNull || x.width <= 0 || x.height <= 0)
            } }
        }
        let two = ArrangeLayout.frames(count: 2, in: area, gaps: g)
        expect(two[1].minX - two[0].maxX == 6)
        expect(ArrangeLayout.frames(count: 4, in: area, gaps: .zero) == ArrangeLayout.frames(count: 4, in: area))
    }

    func testGrowShrinkNudge() {
        let mid = CGRect(x: 400, y: 300, width: 600, height: 400)
        let grown = WindowResize.resized(mid, grow: true, in: area)
        expect(grown.width == 600 + 144 && grown.height == 400 + 87.5.rounded() && grown.midX == mid.midX)
        expect(WindowResize.resized(grown, grow: false, in: area).width == 600)
        // A half-screen window keeps its screen edge when it grows or shrinks.
        let half = CGRect(x: 0, y: area.minY, width: 720, height: area.height)
        let g = WindowResize.resized(half, grow: true, in: area)
        expect(g.minX == 0 && g.width == 720 + 144 && g.minY == area.minY && g.height == area.height)
        let s = WindowResize.resized(half, grow: false, in: area)
        expect(s.minX == 0 && s.width == 720 - 144)
        // Never past the screen, never below the minimum.
        expect(WindowResize.resized(area, grow: true, in: area) == area)
        var tiny = mid
        for _ in 0..<40 { tiny = WindowResize.resized(tiny, grow: false, in: area) }
        expect(tiny.width >= 216 && tiny.height >= 131)
        // Nudge keeps the window reachable.
        expect(WindowResize.nudged(mid, dx: 1, dy: -1, in: area) == mid.offsetBy(dx: 40, dy: -40))
        var far = mid
        for _ in 0..<200 { far = WindowResize.nudged(far, dx: 1, dy: 1, in: area) }
        expect(far.minX == area.maxX - 100 && far.minY == area.maxY - 40 && far.size == mid.size)
        var up = mid
        for _ in 0..<200 { up = WindowResize.nudged(up, dx: -1, dy: -1, in: area) }
        expect(up.maxX == area.minX + 100 && up.minY == area.minY)
    }

    func testSwapAndKeys() {
        func c(_ id: UInt32, _ x: CGFloat, _ y: CGFloat) -> FocusCandidate {
            FocusCandidate(id: id, pid: 1, frame: CGRect(x: x, y: y, width: 500, height: 400), isMinimized: false, appHidden: false)
        }
        let me = c(1, 0, 0), right = c(2, 600, 0), below = c(3, 0, 500)
        let p = WindowSwap.plan(.east, focused: me, candidates: [me, right, below])
        expect(p?.neighbour == 2 && p?.focusedFrame == right.frame && p?.neighbourFrame == me.frame)
        expect(WindowSwap.plan(.south, focused: me, candidates: [me, right, below])?.neighbour == 3)
        expect(WindowSwap.plan(.west, focused: me, candidates: [me, right, below]) == nil)       // beep
        expect(Action.swapEast.swapDirection == .east && Action.swapEast.defaultShortcut == "ctrl+alt+shift+;")
        expect(Action.windowGrow.defaultShortcut == "ctrl+alt+=" && Action.windowShrink.defaultShortcut == "ctrl+alt+-")
        expect(Action.nudgeLeft.defaultShortcut.isEmpty && Action.nudgeUp.nudgeDirection! == (0, -1))
        expect(!Action.windowGrow.isWorkspaceAction && !Action.swapWest.isFocusAction && Action.swapWest.isSwapAction)
        expect(AppConfiguration().validate().isEmpty)
    }

    func testDragSnapZones() {
        let a = (id: UInt32(1), frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let b = (id: UInt32(2), frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        let ds = [a, b]
        func z(_ x: CGFloat, _ y: CGFloat) -> DragSnap.Zone? { DragSnap.zone(at: CGPoint(x: x, y: y), displays: ds) }
        expect(z(0, 450) == .init(displayID: 1, kind: .left))
        expect(z(2, 450) == .init(displayID: 1, kind: .left))
        expect(z(700, 0) == .init(displayID: 1, kind: .top))
        expect(z(0, 0) == .init(displayID: 1, kind: .topLeft) && z(30, 0) == .init(displayID: 1, kind: .topLeft))
        expect(z(0, 899) == .init(displayID: 1, kind: .bottomLeft))
        expect(z(3359, 540) == .init(displayID: 2, kind: .right))
        expect(z(3359, 0) == .init(displayID: 2, kind: .topRight) && z(3300, 1079) == .init(displayID: 2, kind: .bottomRight))
        expect(z(1439, 450) == nil && z(1440, 450) == nil)             // the shared edge is crossing, not snapping
        expect(z(1439, 0) == .init(displayID: 1, kind: .top))          // but the top edge still counts
        expect(z(700, 899) == nil && z(700, 450) == nil)               // bottom edge alone (Dock), middle
        expect(z(5000, 5) == nil)
        expect(DragSnap.unit(for: .top) == UnitRect(0, 0, 1, 1) && DragSnap.unit(for: .right) == UnitRect(0.5, 0, 0.5, 1))
        // Moving vs resizing vs unchanged.
        let f = CGRect(x: 100, y: 100, width: 600, height: 400)
        expect(DragSnap.isMove(from: f, to: f.offsetBy(dx: 40, dy: 0)))
        expect(!DragSnap.isMove(from: f, to: f) && !DragSnap.isMove(from: f, to: CGRect(x: 100, y: 100, width: 700, height: 400)))
        expect(!DragSnap.isMove(from: f, to: CGRect(x: 60, y: 100, width: 640, height: 400)))   // left-edge resize
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WindowHandlingTests: Suite {
    static var tests: [Test<WindowHandlingTests>] { [
        ("testGapsConfig", WindowHandlingTests.testGapsConfig),
        ("testSnapGaps", WindowHandlingTests.testSnapGaps),
        ("testArrangeGaps", WindowHandlingTests.testArrangeGaps),
        ("testGrowShrinkNudge", WindowHandlingTests.testGrowShrinkNudge),
        ("testSwapAndKeys", WindowHandlingTests.testSwapAndKeys),
        ("testDragSnapZones", WindowHandlingTests.testDragSnapZones),
    ] }
}
