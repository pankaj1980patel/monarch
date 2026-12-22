import CoreGraphics
import Foundation
import MonarchCore

/// The workspace state machine review: gaps found and fixed.
struct WorkspaceStateMachineTests {
    func entry(ws: Int, scr: String = "L", z: Int = 1, asleep: Bool? = nil) -> ParkedWindow {
        ParkedWindow(ws: ws, scr: scr, x: 10, y: 10, w: 800, h: 600, z: z, asleep: asleep)
    }

    // Gap 1: minimized windows and windows of hidden apps belong to the workspace being left.
    func testSleepersAreRecordedOnTheWorkspaceLeft() {
        let wins: [(id: UInt32, asleep: Bool, frame: CGRect)] = [
            (1, false, CGRect(x: 100, y: 100, width: 500, height: 400)),       // showing: parked the usual way
            (2, true, CGRect(x: 100, y: 100, width: 500, height: 400)),        // minimized on this display
            (3, true, CGRect(x: 3000, y: 100, width: 500, height: 400)),       // minimized on the other display
            (4, true, CGRect(x: 200, y: 200, width: 500, height: 400)),        // already parked
        ]
        let ids = Sleepers.leaving(windows: wins, display: 1, isParked: { $0 == 4 },
                                   displayOf: { $0.minX < 1512 ? 1 : 2 })
        expect(ids == [2])
    }

    func testWakingUp() {
        let e = entry(ws: 1, asleep: true)
        expect(Sleepers.wake(e, awake: false, active: 2) == .stay)              // still minimized
        expect(Sleepers.wake(e, awake: true, active: 2) == .showWorkspace(1))   // unminimized on workspace 2
        expect(Sleepers.wake(e, awake: true, active: 1) == .forget)             // its workspace shows
    }

    func testAsleepEntriesAreNeverTakenForShownWindows() {
        // Their frames are on screen by design (never moved).
        var s = WorkspaceState()
        s.hidden[2] = entry(ws: 1, asleep: true)
        s.hidden[5] = entry(ws: 1)
        expect(s.dropShown(shows: { _ in true }) == [5])
        expect(s.isParked(2))
    }

