import CoreGraphics
import Foundation
import MonarchKit

// Screenshot annotations: the model and the maths behind them, with no AppKit so it can be
// checked. Every point is in points with the origin at the TOP-LEFT of the selection (y down),
// which is also how the canvas and the final render draw.

/// What an annotation is. Doubles as the tool that draws it.
public enum AnnotationKind: String, CaseIterable, Sendable {
    case arrow, rectangle, highlight, ellipse, line, pen, text, step, pixelate, blur

    /// The key that picks the tool (a letter, no modifiers).
    public var key: Character {
        switch self {
        case .arrow: "a"
        case .rectangle: "r"
        case .highlight: "h"
        case .ellipse: "e"
        case .line: "l"
        case .pen: "d"
        case .text: "i"
        case .step: "n"
        case .pixelate: "x"
        case .blur: "b"
        }
    }

    public static func forKey(_ c: Character) -> AnnotationKind? {
        let lower = Character(c.lowercased())
        return allCases.first { $0.key == lower }
    }

    /// Shift makes these a square / circle.
    public var isBoxLike: Bool {
        switch self {
        case .rectangle, .highlight, .ellipse, .pixelate, .blur: true
        default: false
        }
    }

    /// Shows the picture underneath, changed, instead of a colour.
    public var isEffect: Bool { self == .pixelate || self == .blur }
}

public struct AnnotationColor: Equatable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public func with(alpha: Double) -> AnnotationColor { AnnotationColor(r: r, g: g, b: b, a: alpha) }
}

/// The toolbar's choices, and the last ones used (kept between sessions).
public struct AnnotationStyle: Codable, Equatable, Sendable {
    public static let colors: [AnnotationColor] = [
        AnnotationColor(r: 1.00, g: 0.23, b: 0.19),     // red
        AnnotationColor(r: 1.00, g: 0.58, b: 0.00),     // orange
        AnnotationColor(r: 1.00, g: 0.80, b: 0.00),     // yellow
        AnnotationColor(r: 0.20, g: 0.78, b: 0.35),     // green
        AnnotationColor(r: 0.00, g: 0.48, b: 1.00),     // blue
        AnnotationColor(r: 1.00, g: 1.00, b: 1.00),     // white
    ]
    /// Stroke widths in points: thin, medium, thick.
    public static let widths: [Double] = [3, 5, 8]

    public var colorIndex = 0
    public var sizeIndex = 1
    public init(colorIndex: Int = 0, sizeIndex: Int = 1) { self.colorIndex = colorIndex; self.sizeIndex = sizeIndex }

    /// Safe against a stale or hand-edited saved value.
    public func clamped() -> AnnotationStyle {
        AnnotationStyle(colorIndex: min(max(colorIndex, 0), Self.colors.count - 1),
                        sizeIndex: min(max(sizeIndex, 0), Self.widths.count - 1))
    }
    public var color: AnnotationColor { Self.colors[clamped().colorIndex] }
    public var width: Double { Self.widths[clamped().sizeIndex] }

    public static func fontSize(forWidth w: Double) -> Double { 12 + w * 2.5 }
    public static func stepRadius(forWidth w: Double) -> Double { 8 + w * 1.6 }
}

/// One thing drawn on the selection.
public struct Annotation: Equatable, Identifiable, Sendable {
    public var id: Int
    public var kind: AnnotationKind
    /// Two corners / ends for two-point kinds; the whole stroke for the pen; the top-left for
    /// text; the centre for a step.
    public var points: [CGPoint]
    public var color: AnnotationColor
    public var width: Double
    public var text: String
    /// Steps only: the number shown.
    public var number: Int
    /// Text only: the measured size, set by whoever laid the text out.
    public var size: CGSize

    public init(id: Int = 0, kind: AnnotationKind, points: [CGPoint], color: AnnotationColor,
                width: Double, text: String = "", number: Int = 0, size: CGSize = .zero) {
        self.id = id; self.kind = kind; self.points = points; self.color = color
        self.width = width; self.text = text; self.number = number; self.size = size
    }

