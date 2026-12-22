import CoreGraphics
import Foundation
import MonarchCore

struct GeometryTests {
    func cocoaToAXFlipsY() {
        // A 100pt-tall rect at the very top of a 1440pt-tall primary display.
        let r = Geometry.cocoaToAX(CGRect(x: 10, y: 1340, width: 50, height: 100), primaryHeight: 1440)
        expect(r == CGRect(x: 10, y: 0, width: 50, height: 100))
    }

    func unitRectsTileWithoutGaps() {
        let area = CGRect(x: 0, y: 25, width: 2560, height: 1415)
        let a = Geometry.rect(for: UnitRect(0, 0, 1.0 / 3, 1), in: area)
        let b = Geometry.rect(for: UnitRect(1.0 / 3, 0, 1.0 / 3, 1), in: area)
        let c = Geometry.rect(for: UnitRect(2.0 / 3, 0, 1.0 / 3, 1), in: area)
        expect(a.maxX == b.minX && b.maxX == c.minX && c.maxX == area.maxX)
        expect(a.minY == 25 && a.height == 1415)
    }

    func displayForWindowPicksLargestOverlap() {
        let w = CGRect(x: 600, y: 1300, width: 800, height: 600)   // mostly on the MacBook
        expect(Geometry.display(for: w, in: [lg, mac])?.id == 2)
        let off = CGRect(x: 5000, y: 5000, width: 10, height: 10)  // touches nothing: nearest
        expect(Geometry.display(for: off, in: [lg, mac]) != nil)
    }

    func stackedScreensFallBackToOther() {
        // MacBook sits below the LG, so there is nothing strictly "west": falls back to next.
        expect(Geometry.neighbor(of: lg, .west, in: [lg, mac])?.id == 2)
        expect(Geometry.neighbor(of: mac, .east, in: [lg, mac])?.id == 1)
        expect(Geometry.neighbor(of: lg, .next, in: [lg]) == nil)
    }

