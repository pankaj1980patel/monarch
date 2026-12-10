import Foundation
import MonarchCore

// MARK: - Functionality review fixes (2026-11-26)

/// The menu's snapping toggle and ⌃⌥ M / ⌃⌥ H must not write Monarch's copy over config.json.
struct ConfigPatchTests {
    func json(_ d: Data?) -> [String: Any]? { d.flatMap { try? ConfigFile.object(from: $0) } }

    func testKeepsEditsNotYetReloaded() {
        // The user changed axTimeout and a binding but hasn't pressed ⌃⌥⇧ R; then toggles ⌃⌥ H.
        let file = Data(#"{"axTimeout": 1.5, "bindings": {"snap.left": "ctrl+alt+j"}, "sameAppHover": false}"#.utf8)
        let out = json(ConfigFile.patch(file, exists: true, changes: ["sameAppHover": true]))
        expect(out?["sameAppHover"] as? Bool == true)
        expect(out?["axTimeout"] as? Double == 1.5)
        expect((out?["bindings"] as? [String: String])?["snap.left"] == "ctrl+alt+j")
        // Nothing of Monarch's copy added (empty tables are the file's frame).
        let frame: Set<String> = ["workspaceNames", "appShortcuts"]
        expect(Set(out?.keys.map { $0 } ?? []).subtracting(frame) == ["sameAppHover", "axTimeout", "bindings"])
        expect((out?["bindings"] as? [String: String])?.count == 1)
    }

    func testBrokenFileIsNeverWritten() {
        expect(ConfigFile.patch(Data(#"{"axTimeout": 0.3,, }"#.utf8), exists: true, changes: ["snappingEnabled": false]) == nil)
        expect(ConfigFile.patch(nil, exists: true, changes: ["snappingEnabled": false]) == nil)     // unreadable
        expect(ConfigFile.patch(Data("[1, 2]".utf8), exists: true, changes: ["snappingEnabled": false]) == nil)
    }

    func testNoFileWritesDefaultsWithTheChange() throws {
        let out = try configFrom(ConfigFile.patch(nil, exists: false, changes: ["snappingEnabled": false])!)
        var want = AppConfiguration(); want.snappingEnabled = false
        expect(out == want)
    }
}

/// Launch checks the config like ⌃⌥⇧ R: out-of-range values aren't applied.
struct LaunchValidationTests {
    func testOutOfRangeValuesFallBackToDefaults() {
        var c = AppConfiguration()
        c.axTimeout = 60
        var g = GestureConfig(); g.ratio = 0.2; g.lockDistance = 3; g.thumbAreaWidth = 0.9; g.threeFinger = 0.1
        c.gestures = g
        expect(c.validate().count == 4)
        let fixed = c.withDefaultsForOutOfRange()
        expect(fixed.validate().isEmpty)
        expect(fixed.axTimeout == AppConfiguration().axTimeout && fixed.gestures?.ratio == GestureConfig().ratio)
        expect(fixed.gestures?.threeFinger == 0.1)               // values in range are kept
    }
}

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

/// Only the macOS shortcuts Monarch registered itself are turned off.
struct SystemShortcutTests {
    func testOnlyOwnedShortcutsAreTurnedOff() {
        let cmdTab = Shortcut("cmd+tab")!, cmdShiftTab = Shortcut("cmd+shift+tab")!, other = Shortcut("ctrl+alt+left")!
        expect(SystemShortcuts.owned(by: [cmdTab, other]) == [1])
        expect(SystemShortcuts.owned(by: [cmdTab, cmdShiftTab, Shortcut("cmd+`")!]) == [1, 2, 6])
        expect(SystemShortcuts.owned(by: [other]).isEmpty)
        expect(SystemShortcuts.owned(by: []).isEmpty)
    }

    /// ⌘Tab and ⌘⇧Tab are Monarch's by default; ⌘` stays macOS's (next window of the same app).
    func testDefaultBindingsOwnTabButNotGrave() {
        let shortcuts = AppConfiguration().resolvedBindings().bindings.map(\.1)
        expect(SystemShortcuts.owned(by: shortcuts) == [1, 2])
    }
}

/// Window ids restart at boot: entries from an earlier boot must not match new windows.
struct BootSessionTests {
    func state(boot: String?) -> WorkspaceState {
        var s = WorkspaceState()
        s.boot = boot
        s.hidden["101"] = ParkedWindow(ws: 3, scr: "ext", x: 0, y: 0, w: 100, h: 100, z: 1)
        s.active["ext"] = 3
        return s
    }

    func testEntriesFromAnEarlierBootAreDropped() {
        var s = state(boot: "boot-A")
        expect(s.adopt(boot: "boot-B"))
        expect(s.hidden.isEmpty && s.active.isEmpty && s.boot == "boot-B")
    }

    func testSameBootKeepsEverything() {
        var s = state(boot: "boot-A")
        expect(!s.adopt(boot: "boot-A"))
        expect(s.hidden.count == 1 && s.activeWorkspace("ext") == 3)
    }

    func testFilesWithoutABootAreKeptAndStamped() throws {
        var s = state(boot: nil)
        expect(!s.adopt(boot: "boot-A") && s.hidden.count == 1 && s.boot == "boot-A")
        // Older files have no "boot" key and still load.
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active": {}, "hidden": {}}"#.utf8))
        expect(old.boot == nil)
        let round = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(round.boot == "boot-A")
    }
}

/// A rebuild restarts Monarch with SIGHUP, so windows on hidden workspaces stay parked; a real
/// quit (SIGTERM, the menu) brings them back.
struct QuitRestoreTests {
    func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testBuildScriptRestartsWithSIGUSR1AndWaits() throws {
        // SIGHUP is what a closing terminal sends: it must stay a normal quit.
        let script = try source("scripts/build-app.sh")
        let kills = script.split(separator: "\n").filter { $0.contains("pkill") }
        expect(!kills.isEmpty && kills.allSatisfy { $0.contains("-USR1") })
        expect(script.contains("pgrep -x \"$APP_NAME\" >/dev/null || break"))
    }

    func testHandoverIdentifiesTheNewCopyByPid() throws {
        // The agent's copy isn't a registered app while it waits for the handover, so a
        // bundle-id lookup never found it: the old copy stayed, and launchd restarted the
        // agent's copy every few seconds.
        let main = try source("Sources/Monarch/App/main.swift")
        expect(main.contains("postNotificationName(monarchHandoverNote, object: String(me)"))
        let app = try source("Sources/Monarch/App/AppDelegate.swift")
        expect(app.contains("Self.isAnotherCopy(pid)"))
        expect(!app.contains("runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier"))
    }

    func testLaunchAtLoginSurvivesAQuitMidRepair() throws {
        // A repair unregisters the agent and registers it a second later; a quit in between
        // (a rebuild's restart) used to leave it off for good. That second is marked, so the
        // next copy and the build script finish the repair, and only then: an agent switched
        // off in Login Items must stay off.
        let app = try source("Sources/Monarch/App/AppDelegate.swift")
        expect(app.contains("forKey: \"loginRepairPending\""))
        expect(app.contains("else if Self.repairPending, status == .notRegistered"))
        expect(!app.contains("loginWanted"))
        expect(app.contains("guard self?.agentRepairStopped == false else { Self.repairPending = false; return }"))
        let script = try source("scripts/build-app.sh")
        expect(script.contains("defaults read \"$BUNDLE_ID\" loginRepairPending"))
        expect(!script.contains("launchAtLogin"))
    }

    func testQuitBringsParkedWindowsBack() throws {
        let app = try source("Sources/Monarch/App/AppDelegate.swift")
        expect(app.contains("workspaces.prepareForQuit(keepParked: restarting)"))
        let main = try source("Sources/Monarch/App/main.swift")
        expect(main.contains("makeSignalSource(signal: SIGUSR1"))
    }
}

/// Which side of the trackpad a resting thumb is looked for on (right- or left-handed).
struct ThumbAreaTests {
    typealias C = MotionConsensusTests.Contact
    let t = MotionConsensusTests()

    func config(_ area: GestureConfig.ThumbArea, width: Double = 1.0 / 3) -> GestureConfig {
        var c = GestureConfig(); c.thumbArea = area; c.thumbAreaWidth = width
        return c
    }

    func testDefaultIsLeftThird() {
        let c = GestureConfig()
        expect(c.thumbArea == .left && close(c.thumbAreaWidth, 1.0 / 3))
        expect(c.inThumbArea(0.2) && !c.inThumbArea(0.5) && !c.inThumbArea(0.9))
    }

    func testRightAreaForLeftHanded() {
        let c = config(.right)
        expect(c.inThumbArea(0.9) && !c.inThumbArea(0.1))
        // Left-handed: the thumb rests on the right, the fingers swipe to its left.
        let thumbRight = t.fingers(3, dy: 0.01, x: 0.3) + [C(id: 9, x: 0.92, y: 0.1)]
        expect(t.lockedFingers(t.run(thumbRight, config: c)) == 3)
        // A thumb on the left (not in a corner) now counts as a finger.
        let thumbLeft = t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.08, y: 0.5)]
        expect(t.lockedFingers(t.run(thumbLeft, frames: 24, config: c)) == 4)
    }

    func testBothSides() {
        let c = config(.both, width: 0.25)
        expect(c.inThumbArea(0.1) && c.inThumbArea(0.9) && !c.inThumbArea(0.5) && !c.inThumbArea(0.3))
        for x: Float in [0.08, 0.92] {
            expect(t.lockedFingers(t.run(t.fingers(3, dy: 0.01, x: 0.4) + [C(id: 9, x: x, y: 0.1)], config: c)) == 3)
        }
    }

    func testAnywhere() {
        let c = config(.anywhere)
        expect(t.lockedFingers(t.run(t.fingers(3, dy: 0.01, x: 0.2) + [C(id: 9, x: 0.6, y: 0.9)], config: c)) == 3)
    }

    func testWidth() {
        let narrow = config(.left, width: 0.15)
        expect(narrow.inThumbArea(0.1) && !narrow.inThumbArea(0.2))
    }

    func testDecodingAndValidation() throws {
        let g = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbArea": "right", "thumbAreaWidth": 0.25}"#.utf8))
        expect(g.thumbArea == .right && g.thumbAreaWidth == 0.25)
        let old = try JSONDecoder().decode(GestureConfig.self, from: Data("{}".utf8))
        expect(old.thumbArea == .left)                          // configs from before: left third
        var c = AppConfiguration(); var bad = GestureConfig(); bad.thumbAreaWidth = 0.05; c.gestures = bad
        expect(c.validate().contains { $0.contains("thumbAreaWidth") })
        // A typo falls back to the default word, keeping the other settings (and the rest of the file).
        let typo = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbArea": "middle", "appExpose": "Monarch", "trigger": "lift", "thumbCorners": ["topLeft", "top"]}"#.utf8))
        expect(typo.thumbArea == .left && typo.appExpose == .monarch && typo.trigger == .lift && typo.thumbCorners == [.topLeft])
        let allTypos = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorners": ["top", "bottom"]}"#.utf8))
        expect(allTypos.thumbCorners == nil)                                 // falls back to thumbArea
        let empty = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorners": []}"#.utf8))
        expect(empty.thumbCorners == [])                                     // written empty: stays empty
    }
}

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

/// A contact in a corner of the thumb area is a resting thumb, however it moves.
struct ThumbCornerTests {
    typealias C = MotionConsensusTests.Contact
    let t = MotionConsensusTests()

    func testCornerThumbMovingWithTheFingersIsLeftOut() {
        // Top-left and bottom-left; the thumb drags along with the hand (same direction and
        // distance), which motion alone would take for a fourth finger.
        for y: Float in [0.95, 0.05] {
            let o = t.run(t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.05, y: y, dy: 0.01)])
            expect(t.lockedFingers(o) == 3)
        }
    }

