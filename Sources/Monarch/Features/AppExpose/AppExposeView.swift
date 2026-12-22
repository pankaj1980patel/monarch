import AppKit
import MonarchCore
import MonarchKit

struct AppExposeItem {
    enum ScreenColor { case builtin, monitor }
    let id: CGWindowID
    let heading: String
    let detail: String?
    /// "Workspace 3 (hidden)  ·  LG", "Minimized, from workspace 2", …
    let place: String
    /// On the workspace showing now.
    let shown: Bool
    let minimized: Bool
    let displaySize: CGSize
    /// The window's frame relative to its display (nil: unknown).
    let rect: CGRect?
    /// Not minimized and its app not hidden: ScreenCaptureKit can take its picture.
    let capturable: Bool
    /// The display's dot colour (nil with one display).
    let screenColor: ScreenColor?
}

struct AppExposeHeader {
    let name: String
    let icon: NSImage?
    /// The icon on a window that has no picture.
    let cardIcon: NSImage?
    let count: String
    let multipleApps: Bool
    /// Previews are on but Screen Recording isn't allowed: the header says how to allow it.
    let needsPermission: Bool
    /// The search typed so far ("" = none).
    let query: String
    /// ⌘A: the search text is all selected.
    var querySelected = false
}

/// Draws the header and the cards. Flipped, so y grows downwards (the model's coordinates).
@MainActor
final class AppExposeView: NSView {
    unowned let controller: AppExposeController
    private var header: AppExposeHeader?
    private var items: [AppExposeItem] = []
    private var grid = AppExposeModel.Layout.empty
    private var selected = 0
    private var tracking: NSTrackingArea?
    /// Live pictures by window id; a window without one is drawn as a card with the app's icon.
    private var pictures: [CGWindowID: NSImage] = [:]
    /// How far a window's shadow and selection ring reach outside its rect (for redraws).
    private static let reach: CGFloat = 28

