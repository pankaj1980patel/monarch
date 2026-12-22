import AppKit
import CoreMedia
import MonarchCore
import ScreenCaptureKit
import MonarchKit

/// Pinned windows stay above the others the one way macOS allows for another app's window
/// (approach from WindowPin, public domain): Monarch shows a live copy of the window in a
/// floating panel of its own, exactly over it. The copy shows while another app is in front;
/// once the pinned window's app is in front, the real window is used and the copy steps aside.
/// Resting the mouse on the copy, or clicking it, brings the real window forward. Keys always
/// stay with the app in front.
///
/// The copy is a ScreenCaptureKit stream (Screen Recording permission): frames come only when
/// the window's content changes, and the stream runs only while the copy shows.
@MainActor
final class PinOverlays {
    private let engine: WindowEngine
    private var overlays: [CGWindowID: PinOverlay] = [:]
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var activation: NSObjectProtocol?
    /// Screen Recording is allowed. Read on app activation (when the user may have just
    /// changed it in System Settings), not on every refresh.
    private var permitted = WindowPreviews.allowed
    /// The window, at this frame (AX, top-left), is showing where it belongs: not parked,
    /// minimized, hidden or off screen.
    var isShowing: (CGWindowID, CGRect) -> Bool = { _, _ in false }
    /// The copy was clicked, or the mouse rested on it: bring the real window forward.
    var onClick: ((CGWindowID) -> Void)?
    /// The copy was right-clicked (screen point, Cocoa coordinates): the pin menu.
    var onMenu: ((CGWindowID, NSPoint) -> Void)?

    init(engine: WindowEngine) {
        self.engine = engine
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.permitted = WindowPreviews.allowed
                self?.refresh()
            }
        }
        engine.onFocus { [unowned self] _ in refresh() }
        engine.onUpdate { [unowned self] w in if overlays[w.id] != nil { refresh() } }
    }

    /// The pinned windows: copies made for new ones, removed for the rest.
    func set(_ ids: [CGWindowID]) {
        for (id, o) in overlays where !ids.contains(id) { o.remove(); overlays[id] = nil; PinStream.forget(id) }
        for id in ids where overlays[id] == nil {
            guard let w = engine.windows[id] else { continue }
            if permitted { PinStream.warm(id) }                  // so the first show doesn't wait for the lookup
            let o = PinOverlay(target: id, pid: w.pid)
            o.onClick = { [weak self] id in self?.onClick?(id) }
            o.onMenu = { [weak self] id, p in self?.onMenu?(id, p) }
            overlays[id] = o
        }
        permitted = WindowPreviews.allowed
        refresh()
    }

    /// Follows the window as it moves or resizes, and catches what no notification reports (a
    /// workspace switch parking it, a restore finishing). Quick while a copy shows or a pinned
    /// app is behind; otherwise engine updates and app activations drive refreshes and this is
    /// only a slow safety net, so the window server isn't asked four times a second for nothing.
    private func updateTimer(front: pid_t?) {
        guard !overlays.isEmpty else { timer?.invalidate(); timer = nil; timerInterval = 0; return }
        let fast = PinVisibility.needsFastPolling(anyVisible: overlays.values.contains { $0.isVisible },
                                                  anyOwnerBehind: overlays.values.contains { $0.pid != front })
        let interval: TimeInterval = fast ? 0.25 : 1
        guard timer == nil || interval != timerInterval else { return }
        timer?.invalidate()
        timerInterval = interval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Shows each copy while its window shows and another app is in front.
    func refresh() {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        defer { updateTimer(front: front) }
        guard !overlays.isEmpty else { return }
        for (id, o) in overlays {
            var frame: CGRect?
            // The window server is asked last, only if everything cheaper says the copy could show.
            let show = PinVisibility.decide(permitted: permitted, ownerIsFront: o.pid == front, held: o.isHeld,
                                            windowShowing: { frame = WindowList.frame(of: id); return frame.map { isShowing(id, $0) } ?? false }())
            if show, let frame { o.show(over: frame) } else { o.hide() }
        }
    }

    /// Only for the copies themselves: is `p` (AX, top-left) on one that's showing?
    func covers(_ p: CGPoint) -> Bool { overlays.values.contains { $0.isVisible && $0.axFrame.contains(p) } }
}

