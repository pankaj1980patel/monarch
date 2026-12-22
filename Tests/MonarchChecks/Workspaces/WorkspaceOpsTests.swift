import CoreGraphics
import Foundation
import MonarchCore

/// The workspace decisions that moved into MonarchCore from WorkspaceManager, and the saved format.
struct WorkspaceOpsTests {
    private func pw(_ ws: Int, scr: String = "A", z: Int = 1, asleep: Bool = false) -> ParkedWindow {
        ParkedWindow(ws: ws, scr: scr, x: 10, y: 20, w: 300, h: 200, z: z, asleep: asleep ? true : nil)
    }

    private func decide(entry: ParkedWindow? = nil, fullScreen: FullScreenWindow? = nil, parking: Bool = false,
                        shownNow: Bool = false, stranded: Bool = false, displays: Set<String> = ["A"],
                        active: [String: Int] = [:]) -> RevealPlan {
        RevealPlan.decide(entry: entry, fullScreen: fullScreen, parking: parking, hasAnyDisplay: !displays.isEmpty,
                          active: { active[$0] ?? 1 }, hasDisplay: { displays.contains($0) },
                          stranded: { stranded }, onScreenNow: { shownNow })
    }

    func testRevealPlanDecisionTree() {
        expect(decide(entry: pw(0)) == .bringScratchpad)
        expect(decide() == .focus && decide(stranded: true) == .rescue)
        // Full screen on a workspace that isn't showing: show it; if its display is gone, fall through.
        expect(decide(fullScreen: FullScreenWindow(ws: 3, scr: "A")) == .switchFullScreen(3))
        expect(decide(fullScreen: FullScreenWindow(ws: 1, scr: "A")) == .focus)
        expect(decide(fullScreen: FullScreenWindow(ws: 3, scr: "GONE")) == .focus)
        // Asleep: its workspace if that isn't showing, else just wake and forget.
        expect(decide(entry: pw(2, asleep: true)) == .wakeAndSwitch(2))
        expect(decide(entry: pw(2, asleep: true), active: ["A": 2]) == .wakeAndForget)
        // Parked: back on screen by hand, unless its park is still on the way.
        expect(decide(entry: pw(2), shownNow: true) == .forget)
        expect(decide(entry: pw(2), parking: true, shownNow: true) == .switchWorkspace(2))
        expect(decide(entry: pw(2)) == .switchWorkspace(2))
        expect(decide(entry: pw(2), active: ["A": 2]) == .restoreInPlace)
        expect(decide(entry: pw(2), parking: true, active: ["A": 2]) == .switchWorkspace(2))
        expect(decide(entry: pw(2, scr: "GONE")) == .restoreOnFirstDisplay)
        expect(decide(entry: pw(2, scr: "GONE"), displays: []) == .nothing)
    }

    func testRevealPlanReadsTheWindowServerLazily() {
        var reads = 0
        // Not parked and not stranded-checkable cases must not ask for the live frame.
        _ = RevealPlan.decide(entry: pw(0), fullScreen: nil, parking: false, hasAnyDisplay: true, active: { _ in 1 },
                              hasDisplay: { _ in true }, stranded: { reads += 1; return false }, onScreenNow: { reads += 1; return false })
        _ = RevealPlan.decide(entry: pw(2, asleep: true), fullScreen: nil, parking: false, hasAnyDisplay: true, active: { _ in 1 },
                              hasDisplay: { _ in true }, stranded: { reads += 1; return false }, onScreenNow: { reads += 1; return false })
        _ = RevealPlan.decide(entry: pw(2), fullScreen: nil, parking: true, hasAnyDisplay: true, active: { _ in 1 },
                              hasDisplay: { _ in true }, stranded: { reads += 1; return false }, onScreenNow: { reads += 1; return false })
        expect(reads == 0)
    }

    func testStackKeysOrderShownThenParked() {
        let d = Display(id: 1, name: "D", isBuiltin: false, frame: .zero, visibleFrame: .zero, uuid: "A")
        let shown = AppGather.Location.shown(on: d, frame: .zero)
        let a = pw(2, z: 1), b = pw(1, z: 2), c = pw(3, z: 1)
        let located: [(id: UInt32, location: AppGather.Location, key: Int)] = [
            (5, .parked(a), AppGather.stackKey(parked: a)),
            (6, .parked(b), AppGather.stackKey(parked: b)),
            (7, shown, AppGather.stackKey(shownRank: nil)),            // not in the window server's list
            (8, shown, AppGather.stackKey(shownRank: 0)),
            (9, .parked(c), AppGather.stackKey(parked: c)),
        ]
        expect(AppGather.ordered(located).map(\.id) == [8, 7, 5, 9, 6])   // 5 and 9 tie on z: by id
        // Grouped by workspace (auto-arrange): workspace 1 first, whatever the stack position.
        let g = [(UInt32(5), AppGather.Location.parked(a), AppGather.stackKey(parked: a, byWorkspace: true)),
                 (6, .parked(b), AppGather.stackKey(parked: b, byWorkspace: true)),
                 (9, .parked(c), AppGather.stackKey(parked: c, byWorkspace: true))]
        expect(AppGather.ordered(g).map(\.id) == [6, 5, 9])
        // Ties (two unranked windows) resolve by id, the same on every run.
        let tie = [(UInt32(12), shown, 50_000), (11, shown, 50_000)]
        expect(AppGather.ordered(tie).map(\.id) == [11, 12])
    }

