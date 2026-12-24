import CoreGraphics
import Foundation
import MonarchKit

/// Stitches the frames of a scrolling capture into one tall picture.
///
/// Each frame is the same region of the screen at a later moment. The stitcher finds how far the
/// content moved since the last frame that counted and appends only the rows that scrolled in.
/// Pure pixel logic (packed 32-bit pixels, rows of `width`), so it is testable without a screen.
///
/// How a frame is matched, in order:
///  1. Rows that look the same at the top and bottom of both frames are "sticky" (a fixed header
///     or footer). They are left out of the matching and appear once: the header from the first
///     frame, the footer last.
///  2. Every row gets a small signature. Rows that are unique in the new frame and also present in
///     the previous one vote for an offset, so a normal frame costs O(rows), not O(rows²).
///  3. The few best offsets are checked against the real pixels (with some tolerance for noise
///     and anti-aliasing) over the whole overlap. The best one wins.
///
/// Only forward scrolling grows the picture. A frame that went back up, did not change, or could
/// not be matched is dropped, and the reference stays at the furthest frame, so scrolling back
/// down past it carries on without a seam.
public struct ScrollStitcher {
    public enum Outcome: Equatable, Sendable {
        /// The first frame, taken as is.
        case first
        /// This many new rows were added.
        case appended(Int)
        /// Same picture as the reference (or only a part that isn't scrolling changed).
        case unchanged
        /// The content moved up: ignored.
        case backward
        /// No offset could be found (scrolled too far at once, or nothing to anchor on).
        case lost
        /// Lost `reanchorAfter` frames in a row: this frame is the new reference. Nothing is
        /// added now, and what scrolled past in between is missing from the picture (a seam).
        case reanchored
        /// The height limit is reached; nothing more is added.
        case capped
    }

    /// How many unmatched frames in a row before the reference moves on to the latest one.
    public static let reanchorAfter = 6

    public let width: Int
    public let height: Int
    /// Rows in the picture so far.
    public private(set) var rows = 0
    public private(set) var isCapped = false

    private let maxRows: Int
    private var pixels: [UInt32] = []
    private var reference: Summary?
    private var lostRun = 0