    private static let tint = NSColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 0.5)
    private static let card = NSColor(red: 0.12, green: 0.125, blue: 0.15, alpha: 0.94)
    private static let amber = NSColor(red: 1.0, green: 0.78, blue: 0.35, alpha: 1)
    private static let blue = NSColor(red: 0.40, green: 0.64, blue: 1.00, alpha: 1)

    init(controller: AppExposeController) {
        self.controller = controller
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Monarch App Exposé: the app's windows. Arrows move, Return opens, Tab next app, Escape closes.")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(header: AppExposeHeader, items: [AppExposeItem], layout: AppExposeModel.Layout, selected: Int,
                   pictures cached: [CGWindowID: CGImage]) {
        var next: [CGWindowID: NSImage] = [:]
        for (i, item) in items.enumerated() where i < layout.previews.count {
            if let image = cached[item.id] { next[item.id] = NSImage(cgImage: image, size: layout.previews[i].size) }
        }
        pictures = next
        self.header = header
        self.items = items
        self.grid = layout
        self.selected = selected
        needsDisplay = true
        updateTrackingAreas()
    }

    func clear() {
        header = nil
        items = []
        grid = AppExposeModel.Layout.empty
        pictures = [:]
        layer?.contents = nil
    }

    /// Repaints only the old and new card.
    func select(_ i: Int) {
        guard i != selected else { return }
        let old = selected
        selected = i
        for k in [old, i] where grid.tiles.indices.contains(k) { setNeedsDisplay(grid.tiles[k].insetBy(dx: -Self.reach, dy: -Self.reach)) }
    }

    func setHeader(_ h: AppExposeHeader) {
        header = h
        setNeedsDisplay(NSRect(x: 0, y: 0, width: bounds.width, height: AppExposeModel.top))
    }

    /// A window's picture arrived: draw it in place of its card.
    func picture(for id: CGWindowID, image: CGImage) {
        guard let i = items.firstIndex(where: { $0.id == id }), i < grid.tiles.count else { return }
        pictures[id] = NSImage(cgImage: image, size: grid.previews[i].size)
        setNeedsDisplay(grid.tiles[i].insetBy(dx: -Self.reach, dy: -Self.reach))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private func tile(_ e: NSEvent) -> Int? { AppExposeModel.tile(at: convert(e.locationInWindow, from: nil), in: grid) }

    override func keyDown(with event: NSEvent) { if !controller.key(event) { super.keyDown(with: event) } }
    override func mouseMoved(with event: NSEvent) { controller.hover(tile(event)) }
    override func mouseDown(with event: NSEvent) { controller.click(tile(event), right: false) }
    override func rightMouseDown(with event: NSEvent) { controller.click(nil, right: true) }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        Self.tint.setFill()
        dirty.fill()
        guard let header else { return }
        drawHeader(header, dirty: dirty)
        if items.isEmpty, !header.query.isEmpty {
            text("No windows match “\(header.query)”", at: NSRect(x: 0, y: bounds.midY - 14, width: bounds.width, height: 28),
                 size: 20, weight: .medium, alpha: 0.55, align: .center)
        }
        for (i, item) in items.enumerated() where i < grid.tiles.count {
            guard grid.tiles[i].insetBy(dx: -Self.reach, dy: -Self.reach).intersects(dirty) else { continue }
            drawWindow(item, number: i < 9 ? i + 1 : nil, preview: grid.previews[i], tile: grid.tiles[i], icon: header.cardIcon, selected: i == selected)
        }
    }

    private func drawHeader(_ h: AppExposeHeader, dirty: NSRect) {
        let m = AppExposeModel.margin, s = AppExposePanel.headerIcon
        let area = NSRect(x: m, y: 36, width: bounds.width - 2 * m, height: AppExposeModel.top - 36)
        guard area.intersects(dirty) else { return }
        h.icon?.draw(in: NSRect(x: m, y: 36, width: s, height: s), from: .zero, operation: .sourceOver,
                     fraction: 1, respectFlipped: true, hints: nil)
        let x = m + s + 14, w = area.width - s - 14
        // The search field, top right: what's typed, or how to start.
        let fieldW = min(340, w * 0.4)
        let field = NSRect(x: bounds.width - m - fieldW, y: 38, width: fieldW, height: 30)
        let box = NSBezierPath(roundedRect: field, xRadius: 8, yRadius: 8)
        NSColor(white: 1, alpha: h.query.isEmpty ? 0.07 : 0.14).setFill(); box.fill()
        (h.query.isEmpty ? NSColor(white: 1, alpha: 0.12) : Self.blue).setStroke(); box.lineWidth = 1; box.stroke()
        let inner = NSRect(x: field.minX + 12, y: field.minY + 6, width: field.width - 24, height: 18)
        if h.query.isEmpty {
            text("⌕  Type to search titles", at: inner, size: 13, weight: .regular, alpha: 0.4)
        } else {
            let line = NSMutableAttributedString(string: "⌕  ", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.95)])
            var q: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                    .foregroundColor: NSColor(white: 1, alpha: 0.95)]
            if h.querySelected { q[.backgroundColor] = Self.blue.withAlphaComponent(0.55) }
            line.append(NSAttributedString(string: h.query, attributes: q))
            if !h.querySelected { line.append(NSAttributedString(string: "▏", attributes: q)) }
            line.draw(with: inner, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        text(h.name, at: NSRect(x: x, y: 36, width: w - fieldW - 20, height: 26), size: 21, weight: .bold, alpha: 0.98)
        let keys = "←→↑↓ select   ↩ open   1–9 open that one" + (h.multipleApps ? "   ⇥ next app" : "")
            + "   ⌘W close   ⌘M minimize   " + (h.query.isEmpty ? "⎋ done" : "⌫ edit   ⎋ clear search")
        text(h.count + "      " + keys, at: NSRect(x: x, y: 64, width: w - fieldW - 20, height: 18), size: 12, weight: .regular, alpha: 0.5)
        if h.needsPermission {
            text("Window previews need Screen Recording permission: press ⌘S to open System Settings, allow Monarch, then quit and reopen Monarch.",
                 at: NSRect(x: x, y: 84, width: w, height: 18), size: 12, weight: .medium, color: Self.amber)
        }
    }

    /// One window: its live picture (or a card with the app's icon), the selection ring, and
    /// its title and where it is underneath, like macOS's App Exposé.
    private func drawWindow(_ item: AppExposeItem, number: Int?, preview p: NSRect, tile: NSRect, icon: NSImage?, selected: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if item.minimized && !selected { ctx.setAlpha(0.6) }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer(); ctx.restoreGState() }

        let radius: CGFloat = 10
        let shape = NSBezierPath(roundedRect: p, xRadius: radius, yRadius: radius)
        // Shadow under the window.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.55)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.set()
        Self.card.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        if let picture = pictures[item.id] {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            picture.draw(in: p, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 1, alpha: 0.12).setStroke(); shape.lineWidth = 1; shape.stroke()
        } else {
            drawCard(item, in: p, icon: icon)
        }

        if selected {
            let ring = NSBezierPath(roundedRect: p.insetBy(dx: -5, dy: -5), xRadius: radius + 4, yRadius: radius + 4)
            Self.blue.setStroke(); ring.lineWidth = 4; ring.stroke()
        }

        // Title, and where it is, centred under the window.
        // As wide as the window plus half the gap each side, so neighbours' titles don't overlap.
        let lw = tile.width + AppExposeModel.gapX
        let lx = tile.midX - lw / 2
        let title = item.detail.map { item.heading + " — " + $0 } ?? item.heading
        text(title, at: NSRect(x: lx, y: p.maxY + 8, width: lw, height: 17), size: 13, weight: .semibold,
             alpha: selected ? 1 : 0.78, align: .center)
        // Where it is, then the digit that opens it: "Workspace 2 – (3)".
        // The number is in amber, so it stands out from the place.
        // Cut from the middle when it's too long, so the number at the end stays.
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let line = NSMutableAttributedString(string: item.place, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: item.shown ? .semibold : .regular),
            .foregroundColor: item.shown ? Self.blue : NSColor(white: 1, alpha: selected ? 0.7 : 0.45),
            .paragraphStyle: style,
        ])
        if let number {
            line.append(NSAttributedString(string: (item.place.isEmpty ? "" : " – ") + "(\(number))", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
                .foregroundColor: Self.amber.withAlphaComponent(selected ? 1 : 0.85),
                .paragraphStyle: style,
            ]))
        }
        line.draw(with: NSRect(x: lx, y: p.maxY + 25, width: lw, height: 15), options: [.usesLineFragmentOrigin])
    }

    /// A window with no picture (no permission, minimized, its app hidden): the app's icon in
    /// the middle, "Minimized" / "App hidden" under it, and a small map of where it sits.
    private func drawCard(_ item: AppExposeItem, in p: NSRect, icon: NSImage?) {
        let side = min(AppExposePanel.cardIcon, p.height * 0.45, p.width * 0.45)
        let iconRect = NSRect(x: p.midX - side / 2, y: p.midY - side / 2 - (p.height > 140 ? 10 : 0), width: side, height: side)
        icon?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
        let state = item.minimized ? "Minimized" : (item.capturable ? nil : "App hidden")
        if let state, p.height > 90 {
            text(state, at: NSRect(x: p.minX + 8, y: iconRect.maxY + 6, width: p.width - 16, height: 15), size: 11, weight: .medium,
                 alpha: 0.6, align: .center)
        }
        // Map in the bottom-right corner, when there's room.
        guard p.height > 130, p.width > 160, item.displaySize.width > 0, let r = item.rect else { return }
        let box = NSRect(x: p.maxX - 10 - 56, y: p.maxY - 10 - 36, width: 56, height: 36)
        let map = AppExposeModel.miniMap(display: item.displaySize, window: r, in: box)
        let screen = NSBezierPath(roundedRect: map.screen, xRadius: 3, yRadius: 3)
        NSColor(white: 1, alpha: 0.05).setFill(); screen.fill()
        NSColor(white: 1, alpha: 0.2).setStroke(); screen.lineWidth = 1; screen.stroke()
        if map.window.width > 0 {
            NSColor(white: 1, alpha: 0.35).setFill()
            NSBezierPath(roundedRect: map.window, xRadius: 2, yRadius: 2).fill()
        }
    }

    private func text(_ s: String, at r: NSRect, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat = 1,
                      color: NSColor? = nil, align: NSTextAlignment = .left) {
        TextDrawing.draw(s, in: r, size: size, weight: weight, alpha: alpha, color: color, align: align)
    }
}
