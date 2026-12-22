import CoreGraphics
import Foundation
import MonarchCore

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
        s.hidden[5] = ParkedWindow(ws: ParkedWindow.scratchpadWorkspace, scr: "A", x: 0, y: 0, w: 10, h: 10, z: 0)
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

// Every test must be listed here — a method missing from this list never runs.
extension AppRuleAndScratchpadTests: Suite {
    static var tests: [Test<AppRuleAndScratchpadTests>] { [
        ("testRuleValidationAndMatching", AppRuleAndScratchpadTests.testRuleValidationAndMatching),
        ("testDisplaySelectors", AppRuleAndScratchpadTests.testDisplaySelectors),
        ("testPlacement", AppRuleAndScratchpadTests.testPlacement),
        ("testScratchpadLogic", AppRuleAndScratchpadTests.testScratchpadLogic),
    ] }
}
