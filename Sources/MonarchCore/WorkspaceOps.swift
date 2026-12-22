import CoreGraphics

// Workspace operations: what's in flight, who may focus, and when a focus means "show it".
// In MonarchCore so MonarchChecks can replay the situations that once went wrong.

/// Window moves a workspace operation has started but not finished (they run on the apps'
/// queues). Fast ⌥ N presses start a new switch while the previous one is still moving windows.
///
/// - Parks are counted, not a set: one window can be parked, restored and parked again by
///   three quick switches. A set forgot it was still parking as soon as the first park
///   finished, and the window's frame from the restore in between then looked like "moved
///   back by hand", so it was dropped from its workspace.
/// - Restores remember where the window is going until it's seen there. Until then, Monarch's
///   copy of its frame is still the parked one, so it's neither parked nor visible. A fixed
///   timer isn't enough: a busy app (Chrome) can take longer to move than any short delay.
///   `restoreExpired` is only a safety net, for a window that never shows up.
public struct MovesInFlight: Sendable {
    /// How long after its move a restore that was never seen arriving is given up on.
    public static let restoreSafetyNet = 3.0

    private var parks: [UInt32: Int] = [:]
    private var restores: [UInt32: (seq: Int, target: CGRect)] = [:]
    public init() {}

    public mutating func parkStarted(_ id: UInt32) { parks[id, default: 0] += 1 }
    public mutating func parkFinished(_ id: UInt32) {
        guard let n = parks[id] else { return }
        parks[id] = n > 1 ? n - 1 : nil
    }
    public func isParking(_ id: UInt32) -> Bool { parks[id] != nil }

    /// A restore toward `target`, started by operation `seq` (the newest one wins).
    public mutating func restoreStarted(_ id: UInt32, to target: CGRect, seq: Int) { restores[id] = (seq, target) }
    /// The window was seen on the target's display: no longer on its way.
    public mutating func restoreArrived(_ id: UInt32) { restores.removeValue(forKey: id) }
    /// The safety net for operation `seq`'s restore; ignored if a newer restore replaced it.
    public mutating func restoreExpired(_ id: UInt32, seq: Int) {
        if restores[id]?.seq == seq { restores.removeValue(forKey: id) }
    }
    /// Where a window being restored is going (nil when no restore is in flight).
    public func restoreTarget(_ id: UInt32) -> CGRect? { restores[id]?.target }
    public var restoring: [UInt32: CGRect] { restores.mapValues(\.target) }
}

/// Numbers workspace operations, so results and focus changes of an older operation can't
/// undo a newer one. Fast ⌥ N presses overlap: the first switch can finish after the second.
///
/// - Per display: only the newest operation on a display may focus a window there. An older
///   switch finishing late used to focus its own top window, which the newer switch had just
///   parked: typing went into a window you couldn't see.
/// - Per window: only the newest operation that moved a window may record what happened to
///   it. A late "not moved" from an older park used to delete the newer switch's entry.
public struct OperationSequence: Sendable {
    private var last = 0
    private var byDisplay: [String: Int] = [:]
    private var byWindow: [UInt32: Int] = [:]
    public init() {}

    /// Starts an operation on `displays` that moves `windows`; returns its number.
    public mutating func begin(displays: [String], windows: [UInt32]) -> Int {
        last += 1
        for d in displays { byDisplay[d] = last }
        for w in windows { byWindow[w] = last }
        return last
    }
    /// True if no newer operation has started on `display`.
    public func isLatest(_ seq: Int, on display: String) -> Bool { (byDisplay[display] ?? seq) <= seq }
    /// True if no newer operation has moved `window`.
    public func isLatest(_ seq: Int, for window: UInt32) -> Bool { (byWindow[window] ?? seq) <= seq }
    public mutating func forget(window: UInt32) { byWindow.removeValue(forKey: window) }
}

public enum WorkspaceSwitch {
    /// The windows leaving a display when it switches workspace, top-most first: the windows
    /// showing there, plus those still on their way there from the previous switch (their
    /// restore hasn't been read back yet). Without the latter, a quick second ⌥ N left them
    /// out, and they landed on the new workspace when their restore finished.
    ///
    /// - `visible`: windows the engine sees on the display, top-most first.
    /// - `restoring`: windows being restored and their target frames.
    /// - `displayOf`: which display a frame is on.
    public static func leaving(visible: [UInt32], restoring: [UInt32: CGRect], isParked: (UInt32) -> Bool,
                               displayOf: (CGRect) -> UInt32?, display: UInt32) -> [UInt32] {
        let shown = Set(visible)
        // Restored last = top-most, so they go first; id order keeps it deterministic.
        let incoming = restoring.filter { id, target in
            !shown.contains(id) && !isParked(id) && displayOf(target) == display
        }.keys.sorted()
        return incoming + visible
    }
}

