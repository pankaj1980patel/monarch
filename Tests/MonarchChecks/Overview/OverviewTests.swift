import CoreGraphics
import Foundation
import MonarchCore

struct OverviewTests {
    func testCardsActivePlusAndOrder() {
        let cards = OverviewModel.cards(active: 2, visible: [10, 11], parked: [(20, 1, 2), (21, 1, 1), (30, 4, 1)])
        expect(cards.map(\.workspace) == [1, 2, 4, 3])                 // 1, 2, 4, then "+" = first free (3)
        expect(cards[0].windows == [21, 20])                            // parked: top-most (lowest z) first
        expect(cards[1].isActive && cards[1].windows == [10, 11])
        expect(cards.last!.isPlus && cards.last!.windows.isEmpty)
        // An empty active workspace still gets a card.
        let empty = OverviewModel.cards(active: 5, visible: [], parked: [])
        expect(empty.map(\.workspace) == [5, 1] && empty[0].isActive && empty[1].isPlus)
        // All ten used: no "+" card.
        let full = OverviewModel.cards(active: 1, visible: [1], parked: (2...10).map { (UInt32($0), $0, 1) })
        expect(full.count == 10 && !full.contains { $0.isPlus })
    }

    func testLayoutColumnsAndFit() {
        let wide = OverviewModel.layout(cardCount: 5, size: CGSize(width: 2560, height: 1440))
        expect(wide.cols == 4 && wide.cardFrames.count == 5)
        expect(wide.cardFrames.allSatisfy { $0.height <= 460 && $0.minX >= 44 && $0.maxX <= 2560 - 44 + 0.5 })
        let small = OverviewModel.layout(cardCount: 5, size: CGSize(width: 1440, height: 900))
        expect(small.cols == 3 && small.cardFrames[3].minY > small.cardFrames[0].maxY)
        expect(small.maxRows >= 1)
        expect(OverviewModel.layout(cardCount: 2, size: CGSize(width: 2560, height: 1440)).cols == 2)
    }

    func testSelectionMoves() {
        typealias S = OverviewModel.Selection
        let cards = [5, 2], rows = [[0, 3, 1, 0, 0], [2, 0]], cols = [3, 2]
        // → past the last card continues onto the next screen.
        expect(OverviewModel.move(S(screen: 0, card: 4, row: 0), dx: 1, dy: 0, cards: cards, rows: rows, cols: cols) == S(screen: 1, card: 0, row: 0))
        expect(OverviewModel.move(S(screen: 1, card: 0, row: 0), dx: -1, dy: 0, cards: cards, rows: rows, cols: cols) == S(screen: 0, card: 4, row: 0))
        // ↓ through rows, then to the card below.
        expect(OverviewModel.move(S(screen: 0, card: 1, row: 0), dx: 0, dy: 1, cards: cards, rows: rows, cols: cols) == S(screen: 0, card: 1, row: 1))
        expect(OverviewModel.move(S(screen: 0, card: 1, row: 3), dx: 0, dy: 1, cards: cards, rows: rows, cols: cols) == S(screen: 0, card: 4, row: 0))
        // ↑ from a card's top goes to the card above, onto its last row.
        expect(OverviewModel.move(S(screen: 0, card: 4, row: 0), dx: 0, dy: -1, cards: cards, rows: rows, cols: cols) == S(screen: 0, card: 1, row: 3))
        // Row clamps when moving sideways onto a card with fewer rows.
        expect(OverviewModel.move(S(screen: 0, card: 1, row: 3), dx: 1, dy: 0, cards: cards, rows: rows, cols: cols) == S(screen: 0, card: 2, row: 1))
        // Edges stay put.
        expect(OverviewModel.move(S(screen: 0, card: 0, row: 0), dx: -1, dy: 0, cards: cards, rows: rows, cols: cols) == S(screen: 0, card: 0, row: 0))
    }

}

// Every test must be listed here — a method missing from this list never runs.
extension OverviewTests: Suite {
    static var tests: [Test<OverviewTests>] { [
        ("testCardsActivePlusAndOrder", OverviewTests.testCardsActivePlusAndOrder),
        ("testLayoutColumnsAndFit", OverviewTests.testLayoutColumnsAndFit),
        ("testSelectionMoves", OverviewTests.testSelectionMoves),
    ] }
}

