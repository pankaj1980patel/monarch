import AppKit
import MonarchKit

/// The panel behind Monarch's full-screen overlays (overview, App Exposé) and its sheets:
/// borderless panels can't normally become key; this one can, without activating Monarch, so
/// the overlay takes the keyboard while the app underneath stays frontmost.
final class OverlayKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Another window took the keyboard (a click on another app, Spotlight, …).
    var onResignKey: (() -> Void)?
    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// `defer: false` makes the window exist now (prewarm) instead of at the first show.
    init(shadow: Bool = false, deferred: Bool = false) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: deferred)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = shadow
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    /// The dark blur behind an overlay. Layer-backed from the start: switching it on during the
    /// first show (the interactive zoom needs the layer) made the first open come up blank.
    static func makeBlur(material: NSVisualEffectView.Material = .fullScreenUI) -> NSVisualEffectView {
        let blur = NSVisualEffectView()
        blur.material = material
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        return blur
    }

    /// True if no window of Monarch's has the keyboard: the key moved to another app. Checked a
    /// moment after `onResignKey`, because the key may only be moving to another panel of ours
    /// (the overview has one per display) or to one of our sheets.
    @MainActor static var keyLeftMonarch: Bool { !NSApp.windows.contains { $0.isKeyWindow } }
}
