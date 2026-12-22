import CoreGraphics
import Foundation
import MonarchCore
import Synchronization
import MonarchKit

/// Suppresses trackpad scrolling while a three- or four-finger swipe is under way (rules in
/// `ScrollGuard`). The touch callback reports frames; an event tap for scroll events only,
/// on its own thread (so a busy main thread never delays scrolling), asks the guard.
///
/// The tap is created while gestures run on a trackpad with `blockScroll` on, but it's
/// switched off except around swipes: the touch thread switches it on when a swipe locks,
/// and the tap thread (or a check after the swipe's tail, if no scroll comes) switches it off
/// again once the guard is idle. Outside swipes, scroll
/// events don't pass through Monarch at all.
enum ScrollBlocker {
    private static let state = Mutex(ScrollGuard())
    /// Touch frames are reported only while the tap exists.
    private static let installed = Atomic<Bool>(false)

    /// Every switch of the tap is decided and queued under `state`'s lock, so a swipe that
    /// starts can't be undone by a "now idle" decision taken just before it; the switches
    /// themselves run in order on the tap thread. The touch thread never waits on the tap.
    private static let tap = EventTapThread(
        name: "Monarch scroll guard", events: [.scrollWheel], place: .headInsertEventTap, options: .defaultTap,
        keepEnabled: { !state.withLock { $0.isIdle(now: now()) } },        // only if a swipe still needs it
        handler: { _, event in filter(event) })
    /// Where the "swipe over" check runs when no scroll event comes to notice it.
    private static let idleQueue = DispatchQueue(label: "monarch.scroll.idle", qos: .utility)

    /// True while the tap exists (creating it can fail without Accessibility).
    static var isInstalled: Bool { installed.load(ordering: .relaxed) }

    /// Seconds on one clock for both threads.
    static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    /// From the touch callback, every frame of trackpad `device`. Allocates only once per
    /// swipe, when the last trackpad's swipe ends.
    static func frame(device: Int, locked: Bool) {
        guard installed.load(ordering: .relaxed) else { return }
        let t = now()
        let released = state.withLock { g -> Bool in
            let was = g.isLocked
            if g.frame(device: device, locked: locked, now: t) { tap.setEnabledAsync(true) }   // once per swipe
            return was && !g.isLocked
        }
        if released { scheduleIdleCheck() }
    }

    /// A swipe can end without any scroll event after it (no coasting), and then nothing else
    /// would switch the tap off: look once after the tail and the momentum window are over.
    private static func scheduleIdleCheck() {
        idleQueue.asyncAfter(deadline: .now() + ScrollGuard.momentumMax + 0.1) {
            state.withLock { g in if g.isIdle(now: now()) { tap.setEnabledAsync(false) } }
        }
    }

    /// Creates or removes the tap (main thread).
    static func setEnabled(_ on: Bool) {
        guard on != installed.load(ordering: .relaxed) else { return }
        if on { install() } else { uninstall() }
    }

    private static func install() {
        guard tap.start() else {
            Log.error(.gestures, "scroll guard: couldn't create the scroll event tap (Accessibility?)")
            return
        }
        state.withLock { $0.clear() }                            // the tap starts switched off
        installed.store(true, ordering: .relaxed)
        Log.info(.gestures, "scroll guard ready")
    }

    private static func uninstall() {
        installed.store(false, ordering: .relaxed)
        tap.stop()
        state.withLock { $0.clear() }
    }

    private static let deltaFields: [CGEventField] = [
        .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
        .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
        .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
    ]

    /// On the tap thread, for every scroll event while the tap is on.
    private static func filter(_ event: CGEvent) -> CGEvent? {
        let phase = Int(event.getIntegerValueField(.scrollWheelEventScrollPhase))
        let momentum = Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let t = now()
        let drop = state.withLock { g -> Bool in
            let drop = g.shouldDrop(phase: phase, momentum: momentum, continuous: continuous, now: t)
            if g.isIdle(now: t) { tap.setEnabledAsync(false) }   // swipe over: out of the way again
            return drop
        }
        guard drop else { return event }
        // A scroll's end (ended 4, cancelled 8, momentum end 3) still goes through, with no
        // movement, so apps don't stay in a "scrolling" state. Everything else is dropped.
        if phase == 4 || phase == 8 || momentum == 3 {
            for f in deltaFields { event.setIntegerValueField(f, value: 0) }
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
            return event
        }
        return nil
    }
}
