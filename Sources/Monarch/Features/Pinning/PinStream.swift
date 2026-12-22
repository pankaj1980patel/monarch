import AppKit
import CoreMedia
import MonarchCore
import ScreenCaptureKit
import Synchronization
import MonarchKit

/// The capture stream behind one copy (see `PinOverlay`), off the main thread.
final class PinStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Frame: @unchecked Sendable { let buffer: CVPixelBuffer; let surface: IOSurfaceRef }

    private let id: CGWindowID
    private let deliver: @Sendable (Frame) -> Void
    private let queue = DispatchQueue(label: "dev.monarch.pin", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped = false
    private var scale: CGFloat = 2
    /// The latest size asked for, and the one the stream was last configured with. Updates
    /// run one at a time until they match, so neither a resize while the stream is starting
    /// nor two quick resizes can leave the copy at an older size.
    private var size: CGSize = .zero
    private var applied: CGSize = .zero
    private var updating = false

    init(id: CGWindowID, deliver: @escaping @Sendable (Frame) -> Void) {
        self.id = id
        self.deliver = deliver
    }

    // MARK: Which window

    /// ScreenCaptureKit's handle on each pinned window. Asking for it means listing every
    /// window of the system, the slow part of starting a stream, so it's asked once per
    /// window (ahead of the first show, see `warm`) and kept until the pin goes.
    private struct Known: @unchecked Sendable { let window: SCWindow }
    private struct Cache { var windows: [CGWindowID: Known] = [:]; var forgets = 0 }
    private static let known = Mutex(Cache())

    private static func window(_ id: CGWindowID) async -> SCWindow? {
        let (cached, forgets) = known.withLock { ($0.windows[id], $0.forgets) }
        if let cached { return cached.window }
        guard let all = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let w = all.windows.first(where: { $0.windowID == id }) else { return nil }
        // Not kept if a pin was forgotten meanwhile: an unpinned window mustn't come back.
        known.withLock { if $0.forgets == forgets { $0.windows[id] = Known(window: w) } }
        return w
    }

    /// Looks the window up ahead of time, so the first show doesn't wait for it.
    static func warm(_ id: CGWindowID) {
        Task.detached(priority: .utility) { _ = await window(id) }
    }

    /// The pin is gone (or the window closed).
    static func forget(_ id: CGWindowID) { known.withLock { $0.windows[id] = nil; $0.forgets += 1 } }

    // MARK: Running

    func start(size: CGSize) {
        lock.withLock { self.size = size }
        Task.detached(priority: .userInitiated) { [self] in
            guard let window = await Self.window(self.id) else {
                Log.info(.workspaces, "pin \(self.id): ScreenCaptureKit doesn't know the window")
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale) >= 1 ? CGFloat(filter.pointPixelScale) : 2
            let s = SCStream(filter: filter, configuration: Self.configuration(size, scale), delegate: self)
            do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue) }
            catch { Log.error(.workspaces, "pin \(self.id): \(error)"); return }
            let go = self.lock.withLock { () -> Bool in
                guard !self.stopped else { return false }
                self.stream = s
                self.scale = scale
                self.applied = size
                self.updating = true
                return true
            }
            guard go else { return }
            await self.applySize()
            // stop() may have come while the size was being applied: nothing is running yet.
            guard !self.lock.withLock({ self.stopped }) else { return }
            do { try await s.startCapture() } catch {
                Log.error(.workspaces, "pin \(self.id): capture didn't start: \(error)")
                Self.forget(self.id)            // the cached window may be stale: look again next time
                return
            }
            // …or while it was starting: that stop() found the stream and stopped it too early
            // to count, so end it here.
            if self.lock.withLock({ self.stopped }) { try? await s.stopCapture() }
        }
    }

    func resize(_ size: CGSize) {
        let go = lock.withLock { () -> Bool in
            self.size = size
            guard stream != nil, !updating else { return false }    // the running update picks it up
            updating = true
            return true
        }
        if go { Task.detached(priority: .userInitiated) { [self] in await self.applySize() } }
    }

    /// Brings the stream to the latest size, one update at a time. Called with `updating` set.
    private func applySize() async {
        while true {
            let next = lock.withLock { () -> (SCStream, CGSize, CGFloat)? in
                guard let s = stream, !stopped, size != applied else { updating = false; return nil }
                applied = size
                return (s, size, scale)
            }
            guard let (s, size, scale) = next else { return }
            try? await s.updateConfiguration(Self.configuration(size, scale))
        }
    }

    func stop() {
        let s = lock.withLock { () -> SCStream? in
            stopped = true
            defer { stream = nil }
            return stream
        }
        s?.stopCapture { _ in }
    }

    private static func configuration(_ size: CGSize, _ scale: CGFloat) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = max(1, Int(size.width * scale))
        c.height = max(1, Int(size.height * scale))
        c.captureResolution = .best
        c.scalesToFit = true
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.capturesAudio = false
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.queueDepth = 5
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        return c
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = CMSampleBufferGetImageBuffer(sb),
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        deliver(Frame(buffer: buffer, surface: surface))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.info(.workspaces, "pin \(id): capture stopped: \(error.localizedDescription)")
    }
}
