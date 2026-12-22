import AppKit
import MonarchCore
import MonarchKit

/// Nine independent workspaces per display, i3 style, without macOS Spaces.
///
/// A window on a hidden workspace is parked just off a corner of its own display (never one
/// that borders the other display), with its frame saved, and comes back exactly where it was.
/// State survives restarts in workspaces.json.
///
/// All window moves for one switch run on the apps' own queues in parallel; the main thread
/// only decides what goes where.
@MainActor
final class WorkspaceManager {
    let engine: WindowEngine

    let displays: DisplayManager

    let perf: PerformanceMonitor

    let hud = WorkspaceHUD()

    /// Changed only by this class and its extensions (`WorkspaceManager+*.swift`); read from outside.
    var state = WorkspaceState()

    /// Workspace names (config.jsonc "workspaceNames"), shown in the HUD and overview.
    var names: [Int: String] = [:] { didSet { hud.names = names } }

    /// config.jsonc "followOnSend": ⌥⇧ N also switches to workspace N.
    var followOnSend = false

    /// Where a minimized window picked in the overview's bottom panel opens (config "minimizedOpen").
    var minimizedOpen: MinimizedOpen = .current

    /// config.jsonc "appRules" (usable entries only) and "scratchpadApp".
    var rules: [AppRule] = []

    var scratchpadApp = ""

    /// Windows app rules already looked at: a window is handled once, however often it is
    /// reported as new (the 0.15 s retry, a read after a failed one).
    var ruled = Set<CGWindowID>()

    /// A launch the scratchpad toggle started: the first window that app opens becomes the scratchpad window.
    var scratchLaunch: (bundleID: String, until: Double)?

    /// Called after every change (menu bar indicator, overview).
    var onChange: (() -> Void)?

    /// Focus a window (shared with auto focus / switcher so focus history stays right).
    var focus: ((CGWindowID, String, Double) -> Void)?

    /// Recently used windows, most recent first (auto focus keeps the list).
    var recentWindows: (() -> [CGWindowID])?

    /// Only while the shortcuts are on (and Accessibility is allowed); otherwise workspaces are left alone.
    private(set) var isActive = false

    var lastSwitch: Double = 0

    /// Each display's UUID and frame: a change in either (plugged, unplugged, rearranged)
    /// puts every window back.
    var arrangement = DisplayArrangement([])

    /// Workspace operations still moving windows, and when the last one finished: focus events
    /// that arrive meanwhile (or just after) are the operation's own, not a Dock click.
    var opsInFlight = 0

    var lastOpEnd: Double = 0

    var restoreWork: DispatchWorkItem?

    /// False from a display change until it has settled (or blinked back): window frames read
    /// meanwhile may be where macOS shoved them, so they aren't remembered.
    var displaysStable = true

    /// Last known frames of the windows showing on each display, for when one is unplugged.
    var shown = ShownCache()

    static var fileURL: URL {
        ConfigurationStore.url.deletingLastPathComponent().appendingPathComponent("workspaces.json")
    }

