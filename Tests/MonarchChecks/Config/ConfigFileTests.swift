import CoreGraphics
import Foundation
import MonarchCore

struct ConfigFileTests {
    func testMissingFileIsFirstRun() {
        let o = ConfigFile.interpret(exists: false, data: nil)
        expect(ConfigFile.mayWrite(after: o) && ConfigFile.resolve(o).error == nil)
    }

    func testBrokenFileIsNeverOverwritten() {
        // A typo mid-edit: invalid JSON. Defaults in memory, the file left alone.
        let o = ConfigFile.interpret(exists: true, data: Data(#"{"snappingEnabled": tru"#.utf8))
        expect(!ConfigFile.mayWrite(after: o))
        let (c, err) = ConfigFile.resolve(o)
        expect(err != nil && c.gestures == nil)       // gestures nil used to look like a first run → save
    }

    func testUnreadableFileIsNeverOverwritten() {
        let o = ConfigFile.interpret(exists: true, data: nil)          // exists, but reading failed
        expect(!ConfigFile.mayWrite(after: o) && ConfigFile.resolve(o).error != nil)
    }

    func testGoodFileLoads() {
        let o = ConfigFile.interpret(exists: true, data: Data(#"{"sameAppHover": true}"#.utf8))
        expect(ConfigFile.mayWrite(after: o))
        let (c, err) = ConfigFile.resolve(o)
        expect(err == nil && c.sameAppHover)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ConfigFileTests: Suite {
    static var tests: [Test<ConfigFileTests>] { [
        ("testMissingFileIsFirstRun", ConfigFileTests.testMissingFileIsFirstRun),
        ("testBrokenFileIsNeverOverwritten", ConfigFileTests.testBrokenFileIsNeverOverwritten),
        ("testUnreadableFileIsNeverOverwritten", ConfigFileTests.testUnreadableFileIsNeverOverwritten),
        ("testGoodFileLoads", ConfigFileTests.testGoodFileLoads),
    ] }
}

/// The menu's snapping toggle and ⌃⌥ M / ⌃⌥ H must not write Monarch's copy over config.json.
struct ConfigPatchTests {
    func json(_ d: Data?) -> [String: Any]? { d.flatMap { try? ConfigFile.object(from: $0) } }

    func testKeepsEditsNotYetReloaded() {
        // The user changed axTimeout and a binding but hasn't pressed ⌃⌥⇧ R; then toggles ⌃⌥ H.
        let file = Data(#"{"axTimeout": 1.5, "bindings": {"snap.left": "ctrl+alt+j"}, "sameAppHover": false}"#.utf8)
        let out = json(ConfigFile.patch(file, exists: true, values: ["sameAppHover": true]))
        expect(out?["sameAppHover"] as? Bool == true)
        expect(out?["axTimeout"] as? Double == 1.5)
        expect((out?["bindings"] as? [String: String])?["snap.left"] == "ctrl+alt+j")
        // Nothing of Monarch's copy added (empty tables are the file's frame).
        let frame: Set<String> = ["workspaceNames", "appShortcuts"]
        expect(Set(out?.keys.map { $0 } ?? []).subtracting(frame) == ["sameAppHover", "axTimeout", "bindings"])
        expect((out?["bindings"] as? [String: String])?.count == 1)
    }

    func testBrokenFileIsNeverWritten() {
        expect(ConfigFile.patch(Data(#"{"axTimeout": 0.3,, }"#.utf8), exists: true, values: ["snappingEnabled": false]) == nil)
        expect(ConfigFile.patch(nil, exists: true, values: ["snappingEnabled": false]) == nil)     // unreadable
        expect(ConfigFile.patch(Data("[1, 2]".utf8), exists: true, values: ["snappingEnabled": false]) == nil)
    }

    func testNoFileWritesDefaultsWithTheChange() throws {
        let out = try configFrom(ConfigFile.patch(nil, exists: false, values: ["snappingEnabled": false])!)
        var want = AppConfiguration(); want.snappingEnabled = false
        expect(out == want)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ConfigPatchTests: Suite {
    static var tests: [Test<ConfigPatchTests>] { [
        ("testKeepsEditsNotYetReloaded", ConfigPatchTests.testKeepsEditsNotYetReloaded),
        ("testBrokenFileIsNeverWritten", ConfigPatchTests.testBrokenFileIsNeverWritten),
        ("testNoFileWritesDefaultsWithTheChange", ConfigPatchTests.testNoFileWritesDefaultsWithTheChange),
    ] }
}
