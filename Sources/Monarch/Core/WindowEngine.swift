import AppKit
import MonarchCore
import MonarchKit

/// The central state engine: which apps are running, which windows they have, which one is
/// focused. Fed only by notifications (NSWorkspace + AXObserver) — it never scans on a timer.
/// Features read from here instead of enumerating windows themselves.
@MainActor
final class WindowEngine {
    private(set) var apps: [pid_t: TrackedApp] = [:]
    private(set) var windows: [CGWindowID: ManagedWindow] = [:]
    private(set) var focusedWindow = FocusedWindows()
    private(set) var isRunning = false
    /// The frontmost app, and apps that are hidden (⌘H): both from NSWorkspace notifications.
    private(set) var frontmostPID: pid_t = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    private(set) var hiddenPIDs = Set<pid_t>()

    /// The focused window across all apps, as far as notifications have told us — or, for half
    /// a second after Monarch focuses a window itself, that window (the notifications take a few
    /// round trips; a second quick ⌘Tab must already see the first one's pick).
    var focusedID: CGWindowID? { pendingFocusID ?? focusedWindow[frontmostPID] }
    /// The focused window as macOS last reported it (not a pick Monarch is still making).
    var confirmedFocusedID: CGWindowID? { focusedWindow[frontmostPID] }
    /// When the window list is complete after starting (see `start`).
    private(set) var settledAt: Double = 0
    /// Seconds until the window list is complete (0 once it is).
    var settlingFor: Double { max(0, settledAt - PerformanceMonitor.now()) }
    /// When an app was last hidden (⌘H) or quit: macOS then hands focus to the next app.
    private(set) var lastAppGoneAt: Double = -.infinity
    private var pendingFocus: (id: CGWindowID, until: Double)?

    /// The window Monarch is focusing, until macOS confirms it (at most 1.5 s for ⌘Tab and
    /// reveals: revealing a parked window waits for its workspace switch).
    var pendingFocusID: CGWindowID? {
        guard let p = pendingFocus, PerformanceMonitor.now() < p.until else { return nil }
        return p.id
    }

    /// Monarch just focused `id`: treat it as focused until macOS confirms, or `seconds`.
    /// Nothing to wait for if it's already the focused window (no confirmation would come,
    /// and other focus changes would be ignored meanwhile).
    func noteFocusing(_ id: CGWindowID, for seconds: Double = 1.5) {
        if pendingFocusID == nil, focusedWindow[frontmostPID] == id { return }
        pendingFocus = (id, PerformanceMonitor.now() + seconds)
    }

    /// The full-screen window whose Space is showing on `display` right now, if any.
    func fullScreenShowing(on display: Display, onScreen: [(id: UInt32, frame: CGRect)]? = nil) -> CGWindowID? {
        guard hasFullScreen else { return nil }                    // no window server call when none is
        return (onScreen ?? WindowList.onScreen()).first { e in
            windows[e.id]?.isFullScreen == true && display.frame.contains(CGPoint(x: e.frame.midX, y: e.frame.midY))
        }?.id
    }

    /// Tracked windows in macOS full screen, kept with `windows` (no scan of every window).
    private var fullScreenIDs = Set<CGWindowID>()
    var hasFullScreen: Bool { !fullScreenIDs.isEmpty }
    private func store(_ w: ManagedWindow) {
        windows[w.id] = w
        if w.isFullScreen { fullScreenIDs.insert(w.id) } else { fullScreenIDs.remove(w.id) }
    }
    private func forget(_ id: CGWindowID) {
        windows.removeValue(forKey: id)
        fullScreenIDs.remove(id)
    }

    /// Focusing `id` needs macOS to change Space: it's a full-screen window while its Space
    /// isn't showing, or a desktop window (parked windows included: the nearest display is
    /// their home) while a full-screen Space shows on its display. Focusing a window by id
    /// doesn't change Space; activating its app does (see `WindowFocuser`).
    func needsSpaceSwitch(to id: CGWindowID, displays: [Display]) -> Bool {
        // Every focus (hover included) asks: without a full-screen window, no window server calls.
        guard hasFullScreen, let w = windows[id], !w.isMinimized, !hiddenPIDs.contains(w.pid), !WindowList.isOnScreen(id) else { return false }
        if w.isFullScreen { return true }
        let onScreen = WindowList.onScreen()
        guard let d = Geometry.display(for: w.frame, in: displays) else { return false }
        return fullScreenShowing(on: d, onScreen: onScreen) != nil
    }

