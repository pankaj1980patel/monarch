import CoreGraphics

// Decisions behind past bugs, kept here (not in the app target) so MonarchChecks can pin
// them down. The app calls these; the checks replay the situations that once went wrong.

extension FocusLogic {
    /// The display a focused window is recorded on in the recent-windows list (⌘Tab order),
    /// or nil to leave it out.
    ///
    /// - Visible on a display: that display.
    /// - Off screen (parked on a hidden workspace): left out, because macOS focuses such
    ///   windows in passing during workspace switches; unless Monarch is picking it itself
    ///   (`picked`), then it counts on its home display. Leaving a picked window out made the
    ///   next quick ⌘Tab go to the wrong window after any ⌘Tab across workspaces.
    public static func mruDisplay(frame: CGRect, displays: [Display], picked: Bool, parkedHome: UInt32?) -> UInt32? {
        if let d = Geometry.display(for: frame, in: displays), visibleFraction(frame, on: d.frame) >= minVisibleFraction {
            return d.id
        }
        guard picked, let home = parkedHome, displays.contains(where: { $0.id == home }) else { return nil }
        return home
    }
}

/// Which tracked windows the engine has been told about.
///
/// A window can be tracked by its app (subscribed to) before the engine knows it: its first
/// read timed out, or the focus handler adopted it before the window-created retry. Such a
/// window must be announced by whichever read succeeds next, or it stays missing from ⌘Tab
/// and the overview.
public struct WindowAnnouncements: Sendable {
    public private(set) var announced = Set<UInt32>()
    public init() {}

    public func needsAnnouncing(_ id: UInt32) -> Bool { !announced.contains(id) }
    public mutating func announced(_ id: UInt32) { announced.insert(id) }
    /// The window was destroyed. True if the engine knew it (so it must hear of the removal).
    public mutating func destroyed(_ id: UInt32) -> Bool { announced.remove(id) != nil }
}

/// Each app's focused window, as the engine keeps it.
public struct FocusedWindows: Sendable {
    public private(set) var byPID: [Int32: UInt32] = [:]
    public init() {}

    public subscript(pid: Int32) -> UInt32? { byPID[pid] }
    public mutating func set(_ pid: Int32, _ id: UInt32?) { byPID[pid] = id }
    public mutating func appQuit(_ pid: Int32) { byPID.removeValue(forKey: pid) }
    /// A closed window is no longer its app's focused window (it may have been the last one:
    /// keeping it made actions on "the focused window" target a window that doesn't exist).
    public mutating func windowClosed(_ id: UInt32, of pid: Int32) {
        if byPID[pid] == id { byPID.removeValue(forKey: pid) }
    }
    public mutating func removeAll() { byPID.removeAll() }
}

/// Retries for apps that don't answer while launching.
public enum DiscoveryRetry {
    public static let maxAttempts = 4
    /// Delay before retry number `attempt + 1`, or nil when out of retries.
    public static func delay(after attempt: Int) -> Double? {
        attempt < maxAttempts ? 0.25 * Double(1 << attempt) : nil
    }

    /// Re-setting up an app that refused at launch, at most once per `interval` seconds
    /// (it used to rerun on every activation).
    public struct Limiter: Sendable {
        public static let interval = 10.0
        private var last = -Double.infinity
        public init() {}
        public mutating func allow(now: Double) -> Bool {
            guard now - last >= Self.interval else { return false }
            last = now
            return true
        }
    }
}

/// After starting, apps are asked for their windows one after another (the frontmost first,
/// then one every 20 ms after 0.15 s). Until all have answered the window list is incomplete:
/// a workspace switch then left the windows of apps not found yet on screen. Workspace
/// operations wait until this time.
public enum Discovery {
    public static let answerMargin = 1.5
    public static func settledAt(start: Double, otherApps: Int) -> Double {
        start + 0.15 + Double(otherApps) * 0.02 + answerMargin
    }
}
