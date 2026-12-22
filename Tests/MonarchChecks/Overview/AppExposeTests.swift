import CoreGraphics
import Foundation
import MonarchCore

/// Monarch's own App Exposé: card order, grid, keyboard, the swipe setting.
struct AppExposeTests {
    func testSearchMatchesEveryWordAnyCase() {
        let f = ["Safari", "Pull request #12 — GitHub", "Workspace 2 (hidden)"]
        expect(AppExposeModel.matches("", f))
        expect(AppExposeModel.matches("github", f))
        expect(AppExposeModel.matches("pull  GITHUB", f))            // every word, any order, any case
        expect(AppExposeModel.matches("workspace 2", f))             // the place counts too
        expect(!AppExposeModel.matches("github gitlab", f))
        expect(AppExposeModel.matches("resume", ["Résumé.pdf"]))      // accents ignored
        // ⌥⌫ deletes the last word (and the spaces after it), ⌘⌫ everything.
        expect(AppExposeModel.deletingWord("pull git") == "pull ")
        expect(AppExposeModel.deletingWord("pull git  ") == "pull ")
        expect(AppExposeModel.deletingWord("pull") == "")
        expect(AppExposeModel.editSearch("pull git", keyCode: 51, command: true, option: false) == "")
        expect(AppExposeModel.editSearch("pull git", keyCode: 51, command: false, option: true) == "pull ")
        expect(AppExposeModel.editSearch("pull git", keyCode: 51, command: false, option: false) == "pull gi")
        // ⌘A selects it all: ⌫ (any kind) clears it, typing replaces it.
        expect(AppExposeModel.editSearch("pull git", selected: true, keyCode: 51, command: false, option: true) == "")
        expect(AppExposeModel.typeInSearch("pull git", selected: true, "s") == "s")
        expect(AppExposeModel.typeInSearch("pull git", selected: false, "s") == "pull gits")
        expect(AppExposeModel.editSearch("pull git", keyCode: 13, command: true, option: false) == nil)
    }

    func testOrderIsRecentFirstMinimizedLast() {
        let o = AppExposeModel.order(windows: [5, 3, 9, 7], mru: [9, 42, 3], minimized: [3])
        expect(o == [9, 5, 7, 3])                                   // 42 isn't the app's; 3 is minimized
        expect(AppExposeModel.order(windows: [], mru: [1], minimized: []) == [])
    }

    func testCardsGoByWorkspaceRecentFirstWithinOne() {
        // Recent order 9, 5, 7, 4, 3, 8; 3 and 8 minimized (from 2 and 1); 4 in the scratchpad.
        let P = AppExposeModel.Place.init(display:workspace:)
        let ws: [UInt32: AppExposeModel.Place] = [9: P(0, 3), 5: P(0, 1), 7: P(0, 3), 3: P(0, 2), 8: P(0, 1)]
        let o = AppExposeModel.byWorkspace([9, 5, 7, 4, 3, 8], place: { ws[$0] }, minimized: [3, 8])
        expect(o == [5, 9, 7, 4, 8, 3])
        expect(AppExposeModel.byWorkspace([], place: { _ in P(0, 1) }, minimized: []) == [])
        // Workspace numbers are per display: this display's cards first, then the other's.
        let two: [UInt32: AppExposeModel.Place] = [1: P(1, 1), 2: P(0, 2), 3: P(0, 1)]
        expect(AppExposeModel.byWorkspace([1, 2, 3], place: { two[$0] }, minimized: []) == [3, 2, 1])
    }

    func testStartsOnTheWindowUsedBeforeLikeCmdTab() {
        expect(AppExposeModel.start(recent: [4, 7, 2], focused: 4, minimized: []) == 7)
        expect(AppExposeModel.start(recent: [4, 7, 2], focused: 9, minimized: []) == 4)    // focus is in another app
        expect(AppExposeModel.start(recent: [4, 7], focused: 4, minimized: [7]) == 4)       // the one before is minimized
        expect(AppExposeModel.start(recent: [4], focused: 4, minimized: []) == 4)
        expect(AppExposeModel.start(recent: [], focused: 4, minimized: []) == nil)
    }

