import CoreGraphics
import Foundation
import MonarchCore

struct WorkspaceTests {
    func entry(_ ws: Int, _ scr: String, z: Int) -> ParkedWindow {
        ParkedWindow(ws: ws, scr: scr, x: 0, y: 0, w: 100, h: 100, z: z, px: 5000, py: 5000)
    }

    func testUsedIncomingAndMenu() {
        var s = WorkspaceState()
        s.active = ["LG": 1, "MAC": 2]
        s.hidden = [10: entry(3, "LG", z: 1), 11: entry(3, "LG", z: 2), 12: entry(1, "MAC", z: 1)]
        expect(s.used(on: "LG") == [1, 3] && s.used(on: "MAC") == [1, 2])
        expect(s.incoming(3, on: "LG").map(\.id) == [11, 10])          // bottom-most first, top last
        expect(s.incoming(5, on: "LG").isEmpty)
        expect(s.menuTitle(displayOrder: ["LG", "MAC"]) == "[1] 3  │  1 [2]")
        expect(s.activeWorkspace("NEW") == 1)
    }

    func testStateRoundTripsAsJSON() throws {
        var s = WorkspaceState()
        s.active = ["LG": 4]
        s.hidden = [10: entry(3, "LG", z: 1)]
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: data)
        expect(back == s)
    }

    func testParkingSpotsAndOverlap() {
        let spots = Parking.spots(for: CGSize(width: 800, height: 600), screen: lg.frame)
        expect(spots[0] == CGPoint(x: 2559, y: 1439))
        expect(spots[1] == CGPoint(x: -799, y: 1439))
        // LG bottom-right lands right of the MacBook (which spans x 560–2000): no peeking.
        expect(!Parking.overlapsOther(CGRect(origin: spots[0], size: CGSize(width: 800, height: 600)), home: lg.id, displays: [lg, mac]))
        // A window parked at the LG's bottom edge above the MacBook would peek onto it.
        expect(Parking.overlapsOther(CGRect(x: 1000, y: 1439, width: 800, height: 600), home: lg.id, displays: [lg, mac]))
    }

    func testAtParkAndFit() {
        let e = entry(2, "LG", z: 1)
        expect(Parking.update(for: CGRect(x: 5003, y: 4998, width: 100, height: 100), entry: e, offScreen: true) == .keep)
        expect(Parking.update(for: CGRect(x: 100, y: 100, width: 100, height: 100), entry: e, offScreen: true) != .keep)
        let f = Parking.fit(CGRect(x: 2000, y: 100, width: 2000, height: 500), into: CGSize(width: 1440, height: 875))
        expect(f == CGRect(x: 0, y: 100, width: 1440, height: 500))
    }

    func testActionNumbers() {
        expect(Action.workspace3.switchWorkspace == 3 && Action.workspace3.moveWorkspace == nil)
        expect(Action.moveToWorkspace7.moveWorkspace == 7 && Action.moveToWorkspace7.switchWorkspace == nil)
        expect(Action.restoreAllWindows.switchWorkspace == nil && Action.restoreAllWindows.isWorkspaceAction)
        expect(Shortcut(Action.moveToWorkspace7.defaultShortcut) == Shortcut("alt+shift+7"))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WorkspaceTests: Suite {
    static var tests: [Test<WorkspaceTests>] { [
        ("testUsedIncomingAndMenu", WorkspaceTests.testUsedIncomingAndMenu),
        ("testStateRoundTripsAsJSON", WorkspaceTests.testStateRoundTripsAsJSON),
        ("testParkingSpotsAndOverlap", WorkspaceTests.testParkingSpotsAndOverlap),
        ("testAtParkAndFit", WorkspaceTests.testAtParkAndFit),
        ("testActionNumbers", WorkspaceTests.testActionNumbers),
    ] }
}

struct WorkspaceRegressionTests {
    func testSendAllActions() {
        for n in 1...9 {
            let a = Action(rawValue: "workspace.sendAll.\(n)")
            expect(a?.sendAllWorkspace == n && a?.switchWorkspace == nil && a?.moveWorkspace == nil && a?.isWorkspaceAction == true)
            expect(a?.defaultShortcut == "ctrl+alt+shift+\(n)")
        }
        expect(Action.workspace4.sendAllWorkspace == nil && Action.moveToWorkspace4.sendAllWorkspace == nil)
        expect(Action.restoreAllWindows.sendAllWorkspace == nil)
        expect(Shortcut(Action.sendAllToWorkspace3.defaultShortcut)?.description == "⌃⌥⇧ 3")
    }

    func testMakeRoomPushesOnlyTargetWorkspaceDown() {
        var s = WorkspaceState()
        s.hidden[1] = ParkedWindow(ws: 2, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 1)
        s.hidden[2] = ParkedWindow(ws: 2, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 2)
        s.hidden[3] = ParkedWindow(ws: 3, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 1)   // other workspace
        s.hidden[4] = ParkedWindow(ws: 2, scr: "B", x: 0, y: 0, w: 10, h: 10, z: 1)   // other display
        s.makeRoom(3, onTopOf: 2, on: "A")
        expect(s.hidden[1]?.z == 4 && s.hidden[2]?.z == 5)
        expect(s.hidden[3]?.z == 1 && s.hidden[4]?.z == 1)
        // Sent windows get z 1…3: restored after the old ones, so they end up on top.
        s.hidden[5] = ParkedWindow(ws: 2, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 1)
        s.hidden[6] = ParkedWindow(ws: 2, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 2)
        expect(s.incoming(2, on: "A").map(\.id) == [2, 1, 6, 5])
    }

    func pw(_ ws: Int, _ scr: String = "A", z: Int = 1, px: Double? = nil, py: Double? = nil) -> ParkedWindow {
        ParkedWindow(ws: ws, scr: scr, x: 10, y: 20, w: 300, h: 200, z: z, px: px, py: py)
    }

    func testDefaultsAndLookups() {
        var s = WorkspaceState()
        expect(WorkspaceState.count == 10)
        expect(s.activeWorkspace("A") == 1 && s.activeWorkspace("") == 1)
        expect(s.active.isEmpty && s.hidden.isEmpty)
        s.active["A"] = 4
        expect(s.activeWorkspace("A") == 4 && s.activeWorkspace("B") == 1)
        s.hidden[12] = pw(2)
        expect(s.isParked(12) && !s.isParked(13) && s.parked(12)?.ws == 2 && s.parked(13) == nil)
        expect(s.workspace(of: 12, displayUUID: "A").number == 2 && !s.workspace(of: 12, displayUUID: "A").shown)
        let w = s.workspace(of: 99, displayUUID: "A")
        expect(w.number == 4 && w.shown)
        expect(s.workspace(of: 99, displayUUID: "B").number == 1)
    }

    func testIncomingOrderAndFilters() {
        var s = WorkspaceState()
        s.hidden[1] = pw(2, z: 1)
        s.hidden[2] = pw(2, z: 3)
        s.hidden[3] = pw(2, z: 2)
        s.hidden[4] = pw(3, z: 1)
        s.hidden[5] = pw(2, "B", z: 1)
        // Bottom-most (highest z) first so the top window is restored last.
        expect(s.incoming(2, on: "A").map(\.id) == [2, 3, 1])
        expect(s.incoming(3, on: "A").map(\.id) == [4])
        expect(s.incoming(2, on: "B").map(\.id) == [5])
        expect(s.incoming(7, on: "A").isEmpty)
        expect(s.incoming(2, on: "nope").isEmpty)
    }

    func testUsedAndMenuTitle() {
        var s = WorkspaceState()
        expect(s.used(on: "A") == [1])
        expect(s.menuTitle(displayOrder: []) == "")
        expect(s.menuTitle(displayOrder: ["A"]) == "[1]")
        expect(s.menuTitle(displayOrder: ["A", "B"]) == "[1]  │  [1]")
        s.active["A"] = 5
        s.hidden[1] = pw(2)
        s.hidden[2] = pw(9)
        s.hidden[3] = pw(5)             // parked window on the active workspace: no duplicate
        s.hidden[4] = pw(7, "B")
        expect(s.used(on: "A") == [2, 5, 9])
        expect(s.used(on: "B") == [1, 7])
        expect(s.menuTitle(displayOrder: ["A"]) == "2 [5] 9")
        expect(s.menuTitle(displayOrder: ["A", "B"]) == "2 [5] 9  │  [1] 7")
        expect(s.menuTitle(displayOrder: ["B", "A"]) == "[1] 7  │  2 [5] 9")
        expect(s.menuTitle(displayOrder: ["unknown"]) == "[1]")
    }

    func testJSONRoundTripWithOptionalParkPoint() throws {
        var s = WorkspaceState()
        s.active = ["A": 3, "B": 1]
        s.hidden[7] = pw(2, px: 100.5, py: 200)
        s.hidden[8] = pw(4)
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: data)
        expect(back == s)
        expect(back.hidden[7]?.px == 100.5 && back.hidden[7]?.py == 200)
        expect(back.hidden[8]?.px == nil && back.hidden[8]?.py == nil)
        // Stored JSON without px/py decodes as nil (state files from before the park point existed).
        let json = #"{"active":{},"hidden":{"1":{"ws":2,"scr":"A","x":1,"y":2,"w":3,"h":4,"z":5}}}"#
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(json.utf8))
        expect(old.hidden[1]?.px == nil && old.hidden[1]?.z == 5 && old.hidden[1]?.w == 3)
    }

    func testParkedWindowRelativeFrame() {
        expect(pw(1).relativeFrame == CGRect(x: 10, y: 20, width: 300, height: 200))
    }

    func testParkingSpots() {
        let sf = CGRect(x: 560, y: 1440, width: 1440, height: 900)
        let spots = Parking.spots(for: CGSize(width: 700, height: 500), screen: sf)
        expect(spots.count == 4)
        expect(spots[0] == CGPoint(x: 1999, y: 2339))
        expect(spots[1] == CGPoint(x: -139, y: 2339))
        expect(spots[2] == CGPoint(x: 1999, y: 1480))
        expect(spots[3] == CGPoint(x: -139, y: 1480))
        // The first spot leaves exactly a 1x1 corner on screen.
        let f = CGRect(origin: spots[0], size: CGSize(width: 700, height: 500)).intersection(sf)
        expect(f.width == 1 && f.height == 1)
    }

    func testOverlapsOtherThresholds() {
        let displays = [lg, mac]
        // Parked bottom-right of the MacBook: sticks out into nothing.
        expect(!Parking.overlapsOther(CGRect(x: 1999, y: 2339, width: 700, height: 500), home: 2, displays: displays))
        // Overlap of exactly 2 pt each way does not count; 3 pt does.
        let two = CGRect(x: 2558, y: 1438, width: 700, height: 500)       // 2 pt into the LG's corner
        expect(!Parking.overlapsOther(two, home: 2, displays: displays))
        let three = CGRect(x: 2557, y: 1437, width: 700, height: 500)
        expect(Parking.overlapsOther(three, home: 2, displays: displays))
        // Thin in one direction only is not enough.
        expect(!Parking.overlapsOther(CGRect(x: 2558, y: 1000, width: 700, height: 2), home: 2, displays: displays))
        // The home display itself is ignored; touching edges don't count.
        expect(!Parking.overlapsOther(CGRect(x: 0, y: 0, width: 100, height: 100), home: 1, displays: displays))
        expect(!Parking.overlapsOther(CGRect(x: 0, y: 1440, width: 500, height: 500), home: 1, displays: [lg]))
        expect(Parking.overlapsOther(CGRect(x: 600, y: 1500, width: 100, height: 100), home: 1, displays: displays))
        expect(!Parking.overlapsOther(CGRect(x: 5, y: 5, width: 10, height: 10), home: 1, displays: []))
    }

    func testParkSpotTolerance() {
        let e = pw(2, px: 100, py: 200)
        expect(Parking.update(for: CGRect(x: 100, y: 200, width: 50, height: 50), entry: e, offScreen: true) == .keep)
        expect(Parking.update(for: CGRect(x: 105.9, y: 200, width: 50, height: 50), entry: e, offScreen: true) == .keep)
        expect(Parking.update(for: CGRect(x: 106, y: 200, width: 50, height: 50), entry: e, offScreen: true) != .keep)
        expect(Parking.update(for: CGRect(x: 94.1, y: 200, width: 50, height: 50), entry: e, offScreen: true) == .keep)
        expect(Parking.update(for: CGRect(x: 94, y: 200, width: 50, height: 50), entry: e, offScreen: true) != .keep)
        expect(Parking.update(for: CGRect(x: 100, y: 205.9, width: 50, height: 50), entry: e, offScreen: true) == .keep)
        expect(Parking.update(for: CGRect(x: 100, y: 206, width: 50, height: 50), entry: e, offScreen: true) != .keep)
        expect(Parking.update(for: CGRect(x: 100, y: 194, width: 50, height: 50), entry: e, offScreen: true) != .keep)
        expect(Parking.update(for: CGRect(x: 100, y: 194.5, width: 999, height: 1), entry: e, offScreen: true) == .keep)   // size is irrelevant
    }

    func testFitClamps() {
        let size = CGSize(width: 1000, height: 800)
        expect(Parking.fit(CGRect(x: 10, y: 20, width: 300, height: 200), into: size) == CGRect(x: 10, y: 20, width: 300, height: 200))
        expect(Parking.fit(CGRect(x: -50, y: -5, width: 300, height: 200), into: size) == CGRect(x: 0, y: 0, width: 300, height: 200))
        expect(Parking.fit(CGRect(x: 900, y: 700, width: 300, height: 200), into: size) == CGRect(x: 700, y: 600, width: 300, height: 200))
        expect(Parking.fit(CGRect(x: 100, y: 100, width: 2000, height: 1600), into: size) == CGRect(x: 0, y: 0, width: 1000, height: 800))
        expect(Parking.fit(CGRect(x: 0, y: 0, width: 1000, height: 800), into: size) == CGRect(x: 0, y: 0, width: 1000, height: 800))
        expect(Parking.fit(CGRect(x: 0, y: 0, width: 1200, height: 100), into: size) == CGRect(x: 0, y: 0, width: 1000, height: 100))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WorkspaceRegressionTests: Suite {
    static var tests: [Test<WorkspaceRegressionTests>] { [
        ("testDefaultsAndLookups", WorkspaceRegressionTests.testDefaultsAndLookups),
        ("testIncomingOrderAndFilters", WorkspaceRegressionTests.testIncomingOrderAndFilters),
        ("testUsedAndMenuTitle", WorkspaceRegressionTests.testUsedAndMenuTitle),
        ("testJSONRoundTripWithOptionalParkPoint", WorkspaceRegressionTests.testJSONRoundTripWithOptionalParkPoint),
        ("testParkedWindowRelativeFrame", WorkspaceRegressionTests.testParkedWindowRelativeFrame),
        ("testParkingSpots", WorkspaceRegressionTests.testParkingSpots),
        ("testOverlapsOtherThresholds", WorkspaceRegressionTests.testOverlapsOtherThresholds),
        ("testParkSpotTolerance", WorkspaceRegressionTests.testParkSpotTolerance),
        ("testFitClamps", WorkspaceRegressionTests.testFitClamps),
        ("testSendAllActions", WorkspaceRegressionTests.testSendAllActions),
        ("testMakeRoomPushesOnlyTargetWorkspaceDown", WorkspaceRegressionTests.testMakeRoomPushesOnlyTargetWorkspaceDown),
    ] }
}

struct WorkspaceNavigationTests {
    func testPreviousTracking() {
        var s = WorkspaceState()
        expect(s.previousWorkspace("A") == nil)                     // nothing switched yet
        s.activate(1, on: "A")                                      // already there: no history
        expect(s.previousWorkspace("A") == nil)
        s.activate(3, on: "A")
        expect(s.activeWorkspace("A") == 3 && s.previousWorkspace("A") == 1)
        s.activate(5, on: "A")
        expect(s.previousWorkspace("A") == 3)
        // Back and forth twice returns.
        s.activate(s.previousWorkspace("A")!, on: "A")
        expect(s.activeWorkspace("A") == 3 && s.previousWorkspace("A") == 5)
        s.activate(s.previousWorkspace("A")!, on: "A")
        expect(s.activeWorkspace("A") == 5 && s.previousWorkspace("A") == 3)
        // Displays are independent.
        expect(s.previousWorkspace("B") == nil)
        s.activate(2, on: "B")
        expect(s.previousWorkspace("B") == 1 && s.previousWorkspace("A") == 3)
        s.resetActive()
        expect(s.previousWorkspace("A") == nil && s.activeWorkspace("A") == 1)
    }

    func testPersistence() throws {
        var s = WorkspaceState()
        s.activate(4, on: "A")
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(back == s && back.previousWorkspace("A") == 1)
        // A file from before has no "previous".
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active":{"A":2},"hidden":{}}"#.utf8))
        expect(old.activeWorkspace("A") == 2 && old.previousWorkspace("A") == nil)
        // A stale or impossible entry is ignored.
        var bad = WorkspaceState(); bad.previous = ["A": 99, "B": 1]
        expect(bad.previousWorkspace("A") == nil && bad.previousWorkspace("B") == nil)
    }

    func testStepStopsAtEnds() {
        var s = WorkspaceState()
        expect(s.stepped(-1, on: "A") == 1 && s.stepped(1, on: "A") == 2)
        s.activate(10, on: "A")
        expect(s.stepped(1, on: "A") == 10 && s.stepped(-1, on: "A") == 9)
    }

    func testParsersAndDefaults() {
        for n in 1...10 {
            let a = Action(rawValue: "workspace.moveFollow.\(n)")
            expect(a?.moveFollowWorkspace == n && a?.moveWorkspace == nil && a?.switchWorkspace == nil
                   && a?.sendAllWorkspace == nil && a?.gatherAppWorkspace == nil && a?.isWorkspaceAction == true)
            expect(a?.defaultShortcut == "")
        }
        expect(Action.moveToWorkspace3.moveFollowWorkspace == nil && Action.workspace3.moveFollowWorkspace == nil)
        for a in [Action.workspaceBackAndForth, .workspaceNext, .workspacePrevious] {
            expect(a.isWorkspaceAction && a.switchWorkspace == nil && a.moveWorkspace == nil && a.moveFollowWorkspace == nil)
        }
        expect(Action.workspaceBackAndForth.defaultShortcut == "alt+tab")
        expect(Action.workspaceNext.defaultShortcut == "alt+cmd+tab" && Action.workspacePrevious.defaultShortcut == "alt+cmd+shift+tab")
        expect(AppConfiguration().validate().isEmpty)               // no key bound twice
        expect(SnapLayouts.plan(for: .workspaceNext) == nil)
    }

    func testSettingsDecodeAndValidate() throws {
        let d = AppConfiguration()
        expect(!d.followOnSend && d.workspaceNames.isEmpty && d.workspaceLabels.isEmpty)
        let old = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"axTimeout":0.5}"#.utf8))
        expect(!old.followOnSend && old.workspaceNames.isEmpty && old.validate().isEmpty)
        let json = #"{"followOnSend":true,"workspaceNames":{"1":"web","2":" code ","10":"x"}}"#
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8))
        expect(c.followOnSend && c.validate().isEmpty)
        expect(c.workspaceLabels == [1: "web", 2: "code", 10: "x"])
        let bad = try JSONDecoder().decode(AppConfiguration.self, from: Data(
            #"{"workspaceNames":{"0":"a","11":"b","x":"c","3":"  ","4":"thirteen char","5":"twelve chars","6":"ok"}}"#.utf8))
        expect(bad.validate().count == 5)
        expect(bad.workspaceLabels == [5: "twelve chars", 6: "ok"])
        expect(bad.withDefaultsForOutOfRange().workspaceNames == ["5": "twelve chars", "6": "ok"])
        expect(bad.withDefaultsForOutOfRange().validate().isEmpty)
    }

    func testMenuTitleWithNames() {
        var s = WorkspaceState()
        s.activate(2, on: "A")
        s.hidden[7] = ParkedWindow(ws: 4, scr: "A", x: 0, y: 0, w: 1, h: 1, z: 1)
        expect(s.menuTitle(displayOrder: ["A"]) == "[2] 4")
        let names = [2: "code", 4: "mail"]
        expect(s.menuTitle(displayOrder: ["A", "B"], names: names) == "[2 code] 4  │  [1]")   // only the active one is named
        expect(s.menuTitle(displayOrder: ["A"], names: [1: "web"]) == "[2] 4")
    }

    func testHelpRows() {
        let b = Dictionary(uniqueKeysWithValues: AppConfiguration().resolvedBindings().bindings.map { ($0.0, $0.1) })
        let rows = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: false), gestures: false).flatMap(\.rows)
        expect(rows.contains { $0.text.hasPrefix("Back to the previous workspace") && $0.keys == "⌥ ⇥" })
        expect(rows.contains { $0.text == "Next workspace" && $0.keys == "⌥⌘ ⇥" })
        expect(!rows.contains { $0.text.contains("and go there") })    // no default keys, so not listed
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WorkspaceNavigationTests: Suite {
    static var tests: [Test<WorkspaceNavigationTests>] { [
        ("testPreviousTracking", WorkspaceNavigationTests.testPreviousTracking),
        ("testPersistence", WorkspaceNavigationTests.testPersistence),
        ("testStepStopsAtEnds", WorkspaceNavigationTests.testStepStopsAtEnds),
        ("testParsersAndDefaults", WorkspaceNavigationTests.testParsersAndDefaults),
        ("testSettingsDecodeAndValidate", WorkspaceNavigationTests.testSettingsDecodeAndValidate),
        ("testMenuTitleWithNames", WorkspaceNavigationTests.testMenuTitleWithNames),
        ("testHelpRows", WorkspaceNavigationTests.testHelpRows),
    ] }
}