struct OverviewRegressionTests {
    func testCardsShapes() {
        let empty = OverviewModel.cards(active: 1, visible: [], parked: [])
        expect(empty.count == 2)
        expect(empty[0].workspace == 1 && !empty[0].isPlus && empty[0].isActive && empty[0].windows.isEmpty)
        expect(empty[1].workspace == 2 && empty[1].isPlus && !empty[1].isActive && empty[1].windows.isEmpty)
        // Active 3 with windows, parked on 1 and 5; plus card is the first free number (2), placed last.
        let c = OverviewModel.cards(active: 3, visible: [30, 31], parked: [(10, 1, 2), (11, 1, 1), (50, 5, 1)])
        expect(c.map(\.workspace) == [1, 3, 5, 2])
        expect(c.map(\.isPlus) == [false, false, false, true])
        expect(c.map(\.isActive) == [false, true, false, false])
        expect(c[0].windows == [11, 10])                   // by z, top-most first
        expect(c[1].windows == [30, 31])                   // visible order kept
        expect(c[2].windows == [50])
        expect(c[3].windows.isEmpty)
    }

    func testCardsEdgeCases() {
        // Parked windows claiming the active workspace are ignored.
        let c = OverviewModel.cards(active: 2, visible: [1], parked: [(9, 2, 1)])
        expect(c.first(where: { $0.isActive })?.windows == [1])
        // All ten used workspaces: no plus card.
        let parked = (1...10).filter { $0 != 4 }.map { (id: UInt32($0) * 10, ws: $0, z: 1) }
        let full = OverviewModel.cards(active: 4, visible: [], parked: parked)
        expect(full.count == 10 && !full.contains { $0.isPlus })
        expect(full.map(\.workspace) == Array(1...10))
        // Active workspace 9, nothing else: plus is workspace 1, placed after.
        let c9 = OverviewModel.cards(active: 9, visible: [], parked: [])
        expect(c9.map(\.workspace) == [9, 1] && c9[1].isPlus)
        // Plus card is the first empty number, not the max + 1.
        let gap = OverviewModel.cards(active: 1, visible: [1], parked: [(2, 2, 1), (3, 4, 1)])
        expect(gap.last?.workspace == 3 && gap.last?.isPlus == true)
        // Multiple windows on one parked workspace sort by z ascending.
        let z = OverviewModel.cards(active: 1, visible: [], parked: [(5, 2, 3), (6, 2, 1), (7, 2, 2)])
        expect(z.first(where: { $0.workspace == 2 })?.windows == [6, 7, 5])
    }

    func testLayoutColumnThreshold() {
        expect(OverviewModel.layout(cardCount: 5, size: CGSize(width: 1699, height: 1000)).cols == 3)
        expect(OverviewModel.layout(cardCount: 5, size: CGSize(width: 1700, height: 1000)).cols == 4)
        expect(OverviewModel.layout(cardCount: 5, size: CGSize(width: 2560, height: 1440)).cols == 4)
        // Never more columns than cards, never fewer than 1.
        expect(OverviewModel.layout(cardCount: 1, size: CGSize(width: 2560, height: 1440)).cols == 1)
        expect(OverviewModel.layout(cardCount: 2, size: CGSize(width: 2560, height: 1440)).cols == 2)
        expect(OverviewModel.layout(cardCount: 3, size: CGSize(width: 1000, height: 800)).cols == 3)
        let none = OverviewModel.layout(cardCount: 0, size: CGSize(width: 1000, height: 800))
        expect(none.cols == 1 && none.cardFrames.isEmpty)
    }