    /// Listeners: the globally focused window changed (app switch, click, ⌘Tab, anything),
    /// a window closed, a window's frame/title/minimized state changed.
    private var focusListeners: [(CGWindowID) -> Void] = []
    private var removeListeners: [(CGWindowID) -> Void] = []
    private var updateListeners: [(ManagedWindow) -> Void] = []
    /// True while the focus listeners hear of an app coming forward: the window is the one that
    /// app had focused before, and its real one may follow.
    private(set) var isReportingActivation = false
    func onFocus(_ f: @escaping (CGWindowID) -> Void) { focusListeners.append(f) }
    func onRemove(_ f: @escaping (CGWindowID) -> Void) { removeListeners.append(f) }
    func onUpdate(_ f: @escaping (ManagedWindow) -> Void) { updateListeners.append(f) }
    /// Apps seen launching after start (pid -> when), until their first discovery.
    private var launchedAt: [pid_t: Double] = [:]
    private var addListeners: [(ManagedWindow) -> Void] = []
    /// A genuinely new window, for app rules (which apply to new windows only). Two signals:
    /// the app reported it first through a "window created" notification that arrived after
    /// the window wasn't known (`isNew` on the upsert; a late first read of a window that
    /// existed at discovery never counts), or it is in the first discovery of an app Monarch
    /// saw launch less than 30 s ago. Never fired for windows found when tracking began.
    func onAdd(_ f: @escaping (ManagedWindow) -> Void) { addListeners.append(f) }
    /// An app was shown again after ⌘H (its windows come back where they were).
    private var unhideListeners: [(pid_t) -> Void] = []
    func onUnhide(_ f: @escaping (pid_t) -> Void) { unhideListeners.append(f) }
    /// Only frame / minimized changes (and new windows), not title-only ones: for work nobody
    /// sees until later (a closed overview's cards), which a ticking terminal title would
    /// otherwise trigger every second.
    private var layoutListeners: [(ManagedWindow) -> Void] = []
    func onLayoutChange(_ f: @escaping (ManagedWindow) -> Void) { layoutListeners.append(f) }
    private var tokens: [NSObjectProtocol] = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// Bumped by every start / stop: events queued by apps from an earlier run (before an
    /// Accessibility revoke, say) carry the old value and are dropped.
    private var epoch = 0

