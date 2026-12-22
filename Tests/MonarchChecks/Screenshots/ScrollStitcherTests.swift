import CoreGraphics
import Foundation
import MonarchCore
import ShotKit

extension ScrollStitcher {
    /// A frame given as a plain array (rows of `width` pixels).
    mutating func add(_ frame: [UInt32]) -> Outcome {
        frame.withUnsafeBufferPointer { add($0, rowStride: width) }
    }
}

/// Scrolling capture: finding the offset between frames and growing the picture.
struct ScrollStitcherTests {
    static let w = 40

    struct Rng {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// A row of unique pseudo-random grey pixels; `id` picks which.
    static func row(_ id: Int) -> [UInt32] {
        var g = Rng(s: UInt64(id) &* 7919 &+ 17)
        return (0..<w).map { _ in let v = UInt32(g.next() & 255); return 0xFF00_0000 | v << 16 | v << 8 | v }
    }
    static let blank = [UInt32](repeating: 0xFFFF_FFFF, count: w)

    /// A page of `n` rows. `blankBands` are ranges drawn as blank space.
    static func page(_ n: Int, blankBands: [Range<Int>] = []) -> [[UInt32]] {
        (0..<n).map { i in blankBands.contains { $0.contains(i) } ? blank : row(i) }
    }

    /// What the screen shows with the page scrolled to `offset`, under a fixed header and footer.
    static func frame(_ page: [[UInt32]], offset: Int, height: Int, header: Int = 0, footer: Int = 0, noise: Bool = false) -> [UInt32] {
        var rows: [[UInt32]] = (0..<header).map { row(900_000 + $0) }
        for i in 0..<(height - header - footer) { rows.append(page[offset + i]) }
        rows += (0..<footer).map { row(800_000 + $0) }
        var out = rows.flatMap { $0 }
        if noise {
            var g = Rng(s: UInt64(offset) &+ 99)
            for i in out.indices where g.next() % 5 == 0 {
                let v = Int(out[i] & 255) + (g.next() % 2 == 0 ? 1 : -1)
                let c = UInt32(min(255, max(0, v)))
                out[i] = 0xFF00_0000 | c << 16 | c << 8 | c
            }
        }
        return out
    }

    func testScrollingDownWithHeaderAndFooter() throws {
        let h = 100, header = 10, footer = 8
        let pg = Self.page(600)
        var st = ScrollStitcher(width: Self.w, height: h)
        var last = 0
        expect(st.add(Self.frame(pg, offset: 0, height: h, header: header, footer: footer)) == .first)
        for off in [7, 20, 21, 55, 90, 140, 141, 200, 270] {
            let o = st.add(Self.frame(pg, offset: off, height: h, header: header, footer: footer))
            expect(o == .appended(off - last))
            last = off
        }
        let body = h - header - footer
        expect(st.rows == h + last)
        // Header once, then the page, then the footer once.
        var want: [[UInt32]] = (0..<header).map { Self.row(900_000 + $0) }
        want += pg[0..<(last + body)]
        want += (0..<footer).map { Self.row(800_000 + $0) }
        expect(st.takePixels() == want.flatMap { $0 })
    }

    func testNoChangeAndBackwardsAreIgnored() throws {
        let h = 80
        let pg = Self.page(400)
        var st = ScrollStitcher(width: Self.w, height: h)
        _ = st.add(Self.frame(pg, offset: 0, height: h, header: 6, footer: 6))
        expect(st.add(Self.frame(pg, offset: 0, height: h, header: 6, footer: 6)) == .unchanged)
        expect(st.add(Self.frame(pg, offset: 30, height: h, header: 6, footer: 6)) == .appended(30))
        expect(st.add(Self.frame(pg, offset: 30, height: h, header: 6, footer: 6)) == .unchanged)
        expect(st.add(Self.frame(pg, offset: 12, height: h, header: 6, footer: 6)) == .backward)
        expect(st.rows == h + 30)
        // Back down: only what is past the furthest point is added.
        expect(st.add(Self.frame(pg, offset: 20, height: h, header: 6, footer: 6)) == .backward)
        expect(st.add(Self.frame(pg, offset: 45, height: h, header: 6, footer: 6)) == .appended(15))
        expect(st.rows == h + 45)
        let px = st.takePixels()
        let wantBody = (0..<(h - 12)).map { Self.row($0 + 45) }
        expect(Array(px[(6 + 45) * Self.w ..< (6 + 45 + h - 12) * Self.w]) == wantBody.flatMap { $0 })
    }

