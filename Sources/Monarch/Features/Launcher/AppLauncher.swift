import AppKit
import MonarchCore

/// The terminal actions (no default keys; bind app.terminal / app.terminal.newWindow in config.jsonc).
@MainActor
final class AppLauncher {
    private let toast: Toast

    init(toast: Toast) { self.toast = toast }

    func perform(_ action: Action, bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            Log.error(.app, "terminal app \(bundleID) not found")
            toast.show("Terminal app not found: \(bundleID) (terminalApp in config.jsonc)", seconds: 2.5)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let name = url.deletingPathExtension().lastPathComponent
        let report: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { _, error in
            if let error { Log.error(.app, "opening \(name) failed: \(error.localizedDescription)") }
        }
        if action == .newTerminalWindow {
            // Handing a terminal a folder opens a new window there (iTerm, Terminal, Ghostty…),
            // and needs no Automation permission, unlike scripting it.
            Log.info(.app, "new \(name) window")
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            NSWorkspace.shared.open([home], withApplicationAt: url, configuration: cfg, completionHandler: report)
        } else {
            // Running: brought forward (with no window open, it makes one). Not running: launched.
            Log.info(.app, "open \(name)")
            NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: report)
        }
    }
}
