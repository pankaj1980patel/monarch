import CoreGraphics
import Foundation
import MonarchCore

struct FocusTests {
    func cand(_ id: UInt32, _ f: CGRect, pid: Int32 = 1, min: Bool = false, hidden: Bool = false) -> FocusCandidate {
        FocusCandidate(id: id, pid: pid, frame: f, isMinimized: min, appHidden: hidden)
    }
    let onLG = CGRect(x: 100, y: 100, width: 800, height: 600)
    let onLG2 = CGRect(x: 1200, y: 100, width: 800, height: 600)
    let onMac = CGRect(x: 600, y: 1500, width: 700, height: 500)
    // Hidden-workspace windows are parked past the MacBook's bottom-right corner.
    let parked = CGRect(x: 1999, y: 2310, width: 700, height: 500)

    func testUsableExcludesParkedMinimizedHidden() {
        expect(FocusLogic.isUsable(cand(1, onMac), on: mac, in: [lg, mac]))
        expect(!FocusLogic.isUsable(cand(1, parked), on: mac, in: [lg, mac]))
        expect(!FocusLogic.isUsable(cand(1, onMac, min: true), on: mac, in: [lg, mac]))
        expect(!FocusLogic.isUsable(cand(1, onMac, hidden: true), on: mac, in: [lg, mac]))
        expect(!FocusLogic.isUsable(cand(1, onLG), on: mac, in: [lg, mac]))
    }

