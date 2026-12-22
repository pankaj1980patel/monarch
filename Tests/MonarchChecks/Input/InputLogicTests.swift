import CoreGraphics
import Foundation
import MonarchCore

/// Pure logic behind the mouse tracker, the pin copies, the scroll guard and the Dock shortcut parse.
struct InputLogicTests {
    func testDisplayHitTest() {
        let list: [(id: UInt32, frame: CGRect)] = [(1, CGRect(x: 0, y: 0, width: 100, height: 100)),
                                                    (2, CGRect(x: 100, y: 0, width: 100, height: 100))]
        expect(DisplayHitTest.id(at: CGPoint(x: 50, y: 50), in: list) == 1)
        expect(DisplayHitTest.id(at: CGPoint(x: 100, y: 50), in: list) == 2)      // the shared edge belongs to the right one
        expect(DisplayHitTest.id(at: CGPoint(x: 500, y: 50), in: list) == nil)
        expect(DisplayHitTest.id(at: .zero, in: []) == nil)
    }

    func testPinVisibility() {
        var asked = 0
        func show(permitted: Bool = true, front: Bool = false, held: Bool = false, showing: Bool = true) -> Bool {
            PinVisibility.decide(permitted: permitted, ownerIsFront: front, held: held, windowShowing: { asked += 1; return showing }())
        }
        expect(show())
        expect(!show(permitted: false) && !show(front: true) && !show(held: true) && !show(showing: false))
        asked = 0
        _ = show(front: true)
        expect(asked == 0)                                             // the window server isn't asked when something cheaper says no
        expect(PinVisibility.needsFastPolling(anyVisible: true, anyOwnerBehind: false))
        expect(PinVisibility.needsFastPolling(anyVisible: false, anyOwnerBehind: true))
        expect(!PinVisibility.needsFastPolling(anyVisible: false, anyOwnerBehind: false))
    }

    func testSymbolicHotKeyModifiers() {
        let m = SymbolicHotKeyModifiers(mask: 0x40000 | 0x800000)       // ⌃ and fn (the default for App Exposé is ⌃↓)
        expect(m.control && m.function && !m.shift && !m.option && !m.command)
        expect(SymbolicHotKeyModifiers(mask: 0) == SymbolicHotKeyModifiers())
        let all = SymbolicHotKeyModifiers(mask: 0x20000 | 0x40000 | 0x80000 | 0x100000)
        expect(all.shift && all.control && all.option && all.command && !all.function)
    }

    func testScrollGuardLockedAndIdleDeadline() {
        var g = ScrollGuard()
        expect(!g.isLocked)
        expect(g.frame(device: 0, locked: true, now: 1))
        expect(g.isLocked)
        expect(!g.isIdle(now: 1.1))
        g.frame(device: 0, locked: false, now: 1.2)
        expect(!g.isLocked)
        expect(!g.isIdle(now: 1.3))                                    // still in the tail
        expect(g.isIdle(now: 1.2 + ScrollGuard.momentumMax + 0.1))     // a check at tail + momentum finds it idle
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension InputLogicTests: Suite {
    static var tests: [Test<InputLogicTests>] { [
        ("testDisplayHitTest", InputLogicTests.testDisplayHitTest),
        ("testPinVisibility", InputLogicTests.testPinVisibility),
        ("testSymbolicHotKeyModifiers", InputLogicTests.testSymbolicHotKeyModifiers),
        ("testScrollGuardLockedAndIdleDeadline", InputLogicTests.testScrollGuardLockedAndIdleDeadline),
    ] }
}
