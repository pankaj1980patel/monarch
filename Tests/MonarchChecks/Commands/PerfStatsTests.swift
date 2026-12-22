import CoreGraphics
import Foundation
import MonarchCore

struct PerfStatsTests {
    func summaryAndRingWrap() throws {
        let p = PerfStats()
        for i in 1...300 { p.record("x", ms: Double(i)) }
        let s = try require(p.summary("x"))
        expect(s.count == PerfStats.capacity)
        expect(s.last == 300 && s.max == 300)
        expect(s.median > 150 && s.p95 > s.median)
        expect(p.summary("missing") == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension PerfStatsTests: Suite {
    static var tests: [Test<PerfStatsTests>] { [
        ("summaryAndRingWrap", PerfStatsTests.summaryAndRingWrap),
    ] }
}

struct PerfRegressionTests {
    func testUnknownAndEmpty() {
        let p = PerfStats()
        expect(PerfStats.capacity == 256)
        expect(p.summary("nothing") == nil && p.metrics.isEmpty)
        p.record("a", ms: 1)
        expect(p.summary("b") == nil && p.metrics == ["a"])
    }

    func testSinglePercentilesAndMetricsSorted() {
        let p = PerfStats()
        p.record("z", ms: 4); p.record("a", ms: 1); p.record("m", ms: 2)
        expect(p.metrics == ["a", "m", "z"])
        let sz = p.summary("z"); expect(sz?.count == 1 && sz?.last == 4 && sz?.median == 4 && sz?.p95 == 4 && sz?.max == 4)
    }

    func testKnownPercentiles() {
        let p = PerfStats()
        for v in stride(from: 100, through: 1, by: -1) { p.record("x", ms: Double(v)) }      // 100...1
        let s = p.summary("x")
        expect(s?.count == 100 && s?.last == 1 && s?.max == 100)
        expect(s?.median == 51)            // index round(99 * 0.5) = 50
        expect(s?.p95 == 95)               // index round(94.05) = 94
        let two = PerfStats()
        two.record("t", ms: 20); two.record("t", ms: 10)
        expect(two.summary("t")?.median == 20 && two.summary("t")?.p95 == 20 && two.summary("t")?.last == 10)
        let three = PerfStats()
        for v in [3.0, 1.0, 2.0] { three.record("t", ms: v) }
        expect(three.summary("t")?.median == 2 && three.summary("t")?.max == 3)
    }

    func testRingWrapAtCapacity() {
        let p = PerfStats()
        for v in 1...256 { p.record("r", ms: Double(v)) }
        expect(p.summary("r")?.count == 256 && p.summary("r")?.max == 256)
        p.record("r", ms: 1000)                                     // overwrites value 1
        let s = p.summary("r")
        expect(s?.count == 256 && s?.max == 1000 && s?.last == 1000)
        let q = PerfStats()
        for v in 1...300 { q.record("r", ms: Double(v)) }          // holds 45...300
        let t = q.summary("r")
        expect(t?.count == 256 && t?.max == 300 && t?.last == 300)
        expect(t?.median == 173 && t?.p95 == 287)
        // Metrics are independent rings.
        q.record("other", ms: 5)
        expect(q.summary("other")?.count == 1 && q.summary("r")?.count == 256)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension PerfRegressionTests: Suite {
    static var tests: [Test<PerfRegressionTests>] { [
        ("testUnknownAndEmpty", PerfRegressionTests.testUnknownAndEmpty),
        ("testSinglePercentilesAndMetricsSorted", PerfRegressionTests.testSinglePercentilesAndMetricsSorted),
        ("testKnownPercentiles", PerfRegressionTests.testKnownPercentiles),
        ("testRingWrapAtCapacity", PerfRegressionTests.testRingWrapAtCapacity),
    ] }
}
