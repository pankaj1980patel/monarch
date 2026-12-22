import CoreGraphics
import Foundation
import MonarchCore

struct HistoryTests {
    let f1 = CGRect(x: 0, y: 0, width: 100, height: 100)
    let f2 = CGRect(x: 50, y: 50, width: 200, height: 200)

    func cycleAdvancesOnlyWithinWindowForSameKeyAndWindow() {
        let h = WindowHistory()
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 10) == 0)
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 10.5) == 1)
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 11) == 2)
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 11.2) == 0)   // wraps
        expect(h.nextCycleIndex(key: "right", window: 1, count: 3, now: 11.3) == 0)  // other key
        expect(h.nextCycleIndex(key: "right", window: 1, count: 3, now: 13.0) == 0)  // too late
    }

    func fillToggleRoundTrip() {
        let h = WindowHistory()
        h.saveBeforeFill(3, f1)
        expect(h.peekBeforeFill(3) == f1)
        expect(h.takeBeforeFill(3) == f1)
        expect(h.takeBeforeFill(3) == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension HistoryTests: Suite {
    static var tests: [Test<HistoryTests>] { [
        ("cycleAdvancesOnlyWithinWindowForSameKeyAndWindow", HistoryTests.cycleAdvancesOnlyWithinWindowForSameKeyAndWindow),
        ("fillToggleRoundTrip", HistoryTests.fillToggleRoundTrip),
    ] }
}

struct HistoryRegressionTests {
    let f1 = CGRect(x: 0, y: 0, width: 100, height: 100)
    let f2 = CGRect(x: 50, y: 50, width: 200, height: 200)
    let f3 = CGRect(x: 9, y: 9, width: 9, height: 9)

    func testForgetResetsCycleForReusedID() {
        let h = WindowHistory()
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0) == 0)
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0.5) == 1)
        h.forget(1)                                   // closed; a new window reuses ID 1
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0.8) == 0)
        // Forgetting another window leaves the cycle alone.
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 1.0) == 1)
        h.forget(2)
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 1.2) == 2)
    }

    func testCycleResetRules() {
        expect(WindowHistory.cycleWindow == 1.5)
        let h = WindowHistory()
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0) == 0)
        // Exactly cycleWindow later: too late, restarts.
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 1.5) == 0)
        // 1.49 s after the previous press: advances. The window is measured from the last press.
        let g = WindowHistory()
        expect(g.nextCycleIndex(key: "left", window: 1, count: 3, now: 0) == 0)
        expect(g.nextCycleIndex(key: "left", window: 1, count: 3, now: 1.49) == 1)
        expect(g.nextCycleIndex(key: "left", window: 1, count: 3, now: 2.9) == 2)
        // Another window with the same key restarts at 0.
        let k = WindowHistory()
        expect(k.nextCycleIndex(key: "left", window: 1, count: 3, now: 0) == 0)
        expect(k.nextCycleIndex(key: "left", window: 2, count: 3, now: 0.1) == 0)
        // After switching windows, going back to window 1 restarts too.
        expect(k.nextCycleIndex(key: "left", window: 1, count: 3, now: 0.2) == 0)
        // A different key in between breaks the chain.
        let m = WindowHistory()
        _ = m.nextCycleIndex(key: "left", window: 1, count: 3, now: 0)
        _ = m.nextCycleIndex(key: "right", window: 1, count: 3, now: 0.1)
        expect(m.nextCycleIndex(key: "left", window: 1, count: 3, now: 0.2) == 0)
        // Wrap with count 2 and count 1.
        let w = WindowHistory()
        expect(w.nextCycleIndex(key: "a", window: 1, count: 2, now: 0) == 0)
        expect(w.nextCycleIndex(key: "a", window: 1, count: 2, now: 0.1) == 1)
        expect(w.nextCycleIndex(key: "a", window: 1, count: 2, now: 0.2) == 0)
        let one = WindowHistory()
        _ = one.nextCycleIndex(key: "a", window: 1, count: 1, now: 0)
        expect(one.nextCycleIndex(key: "a", window: 1, count: 1, now: 0.1) == 0)
    }

    func testFillSaveTakePeek() {
        let h = WindowHistory()
        expect(h.peekBeforeFill(1) == nil && h.takeBeforeFill(1) == nil)
        h.saveBeforeFill(1, f1)
        h.saveBeforeFill(1, f2)                                 // overwrite
        expect(h.peekBeforeFill(1) == f2 && h.peekBeforeFill(1) == f2)   // peek does not consume
        h.saveBeforeFill(2, f3)
        expect(h.takeBeforeFill(1) == f2 && h.takeBeforeFill(1) == nil && h.peekBeforeFill(2) == f3)
        expect(h.takeBeforeFill(2) == f3 && h.takeBeforeFill(2) == nil)
    }

    func testForgetClearsWindowOnly() {
        let h = WindowHistory()
        h.saveBeforeFill(1, f2)
        h.saveBeforeFill(2, f3)
        h.forget(1)
        expect(h.peekBeforeFill(1) == nil && h.takeBeforeFill(1) == nil)
        expect(h.peekBeforeFill(2) == f3)
        h.forget(99)                                            // unknown: no-op
        expect(h.peekBeforeFill(2) == f3)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension HistoryRegressionTests: Suite {
    static var tests: [Test<HistoryRegressionTests>] { [
        ("testCycleResetRules", HistoryRegressionTests.testCycleResetRules),
        ("testFillSaveTakePeek", HistoryRegressionTests.testFillSaveTakePeek),
        ("testForgetClearsWindowOnly", HistoryRegressionTests.testForgetClearsWindowOnly),
        ("testForgetResetsCycleForReusedID", HistoryRegressionTests.testForgetResetsCycleForReusedID),
    ] }
}

struct FillToggleTests {
    let area = CGRect(x: 0, y: 25, width: 1280, height: 775)
    let small = CGRect(x: 100, y: 100, width: 600, height: 400)

    func testFillThenRestore() {
        expect(FillToggle.step(current: small, area: area, saved: nil) == .fill)
        expect(FillToggle.step(current: area, area: area, saved: small) == .restore(small))
    }

    func testAlreadyFilledWithNothingSavedDoesNothing() {
        // It used to save the full frame here, so the toggle "restored" to the same frame forever.
        expect(FillToggle.step(current: area, area: area, saved: nil) == .nothing)
        let nearly = area.insetBy(dx: 2, dy: 1)                    // within the 4 pt tolerance
        expect(FillToggle.step(current: nearly, area: area, saved: nil) == .nothing)
    }

    func testNotFilledIgnoresStaleSavedFrame() {
        expect(FillToggle.step(current: small, area: area, saved: CGRect(x: 1, y: 1, width: 9, height: 9)) == .fill)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FillToggleTests: Suite {
    static var tests: [Test<FillToggleTests>] { [
        ("testFillThenRestore", FillToggleTests.testFillThenRestore),
        ("testAlreadyFilledWithNothingSavedDoesNothing", FillToggleTests.testAlreadyFilledWithNothingSavedDoesNothing),
        ("testNotFilledIgnoresStaleSavedFrame", FillToggleTests.testNotFilledIgnoresStaleSavedFrame),
    ] }
}
