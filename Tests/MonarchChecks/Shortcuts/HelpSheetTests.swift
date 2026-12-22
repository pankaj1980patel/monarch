import CoreGraphics
import Foundation
import MonarchCore

struct HelpSheetTests {
    func testHelpSheetUsesLiveBindingsAndBalancesColumns() {
        var b: [Action: Shortcut] = [:]
        for (a, s) in AppConfiguration().resolvedBindings().bindings { b[a] = s }
        let all = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: false), gestures: true)
        let rows = all.flatMap(\.rows)
        expect(rows.contains { $0.keys == "⌥ 1…9, 0" })                 // 0 = workspace 10
        expect(rows.contains { $0.keys == "⌥⇧ 1…9, 0" })
        expect(rows.contains { $0.keys == "⌃⌥⇧ 1…9, 0" })
        expect(rows.contains { $0.keys == "⌃⌥⌘ 1…9" })
        expect(rows.contains { $0.text.hasSuffix("[ON]") } && rows.contains { $0.text.hasSuffix("[OFF]") })
        expect(rows.contains { $0.keys == "⌥⇧ /" } && !rows.contains { $0.keys == "⌥ 1" })
        // A disabled action disappears; without gestures the gesture rows go.
        b[.showHelp] = nil
        let fewer = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: true), gestures: false).flatMap(\.rows)
        expect(!fewer.contains { $0.keys == "⌃⌥ /" } && !fewer.contains { $0.keys.contains("fingers") })
        // Columns: every section once, heights within one section of each other.
        let (l, r) = HelpSheet.columns(all)
        expect(l + r == all && !l.isEmpty && !r.isEmpty)
        let h = { (x: [HelpSheet.Section]) in x.reduce(0) { $0 + $1.rows.count + 2 } }
        expect(abs(h(l) - h(r)) <= all.map { $0.rows.count + 2 }.max()!)
    }

    func testHelpShortcutParses() {
        expect(Shortcut(Action.showHelp.defaultShortcut)?.keyCode == 44)
        expect(Action(rawValue: "layout.coding") == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension HelpSheetTests: Suite {
    static var tests: [Test<HelpSheetTests>] { [
        ("testHelpSheetUsesLiveBindingsAndBalancesColumns", HelpSheetTests.testHelpSheetUsesLiveBindingsAndBalancesColumns),
        ("testHelpShortcutParses", HelpSheetTests.testHelpShortcutParses),
    ] }
}

struct HelpRegressionTests {
    func defaults() -> [Action: Shortcut] {
        Dictionary(uniqueKeysWithValues: AppConfiguration().resolvedBindings().bindings)
    }
    let st = HelpSheet.States(cross: true, hover: false)

    func testDefaultSectionTitlesAndFamilies() {
        let s = HelpSheet.sections(bindings: defaults(), states: st, gestures: true)
        // The terminal has no default key (iTerm's own hotkey), so its section is gone.
        expect(s.map(\.title) == ["How the keys work (thumb on ⌥)", "Auto focus (mouse)", "Snap", "Two screens",
                                  "Resize and swap", "Workspaces (per screen)", "Switch (raises only one window)", "Screenshots", "Helpers"])
        let ws = s.first { $0.title.hasPrefix("Workspaces") }!
        expect(ws.rows.contains(HelpSheet.Row(keys: "⌥ 1…9, 0", text: "Show workspace N on screen under mouse (0 = 10)")))
        expect(ws.rows.contains(HelpSheet.Row(keys: "⌥⇧ 1…9, 0", text: "Send focused window to workspace N")))
        expect(ws.rows.contains(HelpSheet.Row(keys: "⌃⌥⇧ 1…9, 0", text: "Send all windows on screen to workspace N")))
        expect(ws.rows.contains { $0.keys == "4 fingers" })
        // The three-finger ↓ is on the App Exposé key's row; its own row only when that key is off.
        expect(ws.rows.contains { $0.keys == "⌥⇧⌘ Space" && $0.text.hasSuffix("(also 3-finger swipe ↓)") })
        expect(!ws.rows.contains { $0.keys == "3 fingers" })
        var noKey = defaults(); noKey[.toggleAppExpose] = nil
        expect(HelpSheet.sections(bindings: noKey, states: st, gestures: true).flatMap(\.rows).contains { $0.keys == "3 fingers" })
        // gestures.appExpose "dock": the swipe is macOS's, so the key's row doesn't claim it.
        let dock = HelpSheet.sections(bindings: defaults(), states: st, gestures: true, dockAppExpose: true).flatMap(\.rows)
        expect(dock.contains { $0.keys == "⌥⇧⌘ Space" && !$0.text.contains("swipe") })
        expect(dock.contains { $0.keys == "3 fingers" && $0.text.hasPrefix("Swipe ↓ macOS's App Exposé") })
        expect(ws.rows.contains { $0.text == "Overview (also 3-finger swipe ↑)" && $0.keys == "⌥⌘ Space" })
        let snap = s.first { $0.title == "Snap" }!
        expect(snap.rows.last == HelpSheet.Row(keys: "⌃⌥⌘ 1…9", text: "Tile top N windows (0 = all)"))
        expect(snap.rows.first == HelpSheet.Row(keys: "⌥ K", text: "Left ½ → ⅓ → ⅔ (repeat)"))
        expect(snap.rows.count == 11)                                  // center and explicit thirds unbound
        expect(s.last?.rows.map(\.keys) == ["⌥⇧ /", "⌃⌥⇧ R", "⌃⌥⇧ G"])
        // One row for "bring back all" when only one of its keys is bound.
        expect(ws.rows.filter { $0.text == "Bring back all hidden windows" }.map(\.keys) == ["⌥⇧ R"])
    }

    func testOnOffAndGestureFlag() {
        let on = HelpSheet.sections(bindings: defaults(), states: HelpSheet.States(cross: true, hover: false), gestures: false)
        let focus = on.first { $0.title.hasPrefix("Auto focus") }!
        expect(focus.rows[0].text == "Cross-screen focus on/off  [ON]")
        expect(focus.rows[1].text == "Same-app hover focus on/off  [OFF]")
        let flip = HelpSheet.sections(bindings: defaults(), states: HelpSheet.States(cross: false, hover: true), gestures: false)
        let f2 = flip.first { $0.title.hasPrefix("Auto focus") }!
        expect(f2.rows[0].text.hasSuffix("[OFF]") && f2.rows[1].text.hasSuffix("[ON]"))
        // Without gestures, no finger rows and the overview row has no suffix.
        let ws = on.first { $0.title.hasPrefix("Workspaces") }!
        expect(!ws.rows.contains { $0.keys.contains("fingers") })
        expect(ws.rows.contains { $0.text == "Overview" })
    }

    func testRebindDisableAndFamilyBreaks() {
        var b = defaults()
        b[.snapLeft] = Shortcut("ctrl+cmd+left")
        b.removeValue(forKey: .snapRight)
        var s = HelpSheet.sections(bindings: b, states: st, gestures: false)
        let snap = s.first { $0.title == "Snap" }!
        expect(snap.rows.first == HelpSheet.Row(keys: "⌃⌘ ←", text: "Left ½ → ⅓ → ⅔ (repeat)"))
        expect(!snap.rows.contains { $0.text.hasPrefix("Right ½") })
        // Rebinding the whole family to a new modifier shows it; a broken family disappears.
        for n in 1...9 { b[Action(rawValue: "workspace.\(n)")!] = Shortcut("ctrl+\(n)") }
        s = HelpSheet.sections(bindings: b, states: st, gestures: false)
        expect(s.first { $0.title.hasPrefix("Workspaces") }!.rows.contains { $0.keys == "⌃ 1…9" })
        b[.workspace9] = Shortcut("alt+9")
        s = HelpSheet.sections(bindings: b, states: st, gestures: false)
        expect(!s.first { $0.title.hasPrefix("Workspaces") }!.rows.contains { $0.text.hasPrefix("Show workspace") })
        b.removeValue(forKey: .workspace1)
        s = HelpSheet.sections(bindings: b, states: st, gestures: false)
        expect(!s.first { $0.title.hasPrefix("Workspaces") }!.rows.contains { $0.text.hasPrefix("Show workspace") })
        // The tile row follows arrangeAll and vanishes when it is unbound.
        b[.arrangeAll] = Shortcut("ctrl+cmd+0")
        expect(HelpSheet.sections(bindings: b, states: st, gestures: false).first { $0.title == "Snap" }!.rows.last?.keys == "⌃⌘ 1…9")
        b.removeValue(forKey: .arrangeAll)
        expect(!HelpSheet.sections(bindings: b, states: st, gestures: false).first { $0.title == "Snap" }!.rows.contains { $0.text.hasPrefix("Tile") })
    }

    func testEmptyBindingsDropSections() {
        expect(HelpSheet.sections(bindings: [:], states: st, gestures: false).isEmpty)
        let g = HelpSheet.sections(bindings: [:], states: st, gestures: true)
        expect(g.count == 1 && g[0].title.hasPrefix("Workspaces") && g[0].rows.count == 2)
        // Only help bound: only the Helpers section.
        let h = HelpSheet.sections(bindings: [.showHelp: Shortcut("ctrl+alt+/")!], states: st, gestures: false)
        expect(h.map(\.title) == ["Helpers"] && h[0].rows == [HelpSheet.Row(keys: "⌃⌥ /", text: "This sheet")])
    }

    func testColumnsBalance() {
        func sec(_ n: Int) -> HelpSheet.Section {
            HelpSheet.Section(title: "t\(n)", rows: (0..<n).map { HelpSheet.Row(keys: "k\($0)", text: "x") })
        }
        expect(HelpSheet.columns([]).left.isEmpty && HelpSheet.columns([]).right.isEmpty)
        let one = HelpSheet.columns([sec(3)])
        expect(one.left.count == 1 && one.right.isEmpty)
        let two = HelpSheet.columns([sec(3), sec(9)])
        expect(two.left.count == 1 && two.right.count == 1)
        let eq = HelpSheet.columns([sec(1), sec(1), sec(1)])
        expect(eq.left.count == 1 && eq.right.count == 2)          // ties keep the earlier split
        let big = HelpSheet.columns([sec(10), sec(1), sec(1)])
        expect(big.left.count == 1 && big.right.count == 2)
        // Order is preserved and nothing is lost; the split minimises the taller column.
        for sets in [[2, 5, 3, 8, 1], [4, 4, 4, 4], [1, 9, 1, 9], [6, 2, 2, 2, 2, 6]] {
            let secs = sets.map(sec)
            let c = HelpSheet.columns(secs)
            expect((c.left + c.right).map(\.title) == secs.map(\.title))
            expect(!c.left.isEmpty && !c.right.isEmpty)
            func h(_ x: [HelpSheet.Section]) -> Int { x.reduce(0) { $0 + $1.rows.count + 2 } }
            let total = h(secs)
            var best = Int.max, run = 0
            for k in 0..<secs.count - 1 { run += secs[k].rows.count + 2; best = min(best, max(run, total - run)) }
            expect(max(h(c.left), h(c.right)) == best)
        }
        // The real sheet splits into two non-empty columns.
        let real = HelpSheet.sections(bindings: defaults(), states: st, gestures: true)
        let rc = HelpSheet.columns(real)
        expect(!rc.left.isEmpty && !rc.right.isEmpty && rc.left.count + rc.right.count == real.count)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension HelpRegressionTests: Suite {
    static var tests: [Test<HelpRegressionTests>] { [
        ("testDefaultSectionTitlesAndFamilies", HelpRegressionTests.testDefaultSectionTitlesAndFamilies),
        ("testOnOffAndGestureFlag", HelpRegressionTests.testOnOffAndGestureFlag),
        ("testRebindDisableAndFamilyBreaks", HelpRegressionTests.testRebindDisableAndFamilyBreaks),
        ("testEmptyBindingsDropSections", HelpRegressionTests.testEmptyBindingsDropSections),
        ("testColumnsBalance", HelpRegressionTests.testColumnsBalance),
    ] }
}