    func testLayoutFramesInsideAndCentred() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        for (cnt, size) in [(1, CGSize(width: 2560, height: 1440)), (4, CGSize(width: 1440, height: 875)),
                            (7, CGSize(width: 1920, height: 1080)), (9, CGSize(width: 2560, height: 1440)),
                            (10, CGSize(width: 1440, height: 900))] {
            let l = OverviewModel.layout(cardCount: cnt, size: size)
            let area = CGRect(origin: .zero, size: size)
            soft(l.cardFrames.count == cnt)
            soft(l.cardFrames.allSatisfy { area.contains($0) })
            soft(l.cardFrames.allSatisfy { $0.height <= 460 })
            // Horizontal centring: space left of the first card equals space right of the widest row.
            let first = l.cardFrames[0]
            let rowMaxX = l.cardFrames.prefix(l.cols).map(\.maxX).max() ?? 0
            soft(close(Double(first.minX), Double(size.width - rowMaxX), 0.001))
            // No overlaps.
            for i in 0..<l.cardFrames.count {
                for j in (i + 1)..<max(l.cardFrames.count, i + 1) { soft(!l.cardFrames[i].intersects(l.cardFrames[j])) }
            }
        }
        // Exact numbers: one card on 2560x1440.
        let one = OverviewModel.layout(cardCount: 1, size: CGSize(width: 2560, height: 1440))
        soft(one.cardFrames[0] == CGRect(x: 44, y: 92, width: 2472, height: 460))
        soft(one.rowHeight == 40 && one.rowsTop == 56 && one.maxRows == 9)
        expect(ok)
    }

    func testLayoutGridPositionsAndRows() {
        let l = OverviewModel.layout(cardCount: 9, size: CGSize(width: 1920, height: 1080))
        expect(l.cols == 4)                                  // 1920 >= 1700
        let f = l.cardFrames
        expect(f[0].minY == 92 && f[1].minY == 92 && f[3].minY == 92 && f[4].minY > f[0].maxY)
        expect(close(Double(f[4].minY - f[0].maxY), 22) && close(Double(f[1].minX - f[0].maxX), 22))
        expect(f[0].minX == f[4].minX && f[0].minX == f[8].minX)
        expect(f.allSatisfy { $0.width == f[0].width && $0.height == f[0].height })
        let l3 = OverviewModel.layout(cardCount: 9, size: CGSize(width: 1440, height: 875))
        expect(l3.cols == 3 && l3.cardFrames[3].minX == l3.cardFrames[0].minX && l3.cardFrames[3].minY > l3.cardFrames[0].maxY)
        // Very short display: rows never go negative.
        let tiny = OverviewModel.layout(cardCount: 1, size: CGSize(width: 1000, height: 150))
        expect(tiny.maxRows == 0)
        // Smaller cards fit fewer rows.
        let small = OverviewModel.layout(cardCount: 1, size: CGSize(width: 1000, height: 300))
        expect(small.maxRows == Int((small.cardFrames[0].height - 64) / 40))
    }

    func testSelectionMoves() {
        typealias S = OverviewModel.Selection
        let cards = [3], rows = [[0, 2, 1]], cols = [3]
        func mv(_ s: S, _ dx: Int, _ dy: Int) -> S { OverviewModel.move(s, dx: dx, dy: dy, cards: cards, rows: rows, cols: cols) }
        expect(mv(S(screen: 0, card: 2, row: 0), 1, 0) == S(screen: 0, card: 2, row: 0))       // edge, one screen
        expect(mv(S(screen: 0, card: 0, row: 0), -1, 0) == S(screen: 0, card: 0, row: 0))
        expect(mv(S(screen: 0, card: 0, row: 0), 0, 0) == S(screen: 0, card: 0, row: 0))
        // Row is clamped to the new card's row count when moving sideways.
        expect(mv(S(screen: 0, card: 1, row: 2), 1, 0) == S(screen: 0, card: 2, row: 1))
        expect(mv(S(screen: 0, card: 1, row: 2), -1, 0) == S(screen: 0, card: 0, row: 0))
        // Vertical walk through the card's rows, then stop (no card below).
        expect(mv(S(screen: 0, card: 1, row: 0), 0, 1) == S(screen: 0, card: 1, row: 1))
        expect(mv(S(screen: 0, card: 1, row: 1), 0, 1) == S(screen: 0, card: 1, row: 2))
        expect(mv(S(screen: 0, card: 1, row: 2), 0, 1) == S(screen: 0, card: 1, row: 2))
        expect(mv(S(screen: 0, card: 1, row: 0), 0, -1) == S(screen: 0, card: 1, row: 0))
        expect(mv(S(screen: 0, card: 1, row: 2), 0, -1) == S(screen: 0, card: 1, row: 1))
        // Invalid selection is returned unchanged.
        expect(mv(S(screen: 3, card: 0, row: 0), 1, 0) == S(screen: 3, card: 0, row: 0))
        expect(mv(S(screen: 0, card: 7, row: 0), 0, 1) == S(screen: 0, card: 7, row: 0))
    }

    func testSelectionAcrossRowsAndScreens() {
        typealias S = OverviewModel.Selection
        // Screen 0: 5 cards in 2 columns; screen 1: 3 cards; screen 2: empty.
        let cards = [5, 3, 0], rows = [[1, 0, 2, 0, 1], [1, 1, 1], []], cols = [2, 3, 1]
        func mv(_ s: S, _ dx: Int, _ dy: Int) -> S { OverviewModel.move(s, dx: dx, dy: dy, cards: cards, rows: rows, cols: cols) }
        // Down from the last row goes to the card below, row 0.
        expect(mv(S(screen: 0, card: 0, row: 1), 0, 1) == S(screen: 0, card: 2, row: 0))
        // Up from row 0 goes to the card above, landing on its last row.
        expect(mv(S(screen: 0, card: 2, row: 0), 0, -1) == S(screen: 0, card: 0, row: 1))
        expect(mv(S(screen: 0, card: 4, row: 0), 0, -1) == S(screen: 0, card: 2, row: 2))
        // Card 3 has no card below (3 + 2 = 5 is out of range).
        expect(mv(S(screen: 0, card: 3, row: 0), 0, 1) == S(screen: 0, card: 3, row: 0))
        // Right off the last card goes to the next screen's first card.
        expect(mv(S(screen: 0, card: 4, row: 1), 1, 0) == S(screen: 1, card: 0, row: 1))
        // Left off the first card of screen 1 goes to the last card of screen 0 (row clamped).
        expect(mv(S(screen: 1, card: 0, row: 1), -1, 0) == S(screen: 0, card: 4, row: 1))
        expect(mv(S(screen: 1, card: 0, row: 0), -1, 0) == S(screen: 0, card: 4, row: 0))
        // Left off the first card of the first screen: stay.
        expect(mv(S(screen: 0, card: 0, row: 1), -1, 0) == S(screen: 0, card: 0, row: 1))
        // Next screen has no cards: stay put.
        expect(mv(S(screen: 1, card: 2, row: 0), 1, 0) == S(screen: 1, card: 2, row: 0))
        // Row clamping when jumping to a card with fewer rows.
        expect(mv(S(screen: 0, card: 2, row: 2), -1, 0) == S(screen: 0, card: 1, row: 0))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OverviewRegressionTests: Suite {
    static var tests: [Test<OverviewRegressionTests>] { [
        ("testCardsShapes", OverviewRegressionTests.testCardsShapes),
        ("testCardsEdgeCases", OverviewRegressionTests.testCardsEdgeCases),
        ("testLayoutColumnThreshold", OverviewRegressionTests.testLayoutColumnThreshold),
        ("testLayoutFramesInsideAndCentred", OverviewRegressionTests.testLayoutFramesInsideAndCentred),
        ("testLayoutGridPositionsAndRows", OverviewRegressionTests.testLayoutGridPositionsAndRows),
        ("testSelectionMoves", OverviewRegressionTests.testSelectionMoves),
        ("testSelectionAcrossRowsAndScreens", OverviewRegressionTests.testSelectionAcrossRowsAndScreens),
    ] }
}

struct OverviewCloseButtonTests {
    let layout = OverviewModel.layout(cardCount: 3, size: CGSize(width: 1280, height: 800))

    func testRowButtonInsideItsRowOnly() {
        let card = layout.cardFrames[1]
        for r in 0..<max(1, layout.maxRows) {
            let b = OverviewModel.closeButton(row: r, card: card, layout: layout)
            let row = CGRect(x: card.minX + 10, y: card.minY + layout.rowsTop + CGFloat(r) * layout.rowHeight,
                             width: card.width - 20, height: layout.rowHeight - 4)
            expect(row.contains(b))
        }
    }

    func testTileButtonInsideTheTile() {
        let l = OverviewModel.othersLayout(count: 3, size: CGSize(width: 1280, height: 800))!
        expect(l.tiles.allSatisfy { $0.contains(OverviewModel.closeButton(tile: $0)) })
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OverviewCloseButtonTests: Suite {
    static var tests: [Test<OverviewCloseButtonTests>] { [
        ("testRowButtonInsideItsRowOnly", OverviewCloseButtonTests.testRowButtonInsideItsRowOnly),
        ("testTileButtonInsideTheTile", OverviewCloseButtonTests.testTileButtonInsideTheTile),
    ] }
}

/// The overview only lists used workspaces and the first free one: ⇧ + digit sends the
/// selected window to any workspace (3 when 1, 4 and the "+" for 2 show).
struct OverviewDigitTests {
    func testDigitKeyCodes() {
        let top = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        expect(top.map { KeyCodes.workspace(forKeyCode: $0) } == (1...10).map { Optional($0) })
        let pad = [83, 84, 85, 86, 87, 88, 89, 91, 92, 82]
        expect(pad.map { KeyCodes.workspace(forKeyCode: $0) } == (1...10).map { Optional($0) })
        expect(KeyCodes.workspace(forKeyCode: 0) == nil)      // A
        expect(KeyCodes.workspace(forKeyCode: 49) == nil)     // Space
    }

    func testShiftDigitSendsSelectedWindow() {
        expect(OverviewModel.digitAction(keyCode: 20, shift: true, carrying: false, windowSelected: true) == .send(3))
        expect(OverviewModel.digitAction(keyCode: 20, shift: false, carrying: true, windowSelected: true) == .send(3))
        expect(OverviewModel.digitAction(keyCode: 29, shift: true, carrying: false, windowSelected: true) == .send(10))
        // Plain digit, or no window selected (a card): show that workspace.
        expect(OverviewModel.digitAction(keyCode: 20, shift: false, carrying: false, windowSelected: true) == .show(3))
        expect(OverviewModel.digitAction(keyCode: 20, shift: true, carrying: false, windowSelected: false) == .show(3))
        expect(OverviewModel.digitAction(keyCode: 0, shift: true, carrying: false, windowSelected: true) == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OverviewDigitTests: Suite {
    static var tests: [Test<OverviewDigitTests>] { [
        ("testDigitKeyCodes", OverviewDigitTests.testDigitKeyCodes),
        ("testShiftDigitSendsSelectedWindow", OverviewDigitTests.testShiftDigitSendsSelectedWindow),
    ] }
}
