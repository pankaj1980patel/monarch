import CoreGraphics
import Foundation

/// ⌃⌘F: fill the screen, press again to restore.
public enum FillToggle {
    public enum Step: Equatable, Sendable {
        /// Go back to this frame.
        case restore(CGRect)
        /// Fill the area, after saving the current frame to come back to.
        case fill
        /// Already filling it and nothing saved: nothing to do (saving the full frame now
        /// would make the toggle never restore).
        case nothing
    }

    public static func step(current: CGRect, area: CGRect, saved: CGRect?) -> Step {
        guard Geometry.nearlyEqual(current, area, tolerance: 4) else { return .fill }
        return saved.map { .restore($0) } ?? .nothing
    }
}

/// ⌥ S: maximize, or center a window that is already maximized. Decided by where the window
/// is now (not by repeat timing), so every press visibly does something.
public enum MaximizeToggle {
    public static func target(current: CGRect, maximized: CGRect, centered: CGRect) -> CGRect {
        Geometry.nearlyEqual(current, maximized, tolerance: 4) ? centered : maximized
    }
}

/// Space kept around snapped and tiled windows (config.jsonc "gaps"), in points.
public struct Gaps: Codable, Sendable, Equatable {
    /// Between a window and the screen edge (the visible frame, so below the menu bar and beside the Dock).
    public var outer: Double
    /// Between two neighbouring windows: exactly this many points.
    public var inner: Double
    public static let range = 0.0...100.0
    public static let zero = Gaps()

    public init(outer: Double = 0, inner: Double = 0) { self.outer = outer; self.inner = inner }

    private enum CodingKeys: String, CodingKey { case outer, inner }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outer = try c.decodeIfPresent(Double.self, forKey: .outer) ?? 0
        inner = try c.decodeIfPresent(Double.self, forKey: .inner) ?? 0
    }

    public var isInRange: Bool { Self.range.contains(outer) && Self.range.contains(inner) }
    /// Each value clamped to the range (for use; config validation reports the bad value).
    public var clamped: Gaps { Gaps(outer: min(max(outer, 0), 100), inner: min(max(inner, 0), 100)) }
}

extension Geometry {
    /// `tile` (a piece of `bounds`) with half of `inner` taken off every side that borders another
    /// tile, i.e. isn't on the edge of `bounds`. The halves are whole points that add up to
    /// `inner`, so two neighbours are exactly `inner` apart whatever the rounding.
    public static func applyInner(_ tile: CGRect, in bounds: CGRect, inner: Double) -> CGRect {
        let g = CGFloat(inner.rounded())
        guard g > 0 else { return tile }
        let lo = (g / 2).rounded(.down), hi = g - lo       // lo off a tile's far side, hi off its near side
        var minX = tile.minX, maxX = tile.maxX, minY = tile.minY, maxY = tile.maxY
        if minX > bounds.minX + 0.5 { minX += hi }
        if maxX < bounds.maxX - 0.5 { maxX -= lo }
        if minY > bounds.minY + 0.5 { minY += hi }
        if maxY < bounds.maxY - 0.5 { maxY -= lo }
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }

    /// The area tiles fill: `area` less the outer gap (never smaller than a sliver).
    public static func tilingArea(_ area: CGRect, gaps: Gaps) -> CGRect {
        let o = CGFloat(gaps.clamped.outer.rounded())
        guard o > 0, area.width > 2 * o + 10, area.height > 2 * o + 10 else { return area }
        return area.insetBy(dx: o, dy: o)
    }

    /// A unit rect inside `area` with gaps: outer around the screen, inner between neighbours.
    /// Maximize (the whole unit square) therefore gets the outer gap only.
    public static func rect(for unit: UnitRect, in area: CGRect, gaps: Gaps) -> CGRect {
        if gaps == .zero { return rect(for: unit, in: area) }
        let a = tilingArea(area, gaps: gaps)
        return applyInner(rect(for: unit, in: a), in: a, inner: gaps.clamped.inner)
    }
}

extension ArrangeLayout {
    /// `frames(count:in:)` with gaps: outer around the screen, exactly `inner` between windows.
    public static func frames(count n: Int, in area: CGRect, gaps: Gaps) -> [CGRect] {
        if gaps == .zero { return frames(count: n, in: area) }
        let a = Geometry.tilingArea(area, gaps: gaps)
        return frames(count: n, in: a).map { Geometry.applyInner($0, in: a, inner: gaps.clamped.inner) }
    }
}

/// ⌃⌥ = / ⌃⌥ - (grow, shrink) and the nudge actions.
public enum WindowResize {
    /// Each press moves every side by this fraction of the screen's visible size (so a window
    /// grows or shrinks by 10% of the screen in each direction).
    public static let stepFraction = 0.05
    /// A window never shrinks below this fraction of the screen (and at least 120 pt).
    public static let minFraction = 0.15
    /// Points a nudge moves a window.
    public static let nudgeStep: CGFloat = 40

