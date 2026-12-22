import AppKit
import MonarchKit

/// Opens apps for their shortcuts: app shortcuts (config.jsonc "appShortcuts") and the terminal
/// actions (app.terminal / app.terminal.newWindow, no default keys; "terminalApp").
@MainActor
final class AppOpener {
    private let toast: Toast

    init(toast: Toast) { self.toast = toast }

    /// Running: brought forward (an app with no window open usually makes one). Not running: launched.
    func open(bundleID: String) {
        guard let url = find(bundleID, setting: "appShortcuts", what: "App") else { return }
        let name = url.deletingPathExtension().lastPathComponent
        Log.info(.app, "app shortcut: open \(name)")
        NSWorkspace.shared.openApplication(at: url, configuration: Self.activating, completionHandler: Self.report(name))
    }

    /// The terminal app, or a new window of it in the home folder: handing a terminal a folder
    /// opens a new window there (iTerm, Terminal, Ghostty…) and needs no Automation permission,
    /// unlike scripting it.
    func openTerminal(_ bundleID: String, newWindow: Bool) {
        guard let url = find(bundleID, setting: "terminalApp", what: "Terminal app") else { return }
        let name = url.deletingPathExtension().lastPathComponent
        if newWindow {
            Log.info(.app, "new \(name) window")
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            NSWorkspace.shared.open([home], withApplicationAt: url, configuration: Self.activating, completionHandler: Self.report(name))
        } else {
            Log.info(.app, "open \(name)")
            NSWorkspace.shared.openApplication(at: url, configuration: Self.activating, completionHandler: Self.report(name))
        }
    }

    private func find(_ bundleID: String, setting: String, what: String) -> URL? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            Log.error(.app, "\(what) \(bundleID) not found")
            toast.show("\(what) not found: \(bundleID) (\(setting) in config.jsonc)", seconds: 2.5)
            return nil
        }
        return url
    }

    private static var activating: NSWorkspace.OpenConfiguration {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        return cfg
    }

    private static func report(_ name: String) -> @Sendable (NSRunningApplication?, (any Error)?) -> Void {
        { _, error in if let error { Log.error(.app, "opening \(name) failed: \(error.localizedDescription)") } }
    }
}