    func testCornerThumbPlusTwoFingersIsAScroll() {
        // All three move together, but one is the corner thumb: two fingers, no gesture.
        let o = t.run([C(id: 1, x: 0.5, y: 0.5, dy: 0.01), C(id: 2, x: 0.6, y: 0.5, dy: 0.01),
                       C(id: 9, x: 0.05, y: 0.95, dy: 0.01)], frames: 24)
        expect(o.allSatisfy { $0.locked == nil })
    }

    func testCornerFollowsTheThumbArea() {
        var c = GestureConfig()
        expect(c.inThumbCorner(0.05, 0.95) && c.inThumbCorner(0.1, 0.05))
        expect(c.inThumbCorner(0.95, 0.05))                                  // bottom-right too
        expect(!c.inThumbCorner(0.95, 0.95) && !c.inThumbCorner(0.05, 0.5) && !c.inThumbCorner(0.2, 0.95))
        expect(c.effectiveThumbCorners == [.topLeft, .bottomLeft, .bottomRight])
        c.thumbArea = .right
        expect(c.inThumbCorner(0.95, 0.95) && c.inThumbCorner(0.05, 0.05) && !c.inThumbCorner(0.05, 0.95))
        c.thumbArea = .both
        expect(c.inThumbCorner(0.95, 0.05) && c.inThumbCorner(0.05, 0.05))
        c.thumbCorner = 0
        expect(!c.inThumbCorner(0.01, 0.01))
    }

