// Renders the three app icons (Resources/AppIcons/*.icns): one family, macOS's rounded-square
// shape, a colour per app and a white glyph. Run: swift scripts/make-icons.swift
import AppKit

struct Icon {
    let name: String
    let top: NSColor, bottom: NSColor
    let draw: (CGContext, CGRect) -> Void      // the glyph, in white, inside `body`
}

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// An SF Symbol in white, centred in `rect` at `size` points of a 1024 canvas.
func symbol(_ name: String, _ ctx: CGContext, _ body: CGRect, size: CGFloat, weight: NSFont.Weight = .semibold) {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        .applying(.init(paletteColors: [.white]))
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { fatalError(name) }
    let s = img.size
    let r = CGRect(x: body.midX - s.width / 2, y: body.midY - s.height / 2, width: s.width, height: s.height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    img.draw(in: r)
    NSGraphicsContext.restoreGraphicsState()
}

/// Monarch: three tiled windows (one tall on the left, two stacked on the right), each with a
/// title bar strip: what the window manager does.
func tiles(_ ctx: CGContext, _ body: CGRect) {
    let pad: CGFloat = 150, gap: CGFloat = 34, r: CGFloat = 38
    let area = body.insetBy(dx: pad, dy: pad + 20)
    let leftW = (area.width - gap) * 0.55
    let left = CGRect(x: area.minX, y: area.minY, width: leftW, height: area.height)
    let rightX = left.maxX + gap, rightW = area.maxX - rightX, halfH = (area.height - gap) / 2
    let rects = [left,
                 CGRect(x: rightX, y: area.minY + halfH + gap, width: rightW, height: halfH),
                 CGRect(x: rightX, y: area.minY, width: rightW, height: halfH)]
    for (i, rect) in rects.enumerated() {
        ctx.setFillColor(NSColor.white.withAlphaComponent(i == 0 ? 1 : 0.82).cgColor)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.fillPath()
        // Title bar: a darker strip with three dots.
        let bar = CGRect(x: rect.minX, y: rect.maxY - 64, width: rect.width, height: 64)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.clip()
        ctx.setFillColor(color(0x2B1A10).withAlphaComponent(0.16).cgColor)
        ctx.fill(bar)
        ctx.restoreGState()
        for d in 0..<3 {
            ctx.setFillColor(color(0x2B1A10).withAlphaComponent(0.35).cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.minX + 30 + CGFloat(d) * 34, y: bar.midY - 11, width: 22, height: 22))
        }
    }
}

let icons = [
    Icon(name: "Monarch", top: color(0xFFA03A), bottom: color(0xE8590C), draw: tiles),
    Icon(name: "MonarchShot", top: color(0x4DA3FF), bottom: color(0x3D4FE0)) { symbol("camera.viewfinder", $0, $1, size: 430) },
    Icon(name: "MonarchDisplays", top: color(0xFFD43B), bottom: color(0xF08C00)) { symbol("sun.max.fill", $0, $1, size: 440) },
]

/// macOS's icon grid: an 824-point body on a 1024 canvas, corners of 185.
func render(_ icon: Icon, pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let k = CGFloat(pixels) / 1024
    ctx.scaleBy(x: k, y: k)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    // Drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(shape); ctx.setFillColor(icon.bottom.cgColor); ctx.fillPath()
    ctx.restoreGState()
    // Gradient body, a soft highlight at the top, then the glyph with a faint shadow.
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [icon.top.cgColor, icon.bottom.cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    let shine = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                           colors: [NSColor.white.withAlphaComponent(0.22).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(shine, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.midY), options: [])
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    icon.draw(ctx, body)
    ctx.restoreGState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let out = root.appendingPathComponent("Resources/AppIcons", isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for icon in icons {
    let set = FileManager.default.temporaryDirectory.appendingPathComponent("\(icon.name).iconset", isDirectory: true)
    try? FileManager.default.removeItem(at: set)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try render(icon, pixels: base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
        try render(icon, pixels: base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    try render(icon, pixels: 1024).write(to: out.appendingPathComponent("\(icon.name).png"))   // preview
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", set.path, "-o", out.appendingPathComponent("\(icon.name).icns").path]
    try p.run(); p.waitUntilExit()
    try? FileManager.default.removeItem(at: set)
    print("→ \(out.lastPathComponent)/\(icon.name).icns")
}
