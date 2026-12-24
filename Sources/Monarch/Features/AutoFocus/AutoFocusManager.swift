import AppKit
import MonarchCore
import MonarchKit

/// Cross-screen focus, same-app hover focus, ⌥ G and directional focus.
///
/// Decisions use only the engine's cached state (updated by notifications), so the mouse path
/// never asks an app anything. The z-order query (one WindowServer call) runs only as the last
/// fallback, or to confirm a hover target is really on top.
@MainActor
final class AutoFocusManager {
    private let engine: WindowEngine
    private let displays: DisplayManager
    private let perf: PerformanceMonitor
    private let tracker = MouseTracker()
    private let toast: Toast
    private var history = FocusHistory()

    private(set) var crossScreen = true
    private(set) var sameAppHover = false
    private(set) var tapFailed = false
    private var active = false        // false while Monarch's shortcuts are off

    /// Saves toggle changes to config.jsonc.
    var onToggle: ((_ cross: Bool, _ hover: Bool) -> Void)?

    init(engine: WindowEngine, displays: DisplayManager, perf: PerformanceMonitor, toast: Toast) {
        self.engine = engine
        self.displays = displays
        self.perf = perf
        self.toast = toast

        engine.onFocus { [unowned self] id in
            // While a ⌘Tab pick is on its way, other windows macOS focuses in passing (e.g. when a
            // workspace switch parks the focused app's windows) don't count as "recently used".
            if let p = engine.pendingFocusID, p != id { return }
            // The window being picked may still be parked (macOS can report focus before the
            // restore's move has been read back): it still counts, on its own display.
            record(id, picked: engine.pendingFocusID == id, activation: engine.isReportingActivation)
            // A new window's focus can arrive before the window itself: record it when it does.
            focusedUnknown = engine.windows[id] == nil ? id : nil
        }
        engine.onUpdate { [unowned self] w in
            guard w.id == focusedUnknown else { return }
            focusedUnknown = nil
            if engine.focusedID == w.id { record(w.id) }
        }
        engine.onRemove { [unowned self] id in
            history.forget(window: id)
            if focusedUnknown == id { focusedUnknown = nil }
        }
        tracker.onCross = { id in MainActor.assumeIsolated { self.crossed(to: id) } }
        tracker.onHover = { MainActor.assumeIsolated { self.hovered() } }
        tracker.onFailure = { MainActor.assumeIsolated { self.tapFailed = true } }
    }

    /// A window reported focused before Monarch knew it (not recorded yet).
    private var focusedUnknown: CGWindowID?

    var isListening: Bool { tracker.isActive }
    /// Most recently used windows, newest first (fed by every focus change). Used by ⌘Tab.
    var mru: [UInt32] { history.mru }
    /// The display a parked window belongs to (from the workspaces), so a window picked on
    /// another workspace is recorded as recently used even before it's back on screen.
    var parkedDisplay: ((CGWindowID) -> UInt32?)?
    /// True while Monarch's own overlays (overview, switcher) have the keyboard: moving the
    /// mouse must not focus a window then, or arrows / Esc / ↩ go to the app underneath.
    var suspended: (() -> Bool)?

    // MARK: Configuration

    func configure(cross: Bool, hover: Bool, active: Bool) {
        crossScreen = cross
        sameAppHover = hover
        self.active = active
        displaysChanged()
    }

    /// Also re-decides whether the mouse listener is needed: with one display there is no
    /// crossing, so it runs only for hover focus (off by default) and costs nothing otherwise.
    func displaysChanged() {
        let list = displays.displays
        tracker.update(displays: list.map { ($0.id, $0.frame) }, cursor: Self.cursor())
        history.keepDisplays(Set(list.map(\.id)))
        let cross = active && crossScreen && list.count > 1
        let hover = active && sameAppHover
        tracker.configure(cross: cross, hover: hover)
        tapFailed = (cross || hover) && !tracker.isActive
    }

    // MARK: Actions (shortcuts)

    func perform(_ action: Action, eventTime: Double) {
        if let dir = action.swapDirection { swap(dir); return }
        switch action {
        case .toggleCrossScreenFocus:
            crossScreen.toggle()
            toast.show("Cross-screen focus: \(crossScreen ? "ON" : "OFF")")
            configure(cross: crossScreen, hover: sameAppHover, active: active)
            onToggle?(crossScreen, sameAppHover)
        case .toggleSameAppHover:
            sameAppHover.toggle()
            toast.show("Same-app hover focus: \(sameAppHover ? "ON" : "OFF")")
            configure(cross: crossScreen, hover: sameAppHover, active: active)
            onToggle?(crossScreen, sameAppHover)
        case .focusOtherScreen:
            focusOtherScreen(eventTime)
        case .focusWest: focus(direction: .west, eventTime)
        case .focusEast: focus(direction: .east, eventTime)
        case .focusNorth: focus(direction: .north, eventTime)
        case .focusSouth: focus(direction: .south, eventTime)
        default: break
        }
    }

    // MARK: History

