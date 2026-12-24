import AppKit
import MonarchCore
import MonarchKit

// Displays plugged in, out or rearranged.
extension WorkspaceManager {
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

    func displaysSettled(_ change: DisplayChange) {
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
                restores.append((ev.id, Parking.restoreFrame(ev.entry.relativeFrame, on: home)))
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
                (CGWindowID(s.id), Parking.restoreFrame(s.entry.relativeFrame, on: d)) }
            let seq = ops.begin(displays: [d.uuid], windows: restores.map(\.0) + plan.park.map(\.id))
            run(seq: seq, parks: plan.park.map(\.id), home: d, restores: restores) { [weak self] in self?.save() }
            save()
            reparkShownLater()               // entries whose window couldn't be moved while it was gone
        }
        if change.isRearrangement {
            Log.notice(.displays, "display geometry changed: workspaces kept")
            reparkShownLater()
        }
        save()
        // Anything macOS left stranded off screen meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.rescueParkedOrphans() }
    }

    /// After wake or unlock: apps don't answer while the Mac goes to sleep, so windows of a
    /// display unplugged just then (lid closed) couldn't be moved. Now they can.
    func recheckAfterWake() {
        guard isActive, displaysStable, restoreWork == nil else { return }   // else the display handling does it
        rescueParkedOrphans()
    }

    /// Remembers where a window is showing (only while the displays are stable).
    func noteShown(_ w: ManagedWindow) {
        guard isActive, displaysStable, restoreWork == nil, displays.displays.count > 1,
              !w.isMinimized, !state.isParked(w.id), !moves.isParking(w.id), moves.restoreTarget(w.id) == nil,
              !isOffScreen(w.frame) else { return }
        shown.record(w.id, frame: w.frame, z: 0, displays: displays.displays)
    }

    /// Every showing window, front to back, from the window server (at start and after a display change).
    func populateShown() {
        guard isActive, displaysStable, displays.displays.count > 1 else { return }
        for (z, w) in WindowList.onScreen().enumerated() where engine.windows[w.id] != nil && !state.isParked(w.id) && !isOffScreen(w.frame) {
            shown.record(w.id, frame: w.frame, z: z + 1, displays: displays.displays)
        }
    }

    /// After a display blink: parked windows macOS moved onto a display are parked again,
    /// once it has finished moving things (1 s).
    func reparkShownLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isActive, self.restoreWork == nil else { return }
            var byDisplay: [String: [CGWindowID]] = [:]
            for (id, e) in self.state.hidden {
                guard !e.isAsleep, self.engine.windows[id] != nil, !self.moves.isParking(id),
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

    static func signature(_ list: [Display]) -> Set<String> {
        Set(list.map { "\($0.uuid)@\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width)),\(Int($0.frame.height))" })
    }
}
