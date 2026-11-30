import AppKit
import MonarchCore
import Synchronization

/// Drag-to-snap (config.jsonc "dragToSnap"): drag a window to a screen edge or corner, see where
/// it will go, let go to snap it.
///
/// How a drag is recognized, without guessing: at mouse-down the window under the cursor and its
/// frame are read from the window server (off the tap thread). The listen-only tap then only
/// tests the cursor against the screen-edge zones. When the cursor enters a zone, the window's
/// frame is read again: only if it has really moved (same size, new position) is it being
/// dragged by its title bar; a resize, a text selection or a scroll bar drag never shows the
/// preview. Releasing in a zone snaps; leaving the zone hides the preview, so releasing
/// elsewhere does nothing. Esc is not handled: it would take a keyboard tap (Input Monitoring).
@MainActor
final class DragSnapController {
    private let engine: WindowEngine
    private let displays: DisplayManager
    private let tracker = DragTracker()
    private let preview = DragPreview()
    private var gaps = Gaps()
    /// What releasing would do right now.
    private var candidate: (id: CGWindowID, frame: CGRect)?

    init(engine: WindowEngine, displays: DisplayManager) {
        self.engine = engine
        self.displays = displays
        tracker.onZone = { [weak self] zone, target in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.zoneChanged(zone, target) } }
        }
        tracker.onRelease = { [weak self] zone, target in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.released(zone, target) } }
        }
    }

    func configure(enabled: Bool, gaps: Gaps) {
        self.gaps = gaps
        tracker.update(displays: displays.displays.map { ($0.id, $0.frame) })
        tracker.configure(enabled: enabled)
        if !enabled { cancel() }
    }

    /// On, but macOS refused the mouse listener (Input Monitoring not allowed): shown in the menu.
    var tapFailed: Bool { tracker.retryIfAllowed(); return tracker.tapFailed }

    func displaysChanged() {
        tracker.update(displays: displays.displays.map { ($0.id, $0.frame) })
        cancel()
    }

    private func cancel() { candidate = nil; preview.hide() }

    /// The window is being dragged iff the window server says it moved without resizing.
    private func isDragged(_ target: DragTracker.Target?) -> CGWindowID? {
        guard let t = target, let now = WindowList.frame(of: t.id), DragSnap.isMove(from: t.frame, to: now) else { return nil }
        return t.id
    }

    private func frame(for zone: DragSnap.Zone) -> CGRect? {
        guard let d = displays.displays.first(where: { $0.id == zone.displayID }) else { return nil }
        return Geometry.rect(for: DragSnap.unit(for: zone.kind), in: d.visibleFrame, gaps: gaps)
    }

    private func zoneChanged(_ zone: DragSnap.Zone?, _ target: DragTracker.Target?) {
        guard let zone, let id = isDragged(target), let f = frame(for: zone) else { cancel(); return }
        candidate = (id, f)
        preview.show(f)
    }

    private func released(_ zone: DragSnap.Zone?, _ target: DragTracker.Target?) {
        defer { cancel() }
        guard let zone, let c = candidate, c.id == target?.id, let f = frame(for: zone), isDragged(target) == c.id,
              let w = engine.windows[c.id], let app = engine.apps[w.pid] else { return }
        let id = c.id
        // A moment after the drop, once the app has finished the drag itself.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            app.queue.async { @Sendable in
                guard let win = app.element(for: id), let current = AX.frame(win) else { return }
                WindowMover.apply(f, to: win, app: app.element, current: current)
            }
        }
    }
}

/// Listen-only tap on the left mouse button, on its own thread, created on first use and
/// switched off when drag-to-snap is. Per drag event it tests the cursor against the edge
/// zones of at most a few cached display rects; only a change of zone leaves the thread.
final class DragTracker: @unchecked Sendable {
    struct Target: Sendable { let id: CGWindowID; let frame: CGRect }

    private struct State {
        var displays: [(id: UInt32, frame: CGRect)] = []
        var enabled = false
        var pressed = false
        var started = false
        var down = CGPoint.zero
        var zone: DragSnap.Zone?
        var target: Target?
        var seq = 0
    }
    private let state = Mutex(State())
    /// Called (on the tap thread) when the zone under a dragging cursor changes.
    var onZone: (@Sendable (DragSnap.Zone?, Target?) -> Void)?
    /// Called when the button is released after a drag, with the zone it ended in.
    var onRelease: (@Sendable (DragSnap.Zone?, Target?) -> Void)?

    private var tap: CFMachPort?
    private var thread: Thread?
    private let ready = DispatchSemaphore(value: 0)
    /// Mouse-down lookups run here, not on the tap thread.
    private let resolveQueue = DispatchQueue(label: "monarch.drag.resolve", qos: .userInitiated)

    func update(displays: [(id: UInt32, frame: CGRect)]) { state.withLock { $0.displays = displays } }

