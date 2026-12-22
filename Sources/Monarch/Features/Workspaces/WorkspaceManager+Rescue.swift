import AppKit
import MonarchCore
import MonarchKit

// Showing a picked window, and bringing stranded or parked windows back.
extension WorkspaceManager {
    /// `via`: what picked it, for the log. What to do is decided by `RevealPlan`.
    func reveal(_ id: CGWindowID, eventTime: Double = PerformanceMonitor.now(), via: String = "?") {
        let via = via + ": " + who(id)
        let entry = state.parked(id)
        let parking = moves.isParking(id)
        let plan = RevealPlan.decide(
            entry: entry, fullScreen: state.fullScreenOwner(id), parking: parking, hasAnyDisplay: !displays.displays.isEmpty,
            active: { self.state.activeWorkspace($0) }, hasDisplay: { self.display($0) != nil },
            stranded: { self.isStranded(id) },
            onScreenNow: { (WindowList.frame(of: id) ?? self.engine.windows[id]?.frame).map { !self.isOffScreen($0) } ?? false })
        switch plan {
        case .bringScratchpad:
            if let d = mouseDisplay() { bringScratchpad(id, on: d, eventTime: eventTime) }
        case let .switchFullScreen(ws):
            if let fs = state.fullScreenOwner(id), let d = display(fs.scr) {
                switchTo(ws, on: d, focusID: id, eventTime: eventTime, via: via + " (full screen)")
            }
        case .rescue:
            rescue(id, eventTime: eventTime)
        case .focus:
            focus?(id, Metric.revealFocused, eventTime)
        case let .wakeAndSwitch(ws):
            wakeUp(id)
            if let e = entry, let d = display(e.scr) { switchTo(ws, on: d, focusID: id, eventTime: eventTime, via: via) }
        case .wakeAndForget, .forget:
            if plan == .wakeAndForget { wakeUp(id) }
            state.hidden.removeValue(forKey: id)
            save()
            focus?(id, Metric.revealFocused, eventTime)
        case .restoreInPlace:
            // Its workspace is already showing (a restore that failed, an entry left behind):
            // switching would do nothing and focus a window nobody can see. Bring it back.
            guard let e = entry, let d = display(e.scr) else { return }
            restoreParked(id, e, on: d, previous: [id: e], eventTime: eventTime)
        case let .switchWorkspace(ws):
            if let e = entry, let d = display(e.scr) { switchTo(ws, on: d, focusID: id, eventTime: eventTime, via: via) }
        case .restoreOnFirstDisplay:
            // Its display is gone: bring it here.
            guard let e = entry, let d = displays.displays.first else { return }
            restoreParked(id, e, on: d, previous: [:], eventTime: eventTime)
        case .nothing:
            break
        }
    }

