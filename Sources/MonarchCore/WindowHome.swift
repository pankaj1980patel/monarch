import CoreGraphics

/// Which display a window belongs to, for the switcher's and App Exposé's labels.
public enum WindowHome {
    /// A minimized window's display is where it was minimized from; a parked window's is its
    /// home display; any other window's is the one its frame is on. Falls through to the next
    /// when a display is no longer connected. `origin` is only for minimized windows.
    public static func display(origin: MinimizedFrom?, parked: ParkedWindow?, frame: CGRect?, in displays: [Display]) -> Display? {
        if let o = origin, let d = displays.first(where: { $0.uuid == o.scr }) { return d }
        if let p = parked { return displays.first { $0.uuid == p.scr } }
        return frame.flatMap { Geometry.display(for: $0, in: displays) }
    }
}