    func testAsleepFlagIsOptionalInTheFile() throws {
        let old = try JSONDecoder().decode(ParkedWindow.self, from: Data(#"{"ws":2,"scr":"L","x":0,"y":0,"w":1,"h":1,"z":1}"#.utf8))
        expect(old.asleep == nil && !old.isAsleep)
        let plain = String(data: try JSONEncoder().encode(entry(ws: 2)), encoding: .utf8)!
        expect(!plain.contains("asleep"))                                       // unchanged for plain entries
        let sleepy = try JSONDecoder().decode(ParkedWindow.self, from: JSONEncoder().encode(entry(ws: 2, asleep: true)))
        expect(sleepy.isAsleep)
    }

    // Gap 2: entries on a display that isn't connected are brought back.
    func testEntriesOnMissingDisplaysAreTaken() {
        var s = WorkspaceState()
        s.hidden[1] = entry(ws: 2, scr: "gone")
        s.hidden[2] = entry(ws: 3, scr: "L")
        let taken = s.takeOnMissingDisplays(connected: ["L"])
        expect(taken.map(\.id) == [1] && !s.isParked(1) && s.isParked(2))
        expect(s.takeOnMissingDisplays(connected: ["L"]).isEmpty)
    }

    // Gap 3: ⌥⇧ N and an overview drag record the real frame, not a stale parked one.
    func testRecordedFrameIsTheLiveOne() {
        let parkedSpot = CGRect(x: 1500, y: 970, width: 800, height: 600)    // Monarch's stale copy
        let live = CGRect(x: 100, y: 100, width: 800, height: 600)
        expect(CurrentFrame.best(restoreTarget: nil, live: live, cached: parkedSpot) == live)
        let target = CGRect(x: 40, y: 60, width: 800, height: 600)
        expect(CurrentFrame.best(restoreTarget: target, live: parkedSpot, cached: parkedSpot) == target)
        expect(CurrentFrame.best(restoreTarget: nil, live: nil, cached: live) == live)
    }

    // Gaps 6 and 7: focus once, and never a window whose restore failed.
    func testFocusAtTheEndOfAnOperation() {
        expect(FinishFocus.step(window: 5, focusedEarly: nil, restoreFailed: false) == .focus)
        expect(FinishFocus.step(window: 5, focusedEarly: 5, restoreFailed: false) == .nothing)     // ⌃⇧ N used to focus twice
        expect(FinishFocus.step(window: 5, focusedEarly: nil, restoreFailed: true) == .topInstead) // off screen: not focused
        expect(FinishFocus.step(window: 5, focusedEarly: 9, restoreFailed: false) == .focus)
    }

    // Gap 4: the window sent last comes back on top (it used to tie at z 0).
    func testSentWindowGoesOnTop() {
        var s = WorkspaceState()
        s.hidden[1] = entry(ws: 2, z: 1)
        s.hidden[2] = entry(ws: 2, z: 2)
        for id: UInt32 in [7, 8] {                                              // two ⌥⇧2 in a row
            s.makeRoom(1, onTopOf: 2, on: "L")
            s.hidden[id] = entry(ws: 2, z: 1)
        }
        // Restored bottom to top: the last one restored is the top (and gets focus).
        expect(s.incoming(2, on: "L").map(\.id) == [2, 1, 7, 8])
    }

    // Gap 5: a click that started the operation doesn't count; one during it does.
    func testOnlyClicksDuringTheOperationAreRechecked() {
        expect(FocusReveal.clickCounts(secondsSinceClick: 0.1, secondsSinceOperationStart: 0.4))    // Dock click mid-switch
        expect(!FocusReveal.clickCounts(secondsSinceClick: 0.5, secondsSinceOperationStart: 0.4))   // the overview click that started it
        expect(!FocusReveal.clickCounts(secondsSinceClick: 2, secondsSinceOperationStart: 5))       // too long ago
        expect(!FocusReveal.recheckAfterOperation(clickedRecently: false))
        expect(FocusReveal.recheckLimit >= 2 && FocusReveal.recheckDelay * Double(FocusReveal.recheckLimit) <= 3)
    }

    // Gap 8: a switch fits restored windows to the display (it may have changed size).
    func testRestoreIsFittedToASmallerDisplay() {
        let f = Parking.fit(CGRect(x: 1800, y: 900, width: 2400, height: 1300), into: CGSize(width: 1512, height: 957))
        expect(f.maxX <= 1512 && f.maxY <= 957 && f.minX >= 0 && f.minY >= 0)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WorkspaceStateMachineTests: Suite {
    static var tests: [Test<WorkspaceStateMachineTests>] { [
        ("testSleepersAreRecordedOnTheWorkspaceLeft", WorkspaceStateMachineTests.testSleepersAreRecordedOnTheWorkspaceLeft),
        ("testWakingUp", WorkspaceStateMachineTests.testWakingUp),
        ("testAsleepEntriesAreNeverTakenForShownWindows", WorkspaceStateMachineTests.testAsleepEntriesAreNeverTakenForShownWindows),
        ("testAsleepFlagIsOptionalInTheFile", WorkspaceStateMachineTests.testAsleepFlagIsOptionalInTheFile),
        ("testEntriesOnMissingDisplaysAreTaken", WorkspaceStateMachineTests.testEntriesOnMissingDisplaysAreTaken),
        ("testSentWindowGoesOnTop", WorkspaceStateMachineTests.testSentWindowGoesOnTop),
        ("testOnlyClicksDuringTheOperationAreRechecked", WorkspaceStateMachineTests.testOnlyClicksDuringTheOperationAreRechecked),
        ("testRestoreIsFittedToASmallerDisplay", WorkspaceStateMachineTests.testRestoreIsFittedToASmallerDisplay),
        ("testRecordedFrameIsTheLiveOne", WorkspaceStateMachineTests.testRecordedFrameIsTheLiveOne),
        ("testFocusAtTheEndOfAnOperation", WorkspaceStateMachineTests.testFocusAtTheEndOfAnOperation),
    ] }
}

/// Windows in macOS full screen stay owned by their workspace (see `WorkspaceState.fullScreen`).
struct FullScreenWorkspaceTests {
    func testOwnershipIsKeptAndForgotten() {
        var s = WorkspaceState()
        s.activate(2, on: "A")
        expect(s.noteFullScreen(7, scr: "A", ws: 2))
        expect(!s.noteFullScreen(7, scr: "A", ws: 3))                       // first owner kept
        expect(s.fullScreenOwner(7) == FullScreenWindow(ws: 2, scr: "A"))
        expect(s.workspace(of: 7, displayUUID: "A") == (2, true))           // its workspace shows
        s.activate(4, on: "A")
        expect(s.workspace(of: 7, displayUUID: "A") == (2, false))          // still workspace 2, now hidden
        expect(s.used(on: "A") == [2, 4])                                    // keeps workspace 2 in the menu bar
        expect(s.fullScreenWindows(of: 2, on: "A") == [7] && s.fullScreenWindows(of: 2, on: "B").isEmpty)
        expect(!s.isParked(7))                                               // never parked
        expect(s.forgetFullScreen(7) == FullScreenWindow(ws: 2, scr: "A"))
        expect(s.fullScreen == nil && s.forgetFullScreen(7) == nil)
    }

    func testSavedAndOlderFilesLoad() throws {
        var s = WorkspaceState()
        s.noteFullScreen(9, scr: "A", ws: 3)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(back.fullScreenOwner(9) == FullScreenWindow(ws: 3, scr: "A"))
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active":{"A":2},"hidden":{}}"#.utf8))
        expect(old.fullScreen == nil && old.activeWorkspace("A") == 2)
        // Window ids start again at every boot: another boot's entries mean other windows.
        var b = back
        b.boot = "one"
        b.adopt(boot: "two")
        expect(b.fullScreen == nil)
    }

    func testArrival() {
        // Asked for: always that window.
        expect(WorkspaceArrival.window(asked: 5, restored: [1, 2], fullScreen: [9], mru: [9]) == 5)
        // The full-screen window was used after the top window: its Space is shown.
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [9], mru: [9, 2]) == 9)
        // The top window was used last: the desktop as before.
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [9], mru: [2, 9]) == 2)
        // A window below the top doesn't outrank it (the top window is what shows).
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [], mru: [1]) == 2)
        // Nothing known: the top window, else a full-screen one, else nothing.
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [9], mru: []) == 2)
        expect(WorkspaceArrival.window(asked: nil, restored: [], fullScreen: [9], mru: []) == 9)
        expect(WorkspaceArrival.window(asked: nil, restored: [], fullScreen: [], mru: [3]) == nil)
    }

    func testOverviewCardsListFullScreenWindowsUnderTheirWorkspace() {
        let c = OverviewModel.cards(active: 1, visible: [10], parked: [(20, 2, 1)], fullScreen: [(31, 1), (30, 3), (32, 2)])
        expect(c.map(\.workspace) == [1, 2, 3, 4] && c.last?.isPlus == true)
        expect(c[0].windows == [10, 31])                                     // after the desktop's windows
        expect(c[1].windows == [20, 32])
        expect(c[2].windows == [30])                                         // a workspace with only a full-screen window
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension FullScreenWorkspaceTests: Suite {
    static var tests: [Test<FullScreenWorkspaceTests>] { [
        ("testOwnershipIsKeptAndForgotten", FullScreenWorkspaceTests.testOwnershipIsKeptAndForgotten),
        ("testSavedAndOlderFilesLoad", FullScreenWorkspaceTests.testSavedAndOlderFilesLoad),
        ("testArrival", FullScreenWorkspaceTests.testArrival),
        ("testOverviewCardsListFullScreenWindowsUnderTheirWorkspace", FullScreenWorkspaceTests.testOverviewCardsListFullScreenWindowsUnderTheirWorkspace),
    ] }
}
