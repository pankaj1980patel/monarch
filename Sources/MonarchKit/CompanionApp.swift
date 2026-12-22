import AppKit
import MonarchCore
import ServiceManagement

/// What Monarch Shot and Monarch Displays share as small menu bar apps of their own: one copy
/// at a time, a clean quit on SIGTERM, Launch at Login, and stepping aside while Monarch runs
/// (Monarch has the same features built in: two copies would fight over the same keys and
/// the same displays).
public enum CompanionApp {
    public static let monarchBundleID = "dev.monarch.Monarch"

    /// Exits if another copy of this app is already running.
    public static func exitIfAlreadyRunning() {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me && !$0.isTerminated }
        if !others.isEmpty { exit(0) }
    }

    /// `kill` / `pkill` (SIGTERM) and a closed terminal (SIGHUP) quit normally, so the app can
    /// put things back (e.g. a dimmed display's colors).
    @MainActor public static func quitOnSignals() {
        for sig in [SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            sources.append(source)
        }
    }
    @MainActor private static var sources: [DispatchSourceSignal] = []

    /// Monarch (the window manager, with this app's feature built in) is running.
    public static var isMonarchRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: monarchBundleID).contains { !$0.isTerminated }
    }

    /// Calls `changed` with `isMonarchRunning` each time Monarch starts or quits. Watches the
    /// running-app list: NSWorkspace's launch and quit notifications skip menu bar apps like
    /// Monarch (LSUIElement). Keep the returned observation.
    @MainActor public static func observeMonarch(_ changed: @escaping @MainActor (Bool) -> Void) -> NSKeyValueObservation {
        let last = LastSeen(isMonarchRunning)
        return NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let now = isMonarchRunning
                    guard now != last.value else { return }
                    last.value = now
                    changed(now)
                }
            }
        }
    }

    /// Read and written on the main thread only.
    private final class LastSeen: @unchecked Sendable {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }
}

/// The "Launch at Login" menu item (the app itself as a login item).
@MainActor
public final class LaunchAtLogin: NSObject {
    public override init() {}

    public func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Launch at Login", action: #selector(toggle), keyEquivalent: "")
        item.target = self
        switch SMAppService.mainApp.status {
        case .enabled: item.state = .on
        case .requiresApproval: item.state = .mixed; item.toolTip = "Allow it in System Settings → General → Login Items"
        default: item.state = .off
        }
        return item
    }

    @objc private func toggle() {
        let app = SMAppService.mainApp
        do {
            if app.status == .enabled { try app.unregister() } else { try app.register() }
        } catch {
            Log.error(.app, "Launch at Login: \(error.localizedDescription)")
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}

extension NSMenuItem {
    /// Shows `shortcut` the way menus show keys (right-aligned, "⇧⌘X"). A key without a
    /// one-character name (arrows, Space) goes into the title instead.
    @MainActor public func show(_ shortcut: Shortcut?) {
        guard let shortcut else { return }
        guard shortcut.keyName.count == 1 else { title += "  " + shortcut.description; return }
        keyEquivalent = shortcut.keyName.lowercased()
        var mask: NSEvent.ModifierFlags = []
        if shortcut.modifiers & Shortcut.cmd != 0 { mask.insert(.command) }
        if shortcut.modifiers & Shortcut.shift != 0 { mask.insert(.shift) }
        if shortcut.modifiers & Shortcut.option != 0 { mask.insert(.option) }
        if shortcut.modifiers & Shortcut.control != 0 { mask.insert(.control) }
        keyEquivalentModifierMask = mask
    }

    /// The app's name and version, greyed, for the top of its menu.
    @MainActor public static func appHeader() -> NSMenuItem {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let item = NSMenuItem(title: "\(Log.appName) \(version)", action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
