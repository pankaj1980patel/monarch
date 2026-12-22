import CoreGraphics
import Foundation
import MonarchCore

struct ActionRegressionTests {
    func testRawValuesAreStable() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        let spots: [(Action, String)] = [
            (.snapLeft, "snap.left"), (.snapRight, "snap.right"), (.snapTop, "snap.top"), (.snapBottom, "snap.bottom"),
            (.maximize, "snap.maximize"), (.center, "snap.center"), (.topLeft, "snap.topLeft"),
            (.leftTwoThirds, "snap.leftTwoThirds"), (.rightTwoThirds, "snap.rightTwoThirds"),
            (.moveScreenWest, "screen.moveWest"), (.moveScreenEast, "screen.moveEast"),
            (.moveScreenNextMaximize, "screen.moveNextMaximize"), (.fillToggle, "window.fillToggle"),
            (.toggleCrossScreenFocus, "focus.toggleCrossScreen"), (.toggleSameAppHover, "focus.toggleSameAppHover"),
            (.focusOtherScreen, "focus.otherScreen"), (.focusWest, "focus.west"), (.focusSouth, "focus.south"),
            (.arrangeAll, "arrange.all"), (.arrange1, "arrange.1"), (.arrange9, "arrange.9"),
            (.switcherNext, "switcher.next"), (.switcherPrevious, "switcher.previous"),
            (.switcherWorkspaceNext, "switcher.workspaceNext"), (.switcherWorkspacePrevious, "switcher.workspacePrevious"),
            (.workspace1, "workspace.1"), (.workspace9, "workspace.9"), (.moveToWorkspace1, "workspace.move.1"),
            (.moveToWorkspace9, "workspace.move.9"), (.restoreAllWindows, "workspace.restoreAll"),
            (.toggleOverview, "overview.toggle"), (.showHelp, "help.show"), (.reloadConfig, "config.reload"),
            (.gestureStatus, "gestures.status")]
        for (a, raw) in spots {
            soft(a.rawValue == raw && Action(rawValue: raw) == a)
        }
        let raws = Action.allCases.map(\.rawValue)
        soft(Set(raws).count == raws.count)
        soft(raws.allSatisfy { $0.contains(".") && !$0.contains(" ") })
        soft(Action(rawValue: "nope") == nil)
        expect(ok)
    }

    func testNumberedActionMappings() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        for n in 1...9 {
            let s = Action(rawValue: "workspace.\(n)")
            let m = Action(rawValue: "workspace.move.\(n)")
            let a = Action(rawValue: "arrange.\(n)")
            soft(s?.switchWorkspace == n && s?.moveWorkspace == nil && s?.arrangeCount == nil)
            soft(m?.moveWorkspace == n && m?.switchWorkspace == nil && m?.arrangeCount == nil)
            soft(a?.arrangeCount == n && a?.switchWorkspace == nil && a?.moveWorkspace == nil)
            soft(s?.isWorkspaceAction == true && m?.isWorkspaceAction == true && a?.isWorkspaceAction == false)
            soft(s?.defaultShortcut == "alt+\(n)" && m?.defaultShortcut == "alt+shift+\(n)")
            soft(a?.defaultShortcut == "ctrl+alt+cmd+\(n)")
        }
        soft(Action.arrangeAll.arrangeCount == 0 && Action.arrangeAll.defaultShortcut == "ctrl+alt+cmd+0")
        soft(Action.restoreAllWindows.isWorkspaceAction)
        soft(Action.restoreAllWindows.switchWorkspace == nil && Action.restoreAllWindows.moveWorkspace == nil)
        soft(Action.restoreAllWindows.defaultShortcut == "alt+shift+r")
        expect(ok)
    }

    func testPredicatesPartitionEveryCase() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        var switchers = 0, workspaces = 0, focus = 0, arranges = 0
        for a in Action.allCases {
            let p = a.rawValue.split(separator: ".").first.map(String.init) ?? ""
            soft(a.isSwitcherAction == (p == "switcher"))
            soft(a.isWorkspaceAction == (p == "workspace"))
            soft(a.isFocusAction == (p == "focus"))
            soft((a.arrangeCount != nil) == (p == "arrange"))
            // switch / move numbers exist only for workspace actions and are in range.
            if let n = a.switchWorkspace { soft(a.isWorkspaceAction && (1...WorkspaceState.count).contains(n)) }
            if let n = a.moveWorkspace { soft(a.isWorkspaceAction && (1...WorkspaceState.count).contains(n)) }
            if let n = a.sendAllWorkspace { soft(a.isWorkspaceAction && (1...WorkspaceState.count).contains(n)) }
            soft([a.switchWorkspace, a.moveWorkspace, a.sendAllWorkspace].compactMap { $0 }.count <= 1)
            if let n = a.arrangeCount { soft((0...9).contains(n)) }
            soft([a.isSwitcherAction, a.isWorkspaceAction, a.isFocusAction].filter { $0 }.count <= 1)
            if a.isSwitcherAction { switchers += 1 }
            if a.isWorkspaceAction { workspaces += 1 }
            if a.isFocusAction { focus += 1 }
            if a.arrangeCount != nil { arranges += 1 }
        }
        soft(switchers == 4 && workspaces == 58 && focus == 7 && arranges == 10)
        expect(ok)
    }

    func testEveryDefaultParsesAndIsUniqueWithExpectedModifiers() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        var seen = Set<Shortcut>()
        for a in Action.allCases where !ShortcutTests.unbound.contains(a) && a.moveFollowWorkspace == nil && a.nudgeDirection == nil {      // no default key
            let s = Shortcut(a.defaultShortcut)
            soft(s != nil)
            if let s { soft(seen.insert(s).inserted) }
            soft(!a.defaultShortcut.isEmpty && a.defaultShortcut == a.defaultShortcut.lowercased())
        }
        soft(Shortcut(Action.switcherNext.defaultShortcut)?.description == "⌘ ⇥")
        soft(Action.switcherWorkspacePrevious.defaultShortcut.isEmpty)   // ⌘` is left to macOS
        soft(Shortcut(Action.snapLeft.defaultShortcut)?.description == "⌥ K")
        soft(Shortcut(Action.toggleOverview.defaultShortcut)?.description == "⌥⌘ Space")
        soft(Shortcut(Action.showHelp.defaultShortcut)?.description == "⌥⇧ /")
        soft(Shortcut(Action.workspaceNext.defaultShortcut)?.description == "⌥⌘ ⇥")
        soft(Shortcut(Action.workspace3.defaultShortcut)?.description == "⌥ 3")
        soft(Shortcut(Action.moveToWorkspace3.defaultShortcut)?.description == "⌥⇧ 3")
        soft(Shortcut(Action.workspace10.defaultShortcut)?.description == "⌥ 0")
        soft(Shortcut(Action.moveToWorkspace10.defaultShortcut)?.description == "⌥⇧ 0")
        soft(Action.workspace10.switchWorkspace == 10 && Action.moveToWorkspace10.moveWorkspace == 10
             && Action.sendAllToWorkspace10.sendAllWorkspace == 10)
        expect(ok)
    }

    func testSnapLayoutPlans() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        let snap: [Action] = [.snapLeft, .snapRight, .snapTop, .snapBottom, .maximize, .center, .topLeft, .topRight,
                              .bottomLeft, .bottomRight, .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds]
        for a in Action.allCases {
            soft((SnapLayouts.plan(for: a) != nil) == snap.contains(a))
        }
        if case .cycle(let key, let rects)? = SnapLayouts.plan(for: .snapLeft) {
            soft(key == "left" && rects.count == 3 && rects[0] == UnitRect(0, 0, 0.5, 1))
        } else { soft(false) }
        if case .cycle(let key, let rects)? = SnapLayouts.plan(for: .snapRight) {
            soft(key == "right" && rects.count == 3 && rects[0] == UnitRect(0.5, 0, 0.5, 1))
        } else { soft(false) }
        // ⌥ W / ⌥ X cycle ½ → ⅓ → ⅔ like ⌥ A / ⌥ D, anchored to their edge.
        if case .cycle(let key, let rects)? = SnapLayouts.plan(for: .snapTop) {
            soft(key == "top" && rects == [UnitRect(0, 0, 1, 0.5), UnitRect(0, 0, 1, 1.0 / 3), UnitRect(0, 0, 1, 2.0 / 3)])
        } else { soft(false) }
        if case .cycle(let key, let rects)? = SnapLayouts.plan(for: .snapBottom) {
            soft(key == "bottom" && rects.count == 3 && rects.allSatisfy { abs($0.y + $0.h - 1) < 1e-9 }
                 && rects.map(\.h) == [0.5, 1.0 / 3, 2.0 / 3])
        } else { soft(false) }
        soft(SnapLayouts.plan(for: .maximize) == .unit(UnitRect(0, 0, 1, 1)))
        soft(SnapLayouts.plan(for: .fillToggle) == nil)
        // Every rect lies within the unit square.
        for a in snap {
            var rects: [UnitRect] = []
            switch SnapLayouts.plan(for: a) {
            case .unit(let r)?: rects = [r]
            case .cycle(_, let rs)?: rects = rs
            case nil: break
            }
            for r in rects { soft(r.x >= 0 && r.y >= 0 && r.x + r.w <= 1.0000001 && r.y + r.h <= 1.0000001 && r.w > 0 && r.h > 0) }
        }
        expect(ok)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ActionRegressionTests: Suite {
    static var tests: [Test<ActionRegressionTests>] { [
        ("testRawValuesAreStable", ActionRegressionTests.testRawValuesAreStable),
        ("testNumberedActionMappings", ActionRegressionTests.testNumberedActionMappings),
        ("testPredicatesPartitionEveryCase", ActionRegressionTests.testPredicatesPartitionEveryCase),
        ("testEveryDefaultParsesAndIsUniqueWithExpectedModifiers", ActionRegressionTests.testEveryDefaultParsesAndIsUniqueWithExpectedModifiers),
        ("testSnapLayoutPlans", ActionRegressionTests.testSnapLayoutPlans),
    ] }
}

