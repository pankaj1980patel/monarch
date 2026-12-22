import CoreGraphics
import Foundation
import MonarchKit

/// A window the overlay can highlight, in Cocoa global points (origin bottom-left of the primary display).
public struct CaptureWindow: Equatable, Sendable {
    public var id: Int
    public var frame: CGRect
    public init(id: Int, frame: CGRect) { self.id = id; self.frame = frame }
}

/// The eight handles around a selection. "Top" is the visually higher edge (larger y in Cocoa).
public enum SelectionHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

/// The maths behind the screenshot overlay: selection rects, display coordinate systems, pixel
/// crops and file names. Pure, so the off-by-one traps (Retina, flipped y, edges) are tested.
///
/// Cocoa global points: origin bottom-left of the primary display, y up (NSScreen.frame).
/// CG global points: origin top-left of the primary display, y down (CGWindowList, ScreenCaptureKit).
/// Pixel rects: origin top-left of one display's image, in pixels.
public enum CaptureGeometry {

    // MARK: Selection

    /// The rect for a drag from `anchor` to `point`. `square` makes the sides equal (the longer
    /// drag wins), `fromCenter` makes `anchor` the center. With `bounds`, a square shrinks until it
    /// fits instead of being cut into a rectangle.
    public static func dragRect(from anchor: CGPoint, to point: CGPoint, square: Bool = false,
                                fromCenter: Bool = false, within bounds: CGRect? = nil) -> CGRect {
        var dx = point.x - anchor.x, dy = point.y - anchor.y
        if square {
            var side = max(abs(dx), abs(dy))
            if let b = bounds {
                // Room from the anchor in the drag direction (or both ways when growing from the center).
                let right = b.maxX - anchor.x, left = anchor.x - b.minX
                let up = b.maxY - anchor.y, down = anchor.y - b.minY
                let roomX = fromCenter ? min(left, right) : (dx >= 0 ? right : left)
                let roomY = fromCenter ? min(up, down) : (dy >= 0 ? up : down)
                side = min(side, max(0, roomX), max(0, roomY))
            }
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        var r: CGRect
        if fromCenter {
            r = CGRect(x: anchor.x - abs(dx), y: anchor.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
        } else {
            r = CGRect(x: min(anchor.x, anchor.x + dx), y: min(anchor.y, anchor.y + dy), width: abs(dx), height: abs(dy))
        }
        if let b = bounds { r = clamp(r, to: b) }
        return r
    }

    /// `rect` cut to `bounds`; empty when they don't overlap.
    public static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let r = rect.standardized.intersection(bounds)
        return r.isNull ? .zero : r
    }

    public static func clamp(_ p: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    /// `p` moved to the nearest device pixel, so a selection never starts on half a pixel.
    public static func snap(_ p: CGPoint, scale: CGFloat) -> CGPoint {
        guard scale > 0 else { return p }
        return CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
    }

    /// `rect` moved by `delta`, kept the same size and inside `bounds`.
    public static func moved(_ rect: CGRect, by delta: CGSize, within bounds: CGRect) -> CGRect {
        var r = rect.offsetBy(dx: delta.width, dy: delta.height)
        r.origin.x = min(max(r.origin.x, bounds.minX), max(bounds.minX, bounds.maxX - r.width))
        r.origin.y = min(max(r.origin.y, bounds.minY), max(bounds.minY, bounds.maxY - r.height))
        return r
    }

    /// An arrow-key nudge: 1 pt, or 10 with Shift. `dx`/`dy` are -1, 0 or 1 in screen terms (up = +1).
    public static func nudged(_ rect: CGRect, dx: Int, dy: Int, large: Bool, within bounds: CGRect) -> CGRect {
        let step: CGFloat = large ? 10 : 1
        return moved(rect, by: CGSize(width: CGFloat(dx) * step, height: CGFloat(dy) * step), within: bounds)
    }

    /// Which handle of `rect` is under `p` (corners win over edges), or nil.
    public static func handle(at p: CGPoint, of rect: CGRect, tolerance: CGFloat = 6) -> SelectionHandle? {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= tolerance }
        let l = near(p.x, rect.minX), r = near(p.x, rect.maxX)
        let b = near(p.y, rect.minY), t = near(p.y, rect.maxY)
        if t && l { return .topLeft }
        if t && r { return .topRight }
        if b && l { return .bottomLeft }
        if b && r { return .bottomRight }
        let inX = p.x >= rect.minX - tolerance && p.x <= rect.maxX + tolerance
        let inY = p.y >= rect.minY - tolerance && p.y <= rect.maxY + tolerance
        if t && inX { return .top }
        if b && inX { return .bottom }
        if l && inY { return .left }
        if r && inY { return .right }
        return nil
    }

    /// `original` (as it was when the drag started) with `handle` dragged to `p`. Dragging past the
    /// opposite edge flips the rect instead of collapsing it. Always inside `bounds`.
    public static func resized(_ original: CGRect, handle: SelectionHandle, to p: CGPoint, within bounds: CGRect) -> CGRect {
        let q = clamp(p, to: bounds)
        var l = original.minX, r = original.maxX, b = original.minY, t = original.maxY
        switch handle {
        case .topLeft: l = q.x; t = q.y
        case .top: t = q.y
        case .topRight: r = q.x; t = q.y
        case .right: r = q.x
        case .bottomRight: r = q.x; b = q.y
        case .bottom: b = q.y
        case .bottomLeft: l = q.x; b = q.y
        case .left: l = q.x
        }
        return CGRect(x: min(l, r), y: min(b, t), width: abs(r - l), height: abs(t - b))
    }

    // MARK: Coordinate systems

    /// Cocoa global rect to CG global rect (and back: the flip is its own inverse).
    public static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The pixels of one display's image that `rect` (Cocoa global points) covers, as integers with
    /// a top-left origin. Edges are rounded (not origin + size), so neighbouring rects tile without
    /// gaps; at least 1 pixel wide and high; never outside the image.
    public static func pixelRect(of rect: CGRect, in displayFrame: CGRect, scale: CGFloat,
                                 imageWidth: Int? = nil, imageHeight: Int? = nil) -> CGRect {
        let w = imageWidth ?? Int((displayFrame.width * scale).rounded())
        let h = imageHeight ?? Int((displayFrame.height * scale).rounded())
        guard w > 0, h > 0 else { return .zero }
        let r = rect.standardized
        func edge(_ v: CGFloat, _ limit: Int) -> Int { min(max(Int(v.rounded()), 0), limit) }
        var x0 = edge((r.minX - displayFrame.minX) * scale, w)
        var x1 = edge((r.maxX - displayFrame.minX) * scale, w)
        var y0 = edge((displayFrame.maxY - r.maxY) * scale, h)
        var y1 = edge((displayFrame.maxY - r.minY) * scale, h)
        if x1 <= x0 { if x0 >= w { x0 = w - 1 }; x1 = x0 + 1 }
        if y1 <= y0 { if y0 >= h { y0 = h - 1 }; y1 = y0 + 1 }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The square of pixels the loupe shows around pixel (`x`,`y`): `radius` pixels each way,
    /// cut to the image.
    public static func loupeRect(centerX x: Int, y: Int, radius: Int, imageWidth: Int, imageHeight: Int) -> CGRect {
        let want = CGRect(x: x - radius, y: y - radius, width: radius * 2 + 1, height: radius * 2 + 1)
        let r = want.intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
        return r.isNull ? .zero : r
    }

    // MARK: Placement

    /// Where the toolbar goes: centered under the selection, else above it, else inside its bottom;
    /// always inside `bounds`.
    public static func toolbarFrame(selection: CGRect, size: CGSize, bounds: CGRect, gap: CGFloat = 8) -> CGRect {
        var x = selection.midX - size.width / 2
        x = min(x, bounds.maxX - size.width)
        x = max(x, bounds.minX)
        var y: CGFloat
        if selection.minY - gap - size.height >= bounds.minY {
            y = selection.minY - gap - size.height
        } else if selection.maxY + gap + size.height <= bounds.maxY {
            y = selection.maxY + gap
        } else {
            y = max(selection.minY, bounds.minY) + gap
            y = min(y, bounds.maxY - size.height)
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// The frontmost window containing `p`. `windows` must be ordered front to back.
    public static func window(at p: CGPoint, in windows: [CaptureWindow]) -> CaptureWindow? {
        windows.first { $0.frame.contains(p) }
    }

    // MARK: Names and colors

    /// "Screenshot 2026-12-21 at 18.04.05.png"
    public static func screenshotFileName(date: Date, ext: String, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func p(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        return "Screenshot \(c.year ?? 0)-\(p(c.month))-\(p(c.day)) at \(p(c.hour)).\(p(c.minute)).\(p(c.second)).\(ext)"
    }

    /// `name`, or "name 2.ext", "name 3.ext"... the first one `exists` doesn't know.
    public static func uniqueName(_ name: String, exists: (String) -> Bool) -> String {
        guard exists(name) else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension, stem = ns.deletingPathExtension
        var n = 2
        while n < 10_000 {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !exists(candidate) { return candidate }
            n += 1
        }
        return name
    }

    /// "#RRGGBB"
    public static func hex(r: UInt8, g: UInt8, b: UInt8) -> String {
        String(format: "#%02X%02X%02X", r, g, b)
    }
}
