import CoreGraphics
import Foundation

/// A window parked on a hidden workspace. The field names are the saved workspaces.json
/// format: keep them, so existing files still load.
public struct ParkedWindow: Codable, Sendable, Equatable {
    public var ws: Int
    /// UUID of the window's home display.
    public var scr: String
    /// Frame relative to the home display's visible frame (restored exactly).
    public var x: Double, y: Double, w: Double, h: Double
    /// Stacking order when parked: 1 = was the top window.
    public var z: Int
    /// Where the window actually ended up when parked (macOS keeps ~30 pt of title bar on
    /// screen). Nil while the park move is still in flight.
    public var px: Double?, py: Double?
    /// The window wasn't moved: it was minimized, or its app hidden (⌘H), when its workspace
    /// was left. It still belongs to that workspace; when it wakes up (unminimized, app
    /// shown) while another workspace shows, its own workspace is shown. Nil in older files.
    public var asleep: Bool?

    public init(ws: Int, scr: String, x: Double, y: Double, w: Double, h: Double, z: Int,
                px: Double? = nil, py: Double? = nil, asleep: Bool? = nil) {
        self.ws = ws; self.scr = scr; self.x = x; self.y = y; self.w = w; self.h = h; self.z = z
        self.px = px; self.py = py; self.asleep = asleep
    }

    public var isAsleep: Bool { asleep == true }

    /// Workspace number of a hidden scratchpad window: below 1, so no switch restores it.
    public static let scratchpadWorkspace = 0
    public var isScratchpad: Bool { ws == Self.scratchpadWorkspace }

    public var relativeFrame: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

/// Where a window was when it was minimized (see `WorkspaceState.minimizedFrom`).
public struct MinimizedFrom: Codable, Sendable, Equatable {
    public var scr: String
    public var ws: Int
    public init(scr: String, ws: Int) { self.scr = scr; self.ws = ws }
}

/// A window in macOS full screen (its own Space): still owned by the workspace it was on when it
/// went full screen. Switching to that workspace shows its Space; it never gets parked.
public struct FullScreenWindow: Codable, Sendable, Equatable {
    public var ws: Int
    /// UUID of the display it is full screen on.
    public var scr: String
    public init(ws: Int, scr: String) { self.ws = ws; self.scr = scr }
}

/// All workspace state: the active workspace per display, and every parked window.
public struct WorkspaceState: Codable, Sendable, Equatable {
    /// 1–9, and 10 on the 0 key.
    public static let count = 10

    /// Display UUID -> active workspace (1–10). Missing means 1.
    public var active: [String: Int] = [:]
    /// Window ID -> parked window. Saved with the ids as strings (the JSON format, see `Stored`).
    public var hidden: [UInt32: ParkedWindow] = [:]
    /// The boot session the window ids belong to (kern.bootsessionuuid). Window ids start
    /// again at every boot, so entries from an earlier boot could match unrelated new windows.
    /// Nil in files from before.
    public var boot: String?
    /// Display UUID -> the workspace it showed before the current one (for back-and-forth).
    /// Optional so workspaces.json files from before still decode.
    public var previous: [String: Int]?
    /// The window marked as the scratchpad window (ids are per boot, like `hidden`). Nil in older files.
    public var scratchpad: UInt32?
    /// Unplugged displays' workspaces by display UUID, for when they come back (same boot). Nil in older files.
    public var snapshots: [String: DisplaySnapshot]?
    /// Window ID (as a string) -> the display and workspace it was on when it was minimized
    /// there while that workspace showed (a window minimized on a workspace that's then left
    /// has an asleep entry in `hidden` instead). Nil in older files.
    public var minimizedFrom: [String: MinimizedFrom]?
    /// Window ID (as a string) -> the workspace that owns it while it's in macOS full screen.
    /// Nil in older files.
    public var fullScreen: [String: FullScreenWindow]?
    /// Window ID (as a string) -> how it's pinned (see `Pin`). Nil in older files and when none is.
    public var pins: [String: Pin]?

    public init() {}

