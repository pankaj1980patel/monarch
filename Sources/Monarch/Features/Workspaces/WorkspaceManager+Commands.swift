import AppKit
import MonarchCore
import MonarchKit

// The commands: switch, send, gather, arrange, place.
extension WorkspaceManager {
    /// `via`: what ran it, for the log ("key" or "monarch command"), with the action's name.
    func perform(_ action: Action, eventTime: Double, via: String = "key") {
        let how = via + " " + action.rawValue
        // Not running: a park now would stay parked (bringing windows back only runs while active).
        guard isActive else { return }
        // Just started: wait until every app's windows are known (a switch now would leave the
        // windows of apps not found yet on screen, on the new workspace).
        if engine.settlingFor > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + engine.settlingFor) { [weak self] in self?.perform(action, eventTime: eventTime, via: via) }
            return
        }
        if let n = action.switchWorkspace, let d = mouseDisplay() { switchTo(n, on: d, eventTime: eventTime, via: how) }
        else if let n = action.moveWorkspace { moveFocused(to: n, follow: followOnSend, eventTime: eventTime, via: how) }
        else if let n = action.moveFollowWorkspace { moveFocused(to: n, follow: true, eventTime: eventTime, via: how) }
        else if action == .workspaceBackAndForth, let d = mouseDisplay() { backAndForth(on: d, eventTime: eventTime, via: how) }
        else if action == .workspaceNext { step(1, eventTime: eventTime, via: how) }
        else if action == .workspacePrevious { step(-1, eventTime: eventTime, via: how) }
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
            if let focusID { focus?(focusID, Metric.revealFocused, eventTime) }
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
            state.hidden[id] = entry(for: f, ws: cur, display: display, z: z + 1)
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
            state.hidden[id] = e
        }
        var restores: [(CGWindowID, CGRect)] = []
        var previous: [CGWindowID: ParkedWindow] = [:]
        for (id, e) in state.incoming(n, on: uuid) {
            state.hidden.removeValue(forKey: id)
            if e.isAsleep { continue }                           // never moved: nothing to bring back
            previous[id] = e
            // Fitted: the display may have changed size since it was parked.
            restores.append((id, Parking.restoreFrame(e.relativeFrame, on: display)))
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
            guard self.ops.isLatest(seq, on: uuid) else { return }
            if let top { self.finishFocus(top, seq: seq, on: display, metric: Metric.switchFocused, since: eventTime) }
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
        state.hidden[id] = entry(for: frame, ws: n, display: d, z: 1)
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
            self.focusTopIfLatest(seq, on: d, eventTime: eventTime)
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
            state.hidden[id] = entry(for: f, ws: n, display: display, z: z + 1)
        }
        let seq = ops.begin(displays: [display.uuid], windows: ids)
        Log.info(.workspaces, "#\(seq) send all \(ids.count) window(s) on \(display.name) from \(cur) to \(n)")
        run(seq: seq, parks: ids, home: display, restores: []) { [weak self] in
            guard let self else { return }
            self.save()
            self.focusTopIfLatest(seq, on: display, eventTime: eventTime)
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
                located.append((w.id, .parked(e), AppGather.stackKey(parked: e)))
            } else if let f = currentFrame(w.id, live), !isOffScreen(f), let d = Geometry.display(for: f, in: list) {
                located.append((w.id, .shown(on: d, frame: f), AppGather.stackKey(shownRank: rank[w.id])))
            }
        }
        let plan = AppGather.plan(windows: AppGather.ordered(located), focused: fid,
                                  target: target, workspace: n, active: active)
        let app = engine.apps[fw.pid]?.name ?? "?"
        guard !plan.isEmpty else { hud.flash(on: target, state: state, from: nil, target: n == active ? nil : n); return }
        lastSwitch = PerformanceMonitor.now()
        if plan.parkedOnN > 0 { state.makeRoom(plan.parkedOnN, onTopOf: n, on: target.uuid) }
        for (id, e) in plan.relabel { state.hidden[id] = e }
        for (id, e) in plan.park { state.hidden[id] = e }
        var previous: [CGWindowID: ParkedWindow] = [:]
        for (id, _) in plan.restore { if let e = state.hidden.removeValue(forKey: id) { previous[id] = e } }
        let moved = plan.park.map(\.id) + plan.relabel.map(\.id) + plan.restore.map(\.id)
        let seq = ops.begin(displays: [target.uuid], windows: moved)
        Log.info(.workspaces, "#\(seq) gather \(moved.count) \(app) window(s) on workspace \(n) of \(target.name)"
                 + (n == active ? " (showing)" : " (parked)"))
        run(seq: seq, parks: plan.park.map(\.id), home: target, restores: plan.restore.map { ($0.id, $0.frame) },
            focusOn: n == active ? fid : nil, focusSince: eventTime, previous: previous) { [weak self] in
            guard let self else { return }
            self.save()
            guard self.ops.isLatest(seq, on: target.uuid) else { return }
            if n == active { self.finishFocus(fid, seq: seq, on: target, metric: Metric.gatherFocused, since: eventTime) }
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
            located.append((id, .shown(on: display, frame: f), AppGather.stackKey(shownRank: rank[id])))
        }
        for (id, e) in state.hidden where e.scr == display.uuid && !e.isAsleep && !e.isScratchpad {
            // Asleep covers minimized windows and windows of hidden apps (⌘H).
            guard id != pad, let w = engine.windows[id], !isAsleep(w), !w.isFullScreen,
                  !moves.isParking(id), !isIgnored(id), state.pin(of: id) != .global else { continue }
            located.append((id, .parked(e), AppGather.stackKey(parked: e, byWorkspace: true)))
        }
        let ordered = AppGather.ordered(located)

        var pids: [pid_t] = []
        for l in ordered { if let p = engine.windows[l.id]?.pid, !pids.contains(p) { pids.append(p) } }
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
            let ws = ordered.filter { l in engine.windows[l.id].map { assigned[$0.pid]?.workspace == n } ?? false }
            guard let first = ws.first else { continue }
            let focus = ws.first { $0.id == engine.focusedID }?.id ?? first.id
            let plan = AppGather.plan(windows: ws, focused: focus,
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
        for (id, e) in relabels { state.hidden[id] = e }
        for (id, e) in parks { state.hidden[id] = e }
        var previous: [CGWindowID: ParkedWindow] = [:]
        for (id, _) in restores { if let e = state.hidden.removeValue(forKey: id) { previous[id] = e } }
        let seq = ops.begin(displays: [display.uuid], windows: moved)
        Log.info(.workspaces, "#\(seq) auto-arrange \(moved.count) window(s) on \(display.name): \(summary)")
        run(seq: seq, parks: parks.map(\.id), home: display, restores: restores, previous: previous) { [weak self] in
            guard let self else { return }
            self.save()
            self.focusTopIfLatest(seq, on: display, eventTime: eventTime)
            self.perf.record("13 workspace: auto-arrange total", since: eventTime)
        }
        if parks.isEmpty && restores.isEmpty { save() }                 // only relabelled: nothing moves
        hud.toast("Arranged into workspaces", on: display)
    }

    /// An app's LSApplicationCategoryType, read once per bundle id.
    static var categories: [String: String?] = [:]

    static func appCategory(_ bundleID: String) -> String? {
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
            state.hidden.removeValue(forKey: id)
            run(seq: seq, parks: [], home: target, restores: [(id, Parking.restoreFrame(rel, on: target))]) {
                [weak self] in self?.save(); done?()
            }
        } else {
            // On top of that workspace: it's the window just dropped there.
            state.hidden.removeValue(forKey: id)
            state.makeRoom(1, onTopOf: n, on: target.uuid)
            state.hidden[id] = ParkedWindow(ws: n, scr: target.uuid, x: fitted.minX, y: fitted.minY,
                                                    w: fitted.width, h: fitted.height, z: 1)
            run(seq: seq, parks: [id], home: target, restores: []) { [weak self] in self?.save(); done?() }
        }
    }
}
