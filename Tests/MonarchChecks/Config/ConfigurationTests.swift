import CoreGraphics
import Foundation
import MonarchCore

struct ConfigurationTests {
    func partialFileKeepsOtherDefaults() throws {
        let json = #"{"bindings": {"snap.left": "ctrl+cmd+left", "snap.center": ""}}"#
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8))
        let (b, errors) = c.resolvedBindings()
        expect(errors.isEmpty)
        expect(b.first { $0.0 == .snapLeft }?.1 == Shortcut("ctrl+cmd+left"))
        expect(!b.contains { $0.0 == .center })                    // "" disables
        expect(b.count == Action.allCases.count - 28)               // 28 actions have no default (center among them)
        expect(c.axTimeout == 0.25 && c.snappingEnabled)
    }

    func reportsBadEntries() throws {
        let json = #"{"bindings": {"snap.left": "ctrl+zz", "nope": "ctrl+a"}}"#
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8))
        expect(c.resolvedBindings().errors.count == 2)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ConfigurationTests: Suite {
    static var tests: [Test<ConfigurationTests>] { [
        ("partialFileKeepsOtherDefaults", ConfigurationTests.partialFileKeepsOtherDefaults),
        ("reportsBadEntries", ConfigurationTests.reportsBadEntries),
    ] }
}

