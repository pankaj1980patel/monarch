import AppKit
import MonarchCore
import ScreenCaptureKit

/// ScreenCaptureKit behind the overlay. The shareable content (displays, our own app to exclude)
/// is cached so the hotkey never waits for it; it is refreshed in the background.
@MainActor
final class CaptureService {
    private var content: SCShareableContent?
    private var fetchedAt = Date.distantPast
    private var fetching = false

    /// Refreshes the cache without blocking anything. A no-op while one fetch is running.
    func refresh() {
        guard !fetching else { return }
        fetching = true
        Task { @MainActor in
            let fresh = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            fetching = false
            if let fresh { content = fresh; fetchedAt = Date() }
        }
    }

    /// Called on every hotkey: refreshes in the background when the cache is old, so the next
    /// press (or a plugged-in display) is covered.
    func refreshIfStale() {
        if content == nil || Date().timeIntervalSince(fetchedAt) > 30 { refresh() }
    }

    /// The display as it is now, without Monarch's own windows, at `pixelSize`. Nil when it fails.
    func captureDisplay(_ id: CGDirectDisplayID, pixelSize: CGSize) async -> CGImage? {
        for attempt in 0..<2 {
            if attempt == 1 || content == nil {
                // A display the cache doesn't know (just plugged in): fetch once, then retry.
                if let fresh = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) {
                    content = fresh; fetchedAt = Date()
                }
            }
            guard var content, let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let pid = ProcessInfo.processInfo.processIdentifier
            var own = content.applications.filter { $0.processID == pid }
            if own.isEmpty {
                // The cache was taken while Monarch had no window on screen, so it doesn't list us. Our overlay
                // is up now: a fresh list has us, and excluding us keeps the dim out of the frozen picture.
                if let fresh = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) {
                    self.content = fresh; fetchedAt = Date(); content = fresh
                    own = fresh.applications.filter { $0.processID == pid }
                }
            }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int(pixelSize.width)
            config.height = Int(pixelSize.height)
            config.showsCursor = false
            config.captureResolution = .best
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                return image
            }
        }
        return nil
    }

    /// One window on its own (even where other windows cover it), without its shadow. Nil when the
    /// window is gone or capture fails; the caller then crops the frozen display instead.
    func captureWindow(id: Int, scale: CGFloat) async -> CGImage? {
        guard let fresh = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = fresh.windows.first(where: { Int($0.windowID) == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((window.frame.width * scale).rounded()))
        config.height = max(1, Int((window.frame.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Windows on screen, front to back, for hover highlighting: normal (layer 0) windows of other
    /// apps, in Cocoa global points. Runs off the main thread.
    nonisolated static func windowList(primaryHeight: CGFloat) -> [CaptureWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var result: [CaptureWindow] = []
        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let number = w[kCGWindowNumber as String] as? Int,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width >= 20, bounds.height >= 20 else { continue }
            result.append(CaptureWindow(id: number, frame: CaptureGeometry.flipped(bounds, primaryHeight: primaryHeight)))
        }
        return result
    }
}
