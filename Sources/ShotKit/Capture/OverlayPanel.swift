import AppKit
import MonarchCore
import MonarchKit

/// What an overlay reports to the controller.
enum OverlayCommit {
    case action(ScreenshotAction)
    /// Window mode: this window was clicked.
    case window(CaptureWindow)
    /// Text picked on the shot to copy.
    case copyRecognized(String)
    /// A QR (or other) code's payload, found with next to no text around it.
    case copyCode(String)
}

/// A borderless panel over one display. Non-activating (the app you were in keeps focus) but it
/// can be key, so Esc, Return and the tool keys reach the overlay.
@MainActor
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Never nudged below the menu bar: the overlay covers the whole display.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))     // above the menu bar and every floating panel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}