/// One pinned window's copy.
@MainActor
final class PinOverlay: NSPanel {
    let target: CGWindowID
    let pid: pid_t
    var onClick: ((CGWindowID) -> Void)?
    var onMenu: ((CGWindowID, NSPoint) -> Void)?
    private let content = CALayer()
    private var stream: PinStream?
    /// The window's frame (AX, top-left) the copy is over.
    private(set) var axFrame: CGRect = .zero
    /// Keeps the pixel buffer whose surface is on screen, so it isn't reused under the layer.
    private var shownBuffer: CVPixelBuffer?
    /// When the copy last came on screen, and the pending hover focus.
    private var shownAt: TimeInterval = 0
    private var dwell: Timer?
    /// After a click or a rest on the copy: stays hidden while the real window comes to the
    /// front (focusing is asynchronous, and a refresh meanwhile would show it again).
    private var heldUntil: TimeInterval = 0
    var isHeld: Bool { ProcessInfo.processInfo.systemUptime < heldUntil }

    /// Hides the copy and focuses the real window.
    private func handOver() {
        heldUntil = ProcessInfo.processInfo.systemUptime + 1
        hide()
        onClick?(target)
    }
    /// How long the mouse rests on the copy before the real window is focused: passing over it
    /// on the way somewhere else doesn't count.
    private static let hoverDelay: TimeInterval = 0.2

    init(target: CGWindowID, pid: pid_t) {
        self.target = target
        self.pid = pid
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating                   // above every app's windows, below Monarch's overlays
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        content.contentsGravity = .resize
        let view = ClickView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.layer = content
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(over f: CGRect) {
        if f != axFrame {
            axFrame = f
            guard let top = NSScreen.screens.first?.frame.maxY else { return }
            setFrame(NSRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height), display: false)
            stream?.resize(f.size)
        }
        guard !isVisible else { return }
        shownAt = ProcessInfo.processInfo.systemUptime
        orderFrontRegardless()
        stream?.stop()                      // never two streams for one copy
        let s = PinStream(id: target) { [weak self] frame in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.draw(frame) } }
        }
        stream = s
        s.start(size: f.size)
    }

    func hide() {
        dwell?.invalidate(); dwell = nil
        guard isVisible else { return }
        orderOut(nil)                       // the last frame stays on the layer for next time
        stream?.stop()
        stream = nil
    }

    func remove() {
        hide()
        content.contents = nil
        shownBuffer = nil
    }

    private func draw(_ f: PinStream.Frame) {
        guard isVisible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shownBuffer = f.buffer
        content.contents = f.surface
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) { handOver() }

    override func rightMouseDown(with event: NSEvent) { onMenu?(target, NSEvent.mouseLocation) }

    /// The mouse came onto the copy: once it rests there, the real window is focused.
    /// Not when the copy itself appeared under a still mouse (e.g. ⌘Tab to another app while
    /// the mouse sat there), and not while a button is held (dragging something across it).
    override func mouseEntered(with event: NSEvent) {
        dwell?.invalidate()
        guard ProcessInfo.processInfo.systemUptime - shownAt > 0.3, NSEvent.pressedMouseButtons == 0 else { return }
        dwell = Timer.scheduledTimer(withTimeInterval: Self.hoverDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, NSEvent.pressedMouseButtons == 0,
                      self.frame.contains(NSEvent.mouseLocation) else { return }
                self.dwell = nil
                self.handOver()
            }
        }
    }

    override func mouseExited(with event: NSEvent) { dwell?.invalidate(); dwell = nil }
}

/// Takes the first click even though Monarch isn't the active app.
private final class ClickView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