    func testAppsForTabAreRecentFirst() {
        let pidOf: [UInt32: Int32] = [1: 100, 2: 200, 3: 100]
        let apps = AppExposeModel.apps(mru: [3, 2, 1], appOf: { pidOf[$0] }, others: [300, 100])
        expect(apps == [100, 200, 300])
        expect(AppExposeModel.app(after: 100, step: 1, in: apps) == 200)
        expect(AppExposeModel.app(after: 100, step: -1, in: apps) == 300)     // wraps
        expect(AppExposeModel.app(after: 100, step: 1, in: [100]) == nil)     // no other app
    }

    func testLayoutFitsAndIsCentred() {
        let size = CGSize(width: 1440, height: 900)
        let mixes: [[CGFloat]] = [[1.6], [1.6, 0.8], [2.4, 1, 1.6], [1.6, 1.6, 1.6, 1.6, 1.6], Array(repeating: 1.5, count: 13),
                                  (0..<30).map { CGFloat(0.6 + Double($0 % 5) * 0.5) }, Array(repeating: 1.6, count: 60)]
        for aspects in mixes {
            let l = AppExposeModel.layout(aspects: aspects, size: size)
            expect(l.tiles.count == aspects.count && l.previews.count == aspects.count)
            expect(l.rows.flatMap { Array($0) } == Array(0..<aspects.count))          // every window once, in order
            for (i, t) in l.tiles.enumerated() {
                expect(t.minX >= AppExposeModel.margin - 1 && t.maxX <= size.width - AppExposeModel.margin + 1)
                expect(t.minY >= AppExposeModel.top - 1 && t.maxY <= size.height - AppExposeModel.margin + 1)
                let p = l.previews[i]
                expect(abs(p.width / p.height - aspects[i]) < 0.05)                    // proportions kept
                expect(p.minY == t.minY && t.height == p.height + AppExposeModel.label)
            }
            for i in l.tiles.indices { for j in l.tiles.indices where j > i { expect(!l.tiles[i].intersects(l.tiles[j])) } }
            // All windows of a row are the same height.
            for row in l.rows { expect(Set(row.map { l.previews[$0].height }).count == 1) }
        }
        let one = AppExposeModel.layout(aspects: [1.6], size: size)
        expect(abs(one.tiles[0].midX - size.width / 2) < 1)
        expect(one.previews[0].height <= (size.height - AppExposeModel.top - AppExposeModel.margin) * AppExposeModel.maxRowShare + 1)
        expect(AppExposeModel.layout(aspects: [], size: size).tiles.isEmpty)
        // Proportions: unknown size gets a typical one; extremes are bounded.
        expect(AppExposeModel.aspect(nil) == 1.6 && AppExposeModel.aspect(CGSize(width: 5000, height: 100)) == 3.2)
    }

    func testArrowKeys() {
        // Five equal windows that end up in two rows.
        let l = AppExposeModel.layout(aspects: Array(repeating: 1.6, count: 5), size: CGSize(width: 1440, height: 900))
        expect(l.rows.count == 2)
        let last = 4
        expect(AppExposeModel.move(0, dx: -1, dy: 0, in: l) == 0)
        expect(AppExposeModel.move(l.rows[0].upperBound - 1, dx: 1, dy: 0, in: l) == l.rows[1].lowerBound)   // reading order
        expect(AppExposeModel.move(last, dx: 1, dy: 0, in: l) == last)
        expect(l.rows[1].contains(AppExposeModel.move(0, dx: 0, dy: 1, in: l)))                             // row below
        expect(l.rows[0].contains(AppExposeModel.move(last, dx: 0, dy: -1, in: l)))
        expect(AppExposeModel.move(0, dx: 0, dy: -1, in: l) == 0)                                          // top row: stays
        // ↓ lands on the window nearest across.
        let below = AppExposeModel.move(0, dx: 0, dy: 1, in: l)
        let nearest = l.rows[1].min { abs(l.tiles[$0].midX - l.tiles[0].midX) < abs(l.tiles[$1].midX - l.tiles[0].midX) }
        expect(below == nearest)
    }

    func testMiniMapKeepsProportions() {
        let m = AppExposeModel.miniMap(display: CGSize(width: 2000, height: 1000),
                                       window: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                       in: CGRect(x: 0, y: 0, width: 100, height: 100))
        expect(m.screen == CGRect(x: 0, y: 25, width: 100, height: 50))
        expect(m.window == CGRect(x: 0, y: 25, width: 50, height: 50))
        let off = AppExposeModel.miniMap(display: CGSize(width: 100, height: 100), window: CGRect(x: 500, y: 0, width: 10, height: 10),
                                         in: CGRect(x: 0, y: 0, width: 10, height: 10))
        expect(off.window == .zero)                                  // off its display: no rect
    }

