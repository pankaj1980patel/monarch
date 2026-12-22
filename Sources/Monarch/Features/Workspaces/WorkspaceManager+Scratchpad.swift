import AppKit
import MonarchCore
import MonarchKit

// The scratchpad window.
extension WorkspaceManager {
    /// Marks the focused window as the scratchpad window; again on it clears the mark.
    func scratchpadSet() {
        guard let id = engine.focusedID, !state.isParked(id), engine.windows[id] != nil else { return }
        let d = mouseDisplay()
        if !state.toggleScratchpadMark(id) {
            save(); hud.toast("Scratchpad window cleared", on: d); return
        }
        // A hidden previous scratchpad window would stay hidden for good: put it back on screen.
        // (toggleScratchpadMark already replaced the mark, so look it up by its entry.)
        for (old, e) in state.hidden where e.isScratchpad {
            guard old != id, let od = display(e.scr) else { continue }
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
            focus?(id, Metric.scratchpadFocused, eventTime)
        case .hide:
            guard let d = on else { return }
            lastSwitch = PerformanceMonitor.now()
            // Parked on "workspace 0": no switch restores it, restoreAll and quit still do.
            state.hidden[id] = self.entry(for: frame, ws: ParkedWindow.scratchpadWorkspace, display: d, z: 0)
            let seq = ops.begin(displays: [d.uuid], windows: [id])
            run(seq: seq, parks: [id], home: d, restores: []) { [weak self] in
                guard let self else { return }
                self.save()
                self.focusTopIfLatest(seq, on: d, eventTime: eventTime)
            }
        case .bring:
            bringScratchpad(id, on: md, eventTime: eventTime)
        }
    }

    func bringScratchpad(_ id: CGWindowID, on md: Display, eventTime: Double) {
        guard let w = engine.windows[id] else { return }
        var previous: [CGWindowID: ParkedWindow] = [:]
        let size: CGSize
        if let e = state.hidden.removeValue(forKey: id) {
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
            guard self.ops.isLatest(seq, on: md.uuid) else { return }
            self.finishFocus(id, seq: seq, on: md, metric: Metric.scratchpadFocused, since: eventTime)
        }
    }

    func launchScratchpadApp(_ bundleID: String, on d: Display) {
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
}
