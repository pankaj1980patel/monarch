import CoreGraphics

/// Which display holds a point (AX coordinates). Shared by the mouse tracker and drag-to-snap,
/// both of which run it on an event-tap thread: plain values, no allocation.
public enum DisplayHitTest {
    /// The id of the first of `displays` whose frame contains `p`; nil when none does.
    public static func id(at p: CGPoint, in displays: [(id: UInt32, frame: CGRect)]) -> UInt32? {
        for d in displays where d.frame.contains(p) { return d.id }
        return nil
    }
}
