import CoreGraphics
import CoreMedia
import Foundation
import MonarchCore
import ScreenCaptureKit
import MonarchKit

/// The frames of a scrolling capture: one ScreenCaptureKit stream of the region, stitched on
/// its own queue, off the main thread. Only the growing picture and the last frame's summary
/// are kept, so memory stays near the size of the final image.
final class ScrollStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Setup: Sendable {
        let displayID: CGDirectDisplayID
        /// The region inside the display, points, origin top-left.
        let sourceRect: CGRect
        let pixelWidth: Int
        let pixelHeight: Int
    }

    /// Rows in the picture so far, whether the height limit was hit, and whether the latest frame
    /// could not be matched (the user is scrolling too fast). Called on the stitch queue, when any
    /// of the three changes.
    typealias Progress = @Sendable (_ rows: Int, _ capped: Bool, _ lost: Bool) -> Void

    /// How long to wait for the stream to stop before building the picture anyway.
    private static let stopTimeout = 3.0

    /// What a lookup of the displays found, kept for the next capture: asking ScreenCaptureKit
    /// costs a noticeable delay before the first frame.
    private final class Known: @unchecked Sendable {
        static let shared = Known()
        private let lock = NSLock()
        private var displays: [CGDirectDisplayID: SCDisplay] = [:]
        private var me: SCRunningApplication?

        func find(_ id: CGDirectDisplayID) -> (display: SCDisplay, me: SCRunningApplication?)? {
            lock.withLock { displays[id].map { ($0, me) } }
        }
        func store(_ content: SCShareableContent) {
            lock.withLock {
                displays = Dictionary(content.displays.map { ($0.displayID, $0) }, uniquingKeysWith: { $1 })
                if let mine = content.applications.first(where: { $0.processID == getpid() }) { me = mine }
            }
        }
        func forget() { lock.withLock { displays = [:]; me = nil } }
    }

    private let setup: Setup
    private let progress: Progress
    private let failed: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "dev.monarch.scroll.stitch", qos: .userInitiated)

    // Stream state, under the lock (touched from the main thread and the start task).
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped = false

    // Stitch state, on `queue` only.
    private var stitcher: ScrollStitcher
    private var lastChecksum: UInt64 = 0
    private var haveChecksum = false
    private var reportedRows = 0
    private var reportedCap = false
    private var reportedLost = false
    private var closed = false
    private var delivered = false

    init(setup: Setup, progress: @escaping Progress, failed: @escaping @Sendable (String) -> Void) {
        self.setup = setup
        self.progress = progress
        self.failed = failed
        stitcher = ScrollStitcher(width: setup.pixelWidth, height: setup.pixelHeight)
    }

    func start() {
        Task.detached(priority: .userInitiated) { [self] in
            do {
                // Only with Monarch's own app known too: without it the HUD and border would be
                // stitched into the picture, so look it up again.
                if let known = Known.shared.find(setup.displayID), known.me != nil {
                    do { try await run(display: known.display, me: known.me); return }
                    catch { Known.shared.forget() }         // the displays changed since: ask again
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == setup.displayID }) else {
                    failed("The display went away")
                    return
                }
                Known.shared.store(content)
                try await run(display: display, me: content.applications.first { $0.processID == getpid() })
            } catch {
                Log.error(.displays, "scroll capture: stream didn't start: \(error.localizedDescription)")
                failed("Couldn't start the capture")
            }
        }
    }

    private func run(display: SCDisplay, me: SCRunningApplication?) async throws {
        // Everything of Monarch's is left out: the border, the panel, whatever else is up.
        let filter = SCContentFilter(display: display, excludingApplications: me.map { [$0] } ?? [], exceptingWindows: [])
        let s = SCStream(filter: filter, configuration: configuration(), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        let go = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            stream = s
            return true
        }
        guard go else { return }
        try await s.startCapture()
        // Ended while it was starting: stop it now, nobody else will.
        if lock.withLock({ stopped }) { try? await s.stopCapture() }
    }

    private func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.sourceRect = setup.sourceRect
        c.width = setup.pixelWidth
        c.height = setup.pixelHeight
        c.scalesToFit = false
        c.captureResolution = .best
        c.showsCursor = false
        c.capturesAudio = false
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.queueDepth = 3
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        return c
    }

    /// Stops the stream, then (once the last frame is stitched) hands over the picture built
    /// once from the stitched rows, or nil if `build` is false or nothing was captured. Runs
    /// `completion` exactly once; if the stream never confirms it stopped, after `stopTimeout`.
    func finish(build: Bool, _ completion: @escaping @Sendable (CGImage?) -> Void) {
        let s = lock.withLock { () -> SCStream? in
            stopped = true
            defer { stream = nil }
            return stream
        }
        // Both paths run on `queue`, so `delivered` needs no lock.
        let deliver: @Sendable () -> Void = { [self] in
            guard !delivered else { return }
            delivered = true
            closed = true
            let rows = stitcher.rows
            let pixels = stitcher.takePixels()
            completion(build && rows > 0 ? Self.image(pixels, width: setup.pixelWidth, rows: rows) : nil)
        }
        queue.asyncAfter(deadline: .now() + Self.stopTimeout, execute: deliver)
        Task.detached(priority: .userInitiated) { [self] in
            if let s { try? await s.stopCapture() }
            queue.async(execute: deliver)
        }
    }

    // MARK: Frames

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !closed,
              let info = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = CMSampleBufferGetImageBuffer(sb),
              CVPixelBufferGetWidth(buffer) == setup.pixelWidth, CVPixelBufferGetHeight(buffer) == setup.pixelHeight,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
        let px = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt32.self), count: stride * setup.pixelHeight)

        // Most frames are the same picture again: a sparse fingerprint settles that cheaply.
        let sum = ScrollStitcher.quickChecksum(px, width: setup.pixelWidth, height: setup.pixelHeight, rowStride: stride)
        if haveChecksum, sum == lastChecksum { return }
        haveChecksum = true
        lastChecksum = sum

        let lost: Bool
        switch stitcher.add(px, rowStride: stride) {
        case .lost: lost = true
        case .first, .appended, .capped, .reanchored, .unchanged, .backward: lost = false
        }
        if stitcher.rows != reportedRows || stitcher.isCapped != reportedCap || lost != reportedLost {
            reportedRows = stitcher.rows
            reportedCap = stitcher.isCapped
            reportedLost = lost
            progress(stitcher.rows, stitcher.isCapped, lost)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { self.stream = nil }
        if !lock.withLock({ stopped }) {
            Log.error(.displays, "scroll capture: stream stopped: \(error.localizedDescription)")
            failed("The capture stopped")
        }
    }

    // MARK: The picture

    /// One CGImage over the stitched pixels, without copying them: the provider owns the array.
    private static func image(_ pixels: [UInt32], width: Int, rows: Int) -> CGImage? {
        final class Box { let pixels: [UInt32]; init(_ p: [UInt32]) { pixels = p } }
        let box = Box(pixels)
        let info = Unmanaged.passRetained(box)
        // The array is never changed again and the box keeps it alive until the provider is released.
        let base: UnsafeRawPointer? = box.pixels.withUnsafeBytes { $0.baseAddress }
        guard let base, let provider = CGDataProvider(dataInfo: info.toOpaque(), data: base, size: width * rows * 4, releaseData: { i, _, _ in
            if let i { Unmanaged<AnyObject>.fromOpaque(i).release() }
        }) else { info.release(); return nil }
        return CGImage(width: width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
