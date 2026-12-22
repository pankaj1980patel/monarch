import AppKit
import MonarchCore
import MonarchKit

/// Draws annotations. One code path serves the live canvas and the final render, so what the
/// user saw is what gets saved. The context is in POINTS with the origin at the TOP-LEFT
/// (y down): the canvas is flipped already, and `render` flips its bitmap.
@MainActor
enum AnnotationPainter {
    static func cgColor(_ c: AnnotationColor) -> CGColor {
        CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    /// `effect` is the picture for blur / pixelate (already cut to the annotation's rect).
    static func draw(_ a: Annotation, in ctx: CGContext, effect: EffectPatch?, hatchWhenMissing: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color = cgColor(a.color)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.setLineWidth(a.width)
        ctx.setStrokeColor(color); ctx.setFillColor(color)

        switch a.kind {
        case .line:
            guard a.points.count >= 2 else { return }
            ctx.move(to: a.points[0]); ctx.addLine(to: a.points[1]); ctx.strokePath()
        case .arrow:
            guard a.points.count >= 2 else { return }
            let from = a.points[0], to = a.points[1]
            guard let head = AnnotationMath.arrowHead(from: from, to: to, width: a.width) else { return }
            ctx.move(to: from); ctx.addLine(to: head.shaftEnd); ctx.strokePath()
            ctx.move(to: head.tip); ctx.addLine(to: head.left); ctx.addLine(to: head.right); ctx.closePath()
            ctx.fillPath()
            ctx.setLineWidth(max(1, a.width * 0.5))
            ctx.move(to: head.tip); ctx.addLine(to: head.left); ctx.addLine(to: head.right); ctx.closePath()
            ctx.strokePath()
        case .rectangle:
            ctx.stroke(a.rect)
        case .highlight:
            ctx.setFillColor(cgColor(a.color.with(alpha: 0.38)))
            ctx.fill(a.rect)
        case .ellipse:
            ctx.strokeEllipse(in: a.rect)
        case .pen:
            guard let curve = Freehand.curve(a.points) else { return }
            if curve.segments.isEmpty {
                ctx.fillEllipse(in: CGRect(x: curve.start.x - a.width / 2, y: curve.start.y - a.width / 2, width: a.width, height: a.width))
                return
            }
            ctx.move(to: curve.start)
            for s in curve.segments { ctx.addQuadCurve(to: s.end, control: s.control) }
            ctx.strokePath()
        case .text:
            drawText(a, in: ctx)
        case .step:
            guard let c = a.points.first else { return }
            let r = a.stepRadius
            let box = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.fillEllipse(in: box)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9)); ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: box.insetBy(dx: 1, dy: 1))
            let ink: NSColor = luminance(a.color) > 0.6 ? .black : .white
            let font = NSFont.systemFont(ofSize: r * 1.15, weight: .bold)
            draw(string: "\(a.number)", font: font, color: ink, centeredIn: box, in: ctx)
        case .pixelate, .blur:
            let r = a.rect
            if let effect {
                ctx.clip(to: effect.rect)
                drawImage(effect.image, in: effect.rect, in: ctx)
            } else if hatchWhenMissing {
                drawHatch(in: r, ctx: ctx)
            }
        }
    }

    private static func luminance(_ c: AnnotationColor) -> Double { 0.299 * c.r + 0.587 * c.g + 0.114 * c.b }

    // MARK: Text

    static func attributes(for a: Annotation) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: a.fontSize, weight: .semibold),
         .foregroundColor: NSColor(srgbRed: a.color.r, green: a.color.g, blue: a.color.b, alpha: a.color.a)]
    }

    static func measure(_ text: String, for a: Annotation) -> CGSize {
        let s = (text.isEmpty ? " " : text) as NSString
        let r = s.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin], attributes: attributes(for: a))
        return CGSize(width: ceil(r.width) + 1, height: ceil(r.height))
    }

    private static func drawText(_ a: Annotation, in ctx: CGContext) {
        guard let o = a.points.first, !a.text.isEmpty else { return }
        // A soft dark halo keeps white or yellow text readable on any screenshot.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 2; shadow.shadowOffset = NSSize(width: 0, height: -1)
        var attrs = attributes(for: a)
        attrs[.shadow] = shadow
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (a.text as NSString).draw(with: CGRect(origin: o, size: CGSize(width: 10_000, height: 10_000)),
                                  options: [.usesLineFragmentOrigin], attributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func draw(string: String, font: NSFont, color: NSColor, centeredIn box: CGRect, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (string as NSString).size(withAttributes: attrs)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (string as NSString).draw(at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Images and placeholders

    /// Draws a CGImage upright into `rect` of a top-left-origin context.
    static func drawImage(_ image: CGImage, in rect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    private static func drawHatch(in r: CGRect, ctx: CGContext) {
        ctx.clip(to: r)
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 0.35)); ctx.fill(r)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.5)); ctx.setLineWidth(1)
        var x = r.minX - r.height
        while x < r.maxX {
            ctx.move(to: CGPoint(x: x, y: r.maxY)); ctx.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += 8
        }
        ctx.strokePath()
    }

    // MARK: Selection chrome

    static func drawSelection(of a: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let box = a.bounds.insetBy(dx: -(a.width / 2 + 4), dy: -(a.width / 2 + 4))
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(box)
    }
}
