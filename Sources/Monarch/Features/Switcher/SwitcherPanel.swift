import AppKit
import MonarchCore
import MonarchKit

/// One switcher tile.
struct SwitcherItem {
    let id: CGWindowID
    let appName: String
    let title: String
    /// Under the icon: `heading`, and `detail` on a second line (VS Code: folder, then file).
    var heading: String { lines.heading }
    var detail: String? { lines.detail }
    let lines: (heading: String, detail: String?)
    let icon: NSImage?
    let onBuiltin: Bool        // screen dot colour: MacBook green, monitor blue
    let workspace: Int
    let workspaceShown: Bool
    /// Minimized: listed last, drawn faded; `workspace` is where it was minimized from when
    /// `originKnown`.
    var minimized = false
    var originKnown = false
}

/// The ⌘Tab panel: Liquid Glass (macOS 26), icons in a row, screen dot and workspace badge on
/// each icon, the title under it, and a footer line for the selected window.
///
/// Created once at launch and kept hidden, so the first ⌘Tab shows without delay. Changing the
/// selection only redraws this one view.
@MainActor
final class SwitcherPanel {
    // Proportions of the panel.
    enum G {
        static let pad: CGFloat = 24, cell: CGFloat = 116, icon: CGFloat = 84, titleH: CGFloat = 18, detailH: CGFloat = 15
        static let legend: CGFloat = 24, footer: CGFloat = 34, radius: CGFloat = 34
        static let monitor = NSColor(red: 0.30, green: 0.62, blue: 1.00, alpha: 1)
        static let macbook = NSColor(red: 0.36, green: 0.86, blue: 0.52, alpha: 1)
    }

    let panel: NSPanel
    private let view = SwitcherView()
    private let glass: NSView

    /// Mouse: hovering a tile selects it, clicking picks it.
    var onHover: ((Int) -> Void)? { get { view.onHover } set { view.onHover = newValue } }
    var onClick: ((Int) -> Void)? { get { view.onClick } set { view.onClick = newValue } }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.colorSpace = .sRGB        // the display's own needs more ColorSync tables (272 KB each) in Monarch
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true

        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = G.radius
            g.tintColor = NSColor(white: 0.04, alpha: 0.55)    // dark tint keeps text readable on any wallpaper
            g.contentView = view
            glass = g
        } else {
            let v = NSVisualEffectView()
            v.material = .hudWindow
            v.state = .active
            v.blendingMode = .behindWindow
            v.wantsLayer = true
            v.layer?.cornerRadius = G.radius
            v.layer?.masksToBounds = true
            view.autoresizingMask = [.width, .height]
            v.addSubview(view)
            glass = v
        }
        panel.contentView = glass
    }

    var isVisible: Bool { panel.isVisible }

    /// Lays out `items` centred on `screenFrame` (Cocoa coordinates) without showing it.
    func load(_ items: [SwitcherItem], selected: Int, screenFrame: NSRect, twoScreens: Bool) {
        let n = CGFloat(max(items.count, 1))
        let scale = min(1, (screenFrame.width * 0.92 - G.pad * 2) / (n * G.cell))
        let cell = G.cell * scale
        let top = twoScreens ? G.legend : 0
        // A second line under the icons when any tile has one.
        let tileH = cell + G.titleH + (items.contains { $0.detail != nil } ? G.detailH : 0)
        let w = n * cell + G.pad * 2
        let h = top + tileH + G.pad * 2 + G.footer
        let frame = NSRect(x: (screenFrame.midX - w / 2).rounded(), y: (screenFrame.midY - h / 2).rounded(), width: w, height: h)
        panel.setFrame(frame, display: false)
        glass.frame = NSRect(origin: .zero, size: frame.size)
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.configure(items: items, selected: selected, cell: cell, iconSize: G.icon * scale, top: top, tileH: tileH)
    }

    func select(_ index: Int) { view.select(index) }

    /// Draws the tiles now (while hidden), so showing it later costs no drawing.
    func drawNow() { view.displayIfNeeded() }

    /// Shows the panel once, invisibly, so the first real ⌘Tab doesn't pay for macOS creating
    /// the window's backing and the glass effect.
    func prewarm() {
        panel.alphaValue = 0
        panel.setFrame(NSRect(x: 0, y: 0, width: 200, height: 100), display: false)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    func show() { panel.orderFrontRegardless() }

    /// Hides it and lets go of the drawn tiles: with many windows that bitmap is several MB
    /// (about 6 MB for a full-width row on a Retina screen). Shrinking the panel drops the view's
    /// backing store; the next `load` sizes it again and the tiles are redrawn.
    /// Shrunk (invisible) before it's ordered out: once out, the old surface would stay.
    func hide() {
        let shown = panel.isVisible
        if shown { panel.alphaValue = 0 }
        view.clear()
        let tiny = NSRect(x: 0, y: 0, width: 1, height: 1)
        panel.setFrame(tiny, display: shown)
        glass.frame = tiny
        view.frame = tiny
        guard shown else { return }                 // a quick tap never showed it
        panel.displayIfNeeded()
        CATransaction.flush()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// Screen rect of the panel in AX coordinates is not needed: clicks arrive through the view.
    func contains(screenPoint p: NSPoint) -> Bool { panel.isVisible && panel.frame.contains(p) }
}
