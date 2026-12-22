import CoreGraphics
import Foundation
import MonarchCore

struct ArrangeTests {
    func testColumnCounts() {
        expect(ArrangeLayout.columnCounts(0) == [])
        expect(ArrangeLayout.columnCounts(1) == [1])
        expect(ArrangeLayout.columnCounts(2) == [1, 1])
        expect(ArrangeLayout.columnCounts(3) == [1, 2])      // big left + 2 stacked
        expect(ArrangeLayout.columnCounts(4) == [2, 2])
        expect(ArrangeLayout.columnCounts(5) == [1, 2, 2])
        expect(ArrangeLayout.columnCounts(7) == [2, 2, 3])
        expect(ArrangeLayout.columnCounts(9) == [3, 3, 3])
        expect(ArrangeLayout.columnCounts(12).reduce(0, +) == 12)
    }

    func testFramesTileExactly() {
        let area = lg.visibleFrame
        for n in 1...12 {
            let f = ArrangeLayout.frames(count: n, in: area)
            expect(f.count == n)
            let total = f.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
            expect(abs(total - area.width * area.height) < 1)                 // no gaps
            for i in 0..<f.count { for j in (i + 1)..<f.count { expect(f[i].intersection(f[j]).isEmpty || f[i].intersection(f[j]).width * f[i].intersection(f[j]).height == 0) } }
            expect(f.allSatisfy { area.contains($0) })
        }
        // Front-most window gets the biggest slot.
        let three = ArrangeLayout.frames(count: 3, in: area)
        expect(three[0].height == area.height && three[1].height < area.height)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ArrangeTests: Suite {
    static var tests: [Test<ArrangeTests>] { [
        ("testColumnCounts", ArrangeTests.testColumnCounts),
        ("testFramesTileExactly", ArrangeTests.testFramesTileExactly),
    ] }
}

struct ArrangeRegressionTests {
    func testColumnCountsTable() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        let table: [Int: [Int]] = [1: [1], 2: [1, 1], 3: [1, 2], 4: [2, 2], 5: [1, 2, 2], 6: [2, 2, 2],
                                   7: [2, 2, 3], 8: [2, 3, 3], 9: [3, 3, 3]]
        for (n, counts) in table { soft(ArrangeLayout.columnCounts(n) == counts) }
        soft(ArrangeLayout.columnCounts(0).isEmpty && ArrangeLayout.columnCounts(-3).isEmpty)
        for n in 1...30 {
            let c = ArrangeLayout.columnCounts(n)
            soft(c.reduce(0, +) == n && c == c.sorted() && c.max()! - c.min()! <= 1)
        }
        expect(ok)
    }

    func testFramesTileOddAreaWithoutGaps() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        let area = CGRect(x: 7, y: 13, width: 1001, height: 777)
        for n in 1...12 {
            let f = ArrangeLayout.frames(count: n, in: area)
            soft(f.count == n)
            soft(f.allSatisfy { area.contains($0) && $0.width > 0 && $0.height > 0 })
            soft(f.reduce(0) { $0 + $1.width * $1.height } == area.width * area.height)
            for i in 0..<n {
                for j in (i + 1)..<max(n, i + 1) {
                    let x = f[i].intersection(f[j])
                    soft(x.isNull || x.width * x.height == 0)
                }
            }
            // The front-most window gets the biggest slot (to within rounding).
            let a0 = f[0].width * f[0].height
            soft(f.allSatisfy { $0.width * $0.height <= a0 + 1000 })
        }
        soft(ArrangeLayout.frames(count: 0, in: area).isEmpty)
        soft(ArrangeLayout.frames(count: -1, in: area).isEmpty)
        soft(ArrangeLayout.frames(count: 1, in: area) == [area])
        // 3 windows: big left, two stacked right.
        let t = ArrangeLayout.frames(count: 3, in: CGRect(x: 0, y: 0, width: 1000, height: 800))
        soft(t[0] == CGRect(x: 0, y: 0, width: 500, height: 800))
        soft(t[1] == CGRect(x: 500, y: 0, width: 500, height: 400) && t[2] == CGRect(x: 500, y: 400, width: 500, height: 400))
        // 2 windows: halves in order, left first.
        let two = ArrangeLayout.frames(count: 2, in: CGRect(x: 0, y: 0, width: 1000, height: 800))
        soft(two == [CGRect(x: 0, y: 0, width: 500, height: 800), CGRect(x: 500, y: 0, width: 500, height: 800)])
        expect(ok)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ArrangeRegressionTests: Suite {
    static var tests: [Test<ArrangeRegressionTests>] { [
        ("testColumnCountsTable", ArrangeRegressionTests.testColumnCountsTable),
        ("testFramesTileOddAreaWithoutGaps", ArrangeRegressionTests.testFramesTileOddAreaWithoutGaps),
    ] }
}
