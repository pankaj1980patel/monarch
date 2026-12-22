import AppKit
import MonarchKit

/// One-line text for the overlays' CPU-drawn views (switcher, App Exposé): white at `alpha`
/// (or `color`), truncated with "…". Paragraph styles are built once per alignment.
@MainActor
enum TextDrawing {
    private static let paragraphs: [NSTextAlignment: NSParagraphStyle] = {
        var out: [NSTextAlignment: NSParagraphStyle] = [:]
        for a in [NSTextAlignment.left, .center, .right] {
            let p = NSMutableParagraphStyle()
            p.alignment = a
            p.lineBreakMode = .byTruncatingTail
            out[a] = p
        }
        return out
    }()

    static func paragraph(_ a: NSTextAlignment) -> NSParagraphStyle { paragraphs[a] ?? paragraphs[.left]! }

    static func draw(_ s: String, in r: NSRect, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat = 1,
                     color: NSColor? = nil, align: NSTextAlignment = .left) {
        (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color ?? NSColor(white: 1, alpha: alpha),
            .paragraphStyle: paragraph(align),
        ])
    }
}
