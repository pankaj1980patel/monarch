import CoreGraphics
import Foundation
import MonarchCore

/// Monarch's writes edit config.jsonc in place: only the changed entry moves.
struct JSONCEditTests {
    private func patched(_ text: String, _ values: [String: Any]) -> String? {
        ConfigFile.patch(Data(text.utf8), exists: true, values: values).map { String(decoding: $0, as: UTF8.self) }
    }

    func testOnlyTheChangedEntryMoves() {
        let file = """
        // my own note at the top
        {
          "snappingEnabled": true,   // keep this comment
          /* block comment */
          "workspaceNames": ["not", "an", "object"],
          "appRules": { "weird": 1 },
          "gestures": "off",
          "appShortcuts": [1, 2],
          "mySetting": 42
        }
        """
        guard let out = patched(file, ["snappingEnabled": false]) else { expect(false); return }
        expect(out == file.replacingOccurrences(of: "\"snappingEnabled\": true", with: "\"snappingEnabled\": false"))
    }

    func testCommentedDefaultIsSwitchedOn() throws {
        let file = """
        {
          "snappingEnabled": true

          // Hovering moves focus. true | false
          // "sameAppHover": false,

          // "dragToSnap": false,
        }
        """
        guard let out = patched(file, ["sameAppHover": true]) else { expect(false); return }
        expect(out.contains("\n  \"sameAppHover\": true\n") && !out.contains("// \"sameAppHover\""))
        expect(out.contains("\"snappingEnabled\": true,"))                       // the entry before got its comma
        expect(out.contains("// Hovering moves focus. true | false") && out.contains("// \"dragToSnap\": false,"))
        let o = try ConfigFile.object(from: Data(out.utf8))
        expect(o["sameAppHover"] as? Bool == true && o["snappingEnabled"] as? Bool == true)
    }

    func testBindingsEditedOneLineAtATime() throws {
        let file = """
        {
          "bindings": {
            // Snap
            // "snap.left": "alt+k",                          // left half
            "snap.right": "alt+x",                            // my key
            // "snap.top": "alt+o",                           // top half
          }
        }
        """
        guard let set = patched(file, ["bindings": ["snap.left": "ctrl+alt+left"]]) else { expect(false); return }
        expect(set.contains("    \"snap.left\": \"ctrl+alt+left\",                          // left half"))
        expect(set.contains("// Snap") && set.contains("// \"snap.top\": \"alt+o\","))
        guard let reset = patched(set, ["bindings": ["snap.right": NSNull()]]) else { expect(false); return }
        expect(!reset.contains("snap.right") && !reset.contains("my key"))       // the line and its note are gone
        let b = try ConfigFile.object(from: Data(reset.utf8))["bindings"] as? [String: String]
        expect(b == ["snap.left": "ctrl+alt+left"])
    }

    func testMissingKeyGoesAtTheEnd() throws {
        guard let out = patched("{\n  \"a\": 1\n}", ["gaps": ["outer": 8]]) else { expect(false); return }
        expect(out == "{\n  \"a\": 1,\n  \"gaps\": { \"outer\": 8 }\n}")
        guard let empty = patched("{}", ["snappingEnabled": false]) else { expect(false); return }
        let e = try ConfigFile.object(from: Data(empty.utf8))
        expect(e["snappingEnabled"] as? Bool == false)
    }

    func testWholeTemplateEditsInPlace() throws {
        // Monarch's own file: every write keeps the rest of it line for line.
        let file = String(decoding: ConfigFile.fileData(AppConfiguration())!, as: UTF8.self)
        guard let out = patched(file, ["crossScreenFocus": false, "gaps": ["outer": 12]]) else { expect(false); return }
        let lines = Set(out.split(separator: "\n")), before = Set(file.split(separator: "\n"))
        expect(lines.subtracting(before).count <= 2 && before.subtracting(lines).count <= 2)
        let c = try configFrom(Data(out.utf8))
        expect(!c.crossScreenFocus && c.gaps.outer == 12)
        // The gestures backfill switches on the commented default.
        let noGestures = String(decoding: ConfigFile.patch(Data(file.utf8), exists: true, values: ["gestures": NSNull()])!, as: UTF8.self)
        guard let g = patched(noGestures, ["gestures": ["enabled": true, "trigger": "lift"]]) else { expect(false); return }
        let gc = try configFrom(Data(g.utf8))
        expect(gc.gestures?.trigger == .lift)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension JSONCEditTests: Suite {
    static var tests: [Test<JSONCEditTests>] { [
        ("testOnlyTheChangedEntryMoves", JSONCEditTests.testOnlyTheChangedEntryMoves),
        ("testCommentedDefaultIsSwitchedOn", JSONCEditTests.testCommentedDefaultIsSwitchedOn),
        ("testBindingsEditedOneLineAtATime", JSONCEditTests.testBindingsEditedOneLineAtATime),
        ("testMissingKeyGoesAtTheEnd", JSONCEditTests.testMissingKeyGoesAtTheEnd),
        ("testWholeTemplateEditsInPlace", JSONCEditTests.testWholeTemplateEditsInPlace),
    ] }
}
