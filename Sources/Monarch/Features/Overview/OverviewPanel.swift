import AppKit
import MonarchCore
import MonarchKit

@MainActor
final class OverviewPanel {
    private let panel: OverlayKeyPanel
    private let view: OverviewView

    init(controller: OverviewController) {
        // Not deferred, so the window exists now (prewarm) instead of at the first open.
        panel = OverlayKeyPanel()
        panel.acceptsMouseMovedEvents = true
        panel.onResignKey = { [weak controller] in controller?.keyPanelResigned() }

        let blur = OverlayKeyPanel.makeBlur()
        view = OverviewView(controller: controller)
        view.autoresizingMask = [.width, .height]
        blur.addSubview(view)
        panel.contentView = blur
    }

    func load(display: Display, content: OverviewContent) {
        let screen = NSScreen.screen(for: display.id)
        let frame = screen?.frame ?? .zero
        if panel.frame != frame {                          // refreshes while open: usually unchanged
            panel.setFrame(frame, display: false)
            view.frame = panel.contentView?.bounds ?? .zero
        }
        view.apply(content, scale: screen?.backingScaleFactor ?? 2)
    }

    /// Selection and drop-target changes: the ring moves, a border changes; nothing is redrawn.
    func update(content: OverviewContent) { view.apply(content, scale: panel.backingScaleFactor) }

    /// Shows the window once, invisibly, so WindowServer creates it and the blur now rather
    /// than on the first real open.
    ///
    /// The panel stays up (at alpha 0) until Core Animation has committed its first frame:
    /// hidden in the same pass, WindowServer may never draw it and the blur isn't warmed up.
    func prewarm() {
        guard !panel.isVisible else { return }
        let gen = generation
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // One more frame for WindowServer to composite it, then hide (unless it was opened).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                    self.view.purge()             // the window and blur stay warm; the cards don't
                }
            }
        }
        CATransaction.commit()
        CATransaction.flush()
    }

    /// Bumped by every show / hide / finish so an old animation's completion can't hide a
    /// panel that was opened again meanwhile.
    private var generation = 0

    func show(animated: Bool) {
        generation += 1
        resetTransform()
        let animated = animated && !Motion.reduced
        panel.alphaValue = animated ? 0 : 1
        panel.orderFrontRegardless()
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.06            // opening costs almost nothing now: keep the fade short
                panel.animator().alphaValue = 1
            }
        }
    }

    func makeKey() { panel.makeKey(); panel.makeFirstResponder(view) }
    /// This display's panel has the keyboard.
    var isKey: Bool { panel.isKeyWindow }
    /// True if `window` is this display's panel (the one a key event came from).
    func owns(_ window: NSWindow?) -> Bool { window === panel }
    func hide() { generation += 1; resetTransform(); panel.orderOut(nil); view.purge() }

    // Interactive: window alpha plus a slight zoom of the content (1.04 → 1 as it opens).

    func prepareInteractive(visibility: Double) {
        generation += 1
        if let l = layer { l.removeAllAnimations() }
        setVisibility(visibility)
        panel.orderFrontRegardless()
    }

    func setVisibility(_ v: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.alphaValue = CGFloat(v)
        layer?.sublayerTransform = zoom(v)
        CATransaction.commit()
    }

    func finish(visible: Bool, from v: Double, velocity: Double) {
        generation += 1
        let gen = generation
        let target = visible ? 1.0 : 0.0
        let remaining = abs(target - v)
        guard remaining > 0.001 else {
            setVisibility(target)
            if !visible { hide() }
            return
        }
        // Critically damped spring, started at the fingers' speed (in units of the remaining distance).
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        spring.mass = 1; spring.stiffness = 300; spring.damping = 2 * (300.0).squareRoot()
        spring.initialVelocity = CGFloat(max(0, min(abs(velocity) / remaining, 20)))
        spring.fromValue = NSValue(caTransform3D: zoom(v))
        spring.toValue = NSValue(caTransform3D: zoom(target))
        let duration = min(spring.settlingDuration, 0.35)
        spring.duration = duration
        layer?.sublayerTransform = zoom(target)
        layer?.add(spring, forKey: "zoom")
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration * 0.8
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1)
            panel.animator().alphaValue = CGFloat(target)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, !visible else { return }
                self.hide()
            }
        })
    }

    private var layer: CALayer? {
        guard let v = panel.contentView else { return nil }
        if !v.wantsLayer { v.wantsLayer = true }
        return v.layer
    }

    private func zoom(_ v: Double) -> CATransform3D {
        guard let b = panel.contentView?.bounds, b.width > 0 else { return CATransform3DIdentity }
        let s = CGFloat(1.04 - 0.04 * v)
        // Layer-backed views anchor at (0, 0): scale around the centre.
        var t = CATransform3DMakeTranslation(b.midX, b.midY, 0)
        t = CATransform3DScale(t, s, s, 1)
        return CATransform3DTranslate(t, -b.midX, -b.midY, 0)
    }

    private func resetTransform() {
        layer?.removeAllAnimations()
        layer?.sublayerTransform = CATransform3DIdentity
    }
}
