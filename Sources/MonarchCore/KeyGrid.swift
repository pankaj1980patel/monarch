import Foundation

/// Which hand's letter grid places windows. The keys are laid out like the screen:
///
///     right (default)   left
///     I O P             Q W E        ↖ ↑ ↗
///     K L ;             A S D        ← ▣ →
///     , . /             Z X C        ↙ ↓ ↘
///
/// With the same modifiers either way: ⌥ places the window, ⌥⇧ uses the other screen,
/// ⌃⌥ focuses, ⌃⌥⇧ swaps.
public enum KeyGrid: String, Codable, Sendable, CaseIterable {
    case right, left, both
}

public enum GridKeys {
    /// Right-hand grid key -> the left-hand key in the same place.
    public static let rightToLeft: [String: String] = [
        "i": "q", "o": "w", "p": "e",
        "k": "a", "l": "s", ";": "d",
        ",": "z", ".": "x", "/": "c",
    ]

    /// The actions the grid places: everything else keeps its key whatever `keyGrid` says.
    public static let actions: Set<Action> = [
        .snapLeft, .snapRight, .snapTop, .snapBottom, .maximize,
        .topLeft, .topRight, .bottomLeft, .bottomRight,
        .moveScreenWest, .moveScreenEast, .moveScreenNextMaximize,
        .focusWest, .focusEast, .focusNorth, .focusSouth,
        .swapWest, .swapEast, .swapNorth, .swapSouth,
    ]

    /// The same shortcut on the left-hand grid, for a grid action bound to a right-hand grid
    /// key (⌥ K -> ⌥ A, ⌃⌥⇧ O -> ⌃⌥⇧ W). Nil for anything else, such as a key the user
    /// moved off the grid.
    public static func leftTwin(of s: Shortcut, for a: Action) -> Shortcut? {
        guard actions.contains(a), let k = rightToLeft[s.keyName] else { return nil }
        return s.withKey(k)
    }
}
