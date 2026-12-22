import CoreGraphics
import Foundation
import MonarchCore

struct SwitcherTests {
    func testOrderFocusedThenMRUThenZThenOthers() {
        let ids = SwitcherLogic.order(focused: 5, mru: [5, 3, 9], zOrder: [1, 3, 7], others: [8, 7, 2], include: { $0 != 9 })
        expect(ids == [5, 3, 1, 7, 8, 2])
        let many = SwitcherLogic.order(focused: nil, mru: Array(1...30), zOrder: [], others: [], include: { _ in true })
        // The stacking order (a WindowServer call) is fetched only when recent windows don't fill the list.
        var fetched = false
        _ = SwitcherLogic.order(focused: 1, mru: Array(1...25), zOrder: { fetched = true; return [99] }, others: [], include: { _ in true })
        expect(!fetched)
        let short = SwitcherLogic.order(focused: 1, mru: [2, 3], zOrder: { fetched = true; return [4] }, others: [5], include: { _ in true })
        expect(fetched && short == [1, 2, 3, 4, 5])
        expect(many.count == SwitcherLogic.maxItems)
    }

    func testQuickTapTogglesLastTwo() {
        expect(SwitcherLogic.initialIndex(count: 4, focusedFirst: true, step: 1) == 1)
        expect(SwitcherLogic.initialIndex(count: 4, focusedFirst: true, step: -1) == 3)
        expect(SwitcherLogic.initialIndex(count: 1, focusedFirst: true, step: 1) == nil)   // nothing else
        expect(SwitcherLogic.initialIndex(count: 1, focusedFirst: false, step: 1) == 0)    // ⌘` other screen
        expect(SwitcherLogic.initialIndex(count: 0, focusedFirst: false, step: 1) == nil)
        expect(SwitcherLogic.move(3, by: 1, count: 4) == 0 && SwitcherLogic.move(0, by: -1, count: 4) == 3)
    }

