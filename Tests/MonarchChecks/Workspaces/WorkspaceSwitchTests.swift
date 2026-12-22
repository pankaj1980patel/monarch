import CoreGraphics
import Foundation
import MonarchCore

/// Replays quick workspace switches where each switch starts before the previous one's window
/// moves have been read back (what the engine sees lags what was asked for).
struct FastWorkspaceSwitchTests {
    let d = Display(id: 1, name: "Built-in", isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                    visibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 775), uuid: "D1")
    let parkedFrame = CGRect(x: 1279, y: 759, width: 600, height: 400)

    struct Sim {
        var state = WorkspaceState()
        var moves = MovesInFlight()
        var seq = 1
        /// Frames as the engine knows them (lagging: updated only by `settle`).
        var seen: [UInt32: CGRect]
        /// Frames the queued moves will produce.
        var pending: [UInt32: CGRect] = [:]
    }

    func visible(_ s: Sim) -> [UInt32] {
        s.seen.keys.sorted().filter { id in
            !s.state.isParked(id) && FocusLogic.visibleFraction(s.seen[id]!, on: d.frame) >= FocusLogic.minVisibleFraction
        }
    }

    /// What WorkspaceManager.switchTo does, without applying any move yet.
    func switchTo(_ n: Int, _ s: inout Sim) {
        let cur = s.state.activeWorkspace(d.uuid)
        guard n != cur else { return }
        let leaving = WorkspaceSwitch.leaving(visible: visible(s), restoring: s.moves.restoring,
                                              isParked: { s.state.isParked($0) },
                                              displayOf: { Geometry.display(for: $0, in: [d])?.id }, display: d.id)
        for (z, id) in leaving.enumerated() {
            let f = s.moves.restoreTarget(id) ?? s.seen[id]!
            s.state.hidden[id] = ParkedWindow(ws: cur, scr: d.uuid, x: f.minX - d.visibleFrame.minX,
                                                      y: f.minY - d.visibleFrame.minY, w: f.width, h: f.height, z: z + 1)
            s.moves.parkStarted(id)
            s.pending[id] = parkedFrame
        }
        for (id, e) in s.state.incoming(n, on: d.uuid) {
            s.state.hidden.removeValue(forKey: id)
            let target = e.relativeFrame.offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)
            s.moves.restoreStarted(id, to: target, seq: s.seq)
            s.pending[id] = target
        }
        s.state.active[d.uuid] = n
    }

    /// Every queued move lands and is read back.
    func settle(_ s: inout Sim) {
        for (id, f) in s.pending {
            s.seen[id] = f
            if s.moves.isParking(id) { s.moves.parkFinished(id) }
            if s.moves.restoreTarget(id) != nil { s.moves.restoreArrived(id) }      // seen on screen
        }
        s.pending.removeAll()
    }

    /// Workspace of each window: parked entry, or the active one if on screen.
    func where_(_ s: Sim) -> [UInt32: Int] {
        var out: [UInt32: Int] = [:]
        for id in s.seen.keys {
            if let e = s.state.parked(id) { out[id] = e.ws }
            else if FocusLogic.visibleFraction(s.seen[id]!, on: d.frame) >= FocusLogic.minVisibleFraction { out[id] = s.state.activeWorkspace(d.uuid) }
        }
        return out
    }

    func start() -> Sim {
        // 1 on workspace 1 (showing), 2 on workspace 2, 3 on workspace 3.
        var s = Sim(seen: [1: CGRect(x: 0, y: 25, width: 600, height: 400), 2: parkedFrame, 3: parkedFrame])
        s.state.active[d.uuid] = 1
        s.state.hidden[2] = ParkedWindow(ws: 2, scr: d.uuid, x: 100, y: 0, w: 600, h: 400, z: 1)
        s.state.hidden[3] = ParkedWindow(ws: 3, scr: d.uuid, x: 200, y: 0, w: 600, h: 400, z: 1)
        return s
    }

    func testSecondSwitchBeforeTheFirstLandsKeepsWindowsOnTheirWorkspaces() {
        var s = start()
        switchTo(2, &s)                          // ⌥2: window 2 on its way back
        switchTo(3, &s)                          // ⌥3 right away: window 2 hasn't landed yet
        settle(&s)
        expect(where_(s) == [1: 1, 2: 2, 3: 3])  // window 2 used to end up on workspace 3
        // Window 2 keeps its own frame (the restore's target), not the parked one.
        expect(s.state.parked(2)?.relativeFrame == CGRect(x: 100, y: 0, width: 600, height: 400))
    }

    func testRapidRoundTrip() {
        var s = start()
        switchTo(2, &s); switchTo(3, &s); switchTo(1, &s); switchTo(2, &s)
        settle(&s)
        expect(where_(s) == [1: 1, 2: 2, 3: 3])
        switchTo(3, &s); settle(&s); switchTo(1, &s); switchTo(3, &s); switchTo(2, &s); settle(&s)
        expect(where_(s) == [1: 1, 2: 2, 3: 3] && s.state.activeWorkspace(d.uuid) == 2)
    }

    func testSlowSwitchesStillWork() {
        var s = start()
        for n in [2, 3, 1, 3, 2, 1] { switchTo(n, &s); settle(&s); expect(where_(s) == [1: 1, 2: 2, 3: 3]) }
    }

    func testParkCountsSurviveOverlap() {
        var m = MovesInFlight()
        m.parkStarted(5)                          // switch 1 parks it
        m.restoreStarted(5, to: .zero, seq: 2)    // switch 2 brings it back
        m.parkStarted(5)                          // switch 3 parks it again
        m.parkFinished(5)                         // switch 1's park lands
        expect(m.isParking(5))                    // a set forgot this, and the window was dropped
        m.parkFinished(5)
        expect(!m.isParking(5))
        m.parkFinished(5)                         // extra finish: harmless
        expect(!m.isParking(5))
    }

    func testRestoreTargetIsTheNewest() {
        var m = MovesInFlight()
        let a = CGRect(x: 1, y: 1, width: 10, height: 10), b = CGRect(x: 2, y: 2, width: 10, height: 10)
        m.restoreStarted(7, to: a, seq: 1); m.restoreStarted(7, to: b, seq: 2)
        expect(m.restoreTarget(7) == b)
        m.restoreExpired(7, seq: 1)               // the older restore's safety net: ignored
        expect(m.restoreTarget(7) == b)
        m.restoreExpired(7, seq: 2)
        expect(m.restoreTarget(7) == nil && m.restoring.isEmpty)
    }

    /// A busy app (Chrome) can take longer than any short timer to move a window back. It must
    /// stay "on its way" until it's seen, so a ⌥ N meanwhile still takes it along.
    func testSlowRestoreStaysInFlightUntilSeen() {
        var m = MovesInFlight()
        m.restoreStarted(3, to: .zero, seq: 1)
        // No timer in between: still on its way (the 0.6 s timer dropped it here).
        expect(m.restoreTarget(3) != nil)
        m.restoreArrived(3)
        expect(m.restoreTarget(3) == nil)
        expect(MovesInFlight.restoreSafetyNet >= 3)
    }

    func testLeavingSkipsParkedAndOtherDisplays() {
        let other: UInt32 = 2
        let l = WorkspaceSwitch.leaving(visible: [10, 11], restoring: [12: .zero, 13: .zero, 10: .zero, 14: .zero],
                                        isParked: { $0 == 13 }, displayOf: { _ in 1 }, display: 1)
        expect(l == [12, 14, 10, 11])             // incoming first, then visible; 13 parked, 10 not twice
        expect(WorkspaceSwitch.leaving(visible: [10], restoring: [12: .zero], isParked: { _ in false },
                                       displayOf: { _ in other }, display: 1) == [10])
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FastWorkspaceSwitchTests: Suite {
    static var tests: [Test<FastWorkspaceSwitchTests>] { [
        ("testSecondSwitchBeforeTheFirstLandsKeepsWindowsOnTheirWorkspaces", FastWorkspaceSwitchTests.testSecondSwitchBeforeTheFirstLandsKeepsWindowsOnTheirWorkspaces),
        ("testRapidRoundTrip", FastWorkspaceSwitchTests.testRapidRoundTrip),
        ("testSlowSwitchesStillWork", FastWorkspaceSwitchTests.testSlowSwitchesStillWork),
        ("testParkCountsSurviveOverlap", FastWorkspaceSwitchTests.testParkCountsSurviveOverlap),
        ("testRestoreTargetIsTheNewest", FastWorkspaceSwitchTests.testRestoreTargetIsTheNewest),
        ("testLeavingSkipsParkedAndOtherDisplays", FastWorkspaceSwitchTests.testLeavingSkipsParkedAndOtherDisplays),
        ("testSlowRestoreStaysInFlightUntilSeen", FastWorkspaceSwitchTests.testSlowRestoreStaysInFlightUntilSeen),
    ] }
}

struct OperationSequenceTests {
    /// ⌥2 then ⌥3 quickly: switch 2 finishes last. It must not focus its top window (which
    /// switch 3 just parked): typing would go into a window you can't see.
    func testOlderSwitchFinishingLateDoesNotFocus() {
        var ops = OperationSequence()
        let s2 = ops.begin(displays: ["D1"], windows: [20, 10])         // parks 10, restores 20
        let s3 = ops.begin(displays: ["D1"], windows: [30, 20])         // parks 20, restores 30
        expect(ops.isLatest(s3, on: "D1"))                              // switch 3 may focus
        expect(!ops.isLatest(s2, on: "D1"))                             // switch 2's early / final focus: skipped
    }

    func testOtherDisplaysAreIndependent() {
        var ops = OperationSequence()
        let a = ops.begin(displays: ["D1"], windows: [1])
        let b = ops.begin(displays: ["D2"], windows: [2])
        expect(ops.isLatest(a, on: "D1") && ops.isLatest(b, on: "D2"))
        let all = ops.begin(displays: ["D1", "D2"], windows: [])        // ⌃⌥⇧ 0 touches every display
        expect(!ops.isLatest(a, on: "D1") && !ops.isLatest(b, on: "D2") && ops.isLatest(all, on: "D2"))
    }

    /// A late "not moved" from an older park must not delete the entry a newer switch saved.
    func testLateResultsForAWindowMovedSinceAreDropped() {
        var ops = OperationSequence()
        var hidden: [UInt32: Int] = [:]                                // window → workspace
        let s1 = ops.begin(displays: ["D1"], windows: [5]); hidden[5] = 1
        let s2 = ops.begin(displays: ["D1"], windows: [5]); hidden[5] = 4      // moved again
        // s1's park reports late: "not moved" would remove the entry.
        if ops.isLatest(s1, for: 5) { hidden.removeValue(forKey: 5) }
        expect(hidden[5] == 4)
        // s2's own result still applies.
        expect(ops.isLatest(s2, for: 5))
        // Windows the newer switch didn't touch keep the older switch's results.
        let s3 = ops.begin(displays: ["D1"], windows: [6])
        _ = ops.begin(displays: ["D1"], windows: [7])
        expect(ops.isLatest(s3, for: 6))
    }

    func testForgottenWindowAcceptsAnyResult() {
        var ops = OperationSequence()
        let s = ops.begin(displays: ["D1"], windows: [9])
        ops.forget(window: 9)                                           // closed
        expect(ops.isLatest(s, for: 9) && ops.isLatest(1_000, for: 42))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OperationSequenceTests: Suite {
    static var tests: [Test<OperationSequenceTests>] { [
        ("testOlderSwitchFinishingLateDoesNotFocus", OperationSequenceTests.testOlderSwitchFinishingLateDoesNotFocus),
        ("testOtherDisplaysAreIndependent", OperationSequenceTests.testOtherDisplaysAreIndependent),
        ("testLateResultsForAWindowMovedSinceAreDropped", OperationSequenceTests.testLateResultsForAWindowMovedSinceAreDropped),
        ("testForgottenWindowAcceptsAnyResult", OperationSequenceTests.testForgottenWindowAcceptsAnyResult),
    ] }
}

/// Quitting or restarting right after a switch: entries that no longer match where windows are.
struct InterruptedSwitchTests {
    func entry(ws: Int, scr: String = "ext") -> ParkedWindow { ParkedWindow(ws: ws, scr: scr, x: 0, y: 0, w: 100, h: 100, z: 1) }

    func testParkCutOffLeavesAVisibleWindowThatIsNotParked() {
        var s = WorkspaceState()
        s.hidden[1] = entry(ws: 2)                     // its park never ran: it shows
        s.hidden[2] = entry(ws: 2)                     // really parked
        s.hidden[3] = entry(ws: 3)                     // park still on its way: leave it
        let dropped = s.dropShown(shows: { $0 == 1 || $0 == 3 }, moving: { $0 == 3 })
        expect(dropped == [1])
        expect(!s.isParked(1) && s.isParked(2) && s.isParked(3))
    }

    func testRestoreCutOffIsBroughtBack() {
        // Display "ext" shows workspace 2; window 5's restore to it was cut off by a restart and
        // kept as an entry on workspace 2. Window 6 is on hidden workspace 3.
        var s = WorkspaceState()
        s.active["ext"] = 2
        s.hidden[5] = entry(ws: 2)
        s.hidden[6] = entry(ws: 3)
        s.hidden[7] = entry(ws: 1, scr: "builtin")     // builtin shows 1 (default): also stuck
        let stuck = s.takeOnShowingWorkspace { _ in true }
        expect(stuck.map(\.id) == [5, 7])
        expect(!s.isParked(5) && s.isParked(6) && !s.isParked(7))
    }

    func testIneligibleEntriesStay() {
        var s = WorkspaceState()
        s.hidden[5] = entry(ws: 1)
        expect(s.takeOnShowingWorkspace { _ in false }.isEmpty && s.isParked(5))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension InterruptedSwitchTests: Suite {
    static var tests: [Test<InterruptedSwitchTests>] { [
        ("testParkCutOffLeavesAVisibleWindowThatIsNotParked", InterruptedSwitchTests.testParkCutOffLeavesAVisibleWindowThatIsNotParked),
        ("testRestoreCutOffIsBroughtBack", InterruptedSwitchTests.testRestoreCutOffIsBroughtBack),
        ("testIneligibleEntriesStay", InterruptedSwitchTests.testIneligibleEntriesStay),
    ] }
}

/// Found by simulating the fixes on the real Mac.
struct SimulationFindingsTests {
    // ⌘H on TextEdit handed focus to VS Code, whose window was parked on workspace 2: Monarch
    // jumped to workspace 2. A hand-off isn't a request; a Dock click after it is.
    func testHidingAnAppIsAHandOffNotARequest() {
        expect(FocusReveal.isHandOff(secondsSinceAppGone: 0.05, secondsSinceClick: 30))     // ⌘H, no click
        expect(!FocusReveal.isHandOff(secondsSinceAppGone: 0.5, secondsSinceClick: 0.1))    // Dock click after it
        expect(!FocusReveal.isHandOff(secondsSinceAppGone: 5, secondsSinceClick: 30))       // long after: a real request
        // Decided after the 0.3 s wait; macOS reported the hide after the focus change.
        expect(FocusReveal.isHandOff(secondsSinceAppGone: 0.9, secondsSinceClick: 30, waited: 0.3))
    }

    // A switch 0.4 s after launch (a focus reveal) parked nothing: apps weren't all known yet.
    func testOperationsWaitForDiscovery() {
        let t = Discovery.settledAt(start: 100, otherApps: 20)
        expect(t > 100 + 0.15 + 20 * 0.02)                     // after the last app was asked
        expect(t < 100 + 3)                                    // but not long after
        expect(Discovery.settledAt(start: 0, otherApps: 40) > Discovery.settledAt(start: 0, otherApps: 5))
    }

    // A Dock click while a switch ran: the switch's own focus at the end took focus away from
    // the clicked app. The user's click wins.
    func testClickDuringAnOperationWinsOverItsFocus() {
        expect(FocusReveal.userClickedDuring(secondsSinceClick: 0.2, secondsSinceOperationStart: 0.4))
        expect(!FocusReveal.userClickedDuring(secondsSinceClick: 0.4, secondsSinceOperationStart: 0.4))   // the click that started it
        expect(!FocusReveal.userClickedDuring(secondsSinceClick: 0.37, secondsSinceOperationStart: 0.4))  // within 50 ms: its own
        expect(!FocusReveal.userClickedDuring(secondsSinceClick: 9, secondsSinceOperationStart: 0.4))     // before it
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SimulationFindingsTests: Suite {
    static var tests: [Test<SimulationFindingsTests>] { [
        ("testHidingAnAppIsAHandOffNotARequest", SimulationFindingsTests.testHidingAnAppIsAHandOffNotARequest),
        ("testClickDuringAnOperationWinsOverItsFocus", SimulationFindingsTests.testClickDuringAnOperationWinsOverItsFocus),
        ("testOperationsWaitForDiscovery", SimulationFindingsTests.testOperationsWaitForDiscovery),
    ] }
}