    /// Monarch is focusing `id` itself (⌘Tab): it's the newest recent window right away,
    /// not when macOS's notification arrives.
    func noteFocusing(_ id: CGWindowID) {
        engine.noteFocusing(id)
        record(id, picked: true)
    }

    /// Every focus change, however it happened (click, app switch, ⌘Tab, our own focusing),
    /// becomes the "last used" window of the display it is on.
    ///
    /// Windows off screen (parked on a hidden workspace) are skipped, because macOS focuses
    /// those in passing during workspace switches. The exception is a window Monarch is picking
    /// itself (`picked`): ⌘Tab to a window on another workspace starts while it's still parked,
    /// and skipping it then left the previous window "most recent", so the next quick ⌘Tab
    /// went to the wrong window.
    ///
    /// A picked window always counts, even when its display can't be told. The cached frame can
    /// be on a display that is gone (unplugged as the Mac went to sleep, when apps don't
    /// answer): before a window is skipped as off screen, the window server is asked.
    private func record(_ id: CGWindowID, picked: Bool = false, activation: Bool = false) {
        guard let w = engine.windows[id] else { return }
        let list = displays.displays
        func display(_ frame: CGRect) -> UInt32? {
            FocusLogic.mruDisplay(frame: frame, displays: list, picked: picked, parkedHome: picked ? parkedDisplay?(id) : nil)
        }
        let d = display(w.frame) ?? WindowList.frame(of: id).flatMap(display)
        guard d != nil || picked else { return }
        let now = PerformanceMonitor.now()
        if activation, !picked, let d {
            history.recordActivation(window: id, display: d, pid: w.pid, now: now)
        } else {
            history.settleActivation(window: id, pid: w.pid, now: now)
            history.record(window: id, display: d)
        }
    }

    // MARK: Cross-screen

    private func crossed(to displayID: UInt32) {
        guard active, crossScreen, suspended?() != true,
              let display = displays.displays.first(where: { $0.id == displayID }) else { return }
        let start = PerformanceMonitor.now()
        if let f = engine.focusedID { record(f) }   // the screen we left: remember what was in use
        // That screen shows a full-screen Space: its window is what's there. A desktop window
        // would make macOS leave the full-screen Space.
        if let full = engine.fullScreenShowing(on: display) {
            if full != engine.focusedID {
                Log.info(.focus, "screen crossed to \(display.name): focusing \(who(full)) (full screen)")
                focus(full, metric: "6 focus: screen crossed → window focused", since: start)
            }
            return
        }
        guard let target = FocusLogic.windowForScreen(
            display, displays: displays.displays, focused: engine.focusedID,
            windows: candidates(), history: history, zOrder: { Self.zOrder() }) else { return }
        perf.stats.record("5 focus: decide on screen crossing", ms: (PerformanceMonitor.now() - start) * 1000)
        Log.info(.focus, "screen crossed to \(display.name): focusing \(who(target))")
        focus(target, metric: "6 focus: screen crossed → window focused", since: start)
    }

    // MARK: Same-app hover

    private func hovered() {
        guard active, sameAppHover, suspended?() != true, let fid = engine.focusedID, let focused = engine.windows[fid] else { return }
        let p = Self.cursor()
        if focused.frame.contains(p) { return }                     // still over the focused window
        let hiddenApp = engine.hiddenPIDs.contains(focused.pid)
        let hit = engine.windows.values.contains {
            $0.pid == focused.pid && $0.id != fid && !$0.isMinimized && !hiddenApp && $0.frame.contains(p)
        }
        guard hit else { return }                                   // not over another window of this app
        // Only if that window is really the top-most thing under the cursor.
        let start = PerformanceMonitor.now()
        guard let top = Self.topWindow(at: p), top != fid,
              let w = engine.windows[top], w.pid == focused.pid else { return }
        focus(top, metric: "7 focus: hover → window focused", since: start)
    }

    // MARK: ⌥ G and ⌃⌥ W/A/D/X

    private func focusOtherScreen(_ eventTime: Double) {
        let list = displays.displays
        let p = Self.cursor()
        guard list.count > 1,
              let current = list.first(where: { $0.frame.contains(p) }) ?? list.first,
              let target = Geometry.neighbor(of: current, .next, in: list) else {
            toast.show("Only one screen"); return
        }
        // Move the cursor first (no event is generated, so this isn't seen as a crossing).
        let center = CGPoint(x: target.visibleFrame.midX, y: target.visibleFrame.midY)
        CGWarpMouseCursorPosition(center)
        CGAssociateMouseAndMouseCursorPosition(1)
        tracker.setCurrent(target.id)
        if let f = engine.focusedID { record(f) }
        if let full = engine.fullScreenShowing(on: target) {           // that screen shows a full-screen Space
            focus(full, metric: "8 focus: ⌥ G → window focused", since: eventTime)
        } else if let id = FocusLogic.windowForScreen(target, displays: list, focused: engine.focusedID,
                                               windows: candidates(), history: history,
                                               zOrder: { Self.zOrder() }) {
            focus(id, metric: "8 focus: ⌥ G → window focused", since: eventTime)
        }
    }