    /// Grows or shrinks `f` about its center, within `area`. On an axis where exactly one side
    /// touches the screen edge, that side stays put (a half-screen window keeps its edge); with
    /// none or both touching, it changes symmetrically.
    public static func resized(_ f: CGRect, grow: Bool, in area: CGRect) -> CGRect {
        func axis(_ lo: CGFloat, _ len: CGFloat, _ aLo: CGFloat, _ aLen: CGFloat) -> (CGFloat, CGFloat) {
            let hi = lo + len, aHi = aLo + aLen
            let step = aLen * CGFloat(stepFraction) * 2 * (grow ? 1 : -1)
            let minLen = min(aLen, max(120, aLen * CGFloat(minFraction)))
            let newLen = len > aLen ? min(len, max(aLen, len + step)) : min(aLen, max(minLen, len + step))
            let touchLo = lo <= aLo + 1, touchHi = hi >= aHi - 1
            var newLo = lo - (newLen - len) / 2
            if touchLo && !touchHi { newLo = lo }
            else if touchHi && !touchLo { newLo = hi - newLen }
            newLo = min(max(newLo, aLo), max(aLo, aHi - newLen))
            return (newLo.rounded(), newLen.rounded())
        }
        let (x, w) = axis(f.minX, f.width, area.minX, area.width)
        let (y, h) = axis(f.minY, f.height, area.minY, area.height)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// `f` moved by `steps` nudges (dx, dy in units of `nudgeStep`), always leaving at least
    /// 100 pt of its width and 40 pt of its height (title bar) inside `area`, and never above it.
    public static func nudged(_ f: CGRect, dx: Int, dy: Int, in area: CGRect) -> CGRect {
        let keepW = min(100, f.width), keepH = min(40, f.height)
        var x = f.minX + CGFloat(dx) * nudgeStep, y = f.minY + CGFloat(dy) * nudgeStep
        x = min(max(x, area.minX + keepW - f.width), area.maxX - keepW)
        y = min(max(y, area.minY), area.maxY - keepH)
        return CGRect(x: x, y: y, width: f.width, height: f.height)
    }
}

/// ⌃⌥⌘⇧ arrows: swap places with the neighbouring window.
public enum WindowSwap {
    /// The neighbour (same geometry as directional focus) and the frame each window takes.
    public static func plan(_ direction: FocusLogic.Direction, focused: FocusCandidate, candidates: [FocusCandidate])
        -> (neighbour: UInt32, focusedFrame: CGRect, neighbourFrame: CGRect)? {
        let pool = candidates.filter { $0.id != focused.id }
        guard let id = FocusLogic.window(in: direction, from: focused.frame, candidates: pool),
              let n = pool.first(where: { $0.id == id }) else { return nil }
        return (id, n.frame, focused.frame)
    }
}

/// Drag a window to a screen edge or corner to snap it (config.jsonc "dragToSnap").
public enum DragSnap {
    /// Cursor within this many points of a screen edge is "at the edge".
    public static let edge: CGFloat = 6
    /// Along an edge, within this many points of a corner is the corner.
    public static let corner: CGFloat = 80

    public enum Kind: Sendable, Equatable { case left, right, top, topLeft, topRight, bottomLeft, bottomRight }
    public struct Zone: Sendable, Equatable {
        public let displayID: UInt32; public let kind: Kind
        public init(displayID: UInt32, kind: Kind) { self.displayID = displayID; self.kind = kind }
    }

    /// The layout a zone snaps to: halves, top = maximize, corners = quarters.
    public static func unit(for kind: Kind) -> UnitRect {
        switch kind {
        case .left: UnitRect(0, 0, 0.5, 1)
        case .right: UnitRect(0.5, 0, 0.5, 1)
        case .top: UnitRect(0, 0, 1, 1)
        case .topLeft: UnitRect(0, 0, 0.5, 0.5)
        case .topRight: UnitRect(0.5, 0, 0.5, 0.5)
        case .bottomLeft: UnitRect(0, 0.5, 0.5, 0.5)
        case .bottomRight: UnitRect(0.5, 0.5, 0.5, 0.5)
        }
    }

    /// The zone the cursor `p` (global, top-left coordinates) is in. An edge that borders another
    /// display isn't a zone (the cursor is just crossing over); the bottom edge alone isn't one
    /// either (the Dock), only the bottom corners.
    public static func zone(at p: CGPoint, displays: [(id: UInt32, frame: CGRect)]) -> Zone? {
        guard let d = displays.first(where: { $0.frame.contains(p) }) else { return nil }
        let f = d.frame
        func free(_ q: CGPoint) -> Bool { !displays.contains { $0.id != d.id && $0.frame.contains(q) } }
        let leftFree = free(CGPoint(x: f.minX - 2, y: p.y)), rightFree = free(CGPoint(x: f.maxX + 2, y: p.y))
        let topFree = free(CGPoint(x: p.x, y: f.minY - 2)), bottomFree = free(CGPoint(x: p.x, y: f.maxY + 2))
        let eL = p.x - f.minX < edge && leftFree, eR = f.maxX - p.x <= edge && rightFree
        let eT = p.y - f.minY < edge && topFree, eB = f.maxY - p.y <= edge && bottomFree
        let nL = p.x - f.minX < corner && leftFree, nR = f.maxX - p.x <= corner && rightFree
        let nT = p.y - f.minY < corner && topFree, nB = f.maxY - p.y <= corner && bottomFree
        let kind: Kind?
        if (eT && nL) || (eL && nT) { kind = .topLeft }
        else if (eT && nR) || (eR && nT) { kind = .topRight }
        else if (eB && nL) || (eL && nB) { kind = .bottomLeft }
        else if (eB && nR) || (eR && nB) { kind = .bottomRight }
        else if eL { kind = .left }
        else if eR { kind = .right }
        else if eT { kind = .top }
        else { kind = nil }
        return kind.map { Zone(displayID: d.id, kind: $0) }
    }

    /// True when a window really is being moved (not resized, not unchanged): same size, new position.
    public static func isMove(from start: CGRect, to now: CGRect) -> Bool {
        Geometry.sameSize(start, now, tolerance: 2) && (abs(start.minX - now.minX) > 3 || abs(start.minY - now.minY) > 3)
    }
}