    func testShortcutAndSwipeSetting() throws {
        expect(Action(rawValue: "appExpose.toggle") == .toggleAppExpose)
        expect(Shortcut(Action.toggleAppExpose.defaultShortcut) == Shortcut("alt+cmd+shift+space"))
        expect(AppConfiguration().validate().isEmpty)                 // no clash with another default
        expect(GestureConfig().appExpose == .monarch)
        let dock = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"appExpose": "dock"}"#.utf8))
        expect(dock.appExpose == .dock)
        let old = try JSONDecoder().decode(GestureConfig.self, from: Data("{}".utf8))
        expect(old.appExpose == .monarch)                             // files without it
        // The template documents it, and the shortcut sheet lists the key.
        expect(ConfigTemplate.render([:]).contains("\"appExpose\""))
        expect(ConfigTemplate.render([:]).contains("\"appExposePreviews\""))
        expect(AppConfiguration().appExposePreviews)
        let off = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"appExposePreviews": false}"#.utf8))
        expect(!off.appExposePreviews)
        let rows = HelpSheet.sections(bindings: [.toggleAppExpose: Shortcut("alt+cmd+shift+space")!],
                                      states: .init(cross: false, hover: false), gestures: true).flatMap(\.rows)
        expect(rows.contains { $0.text.hasPrefix("App Exposé") })
        expect(ShortcutCatalog.groups.flatMap(\.items).contains { $0.action == .toggleAppExpose })
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension AppExposeTests: Suite {
    static var tests: [Test<AppExposeTests>] { [
        ("testSearchMatchesEveryWordAnyCase", AppExposeTests.testSearchMatchesEveryWordAnyCase),
        ("testOrderIsRecentFirstMinimizedLast", AppExposeTests.testOrderIsRecentFirstMinimizedLast),
        ("testCardsGoByWorkspaceRecentFirstWithinOne", AppExposeTests.testCardsGoByWorkspaceRecentFirstWithinOne),
        ("testStartsOnTheWindowUsedBeforeLikeCmdTab", AppExposeTests.testStartsOnTheWindowUsedBeforeLikeCmdTab),
        ("testAppsForTabAreRecentFirst", AppExposeTests.testAppsForTabAreRecentFirst),
        ("testLayoutFitsAndIsCentred", AppExposeTests.testLayoutFitsAndIsCentred),
        ("testArrowKeys", AppExposeTests.testArrowKeys),
        ("testMiniMapKeepsProportions", AppExposeTests.testMiniMapKeepsProportions),
        ("testShortcutAndSwipeSetting", AppExposeTests.testShortcutAndSwipeSetting),
    ] }
}

struct AppExposeTriggerTests {
    func testVerifyWaitIsLongEnoughForASlowDock() {
        // 0.25 s fired the fallback while the Dock was still opening App Exposé.
        expect(AppExposeTrigger.verifyDelay >= 0.5)
    }

    func testFallbackIsRememberedAndForgotten() {
        var t = AppExposeTrigger()
        expect(t.route == .dock)
        t.fallbackWorked()
        expect(t.route == .shortcut)                               // straight to the shortcut, no wait
        t.shortcutFailed()
        expect(t.route == .dock)
    }

    func testDockIsReadOnlyWhenItsStateIsUnknown() {
        expect(!AppExposeTrigger.needsDockRead(stateKnown: true, watching: true))   // every swipe used to read it
        expect(AppExposeTrigger.needsDockRead(stateKnown: false, watching: true))
        expect(AppExposeTrigger.needsDockRead(stateKnown: true, watching: false))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension AppExposeTriggerTests: Suite {
    static var tests: [Test<AppExposeTriggerTests>] { [
        ("testVerifyWaitIsLongEnoughForASlowDock", AppExposeTriggerTests.testVerifyWaitIsLongEnoughForASlowDock),
        ("testFallbackIsRememberedAndForgotten", AppExposeTriggerTests.testFallbackIsRememberedAndForgotten),
        ("testDockIsReadOnlyWhenItsStateIsUnknown", AppExposeTriggerTests.testDockIsReadOnlyWhenItsStateIsUnknown),
    ] }
}
