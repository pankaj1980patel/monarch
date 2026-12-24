import Foundation

/// Ordering and selection rules of the ⌘Tab switcher, kept pure so they can be checked.
public enum SwitcherLogic {
    /// Most entries the panel lists: 20 tiles of 116 pt fill a wide screen, so more would only
    /// shrink the icons and cost drawing. Minimized windows count against it (see `appendingMinimized`).
    public static let maxItems = 20

    /// The switcher list: the focused window first (if allowed), then most recently used,
    /// then on-screen stacking order, then anything else known (other Spaces, full screen).
    /// `include` filters (⌘` keeps only the current workspace of the mouse's screen).
    public static func order(focused: UInt32?, mru: [UInt32], zOrder: [UInt32], others: [UInt32],
                             include: (UInt32) -> Bool) -> [UInt32] {
        order(focused: focused, mru: mru, zOrder: { zOrder }, others: others, include: include)
    }

    /// Same, with the stacking order fetched only if focused + recent windows don't fill the
    /// list (it costs a WindowServer call; most presses never need it).
    public static func order(focused: UInt32?, mru: [UInt32], zOrder: () -> [UInt32], others: [UInt32],
                             include: (UInt32) -> Bool) -> [UInt32] {
        var out: [UInt32] = []
        func add(_ id: UInt32) {
            guard out.count < maxItems, !out.contains(id), include(id) else { return }   // at most 20: a scan beats a Set
            out.append(id)
        }
        if let focused { add(focused) }
        mru.forEach(add)
        if out.count < maxItems { zOrder().forEach(add) }
        if out.count < maxItems { others.forEach(add) }
        return out
    }

    /// Most minimized windows ⌘Tab lists (they replace the last ordinary entries when the list is full).
    public static let maxMinimized = 6

    /// Minimized windows go at the end of the list, most recently used first. They always get
    /// room (up to `maxMinimized`), so a full list of open windows can't hide them all.
    public static func appendingMinimized(_ list: [UInt32], minimized: [UInt32], mru: [UInt32]) -> [UInt32] {
        if minimized.isEmpty && list.count <= maxItems { return list }
        let rank = Dictionary(mru.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let seen = Set(list)
        let mins = minimized.filter { !seen.contains($0) }
            .sorted { (rank[$0] ?? Int.max, $0) < (rank[$1] ?? Int.max, $1) }
        let keep = min(list.count, maxItems - min(mins.count, maxMinimized))
        return Array(list.prefix(keep)) + mins.prefix(maxItems - keep)
    }

    /// The selection after the entries `removed` says yes to are taken out of a list of `count`
    /// (⌘W / ⌘Q in the panel): the entry that moved into the selected slot, or the last one
    /// if the selected entry was last. Nil when nothing is left.
    public static func indexAfterRemoving(index: Int, count: Int, removed: (Int) -> Bool) -> Int? {
        var kept = 0, keptBefore = 0
        for i in 0..<count where !removed(i) {
            kept += 1
            if i < index { keptBefore += 1 }
        }
        return kept == 0 ? nil : min(keptBefore, kept - 1)
    }

    /// The first highlighted index, or nil when there is nothing to switch to.
    /// With the focused window first, ⌘Tab starts on the next one (a quick tap toggles between
    /// the last two windows) and ⌘⇧Tab on the last. Without it (⌘` from the other screen),
    /// ⌘` starts on the first entry: that screen's most recent window.
    public static func initialIndex(count: Int, focusedFirst: Bool, step: Int) -> Int? {
        if focusedFirst {
            guard count >= 2 else { return nil }
            return wrap(step >= 0 ? 1 : count - 1, count)
        }
        guard count >= 1 else { return nil }
        return step >= 0 ? 0 : count - 1
    }

    public static func move(_ index: Int, by step: Int, count: Int) -> Int {
        wrap(index + step, count)
    }

    private static func wrap(_ i: Int, _ n: Int) -> Int { ((i % n) + n) % n }
}

/// Holding Tab (or `) while ⌘ is down keeps moving through the switcher, like a held key.
/// Carbon hotkeys fire once per press, so Monarch repeats them itself, using the system's
/// key-repeat settings (System Settings → Keyboard), within limits that keep it usable.
public enum SwitcherRepeat {
    /// Seconds before the first repeat and between repeats.
    public static func timing(systemDelay: Double, systemInterval: Double) -> (delay: Double, interval: Double) {
        (min(max(systemDelay, 0.2), 0.8), min(max(systemInterval, 0.06), 0.25))
    }
}

/// macOS's own switcher shortcuts and their symbolic hotkey ids: 1 = ⌘Tab, 2 = ⌘⇧Tab,
/// 6 = ⌘` (the key above Tab).
public enum SystemShortcuts {
    public static let all: [(id: Int32, shortcut: String)] = [(1, "cmd+tab"), (2, "cmd+shift+tab"), (6, "cmd+`")]

    /// The system shortcuts to turn off: only those Monarch has registered itself. Turning all
    /// three off as soon as ⌘Tab worked took ⌘` away from users who never rebound it.
    public static func owned(by registered: [Shortcut]) -> Set<Int32> {
        let mine = Set(registered)
        return Set(all.compactMap { e in Shortcut(e.shortcut).flatMap { mine.contains($0) ? e.id : nil } })
    }
}

/// The modifiers held while the switcher is open: those of the key that opened it, without ⇧
/// (⇧ goes back). ⌘Tab holds ⌘, a binding like ⌥Tab holds ⌥. Letting go of any of them picks.
public enum SwitcherHold {
    static let kinds: [(bit: UInt32, name: String)] = [(Shortcut.control, "ctrl"), (Shortcut.option, "alt"), (Shortcut.cmd, "cmd")]

    public static func modifiers(of s: Shortcut?) -> UInt32 {
        let m = (s?.modifiers ?? Shortcut.cmd) & (Shortcut.cmd | Shortcut.option | Shortcut.control)
        return m == 0 ? Shortcut.cmd : m
    }

    /// True while every held modifier is down. `cmd`, `option`, `control`: the live state.
    public static func isDown(_ hold: UInt32, cmd: Bool, option: Bool, control: Bool) -> Bool {
        (hold & Shortcut.cmd == 0 || cmd) && (hold & Shortcut.option == 0 || option) && (hold & Shortcut.control == 0 || control)
    }

    /// The in-panel key `key` (e.g. "left") with the held modifiers: "alt+left" for ⌥Tab.
    public static func panelKey(_ key: String, hold: UInt32) -> String {
        (kinds.filter { hold & $0.bit != 0 }.map(\.name) + [key]).joined(separator: "+")
    }
}
