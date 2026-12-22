import AppKit

/// Accessibility: Reduce Motion and VoiceOver announcements for Monarch's own panels.
enum Motion {
    /// System Settings → Accessibility → Display → Reduce motion.
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Fade length to use: none with Reduce Motion.
    static func fade(_ seconds: Double) -> Double { reduced ? 0 : seconds }

    /// Speaks `text` with VoiceOver (no-op without it): the panels are non-activating, so
    /// VoiceOver wouldn't otherwise notice them.
    @MainActor static func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

extension NSWindow {
    /// Shows the window fully opaque, also when a fade-out is still running: setting
    /// `alphaValue` directly doesn't stop an `animator()` fade, which would carry on to 0 and
    /// leave the window up but invisible. A zero-length animation replaces the running one.
    func showOpaque() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            animator().alphaValue = 1
        }
        alphaValue = 1
        orderFrontRegardless()
    }
}
