import AppKit
import MonarchCore
import MonarchKit

/// Draws the tiles. Flipped, so y grows downwards.
@MainActor
final class SwitcherView: NSView {
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?

    private var items: [SwitcherItem] = []
    private var selected = 0
    private var cell: CGFloat = 116, iconSize: CGFloat = 84, top: CGFloat = 0, tileH: CGFloat = 134
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(items: [SwitcherItem], selected: Int, cell: CGFloat, iconSize: CGFloat, top: CGFloat, tileH: CGFloat) {
        self.items = items
        self.selected = selected
        self.cell = cell
        self.iconSize = iconSize
        self.top = top
        self.tileH = tileH
        needsDisplay = true
        updateTrackingAreas()
    }

    /// Forgets the tiles (and their icons) and the drawn bitmap.
    func clear() {
        items = []
        selected = 0
        layer?.contents = nil
    }

    /// Repaints only the old and new tile and the footer, not every tile and its shadow.
    func select(_ i: Int) {
        guard i != selected else { return }
        let old = selected
        selected = i
        setNeedsDisplay(column(old))
        setNeedsDisplay(column(i))
        setNeedsDisplay(footerRect)
    }

    /// Tile `i` from the top of the selection highlight to the bottom of its title.
    private func column(_ i: Int) -> NSRect {
        let G = SwitcherPanel.G.self
        return NSRect(x: G.pad + CGFloat(i) * cell - 2, y: G.pad + top - 8, width: cell + 4, height: tileH + 14)
    }

