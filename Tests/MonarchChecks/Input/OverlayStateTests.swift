import CoreGraphics
import Foundation
import MonarchCore

/// The overlays' shared pure parts: the search field, the click guard, key codes, the
/// overview's scroll / selection / strip state, and a window's home display.
struct OverlayStateTests {
    func testSearchFieldTypingEditingAndSelectAll() {
        var f = SearchField()
        expect(f.handle(.type("pu")) == .text && f.query == "pu")
        expect(f.handle(.type("ll")) == .text && f.query == "pull")
        expect(f.handle(.backspace(command: false, option: false)) == .text && f.query == "pul")
        expect(f.handle(.backspace(command: false, option: true)) == .text && f.query == "")
        expect(f.handle(.backspace(command: false, option: false)) == .none)          // nothing to delete
        // ⌘A on an empty field does nothing; on text it selects, and typing replaces it.
        expect(f.handle(.selectAll) == .none && !f.selected)
        _ = f.handle(.type("git"))
        expect(f.handle(.selectAll) == .selection && f.selected)
        expect(f.handle(.selectAll) == .none)                                          // already selected
        expect(f.handle(.type("s")) == .text && f.query == "s" && !f.selected)
        // ⌫ on a selection clears it all; another key ends the selection without a change.
        _ = f.handle(.type("tuff"))
        _ = f.handle(.selectAll)
        expect(f.handle(.backspace(command: false, option: false)) == .text && f.query == "")
        _ = f.handle(.type("abc"))
        _ = f.handle(.selectAll)
        expect(f.endSelection() == .selection && !f.selected && f.query == "abc")
        expect(f.endSelection() == .none)
        expect(f.set("") && f.isEmpty && !f.set(""))
        // Typing the same text over a selection of it changes only the highlight.
        _ = f.handle(.type("a"))
        _ = f.handle(.selectAll)
        expect(f.handle(.type("a")) == .selection && f.query == "a")
    }

    func testClickGuardIgnoresOpeningAndSwipeEnd() {
        var g = ClickGuard()
        g.opened(at: 10)
        expect(g.isGuarded(now: 10.2) && !g.isGuarded(now: 10.5))                      // just opened
        g.gesture(active: true, now: 11)
        expect(g.isGuarded(now: 12))                                                   // fingers still down
        g.gesture(active: false, now: 13, seconds: 0.35)
        expect(g.isGuarded(now: 13.2) && !g.isGuarded(now: 13.4))                      // the tap after the swipe
    }

    func testKeyCodesForDigits() {
        expect((1...10).allSatisfy { n in [18, 19, 20, 21, 23, 22, 26, 28, 25, 29].map { KeyCodes.workspace(forKeyCode: $0) }[n - 1] == n })
        expect(KeyCodes.workspace(forKeyCode: KeyCodes.space) == nil && KeyCodes.workspace(forKeyCode: KeyCodes.a) == nil)
    }

    private func screen(_ wins: [[UInt32]], uuid: String = "d1", rows: Int = 3) -> OverviewState.Screen {
        let cards = wins.enumerated().map { OverviewModel.Card(workspace: $0.offset + 1, isPlus: false, isActive: $0.offset == 0, windows: $0.element) }
        // maxRows from a layout of the right height: a card of 64 + rows * 40 points.
        let l = OverviewModel.Layout(cols: 2, cardFrames: [], rowHeight: 40, rowsTop: 56, maxRows: rows)
        return OverviewState.Screen(uuid: uuid, cards: cards, layout: l)
    }

    func testScrollClampsAndKeepsTheSelectedWindow() {
        var s = OverviewState()
        s.load([screen([[1, 2, 3, 4, 5, 6], [7]])])
        expect(s.screens[0].shownRows == [2, 1])                                        // 6 windows, 3 rows: 2 + the "+N more" line
        expect(OverviewState.shownRows(s.screens[0].cards, maxRows: 0) == [0, 0])
        expect(s.visibleWindows(0, 0) == [1, 2] && s.offset(0, 0) == 0)
        s.selection = .init(screen: 0, card: 0, row: 2)                                 // on window 2
        expect(s.scrollCard(0, 0, by: 1))
        expect(s.visibleWindows(0, 0) == [2, 3] && s.selection.row == 1)                // still window 2
        expect(s.scrollCard(0, 0, by: 100) && s.offset(0, 0) == 4)                      // clamped to the end
        expect(!s.scrollCard(0, 0, by: 1) && s.offset(0, 0) == 4)
        expect(s.scrollCard(0, 0, by: -100, keepWindow: false) && s.offset(0, 0) == 0)
        // A card that fits has nothing to scroll.
        expect(!s.scrollCard(0, 1, by: 1))
        s.resetScroll()
        expect(s.offset(0, 0) == 0)
    }

