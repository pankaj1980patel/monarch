import CoreGraphics
import Foundation
import MonarchCore
import Synchronization
import MonarchKit

/// Listen-only mouse tap on its own thread.
///
/// Per mouse move it does one thing: find which display the cursor is on (a check against
/// at most a few cached rects). Crossing to another display is reported at once; otherwise,
/// if hover is wanted, a single debounced check fires once the cursor rests for 50 ms.
/// The tap is created once and switched on/off; while off it costs nothing.
final class MouseTracker: @unchecked Sendable {
    static let hoverPause = 0.05

    private struct State {
        var displays: [(id: UInt32, frame: CGRect)] = []
        var current: UInt32 = 0
        var crossEnabled = false
        var hoverEnabled = false
        var lastMove: Double = 0
        var hoverPending = false
    }
    private let state = Mutex(State())

    /// Called on the main queue with the display the cursor moved onto.
    var onCross: (@Sendable (UInt32) -> Void)?
    /// Called on the main queue once the cursor has rested for `hoverPause` on one display.
    var onHover: (@Sendable () -> Void)?
    /// Called on the main queue if macOS refuses the tap.
    var onFailure: (@Sendable () -> Void)?

    /// Moves, plus drags: a drag only keeps the current display up to date, so dropping
    /// something on another display isn't reported as a crossing (it would steal focus).
    private lazy var tap = EventTapThread(
        name: "monarch.mouse", events: [.mouseMoved, .leftMouseDragged, .rightMouseDragged],
        keepEnabled: { [unowned self] in wanted },
        handler: { [unowned self] type, event in
            moved(event.location, dragging: type != .mouseMoved)
            return event
        })
    /// Hover checks run here, not on the main thread; only a real hover hops to main.
    private let hoverQueue = DispatchQueue(label: "monarch.mouse.hover", qos: .userInitiated)

    private var wanted: Bool { state.withLock { $0.crossEnabled || $0.hoverEnabled } }

    func update(displays: [(id: UInt32, frame: CGRect)], cursor: CGPoint) {
        state.withLock { s in
            s.displays = displays
            s.current = DisplayHitTest.id(at: cursor, in: displays) ?? s.current
        }
    }

    /// Turns the tap on when either feature wants it, off otherwise.
    func configure(cross: Bool, hover: Bool) {
        state.withLock { $0.crossEnabled = cross; $0.hoverEnabled = hover; $0.hoverPending = false }
        let want = cross || hover
        // (Re)create the tap if it doesn't exist: macOS refuses it while Accessibility is
        // still being granted, so a later configure() (e.g. on grant) simply tries again.
        if want, !tap.start(), let f = onFailure { DispatchQueue.main.async { f() } }
        tap.setEnabled(want)
    }

    var isActive: Bool { tap.isEnabled }

    /// Tells the tracker the cursor was moved programmatically (⌃⌥ N), so it doesn't
    /// report that as a crossing.
    func setCurrent(_ id: UInt32) { state.withLock { $0.current = id } }

    /// Tears the tap and its thread down (a later `configure` makes a new one).
    func stop() {
        state.withLock { $0.crossEnabled = false; $0.hoverEnabled = false; $0.hoverPending = false }
        tap.stop()
    }

    /// Runs on the tap thread for every mouse move. No allocation, no AX, no AppKit.
    private func moved(_ p: CGPoint, dragging: Bool) {
        enum Outcome { case none, cross(UInt32), scheduleHover }
        let now = PerformanceMonitor.now()
        let outcome: Outcome = state.withLock { s in
            let id = DisplayHitTest.id(at: p, in: s.displays) ?? s.current
            if id != s.current {
                let had = s.current != 0
                s.current = id
                s.hoverPending = false
                return had && s.crossEnabled && !dragging ? .cross(id) : .none
            }
            guard s.hoverEnabled, !dragging else { return .none }
            s.lastMove = now
            if s.hoverPending { return .none }
            s.hoverPending = true
            return .scheduleHover
        }
        switch outcome {
        case .none: break
        case let .cross(id):
            if let f = onCross { DispatchQueue.main.async { f(id) } }
        case .scheduleHover:
            scheduleHoverCheck(after: Self.hoverPause)
        }
    }

    /// Fires `onHover` once the cursor has been still for `hoverPause`; re-arms itself while it moves.
    private func scheduleHoverCheck(after delay: Double) {
        hoverQueue.asyncAfter(deadline: .now() + delay, flags: []) { [self] in
            let remaining: Double? = state.withLock { s in
                guard s.hoverPending, s.hoverEnabled else { s.hoverPending = false; return nil }
                let still = PerformanceMonitor.now() - s.lastMove
                if still >= Self.hoverPause { s.hoverPending = false; return 0 }
                return Self.hoverPause - still
            }
            guard let remaining else { return }
            if remaining == 0 { if let f = onHover { DispatchQueue.main.async { f() } } }
            else { scheduleHoverCheck(after: remaining) }
        }
    }
}
