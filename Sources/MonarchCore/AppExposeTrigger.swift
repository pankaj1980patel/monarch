import CoreGraphics

/// How App Exposé is triggered: the Dock's own notification, or, once that has been seen
/// not to work and the user's keyboard shortcut did, the shortcut directly.
public struct AppExposeTrigger: Sendable {
    public enum Route: Equatable, Sendable { case dock, shortcut }
    /// How long to wait before checking the Dock reacted. Shorter checks fired the fallback
    /// while a slow Dock was still opening App Exposé, which closed it again.
    public static let verifyDelay = 0.5

    public private(set) var route = Route.dock
    public init() {}

    /// The Dock didn't react and the shortcut fallback did: use the shortcut from now on.
    public mutating func fallbackWorked() { route = .shortcut }
    /// The shortcut, sent directly, didn't work either: go back to trying the Dock first.
    public mutating func shortcutFailed() { route = .dock }

    /// The Dock's AX tree is read on the main thread at swipe start only when its state isn't
    /// known: its notifications keep a known state current, and a busy Dock stalls the read.
    public static func needsDockRead(stateKnown: Bool, watching: Bool) -> Bool { !stateKnown || !watching }
}