/// Workspace 10 on the 0 key.
struct TenthWorkspaceTests {
    func testPlusCardOffersWorkspace10() {
        let c = OverviewModel.cards(active: 1, visible: [1], parked: (2...9).map { (UInt32($0), $0, 1) })
        expect(c.last?.isPlus == true && c.last?.workspace == 10)
    }

    func testZeroKeysAndHelp() {
        let r = AppConfiguration().resolvedBindings().bindings
        expect(r.first { $0.0 == .workspace10 }?.1 == Shortcut("alt+0"))
        expect(r.first { $0.0 == .moveToWorkspace10 }?.1 == Shortcut("alt+shift+0"))
        expect(r.first { $0.0 == .restoreAllWindows }?.1 == Shortcut("alt+shift+r"))        // ⌃⌥⇧ 0 now sends all to 10
        expect(r.first { $0.0 == .sendAllToWorkspace10 }?.1 == Shortcut("ctrl+alt+shift+0"))
        expect(AppConfiguration().validate().isEmpty)                                         // no duplicate keys
    }

    func testSecondRestoreKeyIsUnboundByDefault() {
        // ⌃⌥⌘ A is taken by a macOS shortcut on some Macs; the action stays for config.json.
        let r = AppConfiguration().resolvedBindings().bindings
        expect(!r.contains { $0.0 == .restoreAllWindowsAlt })
        expect(Action.restoreAllWindowsAlt.isRestoreAll && Action.restoreAllWindows.isRestoreAll && !Action.workspace1.isRestoreAll)
        expect(Action.restoreAllWindowsAlt.isWorkspaceAction && Action.restoreAllWindowsAlt.switchWorkspace == nil)
    }

    func testStateAcceptsWorkspace10() throws {
        var s = WorkspaceState()
        s.active["ext"] = 10
        s.hidden[1] = ParkedWindow(ws: 10, scr: "ext", x: 0, y: 0, w: 100, h: 100, z: 1)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(back.activeWorkspace("ext") == 10 && back.used(on: "ext") == [10])
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension TenthWorkspaceTests: Suite {
    static var tests: [Test<TenthWorkspaceTests>] { [
        ("testPlusCardOffersWorkspace10", TenthWorkspaceTests.testPlusCardOffersWorkspace10),
        ("testZeroKeysAndHelp", TenthWorkspaceTests.testZeroKeysAndHelp),
        ("testSecondRestoreKeyIsUnboundByDefault", TenthWorkspaceTests.testSecondRestoreKeyIsUnboundByDefault),
        ("testStateAcceptsWorkspace10", TenthWorkspaceTests.testStateAcceptsWorkspace10),
    ] }
}
