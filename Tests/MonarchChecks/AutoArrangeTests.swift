import CoreGraphics
import Foundation
import MonarchCore

/// ⌥⇧ [: app rules first, then apps grouped by kind onto the free workspaces.
struct AutoArrangeTests {
    let left = Display(id: 1, name: "Built-in", isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                       visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), uuid: "L")
    let right = Display(id: 2, name: "Studio", isBuiltin: false, frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
                        visibleFrame: CGRect(x: 1440, y: 25, width: 2560, height: 1415), uuid: "R")
    var both: [Display] { [left, right] }

    func ws(_ r: [Int32: (workspace: Int, reason: AutoArrange.Reason)], _ pid: Int32) -> Int? { r[pid]?.workspace }

    func testCategories() {
        expect(AppCategory.group(bundleID: "com.google.Chrome", lsCategory: nil) == .browser)
        expect(AppCategory.group(bundleID: "com.microsoft.VSCode", lsCategory: nil) == .code)
        expect(AppCategory.group(bundleID: "com.jetbrains.intellij", lsCategory: nil) == .code)       // prefix
        expect(AppCategory.group(bundleID: "com.tinyspeck.slackmacgap", lsCategory: "public.app-category.productivity") == .chat) // table wins
        expect(AppCategory.group(bundleID: "com.example.tool", lsCategory: "public.app-category.developer-tools") == .code)
        expect(AppCategory.group(bundleID: "com.example.tool", lsCategory: nil) == .other)
        expect(AppCategory.group(bundleID: nil, lsCategory: nil) == .other)
    }

    func testRulesThenGroups() {
        let rules = [AppRule(app: "com.google.Chrome", workspace: 1), AppRule(app: "com.microsoft.VSCode", workspace: 2)]
        let apps = [AutoArrange.App(pid: 10, bundleID: "com.google.Chrome"),
                    AutoArrange.App(pid: 11, bundleID: "com.microsoft.VSCode"),
                    AutoArrange.App(pid: 12, bundleID: "com.apple.Terminal"),
                    AutoArrange.App(pid: 13, bundleID: "com.apple.Safari"),
                    AutoArrange.App(pid: 14, bundleID: "com.tinyspeck.slackmacgap"),
                    AutoArrange.App(pid: 15, bundleID: "com.apple.Notes"),
                    AutoArrange.App(pid: 16, bundleID: "com.example.unknown")]
        let r = AutoArrange.assign(apps: apps, rules: rules, display: left, displays: both)
        expect(ws(r, 10) == 1 && r[10]?.reason == .rule)
        expect(ws(r, 11) == 2 && r[11]?.reason == .rule)
        expect(ws(r, 12) == 2 && r[12]?.reason == .group(.code))      // joins the VS Code rule's workspace
        expect(ws(r, 13) == 1)                                        // another browser joins Chrome
        expect(ws(r, 14) == 3)                                        // first free: chat, docs, other in order
        expect(ws(r, 15) == 4)
        expect(ws(r, 16) == 5)
        // Same input, same answer (pressing again changes nothing).
        let again = AutoArrange.assign(apps: apps.reversed(), rules: rules, display: left, displays: both)
        expect(apps.allSatisfy { ws(again, $0.pid) == ws(r, $0.pid) })
    }

    func testNoRulesFillFromOne() {
        let apps = [AutoArrange.App(pid: 1, bundleID: "com.tinyspeck.slackmacgap"),
                    AutoArrange.App(pid: 2, bundleID: "com.apple.Safari"),
                    AutoArrange.App(pid: 3, bundleID: "com.apple.Terminal")]
        let r = AutoArrange.assign(apps: apps, rules: [], display: left, displays: both)
        expect(ws(r, 2) == 1 && ws(r, 3) == 2 && ws(r, 1) == 3)      // browsers, code, chat
    }

    func testIgnoredAndOtherDisplayRulesStay() {
        let rules = [AppRule(app: "com.apple.Safari", ignore: true),
                     AppRule(app: "com.apple.Terminal", workspace: 4, display: "external"),
                     AppRule(app: "com.apple.Notes", workspace: 6, display: "builtin")]
        let apps = [AutoArrange.App(pid: 1, bundleID: "com.apple.Safari"),
                    AutoArrange.App(pid: 2, bundleID: "com.apple.Terminal"),
                    AutoArrange.App(pid: 3, bundleID: "com.apple.Notes")]
        let r = AutoArrange.assign(apps: apps, rules: rules, display: left, displays: both)
        expect(r[1] == nil)                                           // ignored
        expect(r[2] == nil)                                           // its rule is for the other display
        expect(ws(r, 3) == 6)                                         // its rule is for this one
        let onRight = AutoArrange.assign(apps: apps, rules: rules, display: right, displays: both)
        expect(ws(onRight, 2) == 4 && onRight[3] == nil)
    }

    func testGroupsPastTheLastFreeWorkspaceShareIt() {
        let rules = (1...8).map { AppRule(app: "com.example.app\($0)", workspace: $0) }    // 9 and 10 free
        let apps = [AutoArrange.App(pid: 1, bundleID: "com.apple.Safari"),
                    AutoArrange.App(pid: 2, bundleID: "com.apple.Terminal"),
                    AutoArrange.App(pid: 3, bundleID: "com.apple.Notes")]
        let r = AutoArrange.assign(apps: apps, rules: rules, display: left, displays: both)
        expect(ws(r, 1) == 9 && ws(r, 2) == 10 && ws(r, 3) == 10)
    }

    /// The plan per workspace (AppGather): right place = untouched, so a second press does nothing.
    func testPlanLeavesArrangedWindowsAlone() {
        let showing = AppGather.Location.shown(on: left, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        let parkedOn3 = AppGather.Location.parked(ParkedWindow(ws: 3, scr: "L", x: 0, y: 0, w: 800, h: 600, z: 1))
        // Active workspace 1: a window showing that belongs on 1, one parked on 3 that belongs on 3.
        expect(AppGather.plan(windows: [(1, showing)], focused: 1, target: left, workspace: 1, active: 1).isEmpty)
        expect(AppGather.plan(windows: [(2, parkedOn3)], focused: 2, target: left, workspace: 3, active: 1).isEmpty)
        // Belongs elsewhere: the showing one is parked, the parked one comes forward or is relabelled.
        expect(AppGather.plan(windows: [(1, showing)], focused: 1, target: left, workspace: 2, active: 1).park.count == 1)
        expect(AppGather.plan(windows: [(2, parkedOn3)], focused: 2, target: left, workspace: 1, active: 1).restore.count == 1)
        expect(AppGather.plan(windows: [(2, parkedOn3)], focused: 2, target: left, workspace: 4, active: 1).relabel.count == 1)
    }
}

/// The switcher holds the modifiers of the key that opened it (⌥Tab holds ⌥, not ⌘).
struct SwitcherHoldTests {
    func testHoldFollowsTheOpeningKey() {
        expect(SwitcherHold.modifiers(of: Shortcut("cmd+tab")) == Shortcut.cmd)
        expect(SwitcherHold.modifiers(of: Shortcut("alt+tab")) == Shortcut.option)
        expect(SwitcherHold.modifiers(of: Shortcut("alt+shift+tab")) == Shortcut.option)    // ⇧ isn't held
        expect(SwitcherHold.modifiers(of: nil) == Shortcut.cmd)
        let opt = Shortcut.option
        expect(SwitcherHold.isDown(opt, cmd: false, option: true, control: false))
        expect(!SwitcherHold.isDown(opt, cmd: true, option: false, control: false))
        expect(!SwitcherHold.isDown(Shortcut.cmd | opt, cmd: true, option: false, control: false))
        expect(SwitcherHold.panelKey("left", hold: opt) == "alt+left")
        expect(SwitcherHold.panelKey("escape", hold: Shortcut.cmd) == "cmd+escape")
        expect(Shortcut(SwitcherHold.panelKey("return", hold: Shortcut.control | opt)) != nil)
    }
}