    /// Brings a parked window back onto `d` (its entry goes) and focuses it.
    func restoreParked(_ id: CGWindowID, _ e: ParkedWindow, on d: Display, previous: [CGWindowID: ParkedWindow], eventTime: Double) {
        state.hidden.removeValue(forKey: id)
        let seq = ops.begin(displays: [d.uuid], windows: [id])
        run(seq: seq, parks: [], home: d, restores: [(id, Parking.restoreFrame(e.relativeFrame, on: d))], previous: previous) { [weak self] in
            self?.save()
            self?.focus?(id, Metric.revealFocused, eventTime)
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
        let moving = moves.isParking(id) || moves.restoreTarget(id) != nil
        // Runs on every focus change: the window server is asked only for a window whose cached
        // frame is off screen (the cache can still hold a parked spot). One that shows there
        // isn't stranded.
        guard !state.isParked(id), !moving, !w.isMinimized, isOffScreen(w.frame) else { return false }
        return WorkspaceSwitch.isStranded(parked: false, moving: false, minimized: false,
                                          frame: WindowList.frame(of: id) ?? w.frame, displays: displays.displays)
    }

    /// Brings a stranded window onto the current workspace of the display under the mouse
    /// (near its top-left, at its own size) and focuses it.
    func rescue(_ id: CGWindowID, eventTime: Double) {
        Log.notice(.workspaces, "picked \(who(id)), stranded off screen with no workspace: brought back")
        guard let w = engine.windows[id], let d = mouseDisplay() else { return }
        let frame = Parking.rescueFrame(size: w.frame.size, on: d)
        lastSwitch = PerformanceMonitor.now()
        let seq = ops.begin(displays: [d.uuid], windows: [id])
        run(seq: seq, parks: [], home: d, restores: [(id, frame)], focusOn: id, focusSince: eventTime) { [weak self] in
            guard let self else { return }
            self.save()
            self.finishFocus(id, seq: seq, on: d, metric: Metric.revealFocused, since: eventTime)
        }
    }

    /// A restore onto the showing workspace failed (a busy app): one more try after a second.
    func retryRestore(_ id: CGWindowID, entry e: ParkedWindow) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isStranded(id), let d = self.display(e.scr) ?? self.displays.displays.first else { return }
            let frame = Parking.restoreFrame(e.relativeFrame, on: d)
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
            restores.append((w.id, Parking.rescueFrame(size: f.size, on: d)))
        }
        // Entries on displays that aren't connected (unplugged while Monarch wasn't running):
        // nothing can switch to them. Back onto the display under the mouse.
        var previous: [CGWindowID: ParkedWindow] = [:]
        let orphaned = state.takeOnMissingDisplays(connected: Set(list.map(\.uuid)))
        for (id, e) in orphaned where !e.isAsleep && engine.windows[id] != nil {
            guard let d = mouseDisplay() ?? list.first else { continue }
            previous[id] = e
            restores.append((id, Parking.restoreFrame(e.relativeFrame, on: d)))
        }
        // Asleep entries whose window is awake now (unminimized while Monarch wasn't running):
        // on their workspace if it shows; otherwise parked properly (it's on screen).
        var awakeParks: [String: [CGWindowID]] = [:]
        for (id, e) in state.hidden where e.isAsleep {
            guard let w = engine.windows[id], !isAsleep(w) else { continue }
            if e.ws == state.activeWorkspace(e.scr) { state.hidden.removeValue(forKey: id) }
            else { state.hidden[id]?.asleep = nil; awakeParks[e.scr, default: []].append(id) }
        }
        for (uuid, ids) in awakeParks {
            guard let d = display(uuid) else { continue }
            run(seq: ops.begin(displays: [], windows: ids), parks: ids, home: d, restores: []) { [weak self] in self?.save() }
        }
        // Entries on the workspace that is showing (a restore cut off by a quit or restart):
        // parked where nobody can switch to them. Back to their own place. (Asleep ones are
        // just forgotten: they were never moved.)
        for (id, e) in state.hidden where e.isAsleep && e.ws == state.activeWorkspace(e.scr) { state.hidden.removeValue(forKey: id) }
        let stuck = state.takeOnShowingWorkspace { [self] id in
            engine.windows[id] != nil && !moves.isParking(id) && state.parked(id).flatMap { display($0.scr) } != nil
        }
        for (id, e) in stuck {
            guard let d = display(e.scr) else { continue }
            previous[id] = e
            restores.append((id, Parking.restoreFrame(e.relativeFrame, on: d)))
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
        for (id, e) in state.hidden where !e.isAsleep {            // asleep ones were never moved
            guard let d = display(e.scr) ?? list.first else { continue }
            previous[id] = e
            restores.append((id, Parking.restoreFrame(e.relativeFrame, on: d)))
        }
        // Also rescue windows left off screen without a parked entry (a lost park, a crash):
        // ⌃⌥⇧ 0 means "every window back", whatever the saved state says.
        let parkedIDs = Set(previous.keys)
        for w in engine.windows.values where !parkedIDs.contains(w.id) && isStranded(w.id) {      // skips windows being moved
            guard let d = Geometry.display(for: w.frame, in: list) ?? list.first else { continue }
            restores.append((w.id, Parking.rescueFrame(size: w.frame.size, on: d)))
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
}