    /// macOS refused the event tap (Input Monitoring not allowed).
    private(set) var tapFailed = false

    /// Tries the tap again if it was refused and Input Monitoring has been allowed since
    /// (called when the menu opens, so its "drag to snap is off" line doesn't go stale).
    func retryIfAllowed() {
        guard tapFailed, CGPreflightListenEventAccess() else { return }
        configure(enabled: state.withLock { $0.enabled })
    }

    func configure(enabled: Bool) {
        state.withLock { s in s.enabled = enabled; s.pressed = false; s.zone = nil; s.target = nil }
        // After a refusal, try again only once Input Monitoring is allowed: not a new thread at
        // every Settings change.
        if enabled && tap == nil && (!tapFailed || CGPreflightListenEventAccess()) {
            startThread()
            tapFailed = tap == nil
            if tapFailed { Log.error(.app, "drag to snap: macOS refused the mouse listener (allow Monarch in Input Monitoring)") }
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: enabled) }
    }

    private func startThread() {
        let t = Thread { [self] in
            let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.leftMouseDragged.rawValue
                                   | 1 << CGEventType.leftMouseUp.rawValue)
            let created = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let me = Unmanaged<DragTracker>.fromOpaque(refcon).takeUnretainedValue()
                    switch type {
                    case .tapDisabledByTimeout, .tapDisabledByUserInput: me.reenable()
                    case .leftMouseDown: me.down(event.location)
                    case .leftMouseDragged: me.dragged(event.location)
                    case .leftMouseUp: me.up()
                    default: break
                    }
                    return Unmanaged.passUnretained(event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque())
            tap = created
            ready.signal()
            guard let created else { return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, created, 0), .commonModes)
            CFRunLoopRun()
        }
        t.name = "monarch.drag"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        ready.wait()
    }

    private func reenable() {
        if state.withLock({ $0.enabled }), let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// A press only records where it was: a click costs no window-server lookups. The window
    /// is looked up once the press becomes a drag (see `dragged`).
    private func down(_ p: CGPoint) {
        state.withLock { s in
            guard s.enabled else { return }
            s.pressed = true; s.started = false; s.down = p; s.zone = nil; s.target = nil; s.seq += 1
        }
    }

    /// The window under the cursor of drag `seq`, and its frame, off the tap thread.
    private func resolve(at p: CGPoint, seq: Int) {
        resolveQueue.async { [self] in
            guard let id = WindowList.topWindow(at: p), let f = WindowList.frame(of: id) else { return }
            state.withLock { s in
                guard s.seq == seq else { return }
                let t = Target(id: id, frame: f)
                s.target = t
                // A fast drag already reached an edge before this lookup finished: that zone was
                // reported without a window, so report it again now. Inside the lock, so it's
                // queued before the release of this same drag.
                if s.pressed, s.started, let z = s.zone, let f = onZone { f(z, t) }
            }
        }
    }

    private func dragged(_ p: CGPoint) {
        var startedSeq: Int?
        let out: (DragSnap.Zone?, Target?)? = state.withLock { s in
            guard s.pressed else { return nil }
            if !s.started {
                guard hypot(p.x - s.down.x, p.y - s.down.y) >= 5 else { return nil }     // a click, not a drag
                s.started = true
                startedSeq = s.seq
            }
            let z = DragSnap.zone(at: p, displays: s.displays)
            guard z != s.zone else { return nil }
            s.zone = z
            return (z, s.target)
        }
        // Now a drag: the window being dragged is the one under the cursor (it moves with it).
        if let seq = startedSeq { resolve(at: p, seq: seq) }
        if let out, let f = onZone { f(out.0, out.1) }
    }

    private func up() {
        let out: (DragSnap.Zone?, Target?)? = state.withLock { s in
            defer { s.pressed = false; s.started = false; s.zone = nil; s.target = nil }
            return s.pressed && s.started ? (s.zone, s.target) : nil
        }
        if let out, let f = onRelease { f(out.0, out.1) }
    }
}

/// The translucent rectangle showing where the window will snap.
@MainActor
private final class DragPreview {
    private var panel: NSPanel?

    func show(_ axFrame: CGRect) {
        let p = panel ?? make()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let r = NSRect(x: axFrame.minX, y: primaryHeight - axFrame.maxY, width: axFrame.width, height: axFrame.height)
        if p.isVisible && !Motion.reduced {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                p.animator().setFrame(r, display: true)
            }
        } else {
            p.setFrame(r, display: true)
        }
        p.alphaValue = 1
        p.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(red: 0.24, green: 0.52, blue: 1.0, alpha: 0.25).cgColor
        v.layer?.borderColor = NSColor(red: 0.24, green: 0.52, blue: 1.0, alpha: 0.7).cgColor
        v.layer?.borderWidth = 2
        v.layer?.cornerRadius = 10
        p.contentView = v
        panel = p
        return p
    }
}