    /// - Parameters:
    ///   - maxRows: height limit in pixels.
    ///   - maxBytes: memory limit for the picture.
    public init(width: Int, height: Int, maxRows: Int = 32_000, maxBytes: Int = 150 << 20) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.maxRows = max(self.height, min(maxRows, maxBytes / (max(1, width) * 4)))
    }

    /// Takes the finished picture (width × `rows` pixels), leaving the stitcher empty.
    public mutating func takePixels() -> [UInt32] {
        defer { pixels = []; rows = 0; reference = nil }
        return pixels
    }

    /// Adds one frame. `rowStride` is the distance between rows in pixels (≥ width).
    public mutating func add(_ frame: UnsafeBufferPointer<UInt32>, rowStride: Int) -> Outcome {
        guard rowStride >= width, frame.count >= rowStride * (height - 1) + width else { return .lost }
        if isCapped { return .capped }
        let now = Summary(frame, width: width, height: height, stride: rowStride)

        guard let ref = reference else {
            pixels.reserveCapacity(height * width)
            for r in 0..<height { pixels.append(contentsOf: UnsafeBufferPointer(rebasing: frame[r * rowStride ..< r * rowStride + width])) }
            rows = height
            reference = now
            return .first
        }

        // Sticky rows: identical at the same place in both frames. Capped at a third of the
        // frame each, so a blank page margin can't swallow the whole matching area.
        var lead = 0
        while lead < height, now.alike(lead, ref, lead) { lead += 1 }
        if lead == height { lostRun = 0; return .unchanged }
        var trail = 0
        while trail < height - lead, now.alike(height - 1 - trail, ref, height - 1 - trail) { trail += 1 }
        let top = min(lead, height / 3), bottom = min(trail, height / 3)
        let middle = height - top - bottom
        let minOverlap = max(4, middle / 8)

        guard let d = Self.bestOffset(now, ref, top: top, bottom: bottom, minOverlap: minOverlap) else {
            // Scrolling back to the furthest frame still matches the old reference, so wait a
            // few frames for that; only a long run of misses moves the reference.
            lostRun += 1
            guard lostRun >= Self.reanchorAfter else { return .lost }
            lostRun = 0
            reference = now
            return .reanchored
        }
        lostRun = 0
        if d == 0 { return .unchanged }
        if d < 0 { return .backward }

        // The d rows that scrolled in sit just above the footer in the new frame.
        let room = maxRows - rows
        let k = min(d, max(0, room))
        if k > 0 { insert(frame, stride: rowStride, from: height - bottom - d, count: k, beforeFooter: min(bottom, rows)) }
        reference = now
        if k < d { isCapped = true; return .capped }
        if rows >= maxRows { isCapped = true }
        return .appended(k)
    }

    // MARK: Matching

    /// The offset `d` with `new[r] ≈ old[r + d]` over the overlap of the matching areas:
    /// positive when the content scrolled down the page (new rows came in at the bottom).
    static func bestOffset(_ new: Summary, _ old: Summary, top: Int, bottom: Int, minOverlap: Int) -> Int? {
        let h = new.height, end = h - bottom

        // Unique rows of the new frame (blank and repeated rows can't anchor anything).
        // `new`: how often a hash is in the new frame; `old`: up to 4 rows of the old one with it.
        struct Anchor { var old = SIMD4<Int32>(); var kept: Int32 = 0; var new: Int32 = 0 }
        var table = [UInt64: Anchor](minimumCapacity: end - top)
        for r in top..<end { table[new.hashes[r], default: Anchor()].new += 1 }
        for r in top..<end {
            guard let i = table.index(forKey: old.hashes[r]) else { continue }
            let k = Int(table.values[i].kept)
            if table.values[i].new == 1, k < 4 { table.values[i].old[k] = Int32(r); table.values[i].kept += 1 }
        }
        let anchors = (top..<end).filter { let a = table[new.hashes[$0]]!; return a.new == 1 && a.kept > 0 }
        guard !anchors.isEmpty else { return nil }
        let step = max(1, anchors.count / 24)
        var votes: [Int: Int] = [:]
        for i in stride(from: 0, to: anchors.count, by: step) {
            let r = anchors[i], a = table[new.hashes[r]]!
            for k in 0..<Int(a.kept) { votes[Int(a.old[k]) - r, default: 0] += 1 }
        }

        var best: (d: Int, score: Int)?
        for (d, _) in votes.sorted(by: { $0.value != $1.value ? $0.value > $1.value : abs($0.key) < abs($1.key) }).prefix(6) {
            let lo = max(top, top - d), hi = min(end, end - d)
            let n = hi - lo
            guard n >= minOverlap else { continue }
            var bad = 0
            let allowed = n / 10
            var r = lo
            while r < hi {
                if !new.alike(r, old, r + d) { bad += 1; if bad > allowed { break } }
                r += 1
            }
            if bad > allowed { continue }
            let score = n - bad
            if best == nil || score > best!.score { best = (d, score) }
        }
        return best?.d
    }

    /// Adds `count` rows of `frame` starting at row `from`, ahead of the last `footer` rows.
    private mutating func insert(_ frame: UnsafeBufferPointer<UInt32>, stride: Int, from: Int, count: Int, beforeFooter footer: Int) {
        let w = width
        let need = (rows + count) * w
        if pixels.capacity < need { pixels.reserveCapacity(need + max(need / 4, 2 << 20)) }
        let at = (rows - footer) * w
        pixels.append(contentsOf: repeatElement(0, count: count * w))
        pixels.withUnsafeMutableBufferPointer { p in
            guard let base = p.baseAddress else { return }
            if footer > 0 { memmove(base + at + count * w, base + at, footer * w * 4) }
            for i in 0..<count {
                (base + at + i * w).update(from: frame.baseAddress! + (from + i) * stride, count: w)
            }
        }
        rows += count
    }

    // MARK: Summaries

    /// What matching needs from a frame: a signature per row, and a thin grey copy to confirm.
    struct Summary {
        static let samples = 64
        let height: Int
        let columns: Int
        var gray: [UInt8]
        var hashes: [UInt64]

        init(_ px: UnsafeBufferPointer<UInt32>, width: Int, height: Int, stride: Int) {
            self.height = height
            let s = min(width, Self.samples)
            columns = s
            gray = [UInt8](repeating: 0, count: height * s)
            hashes = [UInt64](repeating: 0, count: height)
            let xs = (0..<s).map { $0 * width / s + width / (2 * s) }
            let segs = min(16, s)
            gray.withUnsafeMutableBufferPointer { g in
                for r in 0..<height {
                    let row = r * stride
                    for j in 0..<s {
                        let v = px[row + xs[j]]
                        g[r * s + j] = UInt8(truncatingIfNeeded: (77 &* ((v >> 16) & 255) &+ 150 &* ((v >> 8) & 255) &+ 29 &* (v & 255)) >> 8)
                    }
                    // Signature: 16 coarse averages, so one noisy pixel rarely changes it.
                    var h: UInt64 = 0xcbf29ce484222325
                    for k in 0..<segs {
                        let a = k * s / segs, b = (k + 1) * s / segs
                        var sum = 0
                        for j in a..<b { sum += Int(g[r * s + j]) }
                        h = (h ^ UInt64((sum / max(1, b - a)) >> 4)) &* 0x100000001b3
                    }
                    hashes[r] = h
                }
            }
        }

        /// Two rows that differ by 3 grey levels or less on average.
        func alike(_ r: Int, _ other: Summary, _ q: Int) -> Bool {
            if hashes[r] == other.hashes[q] { return true }
            let s = columns
            var sum = 0
            for j in 0..<s { sum += abs(Int(gray[r * s + j]) - Int(other.gray[q * s + j])) }
            return sum <= 3 * s
        }
    }

    /// A cheap fingerprint of a frame from a sparse grid of pixels, to skip frames that
    /// did not change before any real work is done.
    public static func quickChecksum(_ px: UnsafeBufferPointer<UInt32>, width: Int, height: Int, rowStride: Int) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let rs = min(height, 48), cs = min(width, 48)
        for i in 0..<rs {
            let row = (i * height / rs + height / (2 * rs)) * rowStride
            for j in 0..<cs {
                h = (h ^ UInt64(px[row + j * width / cs + width / (2 * cs)])) &* 0x100000001b3
            }
        }
        return h
    }
}