    func testWorkspaceStateLookups() throws {
        // The saved file's shape (field names are the workspaces.json format).
        let json = #"{"active":{"LG-UUID":1,"MAC-UUID":3},"hidden":{"6140":{"ws":1,"scr":"MAC-UUID","x":10,"y":20,"w":800,"h":600,"z":2,"px":1999,"py":2310}}}"#
        let w = try JSONDecoder().decode(WorkspaceState.self, from: Data(json.utf8))
        expect(w.active["MAC-UUID"] == 3)
        expect(w.hidden.count == 1 && w.parked(6140)?.ws == 1 && w.parked(6140)?.relativeFrame == CGRect(x: 10, y: 20, width: 800, height: 600))
        expect(w.parked(6140)?.px == 1999 && w.parked(6140)?.z == 2)
        expect(w.workspace(of: 6140, displayUUID: "").number == 1 && !w.workspace(of: 6140, displayUUID: "").shown)
        expect(w.workspace(of: 42, displayUUID: "MAC-UUID") == (3, true))
        expect(w.workspace(of: 42, displayUUID: "UNKNOWN") == (1, true))
        expect(WorkspaceState().hidden.isEmpty)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SwitcherTests: Suite {
    static var tests: [Test<SwitcherTests>] { [
        ("testOrderFocusedThenMRUThenZThenOthers", SwitcherTests.testOrderFocusedThenMRUThenZThenOthers),
        ("testQuickTapTogglesLastTwo", SwitcherTests.testQuickTapTogglesLastTwo),
        ("testWorkspaceStateLookups", SwitcherTests.testWorkspaceStateLookups),
    ] }
}

struct SwitcherRegressionTests {
    func all(_ id: UInt32) -> Bool { true }

    func testDedupAndFilters() {
        let o = SwitcherLogic.order(focused: 5, mru: [3, 5, 3, 4], zOrder: [4, 9, 9, 1], others: [1, 7, 7], include: all)
        expect(o == [5, 3, 4, 9, 1, 7])
        // Filter drops the focused window too, and others.
        let f = SwitcherLogic.order(focused: 5, mru: [3, 4], zOrder: [9], others: [7], include: { $0 != 5 && $0 != 7 })
        expect(f == [3, 4, 9])
        // No focused window.
        expect(SwitcherLogic.order(focused: nil, mru: [2, 1], zOrder: [1, 3], others: [], include: all) == [2, 1, 3])
        // Nothing at all.
        expect(SwitcherLogic.order(focused: nil, mru: [], zOrder: [], others: [], include: all).isEmpty)
        // Everything filtered out.
        expect(SwitcherLogic.order(focused: 1, mru: [2], zOrder: [3], others: [4], include: { _ in false }).isEmpty)
    }

    func testMaxItemsCap() {
        expect(SwitcherLogic.maxItems == 20)
        let mru = Array(UInt32(1)...UInt32(30))
        let o = SwitcherLogic.order(focused: nil, mru: mru, zOrder: [], others: [], include: all)
        expect(o.count == 20 && o.first == 1 && o.last == 20)
        let o2 = SwitcherLogic.order(focused: 99, mru: mru, zOrder: [], others: [], include: all)
        expect(o2.count == 20 && o2.first == 99 && o2.last == 19)
        // Cap also applies across the stages.
        let z = Array(UInt32(100)...UInt32(130))
        let o3 = SwitcherLogic.order(focused: nil, mru: [1, 2, 3], zOrder: z, others: [500], include: all)
        expect(o3.count == 20 && o3[3] == 100 && !o3.contains(500))
    }

    func testZOrderLazy() {
        nonisolated(unsafe) var calls = 0
        let z: () -> [UInt32] = { calls += 1; return [200, 201] }
        // focused + 19 mru fill the list: z not evaluated, others not consulted.
        let mru = Array(UInt32(1)...UInt32(19))
        let full = SwitcherLogic.order(focused: 99, mru: mru, zOrder: z, others: [300], include: all)
        expect(calls == 0 && full.count == 20 && !full.contains(300) && !full.contains(200))
        // 20 mru, no focused: also full.
        let full2 = SwitcherLogic.order(focused: nil, mru: Array(UInt32(1)...UInt32(20)), zOrder: z, others: [300], include: all)
        expect(calls == 0 && full2.count == 20)
        // 19 total: z is needed.
        let part = SwitcherLogic.order(focused: nil, mru: Array(UInt32(1)...UInt32(19)), zOrder: z, others: [300], include: all)
        expect(calls == 1 && part.count == 20 && part.last == 200 && !part.contains(300))
        // Not full: both evaluated, z first.
        let few = SwitcherLogic.order(focused: 1, mru: [2], zOrder: z, others: [300], include: all)
        expect(calls == 2 && few == [1, 2, 200, 201, 300])
        // Filtered mru leaves room, so z is called even with 25 mru entries.
        let filt = SwitcherLogic.order(focused: nil, mru: Array(UInt32(1)...UInt32(25)), zOrder: z, others: [], include: { ($0 > 10 && $0 < 15) || $0 >= 200 })
        expect(calls == 3 && filt == [11, 12, 13, 14, 200, 201])
    }

    func testInitialIndex() {
        // Focused first: needs at least two windows.
        expect(SwitcherLogic.initialIndex(count: 0, focusedFirst: true, step: 1) == nil)
        expect(SwitcherLogic.initialIndex(count: 1, focusedFirst: true, step: 1) == nil)
        expect(SwitcherLogic.initialIndex(count: 1, focusedFirst: true, step: -1) == nil)
        expect(SwitcherLogic.initialIndex(count: 2, focusedFirst: true, step: 1) == 1)
        expect(SwitcherLogic.initialIndex(count: 2, focusedFirst: true, step: -1) == 1)
        expect(SwitcherLogic.initialIndex(count: 5, focusedFirst: true, step: 1) == 1)
        expect(SwitcherLogic.initialIndex(count: 5, focusedFirst: true, step: -1) == 4)
        expect(SwitcherLogic.initialIndex(count: 5, focusedFirst: true, step: 0) == 1)
        // Not focused first: one window is enough.
        expect(SwitcherLogic.initialIndex(count: 0, focusedFirst: false, step: 1) == nil)
        expect(SwitcherLogic.initialIndex(count: 0, focusedFirst: false, step: -1) == nil)
        expect(SwitcherLogic.initialIndex(count: 1, focusedFirst: false, step: 1) == 0)
        expect(SwitcherLogic.initialIndex(count: 1, focusedFirst: false, step: -1) == 0)
        expect(SwitcherLogic.initialIndex(count: 3, focusedFirst: false, step: 1) == 0)
        expect(SwitcherLogic.initialIndex(count: 3, focusedFirst: false, step: -1) == 2)
        expect(SwitcherLogic.initialIndex(count: 3, focusedFirst: false, step: 0) == 0)
    }

    func testMoveWraps() {
        expect(SwitcherLogic.move(0, by: -1, count: 5) == 4)
        expect(SwitcherLogic.move(0, by: -7, count: 5) == 3)
        expect(SwitcherLogic.move(4, by: 1, count: 5) == 0)
        expect(SwitcherLogic.move(2, by: 0, count: 5) == 2)
        expect(SwitcherLogic.move(1, by: -5, count: 5) == 1)
        expect(SwitcherLogic.move(3, by: 12, count: 5) == 0)
        expect(SwitcherLogic.move(0, by: 1, count: 1) == 0)
        expect(SwitcherLogic.move(0, by: -1, count: 1) == 0)
        expect(SwitcherLogic.move(1, by: -1, count: 2) == 0)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SwitcherRegressionTests: Suite {
    static var tests: [Test<SwitcherRegressionTests>] { [
        ("testDedupAndFilters", SwitcherRegressionTests.testDedupAndFilters),
        ("testMaxItemsCap", SwitcherRegressionTests.testMaxItemsCap),
        ("testZOrderLazy", SwitcherRegressionTests.testZOrderLazy),
        ("testInitialIndex", SwitcherRegressionTests.testInitialIndex),
        ("testMoveWraps", SwitcherRegressionTests.testMoveWraps),
    ] }
}

/// ⌘Tab to a window on another workspace, quick tap back, ⌘Tab to a third window, quick tap:
/// the last tap must return to the window used just before, not to the one from another
/// workspace. It went to Chrome because a picked window was skipped while still parked.
struct SwitcherAcrossWorkspacesTests {
    let display = Display(id: 1, name: "Built-in", isBuiltin: true,
                          frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                          visibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 775), uuid: "D1")
    let onScreen = CGRect(x: 0, y: 25, width: 1280, height: 775)
    let parked = CGRect(x: 1279, y: 759, width: 1280, height: 800)    // a real parked frame

    /// Window ids: 1 = VS Code (workspace 2), 2 = Pastora (workspace 2), 3 = Chrome (workspace 1).
    struct World {
        var frames: [UInt32: CGRect]
        var history = FocusHistory()
        var focused: UInt32
    }

    /// What AutoFocusManager.record does for a focus change.
    func record(_ id: UInt32, picked: Bool, in w: inout World) {
        guard let d = FocusLogic.mruDisplay(frame: w.frames[id]!, displays: [display], picked: picked,
                                            parkedHome: picked ? display.id : nil) else { return }
        w.history.record(window: id, display: d)
    }

    /// One ⌘Tab: Tab pressed `step` times while ⌘ is held (1 = quick tap). Returns the pick.
    func commandTab(_ step: Int, in w: inout World) -> UInt32 {
        let ids = SwitcherLogic.order(focused: w.focused, mru: w.history.mru, zOrder: [1, 2, 3],
                                      others: [1, 2, 3], include: { _ in true })
        let first = SwitcherLogic.initialIndex(count: ids.count, focusedFirst: ids.first == w.focused, step: 1)!
        let picked = ids[(first + step - 1) % ids.count]
        record(picked, picked: true, in: &w)                       // noteFocusing: before the reveal
        // macOS confirms the focus while Monarch still has the old (parked) frame: the window's
        // move back hasn't been read yet. It's the window being picked (pending focus).
        record(picked, picked: true, in: &w)
        // Then the restore is read back: it's on screen, the other workspace's windows parked.
        if w.frames[picked] == parked {
            let ws2: Set<UInt32> = [1, 2]
            for id in w.frames.keys { w.frames[id] = (ws2.contains(id) == ws2.contains(picked)) ? onScreen : parked }
        }
        w.focused = picked
        return picked
    }

    func testQuickTapReturnsToPreviousWindowAfterCrossWorkspacePicks() {
        var w = World(frames: [1: onScreen, 2: onScreen, 3: parked], focused: 1)
        record(2, picked: false, in: &w)
        record(1, picked: false, in: &w)                           // recent: VS Code, Pastora
        expect(commandTab(2, in: &w) == 3)                         // ⌘Tab×2 → Chrome (workspace 1)
        expect(commandTab(1, in: &w) == 1)                         // quick tap → back to VS Code
        expect(commandTab(2, in: &w) == 2)                         // ⌘Tab×2 → Pastora
        expect(commandTab(1, in: &w) == 1)                         // the bug: this went to Chrome
        expect(commandTab(1, in: &w) == 2)                         // and toggles back
    }

    func testTogglingBetweenTwoWindowsOnDifferentWorkspaces() {
        var w = World(frames: [1: onScreen, 2: onScreen, 3: parked], focused: 1)
        record(1, picked: false, in: &w)
        expect(commandTab(2, in: &w) == 3)                         // VS Code → Chrome
        for i in 0..<6 { expect(commandTab(1, in: &w) == (i % 2 == 0 ? 1 : 3)) }
    }

    func testParkedWindowsFocusedInPassingAreNotRecent() {
        // During a workspace switch macOS focuses parked windows in passing: they must stay out.
        expect(FocusLogic.mruDisplay(frame: parked, displays: [display], picked: false, parkedHome: 1) == nil)
        expect(FocusLogic.mruDisplay(frame: parked, displays: [display], picked: true, parkedHome: 1) == 1)
        expect(FocusLogic.mruDisplay(frame: onScreen, displays: [display], picked: false, parkedHome: nil) == 1)
        // A parked window whose display is gone, or with no known home, isn't recorded.
        expect(FocusLogic.mruDisplay(frame: parked, displays: [display], picked: true, parkedHome: 9) == nil)
        expect(FocusLogic.mruDisplay(frame: parked, displays: [display], picked: true, parkedHome: nil) == nil)
        // Visible wins over the parked home (a window already restored).
        let other = Display(id: 2, name: "Ext", isBuiltin: false, frame: CGRect(x: 1280, y: 0, width: 1920, height: 1080),
                            visibleFrame: CGRect(x: 1280, y: 25, width: 1920, height: 1055), uuid: "D2")
        let onOther = CGRect(x: 1400, y: 100, width: 800, height: 600)
        expect(FocusLogic.mruDisplay(frame: onOther, displays: [display, other], picked: true, parkedHome: 1) == 2)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SwitcherAcrossWorkspacesTests: Suite {
    static var tests: [Test<SwitcherAcrossWorkspacesTests>] { [
        ("testQuickTapReturnsToPreviousWindowAfterCrossWorkspacePicks", SwitcherAcrossWorkspacesTests.testQuickTapReturnsToPreviousWindowAfterCrossWorkspacePicks),
        ("testTogglingBetweenTwoWindowsOnDifferentWorkspaces", SwitcherAcrossWorkspacesTests.testTogglingBetweenTwoWindowsOnDifferentWorkspaces),
        ("testParkedWindowsFocusedInPassingAreNotRecent", SwitcherAcrossWorkspacesTests.testParkedWindowsFocusedInPassingAreNotRecent),
    ] }
}

/// The switcher holds the modifiers of the key that opened it (⌥Tab holds ⌥, not ⌘).
struct SwitcherHoldTests {
    func testHoldFollowsTheOpeningKey() {
        expect(SwitcherHold.modifiers(of: Shortcut("cmd+tab")) == Shortcut.cmd)
        expect(SwitcherHold.modifiers(of: Shortcut("alt+tab")) == Shortcut.option)
        expect(SwitcherHold.modifiers(of: Shortcut("alt+shift+tab")) == Shortcut.option)    // ⇧ isn't held
        expect(SwitcherHold.modifiers(of: nil) == Shortcut.cmd)
        let opt = Shortcut.option
        expect(SwitcherHold.isDown(opt, cmd: false, option: true, control: false))
        expect(!SwitcherHold.isDown(opt, cmd: true, option: false, control: false))
        expect(!SwitcherHold.isDown(Shortcut.cmd | opt, cmd: true, option: false, control: false))
        expect(SwitcherHold.panelKey("left", hold: opt) == "alt+left")
        expect(SwitcherHold.panelKey("escape", hold: Shortcut.cmd) == "cmd+escape")
        expect(Shortcut(SwitcherHold.panelKey("return", hold: Shortcut.control | opt)) != nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SwitcherHoldTests: Suite {
    static var tests: [Test<SwitcherHoldTests>] { [
        ("testHoldFollowsTheOpeningKey", SwitcherHoldTests.testHoldFollowsTheOpeningKey),
    ] }
}

struct SwitcherRepeatTests {
    func testUsesSystemSettingsWithinLimits() {
        let t = SwitcherRepeat.timing(systemDelay: 0.5, systemInterval: 0.083)
        expect(t.delay == 0.5 && t.interval == 0.083)
        let fast = SwitcherRepeat.timing(systemDelay: 0.05, systemInterval: 0.015)   // fastest settings
        expect(fast.delay == 0.2 && fast.interval == 0.06)                        // still readable
        let slow = SwitcherRepeat.timing(systemDelay: 2, systemInterval: 2)
        expect(slow.delay == 0.8 && slow.interval == 0.25)
    }

    func testRepeatedStepsWrap() {
        var i = 1
        for _ in 0..<5 { i = SwitcherLogic.move(i, by: 1, count: 4) }
        expect(i == 2)
        for _ in 0..<3 { i = SwitcherLogic.move(i, by: -1, count: 4) }
        expect(i == 3)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SwitcherRepeatTests: Suite {
    static var tests: [Test<SwitcherRepeatTests>] { [
        ("testUsesSystemSettingsWithinLimits", SwitcherRepeatTests.testUsesSystemSettingsWithinLimits),
        ("testRepeatedStepsWrap", SwitcherRepeatTests.testRepeatedStepsWrap),
    ] }
}

struct SwitcherMinimizedTests {
    func testLastMostRecentFirst() {
        let out = SwitcherLogic.appendingMinimized([1, 2, 3], minimized: [9, 8, 7], mru: [3, 8, 1, 9])
        expect(out == [1, 2, 3, 8, 9, 7])               // 8 and 9 by recent use, then 7 (never used)
    }

    func testRoomEvenWhenTheListIsFull() {
        let full = (1...UInt32(SwitcherLogic.maxItems)).map { $0 }
        let mins = (101...110).map { UInt32($0) }
        let out = SwitcherLogic.appendingMinimized(full, minimized: mins, mru: [])
        expect(out.count == SwitcherLogic.maxItems)
        expect(Array(out.suffix(SwitcherLogic.maxMinimized)) == Array(mins.prefix(SwitcherLogic.maxMinimized)))
        expect(Array(out.prefix(SwitcherLogic.maxItems - SwitcherLogic.maxMinimized)) == Array(full.prefix(SwitcherLogic.maxItems - SwitcherLogic.maxMinimized)))
    }

    func testNoMinimizedChangesNothing() {
        expect(SwitcherLogic.appendingMinimized([4, 5], minimized: [], mru: [5]) == [4, 5])
        expect(SwitcherLogic.appendingMinimized([4, 5], minimized: [5], mru: []) == [4, 5])   // never twice
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SwitcherMinimizedTests: Suite {
    static var tests: [Test<SwitcherMinimizedTests>] { [
        ("testLastMostRecentFirst", SwitcherMinimizedTests.testLastMostRecentFirst),
        ("testRoomEvenWhenTheListIsFull", SwitcherMinimizedTests.testRoomEvenWhenTheListIsFull),
        ("testNoMinimizedChangesNothing", SwitcherMinimizedTests.testNoMinimizedChangesNothing),
    ] }
}
