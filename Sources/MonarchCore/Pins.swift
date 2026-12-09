/// A pinned window is kept above the other windows (by a live copy over it while another app
/// is in front: see `PinOverlays` in the app). How far it goes:
public enum Pin: String, Codable, Sendable, CaseIterable {
    /// Only on its own workspace: it's parked and brought back with it like any window.
    case workspace
    /// On every workspace of its screen: a switch never parks it.
    case global

    public var label: String {
        switch self {
        case .workspace: "Pin on This Workspace"
        case .global: "Pin on Every Workspace"
        }
    }
}

extension WorkspaceState {
    public func pin(of id: UInt32) -> Pin? { pins?[String(id)] }

    /// Windows pinned on every workspace (a switch, send-all or auto-arrange leaves them showing).
    public var globallyPinned: Set<UInt32> {
        Set((pins ?? [:]).compactMap { k, p in p == .global ? UInt32(k) : nil })
    }

    /// Every pinned window, either kind.
    public var pinned: [UInt32] { (pins ?? [:]).keys.compactMap(UInt32.init).sorted() }

    /// Pins `id` as `kind`; already pinned that way, unpins it (a pin of the other kind is
    /// replaced). Returns the window's pin afterwards.
    @discardableResult
    public mutating func togglePin(_ id: UInt32, _ kind: Pin) -> Pin? {
        let now: Pin? = pin(of: id) == kind ? nil : kind
        setPin(id, now)
        return now
    }

    /// Sets or clears a window's pin. Returns true if it changed.
    @discardableResult
    public mutating func setPin(_ id: UInt32, _ p: Pin?) -> Bool {
        guard pin(of: id) != p else { return false }
        var m = pins ?? [:]
        m[String(id)] = p
        pins = m.isEmpty ? nil : m
        return true
    }
}
