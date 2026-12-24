import AppKit
import MonarchCore
import MonarchKit

/// The workspace indicator near the bottom of a screen: 1–9 and 0 (10), active filled blue, used bright,
/// empty dim, a green ring on the target of ⌥⇧ N. The blue highlight glides from the old
/// workspace to the new one (Core Animation, on the GPU). One panel, reused.
@MainActor
final class WorkspaceHUD {
    /// One digit's width, the padding at either end, the pill's height: shared with `HUDView`.
    fileprivate static let cell: CGFloat = 34, pad: CGFloat = 12, height: CGFloat = 54
    fileprivate static let width = CGFloat(WorkspaceState.count) * cell + 2 * pad

    private var panel: NSPanel?
    private let digits = HUDView()
    private let highlight = CALayer()
    private var hideWork: DispatchWorkItem?
    /// Workspace names from config.jsonc, shown under the digits (the active one's, and the target's).
    var names: [Int: String] = [:]

    func flash(on display: Display, state: WorkspaceState, from: Int?, target: Int?) {
        let panel = self.panel ?? make()
        let act = state.activeWorkspace(display.uuid)
        digits.active = act
        digits.used = state.used(on: display.uuid)
        digits.target = target
        digits.label = names[target ?? act]
        digits.message = nil
        digits.needsDisplay = true

        place(panel, on: display)
        highlight.isHidden = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Reduce Motion: straight on the new workspace, no glide from the old one.
        highlight.frame = cellRect(Motion.reduced ? act : (from ?? act))
        CATransaction.commit()
        panel.showOpaque()
        let spoken = { (n: Int) in "\(n)" + (self.names[n].map { ", \($0)" } ?? "") }
        Motion.announce(target.map { "Sent to workspace \(spoken($0))" } ?? "Workspace \(spoken(act))")
        if let from, from != act, !Motion.reduced {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.24)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1))  // ease-out
            highlight.frame = cellRect(act)
            CATransaction.commit()
        }
        scheduleHide(after: 0.7)
    }

    /// A one-line message in the same pill ("All windows back").
    func toast(_ text: String, on display: Display?) {
        guard let display else { return }
        let panel = self.panel ?? make()
        digits.message = text
        digits.needsDisplay = true
        highlight.isHidden = true
        place(panel, on: display)
        panel.showOpaque()
        Motion.announce(text)
        scheduleHide(after: 0.9)
    }

    private func cellRect(_ n: Int) -> CGRect {
        CGRect(x: Self.pad + CGFloat(n - 1) * Self.cell + 3, y: 10, width: Self.cell - 6, height: Self.height - 20)
    }

    private func place(_ panel: NSPanel, on display: Display) {
        let width = Self.width
        // Display rects are in AX coordinates; panels need Cocoa coordinates.
        let screen = NSScreen.screen(for: display.id) ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(x: (vf.midX - width / 2).rounded(), y: vf.minY + 90, width: width, height: Self.height), display: true)
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Motion.fade(0.25)
                self?.panel?.animator().alphaValue = 0
            }, completionHandler: {
                // A flash during the fade brings the panel back to full alpha (`showOpaque` cuts
                // the fade short), so only a panel that really faded out is hidden.
                MainActor.assumeIsolated { if self?.panel?.alphaValue == 0 { self?.panel?.orderOut(nil) } }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.colorSpace = .sRGB            // fewer ColorSync tables (see SwitcherPanel)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let container = NSView()
        container.wantsLayer = true
        highlight.backgroundColor = NSColor(red: 0.24, green: 0.52, blue: 1.0, alpha: 0.95).cgColor
        highlight.cornerRadius = 9
        digits.wantsLayer = true
        digits.autoresizingMask = [.width, .height]

        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = 18
            g.tintColor = NSColor(white: 0.04, alpha: 0.6)
            g.contentView = container
            p.contentView = g
        } else {
            let v = NSVisualEffectView()
            v.material = .hudWindow
            v.state = .active
            v.wantsLayer = true
            v.layer?.cornerRadius = 18
            v.layer?.masksToBounds = true
            container.autoresizingMask = [.width, .height]
            v.addSubview(container)
            p.contentView = v
        }
        container.frame = NSRect(x: 0, y: 0, width: Self.width, height: Self.height)
        container.autoresizingMask = [.width, .height]
        container.layer?.addSublayer(highlight)
        digits.frame = container.bounds
        container.addSubview(digits)
        panel = p
        return p
    }
}

/// Digits 1–9 and 0 (workspace 10), or a message, over the sliding highlight.
@MainActor
private final class HUDView: NSView {
    var active = 1
    var used: Set<Int> = []
    var target: Int?
    var message: String?
    var label: String?

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let cell = WorkspaceHUD.cell, pad = WorkspaceHUD.pad, h = bounds.height
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        if let message {
            (message as NSString).draw(in: NSRect(x: 0, y: (h - 22) / 2, width: bounds.width, height: 22), withAttributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: para])
            return
        }
        for i in 1...WorkspaceState.count {
            let x = pad + CGFloat(i - 1) * cell
            if i == target {
                let ring = NSBezierPath(roundedRect: NSRect(x: x + 3, y: 10, width: cell - 6, height: h - 20), xRadius: 9, yRadius: 9)
                NSColor(red: 0.3, green: 0.85, blue: 0.45, alpha: 1).setStroke()
                ring.lineWidth = 2
                ring.stroke()
            }
            let alpha: CGFloat = i == active ? 1 : (used.contains(i) ? 0.9 : 0.3)
            ("\(i % 10)" as NSString).draw(in: NSRect(x: x, y: (h - 22) / 2, width: cell, height: 22), withAttributes: [
                .font: NSFont.systemFont(ofSize: 17, weight: .bold),
                .foregroundColor: NSColor(white: 1, alpha: alpha), .paragraphStyle: para])
        }
        // The name under the digit it belongs to (the target when sending, else the active one).
        if let label, !label.isEmpty {
            let n = target ?? active
            let x = pad + CGFloat(n - 1) * cell + cell / 2
            let w = min(bounds.width, CGFloat(label.count) * 7 + 12)
            let rect = NSRect(x: min(max(x - w / 2, 2), bounds.width - w - 2), y: 4, width: w, height: 13)
            (label as NSString).draw(in: rect, withAttributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                .foregroundColor: NSColor(white: 1, alpha: 0.85), .paragraphStyle: para])
        }
    }
}
