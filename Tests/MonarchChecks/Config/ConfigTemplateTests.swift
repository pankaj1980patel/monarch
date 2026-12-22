import CoreGraphics
import Foundation
import MonarchCore

/// config.jsonc: the documented template and JSON5 reading.
struct ConfigTemplateTests {
    func testErrorsNameTheLine() {
        // JSONC errors name the line, and reach the menu with it.
        guard case let .invalid(j) = ConfigFile.interpret(exists: true, data: Data("// hi\n{\n  \"keyGrid\": left\n}".utf8)) else { expect(false); return }
        expect(j.contains("line 3"))
        // NaN / Infinity (JSON5 reads them) are refused, not a crash when re-encoded.
        for bad in [#"{"axTimeout": NaN}"#, #"{"gaps": {"outer": Infinity}}"#] {
            guard case .invalid = ConfigFile.interpret(exists: true, data: Data(bad.utf8)) else { expect(false); return }
        }
        expect(ConfigFile.patch(Data(#"{"axTimeout": NaN}"#.utf8), exists: true, values: ["snappingEnabled": false]) == nil)
        // Anything but one { … } object is refused.
        guard case .invalid = ConfigFile.interpret(exists: true, data: Data("keyGrid = left".utf8)) else { expect(false); return }
    }

    func testTemplateDocumentsEverythingAndRoundTrips() throws {
        var c = AppConfiguration()
        c.keyGrid = .both; c.fullScreen = .fill; c.followOnSend = true; c.gaps = Gaps(outer: 8, inner: 4)
        c.workspaceNames = ["1": "Mail", "10": "Music"]
        c.appShortcuts = ["hyper+s": "com.apple.Safari"]
        c.appRules = [AppRule(app: "com.tinyspeck.slackmacgap", workspace: 3, display: "external")]
        var g = GestureConfig(); g.thumbArea = .both; c.gestures = g
        c.bindings["snap.left"] = "alt+a"
        let data = ConfigFile.fileData(c)!
        let text = String(decoding: data, as: UTF8.self)
        let back = try configFrom(data)
        expect(back.keyGrid == .both && back.fullScreen == .fill && back.followOnSend && back.gaps == c.gaps)
        expect(back.workspaceNames == c.workspaceNames && back.appShortcuts == c.appShortcuts && back.appRules == c.appRules)
        expect(back.gestures == c.gestures && back.resolvedBindings().bindings.first { $0.0 == .snapLeft }?.1 == Shortcut("alt+a"))
        expect(back.validate().isEmpty)
        // Every setting is in the file: in use as a line, the rest commented with its default.
        for k in ["snappingEnabled", "crossScreenFocus", "sameAppHover", "dragToSnap", "minimizedOpen", "terminalApp",
                  "scratchpadApp", "axTimeout"] {
            expect(text.contains("  // \"\(k)\": "))
        }
        expect(text.contains("\n  \"keyGrid\": \"both\",") && text.contains("\n  \"fullScreen\": \"fill\",") && text.contains("\"fill\" = Monarch fills"))
        // Every action is listed; the one set is active, the rest commented with the default key.
        for a in Action.allCases { expect(text.contains("\"\(a.rawValue)\": ")) }
        expect(text.contains("    \"snap.left\": \"alt+a\"") && text.contains("    // \"snap.right\": \"alt+;\","))
        // Commas only between active entries: no comma right before a closing brace.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, l) in lines.enumerated() where l.trimmingCharacters(in: .whitespaces).hasPrefix("}") || l.trimmingCharacters(in: .whitespaces).hasPrefix("]") {
            let prev = lines[..<i].last { let t = $0.trimmingCharacters(in: .whitespaces); return !t.isEmpty && !t.hasPrefix("//") }
            let code = prev.map { String($0.split(separator: "/", maxSplits: 1).first ?? "") } ?? ""
            expect(!(prev ?? "").contains("//") ? !(prev ?? "").hasSuffix(",") : !code.trimmingCharacters(in: .whitespaces).hasSuffix(","))
        }
        expect(text.hasPrefix("// Monarch settings"))
        expect(text.contains("\"thumbCorner\": 0.15") && !text.contains("99999"))    // shortest number form
        // The defaults file decodes to the defaults.
        let defaults = try configFrom(ConfigFile.fileData(AppConfiguration())!)
        expect(defaults == AppConfiguration())
    }

    func testCommentedDefaultsFollowTheKeyGrid() throws {
        let left = try configFrom(Data(#"{"keyGrid": "left"}"#.utf8))
        let text = String(decoding: ConfigFile.fileData(left)!, as: UTF8.self)
        expect(text.contains("// \"snap.left\": \"alt+a\"") && !text.contains("// \"snap.left\": \"alt+k\""))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ConfigTemplateTests: Suite {
    static var tests: [Test<ConfigTemplateTests>] { [
        ("testErrorsNameTheLine", ConfigTemplateTests.testErrorsNameTheLine),
        ("testTemplateDocumentsEverythingAndRoundTrips", ConfigTemplateTests.testTemplateDocumentsEverythingAndRoundTrips),
        ("testCommentedDefaultsFollowTheKeyGrid", ConfigTemplateTests.testCommentedDefaultsFollowTheKeyGrid),
    ] }
}
