import CoreGraphics
import Foundation
import MonarchCore

/// The one-hand layout: ⌥ for everyday actions, Q W E / A S D / Z X C laid out like the screen.
struct OneHandLayoutTests {
    func testHyperAndMeh() {
        expect(Shortcut("hyper+s") == Shortcut("ctrl+alt+cmd+shift+s"))
        expect(Shortcut("meh+s") == Shortcut("ctrl+alt+shift+s"))
        expect(Shortcut("hyper+s")?.description == "⌃⌥⇧⌘ S")
        expect(Shortcut("hyper") == nil)                                   // still needs a key
    }

    func testKeyboardIsTheScreen() {
        // Default: the right-hand grid I O P / K L ; / , . /
        let d = { (a: Action) in Shortcut(a.defaultShortcut) }
        expect(d(.topLeft) == Shortcut("alt+i") && d(.snapTop) == Shortcut("alt+o") && d(.topRight) == Shortcut("alt+p"))
        expect(d(.snapLeft) == Shortcut("alt+k") && d(.maximize) == Shortcut("alt+l") && d(.snapRight) == Shortcut("alt+;"))
        expect(d(.bottomLeft) == Shortcut("alt+,") && d(.snapBottom) == Shortcut("alt+.") && d(.bottomRight) == Shortcut("alt+/"))
        // ⇧ = the other screen, ⌃⌥ = focus, ⌃⌥⇧ = swap, ⌥⌘ = step through workspaces.
        expect(d(.moveScreenWest) == Shortcut("alt+shift+k") && d(.moveScreenNextMaximize) == Shortcut("alt+shift+l"))
        expect(d(.focusWest) == Shortcut("ctrl+alt+k") && d(.swapWest) == Shortcut("ctrl+alt+shift+k"))
        expect(d(.workspaceNext) == Shortcut("alt+cmd+tab") && d(.workspacePrevious) == Shortcut("alt+cmd+shift+tab"))
        expect(d(.toggleOverview) == Shortcut("alt+cmd+space"))
        // ⌥ Space stays free for iTerm's hotkey window; ⌃⌘ F stays macOS full screen.
        let all = Set(Action.allCases.compactMap(d))
        expect(!all.contains(Shortcut("alt+space")!) && !all.contains(Shortcut("ctrl+cmd+f")!))
        expect(AppConfiguration().validate().isEmpty)
        // Every grid action sits on the grid, and its left twin is the same place on Q W E / A S D / Z X C.
        for a in GridKeys.actions { expect(GridKeys.rightToLeft[Shortcut(a.defaultShortcut)!.keyName] != nil) }
        expect(GridKeys.leftTwin(of: Shortcut("ctrl+alt+shift+o")!, for: .swapNorth) == Shortcut("ctrl+alt+shift+w"))
        expect(GridKeys.leftTwin(of: Shortcut("alt+k")!, for: .workspace1) == nil)          // not a grid action
        expect(GridKeys.leftTwin(of: Shortcut("ctrl+cmd+left")!, for: .snapLeft) == nil)    // moved off the grid
    }

    private func grid(_ g: String, _ extra: String = "") throws -> AppConfiguration {
        try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"keyGrid":"\#(g)"\#(extra)}"#.utf8))
    }

