import CoreGraphics
import Foundation
import MonarchCore

/// A monitor that blinks off and on must not bring every window back.
struct DisplayArrangementTests {
    let a: Set<String> = ["builtin@0,0,1512,982", "ext@1512,0,2560,1440"]
    let b: Set<String> = ["builtin@0,0,1512,982"]

    func testBlinkBackToTheSameSetupDoesNothing() {
        var d = DisplayArrangement(a)
        expect(d.changed(to: b) == .scheduleRestore)            // monitor off
        expect(d.changed(to: a) == .cancelPending)              // back on before it settled
        expect(!d.settle(a))
    }

    func testARealChangeRestoresOnce() {
        var d = DisplayArrangement(a)
        expect(d.changed(to: b) == .scheduleRestore)
        expect(d.settle(b))
        expect(!d.settle(b))                                     // settled: no second restore
        expect(d.changed(to: a) == .scheduleRestore)            // plugging it back is a change again
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension DisplayArrangementTests: Suite {
    static var tests: [Test<DisplayArrangementTests>] { [
        ("testBlinkBackToTheSameSetupDoesNothing", DisplayArrangementTests.testBlinkBackToTheSameSetupDoesNothing),
        ("testARealChangeRestoresOnce", DisplayArrangementTests.testARealChangeRestoresOnce),
    ] }
}

struct DisplayUnplugTests {
    private func disp(_ uuid: String, _ x: CGFloat) -> Display {
        let f = CGRect(x: x, y: 0, width: 1000, height: 800)
        return Display(id: UInt32(x) + 1, name: uuid, isBuiltin: false, frame: f, visibleFrame: f.insetBy(dx: 0, dy: 20), uuid: uuid)
    }
    private func parked(_ ws: Int, _ scr: String, z: Int = 1, asleep: Bool? = nil) -> ParkedWindow {
        ParkedWindow(ws: ws, scr: scr, x: 10, y: 20, w: 300, h: 200, z: z, px: 999, py: 999, asleep: asleep)
    }

    /// Two displays: L showing 1 (window 1 visible), parked 2 on ws 3; R showing 4 (window 5 visible), parked 6 on ws 2.
    private func setup() -> (WorkspaceState, ShownCache) {
        var s = WorkspaceState()
        s.activate(2, on: "L"); s.activate(3, on: "L")             // L: active 3, previous 2
        s.activate(4, on: "R")
        s.hidden[2] = parked(5, "L"); s.hidden[3] = parked(1, "L", asleep: true); s.hidden[4] = parked(0, "L")   // scratchpad
        s.hidden[6] = parked(2, "R")
        var c = ShownCache()
        let ds = [disp("L", 0), disp("R", 1000)]
        c.record(1, frame: CGRect(x: 100, y: 100, width: 400, height: 300), z: 1, displays: ds)
        c.record(5, frame: CGRect(x: 1100, y: 120, width: 400, height: 300), z: 1, displays: ds)
        c.record(7, frame: CGRect(x: 600, y: 120, width: 200, height: 200), z: 2, displays: ds)    // on L, will close
        return (s, c)
    }

    func testUnplugOnlyTouchesThatDisplay() {
        var (s, c) = setup()
        let before = s
        let ev = s.unplug(["L"], shown: c, exists: { $0 != 7 })
        // Window 1 and 2 and the scratchpad window 4 come over; 3 (asleep) and 7 (closed) don't.
        expect(ev.map(\.id) == [1, 2, 4])
        expect(ev.first { $0.id == 2 }?.wasParked == true && ev.first { $0.id == 1 }?.wasParked == false)
        expect(ev.first { $0.id == 1 }?.entry.relativeFrame == CGRect(x: 100, y: 80, width: 400, height: 300))   // relative to the visible frame
        // R is exactly as it was.
        expect(s.activeWorkspace("R") == 4 && s.previousWorkspace("R") == 1 && s.hidden[6] == before.hidden[6])
        expect(s.hidden.keys.sorted() == [6] && s.active["L"] == nil && s.previous?["L"] == nil)
        let snap = s.snapshots?["L"]
        expect(snap?.active == 3 && snap?.previous == 2 && snap?.entries.keys.sorted() == ["1", "2", "4"])
        expect(snap?.entries["1"]?.ws == 3 && snap?.entries["4"]?.isScratchpad == true)
    }

    func testReplugRestoresWorkspacesAndWindows() throws {
        var (s, c) = setup()
        s.unplug(["L"], shown: c, exists: { _ in true })
        // Meanwhile window 2 was sent to a workspace of R by the user (parked there), window 8 is new.
        s.hidden[2] = parked(7, "R")
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))      // survives a restart
        expect(back == s)
        let plan = s.replug("L", exists: { $0 != 4 || true })!
        expect(plan.show.map(\.id) == [1, 7])                         // visible before: shown again
        expect(plan.park.map(\.id) == [4])                           // scratchpad: parked again, still ws 0
        expect(s.hidden[4]?.isScratchpad == true && s.hidden[4]?.scr == "L" && s.hidden[4]?.px == nil)
        expect(s.hidden[2]?.scr == "R" && s.hidden[2]?.ws == 7)  // the user's move is left alone
        expect(s.activeWorkspace("L") == 3 && s.previousWorkspace("L") == 2 && s.snapshots == nil)
        expect(s.activeWorkspace("R") == 4)
        expect(s.replug("L", exists: { _ in true }) == nil)          // used up
    }