    func testParkSpotWithLeastOverlapWins() {
        let lg = Display(id: 1, name: "LG", isBuiltin: false, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), visibleFrame: .zero)
        let other = Display(id: 2, name: "M", isBuiltin: true, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), visibleFrame: .zero)
        let size = CGSize(width: 300, height: 300)
        let clean = Parking.overlapArea(CGRect(x: 700, y: 0, width: 300, height: 300), home: 1, displays: [lg, other])
        let peeking = Parking.overlapArea(CGRect(x: 800, y: 0, width: 300, height: 300), home: 1, displays: [lg, other])
        expect(clean == 0)
        expect(peeking == 100 * 300)
        expect(!Parking.overlapsOther(CGRect(origin: .zero, size: size), home: 1, displays: [lg, other]))
        expect(Parking.leastOverlap([300, 100, 100, 900]) == 1)          // earliest of the least
        expect(Parking.leastOverlap([5]) == 0 && Parking.leastOverlap([]) == nil)
    }

    func testRestoreAndRescueFrames() {
        let d = Display(id: 1, name: "D", isBuiltin: false, frame: CGRect(x: 100, y: 50, width: 1000, height: 800),
                        visibleFrame: CGRect(x: 100, y: 75, width: 1000, height: 775))
        expect(Parking.restoreFrame(CGRect(x: 10, y: 20, width: 300, height: 200), on: d) == CGRect(x: 110, y: 95, width: 300, height: 200))
        // Fitted to a smaller display.
        expect(Parking.restoreFrame(CGRect(x: 900, y: 700, width: 400, height: 300), on: d) == CGRect(x: 700, y: 550, width: 400, height: 300))
        expect(Parking.rescueFrame(size: CGSize(width: 300, height: 200), on: d) == CGRect(x: 140, y: 115, width: 300, height: 200))
    }

    func testDisplayWithoutUUIDGetsAKeyFromItsID() {
        let a = Display(id: 3, name: "A", isBuiltin: false, frame: .zero, visibleFrame: .zero, uuid: "")
        let b = Display(id: 4, name: "B", isBuiltin: false, frame: .zero, visibleFrame: .zero, uuid: "")
        var s = WorkspaceState()
        s.activate(4, on: a.uuid)
        expect(a.uuid != b.uuid && !a.uuid.isEmpty && s.activeWorkspace(b.uuid) == 1 && s.activeWorkspace(a.uuid) == 4)
    }

    func testSavedFormatKeepsStringKeysAndRoundTripsIdentically() throws {
        // A workspaces.json as older versions wrote it: window ids are string keys.
        let json = """
        {"active":{"A":2},"boot":"b1","hidden":{"10":{"ws":3,"scr":"A","x":1,"y":2,"w":3,"h":4,"z":1,"px":5,"py":6},\
        "9":{"ws":1,"scr":"A","x":0,"y":0,"w":1,"h":1,"z":2,"asleep":true}}}
        """
        let s = try JSONDecoder().decode(WorkspaceState.self, from: Data(json.utf8))
        expect(s.hidden.keys.sorted() == [9, 10] && s.parked(10)?.px == 5 && s.parked(9)?.isAsleep == true)
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        let out = try enc.encode(s)
        let obj = try JSONSerialization.jsonObject(with: out) as? [String: Any]
        expect((obj?["hidden"] as? [String: Any])?.keys.sorted() == ["10", "9"])      // still string keys
        let again = try JSONDecoder().decode(WorkspaceState.self, from: out)
        expect(again == s)
        // Writing what was read changes nothing: the same bytes again.
        let rewritten = try enc.encode(again)
        expect(rewritten == out)
        // A key that isn't a window id can't match a window: dropped on load, not a failure.
        let odd = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active":{},"hidden":{"x":{"ws":1,"scr":"A","x":0,"y":0,"w":1,"h":1,"z":1}}}"#.utf8))
        expect(odd.hidden.isEmpty)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WorkspaceOpsTests: Suite {
    static var tests: [Test<WorkspaceOpsTests>] { [
        ("testRevealPlanDecisionTree", WorkspaceOpsTests.testRevealPlanDecisionTree),
        ("testRevealPlanReadsTheWindowServerLazily", WorkspaceOpsTests.testRevealPlanReadsTheWindowServerLazily),
        ("testStackKeysOrderShownThenParked", WorkspaceOpsTests.testStackKeysOrderShownThenParked),
        ("testParkSpotWithLeastOverlapWins", WorkspaceOpsTests.testParkSpotWithLeastOverlapWins),
        ("testRestoreAndRescueFrames", WorkspaceOpsTests.testRestoreAndRescueFrames),
        ("testDisplayWithoutUUIDGetsAKeyFromItsID", WorkspaceOpsTests.testDisplayWithoutUUIDGetsAKeyFromItsID),
        ("testSavedFormatKeepsStringKeysAndRoundTripsIdentically", WorkspaceOpsTests.testSavedFormatKeepsStringKeysAndRoundTripsIdentically),
    ] }
}

/// ⌃⇧ N: every window of the focused app onto workspace N.
struct AppGatherTests {
    let laptop = Display(id: 1, name: "Built-in", isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                         visibleFrame: CGRect(x: 0, y: 25, width: 1512, height: 957), uuid: "L")
    let ext = Display(id: 2, name: "Ext", isBuiltin: false, frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
                      visibleFrame: CGRect(x: 1512, y: 25, width: 2560, height: 1415), uuid: "E")
    func parked(ws: Int, scr: String = "L") -> AppGather.Location {
        .parked(ParkedWindow(ws: ws, scr: scr, x: 10, y: 10, w: 800, h: 600, z: 1, px: 1500, py: 970))
    }

    func testVSCodeFromWorkspace2ComesToTheShowingWorkspace1() {
        // VS Code: focused window on workspace 1 (showing), another parked on workspace 2.
        let p = AppGather.plan(windows: [(1, .shown(on: laptop, frame: CGRect(x: 100, y: 100, width: 800, height: 600))),
                                         (2, parked(ws: 2))],
                               focused: 1, target: laptop, workspace: 1, active: 1)
        expect(p.park.isEmpty && p.relabel.isEmpty)
        expect(p.restore.map(\.id) == [2])                          // brought here; the focused one stays
        expect(p.restore.first?.frame == CGRect(x: 10, y: 35, width: 800, height: 600))
    }

    func testGatherOnAHiddenWorkspaceParksThemAll() {
        // ⌃⇧ 3 while workspace 1 shows: both go to workspace 3, the focused one on top.
        let p = AppGather.plan(windows: [(2, parked(ws: 2)),
                                         (1, .shown(on: laptop, frame: CGRect(x: 100, y: 100, width: 800, height: 600)))],
                               focused: 1, target: laptop, workspace: 3, active: 1)
        expect(p.restore.isEmpty)
        expect(p.park.map(\.id) == [1] && p.park[0].entry.ws == 3 && p.park[0].entry.z == 1)
        expect(p.relabel.map(\.id) == [2] && p.relabel[0].entry.ws == 3 && p.relabel[0].entry.z == 2)
        expect(p.relabel[0].entry.px == 1500)                       // still where it's parked
        expect(p.parkedOnN == 2)
    }

    func testWindowsOnAnotherDisplayComeOver() {
        let p = AppGather.plan(windows: [(1, .shown(on: laptop, frame: CGRect(x: 0, y: 25, width: 800, height: 600))),
                                         (2, .shown(on: ext, frame: CGRect(x: 1612, y: 125, width: 3000, height: 1200))),
                                         (3, parked(ws: 4, scr: "E"))],
                               focused: 1, target: laptop, workspace: 1, active: 1)
        expect(p.restore.map(\.id) == [2, 3])
        // Fitted to the laptop's screen.
        expect(p.restore.allSatisfy { laptop.visibleFrame.contains($0.frame) })
    }

    func testAlreadyThereIsLeftAlone() {
        let p = AppGather.plan(windows: [(1, .shown(on: laptop, frame: CGRect(x: 0, y: 25, width: 800, height: 600))),
                                         (2, parked(ws: 3))],
                               focused: 1, target: laptop, workspace: 3, active: 1)
        expect(p.relabel.isEmpty && p.park.map(\.id) == [1])
        let none = AppGather.plan(windows: [(1, .shown(on: laptop, frame: .zero))], focused: 1, target: laptop, workspace: 1, active: 1)
        expect(none.isEmpty)
    }

    func testKeys() {
        let r = AppConfiguration().resolvedBindings().bindings
        expect(r.first { $0.0 == .gatherApp1 }?.1 == Shortcut("ctrl+shift+1"))
        expect(r.first { $0.0 == .gatherApp10 }?.1 == Shortcut("ctrl+shift+0"))
        expect(Action.gatherApp7.gatherAppWorkspace == 7 && Action.gatherApp10.gatherAppWorkspace == 10)
        expect(Action.gatherApp1.switchWorkspace == nil && Action.gatherApp1.isWorkspaceAction)
        expect(AppConfiguration().validate().isEmpty)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension AppGatherTests: Suite {
    static var tests: [Test<AppGatherTests>] { [
        ("testVSCodeFromWorkspace2ComesToTheShowingWorkspace1", AppGatherTests.testVSCodeFromWorkspace2ComesToTheShowingWorkspace1),
        ("testGatherOnAHiddenWorkspaceParksThemAll", AppGatherTests.testGatherOnAHiddenWorkspaceParksThemAll),
        ("testWindowsOnAnotherDisplayComeOver", AppGatherTests.testWindowsOnAnotherDisplayComeOver),
        ("testAlreadyThereIsLeftAlone", AppGatherTests.testAlreadyThereIsLeftAlone),
        ("testKeys", AppGatherTests.testKeys),
    ] }
}
