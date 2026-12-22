/// Ignores the click that a three-finger swipe leaves behind. With tap-to-click on, lifting the
/// fingers after the swipe that opened an overlay registers as a click on it; so does the first
/// moment after it opened. Times are `PerformanceMonitor.now()` seconds.
public struct ClickGuard: Sendable {
    public private(set) var openedAt: Double = 0
    private var gestureActive = false
    private var guardUntil: Double = 0

    /// Seconds after opening in which clicks are ignored.
    public static let openGrace = 0.4

    public init() {}

    public mutating func opened(at now: Double) { openedAt = now }

    /// The gesture recognizer: fingers down / all lifted (clicks stay ignored `seconds` after).
    public mutating func gesture(active: Bool, now: Double, seconds: Double = 0.35) {
        gestureActive = active
        if !active { guardUntil = now + seconds }
    }

    public func isGuarded(now: Double) -> Bool {
        gestureActive || now - openedAt < Self.openGrace || now < guardUntil
    }
}
