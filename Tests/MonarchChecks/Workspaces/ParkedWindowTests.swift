import CoreGraphics
import Foundation
import MonarchCore

struct ParkedNudgeTests {
    let e = ParkedWindow(ws: 8, scr: "D1", x: 0, y: 0, w: 1280, h: 800, z: 1, px: 1279, py: 759)
    let display = Display(id: 1, name: "Built-in", isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                          visibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 775), uuid: "D1")

    func testMacOSNudgingAParkedWindowKeepsItParked() {
        // Parked at y 759, then macOS moved it to 768 (still off screen). This used to read as
        // "moved back by hand" and the window lost its workspace.
        let nudged = CGRect(x: 1279, y: 768, width: 1280, height: 800)
        expect(Parking.update(for: nudged, entry: e, offScreen: true) == .relearn(CGPoint(x: 1279, y: 768)))
        expect(Parking.update(for: CGRect(x: 1280, y: 760, width: 1280, height: 800), entry: e, offScreen: true) == .keep)
    }

    func testBroughtBackOnScreenIsUnparked() {
        expect(Parking.update(for: CGRect(x: 100, y: 100, width: 800, height: 600), entry: e, offScreen: false) == .unparked)
    }

    func testUnreadSpotIsLearnedWhileOffScreen() {
        let unread = ParkedWindow(ws: 8, scr: "D1", x: 0, y: 0, w: 1280, h: 800, z: 1)
        expect(Parking.update(for: CGRect(x: 1279, y: 768, width: 1280, height: 800), entry: unread, offScreen: true)
               == .relearn(CGPoint(x: 1279, y: 768)))
        expect(Parking.update(for: CGRect(x: 0, y: 25, width: 1280, height: 775), entry: unread, offScreen: false) == .unparked)
    }

    func testStrandedWindowIsRecognised() {
        let off = CGRect(x: 1279, y: 768, width: 1280, height: 800)
        expect(WorkspaceSwitch.isStranded(parked: false, moving: false, minimized: false, frame: off, displays: [display]))
        // Parked, being moved, minimized, or on screen: not stranded.
        expect(!WorkspaceSwitch.isStranded(parked: true, moving: false, minimized: false, frame: off, displays: [display]))
        expect(!WorkspaceSwitch.isStranded(parked: false, moving: true, minimized: false, frame: off, displays: [display]))
        expect(!WorkspaceSwitch.isStranded(parked: false, moving: false, minimized: true, frame: off, displays: [display]))
        expect(!WorkspaceSwitch.isStranded(parked: false, moving: false, minimized: false,
                                           frame: CGRect(x: 100, y: 100, width: 600, height: 400), displays: [display]))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ParkedNudgeTests: Suite {
    static var tests: [Test<ParkedNudgeTests>] { [
        ("testMacOSNudgingAParkedWindowKeepsItParked", ParkedNudgeTests.testMacOSNudgingAParkedWindowKeepsItParked),
        ("testBroughtBackOnScreenIsUnparked", ParkedNudgeTests.testBroughtBackOnScreenIsUnparked),
        ("testUnreadSpotIsLearnedWhileOffScreen", ParkedNudgeTests.testUnreadSpotIsLearnedWhileOffScreen),
        ("testStrandedWindowIsRecognised", ParkedNudgeTests.testStrandedWindowIsRecognised),
    ] }
}

struct ParkedOrphanTests {
    let d = Display(id: 1, name: "Built-in", isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                    visibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 775), uuid: "D1")

    func testRealParkedFramesAreRecognised() {
        // Frames macOS actually left parked windows at today.
        expect(Parking.looksParked(CGRect(x: 1279, y: 759, width: 1280, height: 800), displays: [d]))
        expect(Parking.looksParked(CGRect(x: 1279, y: 768, width: 853, height: 800), displays: [d]))
        expect(Parking.looksParked(CGRect(x: -599, y: 799, width: 600, height: 400), displays: [d]))   // left spot
    }

    func testOtherOffScreenWindowsAreLeftAlone() {
        // An app's own off-screen window (not where Monarch parks) must not pop up at launch.
        expect(!Parking.looksParked(CGRect(x: -10_000, y: -10_000, width: 400, height: 300), displays: [d]))
        expect(!Parking.looksParked(CGRect(x: 100, y: 100, width: 800, height: 600), displays: [d]))
    }

    func testClosedWindowLeavesNothingInFlight() {
        var m = MovesInFlight()
        m.parkStarted(4); m.parkStarted(4); m.restoreStarted(4, to: .zero, seq: 1)
        m.forget(4)
        expect(!m.isParking(4) && m.restoreTarget(4) == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ParkedOrphanTests: Suite {
    static var tests: [Test<ParkedOrphanTests>] { [
        ("testRealParkedFramesAreRecognised", ParkedOrphanTests.testRealParkedFramesAreRecognised),
        ("testOtherOffScreenWindowsAreLeftAlone", ParkedOrphanTests.testOtherOffScreenWindowsAreLeftAlone),
        ("testClosedWindowLeavesNothingInFlight", ParkedOrphanTests.testClosedWindowLeavesNothingInFlight),
    ] }
}