struct UndoRemovedTests {
    func testNoUndoActionOrShortcut() {
        expect(Action(rawValue: "snap.undo") == nil)
        expect(!Action.allCases.contains { $0.defaultShortcut == "ctrl+alt+delete" })
        expect(!AppConfiguration.defaultBindings.keys.contains("snap.undo"))
    }

    func testOldConfigWithUndoIsReported() {
        var c = AppConfiguration()
        c.bindings["snap.undo"] = "ctrl+alt+delete"
        expect(c.validate() == ["unknown action \"snap.undo\""])
    }

    func testHelpSheetHasNoUndoRow() {
        let b = Dictionary(uniqueKeysWithValues: AppConfiguration().resolvedBindings().bindings)
        let rows = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: false), gestures: true).flatMap(\.rows)
        expect(!rows.contains { $0.text.lowercased().contains("undo") })
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension UndoRemovedTests: Suite {
    static var tests: [Test<UndoRemovedTests>] { [
        ("testNoUndoActionOrShortcut", UndoRemovedTests.testNoUndoActionOrShortcut),
        ("testOldConfigWithUndoIsReported", UndoRemovedTests.testOldConfigWithUndoIsReported),
        ("testHelpSheetHasNoUndoRow", UndoRemovedTests.testHelpSheetHasNoUndoRow),
    ] }
}
