import CoreGraphics
import MonarchCore
import ShotKit

/// Screenshot pins: zoom around the cursor, scroll factor and opacity.
struct PinZoomTests {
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

// Every test must be listed here — a method missing from this list never runs.
extension PinZoomTests: Suite {
    static var tests: [Test<PinZoomTests>] { [
        ("testZoomKeepsAnchorFixed", PinZoomTests.testZoomKeepsAnchorFixed),
        ("testZoomClampsAndKeepsAspect", PinZoomTests.testZoomClampsAndKeepsAspect),
        ("testScrollFactorAndOpacity", PinZoomTests.testScrollFactorAndOpacity),
    ] }
}