    private var footerRect: NSRect {
        let G = SwitcherPanel.G.self
        return NSRect(x: G.pad, y: G.pad + top + tileH + 8, width: bounds.width - G.pad * 2, height: G.footer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private func index(at p: NSPoint) -> Int? {
        let G = SwitcherPanel.G.self
        let x = p.x - G.pad, y = p.y - G.pad - top + 4
        guard x >= 0, y >= 0, y <= tileH + 6 else { return nil }
        let i = Int(x / cell)
        return i < items.count ? i : nil
    }

    override func mouseMoved(with event: NSEvent) {
        if let i = index(at: convert(event.locationInWindow, from: nil)), i != selected { onHover?(i) }
    }

    override func mouseDown(with event: NSEvent) {
        if let i = index(at: convert(event.locationInWindow, from: nil)) { onClick?(i) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let G = SwitcherPanel.G.self
        guard !items.isEmpty else { return }

        // Legend: which dot colour is which screen.
        if top > 0 {
            let lx = G.pad + 4, ly: CGFloat = 12
            dot(at: NSPoint(x: lx + 4, y: ly + 7), r: 3.5, color: G.monitor, ring: false)
            TextDrawing.draw("Monitor", in: NSRect(x: lx + 12, y: ly, width: 60, height: 16), size: 11, weight: .regular, alpha: 0.5, align: .left)
            dot(at: NSPoint(x: lx + 78, y: ly + 7), r: 3.5, color: G.macbook, ring: false)
            TextDrawing.draw("MacBook", in: NSRect(x: lx + 86, y: ly, width: 70, height: 16), size: 11, weight: .regular, alpha: 0.5, align: .left)
        }

        // Selection.
        let sel = NSRect(x: G.pad + CGFloat(selected) * cell, y: G.pad + top - 4, width: cell, height: tileH + 6)
        let selPath = NSBezierPath(roundedRect: sel, xRadius: 20, yRadius: 20)
        NSColor(white: 1, alpha: 0.13).setFill(); selPath.fill()
        NSColor(white: 1, alpha: 0.22).setStroke(); selPath.lineWidth = 1; selPath.stroke()

        for (i, item) in items.enumerated() where column(i).intersects(dirtyRect) {
            let cx = G.pad + CGFloat(i) * cell, iy = G.pad + top
            let ix = cx + (cell - iconSize) / 2
            let iconRect = NSRect(x: ix, y: iy + (cell - iconSize) / 2 - 2, width: iconSize, height: iconSize)
            if let icon = item.icon {
                // The shadow is baked into the cached bitmap (AppIcons): a plain image copy here.
                let m = AppIcons.shadowMargin * (iconSize / SwitcherPanel.G.icon)
                icon.draw(in: iconRect.insetBy(dx: -m, dy: -m), from: .zero, operation: .sourceOver,
                          fraction: item.minimized ? 0.45 : 1, respectFlipped: true, hints: nil)
            }
            let screenColor = item.onBuiltin ? G.macbook : G.monitor
            if top > 0 {                                                     // screen dot, top-right
                dot(at: NSPoint(x: iconRect.maxX - 9 * 0.4, y: iconRect.minY + 2 + 9 * 0.3), r: 4.5, color: screenColor, ring: true)
            }
            // Workspace badge, bottom-left, in the screen's colour; faded when hidden.
            let badge = NSRect(x: ix - 3, y: iconRect.maxY - 18, width: 20, height: 18)
            let bp = NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6)
            screenColor.withAlphaComponent(item.workspaceShown ? 0.95 : 0.45).setFill(); bp.fill()
            NSColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 0.9).setStroke(); bp.lineWidth = 1.5; bp.stroke()
            TextDrawing.draw(item.workspace == ParkedWindow.scratchpadWorkspace ? "S" : "\(item.workspace)", in: badge.offsetBy(dx: 0, dy: 1.5), size: 11.5, weight: .bold,
                 alpha: item.workspaceShown ? 1 : 0.8, align: .center)
            // Title under the icon; VS Code: its folder, and the rest of the title below.
            let t = item.heading.isEmpty ? item.appName : item.heading
            TextDrawing.draw(t, in: NSRect(x: cx + 6, y: iy + cell - 2, width: cell - 12, height: G.titleH),
                 size: 10.5, weight: item.detail != nil ? .semibold : .regular, alpha: i == selected ? 1 : 0.5, align: .center)
            if let d = item.detail {
                TextDrawing.draw(d, in: NSRect(x: cx + 6, y: iy + cell - 2 + G.titleH - 2, width: cell - 12, height: G.detailH),
                     size: 9.5, weight: .regular, alpha: i == selected ? 0.75 : 0.38, align: .center)
            }
        }

        // Footer: app name, title, workspace.
        guard footerRect.intersects(dirtyRect) else { return }
        let s = items[selected]
        let footer = NSMutableAttributedString()
        let para = TextDrawing.paragraph(.center)
        footer.append(NSAttributedString(string: s.appName, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor(white: 1, alpha: 0.98)]))
        if !s.title.isEmpty && s.title != s.appName {
            footer.append(NSAttributedString(string: "   " + s.title, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
        }
        let place = s.minimized ? (s.originKnown ? "   ·  minimized, from workspace \(s.workspace)" : "   ·  minimized")
            : s.workspace == ParkedWindow.scratchpadWorkspace ? "   ·  scratchpad (hidden)"
            : "   ·  workspace \(s.workspace)" + (s.workspaceShown ? "" : " (hidden)")
        footer.append(NSAttributedString(string: place, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold),
            .foregroundColor: s.workspaceShown ? NSColor(red: 0.45, green: 0.68, blue: 1, alpha: 1) : NSColor(white: 1, alpha: 0.45)]))
        footer.append(NSAttributedString(string: "     ⌘W close · ⌘Q quit app", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 1, alpha: 0.35)]))
        footer.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: footer.length))
        footer.draw(with: NSRect(x: G.pad, y: G.pad + top + tileH + 12, width: bounds.width - G.pad * 2, height: G.footer - 10),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func dot(at c: NSPoint, r: CGFloat, color: NSColor, ring: Bool) {
        let p = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        color.setFill(); p.fill()
        if ring { NSColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 0.9).setStroke(); p.lineWidth = 2; p.stroke() }
    }
}