struct ConfigRegressionTests {
    func decode(_ json: String) throws -> AppConfiguration { try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8)) }

    func testDefaultsAndEmptyFile() throws {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        let d = AppConfiguration()
        soft(d.snappingEnabled && d.axTimeout == 0.25 && d.crossScreenFocus && !d.sameAppHover && d.gestures == nil)
        soft(d.bindings.count == Action.allCases.count)
        soft(d.bindings == AppConfiguration.defaultBindings)
        for a in Action.allCases { soft(d.bindings[a.rawValue] == a.defaultShortcut) }
        let e = try decode("{}")
        soft(e == d)
        let r = d.resolvedBindings()
        let bound = Action.allCases.filter { !$0.defaultShortcut.isEmpty }
        soft(r.errors.isEmpty && r.bindings.count == bound.count)
        soft(r.bindings.map(\.0) == bound)                              // in declaration order
        expect(ok)
    }

    func testScalarsDecode() throws {
        let c = try decode(#"{"snappingEnabled":false,"axTimeout":1.5,"crossScreenFocus":false,"sameAppHover":true}"#)
        expect(!c.snappingEnabled && c.axTimeout == 1.5 && !c.crossScreenFocus && c.sameAppHover)
        expect(c.bindings == AppConfiguration.defaultBindings)
    }

    func testEmptyStringDisablesAndMissingFallsBack() throws {
        let c = try decode(#"{"bindings":{"snap.left":"","snap.right":"ctrl+cmd+right"}}"#)
        let r = c.resolvedBindings()
        expect(r.errors.isEmpty)
        expect(!r.bindings.contains { $0.0 == .snapLeft })
        expect(r.bindings.first { $0.0 == .snapRight }?.1 == Shortcut("ctrl+cmd+right"))
        expect(r.bindings.count == Action.allCases.count - 29)           // and 28 actions have no default
        // An action whose key was removed from the dictionary falls back to its default.
        var m = AppConfiguration()
        m.bindings.removeValue(forKey: "snap.left")
        let mr = m.resolvedBindings()
        expect(mr.errors.isEmpty && mr.bindings.first { $0.0 == .snapLeft }?.1 == Shortcut(Action.snapLeft.defaultShortcut))
        // Disabling everything yields no bindings and no errors.
        var none = AppConfiguration()
        for k in none.bindings.keys { none.bindings[k] = "" }
        expect(none.resolvedBindings().bindings.isEmpty && none.resolvedBindings().errors.isEmpty)
    }

    func testErrorReporting() throws {
        let c = try decode(#"{"bindings":{"snap.left":"ctrl+nokey","bogus.action":"ctrl+a","snap.top":"ctrl+a+b"}}"#)
        let r = c.resolvedBindings()
        expect(r.errors.contains(#"snap.left: "ctrl+nokey""#))
        expect(r.errors.contains(#"snap.top: "ctrl+a+b""#))
        expect(r.errors.contains(#"unknown action "bogus.action""#))
        expect(r.errors.count == 3)
        // Bad entries are skipped, the rest still resolve.
        expect(!r.bindings.contains { $0.0 == .snapLeft || $0.0 == .snapTop })
        expect(r.bindings.count == Action.allCases.count - 30)           // and 28 actions have no default
    }

    func testGesturesDecoding() throws {
        let none = try decode("{}"); expect(none.gestures == nil)
        let empty = try decode(#"{"gestures":{}}"#)
        expect(empty.gestures == GestureConfig())
        let p = try decode(#"{"gestures":{"ratio":2,"trigger":"lift"}}"#)
        expect(p.gestures?.ratio == 2 && p.gestures?.trigger == .lift)
        expect(p.gestures?.threeFinger == 0.07 && p.gestures?.fourFinger == 0.10 && p.gestures?.enabled == true)
    }

    func testRoundTrip() throws {
        var c = AppConfiguration()
        c.bindings["snap.left"] = "ctrl+cmd+left"
        c.bindings["snap.center"] = ""
        c.sameAppHover = true
        c.axTimeout = 0.5
        var g = GestureConfig(); g.trigger = .lift; g.fourFinger = 0.2
        c.gestures = g
        let back = try JSONDecoder().decode(AppConfiguration.self, from: try JSONEncoder().encode(c))
        expect(back == c)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ConfigRegressionTests: Suite {
    static var tests: [Test<ConfigRegressionTests>] { [
        ("testDefaultsAndEmptyFile", ConfigRegressionTests.testDefaultsAndEmptyFile),
        ("testScalarsDecode", ConfigRegressionTests.testScalarsDecode),
        ("testEmptyStringDisablesAndMissingFallsBack", ConfigRegressionTests.testEmptyStringDisablesAndMissingFallsBack),
        ("testErrorReporting", ConfigRegressionTests.testErrorReporting),
        ("testGesturesDecoding", ConfigRegressionTests.testGesturesDecoding),
        ("testRoundTrip", ConfigRegressionTests.testRoundTrip),
    ] }
}

struct ConfigValidationTests {
    func testDefaultsAreValid() {
        expect(AppConfiguration().validate().isEmpty)
        var c = AppConfiguration(); c.gestures = GestureConfig()
        expect(c.validate().isEmpty)
    }

    func testBadShortcutUnknownActionAndDuplicates() {
        var c = AppConfiguration()
        c.bindings["snap.left"] = "ctrl+alt+nonsense"
        c.bindings["snap.undo"] = "ctrl+alt+delete"                  // removed action
        c.bindings["snap.center"] = "alt+;"                          // same as snap.right
        let p = c.validate()
        expect(p.contains { $0.hasPrefix("snap.left:") })
        expect(p.contains("unknown action \"snap.undo\""))
        expect(p.contains { $0.contains("snap.center and snap.right") })
        expect(p.count == 3)
    }

    func testEmptyBindingDisablesWithoutError() {
        var c = AppConfiguration()
        c.bindings["snap.center"] = ""
        expect(c.validate().isEmpty)
    }

    func testRanges() {
        var c = AppConfiguration()
        c.axTimeout = 0
        var g = GestureConfig(); g.ratio = 0.5; g.threeFinger = 2
        c.gestures = g
        let p = c.validate()
        expect(p.contains { $0.hasPrefix("axTimeout") })
        expect(p.contains { $0.hasPrefix("gestures.ratio") } && p.contains { $0.hasPrefix("gestures.threeFinger") })
        expect(p.count == 3)
    }

    func testDecodedFileWithMistakes() throws {
        let json = #"{"bindings": {"workspace.1": "alt+1", "workspace.2": "alt+1", "bogus": "alt+x"}}"#
        let c = try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8))
        let p = c.validate()
        expect(p.contains("unknown action \"bogus\"") && p.contains { $0.contains("workspace.1 and workspace.2") })
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ConfigValidationTests: Suite {
    static var tests: [Test<ConfigValidationTests>] { [
        ("testDefaultsAreValid", ConfigValidationTests.testDefaultsAreValid),
        ("testBadShortcutUnknownActionAndDuplicates", ConfigValidationTests.testBadShortcutUnknownActionAndDuplicates),
        ("testEmptyBindingDisablesWithoutError", ConfigValidationTests.testEmptyBindingDisablesWithoutError),
        ("testRanges", ConfigValidationTests.testRanges),
        ("testDecodedFileWithMistakes", ConfigValidationTests.testDecodedFileWithMistakes),
    ] }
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

// Every test must be listed here — a method missing from this list never runs.
extension LaunchValidationTests: Suite {
    static var tests: [Test<LaunchValidationTests>] { [
        ("testOutOfRangeValuesFallBackToDefaults", LaunchValidationTests.testOutOfRangeValuesFallBackToDefaults),
    ] }
}