    public var fontSize: Double { AnnotationStyle.fontSize(forWidth: width) }
    public var stepRadius: Double { AnnotationStyle.stepRadius(forWidth: width) }

    /// Corner-to-corner box of the first two points.
    public var rect: CGRect {
        guard let a = points.first else { return .zero }
        let b = points.count > 1 ? points[1] : a
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The geometry's own box, without the stroke.
    public var bounds: CGRect {
        switch kind {
        case .arrow, .rectangle, .highlight, .ellipse, .line, .pixelate, .blur:
            return rect
        case .pen:
            guard let f = points.first else { return .zero }
            var minX = f.x, maxX = f.x, minY = f.y, maxY = f.y
            for p in points { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case .text:
            guard let o = points.first else { return .zero }
            let s = size == .zero ? Annotation.estimatedTextSize(text, fontSize: fontSize) : size
            return CGRect(origin: o, size: s)
        case .step:
            guard let c = points.first else { return .zero }
            let r = stepRadius
            return CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        }
    }

    /// Everything that can change pixels: bounds plus stroke, arrowhead and selection handles.
    public var redrawBounds: CGRect {
        bounds.insetBy(dx: -redrawPadding, dy: -redrawPadding)
    }

    private var redrawPadding: Double { max(width, 2) * 2 + 10 }

    /// Like `redrawBounds`, but for the last `count` points only. The smoothed curve through a
    /// pen stroke changes only near its end when a point is added, so that is all to redraw.
    public func tailRedrawBounds(_ count: Int) -> CGRect {
        guard kind == .pen, points.count > count else { return redrawBounds }
        var box = CGRect.null
        for p in points.suffix(count) { box = box.union(CGRect(origin: p, size: .zero)) }
        return box.insetBy(dx: -redrawPadding, dy: -redrawPadding)
    }

    /// A rough text size for when nobody measured it (a monospace-ish guess).
    public static func estimatedTextSize(_ text: String, fontSize: Double) -> CGSize {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let longest = lines.map(\.count).max() ?? 0
        return CGSize(width: Double(max(longest, 1)) * fontSize * 0.55, height: Double(max(lines.count, 1)) * fontSize * 1.25)
    }

    // MARK: Hit testing

    /// Is `p` on this annotation? Lines and outlines count within `tolerance` of the stroke;
    /// filled shapes count anywhere inside.
    public func hits(_ p: CGPoint, tolerance: Double) -> Bool {
        let reach = width / 2 + tolerance
        switch kind {
        case .arrow, .line:
            guard points.count >= 2 else { return false }
            return AnnotationMath.distance(from: p, toSegment: points[0], points[1]) <= reach
        case .rectangle:
            let r = rect
            guard r.insetBy(dx: -reach, dy: -reach).contains(p) else { return false }
            return !r.insetBy(dx: reach, dy: reach).contains(p) || r.width < reach * 2 || r.height < reach * 2
        case .ellipse:
            let r = rect
            let rx = r.width / 2, ry = r.height / 2
            guard rx > 0.5, ry > 0.5 else { return r.insetBy(dx: -reach, dy: -reach).contains(p) }
            let dx = (p.x - r.midX) / rx, dy = (p.y - r.midY) / ry
            return abs((dx * dx + dy * dy).squareRoot() - 1) * min(rx, ry) <= reach
        case .highlight, .pixelate, .blur:
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .pen:
            guard let f = points.first else { return false }
            if points.count == 1 { return hypot(p.x - f.x, p.y - f.y) <= reach }
            for i in 1..<points.count where AnnotationMath.distance(from: p, toSegment: points[i - 1], points[i]) <= reach { return true }
            return false
        case .text:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .step:
            guard let c = points.first else { return false }
            return hypot(p.x - c.x, p.y - c.y) <= stepRadius + tolerance
        }
    }

    public mutating func translate(by d: CGSize) {
        points = points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }
    }
}

public enum AnnotationMath {
    public static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Where Shift sends the dragged end: lines and arrows snap to the nearest 45 degrees (same
    /// length); boxes become squares / circles (the longer side wins). Others are untouched.
    public static func constrain(_ kind: AnnotationKind, start: CGPoint, end: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        switch kind {
        case .arrow, .line:
            let len = hypot(dx, dy)
            guard len > 0 else { return end }
            let step = Double.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            return CGPoint(x: start.x + cos(angle) * len, y: start.y + sin(angle) * len)
        case _ where kind.isBoxLike:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        default:
            return end
        }
    }

    public struct ArrowHead: Equatable, Sendable {
        public var tip: CGPoint, left: CGPoint, right: CGPoint
        /// Where the shaft should stop so it doesn't poke out of the point.
        public var shaftEnd: CGPoint
    }

    /// The head of an arrow from `from` to `to`. Nil when the arrow is too short to have one.
    public static func arrowHead(from: CGPoint, to: CGPoint, width: Double) -> ArrowHead? {
        let dx = to.x - from.x, dy = to.y - from.y
        let len = hypot(dx, dy)
        guard len >= 2 else { return nil }
        let headLength = min(max(12, width * 4.5), len * 0.6)
        let spread = 28.0 * Double.pi / 180
        let angle = atan2(dy, dx)
        func wing(_ sign: Double) -> CGPoint {
            CGPoint(x: to.x - cos(angle + sign * spread) * headLength, y: to.y - sin(angle + sign * spread) * headLength)
        }
        let back = headLength * cos(spread)
        return ArrowHead(tip: to, left: wing(1), right: wing(-1),
                         shaftEnd: CGPoint(x: to.x - cos(angle) * back * 0.9, y: to.y - sin(angle) * back * 0.9))
    }
}

/// Freehand strokes: thinning and smoothing.
public enum Freehand {
    public struct QuadSegment: Equatable, Sendable { public var control: CGPoint, end: CGPoint }

