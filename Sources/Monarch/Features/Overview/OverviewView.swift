import AppKit
import MonarchCore
import MonarchKit

/// What one display's overview draws.
struct OverviewContent {
    struct Row: Hashable {
        let id: CGWindowID; let appName: String; let title: String; let icon: NSImage?
        // Same row, same picture: the icon doesn't make a drawn card stale.
        static func == (a: Row, b: Row) -> Bool { a.id == b.id && a.appName == b.appName && a.title == b.title }
        func hash(into h: inout Hasher) { h.combine(id); h.combine(appName); h.combine(title) }
    }
    struct CardContent { let frame: CGRect; let card: OverviewModel.Card; let rows: [Row]; let more: Int
        /// Of the `more` windows not drawn, how many are above the rows (the list is scrolled).
        var above = 0
        /// A window is being dragged over it (changes without the rows being rebuilt).
        var isDropTarget = false
        /// The workspace's name from config.jsonc ("" = none).
        var label = "" }
    struct SelectionMark: Equatable { let card: Int; let row: Int; let carrying: Bool }
    /// A window in the bottom strip and why it's on no card ("minimized", "app hidden", ...).
    struct Other: Equatable { let row: Row; let reason: String }
    let name: String
    /// The search typed so far ("" = none).
    var query = ""
    var querySelected = false
    let cards: [CardContent]
    let layout: OverviewModel.Layout
    let selection: SelectionMark?
    /// The bottom strip (only on one display): the windows that fit, how many there are in all.
    var others: [Other] = []
    var othersTotal = 0
    var othersLayout: OverviewModel.OthersLayout?
    /// The keyboard-selected tile on the strip's current page.
    var othersSelected: Int?
}

/// One display's overview, built from layers so the GPU does the work:
/// - the tint is the view layer's background colour (no full-screen CPU drawing, no
///   full-screen backing image);
/// - each card is a layer with a corner radius, a border and a shadow from a `shadowPath`
///   (GPU shadow), holding one image of its text and icons — rendered once per card content
///   and cached, so an unchanged card is never redrawn;
/// - the selection ring is its own layer that moves.
/// Layer coordinates are bottom-left; the model's frames are top-left, so y is flipped here.
@MainActor
final class OverviewView: NSView {
    unowned let controller: OverviewController
    private(set) var content: OverviewContent?

    private let header = CALayer()
    private var headerKey: String?
    private var cardLayers: [CALayer] = []          // card (background, border, shadow)
    private var imageLayers: [CALayer] = []         // its text + icons
    private let ring = CAShapeLayer()
    /// The bottom strip of windows on no card: one layer, its whole content in one image.
    private let strip = CALayer()
    private struct StripKey: Equatable { let size: CGSize; let scale: CGFloat; let total, page: Int; let others: [OverviewContent.Other] }
    private var stripKey: StripKey?
    /// Rendered card images by content (pruned to the cards currently shown).
    private var images: [CardKey: CGImage] = [:]
    private var imageKeys: [CardKey?] = []