    init(engine: WindowEngine, displays: DisplayManager, perf: PerformanceMonitor) {
        self.engine = engine
        self.displays = displays
        self.perf = perf
        arrangement = DisplayArrangement(Self.signature(displays.displays))

        engine.onRemove { [unowned self] id in
            ops.forget(window: id)
            moves.forget(id)
            ruled.remove(id)
            shown.forget(id)
            guard isActive else { return }
            var changed = state.hidden.removeValue(forKey: id) != nil
            if state.windowClosed(id) { changed = true }           // the scratchpad window closed
            if state.forgetMinimized(id) { changed = true }
            if state.forgetFullScreen(id) != nil { changed = true }
            if state.setPin(id, nil) { changed = true; syncPins() }
            if changed { save() }
        }
        engine.onAdd { [unowned self] w in windowAdded(w) }
        engine.onLayoutChange { [unowned self] w in noteShown(w); noteMinimized(w); noteFullScreen(w) }
        // Moved out of its parking spot by the user or an app (e.g. a layout): no longer parked.
        engine.onUpdate { [unowned self] w in
            // A window on its way back has arrived once it's seen on its target's display.
            // Checked against the window server's live frame: a read that was already old when
            // it arrived must not count as arriving.
            if let target = moves.restoreTarget(w.id), arrived(WindowList.frame(of: w.id) ?? w.frame, at: target) {
                moves.restoreArrived(w.id)
            }
            guard isActive, let e = state.parked(w.id), !moves.isParking(w.id) else { return }
            // Asleep (minimized / app hidden when its workspace was left): when it wakes up
            // while another workspace shows, show its own workspace.
            if e.isAsleep { wake(w.id, entry: e); return }
            // Displays changing: macOS moves parked windows around by itself. Not "brought back
            // by hand": the entry stays (a blink back re-parks them; a real change restores all).
            guard restoreWork == nil else { return }
            // Still off screen (where it was parked, or nudged by macOS): stays parked, with its
            // spot updated. Back on screen: brought back by hand, no longer parked.
            switch Parking.update(for: w.frame, entry: e, offScreen: isOffScreen(w.frame)) {
            case .keep: return
            case let .relearn(p): state.hidden[w.id]?.px = p.x; state.hidden[w.id]?.py = p.y
            case .unparked: state.hidden.removeValue(forKey: w.id)
            }
            save()
        }
        // A parked window got focus (Dock click, notification, app switch): show its workspace,
        // if it's still focused a moment later (see `FocusReveal`: clicking a visible window of
        // the same app first reports the app's parked window as focused).
        engine.onFocus { [unowned self] id in considerReveal(id, attempt: 0) }
        // An app shown again after ⌘H: its windows that slept on a hidden workspace wake up.
        engine.onUnhide { [unowned self] pid in
            guard isActive else { return }
            let mine = state.hidden.compactMap { id, e -> (UInt32, ParkedWindow)? in
                guard e.isAsleep, engine.windows[id]?.pid == pid else { return nil }
                return (id, e)
            }.sorted { $0.1.z < $1.1.z }                       // top-most first
            var shown = Set<String>()
            for (id, e) in mine where !shown.contains(e.scr) {
                shown.insert(e.scr)
                wake(id, entry: e)
            }
        }
    }

