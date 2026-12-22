import AppKit
import ScreenCaptureKit
import MonarchKit

/// Live window pictures for App Exposé, from ScreenCaptureKit.
///
/// Monarch captures the screen here, only while App Exposé opens with `appExposePreviews` on,
/// and for the live copies of pinned windows (`PinOverlays`). It needs Screen Recording permission; without it nothing is captured
/// and App Exposé shows title cards. Pictures are taken each time it opens, at the size they're
/// drawn, and the latest one of each window is kept in memory (never on disk) until the window closes.
enum WindowPreviews {
    /// Screen Recording is allowed (no prompt).
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Asks for Screen Recording once per launch (macOS shows its prompt only the first time,
    /// and afterwards only System Settings can change it).
    @MainActor static func requestOnce() {
        guard !asked else { return }
        asked = true
        _ = CGRequestScreenCaptureAccess()
    }
    @MainActor private static var asked = false

    /// Opens System Settings at Privacy & Security › Screen Recording.
    @MainActor static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// A captured picture (CGImage crosses from the capture tasks to the main actor).
    struct Picture: @unchecked Sendable { let image: CGImage }

    /// Most windows captured at once: each capture holds a window-sized bitmap and a
    /// WindowServer round trip, and an app with dozens of windows shouldn't start them all.
    private static let maxConcurrent = 4

    /// Captures `ids`, a few at a time; each picture is delivered on the main actor as it arrives.
    /// `longestSide(id)` gives the longest side, in pixels, to capture that window at.
    /// Windows ScreenCaptureKit doesn't know (minimized, another user's) are skipped.
    /// `done` runs on the main actor once every capture has finished or failed. Cancelling the
    /// returned task stops the rest, and neither `each` nor `done` runs after that.
    @discardableResult
    static func capture(_ ids: [CGWindowID], longestSide: @escaping @Sendable (CGWindowID) -> CGFloat,
                        each: @escaping @MainActor @Sendable (CGWindowID, Picture) -> Void,
                        done: @escaping @MainActor @Sendable () -> Void = {}) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            guard !ids.isEmpty else { await MainActor.run { done() }; return }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                  !Task.isCancelled else {
                if !Task.isCancelled { await MainActor.run { done() } }
                return
            }
            let wanted = Set(ids)
            let windows = content.windows.filter { wanted.contains($0.windowID) }
            await withTaskGroup(of: Void.self) { group in
                var next = windows.makeIterator()
                func add() {
                    guard let w = next.next() else { return }
                    nonisolated(unsafe) let window = w
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        let id = window.windowID
                        let f = window.frame
                        guard f.width > 1, f.height > 1 else { return }
                        let filter = SCContentFilter(desktopIndependentWindow: window)
                        let scale = min(CGFloat(filter.pointPixelScale), longestSide(id) / max(f.width, f.height))
                        let cfg = SCStreamConfiguration()
                        cfg.width = max(1, Int((f.width * scale).rounded()))
                        cfg.height = max(1, Int((f.height * scale).rounded()))
                        cfg.showsCursor = false
                        cfg.ignoreShadowsSingleWindow = true
                        cfg.capturesAudio = false
                        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
                              !Task.isCancelled else { return }
                        let picture = Picture(image: img)
                        await MainActor.run { each(id, picture) }
                    }
                }
                for _ in 0..<maxConcurrent { add() }
                // Each finished capture makes room for the next window.
                while await group.next() != nil {
                    if Task.isCancelled { group.cancelAll(); break }
                    add()
                }
            }
            if !Task.isCancelled { await MainActor.run { done() } }
        }
    }
}
