/// When a pinned window's live copy shows, and how closely the app has to watch for that.
public enum PinVisibility {
    /// The copy shows while the real window can't be relied on to be above the others: another
    /// app is in front, the real window is where it belongs (not parked, minimized or hidden),
    /// the mouse didn't just hand it over, and Screen Recording allows the capture.
    /// `windowShowing` asks the window server, so it's only evaluated if the rest allow a copy.
    public static func decide(permitted: Bool, ownerIsFront: Bool, held: Bool, windowShowing: @autoclosure () -> Bool) -> Bool {
        permitted && !ownerIsFront && !held && windowShowing()
    }

    /// The window server is polled quickly only while it can matter: a copy is on screen (to
    /// follow its window) or a pinned app is behind (its window may be about to need one).
    /// Otherwise engine updates and activations drive refreshes, with a slow safety net.
    public static func needsFastPolling(anyVisible: Bool, anyOwnerBehind: Bool) -> Bool {
        anyVisible || anyOwnerBehind
    }
}
