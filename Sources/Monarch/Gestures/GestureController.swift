import AppKit
import MonarchCore
import QuartzCore
import Synchronization
import MonarchKit

/// What swipes do (each gesture does at most one thing):
/// - four fingers ← / →: next / previous workspace on the screen under the mouse
///   (`swipe` trigger: as soon as the distance is reached; `lift`: when the fingers come up)
/// - three fingers ↑: the overview follows the fingers open, or closed if it's already open
///   (the same gesture dismisses it); closes App Exposé if the Dock reports it open
/// - three fingers ↓: the overview follows the fingers closed if it's open; closes App Exposé
///   if it's open (the same gesture dismisses it); otherwise opens App Exposé (as soon as the
///   swipe reaches its distance with the `swipe` trigger, on lift with `lift`): Monarch's own
///   (`AppExposeController`) or macOS's, as `gestures.appExpose` says
///
/// Ownership: whatever macOS already did wins. If the Dock reports App Exposé or Mission
/// Control open (or can't tell), Monarch doesn't open the overview; if macOS opens one of them
/// during a swipe, the overview gives way. Monarch never changes System Settings: conflicting
/// native gestures are listed in the menu instead.
///
/// Threads: the multitouch thread sends only semantic events here (main). The live finger
/// position for the interactive overview is read from one atomic word on each display frame.
@MainActor
final class GestureController {
    private let bridge: MultitouchBridge
    private let workspaces: WorkspaceManager
    private let overview: OverviewController
    private let appExpose: AppExposeController
    private let perf: PerformanceMonitor
    let dock = DockState()
    private var config: GestureConfig
    private var wantRunning = false

    /// The current three-finger interaction with the overview.
    /// `sign`: +1 when swiping up moves toward "open" (↑ opens, ↓ closes), -1 when the same
    /// swipe that opened it closes it again (↑ closes the overview, ↓ closes App Exposé).
    private enum Interactive { case none, overview(opening: Bool, sign: Double), appExposeOpen, appExposeClose(sign: Double), ignored }
    private var interactive = Interactive.none
    private var ticker: FrameTicker?

    private(set) var log: [String] = []
    /// Bumped on every stop / reset: gesture events the touch thread queued before it are
    /// dropped instead of acting on the state after it.
    private let epoch = Epoch()
    private final class Epoch: Sendable {
        private let value = Atomic<Int>(0)
        func load() -> Int { value.load(ordering: .acquiring) }
        func bump() { value.add(1, ordering: .releasing) }
    }
    /// A short on-screen notice when a swipe did nothing for a reason the user can't see.
    var onNotice: ((String) -> Void)?
    private(set) var incompatible = false
    private(set) var conflicts: [String] = []
    private var tokens: [NSObjectProtocol] = []
    private var hotplugWork: DispatchWorkItem?