    func testReplugDropsClosedWindows() {
        var (s, c) = setup()
        s.unplug(["L"], shown: c, exists: { _ in true })
        let plan = s.replug("L", exists: { $0 == 1 })!
        expect(plan.show.map(\.id) == [1] && plan.park.isEmpty && s.hidden[2] == nil && s.hidden[4] == nil)
        // A display with nothing to remember at workspace 1 leaves no snapshot.
        var t = WorkspaceState()
        t.unplug(["X"], shown: ShownCache(), exists: { _ in true })
        expect(t.snapshots == nil)
        // Closed windows are pruned from stored snapshots.
        var (u, c2) = setup()
        u.unplug(["L"], shown: c2, exists: { _ in true })
        u.pruneSnapshots(exists: { $0 == 2 })
        expect(u.snapshots?["L"]?.entries.keys.sorted() == ["2"])
        u.pruneSnapshots(exists: { _ in false })
        expect(u.snapshots?["L"]?.active == 3 && u.snapshots?["L"]?.entries.isEmpty == true)   // active ws is still worth restoring
    }

    func testResolutionChangeAndClassification() {
        let a: Set<String> = ["L@0,0,1000,800", "R@1000,0,1000,800"]
        let resized: Set<String> = ["L@0,0,1200,900", "R@1200,0,1000,800"]
        expect(DisplayChange.between(old: a, new: resized).isRearrangement)
        let gone = DisplayChange.between(old: a, new: ["R@0,0,1000,800"])
        expect(gone.removed == ["L"] && gone.added.isEmpty && !gone.isRearrangement)
        let back = DisplayChange.between(old: ["R@0,0,1000,800"], new: a)
        expect(back.added == ["L"] && back.removed.isEmpty)
        let swapped = DisplayChange.between(old: a, new: ["R@1000,0,1000,800", "M@0,0,1000,800"])
        expect(swapped.removed == ["L"] && swapped.added == ["M"])
        // A rearrangement forgets nothing: parked windows keep their frames, only the spots are relearned.
        var (s, _) = setup()
        let n = s.hidden.count
        s.forgetParkSpots()
        expect(s.hidden.count == n && s.hidden.values.allSatisfy { $0.px == nil && $0.py == nil } && s.hidden[2]?.relativeFrame == parked(5, "L").relativeFrame)
        expect(s.activeWorkspace("L") == 3 && s.activeWorkspace("R") == 4 && s.snapshots == nil)
    }

    func testBootChangeDropsSnapshotsAndLaunchKeepsThem() throws {
        var (s, c) = setup()
        s.boot = "b1"
        s.unplug(["L"], shown: c, exists: { _ in true })
        expect(s.snapshots != nil)
        var same = s
        same.adopt(boot: "b1")
        expect(same.snapshots != nil)
        s.adopt(boot: "b2")
        expect(s.snapshots == nil)
        // Old files have none; a display missing at launch is remembered too.
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active":{},"hidden":{}}"#.utf8))
        expect(old.snapshots == nil)
        var l = WorkspaceState()
        l.activate(2, on: "GONE")
        l.hidden[9] = parked(4, "GONE")
        let taken = l.takeOnMissingDisplays(connected: ["R"])
        expect(taken.map(\.id) == [9] && l.snapshots?["GONE"]?.active == 2 && l.snapshots?["GONE"]?.entries["9"]?.ws == 4)
        let plan = l.replug("GONE", exists: { _ in true })!
        expect(plan.park.map(\.id) == [9] && l.hidden[9]?.scr == "GONE" && l.activeWorkspace("GONE") == 2)
    }

    /// Lid closed as the display went: the moves failed, so the parked windows are entries on a
    /// missing display again. Taking them must not lose what the unplug remembered.
    func testRetryAfterAFailedUnplugKeepsTheSnapshot() {
        let (start, c) = setup()
        var s = start
        s.unplug(["L"], shown: c, exists: { _ in true })
        let before = s.snapshots?["L"]
        s.hidden[2] = parked(5, "L")                                // its restore failed
        _ = s.takeOnMissingDisplays(connected: ["R"])
        expect(before != nil && s.snapshots?["L"]?.active == 3 && s.snapshots?["L"]?.previous == 2)
        expect(s.snapshots?["L"]?.entries["1"] == before?.entries["1"] && s.snapshots?["L"]?.entries["2"]?.ws == 5)
    }

    func testShownCacheTracksLatestDisplay() {
        let ds = [disp("L", 0), disp("R", 1000)]
        var c = ShownCache()
        c.record(1, frame: CGRect(x: 100, y: 100, width: 300, height: 200), z: 1, displays: ds)
        c.record(1, frame: CGRect(x: 1100, y: 100, width: 300, height: 200), z: 0, displays: ds)   // dragged to R; z kept
        expect(c.windows(on: "L").isEmpty && c.windows(on: "R").map(\.id) == [1] && c.items[1]?.z == 1)
        c.forget(1)
        expect(c.items.isEmpty)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension DisplayUnplugTests: Suite {
    static var tests: [Test<DisplayUnplugTests>] { [
        ("testUnplugOnlyTouchesThatDisplay", DisplayUnplugTests.testUnplugOnlyTouchesThatDisplay),
        ("testReplugRestoresWorkspacesAndWindows", DisplayUnplugTests.testReplugRestoresWorkspacesAndWindows),
        ("testReplugDropsClosedWindows", DisplayUnplugTests.testReplugDropsClosedWindows),
        ("testResolutionChangeAndClassification", DisplayUnplugTests.testResolutionChangeAndClassification),
        ("testBootChangeDropsSnapshotsAndLaunchKeepsThem", DisplayUnplugTests.testBootChangeDropsSnapshotsAndLaunchKeepsThem),
        ("testRetryAfterAFailedUnplugKeepsTheSnapshot", DisplayUnplugTests.testRetryAfterAFailedUnplugKeepsTheSnapshot),
        ("testShownCacheTracksLatestDisplay", DisplayUnplugTests.testShownCacheTracksLatestDisplay),
    ] }
}
