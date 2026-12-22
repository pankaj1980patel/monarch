import CoreGraphics
import Foundation
import MonarchCore

/// A three- or four-finger swipe must not also scroll the window under the mouse.
struct ScrollGuardTests {
    func drop(_ g: inout ScrollGuard, phase: Int = 2, momentum: Int = 0, continuous: Bool = true, _ t: Double) -> Bool {
        g.shouldDrop(phase: phase, momentum: momentum, continuous: continuous, now: t)
    }

    func testFingersLiftingOneByOneDontScroll() {
        var g = ScrollGuard()
        expect(g.frame(device: 0, locked: true, now: 0.0))           // guarding starts: switch the filter on
        expect(!g.frame(device: 0, locked: true, now: 0.05))          // only once
        // Two of the swipe's fingers are still moving (still locked): macOS would scroll.
        expect(drop(&g, phase: 1, 0.1) && drop(&g, 0.15))
        g.frame(device: 0, locked: false, now: 0.2)                   // its fingers are gone
        expect(drop(&g, phase: 4, 0.3))                               // within the tail
        expect(drop(&g, phase: 0, momentum: 2, 0.9))                  // coasting
        expect(!g.isIdle(now: 0.9))
    }

    func testRestingThumbDoesntKeepScrollingBlocked() {
        // The swipe ends while the thumb stays down (frames keep coming, not locked): only the
        // tail and the coasting are suppressed, a new scroll works.
        var g = ScrollGuard()
        g.frame(device: 0, locked: true, now: 0)
        g.frame(device: 0, locked: false, now: 0.2)
        for k in 1...50 { g.frame(device: 0, locked: false, now: 0.2 + Double(k) * 0.008) }
        expect(!drop(&g, phase: 1, 0.7))                              // a new two-finger scroll
        expect(!drop(&g, phase: 2, 0.75))
    }

    func testMouseWheelIsNeverBlocked() {
        var g = ScrollGuard()
        g.frame(device: 0, locked: true, now: 0)
        expect(!drop(&g, phase: 0, continuous: false, 0.05))          // during the swipe
        expect(drop(&g, phase: 2, 0.05))                              // the trackpad's scroll is
    }

    func testSecondTrackpadCantEndTheFirstsSwipe() {
        var g = ScrollGuard()
        g.frame(device: 0, locked: true, now: 0)
        g.frame(device: 1, locked: true, now: 0.01)
        g.frame(device: 1, locked: false, now: 0.05)                  // trackpad B's touch ends
        g.frame(device: 0, locked: true, now: 0.06)
        expect(drop(&g, 0.07))                                        // A is still swiping
        g.frame(device: 0, locked: false, now: 0.1)
        expect(drop(&g, 0.2) && !drop(&g, phase: 1, 0.5))
    }

    func testANewScrollAfterwardsWorks() {
        var g = ScrollGuard()
        g.frame(device: 0, locked: true, now: 0)
        g.frame(device: 0, locked: false, now: 0.2)
        expect(!drop(&g, phase: 1, 1.0))
        expect(!drop(&g, phase: 2, 1.05))
        expect(!drop(&g, phase: 0, momentum: 2, 1.5))                 // its own coasting is kept
        expect(g.isIdle(now: 1.5))
    }

    func testOrdinaryScrollingIsNeverTouched() {
        var g = ScrollGuard()
        for k in 0..<10 { g.frame(device: 0, locked: false, now: Double(k) * 0.01) }
        expect(!drop(&g, phase: 1, 0.05) && !drop(&g, phase: 0, momentum: 2, 0.3))
        expect(g.isIdle(now: 0.3))                                    // the filter stays off
    }

    func testLostLiftFrameNeverBlocksForever() {
        var g = ScrollGuard()
        g.frame(device: 0, locked: true, now: 0)                      // then no more frames
        expect(drop(&g, 0.2))
        expect(!drop(&g, phase: 1, 5))
        expect(g.isIdle(now: 5))
    }

    func testCoastingBlockExpires() {
        var g = ScrollGuard()
        g.frame(device: 0, locked: true, now: 0)
        g.frame(device: 0, locked: false, now: 0.1)
        expect(!g.isIdle(now: 1))
        expect(g.isIdle(now: 0.1 + ScrollGuard.momentumMax + 0.01))   // the filter goes off on its own
        expect(!drop(&g, phase: 0, momentum: 2, 0.1 + ScrollGuard.momentumMax + 0.02))
    }

    func testSettingDecodes() throws {
        expect(GestureConfig().blockScroll)
        let off = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"blockScroll": false}"#.utf8))
        expect(!off.blockScroll)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ScrollGuardTests: Suite {
    static var tests: [Test<ScrollGuardTests>] { [
        ("testFingersLiftingOneByOneDontScroll", ScrollGuardTests.testFingersLiftingOneByOneDontScroll),
        ("testRestingThumbDoesntKeepScrollingBlocked", ScrollGuardTests.testRestingThumbDoesntKeepScrollingBlocked),
        ("testMouseWheelIsNeverBlocked", ScrollGuardTests.testMouseWheelIsNeverBlocked),
        ("testSecondTrackpadCantEndTheFirstsSwipe", ScrollGuardTests.testSecondTrackpadCantEndTheFirstsSwipe),
        ("testANewScrollAfterwardsWorks", ScrollGuardTests.testANewScrollAfterwardsWorks),
        ("testOrdinaryScrollingIsNeverTouched", ScrollGuardTests.testOrdinaryScrollingIsNeverTouched),
        ("testLostLiftFrameNeverBlocksForever", ScrollGuardTests.testLostLiftFrameNeverBlocksForever),
        ("testCoastingBlockExpires", ScrollGuardTests.testCoastingBlockExpires),
        ("testSettingDecodes", ScrollGuardTests.testSettingDecodes),
    ] }
}