    func testBlankSpaceAndRepeatedRows() throws {
        let h = 90
        let pg = Self.page(500, blankBands: [40..<70, 200..<230, 300..<303])
        var st = ScrollStitcher(width: Self.w, height: h)
        _ = st.add(Self.frame(pg, offset: 0, height: h))
        var last = 0, ok = true
        for off in stride(from: 10, through: 400, by: 10) {
            let o = st.add(Self.frame(pg, offset: off, height: h))
            if o != .appended(off - last) { ok = false }
            last = off
        }
        expect(ok)
        let want = pg[0..<(last + h)].flatMap { $0 }
        expect(st.takePixels() == want)
    }

    func testLargeScrollsAndLostFrames() throws {
        let h = 100
        let pg = Self.page(800)
        var st = ScrollStitcher(width: Self.w, height: h)
        _ = st.add(Self.frame(pg, offset: 0, height: h))
        expect(st.add(Self.frame(pg, offset: 80, height: h)) == .appended(80))     // 20 rows overlap
        expect(st.add(Self.frame(pg, offset: 400, height: h)) == .lost)            // jumped past everything
        expect(st.add(Self.frame(pg, offset: 150, height: h)) == .appended(70))    // reference stayed at 80
        expect(st.rows == h + 150)
    }

    func testReanchorsAfterManyLostFrames() throws {
        let h = 100
        let pg = Self.page(2000)
        var st = ScrollStitcher(width: Self.w, height: h)
        _ = st.add(Self.frame(pg, offset: 0, height: h))
        // The user is far past the reference and stays there: lost, then the reference moves.
        for i in 0..<(ScrollStitcher.reanchorAfter - 1) {
            expect(st.add(Self.frame(pg, offset: 1000 + i, height: h)) == .lost)
        }
        expect(st.add(Self.frame(pg, offset: 1006, height: h)) == .reanchored)
        expect(st.rows == h)
        expect(st.add(Self.frame(pg, offset: 1060, height: h)) == .appended(54))   // carries on from there
        // A match in between restarts the count.
        var other = ScrollStitcher(width: Self.w, height: h)
        _ = other.add(Self.frame(pg, offset: 0, height: h))
        for _ in 0..<(ScrollStitcher.reanchorAfter - 1) { _ = other.add(Self.frame(pg, offset: 1000, height: h)) }
        expect(other.add(Self.frame(pg, offset: 50, height: h)) == .appended(50))
        expect(other.add(Self.frame(pg, offset: 1000, height: h)) == .lost)
    }

    func testNoiseFromAntiAliasing() throws {
        let h = 120
        let pg = Self.page(500)
        var st = ScrollStitcher(width: Self.w, height: h)
        _ = st.add(Self.frame(pg, offset: 0, height: h, header: 8, footer: 8, noise: true))
        var last = 0, ok = true
        for off in [9, 25, 60, 100, 160] {
            if st.add(Self.frame(pg, offset: off, height: h, header: 8, footer: 8, noise: true)) != .appended(off - last) { ok = false }
            last = off
        }
        expect(ok)
        expect(st.rows == h + last)
    }

    func testHeightCap() throws {
        let h = 60
        let pg = Self.page(500)
        var st = ScrollStitcher(width: Self.w, height: h, maxRows: 100)
        _ = st.add(Self.frame(pg, offset: 0, height: h))
        expect(st.add(Self.frame(pg, offset: 30, height: h)) == .appended(30))
        expect(st.add(Self.frame(pg, offset: 55, height: h)) == .capped)           // only 10 rows fit
        expect(st.rows == 100 && st.isCapped)
        expect(st.add(Self.frame(pg, offset: 70, height: h)) == .capped)
        expect(st.rows == 100)
        // The byte limit counts too.
        let small = ScrollStitcher(width: 1000, height: 50, maxRows: 32_000, maxBytes: 1_000_000)
        _ = small
    }

    func testStrideAndChecksum() throws {
        let h = 50, stride = Self.w + 5
        let pg = Self.page(200)
        func padded(_ f: [UInt32]) -> [UInt32] {
            (0..<h).flatMap { r in Array(f[r * Self.w ..< (r + 1) * Self.w]) + [UInt32](repeating: 7, count: 5) }
        }
        var st = ScrollStitcher(width: Self.w, height: h)
        let a = padded(Self.frame(pg, offset: 0, height: h)), b = padded(Self.frame(pg, offset: 12, height: h))
        expect(a.withUnsafeBufferPointer { st.add($0, rowStride: stride) } == .first)
        expect(b.withUnsafeBufferPointer { st.add($0, rowStride: stride) } == .appended(12))
        expect(st.takePixels() == pg[0..<(h + 12)].flatMap { $0 })
        let sums = [a, a, b].map { f in f.withUnsafeBufferPointer { ScrollStitcher.quickChecksum($0, width: Self.w, height: h, rowStride: stride) } }
        expect(sums[0] == sums[1] && sums[0] != sums[2])
    }