    /// Whether a new mouse sample is worth keeping (drops jitter closer than `minDistance`).
    public static func accepts(_ p: CGPoint, after last: CGPoint?, minDistance: Double = 1.5) -> Bool {
        guard let last else { return true }
        return hypot(p.x - last.x, p.y - last.y) >= minDistance
    }

    /// Ramer–Douglas–Peucker: fewer points, same shape within `tolerance`. Ends are kept.
    public static func simplify(_ pts: [CGPoint], tolerance: Double) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        var stack = [(0, pts.count - 1)]
        while let (lo, hi) = stack.popLast() {
            guard hi - lo > 1 else { continue }
            var far = 0.0, at = lo
            for i in (lo + 1)..<hi {
                let d = AnnotationMath.distance(from: pts[i], toSegment: pts[lo], pts[hi])
                if d > far { far = d; at = i }
            }
            if far > tolerance { keep[at] = true; stack.append((lo, at)); stack.append((at, hi)) }
        }
        return zip(pts, keep).filter(\.1).map(\.0)
    }

    /// A smooth path through the stroke: each sample is a control point, the curve passes through
    /// the midpoints between them. Start point, then quadratic segments.
    public static func curve(_ pts: [CGPoint]) -> (start: CGPoint, segments: [QuadSegment])? {
        guard let first = pts.first else { return nil }
        guard pts.count > 1 else { return (first, []) }
        guard pts.count > 2 else { return (first, [QuadSegment(control: pts[1], end: pts[1])]) }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var segs: [QuadSegment] = [QuadSegment(control: mid(first, pts[1]), end: mid(first, pts[1]))]
        for i in 1..<(pts.count - 1) { segs.append(QuadSegment(control: pts[i], end: mid(pts[i], pts[i + 1]))) }
        segs.append(QuadSegment(control: pts[pts.count - 1], end: pts[pts.count - 1]))
        return (first, segs)
    }
}

/// Everything drawn on one selection, with undo and redo. Value type: the canvas owns one.
public struct AnnotationDocument: Equatable, Sendable {
    public private(set) var items: [Annotation] = []
    private var nextID = 1
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []
    private static let historyLimit = 60