    func testBottomRightContactIsLeftOut() {
        // Right-handed default: something resting bottom-right (palm, other hand) moving along.
        let o = t.run(t.fingers(3, dy: 0.01, x: 0.4) + [C(id: 9, x: 0.95, y: 0.05, dy: 0.01)])
        expect(t.lockedFingers(o) == 3)
    }

    func testChosenCorners() throws {
        let g = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorners": ["topLeft", "bottomRight"]}"#.utf8))
        expect(g.effectiveThumbCorners == [.topLeft, .bottomRight])
        expect(g.inThumbCorner(0.05, 0.95) && g.inThumbCorner(0.95, 0.05) && !g.inThumbCorner(0.05, 0.05))
        var none = GestureConfig(); none.thumbCorners = []
        expect(!none.inThumbCorner(0.05, 0.95))
        expect(GestureConfig().thumbCorners == nil)                         // default: from thumbArea
    }

    func testCornersOffCountsAMovingCornerContact() {
        var c = GestureConfig(); c.thumbCorner = 0
        let o = t.run(t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.05, y: 0.95, dy: 0.01)], config: c)
        expect(t.lockedFingers(o) == 4)
    }

    func testOffWithThumbRejectionOff() {
        var c = GestureConfig(); c.thumbRejection = false
        let o = t.run(t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.05, y: 0.95, dy: 0.01)], config: c)
        expect(t.lockedFingers(o) == 4)
    }

    func testDecodingAndValidation() throws {
        expect(close(GestureConfig().thumbCorner, 0.15))
        let g = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorner": 0.2}"#.utf8))
        expect(close(g.thumbCorner, 0.2))
        var c = AppConfiguration(); var bad = GestureConfig(); bad.thumbCorner = 0.6; c.gestures = bad
        expect(c.validate().contains { $0.contains("thumbCorner") })
        expect(c.withDefaultsForOutOfRange().gestures?.thumbCorner == GestureConfig().thumbCorner)
    }
}

/// Quitting or restarting right after a switch: entries that no longer match where windows are.
struct InterruptedSwitchTests {
    func entry(ws: Int, scr: String = "ext") -> ParkedWindow { ParkedWindow(ws: ws, scr: scr, x: 0, y: 0, w: 100, h: 100, z: 1) }

    func testParkCutOffLeavesAVisibleWindowThatIsNotParked() {
        var s = WorkspaceState()
        s.hidden["1"] = entry(ws: 2)                     // its park never ran: it shows
        s.hidden["2"] = entry(ws: 2)                     // really parked
        s.hidden["3"] = entry(ws: 3)                     // park still on its way: leave it
        let dropped = s.dropShown(shows: { $0 == 1 || $0 == 3 }, moving: { $0 == 3 })
        expect(dropped == [1])
        expect(!s.isParked(1) && s.isParked(2) && s.isParked(3))
    }

    func testRestoreCutOffIsBroughtBack() {
        // Display "ext" shows workspace 2; window 5's restore to it was cut off by a restart and
        // kept as an entry on workspace 2. Window 6 is on hidden workspace 3.
        var s = WorkspaceState()
        s.active["ext"] = 2
        s.hidden["5"] = entry(ws: 2)
        s.hidden["6"] = entry(ws: 3)
        s.hidden["7"] = entry(ws: 1, scr: "builtin")     // builtin shows 1 (default): also stuck
        let stuck = s.takeOnShowingWorkspace { _ in true }
        expect(stuck.map(\.id) == [5, 7])
        expect(!s.isParked(5) && s.isParked(6) && !s.isParked(7))
    }

    func testIneligibleEntriesStay() {
        var s = WorkspaceState()
        s.hidden["5"] = entry(ws: 1)
        expect(s.takeOnShowingWorkspace { _ in false }.isEmpty && s.isParked(5))
    }
}

/// The log kept for diagnostics reports.
struct LogTests {
    func testBufferKeepsTheNewestLinesInOrder() {
        var b = LogBuffer(capacity: 3)
        for i in 1...2 { b.append("\(i)") }
        expect(b.all == ["1", "2"])
        for i in 3...7 { b.append("\(i)") }
        expect(b.all == ["5", "6", "7"] && b.count == 3)
    }

    func testLineFormatIsOneLine() {
        let l = LogFormat.line(time: "2026-11-26 08:00:00.000", level: "error", category: "workspaces", "a\nb")
        expect(l == "2026-11-26 08:00:00.000 error [workspaces] a ⏎ b")
        expect(LogFormat.line(time: "t", level: "info", category: "app", "x") == "t info  [app] x")
    }

