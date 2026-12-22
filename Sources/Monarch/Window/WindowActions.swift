import AppKit
import MonarchKit

/// Close, minimize and quit for a window picked in ⌘Tab or the overview. Each asks the app
/// (on its queue) and beeps when it can't: no close button, can't be minimized, an app that
/// mustn't be quit. Lists update when the engine reports the change (a save dialog keeps a
/// window open, and so keeps its entry).
@MainActor
enum WindowActions {
    /// Presses the window's close button.
    static func close(_ id: CGWindowID, engine: WindowEngine) {
        press(id, engine: engine) { win in
            guard let b = AX.element(win, kAXCloseButtonAttribute as String) else { return false }
            return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
        }
    }

    /// Minimizes the window.
    static func minimize(_ id: CGWindowID, engine: WindowEngine) {
        press(id, engine: engine) { win in
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
        }
    }

    /// Asks the window's app to quit. Never Monarch itself or Finder (which can't quit).
    static func quitApp(of id: CGWindowID, engine: WindowEngine) {
        guard let w = engine.windows[id], let app = NSRunningApplication(processIdentifier: w.pid),
              w.pid != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != "com.apple.finder", app.bundleIdentifier != Bundle.main.bundleIdentifier else {
            NSSound.beep(); return
        }
        app.terminate()
    }

    private static func press(_ id: CGWindowID, engine: WindowEngine, _ act: @escaping @Sendable (AXUIElement) -> Bool) {
        guard let w = engine.windows[id], let app = engine.apps[w.pid] else { NSSound.beep(); return }
        app.queue.async { @Sendable in
            guard let win = app.element(for: id), act(win) else {
                DispatchQueue.main.async { NSSound.beep() }
                return
            }
        }
    }
}