    /// The workspaces.json layout: JSON keys are strings, so `hidden` is saved keyed by
    /// String(id). Unchanged from older files, which still load.
    private struct Stored: Codable {
        var active: [String: Int]
        var hidden: [String: ParkedWindow]
        var boot: String?
        var previous: [String: Int]?
        var scratchpad: UInt32?
        var snapshots: [String: DisplaySnapshot]?
        var minimizedFrom: [String: MinimizedFrom]?
        var fullScreen: [String: FullScreenWindow]?
        var pins: [String: Pin]?
    }

    public init(from decoder: Decoder) throws {
        let s = try Stored(from: decoder)
        active = s.active
        // A key that isn't a window id can't match a window: dropped.
        hidden = Dictionary(s.hidden.compactMap { k, e in UInt32(k).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        boot = s.boot; previous = s.previous; scratchpad = s.scratchpad; snapshots = s.snapshots
        minimizedFrom = s.minimizedFrom; fullScreen = s.fullScreen; pins = s.pins
    }

    public func encode(to encoder: Encoder) throws {
        try Stored(active: active, hidden: Dictionary(uniqueKeysWithValues: hidden.map { (String($0.key), $0.value) }),
                   boot: boot, previous: previous, scratchpad: scratchpad, snapshots: snapshots,
                   minimizedFrom: minimizedFrom, fullScreen: fullScreen, pins: pins).encode(to: encoder)
    }

    /// Longest workspace label (characters) that fits the menu bar and the HUD.
    public static let maxNameLength = 12

    /// Makes `n` the active workspace of a display, remembering the one it replaces.
    /// The single place `active` changes on a switch, so every route (keys, swipes, overview,
    /// a sleeping window waking) feeds back-and-forth.
    public mutating func activate(_ n: Int, on uuid: String) {
        let cur = activeWorkspace(uuid)
        guard n != cur else { return }
        previous = (previous ?? [:]).merging([uuid: cur]) { $1 }
        active[uuid] = n
    }

    /// The workspace to go back to on a display: the one before the current one, if any.
    public func previousWorkspace(_ uuid: String) -> Int? {
        guard let p = previous?[uuid], (1...Self.count).contains(p), p != activeWorkspace(uuid) else { return nil }
        return p
    }

    /// Forgets every display's workspace (all back on 1), and with it the history.
    public mutating func resetActive() { active.removeAll(); previous = nil }

    /// The workspace one step from the active one (+1 next, −1 previous), stopping at 1 and
    /// at 10 like the four-finger swipe.
    public func stepped(_ dir: Int, on uuid: String) -> Int {
        max(1, min(Self.count, activeWorkspace(uuid) + dir))
    }

    /// Makes the state this boot's. Entries saved during another boot are dropped (their ids
    /// mean other windows now); returns true if any were. A state with no boot recorded is
    /// kept: it can't be told apart, and the window-exists check still applies.
    @discardableResult
    public mutating func adopt(boot current: String) -> Bool {
        defer { boot = current }
        if let b = boot, b != current { scratchpad = nil; snapshots = nil; minimizedFrom = nil; fullScreen = nil; pins = nil }
        guard let b = boot, b != current, !hidden.isEmpty else { return false }
        hidden.removeAll()
        resetActive()
        return true
    }

    public func activeWorkspace(_ uuid: String) -> Int { active[uuid] ?? 1 }
    public func parked(_ id: UInt32) -> ParkedWindow? { hidden[id] }

    /// The display and workspace a minimized window belongs to: its asleep entry's, else
    /// where it was minimized. Nil when neither is known.
    public func minimizedOrigin(_ id: UInt32) -> MinimizedFrom? {
        if let e = hidden[id], e.isAsleep, !e.isScratchpad { return MinimizedFrom(scr: e.scr, ws: e.ws) }
        return minimizedFrom?[String(id)]
    }

    /// Records where a window was minimized (kept if already known). Returns true if it changed.
    @discardableResult
    public mutating func noteMinimized(_ id: UInt32, scr: String, ws: Int) -> Bool {
        guard minimizedFrom?[String(id)] == nil else { return false }
        minimizedFrom = (minimizedFrom ?? [:]).merging([String(id): MinimizedFrom(scr: scr, ws: ws)]) { $1 }
        return true
    }

    /// Forgets where a window was minimized (it's back, or closed). Returns true if it changed.
    @discardableResult
    public mutating func forgetMinimized(_ id: UInt32) -> Bool {
        guard minimizedFrom?.removeValue(forKey: String(id)) != nil else { return false }
        if minimizedFrom?.isEmpty == true { minimizedFrom = nil }
        return true
    }
    public func isParked(_ id: UInt32) -> Bool { hidden[id] != nil }

    /// The workspace owning a window that's in macOS full screen, if it is one.
    public func fullScreenOwner(_ id: UInt32) -> FullScreenWindow? { fullScreen?[String(id)] }

    /// A window went full screen on display `uuid`: it stays with workspace `ws` (kept if
    /// already known). Returns true if it changed.
    @discardableResult
    public mutating func noteFullScreen(_ id: UInt32, scr: String, ws: Int) -> Bool {
        guard fullScreen?[String(id)] == nil else { return false }
        fullScreen = (fullScreen ?? [:]).merging([String(id): FullScreenWindow(ws: ws, scr: scr)]) { $1 }
        return true
    }

    /// The window left full screen (or closed): returns the workspace that owned it.
    @discardableResult
    public mutating func forgetFullScreen(_ id: UInt32) -> FullScreenWindow? {
        guard let e = fullScreen?.removeValue(forKey: String(id)) else { return nil }
        if fullScreen?.isEmpty == true { fullScreen = nil }
        return e
    }

    /// Full-screen windows owned by workspace `n` of a display.
    public func fullScreenWindows(of n: Int, on uuid: String) -> [UInt32] {
        (fullScreen ?? [:]).compactMap { k, e in e.scr == uuid && e.ws == n ? UInt32(k) : nil }.sorted()
    }

    /// Workspaces that have windows on a display (always includes the active one).
    public func used(on uuid: String) -> Set<Int> {
        var s: Set<Int> = [activeWorkspace(uuid)]
        for e in hidden.values where e.scr == uuid && !e.isScratchpad { s.insert(e.ws) }
        for e in (fullScreen ?? [:]).values where e.scr == uuid { s.insert(e.ws) }
        return s
    }

    /// Makes room on top of workspace `n` of `uuid` for `count` windows sent there together:
    /// its parked windows move down the stack, so the sent ones (z 1…count) come back on top.
    public mutating func makeRoom(_ count: Int, onTopOf n: Int, on uuid: String) {
        for (k, e) in hidden where e.scr == uuid && e.ws == n { hidden[k]?.z = e.z + count }
    }

    /// Parked windows of workspace `n` on a display, bottom-most first (restore order).
    public func incoming(_ n: Int, on uuid: String) -> [(id: UInt32, entry: ParkedWindow)] {
        hidden.compactMap { id, e in (e.scr == uuid && e.ws == n) ? (id, e) : nil }
            .sorted { $0.entry.z > $1.entry.z }
    }

    /// Workspace number of a window and whether it is showing.
    public func workspace(of id: UInt32, displayUUID: String) -> (number: Int, shown: Bool) {
        if let e = parked(id) { return (e.ws, false) }
        if let e = fullScreenOwner(id) { return (e.ws, e.ws == activeWorkspace(e.scr)) }
        return (activeWorkspace(displayUUID), true)
    }

    /// Menu bar text: occupied workspaces per display, active in brackets, e.g. "[1] 3  │  [2]".
    /// With `names`, only the active workspace shows its label, to keep the bar short:
    /// "[1 web] 3  │  [2 code]".
    public func menuTitle(displayOrder uuids: [String], names: [Int: String] = [:]) -> String {
        uuids.map { uuid in
            let act = activeWorkspace(uuid)
            return used(on: uuid).sorted().map {
                $0 == act ? "[\($0)" + (names[$0].map { " " + $0 } ?? "") + "]" : "\($0)"
            }.joined(separator: " ")
        }.joined(separator: "  │  ")
    }
}

public enum Parking {
    /// Candidate top-left points to park a window of `size` just off a corner of `screen`
    /// (full frame), in preference order: bottom-right, bottom-left, right edge, left edge.
    public static func spots(for size: CGSize, screen sf: CGRect) -> [CGPoint] {
        [CGPoint(x: sf.maxX - 1, y: sf.maxY - 1),
         CGPoint(x: sf.minX - size.width + 1, y: sf.maxY - 1),
         CGPoint(x: sf.maxX - 1, y: sf.minY + 40),
         CGPoint(x: sf.minX - size.width + 1, y: sf.minY + 40)]
    }

    /// How much of `frame` lies on displays other than `home` (area; overlaps of 2 pt or less
    /// each way don't count): a parked window peeks onto the other screen when it's above 0.
    public static func overlapArea(_ frame: CGRect, home: UInt32, displays: [Display]) -> Double {
        displays.reduce(0) { sum, d in
            guard d.id != home else { return sum }
            let i = frame.intersection(d.frame)
            return !i.isNull && i.width > 2 && i.height > 2 ? sum + Double(i.width * i.height) : sum
        }
    }

    public static func overlapsOther(_ frame: CGRect, home: UInt32, displays: [Display]) -> Bool {
        overlapArea(frame, home: home, displays: displays) > 0
    }

    /// Which of the tried parking spots to keep when every one peeked onto another display:
    /// the one that peeks least (the earliest on a tie, as they're in preference order).
    public static func leastOverlap(_ areas: [Double]) -> Int? {
        areas.indices.min { (areas[$0], $0) < (areas[$1], $1) }
    }

    /// Where a window parked at `rel` (relative to a display's visible frame) goes back on `d`:
    /// fitted to its size (the display may have changed since), in global coordinates.
    public static func restoreFrame(_ rel: CGRect, on d: Display) -> CGRect {
        fit(rel, into: d.visibleFrame.size).offsetBy(dx: d.visibleFrame.minX, dy: d.visibleFrame.minY)
    }

    /// Where a stranded window (off screen with no workspace) is brought back to on `d`: near
    /// the top-left, at its own size.
    public static func rescueFrame(size: CGSize, on d: Display) -> CGRect {
        restoreFrame(CGRect(origin: CGPoint(x: rescueInset, y: rescueInset), size: size), on: d)
    }
    private static let rescueInset = 40.0

    /// Fits a relative frame into another display's visible size (overview drags across screens).
    public static func fit(_ rel: CGRect, into size: CGSize) -> CGRect {
        let w = min(rel.width, size.width), h = min(rel.height, size.height)
        return CGRect(x: max(0, min(rel.minX, size.width - w)), y: max(0, min(rel.minY, size.height - h)), width: w, height: h)
    }
}

/// ⌃⇧ N: every window of the focused app onto workspace N of one display (the focused
/// window's), from whatever workspace or display it's on now.
public enum AppGather {
    public enum Location: Sendable {
        /// Showing on a display, at this frame (global).
        case shown(on: Display, frame: CGRect)
        /// Parked on a hidden workspace.
        case parked(ParkedWindow)
    }

    public struct Plan: Sendable {
        /// Windows to park now, with their new entries (showing, and N isn't showing on the target).
        public var park: [(id: UInt32, entry: ParkedWindow)] = []
        /// Parked windows that only change workspace or display (they stay parked).
        public var relabel: [(id: UInt32, entry: ParkedWindow)] = []
        /// Windows to bring onto the target display, to these frames (N is showing there).
        public var restore: [(id: UInt32, frame: CGRect)] = []
        public var isEmpty: Bool { park.isEmpty && relabel.isEmpty && restore.isEmpty }
        /// How many windows end up parked on N (for making room on top of it).
        public var parkedOnN: Int { park.count + relabel.count }
    }

    /// Sort keys for the windows being gathered or arranged: showing ones in window-server
    /// order (`rank`, nil when the window server didn't list it), then parked ones by stack
    /// position, optionally grouped by workspace first.
    public static func stackKey(shownRank rank: Int?) -> Int { rank ?? 50_000 }
    public static func stackKey(parked e: ParkedWindow, byWorkspace: Bool = false) -> Int {
        100_000 + (byWorkspace ? e.ws * 1_000 : 0) + e.z
    }

    /// `located` windows with their sort keys, top-most first (ties by id, so the order is the same every run).
    public static func ordered(_ located: [(id: UInt32, location: Location, key: Int)]) -> [(id: UInt32, location: Location)] {
        located.sorted { ($0.key, $0.id) < ($1.key, $1.id) }.map { ($0.id, $0.location) }
    }

    /// `windows`: the app's windows, top-most first (the focused one is put first). `active`:
    /// the workspace showing on `target`. Sizes are fitted to the target display; the windows
    /// go on top of N's stack in this order.
    public static func plan(windows: [(id: UInt32, location: Location)], focused: UInt32,
                            target: Display, workspace n: Int, active: Int) -> Plan {
        let ordered = windows.filter { $0.id == focused } + windows.filter { $0.id != focused }
        let area = target.visibleFrame
        var p = Plan()
        for (z, w) in ordered.enumerated() {
            let rel: CGRect
            var spot: (Double?, Double?) = (nil, nil)
            switch w.location {
            case let .shown(d, f):
                if n == active && d.uuid == target.uuid { continue }          // already there, showing
                rel = f.offsetBy(dx: -d.visibleFrame.minX, dy: -d.visibleFrame.minY)
            case let .parked(e):
                if e.ws == n && e.scr == target.uuid && n != active { continue } // already there, parked
                rel = e.relativeFrame
                spot = (e.px, e.py)
            }
            let fitted = Parking.fit(rel, into: area.size)
            if n == active {
                p.restore.append((w.id, fitted.offsetBy(dx: area.minX, dy: area.minY)))
            } else {
                let e = ParkedWindow(ws: n, scr: target.uuid, x: fitted.minX, y: fitted.minY,
                                     w: fitted.width, h: fitted.height, z: z + 1, px: spot.0, py: spot.1)
                if case .parked = w.location { p.relabel.append((w.id, e)) } else { p.park.append((w.id, e)) }
            }
        }
        return p
    }
}

/// Minimized windows and windows of hidden apps (gap: they used to belong to no workspace).
public enum Sleepers {
    /// The asleep windows (minimized, or app hidden) on `display` when its workspace is left:
    /// they're recorded on that workspace, without moving them. `displayOf`: which display a
    /// window's frame is on.
    public static func leaving(windows: [(id: UInt32, asleep: Bool, frame: CGRect)], display: UInt32,
                               isParked: (UInt32) -> Bool, displayOf: (CGRect) -> UInt32?) -> [UInt32] {
        windows.filter { $0.asleep && !isParked($0.id) && displayOf($0.frame) == display }.map(\.id).sorted()
    }

    public enum Wake: Equatable, Sendable {
        /// Still asleep: nothing to do.
        case stay
        /// Awake on its own workspace (it's showing): just forget the entry.
        case forget
        /// Awake while another workspace shows: show its workspace (like a Dock click).
        case showWorkspace(Int)
    }

    /// An asleep window's state changed. `awake`: no longer minimized and its app not hidden.
    public static func wake(_ e: ParkedWindow, awake: Bool, active: Int) -> Wake {
        guard awake else { return .stay }
        return e.ws == active ? .forget : .showWorkspace(e.ws)
    }
}

extension WorkspaceState {
    /// Entries parked on displays that aren't connected (unplugged while Monarch wasn't running
    /// or was off): nothing can switch to them, so they're brought back. Removed and returned.
    public mutating func takeOnMissingDisplays(connected: Set<String>) -> [(id: UInt32, entry: ParkedWindow)] {
        var out: [(id: UInt32, entry: ParkedWindow)] = []
        for (id, e) in hidden where !connected.contains(e.scr) { out.append((id, e)) }
        for o in out { hidden.removeValue(forKey: o.id) }
        // Kept for when that display returns (this boot): its windows go back to their workspaces.
        for uuid in Set(out.map(\.entry.scr)) {
            let mine = out.filter { $0.entry.scr == uuid && !$0.entry.isAsleep }
            // Already remembered when it was unplugged (these are windows that couldn't be moved
            // then): added to that, not in its place, or its other windows wouldn't return.
            var snap = snapshots?[uuid] ?? DisplaySnapshot(active: activeWorkspace(uuid), previous: previous?[uuid])
            for (id, e) in mine { snap.entries[String(id)] = e }
            active.removeValue(forKey: uuid); previous?.removeValue(forKey: uuid)
            if !snap.entries.isEmpty { snapshots = (snapshots ?? [:]).merging([uuid: snap]) { $1 } }
        }
        return out.sorted { $0.id < $1.id }
    }
}

/// Which window a workspace switch lands on: what was asked for; else whichever was used more
/// recently, the top window brought back or one of the workspace's full-screen windows (then
/// its Space is shown); else the top window, else a full-screen one.
public enum WorkspaceArrival {
    /// `restored`: bottom-most first, as restored (the last is the top window).
    public static func window(asked: UInt32?, restored: [UInt32], fullScreen: [UInt32], mru: [UInt32]) -> UInt32? {
        if let asked { return asked }
        let top = restored.last
        let candidates = Set(fullScreen).union(top.map { [$0] } ?? [])
        if let recent = mru.first(where: { candidates.contains($0) }) { return recent }
        return top ?? fullScreen.first
    }
}

extension Parking {
    /// What a frame update means for a parked window.
    public enum Update: Equatable, Sendable {
        /// Still where it was parked.
        case keep
        /// Still off screen, somewhere else: record the new spot. macOS nudges parked windows
        /// itself (the same window sits at y 759 or 768 depending on its size), and taking that
        /// for "moved back by hand" dropped the window from its workspace while it stayed off
        /// screen: ⌘Tab then showed it on the current workspace and couldn't bring it up.
        case relearn(CGPoint)
        /// Back on screen: the user (or the app) brought it back; it's no longer parked.
        case unparked
    }

    public static func update(for frame: CGRect, entry e: ParkedWindow, offScreen: Bool) -> Update {
        if offScreen {
            if let px = e.px, let py = e.py, abs(frame.minX - px) < 6, abs(frame.minY - py) < 6 { return .keep }
            return .relearn(frame.origin)
        }
        return .unparked
    }
}

extension Parking {
    /// True if `frame` sits where Monarch parks windows: at one of a display's parking spots
    /// (x exact within a few points; y within the band macOS pulls parked windows up into,
    /// e.g. 759 or 768 for a spot at 799). Used at launch to find windows a crash or a lost
    /// entry left parked, without touching windows an app put off screen on purpose.
    public static func looksParked(_ frame: CGRect, displays: [Display]) -> Bool {
        displays.contains { d in
            spots(for: frame.size, screen: d.frame).contains { p in
                abs(frame.minX - p.x) <= 12 && abs(frame.minY - p.y) <= 60
            }
        }
    }
}

extension WorkspaceState {
    /// Removes the entries of windows that actually show on a display (a park cut off by a
    /// quit, an app that refused the move): they look normal, so they aren't parked. `shows`
    /// says whether a window is on a display; `moving` skips parks still on their way.
    @discardableResult
    public mutating func dropShown(shows: (UInt32) -> Bool, moving: (UInt32) -> Bool = { _ in false }) -> [UInt32] {
        var out: [UInt32] = []
        for id in Array(hidden.keys) {
            // Asleep entries were never moved: their windows' frames are on screen by design.
            guard hidden[id]?.isAsleep != true, !moving(id), shows(id) else { continue }
            hidden.removeValue(forKey: id)
            out.append(id)
        }
        return out.sorted()
    }

    /// Removes and returns the entries parked on the workspace their display is showing (a
    /// restore cut off by a quit or restart): no switch would ever bring them back.
    /// `eligible` filters (window exists, not being moved).
    public mutating func takeOnShowingWorkspace(eligible: (UInt32) -> Bool) -> [(id: UInt32, entry: ParkedWindow)] {
        var out: [(id: UInt32, entry: ParkedWindow)] = []
        for (id, e) in hidden where e.ws == activeWorkspace(e.scr) {
            guard eligible(id) else { continue }
            out.append((id, e))
        }
        for o in out { hidden.removeValue(forKey: o.id) }
        return out.sorted { $0.id < $1.id }
    }
}
