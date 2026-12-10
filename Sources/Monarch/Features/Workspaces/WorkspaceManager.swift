import AppKit
import MonarchCore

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
    private let engine: WindowEngine
    private let displays: DisplayManager
    private let perf: PerformanceMonitor
    private let hud = WorkspaceHUD()

    private(set) var state = WorkspaceState()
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
    private var ruled = Set<CGWindowID>()
    /// A launch the scratchpad toggle started: the first window that app opens becomes the scratchpad window.
    private var scratchLaunch: (bundleID: String, until: Double)?
    /// Called after every change (menu bar indicator, overview).
    var onChange: (() -> Void)?
    /// Focus a window (shared with auto focus / switcher so focus history stays right).
    var focus: ((CGWindowID, String, Double) -> Void)?
    /// Recently used windows, most recent first (auto focus keeps the list).
    var recentWindows: (() -> [CGWindowID])?

    /// Only while the shortcuts are on (and Accessibility is allowed); otherwise workspaces are left alone.
    private(set) var isActive = false
    private var lastSwitch: Double = 0
    /// Each display's UUID and frame: a change in either (plugged, unplugged, rearranged)
    /// puts every window back.
    private var arrangement = DisplayArrangement([])
    /// Workspace operations still moving windows, and when the last one finished: focus events
    /// that arrive meanwhile (or just after) are the operation's own, not a Dock click.
    private var opsInFlight = 0
    private var lastOpEnd: Double = 0
    private var restoreWork: DispatchWorkItem?
    /// False from a display change until it has settled (or blinked back): window frames read
    /// meanwhile may be where macOS shoved them, so they aren't remembered.
    private var displaysStable = true
    /// Last known frames of the windows showing on each display, for when one is unplugged.
    private var shown = ShownCache()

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
            var changed = state.hidden.removeValue(forKey: String(id)) != nil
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
            case let .relearn(p): state.hidden[String(w.id)]?.px = p.x; state.hidden[String(w.id)]?.py = p.y
            case .unparked: state.hidden.removeValue(forKey: String(w.id))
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
            let mine = state.hidden.compactMap { k, e -> (UInt32, ParkedWindow)? in
                guard e.isAsleep, let id = UInt32(k), engine.windows[id]?.pid == pid else { return nil }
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
    private func considerReveal(_ id: CGWindowID, attempt: Int) {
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
    private func wake(_ id: CGWindowID, entry e: ParkedWindow) {
        guard let w = engine.windows[id] else { return }
        switch Sleepers.wake(e, awake: !isAsleep(w), active: state.activeWorkspace(e.scr)) {
        case .stay: return
        case .forget:
            state.hidden.removeValue(forKey: String(id))
            save()
        case let .showWorkspace(n):
            guard let d = display(e.scr) else { state.hidden.removeValue(forKey: String(id)); save(); return }
            Log.info(.workspaces, "\(who(id)) woke up (unminimized or app shown): showing its workspace \(n)")
            switchTo(n, on: d, focusID: id, eventTime: PerformanceMonitor.now(), via: "\(who(id)) woke up")
        }
    }

    /// The user clicked something after the operation started at `start` (a Dock click while
    /// it ran): the operation's own focus change at the end would override their pick.
    private func userClickedDuringOperation(since start: Double) -> Bool {
        FocusReveal.userClickedDuring(secondsSinceClick: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown),
                                      secondsSinceOperationStart: PerformanceMonitor.now() - start)
    }

    /// Un-minimizes a window and shows its app if hidden (it was picked in the overview).
    private func wakeUp(_ id: CGWindowID) {
        guard let w = engine.windows[id] else { return }
        if engine.hiddenPIDs.contains(w.pid) { NSRunningApplication(processIdentifier: w.pid)?.unhide() }
        if w.isMinimized, let app = engine.apps[w.pid] {
            app.queue.async { @Sendable in
                if let win = app.element(for: id) { AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            }
        }
    }

    /// Minimized, or its app hidden (⌘H): not on screen, but still on a workspace.
    private func isAsleep(_ w: ManagedWindow) -> Bool { w.isMinimized || engine.hiddenPIDs.contains(w.pid) }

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
        return String(cString: buf)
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
    private func drainAppQueues(timeout: Double) {
        let group = DispatchGroup()
        for app in engine.apps.values { app.queue.async(group: group) { @Sendable in } }
        _ = group.wait(timeout: .now() + timeout)
    }

    /// A restore that didn't finish before a restart: an entry on the now-showing workspace of
    /// its target display, so the next copy's launch rescue or a switch can find it.
    private func restoreLater(_ id: CGWindowID, to target: CGRect) {
        guard let d = Geometry.display(for: target, in: displays.displays) ?? displays.displays.first else { return }
        state.hidden[String(id)] = entry(for: target, ws: state.activeWorkspace(d.uuid), display: d, z: 1)
    }

    /// Entries whose window is actually on a display (a park that was cut off, an app that
    /// refused the move): the window shows, so it isn't parked.
    private func dropEntriesShownOnScreen() {
        state.dropShown(shows: { [self] id in WindowList.frame(of: id).map { !isOffScreen($0) } ?? false },
                        moving: { [self] id in moves.isParking(id) })
    }

    /// Every parked window back where it was on its display, waiting (at most `timeout`
    /// seconds) until the apps have moved them: for quitting, when nothing runs afterwards.
    private func restoreAllNow(timeout: Double) {
        let list = displays.displays
        var byApp: [pid_t: [(CGWindowID, CGRect)]] = [:]
        for (k, e) in state.hidden where !e.isAsleep {            // asleep ones were never moved
            guard let id = UInt32(k), let w = engine.windows[id], let d = display(e.scr) ?? list.first else { continue }
            let target = Parking.fit(e.relativeFrame, into: d.visibleFrame.size)
                .offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)
            byApp[w.pid, default: []].append((id, target))
        }
        // Restores a switch started that haven't arrived (their entries are already gone).
        for (id, target) in moves.restoring where state.hidden[String(id)] == nil {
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
        for k in Array(state.hidden.keys) {
            guard let id = UInt32(k), let f = WindowList.frame(of: id) else { state.hidden.removeValue(forKey: k); continue }
            if list.contains(where: { FocusLogic.visibleFraction(f, on: $0.frame) >= FocusLogic.minVisibleFraction }) {
                state.hidden.removeValue(forKey: k)
            }
        }
        if state.hidden.isEmpty { state.resetActive() }
        Log.notice(.workspaces, "parked windows brought back" + (state.hidden.isEmpty ? "" : "; \(state.hidden.count) couldn't be moved and stay parked"))
        save()
        flushSave()
    }

    // MARK: Persistence

    private func load() {
        if let data = try? Data(contentsOf: Self.fileURL) {
            if let s = try? JSONDecoder().decode(WorkspaceState.self, from: data) {
                state = s
            } else {
                // Unreadable: keep it aside (it may help) rather than overwrite it silently. The
                // windows it knew about are found again by `rescueParkedOrphans`.
                let bad = Self.fileURL.appendingPathExtension("corrupt")
                try? FileManager.default.removeItem(at: bad)
                try? FileManager.default.moveItem(at: Self.fileURL, to: bad)
                Log.error(.workspaces, "workspaces.json unreadable: moved aside to workspaces.json.corrupt")
                hud.toast("workspaces.json was unreadable: windows brought back", on: mouseDisplay())
            }
        }
        // Saved during an earlier boot: its window ids mean other windows now. (Windows left
        // off screen are found again by `rescueParkedOrphans`.)
        let savedBoot = state.boot
        Self.bootSession.map { state.adopt(boot: $0) }
        let oldBoot = state.boot != savedBoot                    // changed (or first recorded): save it
        // Forget windows that closed while Monarch wasn't running. The window server knows
        // every window that exists, so this is exact and needs no waiting for app discovery.
        let alive = Self.existingWindowIDs()
        let before = oldBoot ? -1 : state.hidden.count
        state.hidden = state.hidden.filter { UInt32($0.key).map(alive.contains) ?? false }
        if let s = state.scratchpad, !alive.contains(s) { state.scratchpad = nil }     // closed meanwhile
        state.pruneSnapshots(exists: alive.contains)
        let shown = state.dropShown(shows: { [self] id in WindowList.frame(of: id).map { !isOffScreen($0) } ?? false })
        Log.info(.workspaces, "loaded \(state.hidden.count) parked window(s)"
                 + (state.boot != savedBoot && savedBoot != nil ? " (entries from an earlier boot dropped)" : "")
                 + (shown.isEmpty ? "" : ", \(shown.count) dropped: on screen"))
        if state.hidden.count != before || !FileManager.default.fileExists(atPath: Self.fileURL.path) { save() }
    }

    /// Encodes on main (the state is small), writes on a background queue so a slow disk never
    /// delays the HUD or the focus change. Writes that come in quick succession collapse into
    /// one: only the newest state is written.
    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(state) { Self.writer.write(data, to: Self.fileURL) }
        onChange?()
    }

    private static let writer = StateWriter()

    /// Waits for a queued write (on quit, so the last switch isn't lost).
    func flushSave() { Self.writer.flush() }

    // MARK: Commands

    /// `via`: what ran it, for the log ("key" or "monarch command"), with the action's name.
    func perform(_ action: Action, eventTime: Double, via: String = "key") {
        let via = via + " " + action.rawValue
        // Not running: a park now would stay parked (bringing windows back only runs while active).
        guard isActive else { return }
        // Just started: wait until every app's windows are known (a switch now would leave the
        // windows of apps not found yet on screen, on the new workspace).
        if engine.settlingFor > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + engine.settlingFor) { [weak self] in self?.perform(action, eventTime: eventTime, via: via) }
            return
        }
        if let n = action.switchWorkspace, let d = mouseDisplay() { switchTo(n, on: d, eventTime: eventTime, via: via) }
        else if let n = action.moveWorkspace { moveFocused(to: n, follow: followOnSend, eventTime: eventTime, via: via) }
        else if let n = action.moveFollowWorkspace { moveFocused(to: n, follow: true, eventTime: eventTime, via: via) }
        else if action == .workspaceBackAndForth, let d = mouseDisplay() { backAndForth(on: d, eventTime: eventTime, via: via) }
        else if action == .workspaceNext { step(1, eventTime: eventTime, via: via) }
        else if action == .workspacePrevious { step(-1, eventTime: eventTime, via: via) }
        else if let n = action.sendAllWorkspace, let d = mouseDisplay() { sendAll(to: n, from: d, eventTime: eventTime) }
        else if let n = action.gatherAppWorkspace { gatherApp(to: n, eventTime: eventTime) }
        else if action == .autoArrange, let d = mouseDisplay() { autoArrange(on: d, eventTime: eventTime) }
        else if action == .pinWorkspace { togglePin(.workspace) }
        else if action == .pinGlobal { togglePin(.global) }
        else if action == .scratchpadToggle { scratchpadToggle(eventTime: eventTime) }
        else if action == .scratchpadSet { scratchpadSet() }
        else if action.isRestoreAll { restoreAll(); hud.toast("All windows back", on: mouseDisplay()) }
    }

    /// Switches `display` to workspace `n`: parks what is showing there, brings back what was
    /// parked on `n`, focuses its top window (or `focusID`).
    /// `via`: what asked for it (key, swipe, overview, a window that got focus, …), for the log.
    func switchTo(_ n: Int, on display: Display, focusID: CGWindowID? = nil, eventTime: Double, via: String = "?") {
        let uuid = display.uuid
        let cur = state.activeWorkspace(uuid)
        guard n != cur else {
            hud.flash(on: display, state: state, from: nil, target: nil)
            if let focusID { focus?(focusID, "12 workspace: reveal → focused", eventTime) }
            return
        }
        lastSwitch = PerformanceMonitor.now()

        // A full-screen Space showing here: the desktop's windows aren't "on screen" then, so
        // what's leaving comes from every Space's list (full-screen windows are never parked).
        let onScreen = WindowList.onScreen()
        let fullScreenUp = engine.fullScreenShowing(on: display, onScreen: onScreen) != nil
        let live = Live(fullScreenUp ? WindowList.everySpace() : onScreen)
        var parks: [CGWindowID] = []
        for (z, id) in leaving(display, live).enumerated() {
            guard let f = currentFrame(id, live) else { continue }
            state.hidden[String(id)] = entry(for: f, ws: cur, display: display, z: z + 1)
            parks.append(id)
        }
        // Minimized windows and windows of hidden apps stay where they are, but belong to the
        // workspace being left (below its showing windows).
        let screens = displays.displays
        let skip = ignoredPIDs()
        let pinnedEverywhere = state.globallyPinned
        let sleepers = Sleepers.leaving(windows: engine.windows.values.filter { !skip.contains($0.pid) && !pinnedEverywhere.contains($0.id) }.map { ($0.id, isAsleep($0), $0.frame) },
                                        display: display.id, isParked: { self.state.isParked($0) || self.moves.isParking($0) },
                                        displayOf: { Geometry.display(for: $0, in: screens)?.id })
        for (i, id) in sleepers.enumerated() {
            guard let w = engine.windows[id] else { continue }
            var e = entry(for: w.frame, ws: cur, display: display, z: parks.count + i + 1)
            e.asleep = true
            state.hidden[String(id)] = e
        }
        var restores: [(CGWindowID, CGRect)] = []
        var previous: [CGWindowID: ParkedWindow] = [:]
        for (id, e) in state.incoming(n, on: uuid) {
            state.hidden.removeValue(forKey: String(id))
            if e.isAsleep { continue }                           // never moved: nothing to bring back
            previous[id] = e
            // Fitted: the display may have changed size since it was parked.
            restores.append((id, Parking.fit(e.relativeFrame, into: display.visibleFrame.size)
                .offsetBy(dx: display.visibleFrame.minX, dy: display.visibleFrame.minY)))
        }
        state.activate(n, on: uuid)               // remembers the workspace it replaces
        // Its most recent window may be a full-screen one: focusing that shows its Space.
        let top = WorkspaceArrival.window(asked: focusID, restored: restores.map(\.0),
                                          fullScreen: state.fullScreenWindows(of: n, on: uuid), mru: recentWindows?() ?? [])
        let seq = ops.begin(displays: [uuid], windows: parks + restores.map(\.0))
        Log.info(.workspaces, "#\(seq) switch \(cur) → \(n) on \(display.name) (\(via)): park \(parks.count), restore \(restores.count)")

        run(seq: seq, parks: parks, home: display, restores: restores, focusOn: top, focusSince: eventTime, previous: previous) { [weak self] in
            guard let self else { return }
            self.save()
            // A newer operation on this display owns its focus now (this one finished late).
            guard self.ops.isLatest(seq, on: uuid) else {
                self.earlyFocused.removeValue(forKey: seq); self.failedFocus.remove(seq); return
            }
            if let top { self.finishFocus(top, seq: seq, on: display, metric: "12 workspace: switch → focused", since: eventTime) }
            else { self.focusTopOrNothing(on: display, eventTime: eventTime) }
            // Nothing of the new workspace to focus, but a full-screen Space still showing here:
            // back to the desktop, where the workspace is.
            if top == nil, self.engine.fullScreenShowing(on: display) != nil { self.showDesktop() }
            self.perf.record("13 workspace: switch total", since: eventTime)
        }
        hud.flash(on: display, state: state, from: cur, target: nil)
    }

    /// Four-finger swipe: next (+1) / previous (−1) workspace on the screen under the mouse.
    func step(_ dir: Int, eventTime: Double, via: String = "swipe") {
        if engine.settlingFor > 0 {                          // just started: see `perform`
            DispatchQueue.main.asyncAfter(deadline: .now() + engine.settlingFor) { [weak self] in self?.step(dir, eventTime: eventTime, via: via) }
            return
        }
        guard let d = mouseDisplay() else { return }
        switchTo(state.stepped(dir, on: d.uuid), on: d, eventTime: eventTime, via: via)
    }

    /// ⌥ Tab: back to the workspace `display` showed before this one. With none (nothing
    /// switched yet, or it was reset) it only flashes the HUD, like picking the current one.
    func backAndForth(on display: Display, eventTime: Double, via: String = "?") {
        switchTo(state.previousWorkspace(display.uuid) ?? state.activeWorkspace(display.uuid), on: display, eventTime: eventTime, via: via)
    }

    /// ⌥⇧ N: sends the focused window to workspace `n` of its display. `follow`: then shows
    /// `n` there with the window focused.
    func moveFocused(to n: Int, follow: Bool = false, eventTime: Double, via: String = "?") {
        // Where it really is (Monarch's own copy can still hold a parked position): where a
        // restore in flight takes it, else the window server's frame.
        guard let id = engine.focusedID, !state.isParked(id), !isIgnored(id), let w = engine.windows[id] else { return }
        let frame = CurrentFrame.best(restoreTarget: moves.restoreTarget(id), live: WindowList.frame(of: id), cached: w.frame)
        guard !isOffScreen(frame), let d = Geometry.display(for: frame, in: displays.displays) else { return }
        guard n != state.activeWorkspace(d.uuid) else { return }
        // Sent to one workspace: no longer on every one (a workspace pin goes with it).
        if state.pin(of: id) == .global { state.setPin(id, .workspace); syncPins() }
        lastSwitch = PerformanceMonitor.now()
        state.makeRoom(1, onTopOf: n, on: d.uuid)                 // on top of what's there
        state.hidden[String(id)] = entry(for: frame, ws: n, display: d, z: 1)
        if follow {
            // Recorded as parked on `n` but not moved: the switch leaves it out of what it
            // parks (parked windows aren't "leaving"), restores it in place as the top window
            // of `n` and focuses it.
            switchTo(n, on: d, focusID: id, eventTime: eventTime, via: via + ", following the window")
            return
        }
        let seq = ops.begin(displays: [d.uuid], windows: [id])
        run(seq: seq, parks: [id], home: d, restores: []) { [weak self] in
            guard let self else { return }
            self.save()
            if self.ops.isLatest(seq, on: d.uuid) { self.focusTopOrNothing(on: d, eventTime: eventTime) }
        }
        hud.flash(on: d, state: state, from: nil, target: n)
    }

    /// ⌃⌥⇧ N: sends every window showing on `display` to its workspace `n`, keeping their
    /// stacking order, on top of the windows already there. The screen stays where it is.
    func sendAll(to n: Int, from display: Display, eventTime: Double) {
        let cur = state.activeWorkspace(display.uuid)
        let live = Live(WindowList.onScreen())
        let ids = leaving(display, live).filter { currentFrame($0, live) != nil }
        guard n != cur, !ids.isEmpty else { hud.flash(on: display, state: state, from: nil, target: nil); return }
        lastSwitch = PerformanceMonitor.now()
        state.makeRoom(ids.count, onTopOf: n, on: display.uuid)
        for (z, id) in ids.enumerated() {
            guard let f = currentFrame(id, live) else { continue }
            state.hidden[String(id)] = entry(for: f, ws: n, display: display, z: z + 1)
        }
        let seq = ops.begin(displays: [display.uuid], windows: ids)
        Log.info(.workspaces, "#\(seq) send all \(ids.count) window(s) on \(display.name) from \(cur) to \(n)")
        run(seq: seq, parks: ids, home: display, restores: []) { [weak self] in
            guard let self else { return }
            self.save()
            if self.ops.isLatest(seq, on: display.uuid) { self.focusTopOrNothing(on: display, eventTime: eventTime) }
            self.perf.record("13 workspace: send all total", since: eventTime)
        }
        hud.flash(on: display, state: state, from: nil, target: n)
    }

    /// ⌃⇧ N: every window of the focused app (on any workspace or display) to workspace `n`
    /// of the focused window's display. If `n` is showing there they all appear there;
    /// otherwise they're all parked on `n` (the screen stays, like ⌥⇧ N).
    func gatherApp(to n: Int, eventTime: Double) {
        guard let fid = engine.focusedID, let fw = engine.windows[fid] else { return }
        let list = displays.displays
        let live = Live(WindowList.onScreen())
        let target: Display
        if let e = state.parked(fid), let d = display(e.scr) { target = d }
        else if let d = currentFrame(fid, live).flatMap({ Geometry.display(for: $0, in: list) }) ?? mouseDisplay() { target = d }
        else { return }
        let active = state.activeWorkspace(target.uuid)

        // The app's windows, top-most first: showing ones in window-server order, then parked
        // ones by their stack position. Minimized windows stay where they are.
        let pinnedEverywhere = state.globallyPinned
        let appWindows = engine.windows.values.filter { $0.pid == fw.pid && !$0.isMinimized && !moves.isParking($0.id) && !isIgnored($0.id)
            && !pinnedEverywhere.contains($0.id) }
        let rank = Dictionary(live.order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        var located: [(id: UInt32, location: AppGather.Location, key: Int)] = []
        for w in appWindows {
            if let e = state.parked(w.id) {
                located.append((w.id, .parked(e), 100_000 + e.z))
            } else if let f = currentFrame(w.id, live), !isOffScreen(f), let d = Geometry.display(for: f, in: list) {
                located.append((w.id, .shown(on: d, frame: f), rank[w.id] ?? 50_000))
            }
        }
        located.sort { $0.key < $1.key }
        let plan = AppGather.plan(windows: located.map { ($0.id, $0.location) }, focused: fid,
                                  target: target, workspace: n, active: active)
        let app = engine.apps[fw.pid]?.name ?? "?"
        guard !plan.isEmpty else { hud.flash(on: target, state: state, from: nil, target: n == active ? nil : n); return }
        lastSwitch = PerformanceMonitor.now()
        if plan.parkedOnN > 0 { state.makeRoom(plan.parkedOnN, onTopOf: n, on: target.uuid) }
        for (id, e) in plan.relabel { state.hidden[String(id)] = e }
        for (id, e) in plan.park { state.hidden[String(id)] = e }
        var previous: [CGWindowID: ParkedWindow] = [:]
        for (id, _) in plan.restore { if let e = state.hidden.removeValue(forKey: String(id)) { previous[id] = e } }
        let moved = plan.park.map(\.id) + plan.relabel.map(\.id) + plan.restore.map(\.id)
        let seq = ops.begin(displays: [target.uuid], windows: moved)
        Log.info(.workspaces, "#\(seq) gather \(moved.count) \(app) window(s) on workspace \(n) of \(target.name)"
                 + (n == active ? " (showing)" : " (parked)"))
        run(seq: seq, parks: plan.park.map(\.id), home: target, restores: plan.restore.map { ($0.id, $0.frame) },
            focusOn: n == active ? fid : nil, focusSince: eventTime, previous: previous) { [weak self] in
            guard let self else { return }
            self.save()
            guard self.ops.isLatest(seq, on: target.uuid) else {
                self.earlyFocused.removeValue(forKey: seq); self.failedFocus.remove(seq); return
            }
            if n == active { self.finishFocus(fid, seq: seq, on: target, metric: "12 workspace: gather → focused", since: eventTime) }
            else { self.focusTopOrNothing(on: target, eventTime: eventTime) }
        }
        if plan.restore.isEmpty && plan.park.isEmpty { save() }          // only relabelled: nothing moves
        hud.flash(on: target, state: state, from: nil, target: n == active ? nil : n)
    }

    /// ⌥⇧ [: every app on `display` (showing, or parked on any of its workspaces) onto a
    /// workspace of its own (app rules first, then by kind: see `AutoArrange`). The screen stays
    /// on its workspace: windows that now belong to it come forward, the rest are parked.
    /// Minimized windows, hidden apps, full-screen windows, the scratchpad and ignored apps stay.
    func autoArrange(on display: Display, eventTime: Double) {
        let live = Live(WindowList.onScreen())
        let active = state.activeWorkspace(display.uuid)
        let pad = state.scratchpad
        let rank = Dictionary(live.order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })

        // The display's windows, top-most first: showing ones in window-server order, then parked ones.
        var located: [(id: UInt32, location: AppGather.Location, key: Int)] = []
        for id in leaving(display, live) where id != pad && !moves.isParking(id) {
            guard let w = engine.windows[id], !w.isFullScreen, let f = currentFrame(id, live) else { continue }
            located.append((id, .shown(on: display, frame: f), rank[id] ?? 50_000))
        }
        for (k, e) in state.hidden where e.scr == display.uuid && !e.isAsleep && !e.isScratchpad {
            // Asleep covers minimized windows and windows of hidden apps (⌘H).
            guard let id = UInt32(k), id != pad, let w = engine.windows[id], !isAsleep(w), !w.isFullScreen,
                  !moves.isParking(id), !isIgnored(id), state.pin(of: id) != .global else { continue }
            located.append((id, .parked(e), 100_000 + e.ws * 1_000 + e.z))
        }
        located.sort { $0.key < $1.key }

        var pids: [pid_t] = []
        for l in located { if let p = engine.windows[l.id]?.pid, !pids.contains(p) { pids.append(p) } }
        let apps = pids.map { p in
            let b = bundleID(of: p)
            return AutoArrange.App(pid: p, bundleID: b, lsCategory: b.flatMap(Self.appCategory))
        }
        let assigned = AutoArrange.assign(apps: apps, rules: rules, display: display, displays: displays.displays)

        // One plan per target workspace, all applied together.
        var parks: [(id: UInt32, entry: ParkedWindow)] = [], relabels: [(id: UInt32, entry: ParkedWindow)] = []
        var restores: [(CGWindowID, CGRect)] = []
        var targets: [Int: Int] = [:]                                   // workspace -> windows parked onto it
        for n in Set(assigned.values.map(\.workspace)).sorted() {
            let ws = located.filter { l in engine.windows[l.id].map { assigned[$0.pid]?.workspace == n } ?? false }
            guard let first = ws.first else { continue }
            let focus = ws.first { $0.id == engine.focusedID }?.id ?? first.id
            let plan = AppGather.plan(windows: ws.map { ($0.id, $0.location) }, focused: focus,
                                      target: display, workspace: n, active: active)
            parks += plan.park; relabels += plan.relabel; restores += plan.restore.map { ($0.id, $0.frame) }
            if plan.parkedOnN > 0 { targets[n] = plan.parkedOnN }
        }
        let summary = pids.compactMap { p -> String? in
            guard let a = assigned[p] else { return nil }
            let why: String = if case let .group(g) = a.reason { g.label } else { "rule" }
            return "\(engine.apps[p]?.name ?? "?")→\(a.workspace) (\(why))"
        }.joined(separator: ", ")
        let moved = parks.map(\.id) + relabels.map(\.id) + restores.map(\.0)
        guard !moved.isEmpty else {
            Log.info(.workspaces, "auto-arrange on \(display.name): already arranged: \(summary)")
            hud.toast("Already arranged", on: display)
            return
        }
        lastSwitch = PerformanceMonitor.now()
        for (n, count) in targets { state.makeRoom(count, onTopOf: n, on: display.uuid) }
        for (id, e) in relabels { state.hidden[String(id)] = e }
        for (id, e) in parks { state.hidden[String(id)] = e }
        var previous: [CGWindowID: ParkedWindow] = [:]
        for (id, _) in restores { if let e = state.hidden.removeValue(forKey: String(id)) { previous[id] = e } }
        let seq = ops.begin(displays: [display.uuid], windows: moved)
        Log.info(.workspaces, "#\(seq) auto-arrange \(moved.count) window(s) on \(display.name): \(summary)")
        run(seq: seq, parks: parks.map(\.id), home: display, restores: restores, previous: previous) { [weak self] in
            guard let self else { return }
            self.save()
            if self.ops.isLatest(seq, on: display.uuid) { self.focusTopOrNothing(on: display, eventTime: eventTime) }
            self.perf.record("13 workspace: auto-arrange total", since: eventTime)
        }
        if parks.isEmpty && restores.isEmpty { save() }                 // only relabelled: nothing moves
        hud.toast("Arranged into workspaces", on: display)
    }

    /// An app's LSApplicationCategoryType, read once per bundle id.
    private static var categories: [String: String?] = [:]
    private static func appCategory(_ bundleID: String) -> String? {
        if let c = categories[bundleID] { return c }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let c = url.flatMap { Bundle(url: $0)?.infoDictionary?["LSApplicationCategoryType"] as? String }
        categories[bundleID] = c
        return c
    }

    /// Overview drag: put window `id` on workspace `n` of `target` (visible if `n` is active there).
    func place(_ id: CGWindowID, on target: Display, workspace n: Int, then done: (() -> Void)? = nil) {
        guard let w = engine.windows[id], !isIgnored(id) else { return }
        // Dropped on one workspace: no longer on every one (as sending it there does).
        if state.pin(of: id) == .global { state.setPin(id, .workspace); syncPins() }
        // In full screen it can't be moved or parked: it just belongs to workspace `n` now.
        if w.isFullScreen, let fs = state.fullScreenOwner(id) {
            state.fullScreen?[String(id)] = FullScreenWindow(ws: n, scr: fs.scr)
            Log.info(.workspaces, "\(who(id)) (full screen) now on workspace \(n)")
            save()
            done?()
            return
        }
        let rel: CGRect
        if let e = state.parked(id) { rel = e.relativeFrame }
        else {
            // Its real frame, not Monarch's possibly lagging copy (which could be a parked spot).
            let f = CurrentFrame.best(restoreTarget: moves.restoreTarget(id), live: WindowList.frame(of: id), cached: w.frame)
            let home = Geometry.display(for: f, in: displays.displays) ?? target
            rel = f.offsetBy(dx: -home.visibleFrame.minX, dy: -home.visibleFrame.minY)
        }
        let fitted = Parking.fit(rel, into: target.visibleFrame.size)
        lastSwitch = PerformanceMonitor.now()
        let seq = ops.begin(displays: [target.uuid], windows: [id])
        if n == state.activeWorkspace(target.uuid) {
            state.hidden.removeValue(forKey: String(id))
            run(seq: seq, parks: [], home: target, restores: [(id, fitted.offsetBy(dx: target.visibleFrame.minX, dy: target.visibleFrame.minY))]) {
                [weak self] in self?.save(); done?()
            }
        } else {
            // On top of that workspace: it's the window just dropped there.
            state.hidden.removeValue(forKey: String(id))
            state.makeRoom(1, onTopOf: n, on: target.uuid)
            state.hidden[String(id)] = ParkedWindow(ws: n, scr: target.uuid, x: fitted.minX, y: fitted.minY,
                                                    w: fitted.width, h: fitted.height, z: 1)
            run(seq: seq, parks: [id], home: target, restores: []) { [weak self] in self?.save(); done?() }
        }
    }

    // MARK: Pins

    /// How a window is pinned, if it is (the title-bar menu shows it).
    func pin(of id: CGWindowID) -> Pin? { state.pin(of: id) }

    /// ⌃⌥ P / ⌥⌘ P (or the title-bar menu): pins `id` (the focused window when nil) as `kind`;
    /// already pinned that way, unpins it.
    func togglePin(_ kind: Pin, id: CGWindowID? = nil) {
        let d = mouseDisplay()
        guard isActive, let id = id ?? engine.focusedID, engine.windows[id] != nil,
              !state.isParked(id), !isIgnored(id), id != state.scratchpad else { NSSound.beep(); return }
        let now = state.togglePin(id, kind)
        save()
        let app = engine.windows[id].flatMap { engine.apps[$0.pid]?.name } ?? "?"
        Log.info(.workspaces, "pin \(app) \(id): \(now?.rawValue ?? "off")")
        let done = now.map { $0 == .workspace ? "Pinned on this workspace" : "Pinned on every workspace" } ?? "Unpinned"
        if now != nil, !WindowPreviews.allowed {
            // The copy that keeps it on top is a screen capture. One toast: a second would replace the first.
            hud.toast(done + " · allow Screen Recording to keep it on top", on: d)
            WindowPreviews.requestOnce()
        } else {
            hud.toast(done, on: d)
        }
        syncPins()
    }

    /// The live copies that keep pinned windows above the others (see `PinOverlays`).
    private lazy var overlays: PinOverlays = {
        let o = PinOverlays(engine: engine)
        o.isShowing = { [unowned self] id, f in pinShowing(id, frame: f) }
        o.onClick = { [unowned self] id in focus?(id, "12 workspace: pin copy → focused", PerformanceMonitor.now()) }
        o.onMenu = { [unowned self] id, p in pinMenu?(id, p) }
        return o
    }()

    /// Right-click on a pinned window's copy: the title-bar pin menu (set by the app).
    var pinMenu: ((CGWindowID, NSPoint) -> Void)?

    private func syncPins() { overlays.set(isActive ? state.pinned : []) }

    /// A pinned window shows where it belongs: on screen, not parked (its workspace left),
    /// minimized, of a hidden app or in full screen.
    private func pinShowing(_ id: CGWindowID, frame f: CGRect) -> Bool {
        guard isActive, let w = engine.windows[id], !state.isParked(id), !moves.isParking(id), !isAsleep(w), !w.isFullScreen
        else { return false }
        return !isOffScreen(f)
    }

    // MARK: Scratchpad

    /// Marks the focused window as the scratchpad window; again on it clears the mark.
    func scratchpadSet() {
        guard let id = engine.focusedID, !state.isParked(id), engine.windows[id] != nil else { return }
        let d = mouseDisplay()
        if !state.toggleScratchpadMark(id) {
            save(); hud.toast("Scratchpad window cleared", on: d); return
        }
        // A hidden previous scratchpad window would stay hidden for good: put it back on screen.
        // (toggleScratchpadMark already replaced the mark, so look it up by its entry.)
        for (k, e) in state.hidden where e.isScratchpad {
            guard let old = UInt32(k), old != id, let od = display(e.scr) else { continue }
            place(old, on: od, workspace: state.activeWorkspace(od.uuid))
        }
        save()
        hud.toast("Scratchpad window set", on: d)
    }

    /// Hidden or elsewhere: brought here, centered, focused. Showing and focused: hidden.
    /// Showing but not focused: focused. With no window marked, `scratchpadApp`'s first
    /// window is used (the app is launched if it isn't running).
    func scratchpadToggle(eventTime: Double) {
        guard let md = mouseDisplay() else { return }
        var id = state.scratchpad.flatMap { engine.windows[$0] != nil ? $0 : nil }
        if id == nil {
            state.scratchpad = nil
            let app = scratchpadApp.lowercased()
            guard !app.isEmpty else { hud.toast("No scratchpad window: focus one and set it first", on: md); return }
            id = engine.windows.values.filter { bundleID(of: $0.pid)?.lowercased() == app }
                .sorted { ($0.isMinimized ? 1 : 0, $0.id) < ($1.isMinimized ? 1 : 0, $1.id) }.first?.id
            guard let found = id else { launchScratchpadApp(scratchpadApp, on: md); return }
            state.scratchpad = found
            save()
        }
        guard let id, let w = engine.windows[id] else { return }
        let entry = state.parked(id)
        let frame = CurrentFrame.best(restoreTarget: moves.restoreTarget(id), live: WindowList.frame(of: id), cached: w.frame)
        let on = entry == nil ? Geometry.display(for: frame, in: displays.displays) : nil
        let asleep = isAsleep(w)
        switch Scratchpad.toggle(parked: entry != nil || asleep || isOffScreen(frame),
                                 onMouseDisplay: on?.uuid == md.uuid, focused: engine.focusedID == id) {
        case .focus:
            focus?(id, "12 workspace: scratchpad → focused", eventTime)
        case .hide:
            guard let d = on else { return }
            lastSwitch = PerformanceMonitor.now()
            // Parked on "workspace 0": no switch restores it, restoreAll and quit still do.
            state.hidden[String(id)] = self.entry(for: frame, ws: ParkedWindow.scratchpadWorkspace, display: d, z: 0)
            let seq = ops.begin(displays: [d.uuid], windows: [id])
            run(seq: seq, parks: [id], home: d, restores: []) { [weak self] in
                guard let self else { return }
                self.save()
                if self.ops.isLatest(seq, on: d.uuid) { self.focusTopOrNothing(on: d, eventTime: eventTime) }
            }
        case .bring:
            bringScratchpad(id, on: md, eventTime: eventTime)
        }
    }

    private func bringScratchpad(_ id: CGWindowID, on md: Display, eventTime: Double) {
        guard let w = engine.windows[id] else { return }
        var previous: [CGWindowID: ParkedWindow] = [:]
        let size: CGSize
        if let e = state.hidden.removeValue(forKey: String(id)) {
            previous[id] = e
            size = e.relativeFrame.size
        } else {
            size = CurrentFrame.best(restoreTarget: moves.restoreTarget(id), live: WindowList.frame(of: id), cached: w.frame).size
        }
        wakeUp(id)
        lastSwitch = PerformanceMonitor.now()
        let target = Scratchpad.frame(size: size, in: md.visibleFrame)
        let seq = ops.begin(displays: [md.uuid], windows: [id])
        run(seq: seq, parks: [], home: md, restores: [(id, target)], focusOn: id, focusSince: eventTime, previous: previous) { [weak self] in
            guard let self else { return }
            self.save()
            guard self.ops.isLatest(seq, on: md.uuid) else {
                self.earlyFocused.removeValue(forKey: seq); self.failedFocus.remove(seq); return
            }
            self.finishFocus(id, seq: seq, on: md, metric: "12 workspace: scratchpad → focused", since: eventTime)
        }
    }

    private func launchScratchpadApp(_ bundleID: String, on d: Display) {
        // Already running but with no window: bring it forward (its first window to open later
        // isn't the user's pick, so nothing is armed).
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate()
            hud.toast("The scratchpad app has no window", on: d)
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            hud.toast("Scratchpad app not found: \(bundleID)", on: d); return
        }
        scratchLaunch = (bundleID, PerformanceMonitor.now() + 15)       // its first new window becomes the scratchpad
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    /// Shows the workspace holding window `id` and focuses it.
    /// Remembers which workspace a window was minimized on (while that workspace showed), so
    /// the overview can say where it's from and `bringBack` can open it there; forgets it once
    /// the window is back.
    private func noteMinimized(_ w: ManagedWindow) {
        guard isActive else { return }
        if w.isMinimized {
            guard !state.isParked(w.id), let d = Geometry.display(for: w.frame, in: displays.displays) else { return }
            if state.noteMinimized(w.id, scr: d.uuid, ws: state.activeWorkspace(d.uuid)) { save() }
        } else if state.forgetMinimized(w.id) {
            save()
        }
    }

    /// A window picked from the overview's bottom panel (click or ↩). A minimized window opens
    /// where `minimizedOpen` says: on the workspace it was minimized from, or on the workspace
    /// showing now on the mouse's display. Anything else in the panel (an app hidden, another
    /// Space, off screen) is un-hidden and revealed where it is.
    func bringBack(_ id: CGWindowID, eventTime: Double = PerformanceMonitor.now()) {
        guard let w = engine.windows[id] else { return }
        guard w.isMinimized, isActive else {
            if isAsleep(w) { wakeUp(id) }
            reveal(id, eventTime: eventTime, via: "picked in the overview's strip")
            return
        }
        let origin = state.minimizedOrigin(id)
        switch minimizedOpen {
        case .origin:
            if let o = origin, let d = display(o.scr), !state.isParked(id), o.ws != state.activeWorkspace(o.scr) {
                // Give it an asleep entry on its workspace: `reveal` then shows that workspace
                // and wakes it there (the path a minimized window on a hidden workspace takes).
                let f = w.frame.offsetBy(dx: -d.visibleFrame.minX, dy: -d.visibleFrame.minY)
                state.makeRoom(1, onTopOf: o.ws, on: d.uuid)
                state.hidden[String(id)] = ParkedWindow(ws: o.ws, scr: d.uuid, x: f.minX, y: f.minY,
                                                        w: f.width, h: f.height, z: 1, asleep: true)
            }
            reveal(id, eventTime: eventTime, via: "picked in the overview's strip")
        case .current:
            guard let here = mouseDisplay() else { reveal(id, eventTime: eventTime); return }
            wakeUp(id)
            if state.hidden.removeValue(forKey: String(id)) != nil { save() }
            let f = WindowList.frame(of: id) ?? w.frame
            if Geometry.display(for: f, in: displays.displays)?.id == here.id {
                focus?(id, "12 workspace: reveal → focused", eventTime)
            } else {
                place(id, on: here, workspace: state.activeWorkspace(here.uuid)) { [weak self] in
                    self?.focus?(id, "12 workspace: reveal → focused", eventTime)
                }
            }
        }
    }

    /// A window from the overview's bottom panel carried or sent to workspace `n` of `display`:
    /// un-minimized and its app shown, then placed like any window.
    func placeFromPanel(_ id: CGWindowID, on display: Display, workspace n: Int) {
        guard let w = engine.windows[id] else { return }
        if isAsleep(w) {
            wakeUp(id)
            // An asleep entry would wake its old workspace; the window goes where it's put now.
            if state.parked(id)?.isAsleep == true { state.hidden.removeValue(forKey: String(id)) }
            state.forgetMinimized(id)
        }
        place(id, on: display, workspace: n)
    }

    /// Where a minimized window was minimized from, for the overview: its workspace, and the
    /// display's name when there's more than one display.
    func minimizedLabel(_ id: CGWindowID) -> String? {
        guard let o = state.minimizedOrigin(id) else { return nil }
        let name = workspaceTitle(o.ws)
        guard displays.displays.count > 1 else { return name }
        return name + " · " + (display(o.scr)?.name ?? "disconnected display")
    }

    private func workspaceTitle(_ n: Int) -> String {
        "workspace \(n)" + (names[n].map { " " + $0 } ?? "")
    }

    /// `via`: what picked it, for the log.
    func reveal(_ id: CGWindowID, eventTime: Double = PerformanceMonitor.now(), via: String = "?") {
        let via = via + ": " + who(id)
        // The hidden scratchpad window (picked in the switcher, Dock click): brought here, not "its workspace".
        if let e = state.parked(id), e.isScratchpad {
            if let d = mouseDisplay() { bringScratchpad(id, on: d, eventTime: eventTime) }
            return
        }
        // In full screen, owned by a workspace that isn't showing: show that workspace (and the
        // window's Space).
        if let fs = state.fullScreenOwner(id), fs.ws != state.activeWorkspace(fs.scr), let d = display(fs.scr) {
            switchTo(fs.ws, on: d, focusID: id, eventTime: eventTime, via: via + " (full screen)")
            return
        }
        guard let e = state.parked(id) else {
            if isStranded(id) { rescue(id, eventTime: eventTime) } else { focus?(id, "12 workspace: reveal → focused", eventTime) }
            return
        }
        // Asleep (never moved): show its workspace, or just focus it if that's showing, and wake
        // it up (it was picked: un-minimize it, show its app).
        if e.isAsleep {
            wakeUp(id)
            if let d = display(e.scr), e.ws != state.activeWorkspace(e.scr) {
                switchTo(e.ws, on: d, focusID: id, eventTime: eventTime, via: via)
            } else {
                state.hidden.removeValue(forKey: String(id))
                save()
                focus?(id, "12 workspace: reveal → focused", eventTime)
            }
            return
        }
        let live = WindowList.frame(of: id) ?? engine.windows[id]?.frame
        // Back on screen by hand: just forget it. (Not while its park is still on the way: it
        // hasn't left the screen yet.)
        if let f = live, !isOffScreen(f), !moves.isParking(id) {
            state.hidden.removeValue(forKey: String(id))
            save()
            focus?(id, "12 workspace: reveal → focused", eventTime)
            return
        }
        if let d = display(e.scr), e.ws == state.activeWorkspace(e.scr), !moves.isParking(id) {
            // Its workspace is already showing (a restore that failed, an entry left behind):
            // switching would do nothing and focus a window nobody can see. Bring it back.
            state.hidden.removeValue(forKey: String(id))
            let seq = ops.begin(displays: [d.uuid], windows: [id])
            run(seq: seq, parks: [], home: d, restores: [(id, Parking.fit(e.relativeFrame, into: d.visibleFrame.size)
                .offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY))], previous: [id: e]) { [weak self] in
                self?.save()
                self?.focus?(id, "12 workspace: reveal → focused", eventTime)
            }
        } else if let d = display(e.scr) {
            switchTo(e.ws, on: d, focusID: id, eventTime: eventTime, via: via)
        } else if let d = displays.displays.first {            // its display is gone: bring it here
            state.hidden.removeValue(forKey: String(id))
            let seq = ops.begin(displays: [d.uuid], windows: [id])
            run(seq: seq, parks: [], home: d, restores: [(id, Parking.fit(e.relativeFrame, into: d.visibleFrame.size)
                .offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY))]) { [weak self] in
                self?.save()
                self?.focus?(id, "12 workspace: reveal → focused", eventTime)
            }
        }
    }

    /// The display a window belongs to while it's off screen: its parked entry's, or the one
    /// a restore in flight is taking it to.
    func homeDisplayID(of id: CGWindowID) -> UInt32? {
        let screens = displays.displays
        if let e = state.parked(id) { return screens.first { $0.uuid == e.scr }?.id }
        if let t = moves.restoreTarget(id) { return Geometry.display(for: t, in: screens)?.id }
        return nil
    }

    /// Off screen with no workspace that knows it (an entry lost to a bug or a crash).
    func isStranded(_ id: CGWindowID) -> Bool {
        guard let w = engine.windows[id] else { return false }
        return WorkspaceSwitch.isStranded(parked: state.isParked(id), moving: moves.isParking(id) || moves.restoreTarget(id) != nil,
                                          minimized: w.isMinimized, frame: WindowList.frame(of: id) ?? w.frame,
                                          displays: displays.displays)
    }

    /// Brings a stranded window onto the current workspace of the display under the mouse
    /// (near its top-left, at its own size) and focuses it.
    private func rescue(_ id: CGWindowID, eventTime: Double) {
        Log.notice(.workspaces, "picked \(who(id)), stranded off screen with no workspace: brought back")
        guard let w = engine.windows[id], let d = mouseDisplay() else { return }
        let rel = CGRect(x: 40, y: 40, width: w.frame.width, height: w.frame.height)
        let frame = Parking.fit(rel, into: d.visibleFrame.size).offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)
        lastSwitch = PerformanceMonitor.now()
        let seq = ops.begin(displays: [d.uuid], windows: [id])
        run(seq: seq, parks: [], home: d, restores: [(id, frame)], focusOn: id, focusSince: eventTime) { [weak self] in
            guard let self else { return }
            self.save()
            self.finishFocus(id, seq: seq, on: d, metric: "12 workspace: reveal → focused", since: eventTime)
        }
    }

    /// A restore onto the showing workspace failed (a busy app): one more try after a second.
    private func retryRestore(_ id: CGWindowID, entry e: ParkedWindow) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isStranded(id), let d = self.display(e.scr) ?? self.displays.displays.first else { return }
            let frame = Parking.fit(e.relativeFrame, into: d.visibleFrame.size).offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)
            let seq = self.ops.begin(displays: [], windows: [id])
            self.run(seq: seq, parks: [], home: d, restores: [(id, frame)]) { [weak self] in self?.save() }
        }
    }

    /// Windows stuck where Monarch parks windows, with no entry (a crash between moving and
    /// saving, a lost entry, an unreadable workspaces.json): back onto the showing workspace.
    func rescueParkedOrphans() {
        guard isActive else { return }
        let list = displays.displays
        var restores: [(CGWindowID, CGRect)] = []
        for w in engine.windows.values where isStranded(w.id) {
            let f = WindowList.frame(of: w.id) ?? w.frame
            guard Parking.looksParked(f, displays: list), let d = mouseDisplay() else { continue }
            let rel = CGRect(x: 40, y: 40, width: f.width, height: f.height)
            restores.append((w.id, Parking.fit(rel, into: d.visibleFrame.size).offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)))
        }
        // Entries on displays that aren't connected (unplugged while Monarch wasn't running):
        // nothing can switch to them. Back onto the display under the mouse.
        var previous: [CGWindowID: ParkedWindow] = [:]
        let orphaned = state.takeOnMissingDisplays(connected: Set(list.map(\.uuid)))
        for (id, e) in orphaned where !e.isAsleep && engine.windows[id] != nil {
            guard let d = mouseDisplay() ?? list.first else { continue }
            previous[id] = e
            restores.append((id, Parking.fit(e.relativeFrame, into: d.visibleFrame.size).offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)))
        }
        // Asleep entries whose window is awake now (unminimized while Monarch wasn't running):
        // on their workspace if it shows; otherwise parked properly (it's on screen).
        var awakeParks: [String: [CGWindowID]] = [:]
        for (k, e) in state.hidden where e.isAsleep {
            guard let id = UInt32(k), let w = engine.windows[id], !isAsleep(w) else { continue }
            if e.ws == state.activeWorkspace(e.scr) { state.hidden.removeValue(forKey: k) }
            else { state.hidden[k]?.asleep = nil; awakeParks[e.scr, default: []].append(id) }
        }
        for (uuid, ids) in awakeParks {
            guard let d = display(uuid) else { continue }
            run(seq: ops.begin(displays: [], windows: ids), parks: ids, home: d, restores: []) { [weak self] in self?.save() }
        }
        // Entries on the workspace that is showing (a restore cut off by a quit or restart):
        // parked where nobody can switch to them. Back to their own place. (Asleep ones are
        // just forgotten: they were never moved.)
        for (k, e) in state.hidden where e.isAsleep && e.ws == state.activeWorkspace(e.scr) { state.hidden.removeValue(forKey: k) }
        let stuck = state.takeOnShowingWorkspace { [self] id in
            engine.windows[id] != nil && !moves.isParking(id) && state.parked(id).flatMap { display($0.scr) } != nil
        }
        for (id, e) in stuck {
            guard let d = display(e.scr) else { continue }
            previous[id] = e
            restores.append((id, Parking.fit(e.relativeFrame, into: d.visibleFrame.size).offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)))
        }
        if !orphaned.isEmpty { Log.notice(.workspaces, "launch rescue: \(orphaned.count) window(s) parked on a display that isn't connected: brought back") }
        guard !restores.isEmpty, let home = list.first else { save(); return }
        Log.notice(.workspaces, "launch rescue: \(restores.count - stuck.count - orphaned.count) window(s) stranded off screen, \(stuck.count) parked on the showing workspace: brought back")
        let seq = ops.begin(displays: [], windows: restores.map(\.0))
        run(seq: seq, parks: [], home: home, restores: restores, previous: previous) { [weak self] in self?.save() }
    }

    /// ⌃⌥⇧ 0, and on display changes: every parked window back, all displays on workspace 1.
    func restoreAll() {
        var restores: [(CGWindowID, CGRect)] = []
        var previous: [CGWindowID: ParkedWindow] = [:]
        let list = displays.displays
        for (k, e) in state.hidden where !e.isAsleep {            // asleep ones were never moved
            guard let id = UInt32(k), let d = display(e.scr) ?? list.first else { continue }
            previous[id] = e
            restores.append((id, Parking.fit(e.relativeFrame, into: d.visibleFrame.size)
                .offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)))
        }
        // Also rescue windows left off screen without a parked entry (a lost park, a crash):
        // ⌃⌥⇧ 0 means "every window back", whatever the saved state says.
        let parkedIDs = Set(previous.keys)
        for w in engine.windows.values where !parkedIDs.contains(w.id) && isStranded(w.id) {      // skips windows being moved
            guard let d = Geometry.display(for: w.frame, in: list) ?? list.first else { continue }
            let rel = CGRect(x: 40, y: 40, width: w.frame.width, height: w.frame.height)
            restores.append((w.id, Parking.fit(rel, into: d.visibleFrame.size)
                .offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)))
        }
        Log.notice(.workspaces, "restore all: \(restores.count) window(s) back, every display on workspace 1")
        state.hidden.removeAll()
        state.resetActive()
        state.snapshots = nil                                    // "everything back" includes unplugged displays' memory
        guard let home = list.first else { save(); return }
        let seq = ops.begin(displays: list.map(\.uuid), windows: restores.map(\.0))
        run(seq: seq, parks: [], home: home, restores: restores, previous: previous) { [weak self] in self?.save() }
        if restores.isEmpty { save() }
    }

    /// A display plugged in or out, or resized or rearranged. After the arrangement has been the
    /// same for 2 s (a monitor that blinks off and on changes nothing):
    /// - a display that is gone: its workspaces are remembered and its windows come onto the
    ///   remaining display; the other displays' workspaces and parked windows are untouched;
    /// - a display that is back (same UUID, same boot): its workspaces and windows return;
    /// - same displays, new geometry: nothing is forgotten; parked windows are parked again.
    func displaysChanged() {
        let now = Self.signature(displays.displays)
        guard isActive else { arrangement.accept(now); return }    // not managing workspaces now
        let wasPending = restoreWork != nil
        restoreWork?.cancel()
        restoreWork = nil
        guard arrangement.changed(to: now) == .scheduleRestore else {
            // Blinked back: nothing changed. Windows macOS pulled on screen meanwhile go back.
            displaysStable = true
            if wasPending { Log.notice(.displays, "displays back as before: workspaces kept"); reparkShownLater() }
            return
        }
        displaysStable = false
        Log.notice(.displays, "displays changed (\(displays.displays.count) now): handling it in 2 s unless they come back")
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            self.restoreWork = nil
            let old = self.arrangement.settled
            let new = Self.signature(self.displays.displays)
            guard self.arrangement.settle(new) else { self.displaysStable = true; return }
            self.displaysSettled(DisplayChange.between(old: old, new: new))
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func displaysSettled(_ change: DisplayChange) {
        defer {
            displaysStable = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.populateShown() }
        }
        let list = displays.displays
        // No display at all (all asleep or unplugged): nothing can be moved; state stays for when they return.
        guard let home = list.first else { return }
        state.forgetParkSpots()
        let exists: (UInt32) -> Bool = { [self] id in engine.windows[id].map { !isAsleep($0) } ?? false }

        if !change.removed.isEmpty {
            let evacuees = state.unplug(change.removed, shown: shown, exists: exists)
            Log.notice(.displays, "display(s) gone: \(evacuees.count) window(s) brought onto \(home.name), their workspaces remembered")
            var restores: [(CGWindowID, CGRect)] = []
            var previous: [CGWindowID: ParkedWindow] = [:]
            for ev in evacuees {
                restores.append((ev.id, Parking.fit(ev.entry.relativeFrame, into: home.visibleFrame.size)
                    .offsetBy(dx: home.visibleFrame.minX, dy: home.visibleFrame.minY)))
                if ev.wasParked { previous[ev.id] = ev.entry }
            }
            let seq = ops.begin(displays: [home.uuid], windows: restores.map(\.0))
            run(seq: seq, parks: [], home: home, restores: restores, previous: previous) { [weak self] in self?.save() }
            if restores.isEmpty { save() }
        }
        for uuid in change.added.sorted() {
            guard let d = display(uuid), let plan = state.replug(uuid, exists: exists) else { continue }
            Log.notice(.displays, "display \(d.name) is back: \(plan.show.count) window(s) shown, \(plan.park.count) parked again")
            let restores = plan.show.map { s in
                (CGWindowID(s.id), Parking.fit(s.entry.relativeFrame, into: d.visibleFrame.size)
                    .offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)) }
            let seq = ops.begin(displays: [d.uuid], windows: restores.map(\.0) + plan.park.map(\.id))
            run(seq: seq, parks: plan.park.map(\.id), home: d, restores: restores) { [weak self] in self?.save() }
            save()
        }
        if change.isRearrangement {
            Log.notice(.displays, "display geometry changed: workspaces kept")
            reparkShownLater()
        }
        save()
        // Anything macOS left stranded off screen meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.rescueParkedOrphans() }
    }

    /// Remembers where a window is showing (only while the displays are stable).
    private func noteShown(_ w: ManagedWindow) {
        guard isActive, displaysStable, restoreWork == nil, displays.displays.count > 1,
              !w.isMinimized, !state.isParked(w.id), !moves.isParking(w.id), moves.restoreTarget(w.id) == nil,
              !isOffScreen(w.frame) else { return }
        shown.record(w.id, frame: w.frame, z: 0, displays: displays.displays)
    }

    /// Every showing window, front to back, from the window server (at start and after a display change).
    private func populateShown() {
        guard isActive, displaysStable, displays.displays.count > 1 else { return }
        for (z, w) in WindowList.onScreen().enumerated() where engine.windows[w.id] != nil && !state.isParked(w.id) && !isOffScreen(w.frame) {
            shown.record(w.id, frame: w.frame, z: z + 1, displays: displays.displays)
        }
    }

    /// After a display blink: parked windows macOS moved onto a display are parked again,
    /// once it has finished moving things (1 s).
    private func reparkShownLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isActive, self.restoreWork == nil else { return }
            var byDisplay: [String: [CGWindowID]] = [:]
            for (k, e) in self.state.hidden {
                guard !e.isAsleep, let id = UInt32(k), self.engine.windows[id] != nil, !self.moves.isParking(id),
                      let f = WindowList.frame(of: id), !self.isOffScreen(f) else { continue }
                byDisplay[e.scr, default: []].append(id)
            }
            for (uuid, ids) in byDisplay {
                guard let d = self.display(uuid) else { continue }
                let seq = self.ops.begin(displays: [], windows: ids)
                self.run(seq: seq, parks: ids, home: d, restores: []) { [weak self] in self?.save() }
            }
        }
    }

    // MARK: Window moves

    /// Parks and restores windows, one hop per app, all apps in parallel; `done` runs on main.
    ///
    /// - `focusOn`: focused as soon as its own app has restored it, not after every app is done.
    /// - `previous`: parked entries of the windows being restored, put back if a restore fails.
    /// - A hung app costs at most one timeout: after an AX call that times out, the rest of
    ///   that app's windows are skipped (parks are dropped from the state, restores stay parked).
    /// - `done` runs when every app is finished or after 1 s, whichever is first, so one slow
    ///   app can't hold up the HUD, the focus or the save. Late results are applied (and saved)
    ///   when they arrive.
    ///
    /// `seq` is the operation's number (`ops.begin`): results for a window that a newer
    /// operation has moved since are dropped, and the early focus happens only if no newer
    /// operation has started on `home`.
    private func run(seq: Int, parks: [CGWindowID], home: Display, restores: [(CGWindowID, CGRect)],
                     focusOn: CGWindowID? = nil, focusSince: Double = 0, previous: [CGWindowID: ParkedWindow] = [:],
                     done: @escaping () -> Void) {
        // Saved before anything moves: a crash mid-operation then still knows every parked
        // window (writes are coalesced and off the main thread, so this costs nothing extra).
        save()
        opsInFlight += 1
        var byApp: [pid_t: (parks: [(CGWindowID, CGSize)], restores: [(CGWindowID, CGRect)])] = [:]
        for id in parks { if let w = engine.windows[id] { byApp[w.pid, default: ([], [])].parks.append((id, w.frame.size)) } }
        for r in restores { if let w = engine.windows[r.0] { byApp[w.pid, default: ([], [])].restores.append(r) } }

        let group = DispatchGroup()
        let screens = displays.displays
        let results = ParkResults()
        let focusPID = focusOn.flatMap { engine.windows[$0]?.pid }
        let focusEarly: (@Sendable () -> Void)?
        if let id = focusOn {
            let uuid = home.uuid
            focusEarly = { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.earlyFocus(id, seq: seq, on: uuid, since: focusSince) } }
            }
        } else {
            focusEarly = nil
        }
        for (pid, work) in byApp {
            guard let app = engine.apps[pid] else {
                for (id, _) in work.parks { results.add(id, .notMoved) }    // app gone: nothing parked
                for (id, _) in work.restores { results.restoreDone(id) }
                continue
            }
            let isFocusApp = pid == focusPID
            let focusID = focusOn
            app.queue.async(group: group) { @Sendable in
                var hung = false
                var focusFailed = false
                // Restores first: they're what the user is waiting to see.
                for (id, frame) in work.restores {
                    defer { results.restoreDone(id) }
                    if hung { results.failedRestore(id); if id == focusID { focusFailed = true }; continue }
                    let t = PerformanceMonitor.now()
                    guard let win = app.element(for: id), let current = AX.frame(win) else {
                        hung = PerformanceMonitor.now() - t > Self.hungAfter
                        results.failedRestore(id)
                        if id == focusID { focusFailed = true }
                        continue
                    }
                    WindowMover.apply(frame, to: win, app: app.element, current: current)
                }
                // Not if its restore failed: it would focus a window nobody can see.
                if isFocusApp && !focusFailed { focusEarly?() }
                for (id, size) in work.parks {
                    // Not moved (missing element, full screen, hung app): not parked either.
                    guard !hung, let win = app.element(for: id) else { results.add(id, .notMoved); continue }
                    let t = PerformanceMonitor.now()
                    // macOS full-screen windows live in their own Space: leave them alone.
                    if AX.bool(win, "AXFullScreen") == true { results.add(id, .notMoved); continue }
                    let outcome = Self.park(win, id: id, size: size, home: home, displays: screens)
                    if case .notMoved = outcome, PerformanceMonitor.now() - t > Self.hungAfter { hung = true }
                    results.add(id, outcome)
                }
            }
        }

        for (id, _) in byApp.values.flatMap(\.parks) { moves.parkStarted(id) }
        for (id, frame) in byApp.values.flatMap(\.restores) { moves.restoreStarted(id, to: frame, seq: seq) }
        var finished = false
        let finish: @MainActor (_ final: Bool) -> Void = { [weak self] final in
            guard let self else { return }
            for (id, outcome) in results.takeAll() {
                let key = String(id)
                self.moves.parkFinished(id)
                // A newer operation moved this window since: its entry is that operation's.
                guard self.ops.isLatest(seq, for: id) else { continue }
                switch outcome {
                case let .at(spot): self.state.hidden[key]?.px = spot.x; self.state.hidden[key]?.py = spot.y
                case .movedUnread: break     // it did move: stays parked; the spot is learned from its next frame
                case .notMoved:
                    if self.state.hidden.removeValue(forKey: key) != nil {
                        Log.error(.workspaces, "#\(seq) couldn't park \(self.who(id)): stays on screen")
                    }
                }
            }
            // A restored window stays "on its way" until it's seen on screen (onUpdate, or the
            // live window list in `leaving`). This is only the safety net for one never seen.
            let restoredNow = results.takeDoneRestores()
            if !restoredNow.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + MovesInFlight.restoreSafetyNet) { [weak self] in
                    MainActor.assumeIsolated { for id in restoredNow { self?.moves.restoreExpired(id, seq: seq) } }
                }
            }
            for id in results.takeFailedRestores() {
                if id == focusOn { self.failedFocus.insert(seq) }
                Log.error(.workspaces, "#\(seq) couldn't restore \(self.who(id)) (app busy, hung or window gone)")
                self.moves.restoreExpired(id, seq: seq)                      // it didn't move: not on its way
                guard self.ops.isLatest(seq, for: id) else { continue }       // a newer operation decided since
                guard let e = previous[id] else { continue }
                if e.ws == self.state.activeWorkspace(e.scr) {
                    // Its workspace is the one showing: parked there, no switch would ever bring
                    // it back. Try once more shortly; if that fails too it's stranded, and
                    // picking it (⌘Tab, Dock) brings it back.
                    self.retryRestore(id, entry: e)
                } else {
                    self.state.hidden[String(id)] = e                          // still parked: keep it findable
                }
            }
            if final { self.opsInFlight -= 1; self.lastOpEnd = PerformanceMonitor.now() }
            if !finished { finished = true; done() }
            else if final {                                               // late results after the deadline
                self.save()
                self.failedFocus.remove(seq)                              // `done` already ran: nothing reads these
                self.earlyFocused.removeValue(forKey: seq)
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { finish(true) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deadline) {
            MainActor.assumeIsolated { if !finished { finish(false) } }
        }
    }

    /// An AX call that took longer than this failed by timing out: the app is hung.
    nonisolated private static let hungAfter = 0.2
    /// Longest a workspace operation waits before finishing without a slow app.
    private static let deadline = 1.0
    /// The window each operation focused early (by operation number), so its `done` doesn't
    /// focus it again.
    private var earlyFocused: [Int: CGWindowID] = [:]
    /// Operations whose window to focus couldn't be restored (it's off screen).
    private var failedFocus = Set<Int>()

    /// The end of an operation that brings `id` back and focuses it: not again if it was
    /// focused early, and not at all if its restore failed (then the top window that shows).
    private func finishFocus(_ id: CGWindowID, seq: Int, on display: Display, metric: String, since: Double) {
        let early = earlyFocused.removeValue(forKey: seq)
        if userClickedDuringOperation(since: since) { failedFocus.remove(seq); return }
        switch FinishFocus.step(window: id, focusedEarly: early, restoreFailed: failedFocus.remove(seq) != nil) {
        case .focus: focus?(id, metric, since)
        case .nothing: break
        case .topInstead: focusTopOrNothing(on: display, eventTime: since)
        }
    }
    private var ops = OperationSequence()

    /// Focuses an operation's top window as soon as it's back, unless a newer operation has
    /// started on that display since (it would focus a window the newer one just parked).
    private func earlyFocus(_ id: CGWindowID, seq: Int, on uuid: String, since: Double) {
        guard ops.isLatest(seq, on: uuid) else { return }
        earlyFocused[seq] = id
        focus?(id, "12 workspace: switch → focused", since)
    }

    /// Parks one window off a corner of `home`; returns where macOS actually put it.
    /// `size` comes from the engine's cache (no round trip). App queue only.
    nonisolated private static func park(_ win: AXUIElement, id: CGWindowID, size: CGSize, home: Display, displays: [Display]) -> ParkOutcome {
        var outcome = ParkOutcome.notMoved
        for spot in Parking.spots(for: size, screen: home.frame) {
            guard AX.setPoint(win, spot) else {
                // Refused, or a busy app answered too late (a timeout reads as a failure though
                // the move happened). Ask the window server where the window really is.
                if case .notMoved = outcome, let f = WindowList.frame(of: id),
                   !displays.contains(where: { FocusLogic.visibleFraction(f, on: $0.frame) >= FocusLogic.minVisibleFraction }) {
                    outcome = .at(f.origin)
                }
                break
            }
            // The move went through. If the app doesn't answer the read-back (Chrome often
            // doesn't, right after a move), the window is still parked: never forget it.
            guard let actual = AX.point(win) else {
                if case .notMoved = outcome { outcome = .movedUnread }
                break
            }
            outcome = .at(actual)
            if !Parking.overlapsOther(CGRect(origin: actual, size: size), home: home.id, displays: displays) { break }
        }
        return outcome
    }

    /// Parks and restores started but not finished (fast ⌥ N presses overlap them).
    private var moves = MovesInFlight()

    // MARK: Helpers

    private func entry(for frame: CGRect, ws: Int, display: Display, z: Int) -> ParkedWindow {
        let v = display.visibleFrame
        return ParkedWindow(ws: ws, scr: display.uuid, x: frame.minX - v.minX, y: frame.minY - v.minY,
                            w: frame.width, h: frame.height, z: z)
    }

    /// The window server's on-screen windows and frames, front to back (fetched once per
    /// operation and shared by every display it looks at).
    struct Live {
        let order: [UInt32]
        let frames: [UInt32: CGRect]
        init(_ list: [(id: UInt32, frame: CGRect)]) {
            order = list.map(\.id)
            frames = Dictionary(list.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// A window's frame right now: where a restore in flight is taking it, else where the window
    /// server has it, else Monarch's own (possibly lagging) copy.
    private func currentFrame(_ id: CGWindowID, _ live: Live) -> CGRect? {
        guard let w = engine.windows[id] else { return nil }
        return moves.restoreTarget(id) ?? live.frames[id] ?? w.frame
    }

    /// Seen on the display its restore was taking it to.
    private func arrived(_ frame: CGRect, at target: CGRect) -> Bool {
        let screens = displays.displays
        guard let d = Geometry.display(for: target, in: screens) else { return true }
        return Geometry.display(for: frame, in: screens)?.id == d.id
            && FocusLogic.visibleFraction(frame, on: d.frame) >= FocusLogic.minVisibleFraction
    }

    /// Windows on `display` for a workspace operation or the overview: those showing there and
    /// those still being restored there (see `WorkspaceSwitch.leaving`). Restores the window
    /// server already shows on screen are marked arrived.
    /// `includeIgnored`: windows of "ignore" apps count too (they're never parked, so a switch
    /// leaves them out; the overview still lists them).
    private func leaving(_ display: Display, _ live: Live, includeIgnored: Bool = false) -> [CGWindowID] {
        for (id, target) in moves.restoring {
            if let f = live.frames[id], arrived(f, at: target) { moves.restoreArrived(id) }
        }
        let screens = displays.displays
        let all = WorkspaceSwitch.leaving(visible: visibleWindows(on: display, live: live), restoring: moves.restoring,
                                          isParked: { self.state.isParked($0) },
                                          displayOf: { Geometry.display(for: $0, in: screens)?.id }, display: display.id)
        guard !includeIgnored else { return all }
        // Pinned on every workspace: never parked, so never "leaving".
        let pinnedEverywhere = state.globallyPinned
        let skip = ignoredPIDs()
        guard !skip.isEmpty || !pinnedEverywhere.isEmpty else { return all }
        return all.filter { id in !pinnedEverywhere.contains(id) && (engine.windows[id].map { !skip.contains($0.pid) } ?? true) }
    }

    /// Every window on `display` right now, top-most first, including windows still on their
    /// way back from a switch that just happened (the overview shows them where they're going).
    func shownWindows(on display: Display, live: Live) -> [CGWindowID] { leaving(display, live, includeIgnored: true) }

    // MARK: App rules

    private func bundleID(of pid: pid_t) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }

    /// Processes of apps Monarch must not move ("ignore" rules). Empty (and free) without such rules.
    private func ignoredPIDs() -> Set<pid_t> {
        let bundles = AppRules.ignoredBundles(rules)
        guard !bundles.isEmpty else { return [] }
        return Set(engine.apps.keys.filter { pid in bundleID(of: pid).map { bundles.contains($0.lowercased()) } ?? false })
    }

    func isIgnored(pid: pid_t) -> Bool {
        guard !rules.isEmpty, let b = bundleID(of: pid) else { return false }
        return AppRules.ignoredBundles(rules).contains(b.lowercased())
    }

    func isIgnored(_ id: CGWindowID) -> Bool { engine.windows[id].map { isIgnored(pid: $0.pid) } ?? false }

    /// A new window appeared: the scratchpad app's first window becomes the scratchpad window;
    /// an app rule sends it to its display and workspace without switching the view.
    private func windowAdded(_ w: ManagedWindow) {
        guard isActive, engine.settlingFor == 0, !ruled.contains(w.id), !state.isParked(w.id) else { return }
        guard let bid = bundleID(of: w.pid) else { return }
        if let l = scratchLaunch, PerformanceMonitor.now() < l.until, l.bundleID.lowercased() == bid.lowercased() {
            scratchLaunch = nil
            state.scratchpad = w.id
            save()
        }
        guard let rule = AppRules.match(rules, bundleID: bid), !rule.isIgnore else { return }
        ruled.insert(w.id)
        // Apps place a window themselves just after creating it: look again once that's done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.applyRule(rule, to: w.id) }
    }

    private func applyRule(_ rule: AppRule, to id: CGWindowID) {
        guard isActive, let w = engine.windows[id], !state.isParked(id), !w.isMinimized, !moves.isParking(id) else { return }
        let frame = CurrentFrame.best(restoreTarget: moves.restoreTarget(id), live: WindowList.frame(of: id), cached: w.frame)
        guard !isOffScreen(frame) else { return }
        let from = Geometry.display(for: frame, in: displays.displays)
        guard let p = AppRules.placement(for: rule, windowDisplay: from, displays: displays.displays,
                                         active: { self.state.activeWorkspace($0) }) else { return }
        Log.info(.workspaces, "app rule \(rule.app): \(who(id)) → workspace \(p.workspace) on \(p.display.name)")
        let wasFocused = engine.focusedID == id
        place(id, on: p.display, workspace: p.workspace) { [weak self] in
            // It left the screen it was opened on: focus what's there now.
            guard let self, wasFocused, let from, p.workspace != self.state.activeWorkspace(p.display.uuid) || from.uuid != p.display.uuid
            else { return }
            self.focusTopOrNothing(on: from, eventTime: PerformanceMonitor.now())
        }
    }

    /// Windows showing on `display`, top-most first, from the window server's live frames.
    func visibleWindows(on display: Display, live: Live? = nil) -> [CGWindowID] {
        let live = live ?? Live(WindowList.onScreen())
        let screens = displays.displays
        return live.order.filter { id in
            guard let w = engine.windows[id], !w.isMinimized, !w.isFullScreen, !engine.hiddenPIDs.contains(w.pid), !state.isParked(id)
            else { return false }
            let f = live.frames[id] ?? w.frame
            return Geometry.display(for: f, in: screens)?.id == display.id
                && FocusLogic.visibleFraction(f, on: display.frame) >= FocusLogic.minVisibleFraction
        }
    }

    /// After a switch or send: focus the top window left on that display. If there is none and
    /// focus is still on a now-parked window, move focus to the top window elsewhere so keys
    /// don't go to something hidden.
    private func focusTopOrNothing(on display: Display, eventTime: Double, force: Bool = false) {
        if !force, userClickedDuringOperation(since: eventTime) { return }
        let live = Live(WindowList.onScreen())                 // after the moves: fetch fresh, once
        if let top = visibleWindows(on: display, live: live).first { focus?(top, "12 workspace: switch → focused", eventTime); return }
        guard let f = engine.focusedID, state.isParked(f) else { return }
        for d in displays.displays where d.id != display.id {
            if let top = visibleWindows(on: d, live: live).first { focus?(top, "12 workspace: switch → focused", eventTime); return }
        }
    }

    /// True if the mouse was just clicked (within 0.6 s) on a visible window of the same app as
    /// `id`: the click brought the app forward, so focus is about to move to that window.
    private func clickedVisibleWindow(ofAppOf id: CGWindowID) -> Bool {
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < 0.6,
              let pid = engine.windows[id]?.pid,
              let under = WindowList.topWindow(at: AutoFocusManager.cursor()), under != id,
              engine.windows[under]?.pid == pid else { return false }
        return !state.isParked(under)
    }

    /// "1234 (Safari)" for logs: window id and app name, never the title.
    private func who(_ id: CGWindowID) -> String {
        "\(id) (\(engine.windows[id].flatMap { engine.apps[$0.pid]?.name } ?? "?"))"
    }

    private func display(_ uuid: String) -> Display? { displays.displays.first { $0.uuid == uuid } }

    private static func signature(_ list: [Display]) -> Set<String> {
        Set(list.map { "\($0.uuid)@\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width)),\(Int($0.frame.height))" })
    }

    // MARK: Full screen

    /// In macOS full screen, owned by a workspace that isn't the one showing on its display.
    func isFullScreenElsewhere(_ id: CGWindowID) -> Bool {
        guard let fs = state.fullScreenOwner(id) else { return false }
        return fs.ws != state.activeWorkspace(fs.scr)
    }

    /// A window entered or left macOS full screen. Entering: it stays with the workspace showing
    /// on its display (it was showing there). Leaving: if that workspace isn't the one showing
    /// now, it goes back to it (parked there) once the exit animation is over.
    private func noteFullScreen(_ w: ManagedWindow) {
        guard isActive else { return }
        if w.isFullScreen {
            guard state.fullScreenOwner(w.id) == nil, let d = Geometry.display(for: w.frame, in: displays.displays) else { return }
            let ws = state.parked(w.id)?.ws ?? state.activeWorkspace(d.uuid)
            state.hidden.removeValue(forKey: String(w.id))
            state.noteFullScreen(w.id, scr: d.uuid, ws: ws)
            Log.info(.workspaces, "\(who(w.id)) went full screen on \(d.name): stays on workspace \(ws)")
            save()
        } else if let fs = state.forgetFullScreen(w.id) {
            save()
            guard fs.ws != state.activeWorkspace(fs.scr), let d = display(fs.scr) else { return }
            Log.info(.workspaces, "\(who(w.id)) left full screen: back to workspace \(fs.ws)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, let now = self.engine.windows[w.id], !now.isFullScreen, !self.state.isParked(w.id) else { return }
                self.place(w.id, on: d, workspace: fs.ws)
            }
        }
    }

    /// Back to the desktop from a full-screen Space when no window there can be focused:
    /// activating Finder (which owns the desktop) makes macOS change Space.
    private func showDesktop() {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        NSApp.yieldActivation(to: finder)
        finder.activate()
    }

    /// Almost entirely off every display (where parking puts windows).
    private func isOffScreen(_ frame: CGRect) -> Bool {
        !displays.displays.contains { FocusLogic.visibleFraction(frame, on: $0.frame) >= FocusLogic.minVisibleFraction }
    }

    private func mouseDisplay() -> Display? {
        let p = AutoFocusManager.cursor()
        return displays.displays.first { $0.frame.contains(p) } ?? displays.displays.first
    }

    nonisolated private static func existingWindowIDs() -> Set<UInt32> { WindowList.existingIDs() }
}

/// Background, coalescing writer for workspaces.json.
private final class StateWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "monarch.workspaces.save", qos: .utility)
    private let lock = NSLock()
    private var pending: Data?

    func write(_ data: Data, to url: URL) {
        lock.lock()
        let scheduled = pending != nil
        pending = data
        lock.unlock()
        guard !scheduled else { return }                       // a write is already queued: it takes the newest
        queue.async { [self] in
            lock.lock(); let d = pending; pending = nil; lock.unlock()
            guard let d else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url, options: .atomic)
        }
    }

    /// Blocks until queued writes are on disk.
    func flush() { queue.sync {} }
}