    static let tint = CGColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 0.55)
    static let activeFill = CGColor(red: 0.10, green: 0.16, blue: 0.28, alpha: 0.92)
    static let fill = CGColor(red: 0.11, green: 0.115, blue: 0.14, alpha: 0.92)
    static let green = CGColor(red: 0.36, green: 0.86, blue: 0.52, alpha: 1)
    static let blue = CGColor(red: 0.35, green: 0.6, blue: 1, alpha: 0.95)
    static let faint = CGColor(gray: 1, alpha: 0.12)

    init(controller: OverviewController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Monarch overview: workspace cards. Arrows move, Return goes, Escape closes.")
        header.anchorPoint = .zero
        ring.fillColor = nil
        ring.lineWidth = 2.5
        ring.anchorPoint = .zero
        ring.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Self.tint }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) { if !controller.key(event, down: true) { super.keyDown(with: event) } }
    override func keyUp(with event: NSEvent) { if !controller.key(event, down: false) { super.keyUp(with: event) } }
    override func mouseDown(with event: NSEvent) { controller.mouseDown(at: Self.axMouse(), right: false) }
    override func rightMouseDown(with event: NSEvent) { controller.mouseDown(at: Self.axMouse(), right: true) }
    override func mouseDragged(with event: NSEvent) { controller.mouseDragged(to: Self.axMouse()) }
    override func mouseUp(with event: NSEvent) { controller.mouseUp(at: Self.axMouse()) }
    override func scrollWheel(with event: NSEvent) { controller.scrollWheel(event, at: Self.axMouse()) }

    /// Cursor in AX coordinates, valid across displays even mid-drag.
    static func axMouse() -> CGPoint { AutoFocusManager.cursor() }

    // MARK: Layers

    /// Drops every card layer, the rendered card images and the header: the overview is closed
    /// far more than it's open, so its bitmaps aren't kept. The next `apply` builds them again.
    func purge() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in cardLayers { l.removeFromSuperlayer() }
        cardLayers = []
        imageLayers = []
        imageKeys = []
        images = [:]
        header.contents = nil
        headerKey = nil
        strip.contents = nil
        strip.isHidden = true
        stripKey = nil
        ring.isHidden = true
        CATransaction.commit()
    }

    func apply(_ c: OverviewContent, scale: CGFloat) {
        content = c
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.backgroundColor = Self.tint
        let H = bounds.height
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }

        // Header: display name + hint, rendered when the name or width changes.
        let hRect = CGRect(x: 44, y: 34, width: max(0, bounds.width - 88), height: 34)
        let hKey = "\(c.name)|\(c.query)|\(c.querySelected)|\(Int(hRect.width))|\(scale)"
        if header.superlayer == nil { root.addSublayer(header) }
        if hKey != headerKey, let img = Self.renderHeader(c.name, query: c.query, selected: c.querySelected, size: hRect.size, scale: scale) {
            header.contents = img
            header.contentsScale = scale
            headerKey = hKey
        }
        header.frame = flip(hRect)

        // Cards.
        while cardLayers.count < c.cards.count {
            let card = CALayer()
            card.cornerRadius = 16
            card.shadowColor = .black
            card.shadowOpacity = 0.45
            card.shadowRadius = 8
            card.shadowOffset = CGSize(width: 0, height: -3)
            let img = CALayer()
            img.anchorPoint = .zero
            card.addSublayer(img)
            root.insertSublayer(card, below: ring)
            cardLayers.append(card)
            imageLayers.append(img)
            imageKeys.append(nil)
        }
        if ring.superlayer == nil { root.addSublayer(ring) }
        for i in c.cards.count..<cardLayers.count { cardLayers[i].isHidden = true }

        var used = Set<CardKey>()
        for (i, card) in c.cards.enumerated() {
            let l = cardLayers[i]
            l.isHidden = false
            let f = flip(card.frame)
            if l.frame != f {
                l.frame = f
                l.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerWidth: 16, cornerHeight: 16, transform: nil)
            }
            l.backgroundColor = card.card.isActive ? Self.activeFill : Self.fill
            if card.isDropTarget { l.borderColor = Self.green; l.borderWidth = 2.5 }
            else if card.card.isActive { l.borderColor = Self.blue; l.borderWidth = 2 }
            else { l.borderColor = Self.faint; l.borderWidth = 1 }

            let key = CardKey(card, layout: c.layout, scale: scale)
            used.insert(key)
            if imageKeys[i] != key {
                let img = images[key] ?? Self.renderCard(card, layout: c.layout, scale: scale)
                images[key] = img
                imageLayers[i].contents = img
                imageLayers[i].contentsScale = scale
                imageKeys[i] = key
            }
            // The image covers only the header and rows (top-aligned); the rest of the card is
            // plain fill from the layer itself, so tall cards don't cost tall bitmaps.
            let ih = Self.contentHeight(card, layout: c.layout)
            imageLayers[i].frame = CGRect(x: 0, y: f.height - ih, width: f.width, height: ih)
        }
        images = images.filter { used.contains($0.key) }

        // Bottom strip: windows on no card.
        if let l = c.othersLayout {
            if strip.superlayer == nil {
                strip.anchorPoint = .zero
                strip.cornerRadius = 16
                strip.borderWidth = 1
                strip.borderColor = Self.faint
                strip.backgroundColor = Self.fill
                root.insertSublayer(strip, below: ring)
            }
            strip.isHidden = false
            strip.frame = flip(l.strip)
            let key = StripKey(size: l.strip.size, scale: scale, total: c.othersTotal, page: l.page, others: c.others)
            if key != stripKey {
                strip.contents = Self.renderStrip(c.others, total: c.othersTotal, layout: l, scale: scale)
                strip.contentsScale = scale
                stripKey = key
            }
        } else {
            strip.isHidden = true
            strip.contents = nil
            stripKey = nil
        }

        // Selection ring.
        if let s = c.selection, let r = Self.selectionRect(s, in: c) {
            let f = flip(r)
            ring.isHidden = false
            ring.strokeColor = s.carrying ? Self.green : CGColor(gray: 1, alpha: 0.95)
            if ring.frame.size != f.size {
                ring.path = CGPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerWidth: 11, cornerHeight: 11, transform: nil)
            }
            ring.frame = f
        } else if let k = c.othersSelected, let l = c.othersLayout, k < l.tiles.count {
            let f = flip(l.tiles[k].insetBy(dx: -3, dy: -3))
            ring.isHidden = false
            ring.strokeColor = CGColor(gray: 1, alpha: 0.95)
            if ring.frame.size != f.size {
                ring.path = CGPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerWidth: 12, cornerHeight: 12, transform: nil)
            }
            ring.frame = f
        } else {
            ring.isHidden = true
        }
        CATransaction.commit()
    }

    /// The selection ring: a row, or the whole card when row is 0 (top-left coordinates).
    static func selectionRect(_ s: OverviewContent.SelectionMark, in c: OverviewContent) -> CGRect? {
        guard s.card < c.cards.count else { return nil }
        let f = c.cards[s.card].frame
        return s.row > 0
            ? CGRect(x: f.minX + 7, y: f.minY + c.layout.rowsTop + CGFloat(s.row - 1) * c.layout.rowHeight - 3,
                     width: f.width - 14, height: c.layout.rowHeight + 2)
            : f.insetBy(dx: 3, dy: 3)
    }

    // MARK: Rendering (into bitmaps of each card's drawn area)

    /// Height of what a card draws: header, rows and the "+N more" line (at most the card).
    static func contentHeight(_ card: OverviewContent.CardContent, layout: OverviewModel.Layout) -> CGFloat {
        OverviewModel.contentHeight(rows: card.rows.count, more: card.more, cardHeight: card.frame.height, layout: layout)
    }

    /// What a card image depends on.
    struct CardKey: Hashable {
        let w: Int, h: Int, scale: Int
        let workspace: Int, isPlus: Bool, isActive: Bool, count: Int, more: Int, above: Int
        let rows: [OverviewContent.Row]
        let label: String
        let rowsTop: Int, rowHeight: Int
        init(_ c: OverviewContent.CardContent, layout: OverviewModel.Layout, scale: CGFloat) {
            w = Int(c.frame.width); h = Int(c.frame.height); self.scale = Int(scale * 100)
            workspace = c.card.workspace; isPlus = c.card.isPlus; isActive = c.card.isActive
            count = c.card.windows.count; more = c.more; above = c.above; label = c.label
            rows = c.rows
            rowsTop = Int(layout.rowsTop); rowHeight = Int(layout.rowHeight)
        }
    }

    /// Draws with a flipped (top-left) graphics context into a bitmap of `size` points.
    static func render(size: CGSize, scale: CGFloat, _ draw: () -> Void) -> CGImage? {
        let pw = Int((size.width * scale).rounded()), ph = Int((size.height * scale).rounded())
        guard pw > 0, ph > 0,
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    static func renderHeader(_ name: String, query: String = "", selected: Bool = false, size: CGSize, scale: CGFloat) -> CGImage? {
        render(size: size, scale: scale) {
            let header = NSMutableAttributedString(string: name + "   ", attributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: NSColor.white])
            if query.isEmpty {
                header.append(NSAttributedString(string: "type to search · click / ↩ go · drag, hold Space + arrows, or ⇧ 1…0, to move · ⌘W close · ⌘M minimize · ⌘Q quit app · Esc close", attributes: [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
            } else {
                let blue = NSColor(red: 0.40, green: 0.64, blue: 1.00, alpha: 1)
                let font = NSFont.systemFont(ofSize: 17, weight: .semibold)
                header.append(NSAttributedString(string: "⌕ ", attributes: [.font: font, .foregroundColor: blue]))
                // ⌘A: shown selected, like a text field's selection.
                header.append(NSAttributedString(string: query, attributes: selected
                    ? [.font: font, .foregroundColor: NSColor.white, .backgroundColor: blue.withAlphaComponent(0.55)]
                    : [.font: font, .foregroundColor: blue]))
                if !selected { header.append(NSAttributedString(string: "▏", attributes: [.font: font, .foregroundColor: blue])) }
                header.append(NSAttributedString(string: "    ↩ go · ⌫ edit · Esc clear search", attributes: [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
            }
            header.draw(with: NSRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// The bottom strip: a label on the left, a tile per window (icon, app, title, why it's on
    /// no card), and "+N more" when they don't all fit. Drawn in the strip's own coordinates.
    static func renderStrip(_ others: [OverviewContent.Other], total: Int,
                                        layout l: OverviewModel.OthersLayout, scale: CGFloat) -> CGImage? {
        render(size: l.strip.size, scale: scale) {
            let o = l.strip.origin
            let label = NSMutableAttributedString(string: "Not on a workspace\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white])
            let pageNote = l.pages > 1 ? " · page \(l.page + 1)/\(l.pages)" : ""
            label.append(NSAttributedString(string: "\(total) window\(total == 1 ? "" : "s") · click to show" + pageNote, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
            let labelW = (l.tiles.first ?? l.more ?? l.strip).minX - o.x - 24
            label.draw(with: NSRect(x: 18, y: (l.strip.height - 36) / 2, width: max(0, labelW), height: 40),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            for (other, f) in zip(others, l.tiles) {
                let r = f.offsetBy(dx: -o.x, dy: -o.y)
                NSColor(white: 1, alpha: 0.06).setFill()
                NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                other.row.icon?.draw(in: NSRect(x: r.minX + 10, y: r.midY - 14, width: 28, height: 28), from: .zero,
                                     operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let tx = r.minX + 46, tw = r.width - 54 - 22
                drawClose(OverviewModel.closeButton(tile: r))
                (other.row.appName as NSString).draw(with: NSRect(x: tx, y: r.minY + 6, width: tw, height: 16),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .bold), .foregroundColor: NSColor.white])
                let title = other.row.title.isEmpty || other.row.title == other.row.appName ? "(no title)" : other.row.title
                (title as NSString).draw(with: NSRect(x: tx, y: r.minY + 22, width: tw, height: 15),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor(white: 1, alpha: 0.65)])
                (other.reason as NSString).draw(with: NSRect(x: tx, y: r.minY + 38, width: tw, height: 14),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor(red: 1, green: 0.78, blue: 0.4, alpha: 0.9)])
            }
            if let m = l.more {
                let r = m.offsetBy(dx: -o.x, dy: -o.y)
                ("More ›  \(total - l.first - others.count > 0 ? "\(total - l.first - others.count) after these" : "back to first")" as NSString).draw(with: NSRect(x: r.minX + 12, y: r.midY - 9, width: r.width - 24, height: 18),
                    options: [.usesLineFragmentOrigin], attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor(white: 1, alpha: 0.6)])
            }
        }
    }

    /// A small round × (the window's close button in the overview).
    static func drawClose(_ r: CGRect) {
        NSColor(white: 1, alpha: 0.10).setFill()
        NSBezierPath(ovalIn: r).fill()
        let x = NSBezierPath()
        let i = r.insetBy(dx: r.width * 0.32, dy: r.height * 0.32)
        x.move(to: NSPoint(x: i.minX, y: i.minY)); x.line(to: NSPoint(x: i.maxX, y: i.maxY))
        x.move(to: NSPoint(x: i.maxX, y: i.minY)); x.line(to: NSPoint(x: i.minX, y: i.maxY))
        x.lineWidth = 1.6; x.lineCapStyle = .round
        NSColor(white: 1, alpha: 0.75).setStroke(); x.stroke()
    }

    static func renderCard(_ card: OverviewContent.CardContent, layout: OverviewModel.Layout, scale: CGFloat) -> CGImage? {
        let size = CGSize(width: card.frame.width, height: contentHeight(card, layout: layout))
        return render(size: size, scale: scale) {
            let w = size.width
            let n = card.card.windows.count
            let head = NSMutableAttributedString(string: (card.card.isPlus ? "+" : "\(card.card.workspace)" + (card.label.isEmpty ? "" : " " + card.label)) + "   ", attributes: [
                .font: NSFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: NSColor.white])
            let sub = card.card.isPlus ? "drop here → workspace \(card.card.workspace)"
                : "\(n) window\(n == 1 ? "" : "s")" + (card.card.isActive ? "  ·  active" : "")
            head.append(NSAttributedString(string: sub, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 1, alpha: 0.6)]))
            head.draw(with: NSRect(x: 18, y: 12, width: w - 36, height: 34), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            var ry = layout.rowsTop
            for (r, row) in card.rows.enumerated() {
                let rr = NSRect(x: 10, y: ry, width: w - 20, height: layout.rowHeight - 4)
                NSColor(white: 1, alpha: 0.05).setFill()
                NSBezierPath(roundedRect: rr, xRadius: 9, yRadius: 9).fill()
                row.icon?.draw(in: NSRect(x: 16, y: ry + 4, width: 28, height: 28), from: .zero,
                               operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let t = NSMutableAttributedString(string: row.appName + "  ", attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white])
                if row.title != row.appName {
                    t.append(NSAttributedString(string: row.title, attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 1, alpha: 0.6)]))
                }
                t.draw(with: NSRect(x: 52, y: ry + 9, width: w - 100, height: 20), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                drawClose(OverviewModel.closeButton(row: r, card: CGRect(origin: .zero, size: card.frame.size), layout: layout))
                ry += layout.rowHeight
            }
            if card.more > 0 {
                let below = card.more - card.above
                let line = [card.above > 0 ? "↑ \(card.above) above" : nil, below > 0 ? "+\(below) more" : nil]
                    .compactMap { $0 }.joined(separator: "   ·   ")
                (line as NSString).draw(in: NSRect(x: 18, y: ry + 10, width: w - 36, height: 20), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 1, alpha: 0.5)])
            }
        }
    }
}