    func testFindScrollsToTheWindowAndSelectionValidity() {
        var s = OverviewState()
        s.load([screen([[1, 2, 3, 4, 5, 6], [7, 8]])])
        expect(s.find(5) == .init(screen: 0, card: 0, row: 2) && s.offset(0, 0) == 3)    // scrolled so 5 is the last row shown
        expect(s.find(1) == .init(screen: 0, card: 0, row: 1) && s.offset(0, 0) == 0)
        expect(s.find(8) == .init(screen: 0, card: 1, row: 2))
        expect(s.find(99) == nil)
        expect(s.isValid(.init(screen: 0, card: 1, row: 2)) && !s.isValid(.init(screen: 0, card: 1, row: 3)))
        expect(!s.isValid(.init(screen: 1, card: 0, row: 0)) && !s.isValid(.init(screen: 0, card: 2, row: 0)))
        s.selection = .init(screen: 0, card: 0, row: 2)
        expect(s.selectedWindow() == 2)
        s.selection.row = 0
        expect(s.selectedWindow() == nil)
    }

    func testFirstMatchPrefersTheMouseScreen() {
        var s = OverviewState()
        s.load([screen([[], [1]], uuid: "a"), screen([[2], []], uuid: "b")])
        expect(s.firstMatch(preferring: nil) == .init(screen: 0, card: 1, row: 1))
        expect(s.firstMatch(preferring: 1) == .init(screen: 1, card: 0, row: 1))
        s.load([screen([[]])])
        expect(s.firstMatch(preferring: 0) == nil)
    }

    func testStripPagingAndCarryTarget() {
        var s = OverviewState()
        expect(s.selectStrip(7, count: 10, perPage: 3) && s.stripSel == 7 && s.stripPage == 2)
        expect(!s.selectStrip(10, count: 10, perPage: 3) && !s.selectStrip(0, count: 10, perPage: 0))
        expect(OverviewState.clampStrip(9, count: 4) == 3 && OverviewState.clampStrip(2, count: 0) == nil && OverviewState.clampStrip(nil, count: 4) == nil)
        // Cards in two columns, two rows; a tile under the left column goes to the lower left card.
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 120, y: 0, width: 100, height: 100),
                      CGRect(x: 0, y: 120, width: 100, height: 100), CGRect(x: 120, y: 120, width: 100, height: 100)]
        expect(OverviewState.carryTarget(tile: CGRect(x: 20, y: 300, width: 40, height: 40), cardFrames: frames) == 2)
        // Right of every card's column but the last: the nearest centre.
        expect(OverviewState.carryTarget(tile: CGRect(x: 300, y: 300, width: 20, height: 40), cardFrames: frames) == 1)
        expect(OverviewState.carryTarget(tile: .zero, cardFrames: []) == nil)
    }

    func testLayoutNeverHasNegativeCards() {
        for h in [60, 120, 200] {
            let l = OverviewModel.layout(cardCount: 7, size: CGSize(width: 300, height: CGFloat(h)))
            expect(l.cardFrames.allSatisfy { $0.width >= 0 && $0.height >= 0 } && l.maxRows >= 0)
        }
    }

    func testWindowHomeFollowsMinimizedOriginThenParkThenFrame() {
        let a = Display(id: 1, name: "A", isBuiltin: false, frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                        visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800), uuid: "a")
        let b = Display(id: 2, name: "B", isBuiltin: true, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800),
                        visibleFrame: CGRect(x: 1000, y: 0, width: 1000, height: 800), uuid: "b")
        let onA = CGRect(x: 100, y: 100, width: 200, height: 200)
        let park = ParkedWindow(ws: 2, scr: "b", x: 0, y: 0, w: 10, h: 10, z: 1)
        expect(WindowHome.display(origin: .init(scr: "b", ws: 3), parked: nil, frame: onA, in: [a, b])?.uuid == "b")
        expect(WindowHome.display(origin: .init(scr: "gone", ws: 3), parked: nil, frame: onA, in: [a, b])?.uuid == "a")   // falls to the frame
        expect(WindowHome.display(origin: nil, parked: park, frame: onA, in: [a, b])?.uuid == "b")
        expect(WindowHome.display(origin: nil, parked: ParkedWindow(ws: 1, scr: "gone", x: 0, y: 0, w: 1, h: 1, z: 1), frame: onA, in: [a, b]) == nil)
        expect(WindowHome.display(origin: nil, parked: nil, frame: nil, in: [a, b]) == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OverlayStateTests: Suite {
    static var tests: [Test<OverlayStateTests>] { [
        ("testSearchFieldTypingEditingAndSelectAll", OverlayStateTests.testSearchFieldTypingEditingAndSelectAll),
        ("testClickGuardIgnoresOpeningAndSwipeEnd", OverlayStateTests.testClickGuardIgnoresOpeningAndSwipeEnd),
        ("testKeyCodesForDigits", OverlayStateTests.testKeyCodesForDigits),
        ("testScrollClampsAndKeepsTheSelectedWindow", OverlayStateTests.testScrollClampsAndKeepsTheSelectedWindow),
        ("testFindScrollsToTheWindowAndSelectionValidity", OverlayStateTests.testFindScrollsToTheWindowAndSelectionValidity),
        ("testFirstMatchPrefersTheMouseScreen", OverlayStateTests.testFirstMatchPrefersTheMouseScreen),
        ("testStripPagingAndCarryTarget", OverlayStateTests.testStripPagingAndCarryTarget),
        ("testLayoutNeverHasNegativeCards", OverlayStateTests.testLayoutNeverHasNegativeCards),
        ("testWindowHomeFollowsMinimizedOriginThenParkThenFrame", OverlayStateTests.testWindowHomeFollowsMinimizedOriginThenParkThenFrame),
    ] }
}
