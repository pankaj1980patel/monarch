import CoreGraphics
import Foundation

/// What one display held when it was unplugged, so plugging the same display back (same boot)
/// puts its workspaces back.
public struct DisplaySnapshot: Codable, Sendable, Equatable {
    /// The workspace it was showing and the one before it.
    public var active: Int
    public var previous: Int?
    /// Window id (as a string) -> where the window lived: its workspace (the active one for
    /// windows that were showing, 0 for a hidden scratchpad window) and frame relative to the
    /// display's visible frame. Minimized and hidden-app windows aren't kept: they were never moved.
    public var entries: [String: ParkedWindow]

    public init(active: Int, previous: Int? = nil, entries: [String: ParkedWindow] = [:]) {
        self.active = active; self.previous = previous; self.entries = entries
    }
}

/// Where each window showing on a display was, kept up to date while the display layout is
/// stable. When a display is unplugged macOS moves its windows onto the others around the
/// time of the notification, so the frames can't be read then; this is the last good copy.
public struct ShownCache: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let uuid: String
        /// Relative to the display's visible frame.
        public let frame: CGRect
        public let z: Int
    }
    public private(set) var items: [UInt32: Item] = [:]
    public init() {}

    /// Records `frame` (global) of window `id` on the display it is mostly on. `z`: stacking
    /// position, 1 = top.
    public mutating func record(_ id: UInt32, frame: CGRect, z: Int, displays: [Display]) {
        guard let d = Geometry.display(for: frame, in: displays), !d.uuid.isEmpty else { return }
        let v = d.visibleFrame
        let old = items[id]
        items[id] = Item(uuid: d.uuid, frame: frame.offsetBy(dx: -v.minX, dy: -v.minY), z: z > 0 ? z : (old?.z ?? 1000))
    }

    public mutating func forget(_ id: UInt32) { items.removeValue(forKey: id) }
    public mutating func removeAll() { items.removeAll() }

    public func windows(on uuid: String) -> [(id: UInt32, item: Item)] {
        items.filter { $0.value.uuid == uuid }.map { ($0.key, $0.value) }.sorted { ($0.item.z, $0.id) < ($1.item.z, $1.id) }
    }
}

/// How the display set changed between two settled arrangements.
public struct DisplayChange: Equatable, Sendable {
    public let removed: Set<String>
    public let added: Set<String>
    /// Same displays, different geometry (resolution, arrangement): nothing to move or forget.
    public var isRearrangement: Bool { removed.isEmpty && added.isEmpty }

    /// From two arrangement signatures ("uuid@x,y,w,h").
    public static func between(old: Set<String>, new: Set<String>) -> DisplayChange {
        func uuids(_ s: Set<String>) -> Set<String> { Set(s.map { String($0.split(separator: "@", maxSplits: 1).first ?? "") }) }
        let o = uuids(old), n = uuids(new)
        return DisplayChange(removed: o.subtracting(n), added: n.subtracting(o))
    }
}

extension WorkspaceState {
    /// A window to bring onto a display that is still connected, with the frame it had.
    public struct Evacuee: Sendable {
        public let id: UInt32
        public let entry: ParkedWindow
        /// It was parked (so its entry is in `hidden` until moved); else it was showing.
        public let wasParked: Bool
    }

    /// The displays `removed` went away. Only their state changes: each gets a snapshot (kept
    /// for when it returns) and its entries leave `hidden`; every other display keeps its active
    /// workspace and parked windows untouched. Returns the windows to put on the remaining
    /// displays: the parked ones and the ones that were showing (`shown`, last known).
    @discardableResult
    public mutating func unplug(_ removed: Set<String>, shown: ShownCache, exists: (UInt32) -> Bool) -> [Evacuee] {
        var out: [Evacuee] = []
        for uuid in removed.sorted() {
            let act = activeWorkspace(uuid)
            var snap = DisplaySnapshot(active: act, previous: previous?[uuid])
            for (k, e) in hidden where e.scr == uuid {
                hidden.removeValue(forKey: k)
                guard let id = UInt32(k), exists(id), !e.isAsleep else { continue }
                snap.entries[k] = e
                out.append(Evacuee(id: id, entry: e, wasParked: true))
            }
            for (id, item) in shown.windows(on: uuid) where exists(id) && !isParked(id) && snap.entries[String(id)] == nil {
                let e = ParkedWindow(ws: act, scr: uuid, x: item.frame.minX, y: item.frame.minY,
                                     w: item.frame.width, h: item.frame.height, z: item.z)
                snap.entries[String(id)] = e
                out.append(Evacuee(id: id, entry: e, wasParked: false))
            }
            active.removeValue(forKey: uuid)
            previous?.removeValue(forKey: uuid)
            if !snap.entries.isEmpty || act != 1 { snapshots = (snapshots ?? [:]).merging([uuid: snap]) { $1 } }
        }
        return out.sorted { $0.id < $1.id }
    }

    public struct Replug: Sendable {
        /// Windows that were showing: back onto the display at their relative frames.
        public var show: [(id: UInt32, entry: ParkedWindow)] = []
        /// Windows that were on hidden workspaces (or the scratchpad): parked again (entries are in `hidden`).
        public var park: [(id: UInt32, entry: ParkedWindow)] = []
        public var isEmpty: Bool { show.isEmpty && park.isEmpty }
    }

    /// The display `uuid` is back: its active and previous workspace return, and each remembered
    /// window that still exists goes back (showing, or parked on its workspace). A window that
    /// is parked now (the user sent it to a workspace meanwhile) stays where the user put it.
    /// The snapshot is used up. Nil when there was none.
    public mutating func replug(_ uuid: String, exists: (UInt32) -> Bool) -> Replug? {
        guard let snap = snapshots?.removeValue(forKey: uuid) else { return nil }
        if snapshots?.isEmpty == true { snapshots = nil }
        var plan = Replug()
        for (k, e) in snap.entries.sorted(by: { (UInt32($0.key) ?? 0) < (UInt32($1.key) ?? 0) }) {
            guard let id = UInt32(k), exists(id), !isParked(id) else { continue }
            if e.ws == snap.active {
                plan.show.append((id, e))
            } else {
                var parked = e
                parked.px = nil; parked.py = nil                    // the park is yet to happen
                hidden[k] = parked
                plan.park.append((id, parked))
            }
        }
        if snap.active != 1 { active[uuid] = snap.active }
        if let p = snap.previous { previous = (previous ?? [:]).merging([uuid: p]) { $1 } }
        return plan
    }

    /// Forgets snapshot entries of windows that no longer exist (and snapshots left empty at workspace 1).
    public mutating func pruneSnapshots(exists: (UInt32) -> Bool) {
        guard var s = snapshots else { return }
        for (uuid, var snap) in s {
            snap.entries = snap.entries.filter { UInt32($0.key).map(exists) ?? false }
            if snap.entries.isEmpty && snap.active == 1 { s.removeValue(forKey: uuid) } else { s[uuid] = snap }
        }
        snapshots = s.isEmpty ? nil : s
    }

    /// A rearrangement or resolution change: parked windows keep their relative frames and
    /// their spots are learned again (the old off-screen spots belong to the old geometry).
    public mutating func forgetParkSpots() {
        for k in Array(hidden.keys) { hidden[k]?.px = nil; hidden[k]?.py = nil }
    }
}
