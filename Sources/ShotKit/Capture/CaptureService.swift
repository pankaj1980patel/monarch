import AppKit
import MonarchCore
import ScreenCaptureKit
import MonarchKit

/// ScreenCaptureKit behind the overlay. The shareable content (displays, our own app to exclude)
/// is cached so the hotkey never waits for it; it is refreshed in the background.
@MainActor
final class CaptureService {
    private var content: SCShareableContent?
    private var fetchedAt = Date.distantPast
    private var fetching = false
    /// Monarch's own app, kept once any fetch listed it: it never changes while we run, so later
    /// freezes need no fetch to exclude our overlay.
    private var ownApp: SCRunningApplication?
    private static let pid = ProcessInfo.processInfo.processIdentifier

    /// All windows, not just the ones on screen: the status item's window is ours, so the
    /// very first fetch (at launch) already lists our app.
    private static func fetch() async -> SCShareableContent? {
        try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
    }

    private func store(_ fresh: SCShareableContent) {
        content = fresh
        fetchedAt = Date()
        if let me = fresh.applications.first(where: { $0.processID == Self.pid }) { ownApp = me }
    }

    /// Refreshes the cache without blocking anything. A no-op while one fetch is running.
    func refresh() {
        guard !fetching else { return }
        fetching = true
        Task { @MainActor in
            let fresh = await Self.fetch()
            fetching = false
            if let fresh { store(fresh) }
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
                if let fresh = await Self.fetch() { store(fresh) }
            }
            guard let display = content?.displays.first(where: { $0.displayID == id }) else { continue }
            if ownApp == nil, let fresh = await Self.fetch() {
                // Not listed yet (the cache predates every window of ours). The overlay is up now, so a
                // fresh list has us; excluding us keeps the dim out of the frozen picture. Once per run.
                store(fresh)
            }
            let own = ownApp.map { [$0] } ?? []         // never fails the capture when we're not listed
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
        var found = content?.windows.first(where: { Int($0.windowID) == id })
        if found == nil, let fresh = await Self.fetch() {         // a window newer than the cache
            store(fresh)
            found = fresh.windows.first(where: { Int($0.windowID) == id })
        }
        guard let window = found else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        // The cached SCWindow may predate a move or resize: take the size the filter has now.
        let size = SCShareableContent.info(for: filter).contentRect.size
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Windows on screen, front to back, for hover highlighting: normal (layer 0) windows of other
    /// apps, in Cocoa global points. Runs off the main thread. Unnamed, almost invisible windows that
    /// cover a whole display (some apps keep a click-catching layer there) are left out: they would
    /// win every hover over the real windows below.
    nonisolated static func windowList(primaryHeight: CGFloat, displayFrames: [CGRect]) -> [CaptureWindow] {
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
            let frame = CaptureGeometry.flipped(bounds, primaryHeight: primaryHeight)
            let alpha = (w[kCGWindowAlpha as String] as? Double) ?? 1
            let name = (w[kCGWindowName as String] as? String) ?? ""
            if alpha < 0.05, name.isEmpty,
               displayFrames.contains(where: { $0.intersection(frame).area >= $0.area * 0.95 }) { continue }
            result.append(CaptureWindow(id: number, frame: frame))
        }
        return result
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