    /// A parked (or stranded) window got focus: show its workspace if it's still focused a
    /// moment later. During a workspace operation (or just after) focus changes are its own and
    /// ignored, except after a mouse click (Dock, notification): then it's checked again once
    /// the operation has finished.
    func considerReveal(_ id: CGWindowID, attempt: Int) {
        guard isActive, state.isParked(id) || isStranded(id) || isFullScreenElsewhere(id) else { return }
        // Just started: not every app's windows are known yet, so a switch now would leave
        // some behind. Decide once they are.
        if engine.settlingFor > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + engine.settlingFor) { [weak self] in
                guard let self, self.engine.confirmedFocusedID == id else { return }
                self.considerReveal(id, attempt: attempt)
            }
            return
        }
        let sinceClick = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        let busy = opsInFlight > 0 || PerformanceMonitor.now() - max(lastSwitch, lastOpEnd) <= 0.3
        if busy {
            // A click made after the operation started (a click that started it, e.g. on an
            // empty overview card, is the operation's own and could bounce straight back).
            let clicked = FocusReveal.clickCounts(secondsSinceClick: sinceClick, secondsSinceOperationStart: PerformanceMonitor.now() - lastSwitch)
            guard attempt < FocusReveal.recheckLimit, attempt > 0 || FocusReveal.recheckAfterOperation(clickedRecently: clicked) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + FocusReveal.recheckDelay) { [weak self] in
                guard let self, self.engine.confirmedFocusedID == id else { return }
                self.considerReveal(id, attempt: attempt + 1)
            }
            return
        }
        let delay = FocusReveal.delay(clickedVisibleWindowOfSameApp: clickedVisibleWindow(ofAppOf: id))
        let since = PerformanceMonitor.now()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isActive else { return }
            // ⌘H or quitting an app: macOS handed focus to the next app, whose window may be
            // parked. Not a request to go there: stay, and give focus to what shows here.
            let sinceClickNow = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
            if attempt == 0, FocusReveal.isHandOff(secondsSinceAppGone: PerformanceMonitor.now() - self.engine.lastAppGoneAt,
                                                   secondsSinceClick: sinceClickNow, waited: delay) {
                Log.info(.workspaces, "\(self.who(id)) got focus after an app was hidden or quit: staying")
                if self.engine.confirmedFocusedID == id, let d = self.mouseDisplay() {
                    self.focusTopOrNothing(on: d, eventTime: PerformanceMonitor.now(), force: true)
                }
                return
            }
            let ok = FocusReveal.shouldReveal(stillFocused: self.engine.confirmedFocusedID == id,
                                              stillParkedOrStranded: self.state.isParked(id) || self.isStranded(id) || self.isFullScreenElsewhere(id),
                                              operationSince: max(self.lastSwitch, self.lastOpEnd) > since || self.opsInFlight > 0)
            if ok {
                Log.info(.workspaces, "\(self.who(id)) on a hidden workspace got focus: showing it")
                self.reveal(id, via: "it got focus")
            } else if self.engine.confirmedFocusedID != id {
                Log.info(.workspaces, "\(self.who(id)) got focus in passing (its app was brought forward): staying")
            }
        }
    }

    /// A minimized window, or one of a hidden app, that's asleep on a workspace changed state.
    func wake(_ id: CGWindowID, entry e: ParkedWindow) {
        guard let w = engine.windows[id] else { return }
        switch Sleepers.wake(e, awake: !isAsleep(w), active: state.activeWorkspace(e.scr)) {
        case .stay: return
        case .forget:
            state.hidden.removeValue(forKey: id)
            save()
        case let .showWorkspace(n):
            guard let d = display(e.scr) else { state.hidden.removeValue(forKey: id); save(); return }
            Log.info(.workspaces, "\(who(id)) woke up (unminimized or app shown): showing its workspace \(n)")
            switchTo(n, on: d, focusID: id, eventTime: PerformanceMonitor.now(), via: "\(who(id)) woke up")
        }
    }

    /// The user clicked something after the operation started at `start` (a Dock click while
    /// it ran): the operation's own focus change at the end would override their pick.
    func userClickedDuringOperation(since start: Double) -> Bool {
        FocusReveal.userClickedDuring(secondsSinceClick: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown),
                                      secondsSinceOperationStart: PerformanceMonitor.now() - start)
    }

    /// Un-minimizes a window and shows its app if hidden (it was picked in the overview).
    func wakeUp(_ id: CGWindowID) {
        guard let w = engine.windows[id] else { return }
        if engine.hiddenPIDs.contains(w.pid) { NSRunningApplication(processIdentifier: w.pid)?.unhide() }
        if w.isMinimized, let app = engine.apps[w.pid] {
            app.queue.async { @Sendable in
                if let win = app.element(for: id) { AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            }
        }
    }

    /// Minimized, or its app hidden (⌘H): not on screen, but still on a workspace.
    func isAsleep(_ w: ManagedWindow) -> Bool { w.isMinimized || engine.hiddenPIDs.contains(w.pid) }

    /// Starts (or stops) managing workspaces: with the shortcuts on and Accessibility allowed.
    /// Starting loads the saved state.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            load()
            DispatchQueue.main.asyncAfter(deadline: .now() + engine.settlingFor + 0.3) { [weak self] in self?.populateShown() }
            // After apps have been discovered: bring back windows a crash or a lost entry left
            // parked with no workspace that knows them.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.rescueParkedOrphans() }
            // Pins saved this boot: their copies, once the windows are known.
            DispatchQueue.main.asyncAfter(deadline: .now() + engine.settlingFor + 0.5) { [weak self] in self?.syncPins() }
        } else {
            syncPins()
            restoreWork?.cancel()
            restoreWork = nil
            // Nobody manages workspaces while this is off: windows left parked would look lost.
            // Bring them back. Asynchronous: Monarch keeps running, and a hung app mustn't
            // freeze the UI.
            if !state.hidden.isEmpty { restoreAll() }
        }
    }

    /// This boot's session id (kern.bootsessionuuid).
    static let bootSession: String? = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buf, &size, nil, 0) == 0 else { return nil }
        return String(cBuffer: buf)
    }()

    /// Monarch is quitting: parked windows are brought back, or they'd stay off screen with
    /// nothing to bring them back. `keepParked`: a restart (rebuild, handover to a newer copy), whose
    /// next copy loads the saved state.
    func prepareForQuit(keepParked: Bool) {
        // Moves still queued (a switch just before quitting) finish first: cut off, a restore
        // left its window off screen with no entry, and a park left an entry for a window on
        // screen.
        if isActive, opsInFlight > 0 || !moves.restoring.isEmpty {
            Log.info(.workspaces, "quit during a switch: waiting for moves in progress")
            drainAppQueues(timeout: 1.5)
        }
        if isActive, keepParked {
            dropEntriesShownOnScreen()
            // Restores that didn't finish: still off screen, and their entries were removed when
            // they started. Keep them on their workspace's display (now showing) for the next copy.
            for (id, target) in moves.restoring where isOffScreen(WindowList.frame(of: id) ?? target) {
                restoreLater(id, to: target)
            }
            save()
        }
        if isActive, !keepParked, !state.hidden.isEmpty || !moves.restoring.isEmpty { restoreAllNow(timeout: 2) }
        flushSave()
    }

    /// Waits (at most `timeout`) until every app queue has finished the work queued so far.
    func drainAppQueues(timeout: Double) {
        let group = DispatchGroup()
        for app in engine.apps.values { app.queue.async(group: group) { @Sendable in } }
        _ = group.wait(timeout: .now() + timeout)
    }

    /// A restore that didn't finish before a restart: an entry on the now-showing workspace of
    /// its target display, so the next copy's launch rescue or a switch can find it.
    func restoreLater(_ id: CGWindowID, to target: CGRect) {
        guard let d = Geometry.display(for: target, in: displays.displays) ?? displays.displays.first else { return }
        state.hidden[id] = entry(for: target, ws: state.activeWorkspace(d.uuid), display: d, z: 1)
    }

    /// Entries whose window is actually on a display (a park that was cut off, an app that
    /// refused the move): the window shows, so it isn't parked.
    func dropEntriesShownOnScreen() {
        state.dropShown(shows: { [self] id in WindowList.frame(of: id).map { !isOffScreen($0) } ?? false },
                        moving: { [self] id in moves.isParking(id) })
    }

    /// Every parked window back where it was on its display, waiting (at most `timeout`
    /// seconds) until the apps have moved them: for quitting, when nothing runs afterwards.
    func restoreAllNow(timeout: Double) {
        let list = displays.displays
        var byApp: [pid_t: [(CGWindowID, CGRect)]] = [:]
        for (id, e) in state.hidden where !e.isAsleep {            // asleep ones were never moved
            guard let w = engine.windows[id], let d = display(e.scr) ?? list.first else { continue }
            byApp[w.pid, default: []].append((id, Parking.restoreFrame(e.relativeFrame, on: d)))
        }
        // Restores a switch started that haven't arrived (their entries are already gone).
        for (id, target) in moves.restoring where state.hidden[id] == nil {
            if let w = engine.windows[id], isOffScreen(WindowList.frame(of: id) ?? w.frame) { byApp[w.pid, default: []].append((id, target)) }
        }
        let group = DispatchGroup()
        for (pid, restores) in byApp {
            guard let app = engine.apps[pid] else { continue }
            app.queue.async(group: group) { @Sendable in
                for (id, frame) in restores {
                    guard let win = app.element(for: id), let current = AX.frame(win) else { continue }
                    _ = WindowMover.apply(frame, to: win, app: app.element, current: current)
                }
            }
        }
        if group.wait(timeout: .now() + timeout) == .timedOut { Log.error(.workspaces, "quit: some apps didn't move their windows back in time") }
        // Forget only windows now really on screen: one that couldn't be moved (no permission,
        // a hung app) stays parked and known, for the next launch.
        for id in Array(state.hidden.keys) {
            guard let f = WindowList.frame(of: id) else { state.hidden.removeValue(forKey: id); continue }
            if list.contains(where: { FocusLogic.visibleFraction(f, on: $0.frame) >= FocusLogic.minVisibleFraction }) {
                state.hidden.removeValue(forKey: id)
            }
        }
        if state.hidden.isEmpty { state.resetActive() }
        Log.notice(.workspaces, "parked windows brought back" + (state.hidden.isEmpty ? "" : "; \(state.hidden.count) couldn't be moved and stay parked"))
        save()
        flushSave()
    }

    /// The live copies that keep pinned windows above the others (see `PinOverlays`).
    lazy var overlays: PinOverlays = {
        let o = PinOverlays(engine: engine)
        o.isShowing = { [unowned self] id, f in pinShowing(id, frame: f) }
        o.onClick = { [unowned self] id in focus?(id, Metric.pinCopyFocused, PerformanceMonitor.now()) }
        o.onMenu = { [unowned self] id, p in pinMenu?(id, p) }
        return o
    }()

    /// Right-click on a pinned window's copy: the title-bar pin menu (set by the app).
    var pinMenu: ((CGWindowID, NSPoint) -> Void)?

    var focusRecords: [Int: FocusRecord] = [:]

    var ops = OperationSequence()

    /// Parks and restores started but not finished (fast ⌥ N presses overlap them).
    var moves = MovesInFlight()
}

/// Names of the per-step timings the workspace operations record (see `PerformanceMonitor`).
enum Metric {
    static let revealFocused = "12 workspace: reveal → focused"
    static let switchFocused = "12 workspace: switch → focused"
    static let gatherFocused = "12 workspace: gather → focused"
    static let scratchpadFocused = "12 workspace: scratchpad → focused"
    static let pinCopyFocused = "12 workspace: pin copy → focused"
}