    private func focus(direction: FocusLogic.Direction, _ eventTime: Double) {
        guard let fid = engine.focusedID, let f = engine.windows[fid] else { return }
        let list = displays.displays
        // Only windows actually showing: visible on some display, and not covered entirely is
        // approximated by "on-screen" from the window server.
        let onScreen = Set(Self.zOrder())
        let all = candidates()
        let pool = all.values.filter { c in
            c.id != fid && onScreen.contains(c.id)
                && list.contains { FocusLogic.visibleFraction(c.frame, on: $0.frame) >= FocusLogic.minVisibleFraction }
        }
        guard let id = FocusLogic.window(in: direction, from: f.frame, candidates: pool) else { NSSound.beep(); return }
        focus(id, metric: "9 focus: ⌃⌥ W/A/D/X → window focused", since: eventTime)
    }

    /// ⌃⌥⇧ W/A/D/X: the focused window and its neighbour (same geometry as directional focus)
    /// trade frames. Focus stays on the focused window. Frames come from the window server
    /// (never behind), the moves run on each app's own queue.
    private func swap(_ direction: FocusLogic.Direction) {
        // The focused window comes from the frontmost app itself, as snapping does: the cached
        // engine.focusedID was seen pointing at another app's window (a swap then moved a
        // window of an app that wasn't even in front).
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let app = engine.app(for: front.processIdentifier, name: front.localizedName ?? "?")
        app.queue.async { @Sendable in
            let win = AX.element(app.element, kAXFocusedWindowAttribute) ?? AX.element(app.element, kAXMainWindowAttribute)
            let id = win.flatMap { AX.windowID($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let id else { NSSound.beep(); return }
                    self.swap(direction, focused: id)
                }
            }
        }
    }

    private func swap(_ direction: FocusLogic.Direction, focused fid: CGWindowID) {
        guard !engine.windows.isEmpty else { return }
        let list = displays.displays
        let live = WindowList.onScreen()
        let frames = Dictionary(live.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        guard let own = frames[fid], let w = engine.windows[fid] else { NSSound.beep(); return }
        let pool = candidates().values.compactMap { c -> FocusCandidate? in
            guard let f = frames[c.id], list.contains(where: { FocusLogic.visibleFraction(f, on: $0.frame) >= FocusLogic.minVisibleFraction })
            else { return nil }
            return FocusCandidate(id: c.id, pid: c.pid, frame: f, isMinimized: c.isMinimized, appHidden: c.appHidden)
        }
        let me = FocusCandidate(id: fid, pid: w.pid, frame: own, isMinimized: false, appHidden: false)
        guard let plan = WindowSwap.plan(direction, focused: me, candidates: pool),
              let other = engine.windows[plan.neighbour] else { NSSound.beep(); return }
        for (id, pid, frame) in [(fid, w.pid, plan.focusedFrame), (plan.neighbour, other.pid, plan.neighbourFrame)] {
            guard let app = engine.apps[pid] else { continue }
            app.queue.async { @Sendable in
                guard let win = app.element(for: id), let current = AX.frame(win) else { return }
                WindowMover.apply(frame, to: win, app: app.element, current: current)
            }
        }
    }

    // MARK: Helpers

    private func focus(_ id: CGWindowID, metric: String, since start: Double) {
        guard let w = engine.windows[id], let app = engine.apps[w.pid] else { return }
        if let d = Geometry.display(for: w.frame, in: displays.displays) { history.record(window: id, display: d.id) }
        // Focused from now on, not when macOS confirms: a second quick ⌃⌥ W/A/D/X then starts
        // from this window (it used to start again from the old one, so moved only one step).
        // Short: auto focus moves no windows, so macOS confirms within a few round trips. While
        // it's pending, other focus changes (a click) are left out of the recent windows.
        engine.noteFocusing(id, for: 0.4)
        WindowFocuser.focus(id, of: app, perf: perf, metric: metric, since: start,
                            otherSpace: engine.needsSpaceSwitch(to: id, displays: displays.displays))
    }

    /// "1234 (WhatsApp)" for logs: window id and app name, never the title.
    private func who(_ id: CGWindowID) -> String {
        "\(id) (\(engine.windows[id].flatMap { engine.apps[$0.pid]?.name } ?? "?"))"
    }

    private func candidates() -> [UInt32: FocusCandidate] {
        var out: [UInt32: FocusCandidate] = [:]
        out.reserveCapacity(engine.windows.count)
        for (id, w) in engine.windows {
            out[id] = FocusCandidate(id: id, pid: w.pid, frame: w.frame, isMinimized: w.isMinimized,
                                     appHidden: engine.hiddenPIDs.contains(w.pid))
        }
        return out
    }

    /// Cursor position in AX coordinates (top-left origin).
    /// From NSEvent.mouseLocation (no event object created), flipped to AX coordinates.
    static func cursor() -> CGPoint {
        let p = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// On-screen normal windows, front to back. One WindowServer call: fetch once per
    /// operation and pass it down.
    static func zOrder() -> [UInt32] { WindowList.zOrder() }

    /// The front-most normal window under `p`.
    static func topWindow(at p: CGPoint) -> UInt32? { WindowList.topWindow(at: p) }
}
