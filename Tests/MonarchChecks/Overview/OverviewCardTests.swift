import CoreGraphics
import Foundation
import MonarchCore

struct CardBitmapTests {
    let layout = OverviewModel.layout(cardCount: 3, size: CGSize(width: 1280, height: 800))

    func testBitmapCoversOnlyDrawnRows() {
        let card = layout.cardFrames[0].height
        let h0 = OverviewModel.contentHeight(rows: 0, more: 0, cardHeight: card, layout: layout)
        let h3 = OverviewModel.contentHeight(rows: 3, more: 0, cardHeight: card, layout: layout)
        expect(h0 >= layout.rowsTop && h0 < card)
        expect(h3 >= layout.rowsTop + 3 * layout.rowHeight && h3 < card)
        expect(OverviewModel.contentHeight(rows: 3, more: 2, cardHeight: card, layout: layout) > h3)   // room for "+N more"
    }

    func testNeverTallerThanTheCard() {
        let card = layout.cardFrames[0].height
        expect(OverviewModel.contentHeight(rows: 100, more: 5, cardHeight: card, layout: layout) == card)
        expect(OverviewModel.contentHeight(rows: layout.maxRows, more: 1, cardHeight: card, layout: layout) <= card)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension CardBitmapTests: Suite {
    static var tests: [Test<CardBitmapTests>] { [
        ("testBitmapCoversOnlyDrawnRows", CardBitmapTests.testBitmapCoversOnlyDrawnRows),
        ("testNeverTallerThanTheCard", CardBitmapTests.testNeverTallerThanTheCard),
    ] }
}

/// Minimized windows, windows of hidden apps, on another Space or off every screen showed on no
/// card. The overview's bottom strip lists them; every one must be reachable.
struct OthersStripTests {
    let size = CGSize(width: 1280, height: 800)

    func testNothingToShowKeepsTheGrid() {
        expect(OverviewModel.othersLayout(count: 0, size: size) == nil)
    }

    func testOneRowThenTwoInsideTheScreen() {
        let one = OverviewModel.othersLayout(count: 2, size: size)!
        let two = OverviewModel.othersLayout(count: 6, size: size)!
        expect(one.tiles.count == 2 && one.more == nil && one.pages == 1)
        expect(two.tiles.count == 6 && two.strip.height > one.strip.height && two.reserve > one.reserve)
        for l in [one, two] {
            expect(l.strip.minX >= 44 && l.strip.maxX <= size.width - 44 + 0.5 && l.strip.maxY <= size.height - 44 + 0.5)
            expect(l.tiles.allSatisfy { l.strip.contains($0) })
        }
    }

    func testEveryWindowReachableByPaging() {
        let count = 23
        let l0 = OverviewModel.othersLayout(count: count, size: size)!
        expect(l0.more != nil && l0.pages > 1)
        var seen = Set<Int>()
        for p in 0..<l0.pages {
            let l = OverviewModel.othersLayout(count: count, size: size, page: p)!
            expect(l.more.map { m in !l.tiles.contains { $0.intersects(m) } } ?? false)
            seen.formUnion(l.first..<(l.first + l.tiles.count))
        }
        expect(seen == Set(0..<count))
        // Past the last page it wraps around to the first.
        expect(OverviewModel.othersLayout(count: count, size: size, page: l0.pages)!.first == 0)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OthersStripTests: Suite {
    static var tests: [Test<OthersStripTests>] { [
        ("testNothingToShowKeepsTheGrid", OthersStripTests.testNothingToShowKeepsTheGrid),
        ("testOneRowThenTwoInsideTheScreen", OthersStripTests.testOneRowThenTwoInsideTheScreen),
        ("testEveryWindowReachableByPaging", OthersStripTests.testEveryWindowReachableByPaging),
    ] }
}