    func testLeftGridSetting() throws {
        let c = try grid("left")
        let b = Dictionary(uniqueKeysWithValues: c.resolvedBindings().bindings.map { ($0.0, $0.1) })
        expect(b[.topLeft] == Shortcut("alt+q") && b[.snapLeft] == Shortcut("alt+a") && b[.maximize] == Shortcut("alt+s"))
        expect(b[.bottomRight] == Shortcut("alt+c") && b[.moveScreenEast] == Shortcut("alt+shift+d"))
        expect(b[.focusSouth] == Shortcut("ctrl+alt+x") && b[.swapNorth] == Shortcut("ctrl+alt+shift+w"))
        expect(b[.showHelp] == Shortcut("alt+shift+/") && b[.fillToggle] == Shortcut("alt+f"))   // non-grid keys unchanged
        expect(c.validate().isEmpty && c.gridExtras().isEmpty)
        // A grid action the user moved off the grid stays where they put it.
        let moved = try grid("left", #","bindings":{"snap.left":"ctrl+cmd+left"}"#)
        expect(moved.resolvedBindings().bindings.first { $0.0 == .snapLeft }?.1 == Shortcut("ctrl+cmd+left"))
        let typo = try grid("bogus")
        expect(typo.keyGrid == .right)                                                 // a typo keeps the default
    }

    func testBothGridsSetting() throws {
        let c = try grid("both")
        let primary = Dictionary(uniqueKeysWithValues: c.resolvedBindings().bindings.map { ($0.0, $0.1) })
        expect(primary[.snapLeft] == Shortcut("alt+k"))                                 // right grid stays primary
        let extras = c.gridExtras()
        expect(extras.count == GridKeys.actions.count)
        expect(extras.contains { $0.0 == .snapLeft && $0.1 == Shortcut("alt+a") })
        expect(extras.contains { $0.0 == .swapSouth && $0.1 == Shortcut("ctrl+alt+shift+x") })
        expect(Set(extras.map(\.1)).isDisjoint(with: Set(primary.values)))
        // A left key the user gave to something else is not taken from it.
        let busy = try grid("both", #","bindings":{"window.fillToggle":"alt+s"}"#)
        expect(!busy.gridExtras().contains { $0.1 == Shortcut("alt+s") })
        let app = try grid("both", #","appShortcuts":{"alt+q":"com.apple.Safari"}"#)
        expect(!app.gridExtras().contains { $0.1 == Shortcut("alt+q") })
        let rightOnly = try grid("right")
        expect(rightOnly.gridExtras().isEmpty)
    }

    func testMaximizeThenCenter() {
        let max = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let mid = CGRect(x: 216, y: 156, width: 1008, height: 612)
        expect(MaximizeToggle.target(current: CGRect(x: 0, y: 25, width: 720, height: 875), maximized: max, centered: mid) == max)
        expect(MaximizeToggle.target(current: max, maximized: max, centered: mid) == mid)
        expect(MaximizeToggle.target(current: max.insetBy(dx: 2, dy: 1), maximized: max, centered: mid) == mid)   // apps round sizes
        expect(MaximizeToggle.target(current: mid, maximized: max, centered: mid) == max)
    }

    func testHelpLegendOnlyForDefaultKeys() throws {
        var b: [Action: Shortcut] = [:]
        for (a, s) in AppConfiguration().resolvedBindings().bindings { b[a] = s }
        let first = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: true), gestures: false).first
        expect(first?.title.hasPrefix("How the keys work") == true && first?.rows.first?.keys == "⌥")
        expect(first?.rows.map(\.keys).suffix(3) == ["I O P", "K L ;", ", . /"])
        let both = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: true), gestures: false, alsoLeftGrid: true).first
        expect(both?.rows.last?.keys == ", . /  ·  Z X C")
        var l: [Action: Shortcut] = [:]
        for (a, s) in try grid("left").resolvedBindings().bindings { l[a] = s }
        let left = HelpSheet.sections(bindings: l, states: .init(cross: true, hover: true), gestures: false).first
        expect(left?.rows.map(\.keys).suffix(3) == ["Q W E", "A S D", "Z X C"])
        b[.snapLeft] = Shortcut("ctrl+alt+left")
        expect(!HelpSheet.sections(bindings: b, states: .init(cross: true, hover: true), gestures: false)
            .contains { $0.title.hasPrefix("How the keys work") })
    }

    /// The "keep Rectangle's keys" block in docs/guides/switching-to-monarch.md must load cleanly.
    func testRectangleKeysBlockFromTheGuideIsValid() throws {
        // The block from the guide, read straight out of it, into a file.
        let guide = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/MonarchChecks/Snapping/OneHandLayoutTests.swift",
                                                                            with: "docs/guides/switching-to-monarch.md"), encoding: .utf8)
        let start = guide.range(of: "**To keep Rectangle's keys,**")!.upperBound
        let open = guide.range(of: "```jsonc\n", range: start..<guide.endIndex)!.upperBound
        let block = String(guide[open..<guide.range(of: "```", range: open..<guide.endIndex)!.lowerBound])
        let c = try configFrom(Data(("{ \"bindings\": {\n" + block + "} }").utf8))
        expect(c.validate().isEmpty)
        expect(c.resolvedBindings().bindings.first { $0.0 == .snapLeft }?.1 == Shortcut("ctrl+alt+left"))
        // And the vim example.
        let vim = try configFrom(Data(#"{ "bindings": { "focus.west": "hyper+h", "focus.east": "hyper+l" } }"#.utf8))
        expect(vim.validate().isEmpty)
    }

    func testFullScreenSetting() throws {
        let dec = { (j: String) in try JSONDecoder().decode(AppConfiguration.self, from: Data(j.utf8)) }
        let none = try dec("{}"), fill = try dec(#"{"fullScreen":"fill"}"#), typo = try dec(#"{"fullScreen":"bogus"}"#)
        expect(none.fullScreen == .native)                                            // off by default
        expect(fill.fullScreen == .fill)
        expect(typo.fullScreen == .native)                                            // a typo doesn't reject the file
        let round = try dec(String(decoding: JSONEncoder().encode(try dec(#"{"fullScreen":"fill"}"#)), as: UTF8.self))
        expect(round.fullScreen == .fill)
    }

    func testCatalogListsEveryActionOnce() {
        let listed = ShortcutCatalog.groups.flatMap(\.items).map(\.action)
        expect(Set(listed).count == listed.count)
        expect(Set(listed) == Set(Action.allCases.filter { !ShortcutCatalog.isNumbered($0) }))
        expect(ShortcutCatalog.isNumbered(.workspace3) && ShortcutCatalog.isNumbered(.arrange2) && !ShortcutCatalog.isNumbered(.arrangeAll))
    }

    func testRecordedKeyRoundTrips() {
        let k = Shortcut(keyCode: 40, modifiers: Shortcut.option | Shortcut.shift | (1 << 15))   // stray flag dropped
        expect(k == Shortcut("alt+shift+k") && k?.configText == "alt+shift+k")
        expect(Shortcut(keyCode: 36, modifiers: Shortcut.control)?.configText == "ctrl+return")   // not "enter"
        expect(Shortcut(keyCode: 41, modifiers: Shortcut.control | Shortcut.option | Shortcut.cmd)?.configText == "ctrl+alt+cmd+;")
        expect(Shortcut(keyCode: 999, modifiers: Shortcut.option) == nil)
        for a in Action.allCases { if let d = Shortcut(a.defaultShortcut) { expect(Shortcut(d.configText) == d) } }
    }

    func testOwnerOfAKey() throws {
        let c = AppConfiguration()
        expect(c.owner(of: Shortcut("alt+k")!) == "snap.left")
        expect(c.owner(of: Shortcut("alt+k")!, except: .snapLeft) == nil)        // its own key is free for it
        expect(c.owner(of: Shortcut("alt+a")!) == nil)
        let app = try grid("right", #","appShortcuts":{"hyper+s":"com.apple.Safari"}"#)
        expect(app.owner(of: Shortcut("hyper+s")!) == "app shortcut for com.apple.Safari")
    }

    func testPickedKeysSurviveTheGrid() throws {
        // Half and half: snap.left on the left hand while the rest stays on the right grid.
        let mixed = try grid("right", #","bindings":{"snap.left":"alt+a"}"#)
        let m = Dictionary(uniqueKeysWithValues: mixed.resolvedBindings().bindings.map { ($0.0, $0.1) })
        expect(m[.snapLeft] == Shortcut("alt+a") && m[.snapRight] == Shortcut("alt+;"))
        expect(mixed.validate().isEmpty)
        // keyGrid "left" moves only default keys: a right-hand key the user picked stays.
        let left = try grid("left", #","bindings":{"snap.left":"alt+k"}"#)
        let l = Dictionary(uniqueKeysWithValues: left.resolvedBindings().bindings.map { ($0.0, $0.1) })
        expect(l[.snapLeft] == Shortcut("alt+k") && l[.snapRight] == Shortcut("alt+d"))
        // keyGrid "both": no twin for a picked key.
        let both = try grid("both", #","bindings":{"snap.left":"ctrl+alt+cmd+k"}"#)
        expect(!both.gridExtras().contains { $0.0 == .snapLeft } && both.gridExtras().contains { $0.0 == .snapRight })
    }

    func testFileKeepsOnlyCustomKeysAndResetRemoves() throws {
        // A saved file lists only what differs from the defaults, so a later grid change reaches the rest.
        let fresh = try ConfigFile.object(from: ConfigFile.fileData(AppConfiguration())!)
        expect((fresh["bindings"] as? [String: String]) == [:])
        var c = try grid("left", #","bindings":{"snap.left":"alt+k","snap.right":"alt+d"}"#)
        expect(c.customBindings == ["snap.left": "alt+k"])                       // alt+d is the left grid's default
        c.gestures = GestureConfig()
        let saved = try configFrom(ConfigFile.fileData(c)!)
        expect(saved.resolvedBindings().bindings.first { $0.0 == .snapLeft }?.1 == Shortcut("alt+k"))
        // ↺ in the Shortcuts window: NSNull takes the entry out of the file.
        let file = Data(#"{"bindings":{"snap.left":"alt+a","snap.top":"alt+w"}}"#.utf8)
        let patched = ConfigFile.patch(file, exists: true, values: ["bindings": ["snap.left": NSNull()]])!
        let o = try ConfigFile.object(from: patched)
        expect((o["bindings"] as? [String: String]) == ["snap.top": "alt+w"])
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OneHandLayoutTests: Suite {
    static var tests: [Test<OneHandLayoutTests>] { [
        ("testHyperAndMeh", OneHandLayoutTests.testHyperAndMeh),
        ("testKeyboardIsTheScreen", OneHandLayoutTests.testKeyboardIsTheScreen),
        ("testMaximizeThenCenter", OneHandLayoutTests.testMaximizeThenCenter),
        ("testHelpLegendOnlyForDefaultKeys", OneHandLayoutTests.testHelpLegendOnlyForDefaultKeys),
        ("testLeftGridSetting", OneHandLayoutTests.testLeftGridSetting),
        ("testBothGridsSetting", OneHandLayoutTests.testBothGridsSetting),
        ("testRectangleKeysBlockFromTheGuideIsValid", OneHandLayoutTests.testRectangleKeysBlockFromTheGuideIsValid),
        ("testFullScreenSetting", OneHandLayoutTests.testFullScreenSetting),
        ("testCatalogListsEveryActionOnce", OneHandLayoutTests.testCatalogListsEveryActionOnce),
        ("testRecordedKeyRoundTrips", OneHandLayoutTests.testRecordedKeyRoundTrips),
        ("testOwnerOfAKey", OneHandLayoutTests.testOwnerOfAKey),
        ("testPickedKeysSurviveTheGrid", OneHandLayoutTests.testPickedKeysSurviveTheGrid),
        ("testFileKeepsOnlyCustomKeysAndResetRemoves", OneHandLayoutTests.testFileKeepsOnlyCustomKeysAndResetRemoves),
    ] }
}