    func testRotation() {
        expect(!LogFormat.shouldRotate(size: 1000, limit: 1 << 20))
        expect(LogFormat.shouldRotate(size: 1 << 20, limit: 1 << 20))
    }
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
        s.hidden["1"] = ParkedWindow(ws: 10, scr: "ext", x: 0, y: 0, w: 100, h: 100, z: 1)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(back.activeWorkspace("ext") == 10 && back.used(on: "ext") == [10])
    }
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
        s.hidden["2"] = entry(ws: 1, asleep: true)
        s.hidden["5"] = entry(ws: 1)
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
        s.hidden["1"] = entry(ws: 2, scr: "gone")
        s.hidden["2"] = entry(ws: 3, scr: "L")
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
        s.hidden["1"] = entry(ws: 2, z: 1)
        s.hidden["2"] = entry(ws: 2, z: 2)
        for id in [7, 8] {                                                      // two ⌥⇧2 in a row
            s.makeRoom(1, onTopOf: 2, on: "L")
            s.hidden[String(id)] = entry(ws: 2, z: 1)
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

/// The overview only lists used workspaces and the first free one: ⇧ + digit sends the
/// selected window to any workspace (3 when 1, 4 and the "+" for 2 show).
struct OverviewDigitTests {
    func testDigitKeyCodes() {
        let top = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        expect(top.map { OverviewModel.workspace(forKeyCode: $0) } == (1...10).map { Optional($0) })
        let pad = [83, 84, 85, 86, 87, 88, 89, 91, 92, 82]
        expect(pad.map { OverviewModel.workspace(forKeyCode: $0) } == (1...10).map { Optional($0) })
        expect(OverviewModel.workspace(forKeyCode: 0) == nil)      // A
        expect(OverviewModel.workspace(forKeyCode: 49) == nil)     // Space
    }

    func testShiftDigitSendsSelectedWindow() {
        expect(OverviewModel.digitAction(keyCode: 20, shift: true, carrying: false, windowSelected: true) == .send(3))
        expect(OverviewModel.digitAction(keyCode: 20, shift: false, carrying: true, windowSelected: true) == .send(3))
        expect(OverviewModel.digitAction(keyCode: 29, shift: true, carrying: false, windowSelected: true) == .send(10))
        // Plain digit, or no window selected (a card): show that workspace.
        expect(OverviewModel.digitAction(keyCode: 20, shift: false, carrying: false, windowSelected: true) == .show(3))
        expect(OverviewModel.digitAction(keyCode: 20, shift: true, carrying: false, windowSelected: false) == .show(3))
        expect(OverviewModel.digitAction(keyCode: 0, shift: true, carrying: false, windowSelected: true) == nil)
    }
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

/// The terminal actions (iTerm unless config.json's "terminalApp" says otherwise) have no
/// default key: iTerm's own hotkey covers opening it. They can still be bound in config.json.
struct TerminalKeyTests {
    func testDefaultsAndNoClash() {
        expect(Action.openTerminal.defaultShortcut.isEmpty && Action.newTerminalWindow.defaultShortcut.isEmpty)
        expect(Action.openTerminal.isTerminalAction && Action.newTerminalWindow.isTerminalAction)
        expect(!Action.allCases.contains { $0.isTerminalAction && ($0.isWorkspaceAction || $0.isFocusAction || $0.isSwitcherAction) })
        expect(AppConfiguration().validate().isEmpty)              // no key bound twice
        expect(SnapLayouts.plan(for: .openTerminal) == nil)
    }

    func testTerminalAppSetting() throws {
        expect(AppConfiguration().terminalApp == "com.googlecode.iterm2")
        let custom = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"terminalApp":"com.apple.Terminal"}"#.utf8))
        expect(custom.terminalApp == "com.apple.Terminal")
        let blank = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"terminalApp":""}"#.utf8))
        expect(blank.terminalApp == "com.googlecode.iterm2")
        // An old file without the key gets the default terminal app.
        let old = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"bindings":{"snap.left":"ctrl+alt+left"}}"#.utf8))
        expect(old.terminalApp == "com.googlecode.iterm2" && old.bindings["app.terminal"] == "")
        // Bound in config.json, they show on the shortcut sheet.
        let bound = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"bindings":{"app.terminal.newWindow":"ctrl+alt+cmd+t"}}"#.utf8))
        let b = Dictionary(uniqueKeysWithValues: bound.resolvedBindings().bindings.map { ($0.0, $0.1) })
        let rows = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: false), gestures: false).flatMap(\.rows)
        expect(rows.contains { $0.text == "New terminal window" })
    }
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
        s.hidden["7"] = ParkedWindow(ws: 4, scr: "A", x: 0, y: 0, w: 1, h: 1, z: 1)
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

struct AppRuleAndScratchpadTests {
    private func disp(_ id: UInt32, _ name: String, _ x: CGFloat, builtin: Bool = false) -> Display {
        let f = CGRect(x: x, y: 0, width: 1000, height: 800)
        return Display(id: id, name: name, isBuiltin: builtin, frame: f, visibleFrame: f.insetBy(dx: 0, dy: 20), uuid: "U\(id)")
    }

