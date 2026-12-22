import AppKit
import MonarchKit
import OCRKit
import ShotKit

// `MonarchShot --recognize-text …`: OCR in a process that exits after (see
// TextRecognitionChild). First: it never starts the app.
TextRecognitionChild.runIfRequested()
CompanionApp.exitIfAlreadyRunning()

// Menu bar agent: no Dock icon, no main window (LSUIElement is also set in Info.plist).
MainActor.assumeIsolated {
    CompanionApp.quitOnSignals()
    let app = NSApplication.shared
    let delegate = ShotApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
