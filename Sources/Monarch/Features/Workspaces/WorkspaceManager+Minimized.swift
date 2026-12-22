import AppKit
import MonarchCore
import MonarchKit

// Minimized windows.
extension WorkspaceManager {
    /// Remembers which workspace a window was minimized on (while that workspace showed), so
    /// the overview can say where it's from and `bringBack` can open it there; forgets it once
    /// the window is back.
    func noteMinimized(_ w: ManagedWindow) {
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
                state.hidden[id] = ParkedWindow(ws: o.ws, scr: d.uuid, x: f.minX, y: f.minY,
                                                        w: f.width, h: f.height, z: 1, asleep: true)
            }
            reveal(id, eventTime: eventTime, via: "picked in the overview's strip")
        case .current:
            guard let here = mouseDisplay() else { reveal(id, eventTime: eventTime); return }
            wakeUp(id)
            if state.hidden.removeValue(forKey: id) != nil { save() }
            let f = WindowList.frame(of: id) ?? w.frame
            if Geometry.display(for: f, in: displays.displays)?.id == here.id {
                focus?(id, Metric.revealFocused, eventTime)
            } else {
                place(id, on: here, workspace: state.activeWorkspace(here.uuid)) { [weak self] in
                    self?.focus?(id, Metric.revealFocused, eventTime)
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
            if state.parked(id)?.isAsleep == true { state.hidden.removeValue(forKey: id) }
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

    func workspaceTitle(_ n: Int) -> String {
        "workspace \(n)" + (names[n].map { " " + $0 } ?? "")
    }
}
