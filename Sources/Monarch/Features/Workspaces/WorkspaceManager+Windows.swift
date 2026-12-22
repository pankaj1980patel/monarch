import AppKit
import MonarchCore
import MonarchKit

// Window lookups shared by the operations.
extension WorkspaceManager {
    func entry(for frame: CGRect, ws: Int, display: Display, z: Int) -> ParkedWindow {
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
    func currentFrame(_ id: CGWindowID, _ live: Live) -> CGRect? {
        guard let w = engine.windows[id] else { return nil }
        return moves.restoreTarget(id) ?? live.frames[id] ?? w.frame
    }

    /// Seen on the display its restore was taking it to.
    func arrived(_ frame: CGRect, at target: CGRect) -> Bool {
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
    func leaving(_ display: Display, _ live: Live, includeIgnored: Bool = false) -> [CGWindowID] {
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
    func focusTopOrNothing(on display: Display, eventTime: Double, force: Bool = false) {
        if !force, userClickedDuringOperation(since: eventTime) { return }
        let live = Live(WindowList.onScreen())                 // after the moves: fetch fresh, once
        if let top = visibleWindows(on: display, live: live).first { focus?(top, Metric.switchFocused, eventTime); return }
        guard let f = engine.focusedID, state.isParked(f) else { return }
        for d in displays.displays where d.id != display.id {
            if let top = visibleWindows(on: d, live: live).first { focus?(top, Metric.switchFocused, eventTime); return }
        }
    }

    /// True if the mouse was just clicked (within 0.6 s) on a visible window of the same app as
    /// `id`: the click brought the app forward, so focus is about to move to that window.
    func clickedVisibleWindow(ofAppOf id: CGWindowID) -> Bool {
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < 0.6,
              let pid = engine.windows[id]?.pid,
              let under = WindowList.topWindow(at: AutoFocusManager.cursor()), under != id,
              engine.windows[under]?.pid == pid else { return false }
        return !state.isParked(under)
    }

    /// "1234 (Safari)" for logs: window id and app name, never the title.
    func who(_ id: CGWindowID) -> String {
        "\(id) (\(engine.windows[id].flatMap { engine.apps[$0.pid]?.name } ?? "?"))"
    }

    func display(_ uuid: String) -> Display? { displays.displays.first { $0.uuid == uuid } }

    /// Almost entirely off every display (where parking puts windows).
    func isOffScreen(_ frame: CGRect) -> Bool {
        !displays.displays.contains { FocusLogic.visibleFraction(frame, on: $0.frame) >= FocusLogic.minVisibleFraction }
    }

    func mouseDisplay() -> Display? {
        let p = AutoFocusManager.cursor()
        return displays.displays.first { $0.frame.contains(p) } ?? displays.displays.first
    }
}