    init(config: GestureConfig, workspaces: WorkspaceManager, overview: OverviewController,
         appExpose: AppExposeController, perf: PerformanceMonitor) {
        self.config = config
        self.workspaces = workspaces
        self.overview = overview
        self.appExpose = appExpose
        self.perf = perf
        bridge = MultitouchBridge(config: config)
        let epoch = self.epoch
        bridge.onOutput = { [unowned self] out in
            let t = PerformanceMonitor.now()
            let e = epoch.load()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard epoch.load() == e else { return }   // queued before a stop / reset
                self.handle(out, at: t)
            } }
        }
        bridge.onIncompatible = { [unowned self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.incompatible = true
                self.note("touch data doesn't match the known layout: gestures off")
                self.handle(self.bridge.stop(), at: PerformanceMonitor.now())
            } }
        }
        dock.onNoReaction = { [unowned self] in onNotice?("App Exposé didn't respond, try again") }
        dock.onChange = { [unowned self] s in
            // macOS opened App Exposé / Mission Control itself: it owns this gesture now.
            if s != .confirmed(.none), case .overview = interactive {
                note("macOS took the swipe (\(dock.describe)): overview gives way")
                finishOverview(open: false, velocity: 0)
                interactive = .ignored
            }
        }
        let nc = NSWorkspace.shared.notificationCenter
        // Touches stop arriving across sleep, and a gesture can be cut off mid-way: start clean.
        tokens.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.reset(stop: true, reason: "sleep") }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.dock.resync(); self.reset(stop: false, reason: "wake") }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.reset(stop: false, reason: "session switch") }
        })
        bridge.watchHotplug { [unowned self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.devicesChanged() } }
        }
    }

    var isRunning: Bool { bridge.isRunning }
    var deviceCount: Int { bridge.deviceCount }

    func configure(_ c: GestureConfig, active: Bool) {
        config = c
        bridge.update(config: c)
        let was = wantRunning
        wantRunning = active && c.enabled && !incompatible
        if wantRunning && !was { conflicts = Dock.conflicts() }     // else read when the menu opens
        if wantRunning { bridge.start() } else { epoch.bump(); handle(bridge.stop(), at: PerformanceMonitor.now()) }
        if wantRunning != was {
            Log.notice(.gestures, wantRunning ? "gestures on: \(bridge.deviceCount) trackpad(s)" + (conflicts.isEmpty ? "" : ", \(conflicts.count) macOS gesture conflict(s)") : "gestures off")
        }
        syncScrollBlocker()
    }

    /// The scroll filter exists only while gestures run on at least one trackpad.
    private func syncScrollBlocker() {
        ScrollBlocker.setEnabled(wantRunning && config.blockScroll && bridge.isRunning && bridge.deviceCount > 0)
    }

    /// Re-read native gesture settings (the menu opens; the user may have changed them).
    func refreshConflicts() { conflicts = Dock.conflicts() }

    // MARK: Lifecycle

    private func reset(stop: Bool, reason: String) {
        epoch.bump()
        let out = bridge.isRunning ? (stop ? bridge.stop() : bridge.restart()) : GestureOutput()
        if !stop && !bridge.isRunning && wantRunning { bridge.start() }
        cancelInteraction()
        if out.lifted { setGestureActive(false) }
        syncScrollBlocker()                                       // the device list may have changed
        note("reset (\(reason))")
    }

    /// A trackpad appeared or went away: restart once things settle (a reconnect sends several).
    private func devicesChanged() {
        hotplugWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            defer { self.syncScrollBlocker() }
            guard self.wantRunning else { return }
            self.reset(stop: false, reason: "trackpad change")
            self.note("\(self.bridge.deviceCount) trackpad(s)")
        }
        hotplugWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    // MARK: Events

    private func handle(_ out: GestureOutput, at t: Double) {
        if out.began { setGestureActive(true) }
        if let s = out.locked { locked(s, at: t) }
        if let s = out.crossed { crossed(s, at: t) }
        if let s = out.ended { ended(s, at: t) }
        if out.lifted {
            if case let .overview(opening, _) = interactive { finishOverview(open: !opening, velocity: 0) }   // never left hanging: undo
            interactive = .none
            stopTicker()
            setGestureActive(false)
        }
    }

    /// A gesture is under way (fingers down) or over: both overlays guard their clicks.
    private func setGestureActive(_ active: Bool) {
        overview.gesture(active: active, guardSeconds: config.clickGuard)
        appExpose.gesture(active: active, guardSeconds: config.clickGuard)
    }

    private func locked(_ s: SwipeSample, at t: Double) {
        Log.info(.gestures, "\(s.fingers)-finger \(s.axis == .vertical ? (s.displacement > 0 ? "up" : "down") : (s.displacement > 0 ? "right" : "left")) swipe")
        interactive = .none
        guard s.fingers == 3, s.axis == .vertical else { return }
        let up = s.displacement > 0
        // The Dock's notifications keep its state current; read its AX tree (a main-thread call
        // that a busy Dock can stall) only when the state isn't known.
        if AppExposeTrigger.needsDockRead(stateKnown: dock.state != .unknown, watching: dock.isWatching) { dock.resync() }
        if appExpose.isOpen || dock.isAppExposeOpen {
            interactive = .appExposeClose(sign: up ? 1 : -1)          // ↑, or ↓ again, dismisses it
        } else if dock.isBusy {
            interactive = .ignored
            note("3-finger \(up ? "↑" : "↓") ignored: Dock state \(dock.describe)")
            // Say why nothing happened. Mission Control showing explains itself; an unknown state doesn't.
            if dock.state == .unknown { onNotice?("Dock busy, try again") }
        } else if overview.isOpen {
            // ↓ closes it; ↑ again (the gesture that opened it) closes it too.
            interactive = .overview(opening: overview.beginInteractive(), sign: up ? -1 : 1)
            startTicker()
        } else if up {
            interactive = .overview(opening: overview.beginInteractive(), sign: 1)
            startTicker()
            perf.record("15 gesture: lock → overview follows", since: t)
        } else {
            interactive = .appExposeOpen
        }
    }

    private func crossed(_ s: SwipeSample, at t: Double) {
        guard config.trigger == .swipe else { return }               // `lift`: everything waits for the lift
        if s.fingers == 4, s.axis == .horizontal { stepWorkspace(s, at: t); return }
        // App Exposé opens / closes as soon as the swipe reaches its distance, like the
        // workspace swipe, instead of after the rest of the swipe and the lift.
        guard s.fingers == 3, s.axis == .vertical else { return }
        switch interactive {
        case .appExposeOpen where s.displacement < 0:
            if openAppExpose(at: t) { note("→ App Exposé") }
            interactive = .ignored
            perf.record("15 gesture: swipe → App Exposé requested", since: t)
        case let .appExposeClose(sign) where sign * s.displacement > 0:
            if closeAppExpose() { note("→ close App Exposé") }
            interactive = .ignored
            perf.record("15 gesture: swipe → App Exposé requested", since: t)
        default:
            break
        }
    }

    private func ended(_ s: SwipeSample, at t: Double) {
        note(String(format: "%d-finger %@ %.3f (%.2f/s)", s.fingers, s.direction.rawValue, s.distance, s.velocity))
        if s.fingers == 4, s.axis == .horizontal {
            if config.trigger == .lift && s.distance >= config.fourFinger { stepWorkspace(s, at: t) }
            return
        }
        guard s.fingers == 3, s.axis == .vertical else { return }
        switch interactive {
        case let .overview(opening, sign):
            let v = sign * s.velocity / max(config.overviewTravel, 0.01)   // visibility per second
            let vis = visibility(s.displacement, opening: opening, sign: sign)
            let open = opening ? InteractiveDecision.complete(progress: vis, velocity: v)
                               : !InteractiveDecision.complete(progress: 1 - vis, velocity: -v)
            overview.setInteractive(visibility: vis)            // exactly where the fingers left it
            finishOverview(open: open, velocity: v)
            note(open == opening ? (opening ? "→ overview opened" : "→ overview closed")
                                 : (opening ? "→ overview cancelled" : "→ overview stays"))
        case .appExposeOpen:
            guard -s.displacement >= config.threeFinger else { note("→ too short"); break }
            if openAppExpose(at: t) { note("→ App Exposé") }
        case let .appExposeClose(sign):
            guard sign * s.displacement >= config.threeFinger else { note("→ too short"); break }
            if closeAppExpose() { note("→ close App Exposé") }
        case .none, .ignored:
            break
        }
        interactive = .none
        stopTicker()
        perf.record("15 gesture: lift → action started", since: t)
    }

    /// Monarch's App Exposé, or macOS's (`gestures.appExpose`).
    private func openAppExpose(at t: Double) -> Bool {
        guard config.appExpose == .monarch else { return dock.openAppExpose(log: { [weak self] in self?.note($0) }) }
        appExpose.open(eventTime: t)
        return appExpose.isOpen
    }

    /// Closes whichever App Exposé is open: Monarch's, or the Dock's.
    private func closeAppExpose() -> Bool {
        if appExpose.isOpen { appExpose.close(); return true }
        return dock.closeAppExpose(log: { [weak self] in self?.note($0) })
    }

    private func stepWorkspace(_ s: SwipeSample, at t: Double) {
        workspaces.step(s.direction == .left ? 1 : -1, eventTime: t)          // swipe left = next, like Spaces
        note(s.direction == .left ? "→ next workspace" : "→ previous workspace")
        perf.record("15 gesture: swipe → action started", since: t)
    }

    // MARK: Interactive overview

    private func visibility(_ displacement: Double, opening: Bool, sign: Double) -> Double {
        let p = sign * displacement / max(config.overviewTravel, 0.01)
        return min(max((opening ? 0 : 1) + p, 0), 1)
    }

    /// Display-synchronised: reads the latest finger position (one atomic load), no queueing.
    private func startTicker() {
        guard ticker == nil else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        ticker = FrameTicker(screen: screen) { [weak self] in self?.tick() }
    }

    private func stopTicker() { ticker?.invalidate(); ticker = nil }

    private func tick() {
        guard case let .overview(opening, sign) = interactive,
              let p = MultitouchBridge.decode(bridge.progress.load(ordering: .relaxed)),
              p.fingers == 3, p.axis == .vertical else { return }
        overview.setInteractive(visibility: visibility(p.displacement, opening: opening, sign: sign))
    }

    private func finishOverview(open: Bool, velocity: Double) {
        stopTicker()
        guard overview.isInteracting else { return }
        overview.endInteractive(open: open, velocity: velocity)
    }

    /// Cut off (sleep, session switch): back to how it was before the swipe.
    private func cancelInteraction() {
        if case let .overview(opening, _) = interactive { finishOverview(open: !opening, velocity: 0) }
        interactive = .none
        stopTicker()
    }

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func note(_ s: String) {
        Log.info(.gestures, s)
        log.append("\(Self.timeFormat.string(from: Date()))  \(s)")
        if log.count > 16 { log.removeFirst(log.count - 16) }
    }
}

/// A display link that runs only while a gesture drives the overview.
@MainActor
private final class FrameTicker: NSObject {
    private var link: CADisplayLink?
    private let onFrame: () -> Void

    init(screen: NSScreen?, onFrame: @escaping () -> Void) {
        self.onFrame = onFrame
        super.init()
        guard let screen else { return }
        let l = screen.displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step(_ l: CADisplayLink) { onFrame() }

    func invalidate() { link?.invalidate(); link = nil }
}