/// What parking one window did.
enum ParkOutcome: Sendable {
    /// Moved, and macOS reports it here.
    case at(CGPoint)
    /// Moved, but the app didn't answer where it ended up.
    case movedUnread
    /// Not moved (refused, missing, full screen, hung app).
    case notMoved
}

/// Collects park results from several app queues.
private final class ParkResults: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(CGWindowID, ParkOutcome)] = []
    private var failed: [CGWindowID] = []
    private var restored: [CGWindowID] = []
    /// A restore was attempted (moved or failed): it's no longer in flight.
    func restoreDone(_ id: CGWindowID) { lock.lock(); restored.append(id); lock.unlock() }
    func takeDoneRestores() -> [CGWindowID] { lock.lock(); defer { restored.removeAll(); lock.unlock() }; return restored }
    func add(_ id: CGWindowID, _ o: ParkOutcome) { lock.lock(); items.append((id, o)); lock.unlock() }
    func failedRestore(_ id: CGWindowID) { lock.lock(); failed.append(id); lock.unlock() }
    /// Results so far, each handed out once (the deadline and the final pass both read them).
    func takeAll() -> [(CGWindowID, ParkOutcome)] { lock.lock(); defer { items.removeAll(); lock.unlock() }; return items }
    func takeFailedRestores() -> [CGWindowID] { lock.lock(); defer { failed.removeAll(); lock.unlock() }; return failed }
}
