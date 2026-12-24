import AppKit
import MonarchCore
import MonarchKit

@MainActor
final class AppExposePanel {
    static let headerIcon: CGFloat = 44
    static let cardIcon: CGFloat = 72
    private let panel: OverlayKeyPanel
    private let blur: NSVisualEffectView
    private let view: AppExposeView

    init(controller: AppExposeController) {
        panel = OverlayKeyPanel()
        panel.acceptsMouseMovedEvents = true
        panel.onResignKey = { [weak controller] in controller?.keyPanelResigned() }
        blur = OverlayKeyPanel.makeBlur()
        view = AppExposeView(controller: controller)
        view.autoresizingMask = [.width, .height]
        blur.addSubview(view)
        panel.contentView = blur
    }

    func load(header: AppExposeHeader, items: [AppExposeItem], layout: AppExposeModel.Layout, selected: Int, display: Display,
              pictures: [CGWindowID: CGImage]) {
        let frame = NSScreen.screen(for: display.id)?.frame ?? .zero
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        blur.frame = NSRect(origin: .zero, size: frame.size)
        view.frame = blur.bounds
        view.configure(header: header, items: items, layout: layout, selected: selected, pictures: pictures)
    }

    func select(_ i: Int) { view.select(i) }
    func header(_ h: AppExposeHeader) { view.setHeader(h) }
    func picture(for id: CGWindowID, image: CGImage) { view.picture(for: id, image: image) }

    func show(on display: Display) {
        let animated = !Motion.reduced
        panel.alphaValue = animated ? 0 : 1
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(view)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                panel.animator().alphaValue = 1
            }
        }
    }

    /// Hides it and lets go of the drawn cards: a full-screen bitmap isn't kept while closed.
    /// Shrunk (invisible) before it's ordered out: a window that is already out keeps its old
    /// full-size surface, 8 MB on a 1920 × 1080 display.
    func hide() {
        panel.alphaValue = 0
        view.clear()
        let tiny = NSRect(x: 0, y: 0, width: 1, height: 1)
        panel.setFrame(tiny, display: true)
        blur.frame = tiny
        view.frame = tiny
        panel.displayIfNeeded()
        CATransaction.flush()
        panel.orderOut(nil)
    }
}
