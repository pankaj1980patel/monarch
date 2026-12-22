import CoreGraphics
import Foundation
import MonarchCore

/// Window ids restart at boot: entries from an earlier boot must not match new windows.
struct BootSessionTests {
    func state(boot: String?) -> WorkspaceState {
        var s = WorkspaceState()
        s.boot = boot
        s.hidden[101] = ParkedWindow(ws: 3, scr: "ext", x: 0, y: 0, w: 100, h: 100, z: 1)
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

// Every test must be listed here — a method missing from this list never runs.
extension BootSessionTests: Suite {
    static var tests: [Test<BootSessionTests>] { [
        ("testEntriesFromAnEarlierBootAreDropped", BootSessionTests.testEntriesFromAnEarlierBootAreDropped),
        ("testSameBootKeepsEverything", BootSessionTests.testSameBootKeepsEverything),
        ("testFilesWithoutABootAreKeptAndStamped", BootSessionTests.testFilesWithoutABootAreKeptAndStamped),
    ] }
}

/// A rebuild restarts Monarch with SIGHUP, so windows on hidden workspaces stay parked; a real
/// quit (SIGTERM, the menu) brings them back.
struct QuitRestoreTests {
    func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testBuildScriptRestartsWithSIGUSR1AndWaits() throws {
        // SIGHUP is what a closing terminal sends: it must stay a normal quit.
        let script = try source("scripts/build-app.sh")
        // Monarch is quit with SIGUSR1 (Monarch Shot and Monarch Displays with SIGTERM: they
        // have no parked windows to keep), and the script waits until the old copy has exited.
        let kills = script.split(separator: "\n").filter { $0.contains("pkill") && $0.contains("$PRODUCT") }
        expect(kills.count == 1 && kills[0].contains("pkill -$signal"))
        expect(script.contains("signal=TERM; [[ \"$APP\" == monarch ]] && signal=USR1"))
        expect(script.contains("pgrep -x \"$PRODUCT\" >/dev/null || break"))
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

// Every test must be listed here — a method missing from this list never runs.
extension QuitRestoreTests: Suite {
    static var tests: [Test<QuitRestoreTests>] { [
        ("testBuildScriptRestartsWithSIGUSR1AndWaits", QuitRestoreTests.testBuildScriptRestartsWithSIGUSR1AndWaits),
        ("testHandoverIdentifiesTheNewCopyByPid", QuitRestoreTests.testHandoverIdentifiesTheNewCopyByPid),
        ("testLaunchAtLoginSurvivesAQuitMidRepair", QuitRestoreTests.testLaunchAtLoginSurvivesAQuitMidRepair),
        ("testQuitBringsParkedWindowsBack", QuitRestoreTests.testQuitBringsParkedWindowsBack),
    ] }
}

struct MinimizedOriginTests {
    func decode(_ json: String) -> AppConfiguration { try! JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8)) }

    func testSettingDefaultsToCurrent() {
        expect(AppConfiguration().minimizedOpen == .current)
        expect(decode("{}").minimizedOpen == .current)
        expect(decode(#"{"minimizedOpen": "origin"}"#).minimizedOpen == .origin)
        expect(decode(#"{"minimizedOpen": "elsewhere"}"#).minimizedOpen == .current)   // unknown: default, file still loads
    }

    func testRecordedOnceForgottenWhenBack() {
        var s = WorkspaceState()
        expect(s.minimizedOrigin(7) == nil)
        expect(s.noteMinimized(7, scr: "A", ws: 3))
        expect(!s.noteMinimized(7, scr: "A", ws: 5))                         // the first record stays
        expect(s.minimizedOrigin(7) == MinimizedFrom(scr: "A", ws: 3))
        expect(s.forgetMinimized(7) && s.minimizedFrom == nil && !s.forgetMinimized(7))
    }

    func testAsleepEntryWins() {
        var s = WorkspaceState()
        s.noteMinimized(7, scr: "A", ws: 3)
        s.hidden[7] = ParkedWindow(ws: 4, scr: "B", x: 0, y: 0, w: 10, h: 10, z: 1, asleep: true)
        expect(s.minimizedOrigin(7) == MinimizedFrom(scr: "B", ws: 4))
    }

    func testSurvivesSaveDroppedOnNewBoot() {
        var s = WorkspaceState()
        s.adopt(boot: "boot-1")
        s.noteMinimized(7, scr: "A", ws: 3)
        var back = try! JSONDecoder().decode(WorkspaceState.self, from: try! JSONEncoder().encode(s))
        expect(back.minimizedOrigin(7) == MinimizedFrom(scr: "A", ws: 3))
        back.adopt(boot: "boot-1")
        expect(back.minimizedFrom != nil)
        back.adopt(boot: "boot-2")
        expect(back.minimizedFrom == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension MinimizedOriginTests: Suite {
    static var tests: [Test<MinimizedOriginTests>] { [
        ("testSettingDefaultsToCurrent", MinimizedOriginTests.testSettingDefaultsToCurrent),
        ("testRecordedOnceForgottenWhenBack", MinimizedOriginTests.testRecordedOnceForgottenWhenBack),
        ("testAsleepEntryWins", MinimizedOriginTests.testAsleepEntryWins),
        ("testSurvivesSaveDroppedOnNewBoot", MinimizedOriginTests.testSurvivesSaveDroppedOnNewBoot),
    ] }
}