/// Geometry for the scrolling capture: Cocoa points to ScreenCaptureKit, and where the panel goes.
public enum ScrollGeometry {
    /// `rect` (Cocoa global points, y up) as ScreenCaptureKit's `sourceRect`: points inside the
    /// display, origin top-left, clipped to the display.
    public static func sourceRect(_ rect: CGRect, displayFrame: CGRect) -> CGRect {
        let r = rect.intersection(displayFrame)
        guard !r.isNull else { return .zero }
        return CGRect(x: r.minX - displayFrame.minX, y: displayFrame.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// The region's size in whole pixels (at least 1×1).
    public static func pixelSize(_ pointSize: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        (max(1, Int((pointSize.width * scale).rounded())), max(1, Int((pointSize.height * scale).rounded())))
    }

    /// A Cocoa global point as a Quartz global point (origin top-left of the primary display).
    public static func quartzPoint(_ p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// Where the small panel goes: beside the region (right, left, below, above, in that
    /// order) and inside the display. Over the region's edge only if nothing else fits.
    public static func panelFrame(region: CGRect, display: CGRect, size: CGSize, gap: CGFloat = 12) -> CGRect {
        func clamped(_ o: CGPoint) -> CGRect {
            CGRect(x: min(max(o.x, display.minX + 4), display.maxX - size.width - 4),
                   y: min(max(o.y, display.minY + 4), display.maxY - size.height - 4), width: size.width, height: size.height)
        }
        let midY = region.midY - size.height / 2, midX = region.midX - size.width / 2
        // (wanted origin, whether the side is picked by x or by y)
        let options: [(CGPoint, Bool)] = [
            (CGPoint(x: region.maxX + gap, y: midY), true), (CGPoint(x: region.minX - gap - size.width, y: midY), true),
            (CGPoint(x: midX, y: region.minY - gap - size.height), false), (CGPoint(x: midX, y: region.maxY + gap), false),
        ]
        for (o, byX) in options {
            let f = clamped(o)
            if (byX ? f.origin.x == o.x : f.origin.y == o.y), !f.intersects(region) { return f }
        }
        return clamped(CGPoint(x: region.maxX - size.width - gap, y: region.minY + gap))
    }

    /// Whole pixels to scroll this tick for a steady pace, carrying the fraction forward.
    public static func scrollStep(perSecond: Double, dt: Double, carry: inout Double) -> Int32 {
        let want = perSecond * dt + carry
        let whole = want.rounded(.towardZero)
        carry = want - whole
        return Int32(whole)
    }

    /// Points per second for auto-scroll: about two thirds of the region per second, kept in
    /// a range that stays well inside the overlap the stitcher needs between frames.
    public static func autoScrollSpeed(regionHeight: CGFloat) -> Double {
        min(1200, max(240, Double(regionHeight) * 0.66))
    }
}
