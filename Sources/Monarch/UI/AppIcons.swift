import AppKit
import MonarchKit

/// App icons for the switcher and the overview, one shared cache.
///
/// An app's icon is a multi-size image (up to 1024 px); drawing it picks a representation on
/// every draw and keeps the large ones in memory. This renders each icon once into a small
/// bitmap at the size it's actually drawn (2× for Retina) and reuses that.
///
/// Icons are cached per app bundle, not per process: several instances of one app (VS Code or
/// Chrome windows run as separate processes) share one bitmap instead of ~210 KB each. A bundle's
/// icons are dropped when its last tracked process quits (the engine calls `forget`).
@MainActor
enum AppIcons {
    private struct Key: Hashable { let app: String; let points: Int; let shadow: Bool }
    private static var cache: [Key: NSImage] = [:]
    /// Which bundle each process belongs to, so `forget` knows when a bundle's last process is gone.
    private static var appOf: [pid_t: String] = [:]

    /// Room around a shadowed icon for the shadow (at the switcher's full icon size).
    static let shadowMargin: CGFloat = 14

    /// The bundle path (an app without a bundle falls back to its executable, then its process).
    private static func appKey(_ pid: pid_t, _ app: NSRunningApplication?) -> String {
        if let k = appOf[pid] { return k }
        // A process that's gone isn't remembered: nothing would ever `forget` it.
        guard let app else { return "pid \(pid)" }
        let k = app.bundleURL?.path ?? app.executableURL?.path ?? "pid \(pid)"
        appOf[pid] = k
        return k
    }

    /// `shadow`: the switcher's soft drop shadow drawn into the bitmap once (the image is then
    /// `points + 2 × shadowMargin` wide, icon centred), so drawing a tile is a plain copy
    /// instead of a CPU-blurred shadow per tile per draw.
    static func icon(_ pid: pid_t, points: CGFloat, shadow: Bool = false) -> NSImage? {
        let running = appOf[pid] == nil ? NSRunningApplication(processIdentifier: pid) : nil
        let key = Key(app: appKey(pid, running), points: Int(points.rounded()), shadow: shadow)
        if let i = cache[key] { return i }
        guard let src = (running ?? NSRunningApplication(processIdentifier: pid))?.icon else { return nil }
        let m = shadow ? Int(shadowMargin) : 0
        let side = key.points + 2 * m
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side * 2, pixelsHigh: side * 2, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return src }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        if shadow {
            let s = NSShadow()
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -4)
            s.shadowColor = NSColor(white: 0, alpha: 0.4)
            s.set()
        }
        src.draw(in: NSRect(x: m, y: m, width: key.points, height: key.points))
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        cache[key] = img
        return img
    }

    /// Renders an app's icons ahead of time (when it's first tracked), so the first ⌘Tab or
    /// overview that shows it doesn't. A second instance of an app already cached costs nothing.
    static func prewarm(_ pid: pid_t) {
        _ = icon(pid, points: 84, shadow: true)
        _ = icon(pid, points: 28)
    }

    static func forget(_ pid: pid_t) {
        guard let app = appOf.removeValue(forKey: pid) else { return }
        guard !appOf.values.contains(app) else { return }       // another instance still running
        cache = cache.filter { $0.key.app != app }
    }
}