    func sideBySidePicksDirection() {
        let left = Display(id: 3, name: "L", isBuiltin: false, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
                           visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
        expect(Geometry.neighbor(of: lg, .west, in: [lg, mac, left])?.id == 3)
    }

    func mapKeepsRelativeFrameAndStaysInside() {
        let leftHalfLG = CGRect(x: 0, y: 25, width: 1280, height: 1415)
        let r = Geometry.map(leftHalfLG, from: lg.visibleFrame, to: mac.visibleFrame)
        expect(r == CGRect(x: 560, y: 1465, width: 720, height: 875))
        expect(mac.visibleFrame.contains(r))
    }

    func clampShrinksOversizedWindows() {
        let r = Geometry.clamp(CGRect(x: -50, y: 0, width: 3000, height: 200), into: mac.visibleFrame)
        expect(mac.visibleFrame.contains(r))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension GeometryTests: Suite {
    static var tests: [Test<GeometryTests>] { [
        ("cocoaToAXFlipsY", GeometryTests.cocoaToAXFlipsY),
        ("unitRectsTileWithoutGaps", GeometryTests.unitRectsTileWithoutGaps),
        ("displayForWindowPicksLargestOverlap", GeometryTests.displayForWindowPicksLargestOverlap),
        ("stackedScreensFallBackToOther", GeometryTests.stackedScreensFallBackToOther),
        ("sideBySidePicksDirection", GeometryTests.sideBySidePicksDirection),
        ("mapKeepsRelativeFrameAndStaysInside", GeometryTests.mapKeepsRelativeFrameAndStaysInside),
        ("clampShrinksOversizedWindows", GeometryTests.clampShrinksOversizedWindows),
    ] }
}

struct GeometryRegressionTests {
    func testRectRounding() {
        // 1/3 of 2560: 853.33 -> 853, right edge 1706.67 -> 1707, width 854.
        let a = Geometry.rect(for: UnitRect(1.0 / 3, 0, 1.0 / 3, 1), in: CGRect(x: 0, y: 25, width: 2560, height: 1415))
        expect(a == CGRect(x: 853, y: 25, width: 854, height: 1415))
        // .5 rounds up (away from zero).
        let h = Geometry.rect(for: UnitRect(0.5, 0, 0.5, 1), in: CGRect(x: 0, y: 0, width: 5, height: 5))
        expect(h == CGRect(x: 3, y: 0, width: 2, height: 5))
        // Negative origin (display to the left of primary).
        let n = Geometry.rect(for: UnitRect(0.5, 0, 0.5, 1), in: CGRect(x: -1440, y: 0, width: 1440, height: 900))
        expect(n == CGRect(x: -720, y: 0, width: 720, height: 900))
        // Full unit rect returns the area (already integral).
        expect(Geometry.rect(for: UnitRect(0, 0, 1, 1), in: lg.visibleFrame) == lg.visibleFrame)
        // Centre 70%: 0.15 / 0.7 of the LG visible frame.
        let c = Geometry.rect(for: UnitRect(0.15, 0.15, 0.7, 0.7), in: lg.visibleFrame)
        expect(c == CGRect(x: 384, y: 237, width: 1792, height: 991))
        // Zero-size rect.
        expect(Geometry.rect(for: UnitRect(0.5, 0.5, 0, 0), in: CGRect(x: 0, y: 0, width: 100, height: 100)) == CGRect(x: 50, y: 50, width: 0, height: 0))
    }

    func testCocoaToAXOnSecondaryDisplay() {
        // MacBook below the LG: Cocoa y is negative, AX y is beyond the primary height.
        let r = Geometry.cocoaToAX(CGRect(x: 560, y: -900, width: 1440, height: 900), primaryHeight: 1440)
        expect(r == CGRect(x: 560, y: 1440, width: 1440, height: 900))
        expect(Geometry.cocoaToAX(CGRect(x: 0, y: 0, width: 10, height: 20), primaryHeight: 100) == CGRect(x: 0, y: 80, width: 10, height: 20))
    }

    func testNeighborVariants() {
        let left = Display(id: 3, name: "L", isBuiltin: false, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
                           visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
        let right = Display(id: 4, name: "R", isBuiltin: false, frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
                            visibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080))
        let far = Display(id: 5, name: "F", isBuiltin: false, frame: CGRect(x: 5000, y: 0, width: 1000, height: 800),
                          visibleFrame: CGRect(x: 5000, y: 0, width: 1000, height: 800))
        expect(Geometry.neighbor(of: lg, .east, in: [lg, right])?.id == 4)
        expect(Geometry.neighbor(of: lg, .west, in: [lg, right])?.id == 4)             // nothing west: falls back to next
        expect(Geometry.neighbor(of: lg, .east, in: [lg, right, far])?.id == 4)         // nearest east
        expect(Geometry.neighbor(of: far, .west, in: [lg, right, far])?.id == 4)
        expect(Geometry.neighbor(of: lg, .west, in: [lg, left, mac])?.id == 3)
        // Next: by position left-to-right then top-to-bottom, wrapping.
        let all = [mac, lg, left]
        expect(Geometry.neighbor(of: left, .next, in: all)?.id == 1)
        expect(Geometry.neighbor(of: lg, .next, in: all)?.id == 2)
        expect(Geometry.neighbor(of: mac, .next, in: all)?.id == 3)
        // Stacked: next toggles.
        expect(Geometry.neighbor(of: lg, .next, in: [lg, mac])?.id == 2 && Geometry.neighbor(of: mac, .next, in: [lg, mac])?.id == 1)
        // Single display / not in the list.
        expect(Geometry.neighbor(of: lg, .west, in: [lg]) == nil && Geometry.neighbor(of: lg, .east, in: []) == nil)
        expect(Geometry.neighbor(of: lg, .next, in: [mac, left])?.id == 2)
    }

    func testMapAndClamp() {
        // Identity mapping keeps the frame.
        let r = CGRect(x: 100, y: 100, width: 800, height: 600)
        expect(Geometry.map(r, from: lg.visibleFrame, to: lg.visibleFrame) == r)
        // Zero-size source falls back to clamping.
        let z = Geometry.map(CGRect(x: 0, y: 0, width: 5000, height: 5000), from: .zero, to: mac.visibleFrame)
        expect(z == mac.visibleFrame)
        // Full frame maps to the full destination.
        expect(Geometry.map(lg.visibleFrame, from: lg.visibleFrame, to: mac.visibleFrame) == mac.visibleFrame)
        // Result is always inside the destination.
        let off = Geometry.map(CGRect(x: 2500, y: 1400, width: 400, height: 400), from: lg.visibleFrame, to: mac.visibleFrame)
        expect(mac.visibleFrame.contains(off))
        // Clamp: unchanged when inside; shifted from either side; origin-offset area.
        let area = CGRect(x: 100, y: 50, width: 400, height: 300)
        expect(Geometry.clamp(CGRect(x: 150, y: 80, width: 100, height: 100), into: area) == CGRect(x: 150, y: 80, width: 100, height: 100))
        expect(Geometry.clamp(CGRect(x: 0, y: 0, width: 100, height: 100), into: area) == CGRect(x: 100, y: 50, width: 100, height: 100))
        expect(Geometry.clamp(CGRect(x: 480, y: 340, width: 100, height: 100), into: area) == CGRect(x: 400, y: 250, width: 100, height: 100))
        expect(Geometry.clamp(CGRect(x: 0, y: 0, width: 900, height: 100), into: area) == CGRect(x: 100, y: 50, width: 400, height: 100))
        expect(Geometry.clamp(CGRect(x: 0, y: 0, width: 100, height: 900), into: area) == CGRect(x: 100, y: 50, width: 100, height: 300))
    }

    func testNearlyEqualAndSameSizeTolerance() {
        let a = CGRect(x: 100, y: 100, width: 500, height: 400)
        expect(Geometry.nearlyEqual(a, a))
        expect(Geometry.nearlyEqual(a, CGRect(x: 101, y: 100, width: 500, height: 400)))
        expect(!Geometry.nearlyEqual(a, CGRect(x: 101.01, y: 100, width: 500, height: 400)))
        expect(!Geometry.nearlyEqual(a, CGRect(x: 100, y: 98.9, width: 500, height: 400)))
        expect(Geometry.nearlyEqual(a, CGRect(x: 100, y: 100, width: 501, height: 399)))
        expect(!Geometry.nearlyEqual(a, CGRect(x: 100, y: 100, width: 502, height: 400)))
        expect(!Geometry.nearlyEqual(a, CGRect(x: 100, y: 100, width: 500, height: 402)))
        expect(Geometry.nearlyEqual(a, CGRect(x: 103, y: 100, width: 500, height: 400), tolerance: 3))
        expect(!Geometry.nearlyEqual(a, CGRect(x: 103.1, y: 100, width: 500, height: 400), tolerance: 3))
        expect(!Geometry.nearlyEqual(a, CGRect(x: 100.1, y: 100, width: 500, height: 400), tolerance: 0))
        expect(Geometry.sameSize(a, CGRect(x: 9, y: 9, width: 501, height: 399)))
        expect(!Geometry.sameSize(a, CGRect(x: 100, y: 100, width: 501.5, height: 400)))
        expect(!Geometry.sameSize(a, CGRect(x: 100, y: 100, width: 500, height: 398.9)))
        expect(Geometry.sameSize(a, CGRect(x: 100, y: 100, width: 505, height: 405), tolerance: 5))
    }

    func testDisplayForWindowEdgeCases() {
        expect(Geometry.display(for: CGRect(x: 0, y: 0, width: 10, height: 10), in: []) == nil)
        // Off every display: nearest by distance.
        expect(Geometry.display(for: CGRect(x: 3000, y: 100, width: 10, height: 10), in: [lg, mac])?.id == 1)
        expect(Geometry.display(for: CGRect(x: 700, y: 3000, width: 10, height: 10), in: [lg, mac])?.id == 2)
        expect(Geometry.display(for: CGRect(x: 300, y: 2000, width: 10, height: 10), in: [lg, mac])?.id == 2)
        // Only touching an edge: still no overlap, nearest wins.
        expect(Geometry.display(for: CGRect(x: 2560, y: 100, width: 50, height: 50), in: [lg, mac])?.id == 1)
        // Larger overlap wins; equal overlap keeps the earlier display in the list.
        let w = CGRect(x: 1000, y: 1400, width: 100, height: 80)           // 40 pt on LG, 40 on MacBook
        expect(Geometry.display(for: w, in: [lg, mac])?.id == 1)
        expect(Geometry.display(for: w, in: [mac, lg])?.id == 2)
        // Single display always returns it.
        expect(Geometry.display(for: CGRect(x: -9999, y: -9999, width: 1, height: 1), in: [lg])?.id == 1)
    }

    func testDisplayAndUnitRectInit() {
        expect(lg.uuid == "display-1")                    // no UUID: keyed by display ID, never ""
        expect(Display(id: 5, name: "A", isBuiltin: false, frame: .zero, visibleFrame: .zero).uuid
               != Display(id: 6, name: "B", isBuiltin: false, frame: .zero, visibleFrame: .zero).uuid)
        let d = Display(id: 9, name: "X", isBuiltin: true, frame: .zero, visibleFrame: .zero, uuid: "U")
        expect(d.uuid == "U" && d.isBuiltin && d.name == "X")
        expect(UnitRect(0.1, 0.2, 0.3, 0.4) == UnitRect(0.1, 0.2, 0.3, 0.4))
        expect(UnitRect(0.1, 0.2, 0.3, 0.4).h == 0.4 && UnitRect(0.1, 0.2, 0.3, 0.4).x == 0.1)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension GeometryRegressionTests: Suite {
    static var tests: [Test<GeometryRegressionTests>] { [
        ("testRectRounding", GeometryRegressionTests.testRectRounding),
        ("testCocoaToAXOnSecondaryDisplay", GeometryRegressionTests.testCocoaToAXOnSecondaryDisplay),
        ("testNeighborVariants", GeometryRegressionTests.testNeighborVariants),
        ("testMapAndClamp", GeometryRegressionTests.testMapAndClamp),
        ("testNearlyEqualAndSameSizeTolerance", GeometryRegressionTests.testNearlyEqualAndSameSizeTolerance),
        ("testDisplayForWindowEdgeCases", GeometryRegressionTests.testDisplayForWindowEdgeCases),
        ("testDisplayAndUnitRectInit", GeometryRegressionTests.testDisplayAndUnitRectInit),
    ] }
}
