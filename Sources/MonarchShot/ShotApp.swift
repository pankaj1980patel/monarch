import AppKit
import MonarchCore
import MonarchKit
import ShotKit

/// Monarch Shot: Monarch's screenshot tool as a menu bar app of its own. It needs Screen
/// Recording only (plus Accessibility for a scrolling capture's ⌘↩ and Auto-scroll).
///
/// Settings live in its UserDefaults (dev.monarch.Shot), set from the menu. Shortcuts default
/// to Monarch's (⌘⇧ X, ⌘⇧ 1) and are changed in Keyboard Shortcuts… (saved in the `shortcuts`
/// default: action → key text, "" for no key).
///
/// While Monarch runs it has the same tool built in (in its menu) and owns the keys: Monarch
/// Shot lets go of them and leaves the menu bar, and comes back when Monarch quits.
@MainActor
final class ShotApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let hotkeys = HotkeyManager()
    private let toast = Toast()
    private let login = LaunchAtLogin()
    private let displays = DisplayManager()
    private var statusItem: NSStatusItem?
    private var monarchWatch: NSKeyValueObservation?
    private lazy var shortcutsWindow = ShotShortcutsWindow(host: .init(
        modes: Self.modes,
        key: { [unowned self] in key(for: $0) },
        isDefault: { [unowned self] in customKeys[$0.rawValue] == nil },
        save: { [unowned self] in saveKey($0, $1) },
        pause: { [unowned self] paused in paused ? hotkeys.suspend() : applyKeys() }))
    private lazy var shots = ScreenshotController.standard(settings: settings, notice: { [unowned self] in toast.show($0, seconds: 1.6) })

    private static let modes: [(Action, String)] = [
        (.screenshotRegion, "Capture Region or Window"), (.screenshotWindow, "Capture Window"),
        (.screenshotScreen, "Capture Screen to Clipboard"), (.screenshotText, "Copy Text from Screen"),
        (.screenshotScroll, "Scrolling Capture"), (.screenshotPin, "Pin a Region"),
    ]

    // MARK: Settings (UserDefaults)

    private let defaults = UserDefaults.standard
    private enum Key {
        static let folder = "folder", format = "format", thumbnail = "thumbnail", copyOnSelect = "copyOnSelect", shortcuts = "shortcuts"
    }

    private var folderURL: URL {
        let path = (defaults.string(forKey: Key.folder) ?? "").trimmingCharacters(in: .whitespaces)
        return URL(fileURLWithPath: path.isEmpty ? NSHomeDirectory() + "/Pictures/Screenshots" : (path as NSString).expandingTildeInPath,
                   isDirectory: true)
    }

    private var settings: ScreenshotSettings {
        ScreenshotSettings(folder: folderURL,
                           format: ScreenshotFileFormat(rawValue: defaults.string(forKey: Key.format) ?? "") ?? .png,
                           showThumbnail: defaults.object(forKey: Key.thumbnail) as? Bool ?? true,
                           copyOnSelect: defaults.bool(forKey: Key.copyOnSelect))
    }

    /// Keys picked in Keyboard Shortcuts…: action → key text ("" for no key).
    private var customKeys: [String: String] {
        defaults.dictionary(forKey: Key.shortcuts) as? [String: String] ?? [:]
    }

    /// A mode's key: the one picked, else Monarch's default; nil for none.
    private func key(for a: Action) -> Shortcut? {
        Shortcut(customKeys[a.rawValue] ?? a.defaultShortcut)
    }

    /// Each capture mode with its shortcut.
    private var bindings: [(Action, Shortcut)] {
        Self.modes.compactMap { a, _ in key(for: a).map { (a, $0) } }
    }

    /// Saves a mode's key (text, "" for none, nil for the default) and registers the keys again.
    /// Answers why the new key won't work, or nil.
    private func saveKey(_ a: Action, _ text: String?) -> String? {
        var keys = customKeys
        keys[a.rawValue] = text
        defaults.set(keys, forKey: Key.shortcuts)
        Log.info(.hotkeys, "\(a.rawValue) → \(text.map { $0.isEmpty ? "no key" : $0 } ?? "default")")
        applyKeys()
        if let r = hotkeys.registrations[a], !r.ok {
            return "Another app is using \(r.shortcut.description), so it won't work until that app lets go of it. Pick another key, or quit that app."
        }
        return nil
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.notice(.app, "launch: \(Log.appName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · pid \(getpid())")
        hotkeys.install()
        hotkeys.handler = { [unowned self] action, _ in
            if let mode = CaptureMode(action: action) { shots.perform(mode) }
        }
        displays.onChange = { [unowned self] in shots.displaysChanged() }
        setUpStatusItem()
        monarchWatch = CompanionApp.observeMonarch { [unowned self] _ in applyKeys() }
        applyKeys()
        if CompanionApp.isMonarchRunning {
            toast.show("Monarch is running and has screenshots built in: Monarch Shot takes over when it quits", seconds: 3)
        }
        _ = shots                                   // overlay panels made now, so the first capture is instant
        // After an update, let macOS compile the text model before the first ⌘⇧ 1 needs it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { TextRecognitionJob.warmUp() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        shots.flushClipboard()                      // a lazily copied shot must outlive the app
        hotkeys.unregisterAll()
        Log.notice(.app, "quit")
        Log.flush()
    }

    /// The keys are this app's unless Monarch (with the same tool built in) is running.
    private func applyKeys() {
        statusItem?.isVisible = !CompanionApp.isMonarchRunning
        if CompanionApp.isMonarchRunning {
            hotkeys.unregisterAll()
            Log.info(.hotkeys, "Monarch is running: its screenshot keys are used")
            return
        }
        hotkeys.register(bindings)
        Log.info(.hotkeys, "screenshot keys registered: \(hotkeys.registrations.values.filter(\.ok).map { "\($0.shortcut)" }.sorted().joined(separator: ", "))")
        let failed = hotkeys.registrations.filter { !$0.value.ok }.map { "\($0.value.shortcut)" }
        if !failed.isEmpty { Log.error(.hotkeys, "another app holds \(failed.joined(separator: ", "))") }
    }

    // MARK: Menu

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Monarch Shot")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(.appHeader())
        menu.addItem(.separator())
        for (a, title) in Self.modes {
            let i = item(title, #selector(capture(_:)))
            i.show(hotkeys.registrations[a].flatMap { $0.ok ? $0.shortcut : nil })
            i.representedObject = a.rawValue
            menu.addItem(i)
        }
        let taken = Self.modes.compactMap { hotkeys.registrations[$0.0] }.filter { !$0.ok }.map(\.shortcut.description)
        if !taken.isEmpty { menu.addItem(info("Another app holds \(taken.joined(separator: ", "))")) }
        menu.addItem(.separator())
        menu.addItem(item("Close All Pinned Shots", #selector(closePins)))
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(item("Allow Screen Recording…", #selector(allowScreenRecording)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Keyboard Shortcuts…", #selector(showShortcuts)))
        menu.addItem(settingsItem())
        menu.addItem(login.menuItem())
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Monarch Shot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func settingsItem() -> NSMenuItem {
        let s = settings
        let root = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(item("Save to: \((s.folder.path as NSString).abbreviatingWithTildeInPath)…", #selector(chooseFolder)))
        let formats = NSMenuItem(title: "Format", action: nil, keyEquivalent: "")
        let fmenu = NSMenu()
        for f in ScreenshotFileFormat.allCases {
            let i = item(f.rawValue.uppercased(), #selector(setFormat(_:)))
            i.representedObject = f.rawValue
            i.state = f == s.format ? .on : .off
            fmenu.addItem(i)
        }
        formats.submenu = fmenu
        sub.addItem(formats)
        sub.addItem(item("Open Screenshots Folder", #selector(openFolder)))
        sub.addItem(.separator())
        let thumb = item("Show Thumbnail After Capture", #selector(toggleThumbnail))
        thumb.state = s.showThumbnail ? .on : .off
        sub.addItem(thumb)
        let copy = item("Copy on Select (no toolbar)", #selector(toggleCopyOnSelect))
        copy.state = s.copyOnSelect ? .on : .off
        sub.addItem(copy)
        root.submenu = sub
        return root
    }

    @objc private func capture(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let a = Action(rawValue: raw), let mode = CaptureMode(action: a) else { return }
        // After the menu has closed, so it isn't in the frozen picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [unowned self] in shots.perform(mode) }
    }

    @objc private func closePins() { shots.closeAllPins() }

    @objc private func showShortcuts() { shortcutsWindow.show() }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folderURL)
    }

    @objc private func allowScreenRecording() {
        if !CGRequestScreenCaptureAccess(),
           let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(u)
        }
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folderURL
        panel.prompt = "Save Here"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defaults.set(url.path, forKey: Key.folder)
        shots.update(settings: settings)
    }

    @objc private func setFormat(_ sender: NSMenuItem) {
        defaults.set(sender.representedObject as? String, forKey: Key.format)
        shots.update(settings: settings)
    }

    @objc private func toggleThumbnail() {
        defaults.set(!settings.showThumbnail, forKey: Key.thumbnail)
        shots.update(settings: settings)
    }

    @objc private func toggleCopyOnSelect() {
        defaults.set(!settings.copyOnSelect, forKey: Key.copyOnSelect)
        shots.update(settings: settings)
    }

    private func item(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    private func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }
}