    func testRuleValidationAndMatching() throws {
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"""
        {"appRules":[{"app":"com.A","workspace":3,"extra":1},{"app":"","workspace":2},{"app":"com.B","workspace":11},
        {"app":"com.C"},{"app":"com.D","display":"  "},{"app":"com.E","ignore":true},{"app":"COM.a","workspace":4},{"workspace":"x"}]}
        """#.utf8))
        expect(c.appRules.count == 8)
        let p = c.validate()
        expect(p.count == 6)                                       // empty, 11, nothing to do, blank display, duplicate, no app
        expect(c.appRules[0].problem == nil && c.appRules[5].isIgnore && c.appRules[5].problem == nil)
        let clean = c.withDefaultsForOutOfRange()
        expect(clean.appRules.map(\.app) == ["com.A", "com.E", "COM.a"] && clean.validate().count == 1)   // the duplicate remains
        expect(AppRules.match(clean.appRules, bundleID: "com.a")?.workspace == 3)    // first rule, case-insensitive
        expect(AppRules.match(clean.appRules, bundleID: "com.zzz") == nil)
        expect(AppRules.ignoredBundles(clean.appRules) == ["com.e"])
        // Old files have none.
        let old = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        expect(old.appRules.isEmpty && old.scratchpadApp.isEmpty && old.validate().isEmpty)
        let s = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"scratchpadApp":" com.x "}"#.utf8))
        expect(s.scratchpadApp == "com.x")
    }

    func testDisplaySelectors() {
        let l = disp(1, "Built-in Retina Display", 0, builtin: true), r = disp(2, "LG UltraFine", 1000), far = disp(3, "Dell U2720Q", 2000)
        let all = [far, l, r]                                      // order of the list doesn't matter
        func uuid(_ s: String) -> String? { AppRules.display(for: s, in: all)?.uuid }
        expect(uuid("main") == "U1" && uuid("PRIMARY") == "U1" && uuid("builtin") == "U1" && uuid("internal") == "U1")
        expect(uuid("external") == "U2" && uuid("left") == "U1" && uuid("right") == "U3")
        expect(uuid("1") == "U1" && uuid("2") == "U2" && uuid("3") == "U3" && uuid("4") == nil && uuid("0") == nil)
        expect(uuid("lg") == "U2" && uuid(" dell ") == "U3" && uuid("nothing") == nil && uuid("") == nil)
        expect(AppRules.display(for: "right", in: [l])?.uuid == "U1" && AppRules.display(for: "external", in: [l]) == nil)
        expect(AppRules.display(for: "main", in: []) == nil)
    }

    func testPlacement() {
        let l = disp(1, "A", 0, builtin: true), r = disp(2, "B", 1000)
        let active = { (u: String) in u == "U1" ? 1 : 2 }
        func go(_ rule: AppRule, from: Display?) -> (String, Int)? {
            AppRules.placement(for: rule, windowDisplay: from, displays: [l, r], active: active).map { ($0.display.uuid, $0.workspace) }
        }
        expect(go(AppRule(app: "x", workspace: 3), from: l)! == ("U1", 3))
        expect(go(AppRule(app: "x", workspace: 1), from: l) == nil)               // already showing there
        expect(go(AppRule(app: "x", workspace: 2, display: "right"), from: r) == nil)
        expect(go(AppRule(app: "x", display: "right"), from: l)! == ("U2", 2))     // that display's showing workspace
        expect(go(AppRule(app: "x", workspace: 5, display: "nope"), from: r)! == ("U2", 5))   // unknown display: stays
        expect(go(AppRule(app: "x", display: "nope"), from: r) == nil)
        expect(go(AppRule(app: "x", workspace: 3, ignore: true), from: l) == nil)
    }

    func testScratchpadLogic() throws {
        expect(Scratchpad.toggle(parked: true, onMouseDisplay: true, focused: false) == .bring)
        expect(Scratchpad.toggle(parked: false, onMouseDisplay: false, focused: true) == .bring)
        expect(Scratchpad.toggle(parked: false, onMouseDisplay: true, focused: true) == .hide)
        expect(Scratchpad.toggle(parked: false, onMouseDisplay: true, focused: false) == .focus)
        let v = CGRect(x: 100, y: 20, width: 1000, height: 780)
        expect(Scratchpad.frame(size: CGSize(width: 400, height: 300), in: v) == CGRect(x: 400, y: 260, width: 400, height: 300))
        expect(Scratchpad.frame(size: CGSize(width: 2000, height: 900), in: v) == v)

        var s = WorkspaceState()
        expect(s.toggleScratchpadMark(7) && s.scratchpad == 7)
        expect(s.toggleScratchpadMark(9) && s.scratchpad == 9)      // replaces
        expect(!s.toggleScratchpadMark(9) && s.scratchpad == nil)   // again clears
        s.scratchpad = 5
        expect(!s.windowClosed(6) && s.scratchpad == 5 && s.windowClosed(5) && s.scratchpad == nil)

        // Hidden: parked on workspace 0, which nothing restores and nothing shows.
        s.scratchpad = 5
        s.hidden["5"] = ParkedWindow(ws: ParkedWindow.scratchpadWorkspace, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 0)
        expect(s.scratchpadIsHidden && s.parked(5)?.isScratchpad == true)
        for n in 1...WorkspaceState.count { expect(s.incoming(n, on: "A").isEmpty) }
        expect(s.used(on: "A") == [1] && s.menuTitle(displayOrder: ["A"]) == "[1]")
        expect(OverviewModel.cards(active: 1, visible: [], parked: [(5, 0, 0)]).allSatisfy { $0.workspace >= 1 && $0.windows.isEmpty })
        // It survives a restart (same boot) and is dropped on another boot with its entry.
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(back == s && back.scratchpad == 5)
        var other = s; other.boot = "old"
        other.adopt(boot: "new")
        expect(other.scratchpad == nil && other.hidden.isEmpty)
        // Older files have no scratchpad.
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active":{},"hidden":{}}"#.utf8))
        expect(old.scratchpad == nil && !old.scratchpadIsHidden)
        // Defaults don't clash, and the actions parse apart from workspaces.
        expect(Action.scratchpadToggle.defaultShortcut == "alt+`" && Action.scratchpadSet.defaultShortcut == "alt+shift+`")
        expect(Action.scratchpadToggle.isScratchpadAction && !Action.scratchpadToggle.isWorkspaceAction)
        expect(AppConfiguration().validate().isEmpty)
    }
}

struct AppLaunchWindowTests {
    func testDiscoveredWindowsAreNewOnlyForLaunchedApps() {
        expect(!AppLaunchWindows.discoveredAreNew(launchedAt: nil, now: 100))          // running before Monarch
        expect(AppLaunchWindows.discoveredAreNew(launchedAt: 100, now: 100.4))         // first discovery right after launch
        expect(AppLaunchWindows.discoveredAreNew(launchedAt: 100, now: 104))           // after the retries
        expect(!AppLaunchWindows.discoveredAreNew(launchedAt: 100, now: 200))          // far too late: existing windows
    }
}

struct WindowHandlingTests {
    private let area = CGRect(x: 0, y: 25, width: 1440, height: 875)

