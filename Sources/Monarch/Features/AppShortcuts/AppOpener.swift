import AppKit

/// App shortcuts (config.jsonc "appShortcuts"): open the app, or bring it forward if it runs.
@MainActor
final class AppOpener {
    private let toast: Toast

    init(toast: Toast) { self.toast = toast }

    func open(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            Log.error(.app, "app shortcut: \(bundleID) not found")
            toast.show("App not found: \(bundleID) (appShortcuts in config.jsonc)", seconds: 2.5)
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        Log.info(.app, "app shortcut: open \(name)")
        // Running: brought forward (an app with no window open usually makes one). Not running: launched.
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
            if let error { Log.error(.app, "opening \(name) failed: \(error.localizedDescription)") }
        }
    }
}
