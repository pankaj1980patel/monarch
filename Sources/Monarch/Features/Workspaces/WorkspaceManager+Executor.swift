import AppKit
import MonarchCore
import MonarchKit

// Window moves: parking and restoring on the apps' own queues.
extension WorkspaceManager {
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
    func run(seq: Int, parks: [CGWindowID], home: Display, restores: [(CGWindowID, CGRect)],
                     focusOn: CGWindowID? = nil, focusSince: Double = 0, previous: [CGWindowID: ParkedWindow] = [:],
                     done: @escaping () -> Void) {
        // Saved before anything moves: a crash mid-operation then still knows every parked
        // window (writes are coalesced and off the main thread, so this costs nothing extra).
        save()
        opsInFlight += 1
        if focusOn != nil { focusRecords[seq] = FocusRecord() }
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
                self.moves.parkFinished(id)
                // A newer operation moved this window since: its entry is that operation's.
                guard self.ops.isLatest(seq, for: id) else { continue }
                switch outcome {
                case let .at(spot): self.state.hidden[id]?.px = spot.x; self.state.hidden[id]?.py = spot.y
                case .movedUnread: break     // it did move: stays parked; the spot is learned from its next frame
                case .notMoved:
                    if self.state.hidden.removeValue(forKey: id) != nil {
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
                if id == focusOn { self.focusRecords[seq]?.restoreFailed = true }
                Log.error(.workspaces, "#\(seq) couldn't restore \(self.who(id)) (app busy, hung or window gone)")
                self.moves.restoreExpired(id, seq: seq)                      // it didn't move: not on its way
                guard self.ops.isLatest(seq, for: id) else { continue }       // a newer operation decided since
                guard let e = previous[id] else { continue }
                // Its display is gone and macOS already put it on another one: it shows, so it
                // isn't parked (the display's snapshot remembers its workspace).
                if self.display(e.scr) == nil, let f = WindowList.frame(of: id), !self.isOffScreen(f) { continue }
                if e.ws == self.state.activeWorkspace(e.scr) {
                    // Its workspace is the one showing: parked there, no switch would ever bring
                    // it back. Try once more shortly; if that fails too it's stranded, and
                    // picking it (⌘Tab, Dock) brings it back.
                    self.retryRestore(id, entry: e)
                } else {
                    self.state.hidden[id] = e                          // still parked: keep it findable
                }
            }
            if final { self.opsInFlight -= 1; self.lastOpEnd = PerformanceMonitor.now() }
            if !finished {
                finished = true
                self.focusRecords[seq]?.finished = true
                done()
            } else if final {
                self.save()                                               // late results after the deadline
            }
            if final { self.focusRecords.removeValue(forKey: seq) }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { finish(true) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deadline) {
            MainActor.assumeIsolated { if !finished { finish(false) } }
        }
    }

    /// An AX call that took longer than this failed by timing out: the app is hung.
    nonisolated static let hungAfter = 0.2

    /// Longest a workspace operation waits before finishing without a slow app.
    static let deadline = 1.0

    /// What happened to the window an operation was to focus (by operation number), from
    /// `run` until its last result is in.
    struct FocusRecord {
        /// Focused as soon as its app restored it: `done` mustn't focus it again.
        var early: CGWindowID?
        /// Its restore failed (it's off screen).
        var restoreFailed = false
        /// `done` already ran (the 1 s deadline): a late early focus would be a second one.
        var finished = false
    }

    /// The end of an operation that brings `id` back and focuses it: not again if it was
    /// focused early, and not at all if its restore failed (then the top window that shows).
    func finishFocus(_ id: CGWindowID, seq: Int, on display: Display, metric: String, since: Double) {
        let record = focusRecords[seq] ?? FocusRecord()
        if userClickedDuringOperation(since: since) { return }
        switch FinishFocus.step(window: id, focusedEarly: record.early, restoreFailed: record.restoreFailed) {
        case .focus: focus?(id, metric, since)
        case .nothing: break
        case .topInstead: focusTopOrNothing(on: display, eventTime: since)
        }
    }

    /// After an operation: focus the top window left on `display`, unless a newer operation
    /// has started there (it owns focus now).
    func focusTopIfLatest(_ seq: Int, on display: Display, eventTime: Double) {
        if ops.isLatest(seq, on: display.uuid) { focusTopOrNothing(on: display, eventTime: eventTime) }
    }

    /// Focuses an operation's top window as soon as it's back, unless a newer operation has
    /// started on that display since (it would focus a window the newer one just parked).
    func earlyFocus(_ id: CGWindowID, seq: Int, on uuid: String, since: Double) {
        guard ops.isLatest(seq, on: uuid), focusRecords[seq]?.finished == false else { return }
        focusRecords[seq]?.early = id
        focus?(id, Metric.switchFocused, since)
    }

    /// Parks one window off a corner of `home`; returns where macOS actually put it.
    /// `size` comes from the engine's cache (no round trip). App queue only.
    nonisolated static func park(_ win: AXUIElement, id: CGWindowID, size: CGSize, home: Display, displays: [Display]) -> ParkOutcome {
        var outcome = ParkOutcome.notMoved
        var tried: [(spot: CGPoint, actual: CGPoint)] = []
        var clean = false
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
            tried.append((spot, actual))
            if !Parking.overlapsOther(CGRect(origin: actual, size: size), home: home.id, displays: displays) { clean = true; break }
        }
        // Every spot peeked onto another display: park where it peeks least (not wherever
        // the last try left it).
        if !clean, tried.count > 1,
           let best = Parking.leastOverlap(tried.map { Parking.overlapArea(CGRect(origin: $0.actual, size: size), home: home.id, displays: displays) }),
           best != tried.count - 1 {
            // (Refused: it stays at the last try, which `outcome` already says.)
            if AX.setPoint(win, tried[best].spot) { outcome = AX.point(win).map { .at($0) } ?? .movedUnread }
        }
        return outcome
    }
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