extension WorkspaceSwitch {
    /// A window stuck off screen that no workspace knows about: not parked, not being parked
    /// or restored, and (almost) entirely off every display. Picking it must bring it back
    /// onto the current workspace instead of focusing it where nobody can see it.
    public static func isStranded(parked: Bool, moving: Bool, minimized: Bool, frame: CGRect, displays: [Display]) -> Bool {
        guard !parked, !moving, !minimized else { return false }
        return !displays.contains { FocusLogic.visibleFraction(frame, on: $0.frame) >= FocusLogic.minVisibleFraction }
    }
}

extension MovesInFlight {
    /// A window closed: nothing of it is in flight any more.
    public mutating func forget(_ id: UInt32) {
        restoreArrived(id)
        while isParking(id) { parkFinished(id) }
    }
}

/// Whether a display change means bringing every window back. The workspaces belong to the
/// arrangement they were made on (`settled`). A monitor that blinks off and on (A → B → A)
/// changes nothing: it used to bring every window back and reset every display to workspace 1.
public struct DisplayArrangement: Sendable, Equatable {
    public enum Step: Equatable, Sendable {
        /// Back to the arrangement the workspaces belong to: drop any pending restore.
        case cancelPending
        /// Different: restore once it has settled (call `settle` then).
        case scheduleRestore
    }
    public private(set) var settled: Set<String>
    public init(_ settled: Set<String>) { self.settled = settled }

    public func changed(to now: Set<String>) -> Step { now == settled ? .cancelPending : .scheduleRestore }

    /// The arrangement has stayed `now` for a while. True if it really differs (restore).
    public mutating func settle(_ now: Set<String>) -> Bool {
        guard now != settled else { return false }
        settled = now
        return true
    }
    /// Not managing workspaces: the new arrangement is simply the current one.
    public mutating func accept(_ now: Set<String>) { settled = now }
}

/// A parked window got focus. That's a request to show it (Dock click, notification, app
/// switch), or just macOS bringing its app forward: clicking a visible window of an app first
/// reports the app's previous window as focused (one parked on another workspace), then the
/// window clicked. Revealing on the first report switched workspace on every such click.
/// So the reveal waits a moment and happens only if the parked window is still focused.
public enum FocusReveal {
    /// The usual wait: long enough for the clicked window's focus report to arrive.
    public static let wait = 0.3
    /// The wait right after a click on a visible window of the same app (a slow app can take
    /// longer to report the window that was clicked).
    public static let waitAfterClick = 0.8

    public static func delay(clickedVisibleWindowOfSameApp: Bool) -> Double {
        clickedVisibleWindowOfSameApp ? waitAfterClick : wait
    }

    /// After the wait: reveal only if the window is still the focused one, still parked, and
    /// no workspace operation started meanwhile (it owns focus now).
    public static func shouldReveal(stillFocused: Bool, stillParkedOrStranded: Bool, operationSince: Bool) -> Bool {
        stillFocused && stillParkedOrStranded && !operationSince
    }
}

extension FocusReveal {
    /// A parked window got focus while a workspace operation was moving windows (or just
    /// after). Usually that's the operation's own focus changes, ignored. After a mouse click
    /// (a Dock or notification click) it's checked again once the operation has finished.
    public static func recheckAfterOperation(clickedRecently: Bool) -> Bool { clickedRecently }

    /// The click counts only if it came after the operation started: the click that started
    /// it (an overview card) is the operation's own.
    public static func clickCounts(secondsSinceClick: Double, secondsSinceOperationStart: Double) -> Bool {
        secondsSinceClick < 0.6 && secondsSinceClick < secondsSinceOperationStart
    }
    public static let recheckDelay = 0.5
    public static let recheckLimit = 4
}

