import AppKit
import MonarchKit

CompanionApp.exitIfAlreadyRunning()

// Menu bar agent: no Dock icon, no main window (LSUIElement is also set in Info.plist).
MainActor.assumeIsolated {
    CompanionApp.quitOnSignals()
    let app = NSApplication.shared
    let delegate = DisplaysApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
