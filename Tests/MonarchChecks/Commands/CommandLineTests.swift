import CoreGraphics
import Foundation
import MonarchCore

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
        expect(names.count == Action.allCases.filter { !$0.isSwitcherAction && $0 != .screenshotScreen }.count && names.allSatisfy { CommandProtocol.parse($0) == .success(.action(Action(rawValue: $0)!)) })
        expect(CommandProtocol.helpText.contains("Exit codes: 0 done, 1 unknown action or error, 2 Monarch isn't running."))
    }

    func testStatusJSON() throws {
        var s = WorkspaceState()
        s.activate(3, on: "A")
        s.hidden[7] = ParkedWindow(ws: 5, scr: "A", x: 0, y: 0, w: 1, h: 1, z: 1)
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
        expect(ConfigFile.patch(file, exists: true, values: ["sameAppHover": true]) != nil)
        let fresh = try ConfigFile.object(from: ConfigFile.patch(nil, exists: false, values: ["dragToSnap": true])!)
        expect(fresh["dragToSnap"] as? Bool == true && fresh["bindings"] != nil)
        // The written file still decodes to the settings made.
        let c = try configFrom(out)
        expect(c.followOnSend && c.gaps == Gaps(outer: 3, inner: 12) && c.terminalApp == "com.apple.Terminal")
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension CommandLineAndSettingsTests: Suite {
    static var tests: [Test<CommandLineAndSettingsTests>] { [
        ("testInvocationDetection", CommandLineAndSettingsTests.testInvocationDetection),
        ("testParseAndReply", CommandLineAndSettingsTests.testParseAndReply),
        ("testStatusJSON", CommandLineAndSettingsTests.testStatusJSON),
        ("testSwitcherRemoval", CommandLineAndSettingsTests.testSwitcherRemoval),
        ("testPatchWithValues", CommandLineAndSettingsTests.testPatchWithValues),
    ] }
}