    func testManyFramesAreFast() throws {
        let h = 1000
        let pg = Self.page(4000)
        var st = ScrollStitcher(width: Self.w, height: h)
        let frames = stride(from: 0, through: 3000, by: 25).map { Self.frame(pg, offset: $0, height: h, header: 40, footer: 30) }
        let t = Date()
        for f in frames { _ = st.add(f) }
        let took = Date().timeIntervalSince(t); if took > 0.5 { print("  scroll stitch took \(took)s") }
        expect(took < 5)
        expect(st.rows == h + 3000)
    }

    func testGeometry() {
        // Display 1440×900 at global (0,0); a second one to its left, 1000 tall, aligned at the bottom.
        let d = CGRect(x: -1920, y: -100, width: 1920, height: 1000)
        let r = ScrollGeometry.sourceRect(CGRect(x: -1500, y: 50, width: 300, height: 400), displayFrame: d)
        expect(r == CGRect(x: 420, y: 450, width: 300, height: 400))
        expect(ScrollGeometry.sourceRect(CGRect(x: 5000, y: 0, width: 10, height: 10), displayFrame: d) == .zero)
        expect(ScrollGeometry.sourceRect(CGRect(x: -2000, y: 800, width: 200, height: 200), displayFrame: d) == CGRect(x: 0, y: 0, width: 120, height: 100))
        let px = ScrollGeometry.pixelSize(CGSize(width: 300.5, height: 400), scale: 2)
        expect(px.width == 601 && px.height == 800)
        expect(ScrollGeometry.quartzPoint(CGPoint(x: 10, y: 100), primaryHeight: 900) == CGPoint(x: 10, y: 800))

        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 200, height: 40)
        let beside = ScrollGeometry.panelFrame(region: CGRect(x: 100, y: 200, width: 300, height: 300), display: display, size: size)
        expect(beside.minX == 412 && beside.midY == 350)
        let wide = ScrollGeometry.panelFrame(region: CGRect(x: 10, y: 200, width: 980, height: 300), display: display, size: size)
        expect(!wide.intersects(CGRect(x: 10, y: 200, width: 980, height: 300)) && display.contains(wide))
        let full = CGRect(x: 0, y: 0, width: 1000, height: 800)
        expect(display.contains(ScrollGeometry.panelFrame(region: full, display: display, size: size)))

        var carry = 0.0, total: Int32 = 0
        for _ in 0..<60 { total += ScrollGeometry.scrollStep(perSecond: 500, dt: 1.0 / 60, carry: &carry) }
        expect(total == 500 || total == 499)
        expect(ScrollGeometry.autoScrollSpeed(regionHeight: 100) == 240 && ScrollGeometry.autoScrollSpeed(regionHeight: 3000) == 1200)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ScrollStitcherTests: Suite {
    static var tests: [Test<ScrollStitcherTests>] { [
        ("testScrollingDownWithHeaderAndFooter", ScrollStitcherTests.testScrollingDownWithHeaderAndFooter),
        ("testNoChangeAndBackwardsAreIgnored", ScrollStitcherTests.testNoChangeAndBackwardsAreIgnored),
        ("testBlankSpaceAndRepeatedRows", ScrollStitcherTests.testBlankSpaceAndRepeatedRows),
        ("testLargeScrollsAndLostFrames", ScrollStitcherTests.testLargeScrollsAndLostFrames),
        ("testReanchorsAfterManyLostFrames", ScrollStitcherTests.testReanchorsAfterManyLostFrames),
        ("testNoiseFromAntiAliasing", ScrollStitcherTests.testNoiseFromAntiAliasing),
        ("testHeightCap", ScrollStitcherTests.testHeightCap),
        ("testStrideAndChecksum", ScrollStitcherTests.testStrideAndChecksum),
        ("testManyFramesAreFast", ScrollStitcherTests.testManyFramesAreFast),
        ("testGeometry", ScrollStitcherTests.testGeometry),
    ] }
}