/// Which frame of a window to trust when recording where it is.
public enum CurrentFrame {
    /// Where a restore in flight takes it, else the window server's live frame, else Monarch's
    /// cached copy (which can still hold a parked position: recording that as the window's
    /// home sent it off screen when it came back).
    public static func best(restoreTarget: CGRect?, live: CGRect?, cached: CGRect) -> CGRect {
        restoreTarget ?? live ?? cached
    }
}

/// Focus at the end of an operation that brings a window back and focuses it.
public enum FinishFocus {
    public enum Step: Equatable, Sendable {
        /// Focus it now.
        case focus
        /// Already focused early (as soon as its app restored it): not twice.
        case nothing
        /// Its restore failed (it's off screen): focus the top window that shows instead.
        case topInstead
    }
    public static func step(window: UInt32, focusedEarly: UInt32?, restoreFailed: Bool) -> Step {
        if restoreFailed { return .topInstead }
        return focusedEarly == window ? .nothing : .focus
    }
}

extension FocusReveal {
    /// macOS handing focus to the next app because the frontmost one was hidden (⌘H) or quit,
    /// not a request for this window: within `handOffWindow` of the app going away, and no
    /// click since (a Dock click after it still counts as a request).
    /// Checked when the reveal is decided (after its wait), not when the focus change arrives:
    /// macOS reports the next app's focus before it reports the app hidden. So the window covers
    /// the wait too.
    public static let handOffWindow = 0.7
    public static func isHandOff(secondsSinceAppGone: Double, secondsSinceClick: Double, waited: Double = 0) -> Bool {
        secondsSinceAppGone < handOffWindow + waited && !(secondsSinceClick < secondsSinceAppGone)
    }

    /// At the end of a workspace operation: leave focus alone if the user clicked something
    /// after it started (a Dock click while it ran: their pick wins over the operation's).
    /// At least 50 ms after the start: an operation started by a click (overview) can record
    /// that click's own time as its start.
    public static func userClickedDuring(secondsSinceClick: Double, secondsSinceOperationStart: Double) -> Bool {
        secondsSinceClick < secondsSinceOperationStart - 0.05
    }
}

/// What picking a window (switcher, Dock click, overview) does about its workspace. The order
/// of the checks is the point: each earlier one answers a case the later ones would get wrong.
public enum RevealPlan: Equatable, Sendable {
    /// The hidden scratchpad window: brought to the mouse's display, not "its workspace".
    case bringScratchpad
    /// In full screen, owned by a workspace that isn't showing: show it (and the window's Space).
    case switchFullScreen(Int)
    /// Off screen with no workspace that knows it: bring it onto the current workspace.
    case rescue
    /// Nothing to move: just focus it.
    case focus
    /// Asleep (minimized, app hidden) on a workspace that isn't showing: wake it, show that workspace.
    case wakeAndSwitch(Int)
    /// Asleep on the workspace that is showing: wake it, forget the entry, focus.
    case wakeAndForget
    /// Back on screen by hand: forget the entry, focus.
    case forget
    /// Its workspace is already showing (a failed restore, an entry left behind): bring it back.
    case restoreInPlace
    /// Show its workspace with it focused.
    case switchWorkspace(Int)
    /// Its display is gone: bring it onto the first display.
    case restoreOnFirstDisplay
    /// Nothing can be done (no display at all).
    case nothing

    /// - `stranded`, `onScreenNow`: read lazily; each costs a window-server call.
    /// - `parking`: its park is still on the way (it hasn't left the screen yet).
    public static func decide(entry: ParkedWindow?, fullScreen: FullScreenWindow?, parking: Bool,
                              hasAnyDisplay: Bool, active: (String) -> Int, hasDisplay: (String) -> Bool,
                              stranded: () -> Bool, onScreenNow: () -> Bool) -> RevealPlan {
        if let e = entry, e.isScratchpad { return .bringScratchpad }
        if let fs = fullScreen, fs.ws != active(fs.scr), hasDisplay(fs.scr) { return .switchFullScreen(fs.ws) }
        guard let e = entry else { return stranded() ? .rescue : .focus }
        if e.isAsleep {
            return hasDisplay(e.scr) && e.ws != active(e.scr) ? .wakeAndSwitch(e.ws) : .wakeAndForget
        }
        if !parking, onScreenNow() { return .forget }
        if hasDisplay(e.scr) {
            return e.ws == active(e.scr) && !parking ? .restoreInPlace : .switchWorkspace(e.ws)
        }
        return hasAnyDisplay ? .restoreOnFirstDisplay : .nothing
    }
}