    func testGapsConfig() throws {
        expect(AppConfiguration().gaps == .zero && !AppConfiguration().dragToSnap)
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"gaps":{"inner":8},"dragToSnap":true}"#.utf8))
        expect(c.gaps == Gaps(outer: 0, inner: 8) && c.dragToSnap && c.validate().isEmpty)
        let bad = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"gaps":{"outer":-1,"inner":101}}"#.utf8))
        expect(bad.validate().count == 2)
        expect(bad.withDefaultsForOutOfRange().gaps == .zero && bad.gaps.clamped == Gaps(outer: 0, inner: 100))
        let old = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        expect(old.gaps == .zero && !old.dragToSnap)
    }

    func testSnapGaps() {
        let g = Gaps(outer: 10, inner: 7)
        let l = Geometry.rect(for: UnitRect(0, 0, 0.5, 1), in: area, gaps: g)
        let r = Geometry.rect(for: UnitRect(0.5, 0, 0.5, 1), in: area, gaps: g)
        expect(l.minX == area.minX + 10 && r.maxX == area.maxX - 10)           // outer at the screen edges
        expect(l.minY == area.minY + 10 && l.maxY == area.maxY - 10)
        expect(r.minX - l.maxX == 7)                                          // exactly inner between
        // Maximize: outer only. Zero gaps: unchanged from before.
        expect(Geometry.rect(for: UnitRect(0, 0, 1, 1), in: area, gaps: g) == area.insetBy(dx: 10, dy: 10))
        expect(Geometry.rect(for: UnitRect(0, 0, 0.5, 1), in: area, gaps: .zero) == Geometry.rect(for: UnitRect(0, 0, 0.5, 1), in: area))
        // Odd inner and thirds: still exact.
        for inner in [1.0, 5.0, 13.0] {
            let gg = Gaps(outer: 3, inner: inner)
            let a = Geometry.rect(for: UnitRect(0, 0, 1.0 / 3, 1), in: area, gaps: gg)
            let b = Geometry.rect(for: UnitRect(1.0 / 3, 0, 2.0 / 3, 1), in: area, gaps: gg)
            expect(b.minX - a.maxX == CGFloat(inner))
            let tl = Geometry.rect(for: UnitRect(0, 0, 0.5, 0.5), in: area, gaps: gg)
            let bl = Geometry.rect(for: UnitRect(0, 0.5, 0.5, 0.5), in: area, gaps: gg)
            expect(bl.minY - tl.maxY == CGFloat(inner))
        }
        // The ½ → ⅓ → ⅔ cycle is decided by timing, not by frames, so gapped frames cycle as before.
        let h = WindowHistory()
        expect(h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0) == 0 && h.nextCycleIndex(key: "left", window: 1, count: 3, now: 0.5) == 1)
    }

    func testArrangeGaps() {
        let g = Gaps(outer: 12, inner: 6)
        for n in 1...9 {
            let fs = ArrangeLayout.frames(count: n, in: area, gaps: g)
            expect(fs.count == n)
            let a = area.insetBy(dx: 12, dy: 12)
            expect(fs.map(\.minX).min() == a.minX && fs.map(\.maxX).max() == a.maxX)
            expect(fs.map(\.minY).min() == a.minY && fs.map(\.maxY).max() == a.maxY)
            // No two windows overlap or are closer than inner (horizontally or vertically).
            for i in 0..<n { for j in (i + 1)..<n {
                let x = fs[i].intersection(fs[j].insetBy(dx: -5.9, dy: -5.9))
                expect(x.isNull || x.width <= 0 || x.height <= 0)
            } }
        }
        let two = ArrangeLayout.frames(count: 2, in: area, gaps: g)
        expect(two[1].minX - two[0].maxX == 6)
        expect(ArrangeLayout.frames(count: 4, in: area, gaps: .zero) == ArrangeLayout.frames(count: 4, in: area))
    }

    func testGrowShrinkNudge() {
        let mid = CGRect(x: 400, y: 300, width: 600, height: 400)
        let grown = WindowResize.resized(mid, grow: true, in: area)
        expect(grown.width == 600 + 144 && grown.height == 400 + 87.5.rounded() && grown.midX == mid.midX)
        expect(WindowResize.resized(grown, grow: false, in: area).width == 600)
        // A half-screen window keeps its screen edge when it grows or shrinks.
        let half = CGRect(x: 0, y: area.minY, width: 720, height: area.height)
        let g = WindowResize.resized(half, grow: true, in: area)
        expect(g.minX == 0 && g.width == 720 + 144 && g.minY == area.minY && g.height == area.height)
        let s = WindowResize.resized(half, grow: false, in: area)
        expect(s.minX == 0 && s.width == 720 - 144)
        // Never past the screen, never below the minimum.
        expect(WindowResize.resized(area, grow: true, in: area) == area)
        var tiny = mid
        for _ in 0..<40 { tiny = WindowResize.resized(tiny, grow: false, in: area) }
        expect(tiny.width >= 216 && tiny.height >= 131)
        // Nudge keeps the window reachable.
        expect(WindowResize.nudged(mid, dx: 1, dy: -1, in: area) == mid.offsetBy(dx: 40, dy: -40))
        var far = mid
        for _ in 0..<200 { far = WindowResize.nudged(far, dx: 1, dy: 1, in: area) }
        expect(far.minX == area.maxX - 100 && far.minY == area.maxY - 40 && far.size == mid.size)
        var up = mid
        for _ in 0..<200 { up = WindowResize.nudged(up, dx: -1, dy: -1, in: area) }
        expect(up.maxX == area.minX + 100 && up.minY == area.minY)
    }

    func testSwapAndKeys() {
        func c(_ id: UInt32, _ x: CGFloat, _ y: CGFloat) -> FocusCandidate {
            FocusCandidate(id: id, pid: 1, frame: CGRect(x: x, y: y, width: 500, height: 400), isMinimized: false, appHidden: false)
        }
        let me = c(1, 0, 0), right = c(2, 600, 0), below = c(3, 0, 500)
        let p = WindowSwap.plan(.east, focused: me, candidates: [me, right, below])
        expect(p?.neighbour == 2 && p?.focusedFrame == right.frame && p?.neighbourFrame == me.frame)
        expect(WindowSwap.plan(.south, focused: me, candidates: [me, right, below])?.neighbour == 3)
        expect(WindowSwap.plan(.west, focused: me, candidates: [me, right, below]) == nil)       // beep
        expect(Action.swapEast.swapDirection == .east && Action.swapEast.defaultShortcut == "ctrl+alt+shift+;")
        expect(Action.windowGrow.defaultShortcut == "ctrl+alt+=" && Action.windowShrink.defaultShortcut == "ctrl+alt+-")
        expect(Action.nudgeLeft.defaultShortcut.isEmpty && Action.nudgeUp.nudgeDirection! == (0, -1))
        expect(!Action.windowGrow.isWorkspaceAction && !Action.swapWest.isFocusAction && Action.swapWest.isSwapAction)
        expect(AppConfiguration().validate().isEmpty)
    }

    func testDragSnapZones() {
        let a = (id: UInt32(1), frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let b = (id: UInt32(2), frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
        let ds = [a, b]
        func z(_ x: CGFloat, _ y: CGFloat) -> DragSnap.Zone? { DragSnap.zone(at: CGPoint(x: x, y: y), displays: ds) }
        expect(z(0, 450) == .init(displayID: 1, kind: .left))
        expect(z(2, 450) == .init(displayID: 1, kind: .left))
        expect(z(700, 0) == .init(displayID: 1, kind: .top))
        expect(z(0, 0) == .init(displayID: 1, kind: .topLeft) && z(30, 0) == .init(displayID: 1, kind: .topLeft))
        expect(z(0, 899) == .init(displayID: 1, kind: .bottomLeft))
        expect(z(3359, 540) == .init(displayID: 2, kind: .right))
        expect(z(3359, 0) == .init(displayID: 2, kind: .topRight) && z(3300, 1079) == .init(displayID: 2, kind: .bottomRight))
        expect(z(1439, 450) == nil && z(1440, 450) == nil)             // the shared edge is crossing, not snapping
        expect(z(1439, 0) == .init(displayID: 1, kind: .top))          // but the top edge still counts
        expect(z(700, 899) == nil && z(700, 450) == nil)               // bottom edge alone (Dock), middle
        expect(z(5000, 5) == nil)
        expect(DragSnap.unit(for: .top) == UnitRect(0, 0, 1, 1) && DragSnap.unit(for: .right) == UnitRect(0.5, 0, 0.5, 1))
        // Moving vs resizing vs unchanged.
        let f = CGRect(x: 100, y: 100, width: 600, height: 400)
        expect(DragSnap.isMove(from: f, to: f.offsetBy(dx: 40, dy: 0)))
        expect(!DragSnap.isMove(from: f, to: f) && !DragSnap.isMove(from: f, to: CGRect(x: 100, y: 100, width: 700, height: 400)))
        expect(!DragSnap.isMove(from: f, to: CGRect(x: 60, y: 100, width: 640, height: 400)))   // left-edge resize
    }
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
        s.hidden["2"] = parked(5, "L"); s.hidden["3"] = parked(1, "L", asleep: true); s.hidden["4"] = parked(0, "L")   // scratchpad
        s.hidden["6"] = parked(2, "R")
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
        expect(s.activeWorkspace("R") == 4 && s.previousWorkspace("R") == 1 && s.hidden["6"] == before.hidden["6"])
        expect(s.hidden.keys.sorted() == ["6"] && s.active["L"] == nil && s.previous?["L"] == nil)
        let snap = s.snapshots?["L"]
        expect(snap?.active == 3 && snap?.previous == 2 && snap?.entries.keys.sorted() == ["1", "2", "4"])
        expect(snap?.entries["1"]?.ws == 3 && snap?.entries["4"]?.isScratchpad == true)
    }

    func testReplugRestoresWorkspacesAndWindows() throws {
        var (s, c) = setup()
        s.unplug(["L"], shown: c, exists: { _ in true })
        // Meanwhile window 2 was sent to a workspace of R by the user (parked there), window 8 is new.
        s.hidden["2"] = parked(7, "R")
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))      // survives a restart
        expect(back == s)
        let plan = s.replug("L", exists: { $0 != 4 || true })!
        expect(plan.show.map(\.id) == [1, 7])                         // visible before: shown again
        expect(plan.park.map(\.id) == [4])                           // scratchpad: parked again, still ws 0
        expect(s.hidden["4"]?.isScratchpad == true && s.hidden["4"]?.scr == "L" && s.hidden["4"]?.px == nil)
        expect(s.hidden["2"]?.scr == "R" && s.hidden["2"]?.ws == 7)  // the user's move is left alone
        expect(s.activeWorkspace("L") == 3 && s.previousWorkspace("L") == 2 && s.snapshots == nil)
        expect(s.activeWorkspace("R") == 4)
        expect(s.replug("L", exists: { _ in true }) == nil)          // used up
    }

    func testReplugDropsClosedWindows() {
        var (s, c) = setup()
        s.unplug(["L"], shown: c, exists: { _ in true })
        let plan = s.replug("L", exists: { $0 == 1 })!
        expect(plan.show.map(\.id) == [1] && plan.park.isEmpty && s.hidden["2"] == nil && s.hidden["4"] == nil)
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
        expect(s.hidden.count == n && s.hidden.values.allSatisfy { $0.px == nil && $0.py == nil } && s.hidden["2"]?.relativeFrame == parked(5, "L").relativeFrame)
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
        l.hidden["9"] = parked(4, "GONE")
        let taken = l.takeOnMissingDisplays(connected: ["R"])
        expect(taken.map(\.id) == [9] && l.snapshots?["GONE"]?.active == 2 && l.snapshots?["GONE"]?.entries["9"]?.ws == 4)
        let plan = l.replug("GONE", exists: { _ in true })!
        expect(plan.park.map(\.id) == [9] && l.hidden["9"]?.scr == "GONE" && l.activeWorkspace("GONE") == 2)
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

struct CommandLineAndSettingsTests {
    func testInvocationDetection() {
        let f = CommandProtocol.isCommandInvocation
        expect(f(["workspace.3"], "Monarch") && f(["list"], "monarch") && f(["--help"], "Monarch") && f(["help"], "Monarch"))
        // The app's own flags and macOS launch arguments are not commands.
        for a in ["--login-status", "--check-config", "--render-overview-demo", "--register-login", "--unregister-login", "-psn_0_12345", "-NSDocumentRevisionsDebugMode"] {
            expect(!f([a], "Monarch"))
        }
        expect(!f([], "Monarch") && f([], "monarch"))              // bare launch starts the app; bare `monarch` prints help
    }

    func testParseAndReply() {
        expect(CommandProtocol.parse("workspace.3 \n") == .success(.action(.workspace3)))
        expect(CommandProtocol.parse("scratchpad.toggle") == .success(.action(.scratchpadToggle)))
        // The switcher needs ⌘ held: refused from a terminal, and not listed.
        if case .success = CommandProtocol.parse("switcher.next") { expect(false) }
        expect(!CommandProtocol.listText().contains("switcher."))
        expect(CommandProtocol.parse("list") == .success(.list) && CommandProtocol.parse("status") == .success(.status))
        expect(CommandProtocol.parse("reload") == .success(.reload) && CommandProtocol.parse("ping") == .success(.ping))
        for bad in ["", "   ", "nope.action", "snap.left snap.right", String(repeating: "a", count: 300)] {
            if case .success = CommandProtocol.parse(bad) { expect(false) }
        }
        expect(CommandProtocol.request(for: ["snap.left"]) == .success("snap.left"))
        for args in [[], ["snap.left", "snap.right"], ["bogus"]] {
            if case .success = CommandProtocol.request(for: args) { expect(false) }
        }
        let ok = CommandProtocol.interpret(reply: CommandProtocol.ok("a\nb"))
        expect(ok.code == 0 && ok.text == "a\nb")
        let none = CommandProtocol.interpret(reply: CommandProtocol.ok())
        expect(none.code == 0 && none.text.isEmpty)
        let err = CommandProtocol.interpret(reply: CommandProtocol.fail("unknown action"))
        expect(err.code == 1 && err.text == "unknown action")
        expect(CommandProtocol.interpret(reply: "garbage").code == 1)
        // Every action name round-trips through `list` and `parse`.
        let names = CommandProtocol.listText().split(separator: "\n").map(String.init)
        expect(names.count == Action.allCases.filter { !$0.isSwitcherAction }.count && names.allSatisfy { CommandProtocol.parse($0) == .success(.action(Action(rawValue: $0)!)) })
        expect(CommandProtocol.helpText.contains("Exit codes: 0 done, 1 unknown action or error, 2 Monarch isn't running."))
    }

    func testStatusJSON() throws {
        var s = WorkspaceState()
        s.activate(3, on: "A")
        s.hidden["7"] = ParkedWindow(ws: 5, scr: "A", x: 0, y: 0, w: 1, h: 1, z: 1)
        s.scratchpad = 9
        let r = CommandProtocol.status(displays: [("Built-in", "A"), ("LG", "B")], state: s, names: [3: "web"], workspacesActive: true)
        expect(r.displays[0].active == 3 && r.displays[0].activeName == "web" && r.displays[0].previous == 1 && r.displays[0].occupied == [3, 5])
        expect(r.displays[1].active == 1 && r.displays[1].activeName == nil && r.displays[1].occupied == [1])
        expect(r.scratchpad.set && !r.scratchpad.hidden)
        let back = try JSONDecoder().decode(CommandProtocol.StatusReport.self, from: Data(r.json().utf8))
        expect(back == r)
    }

    func testSwitcherRemoval() {
        func after(_ index: Int, _ count: Int, _ gone: Set<Int>) -> Int? {
            SwitcherLogic.indexAfterRemoving(index: index, count: count, removed: { gone.contains($0) })
        }
        expect(after(2, 5, [2]) == 2)            // the next entry slides into the slot
        expect(after(4, 5, [4]) == 3)            // last one removed: the new last
        expect(after(0, 3, [0]) == 0)
        expect(after(3, 6, [1, 4]) == 2)         // a window and another of the same app before and after: neighbour
        expect(after(0, 2, [0, 1]) == nil)       // nothing left: close the panel
    }

    func testPatchWithValues() throws {
        let file = Data(#"{"axTimeout":0.5,"gaps":{"outer":3,"future":true},"bindings":{"snap.left":"ctrl+alt+left"}}"#.utf8)
        let out = ConfigFile.patch(file, exists: true, values: ["gaps": ["inner": 12], "followOnSend": true, "terminalApp": "com.apple.Terminal"])!
        let o = try ConfigFile.object(from: out)
        let g = o["gaps"] as! [String: Any]
        expect(g["inner"] as? Int == 12 && g["outer"] as? Int == 3 && g["future"] as? Bool == true)   // merged, unknown kept
        expect(o["followOnSend"] as? Bool == true && o["terminalApp"] as? String == "com.apple.Terminal" && o["axTimeout"] as? Double == 0.5)
        expect((o["bindings"] as? [String: String])?["snap.left"] == "ctrl+alt+left")
        // Never writes over a file that isn't JSON, or with values JSON can't hold.
        expect(ConfigFile.patch(Data("{ nope".utf8), exists: true, values: ["followOnSend": true]) == nil)
        expect(ConfigFile.patch(nil, exists: true, values: ["followOnSend": true]) == nil)
        expect(ConfigFile.patch(file, exists: true, values: ["x": Date()]) == nil)
        // The Bool form still works, and a missing file starts from the defaults.
        expect(ConfigFile.patch(file, exists: true, changes: ["sameAppHover": true]) != nil)
        let fresh = try ConfigFile.object(from: ConfigFile.patch(nil, exists: false, values: ["dragToSnap": true])!)
        expect(fresh["dragToSnap"] as? Bool == true && fresh["bindings"] != nil)
        // The written file still decodes to the settings made.
        let c = try configFrom(out)
        expect(c.followOnSend && c.gaps == Gaps(outer: 3, inner: 12) && c.terminalApp == "com.apple.Terminal")
    }
}