    public init() {}

    public static func == (a: Self, b: Self) -> Bool { a.items == b.items }

    public var isEmpty: Bool { items.isEmpty }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var nextStepNumber: Int { items.filter { $0.kind == .step }.count + 1 }
    public func item(_ id: Int) -> Annotation? { items.first { $0.id == id } }

    /// Remembers the current state as an undo point (call once before a gesture that changes
    /// things many times, e.g. a drag).
    public mutating func checkpoint() {
        undoStack.append(items)
        if undoStack.count > Self.historyLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    /// Adds `a` on top; gives it an id, and the next step number for steps. Returns the id.
    @discardableResult
    public mutating func add(_ a: Annotation, record: Bool = true) -> Int {
        if record { checkpoint() }
        var a = a
        a.id = nextID; nextID += 1
        if a.kind == .step { a.number = nextStepNumber }
        items.append(a)
        return a.id
    }

    /// Removes one; steps after it are renumbered so there's no gap.
    @discardableResult
    public mutating func remove(_ id: Int, record: Bool = true) -> Bool {
        guard items.contains(where: { $0.id == id }) else { return false }
        if record { checkpoint() }
        items.removeAll { $0.id == id }
        renumberSteps()
        return true
    }

    public mutating func replace(_ a: Annotation, record: Bool = true) {
        guard let i = items.firstIndex(where: { $0.id == a.id }) else { return }
        if record { checkpoint() }
        items[i] = a
    }

    public mutating func translate(_ id: Int, by d: CGSize, record: Bool = true) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if record { checkpoint() }
        items[i].translate(by: d)
    }

    /// Steps are always 1, 2, 3… in the order they were placed.
    public mutating func renumberSteps() {
        var n = 1
        for i in items.indices where items[i].kind == .step { items[i].number = n; n += 1 }
    }

    /// The topmost annotation under `p`.
    public func hit(at p: CGPoint, tolerance: Double = 4) -> Int? {
        items.last { $0.hits(p, tolerance: tolerance) }?.id
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(items); items = prev
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items); items = next
        return true
    }

    /// Drops the undo history (not the drawing), to give the memory back.
    public mutating func forgetHistory() { undoStack.removeAll(); redoStack.removeAll() }
}

/// Where the annotation toolbar's key presses go (pure, so it can be checked).
public enum AnnotationKeyIntent: Equatable, Sendable {
    case tool(AnnotationKind), undo, redo, delete, copy, save, pin, copyAllText, selectText, scrollCapture, returnCopy, escape

    /// `chars` is charactersIgnoringModifiers, `keyCode` the hardware code.
    public static func resolve(chars: String, keyCode: UInt16, command: Bool, shift: Bool, option: Bool, control: Bool) -> AnnotationKeyIntent? {
        if keyCode == 53 { return .escape }
        if keyCode == 51 || keyCode == 117 { return command ? nil : .delete }
        if keyCode == 36 || keyCode == 76 { return command ? nil : .returnCopy }
        guard let c = chars.first, !control else { return nil }
        if command && !option {
            switch Character(c.lowercased()) {
            case "z": return shift ? .redo : .undo
            case "c": return shift ? nil : .copy
            case "s": return shift ? nil : .save
            case "p": return shift ? nil : .pin
            case "t": return shift ? .selectText : .copyAllText
            default: return nil
            }
        }
        if command || option { return nil }
        // The actions have single keys too (the ⌘ ones above still work); the tools use other letters.
        switch Character(c.lowercased()) {
        case "t": return .selectText
        case "o": return .copyAllText
        case "c": return .copy
        case "s": return .save
        case "p": return .pin
        case "j": return .scrollCapture
        default: return AnnotationKind.forKey(c).map { .tool($0) }
        }
    }
}