    func start() {
        guard !isRunning else { return }
        isRunning = true
        resetState()
        let nc = NSWorkspace.shared.notificationCenter
        tokens.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier, regular = app.activationPolicy == .regular, name = app.localizedName ?? "?"
            MainActor.assumeIsolated {
                if regular {
                    if self.apps[pid] == nil { self.launchedAt[pid] = PerformanceMonitor.now() }
                    self.track(pid: pid, name: name)
                }
            }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self.lastAppGoneAt = PerformanceMonitor.now(); self.untrack(pid: pid) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier, regular = app.activationPolicy == .regular, name = app.localizedName ?? "?"
            MainActor.assumeIsolated {
                self.frontmostPID = pid
                // A menu-bar app that became a regular app after launch (Docker Desktop opening its
                // dashboard from the tray) wasn't tracked at launch: track it now.
                if regular, self.apps[pid] == nil, pid != self.ownPID { self.track(pid: pid, name: name) }
                self.apps[pid]?.ensureSubscribed()        // it refused at launch: try again now it's in use
                if let id = self.focusedWindow[pid] {
                    self.isReportingActivation = true
                    self.focusListeners.forEach { $0(id) }
                    self.isReportingActivation = false
                }
            }
        })
        for (name, hidden) in [(NSWorkspace.didHideApplicationNotification, true), (NSWorkspace.didUnhideApplicationNotification, false)] {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                MainActor.assumeIsolated {
                    if hidden { self.hiddenPIDs.insert(pid); self.lastAppGoneAt = PerformanceMonitor.now() }
                    else if self.hiddenPIDs.remove(pid) != nil { self.unhideListeners.forEach { $0(pid) } }
                }
            })
        }
        // Frontmost app first (it's the one shortcuts act on); the rest a moment later instead
        // of every app being queried at once at launch.
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        for app in running where app.isHidden { hiddenPIDs.insert(app.processIdentifier) }
        if let front = running.first(where: { $0.processIdentifier == frontmostPID }) {
            track(pid: front.processIdentifier, name: front.localizedName ?? "?")
        }
        let rest = running.filter { $0.processIdentifier != frontmostPID }
        for app in rest { track(pid: app.processIdentifier, name: app.localizedName ?? "?", startNow: false) }
        // Until every app has been asked for its windows (staggered below) and has had time to
        // answer, the window list is incomplete: workspace operations wait for it.
        settledAt = Discovery.settledAt(start: PerformanceMonitor.now(), otherApps: rest.count)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isRunning else { return }
            for (i, app) in rest.enumerated() {
                let pid = app.processIdentifier
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.02) { [weak self] in
                    guard let self, pid != self.ownPID, let a = self.apps[pid] else { return }
                    a.start()
                }
            }
        }
    }

    /// The tracked app for `pid`, creating it on demand (e.g. an accessory app with a window).
    func app(for pid: pid_t, name: String = "?") -> TrackedApp {
        if let a = apps[pid] { return a }
        return track(pid: pid, name: name)
    }

    @discardableResult
    private func track(pid: pid_t, name: String, startNow: Bool = true) -> TrackedApp {
        if let a = apps[pid] { return a }
        let runEpoch = epoch
        let app = TrackedApp(pid: pid, name: name) { event in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.epoch == runEpoch else { return }      // from a previous run
                self.apply(event)
            } }
        }
        apps[pid] = app
        if startNow, pid != ownPID, isRunning { app.start() }
        if pid != ownPID { queueIcon(pid) }
        return app
    }

    // Icons are rendered on main. At launch every app is tracked at once, so render them one
    // at a time (one every 40 ms, starting 1 s later) instead of in one burst.
    private var iconBacklog: [pid_t] = []
    private var iconDrainScheduled = false

    private func queueIcon(_ pid: pid_t) {
        iconBacklog.append(pid)
        guard !iconDrainScheduled else { return }
        iconDrainScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.drainIcon() }
    }

    private func drainIcon() {
        while let pid = iconBacklog.first {
            iconBacklog.removeFirst()
            guard apps[pid] != nil else { continue }               // quit meanwhile
            AppIcons.prewarm(pid)
            break
        }
        guard !iconBacklog.isEmpty else { iconDrainScheduled = false; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in self?.drainIcon() }
    }

    private func untrack(pid: pid_t) {
        guard let app = apps.removeValue(forKey: pid) else { return }
        app.invalidate()
        AppIcons.forget(pid)
        // The app quit: its windows are gone. Tell listeners, so parked entries, focus
        // history and snap state of those windows are dropped too.
        launchedAt.removeValue(forKey: pid)
        let gone = windows.values.filter { $0.pid == pid }.map(\.id)
        for id in gone { forget(id) }
        focusedWindow.appQuit(pid)
        hiddenPIDs.remove(pid)
        for id in gone { removeListeners.forEach { $0(id) } }
    }

    private func apply(_ event: WindowEvent) {
        switch event {
        case let .discovered(pid, list):
            guard apps[pid] != nil else { return }        // app quit meanwhile
            // An app launched while Monarch runs may report its first window only here (created
            // before the subscription): those count as new. Apps already running don't.
            let isNew = AppLaunchWindows.discoveredAreNew(launchedAt: launchedAt.removeValue(forKey: pid), now: PerformanceMonitor.now())
            let fresh = list.filter { windows[$0.id] == nil }
            for w in list { store(w) }
            if isNew { for w in fresh { addListeners.forEach { $0(w) } } }
        case let .upsert(w, isNew):
            guard apps[w.pid] != nil else { return }
            let old = windows[w.id]
            guard old != w else { return }                                   // unchanged: nothing to tell
            store(w)
            updateListeners.forEach { $0(w) }
            if old == nil && isNew { addListeners.forEach { $0(w) } }
            if old?.frame != w.frame || old?.isMinimized != w.isMinimized || old?.isFullScreen != w.isFullScreen { layoutListeners.forEach { $0(w) } }
        case let .removed(pid, id):
            forget(id)
            // A closed window is no longer its app's focused window (it may have been the last one).
            focusedWindow.windowClosed(id, of: pid)
            if pendingFocus?.id == id { pendingFocus = nil }
            removeListeners.forEach { $0(id) }
        case let .focused(pid, id):
            guard apps[pid] != nil else { return }
            focusedWindow.set(pid, id)
            if let p = pendingFocus, p.id == id { pendingFocus = nil }      // confirmed
            if pid == frontmostPID, let id { focusListeners.forEach { $0(id) } }
        }
    }

    func stop() {
        for t in tokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        tokens.removeAll()
        isRunning = false
        resetState()
    }

    /// Re-reads every window's frame (see `TrackedApp.refreshFrames`) and logs how many were
    /// out of date. Frames that change meanwhile for other reasons (Monarch's own moves) count too.
    func refreshFrames(reason: String) {
        let before = windows.mapValues(\.frame)
        for (pid, app) in apps where pid != ownPID { app.refreshFrames() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            let changed = before.filter { id, f in self.windows[id].map { $0.frame != f } ?? false }
            let names = changed.keys.prefix(6).map { id in
                "\(id) (\(self.windows[id].flatMap { self.apps[$0.pid]?.name } ?? "?"))"
            }
            Log.info(.displays, "window positions re-read (\(reason)): \(changed.count) changed" +
                     (names.isEmpty ? "" : ": " + names.joined(separator: ", ")))
        }
    }

    /// Drops windows the window server no longer has (a "closed" notification that never
    /// came, e.g. the subscription failed), so ⌘Tab and the overview don't list ghosts.
    func pruneDeadWindows() {
        let alive = WindowList.existingIDs()
        guard !alive.isEmpty else { return }
        let dead = windows.keys.filter { !alive.contains($0) }
        for id in dead {
            if let pid = windows[id]?.pid {
                focusedWindow.windowClosed(id, of: pid)
                apps[pid]?.forget(id)                      // its app mustn't keep announcing state for it
            }
            forget(id)
            removeListeners.forEach { $0(id) }
        }
    }

    /// Everything learned from a run: a fresh start relearns it all from the apps.
    private func resetState() {
        epoch &+= 1
        for app in apps.values { app.invalidate() }           // no notification may outlive its app
        apps.removeAll()
        windows.removeAll()
        fullScreenIDs.removeAll()
        launchedAt.removeAll()
        focusedWindow.removeAll()
        pendingFocus = nil
        hiddenPIDs.removeAll()
        frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        iconBacklog.removeAll()
    }
}