    func testAlreadyFocusedThereDoesNothing() {
        let w: [UInt32: FocusCandidate] = [1: cand(1, onMac), 2: cand(2, onLG)]
        var h = FocusHistory(); h.record(window: 2, display: 1)
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: 1, windows: w, history: h, zOrder: { [] }) == nil)
    }

    func testPrefersLastUsedThenMRUThenTopmost() {
        // Two iTerms (same pid), one per screen, plus Slack on the MacBook used last there.
        let w: [UInt32: FocusCandidate] = [1: cand(1, onLG, pid: 10), 2: cand(2, onMac, pid: 10), 3: cand(3, onMac, pid: 20)]
        var h = FocusHistory()
        h.record(window: 2, display: 2)
        h.record(window: 3, display: 2)          // Slack was the last used on the MacBook
        h.record(window: 1, display: 1)          // now working in iTerm on the LG
        // The Dock raised every iTerm window, so the MacBook's iTerm is in front: Slack still
        // wins, because iTerm was used before (only a never-used front window beats history).
        let pick = FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: 1, windows: w, history: h,
                                              zOrder: { [2, 3, 1] })
        expect(pick == 3)                        // Slack, not the other iTerm

        // Last-used window was parked (workspace switched): falls back to MRU on that screen.
        var w2 = w; w2[3] = cand(3, parked, pid: 20)
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: 1, windows: w2, history: h, zOrder: { [] }) == 2)

        // No history at all: top-most usable window from z-order.
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: 1, windows: w, history: FocusHistory(),
                                          zOrder: { [1, 3, 2] }) == 3)
    }

    func testHistoryForgetAndLimit() {
        var h = FocusHistory()
        for i in 1...70 { h.record(window: UInt32(i), display: 1) }
        expect(h.mru.count == FocusHistory.mruLimit && h.mru.first == 70)
        h.forget(window: 70)
        expect(h.lastByDisplay[1] == nil && h.mru.first == 69)
        h.record(window: 5, display: 2)
        h.keepDisplays([1])
        expect(h.lastByDisplay[2] == nil)
    }

    func testDirectionPicksStraightAheadOverSideways() {
        let from = CGRect(x: 1000, y: 500, width: 200, height: 200)
        let ahead = cand(1, CGRect(x: 400, y: 500, width: 200, height: 200))     // far, straight west
        let side = cand(2, CGRect(x: 750, y: 150, width: 200, height: 200))      // close, up-left
        let behind = cand(3, CGRect(x: 1500, y: 500, width: 200, height: 200))
        expect(FocusLogic.window(in: .west, from: from, candidates: [ahead, side, behind]) == 1)
        expect(FocusLogic.window(in: .east, from: from, candidates: [ahead, side, behind]) == 3)
        expect(FocusLogic.window(in: .south, from: from, candidates: [ahead, side, behind]) == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FocusTests: Suite {
    static var tests: [Test<FocusTests>] { [
        ("testUsableExcludesParkedMinimizedHidden", FocusTests.testUsableExcludesParkedMinimizedHidden),
        ("testAlreadyFocusedThereDoesNothing", FocusTests.testAlreadyFocusedThereDoesNothing),
        ("testPrefersLastUsedThenMRUThenTopmost", FocusTests.testPrefersLastUsedThenMRUThenTopmost),
        ("testHistoryForgetAndLimit", FocusTests.testHistoryForgetAndLimit),
        ("testDirectionPicksStraightAheadOverSideways", FocusTests.testDirectionPicksStraightAheadOverSideways),
    ] }
}

struct FocusRegressionTests {
    func cand(_ id: UInt32, _ f: CGRect, min: Bool = false, hidden: Bool = false) -> FocusCandidate {
        FocusCandidate(id: id, pid: 1, frame: f, isMinimized: min, appHidden: hidden)
    }
    func at(_ cx: CGFloat, _ cy: CGFloat) -> CGRect { CGRect(x: cx - 5, y: cy - 5, width: 10, height: 10) }

    func testVisibleFraction() {
        let area = CGRect(x: 0, y: 0, width: 100, height: 100)
        expect(FocusLogic.visibleFraction(CGRect(x: 10, y: 10, width: 20, height: 20), on: area) == 1)
        expect(FocusLogic.visibleFraction(CGRect(x: 200, y: 200, width: 20, height: 20), on: area) == 0)
        expect(FocusLogic.visibleFraction(CGRect(x: 100, y: 0, width: 20, height: 20), on: area) == 0)    // touching
        expect(FocusLogic.visibleFraction(CGRect(x: 90, y: 0, width: 20, height: 20), on: area) == 0.5)
        expect(FocusLogic.visibleFraction(CGRect(x: 90, y: 90, width: 20, height: 20), on: area) == 0.25)
        expect(FocusLogic.visibleFraction(CGRect(x: -50, y: -50, width: 200, height: 200), on: area) == 0.25)
        expect(FocusLogic.visibleFraction(CGRect(x: 0, y: 0, width: 0, height: 20), on: area) == 0)
        expect(FocusLogic.visibleFraction(CGRect(x: 0, y: 0, width: 20, height: 0), on: area) == 0)
        expect(FocusLogic.visibleFraction(CGRect(x: 10, y: 10, width: 20, height: 20), on: CGRect(x: 0, y: 0, width: 0, height: 0)) == 0)
        expect(FocusLogic.minVisibleFraction == 0.3)
    }

    func testIsUsableAtMinVisibleBoundary() {
        // 30 of 100 pt visible on the LG's left edge: exactly the minimum, still usable.
        let edge = CGRect(x: -70, y: 500, width: 100, height: 100)
        expect(FocusLogic.isUsable(cand(1, edge), on: lg, in: [lg, mac]))
        expect(!FocusLogic.isUsable(cand(1, CGRect(x: -71, y: 500, width: 100, height: 100)), on: lg, in: [lg, mac]))
        // A window is only usable on the display that holds most of it.
        expect(!FocusLogic.isUsable(cand(1, edge), on: mac, in: [lg, mac]))
        // Minimized or hidden-app windows are never usable.
        expect(!FocusLogic.isUsable(cand(1, at(500, 500), min: true), on: lg, in: [lg, mac]))
        expect(!FocusLogic.isUsable(cand(1, at(500, 500), hidden: true), on: lg, in: [lg, mac]))
    }

    func testHistoryBehaviour() {
        var h = FocusHistory()
        expect(FocusHistory.mruLimit == 60 && h.mru.isEmpty && h.lastByDisplay.isEmpty)
        h.record(window: 1, display: 10)
        h.record(window: 2, display: 10)
        h.record(window: 3, display: 20)
        expect(h.mru == [3, 2, 1] && h.lastByDisplay == [10: 2, 20: 3])
        h.record(window: 1, display: 20)                       // re-recording moves to front, no duplicate
        expect(h.mru == [1, 3, 2] && h.lastByDisplay[20] == 1 && h.lastByDisplay[10] == 2)
        // Forget removes from mru and from every display that pointed at it.
        h.record(window: 1, display: 10)
        expect(h.lastByDisplay == [10: 1, 20: 1])
        h.forget(window: 1)
        expect(h.mru == [3, 2] && h.lastByDisplay.isEmpty)
        h.forget(window: 999)                                  // unknown: no-op
        expect(h.mru == [3, 2])
        h.record(window: 5, display: 10); h.record(window: 6, display: 20)
        h.keepDisplays([20])
        expect(h.lastByDisplay == [20: 6] && h.mru.contains(5))      // mru is not display-bound
        h.keepDisplays([])
        expect(h.lastByDisplay.isEmpty)
        // MRU is capped at 60, newest first.
        var big = FocusHistory()
        for i in 1...70 { big.record(window: UInt32(i), display: 1) }
        expect(big.mru.count == 60 && big.mru.first == 70 && big.mru.last == 11)
        big.record(window: 11, display: 1)                     // already inside: stays at 60
        expect(big.mru.count == 60 && big.mru.first == 11 && big.mru.last == 12)
    }

    /// Chrome in use, Code comes forward: macOS first reports the Code window it had focused
    /// before (gst), then the one clicked (kurento). gst was never used.
    func testAppComingForwardDoesNotCountItsOldWindow() {
        let gst: UInt32 = 1, kurento: UInt32 = 2, chrome: UInt32 = 3, code: Int32 = 100
        func inChrome() -> FocusHistory {
            var h = FocusHistory()
            for w in [kurento, gst, chrome] { h.record(window: w, display: 1) }
            return h
        }
        var h = inChrome()
        h.recordActivation(window: gst, display: 1, pid: code, now: 10)
        h.settleActivation(window: kurento, pid: code, now: 10.1)
        h.record(window: kurento, display: 1)
        expect(h.mru == [kurento, chrome, gst])                // the bug: [kurento, gst, chrome]
        // The old window reported twice before the clicked one: still not used.
        h = inChrome()
        h.recordActivation(window: gst, display: 1, pid: code, now: 10)
        h.settleActivation(window: gst, pid: code, now: 10.05)
        h.record(window: gst, display: 1)
        h.settleActivation(window: kurento, pid: code, now: 10.1)
        h.record(window: kurento, display: 1)
        expect(h.mru == [kurento, chrome, gst])
        // Nothing follows: the old window is the one in use.
        h = inChrome()
        h.recordActivation(window: gst, display: 1, pid: code, now: 10)
        h.settleActivation(window: gst, pid: code, now: 10.1)
        expect(h.mru == [gst, chrome, kurento] && h.lastByDisplay[1] == gst)
        // Much later, or another app's window: both were used.
        h.settleActivation(window: kurento, pid: code, now: 12)
        h.record(window: kurento, display: 1)
        expect(h.mru == [kurento, gst, chrome])
        h = inChrome()
        h.recordActivation(window: gst, display: 1, pid: code, now: 10)
        h.settleActivation(window: 9, pid: 200, now: 10.1)
        expect(h.mru == [gst, chrome, kurento])
        // A window not used before leaves the list again; the display's last window returns.
        h = FocusHistory()
        h.record(window: chrome, display: 1)
        h.recordActivation(window: gst, display: 1, pid: code, now: 10)
        h.settleActivation(window: kurento, pid: code, now: 10.1)
        expect(h.mru == [chrome] && h.lastByDisplay[1] == chrome)
    }

    func testPickedWindowWithNoKnownDisplayIsStillRecent() {
        var h = FocusHistory()
        h.record(window: 1, display: 1)
        h.record(window: 2, display: nil)
        expect(h.mru == [2, 1] && h.lastByDisplay == [1: 1])
    }

    func testWindowForScreenFallbacks() {
        let a = cand(1, at(500, 500)), b = cand(2, at(1500, 500)), m = cand(3, at(1000, 1900))
        let wins: [UInt32: FocusCandidate] = [1: a, 2: b, 3: m]
        var h = FocusHistory()
        // Focused window already usable on the display: nothing to do (and no z-order lookup).
        nonisolated(unsafe) var zCalls = 0
        let z: () -> [UInt32] = { zCalls += 1; return [2, 1] }
        expect(FocusLogic.windowForScreen(lg, displays: [lg, mac], focused: 1, windows: wins, history: h, zOrder: z) == nil)
        expect(zCalls == 0)
        // Last used on that display wins over the MRU.
        h.record(window: 1, display: 1)
        h.record(window: 2, display: 2)      // recorded against another display, ignored for the LG
        h.record(window: 3, display: 3)
        expect(FocusLogic.windowForScreen(lg, displays: [lg, mac], focused: 3, windows: wins, history: h, zOrder: z) == 1)
        expect(zCalls == 1)                  // the front window (2) was used before: history decides
        // Last used is gone: MRU supplies the next one on that display.
        var w2 = wins; w2[1] = cand(1, at(500, 500), min: true)
        expect(FocusLogic.windowForScreen(lg, displays: [lg, mac], focused: 3, windows: w2, history: h, zOrder: z) == 2)
        // Nothing in history: top-most in z-order.
        let fresh = FocusHistory()
        expect(FocusLogic.windowForScreen(lg, displays: [lg, mac], focused: 3, windows: wins, history: fresh, zOrder: z) == 2)
        expect(zCalls == 3)
        // z-order skips unusable windows.
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: 1, windows: wins, history: fresh, zOrder: { [1, 2, 3] }) == 3)
        // Nothing usable anywhere: nil. Focused id unknown to the window list counts as not usable.
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: 77, windows: [1: a], history: fresh, zOrder: { [1, 99] }) == nil)
        expect(FocusLogic.windowForScreen(lg, displays: [lg, mac], focused: nil, windows: [:], history: fresh, zOrder: { [] }) == nil)
        // Focused is minimized: not "already there".
        expect(FocusLogic.windowForScreen(lg, displays: [lg, mac], focused: 1, windows: [1: cand(1, at(500, 500), min: true), 2: b], history: fresh, zOrder: { [2] }) == 2)
    }

    func testDirectionalTiesAndCone() {
        let from = CGRect(x: 500, y: 500, width: 100, height: 100)         // centre (550, 550)
        // Tie: equal score above and below, the first listed wins.
        let up = cand(1, at(850, 450)), dn = cand(2, at(850, 650))
        expect(FocusLogic.window(in: .east, from: from, candidates: [up, dn]) == 1)
        expect(FocusLogic.window(in: .east, from: from, candidates: [dn, up]) == 2)
        // 45 degrees exactly is inside the cone; beyond is out.
        expect(FocusLogic.window(in: .east, from: from, candidates: [cand(3, at(850, 850))]) == 3)
        expect(FocusLogic.window(in: .east, from: from, candidates: [cand(3, at(850, 851))]) == nil)
        // Straight ahead far beats close but off to the side.
        expect(FocusLogic.window(in: .east, from: from, candidates: [cand(4, at(800, 700)), cand(5, at(900, 550))]) == 5)
        // Behind, itself, minimized, app-hidden are never picked.
        expect(FocusLogic.window(in: .east, from: from, candidates: [cand(6, at(300, 550)), cand(7, from)]) == nil)
        expect(FocusLogic.window(in: .east, from: from, candidates: [cand(8, at(850, 550), min: true), cand(9, at(900, 550), hidden: true)]) == nil)
        expect(FocusLogic.window(in: .east, from: from, candidates: []) == nil)
        // All four directions.
        let cs = [cand(10, at(250, 550)), cand(11, at(850, 550)), cand(12, at(550, 250)), cand(13, at(550, 850))]
        expect(FocusLogic.window(in: .west, from: from, candidates: cs) == 10)
        expect(FocusLogic.window(in: .east, from: from, candidates: cs) == 11)
        expect(FocusLogic.window(in: .north, from: from, candidates: cs) == 12)       // y grows downwards
        expect(FocusLogic.window(in: .south, from: from, candidates: cs) == 13)
        // Same direction: nearer wins.
        expect(FocusLogic.window(in: .west, from: from, candidates: [cand(14, at(100, 550)), cand(15, at(300, 550))]) == 15)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FocusRegressionTests: Suite {
    static var tests: [Test<FocusRegressionTests>] { [
        ("testVisibleFraction", FocusRegressionTests.testVisibleFraction),
        ("testIsUsableAtMinVisibleBoundary", FocusRegressionTests.testIsUsableAtMinVisibleBoundary),
        ("testHistoryBehaviour", FocusRegressionTests.testHistoryBehaviour),
        ("testAppComingForwardDoesNotCountItsOldWindow", FocusRegressionTests.testAppComingForwardDoesNotCountItsOldWindow),
        ("testPickedWindowWithNoKnownDisplayIsStillRecent", FocusRegressionTests.testPickedWindowWithNoKnownDisplayIsStillRecent),
        ("testWindowForScreenFallbacks", FocusRegressionTests.testWindowForScreenFallbacks),
        ("testDirectionalTiesAndCone", FocusRegressionTests.testDirectionalTiesAndCone),
    ] }
}

struct FocusedWindowsTests {
    func testClosingTheFocusedWindowClearsIt() {
        var f = FocusedWindows()
        f.set(100, 1)
        f.windowClosed(1, of: 100)                                 // the app's last window closed
        expect(f[100] == nil)
    }

    func testClosingAnotherWindowKeepsFocus() {
        var f = FocusedWindows()
        f.set(100, 1)
        f.windowClosed(2, of: 100)
        f.windowClosed(1, of: 200)                                 // same id, other app
        expect(f[100] == 1)
    }

    func testSetNilAndQuit() {
        var f = FocusedWindows()
        f.set(100, 1); f.set(200, 5)
        f.set(100, nil)
        expect(f[100] == nil && f[200] == 5)
        f.appQuit(200)
        expect(f[200] == nil && f.byPID.isEmpty)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FocusedWindowsTests: Suite {
    static var tests: [Test<FocusedWindowsTests>] { [
        ("testClosingTheFocusedWindowClearsIt", FocusedWindowsTests.testClosingTheFocusedWindowClearsIt),
        ("testClosingAnotherWindowKeepsFocus", FocusedWindowsTests.testClosingAnotherWindowKeepsFocus),
        ("testSetNilAndQuit", FocusedWindowsTests.testSetNilAndQuit),
    ] }
}

/// Clicking a visible VS Code window while another VS Code window is parked on workspace 2:
/// macOS first reports the parked one as focused. That must not switch to workspace 2.
struct FocusRevealTests {
    func testClickOnVisibleWindowOfTheSameAppDoesntSwitch() {
        // Focus moved on to the clicked window before the wait ended.
        expect(!FocusReveal.shouldReveal(stillFocused: false, stillParkedOrStranded: true, operationSince: false))
    }

    func testDockClickStillShowsTheParkedWindow() {
        // Nothing else took focus: the parked window really was asked for.
        expect(FocusReveal.shouldReveal(stillFocused: true, stillParkedOrStranded: true, operationSince: false))
    }

    func testNoRevealAfterAnotherOperationOrOnceShown() {
        expect(!FocusReveal.shouldReveal(stillFocused: true, stillParkedOrStranded: true, operationSince: true))
        expect(!FocusReveal.shouldReveal(stillFocused: true, stillParkedOrStranded: false, operationSince: false))
    }

    func testWaits() {
        expect(FocusReveal.delay(clickedVisibleWindowOfSameApp: true) > FocusReveal.delay(clickedVisibleWindowOfSameApp: false))
        expect(FocusReveal.wait >= 0.2 && FocusReveal.waitAfterClick <= 1.0)   // a Dock click still feels immediate enough
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FocusRevealTests: Suite {
    static var tests: [Test<FocusRevealTests>] { [
        ("testClickOnVisibleWindowOfTheSameAppDoesntSwitch", FocusRevealTests.testClickOnVisibleWindowOfTheSameAppDoesntSwitch),
        ("testDockClickStillShowsTheParkedWindow", FocusRevealTests.testDockClickStillShowsTheParkedWindow),
        ("testNoRevealAfterAnotherOperationOrOnceShown", FocusRevealTests.testNoRevealAfterAnotherOperationOrOnceShown),
        ("testWaits", FocusRevealTests.testWaits),
    ] }
}

/// WhatsApp opened from a notification on the MacBook: its focus came before Monarch knew the
/// window, so Slack stayed "last used" there, and moving the mouse over raised Slack over it.
struct NewWindowFocusTests {
    func cand(_ id: UInt32, _ f: CGRect, pid: Int32) -> FocusCandidate {
        FocusCandidate(id: id, pid: pid, frame: f, isMinimized: false, appHidden: false)
    }

    func testNeverUsedFrontWindowBeatsLastUsed() {
        let onMac = CGRect(x: 600, y: 1500, width: 700, height: 500), onLG = CGRect(x: 100, y: 100, width: 800, height: 600)
        let slack: UInt32 = 3, whatsapp: UInt32 = 4, code: UInt32 = 1
        let w = [code: cand(code, onLG, pid: 10), slack: cand(slack, onMac, pid: 20), whatsapp: cand(whatsapp, onMac, pid: 30)]
        var h = FocusHistory()
        h.record(window: slack, display: 2)
        h.record(window: code, display: 1)
        // WhatsApp is in front on the MacBook and was never recorded: it gets focus, Slack stays behind.
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: code, windows: w, history: h,
                                          zOrder: { [code, whatsapp, slack] }) == whatsapp)
        // Once WhatsApp is recorded as used, history decides as before (Slack last used there).
        h.record(window: whatsapp, display: 2); h.record(window: slack, display: 2); h.record(window: code, display: 1)
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: code, windows: w, history: h,
                                          zOrder: { [code, whatsapp, slack] }) == slack)
        // Slack in front and last used: Slack (no change).
        expect(FocusLogic.windowForScreen(mac, displays: [lg, mac], focused: code, windows: w, history: h,
                                          zOrder: { [slack, whatsapp] }) == slack)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension NewWindowFocusTests: Suite {
    static var tests: [Test<NewWindowFocusTests>] { [
        ("testNeverUsedFrontWindowBeatsLastUsed", NewWindowFocusTests.testNeverUsedFrontWindowBeatsLastUsed),
    ] }
}
