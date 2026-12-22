import AppKit
import MonarchKit
import DisplaysKit

/// Monarch Displays: Monarch's display brightness as a menu bar app of its own: a slider per
/// display, Auto Brightness (every display follows the Mac), and a ☀ button on the Touch Bar.
/// It needs no permissions. Levels and the auto setting live in its UserDefaults
/// (dev.monarch.Displays); `defaults write dev.monarch.Displays touchBar -bool false` removes the
/// Touch Bar button.
///
/// While Monarch runs it has the same controls built in (in its menu) and owns the displays:
/// two apps dimming one screen would undo each other. Monarch Displays puts its displays back,
/// leaves the menu bar, and takes over again when Monarch quits.
@MainActor
final class DisplaysApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let displays = DisplayManager()
    private let login = LaunchAtLogin()
    private let toast = Toast()
    private var brightness: BrightnessController?
    private var bar: BrightnessTouchBar?
    private var menuPart: BrightnessMenu?
    private var statusItem: NSStatusItem?
    private var monarchWatch: NSKeyValueObservation?

    private var touchBarEnabled: Bool { UserDefaults.standard.object(forKey: "touchBar") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.notice(.app, "launch: \(Log.appName) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · pid \(getpid())")
        displays.onChange = { [unowned self] in brightness?.displaysChanged() }
        setUpStatusItem()
        monarchWatch = CompanionApp.observeMonarch { [unowned self] _ in sync() }
        sync()
        if CompanionApp.isMonarchRunning {
            toast.show("Monarch is running and has brightness built in: Monarch Displays takes over when it quits", seconds: 3)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopControl()
        Log.notice(.app, "quit")
        Log.flush()
    }

    /// Runs the brightness control unless Monarch (with the same controls) is running.
    private func sync() {
        statusItem?.isVisible = !CompanionApp.isMonarchRunning
        if CompanionApp.isMonarchRunning {
            guard brightness != nil else { return }
            stopControl()
            Log.info(.displays, "Monarch is running: its brightness controls are used")
        } else if brightness == nil {
            let b = BrightnessController(displays: displays)
            let bar = BrightnessTouchBar(brightness: b)
            let part = BrightnessMenu(brightness: b)
            b.onChange = { part.update(); bar.refresh() }
            if touchBarEnabled { bar.install() }
            brightness = b; self.bar = bar; menuPart = part
            Log.info(.displays, "brightness control on (\(b.screens.count) display(s))")
        }
    }

    private func stopControl() {
        brightness?.stop()                  // saves the levels, gives dimmed displays their colors back
        bar?.uninstall()
        brightness = nil; bar = nil; menuPart = nil
    }

    // MARK: Menu

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "Monarch Displays")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(.appHeader())
        menu.addItem(.separator())
        if let menuPart {
            menuPart.add(to: menu)
        } else {
            let i = NSMenuItem(title: "Monarch is running: brightness is in its menu", action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let tb = NSMenuItem(title: "Touch Bar Button", action: #selector(toggleTouchBar), keyEquivalent: "")
        tb.target = self
        tb.state = touchBarEnabled ? .on : .off
        tb.toolTip = "A ☀ button at the right end of the Touch Bar opens the same sliders (MacBook Pro with a Touch Bar)"
        menu.addItem(tb)
        menu.addItem(login.menuItem())
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Monarch Displays", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleTouchBar() {
        let on = !touchBarEnabled
        UserDefaults.standard.set(on, forKey: "touchBar")
        if on { bar?.install() } else { bar?.uninstall() }
    }
}
