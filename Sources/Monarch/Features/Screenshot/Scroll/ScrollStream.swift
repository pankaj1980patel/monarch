import CoreGraphics
import CoreMedia
import Foundation
import MonarchCore
import ScreenCaptureKit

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

    /// Rows in the picture so far, and whether the height limit was hit. Called on the stitch queue.
    typealias Progress = @Sendable (_ rows: Int, _ capped: Bool) -> Void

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
    private var closed = false

    init(setup: Setup, progress: @escaping Progress, failed: @escaping @Sendable (String) -> Void) {
        self.setup = setup
        self.progress = progress
        self.failed = failed
        stitcher = ScrollStitcher(width: setup.pixelWidth, height: setup.pixelHeight)
    }

    func start() {
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == setup.displayID }) else {
                    failed("The display went away")
                    return
                }
                // Everything of Monarch's is left out: the border, the panel, whatever else is up.
                let me = content.applications.filter { $0.processID == getpid() }
                let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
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
            } catch {
                Log.error(.displays, "scroll capture: stream didn't start: \(error.localizedDescription)")
                failed("Couldn't start the capture")
            }
        }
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
    /// once from the stitched rows, or nil if `build` is false or nothing was captured.
    func finish(build: Bool, _ completion: @escaping @Sendable (CGImage?) -> Void) {
        let s = lock.withLock { () -> SCStream? in
            stopped = true
            defer { stream = nil }
            return stream
        }
        Task.detached(priority: .userInitiated) { [self] in
            if let s { try? await s.stopCapture() }
            queue.async { [self] in
                closed = true
                let rows = stitcher.rows
                let pixels = stitcher.takePixels()
                completion(build && rows > 0 ? Self.image(pixels, width: setup.pixelWidth, rows: rows) : nil)
            }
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

        switch stitcher.add(px, rowStride: stride) {
        case .first, .appended, .capped:
            if stitcher.rows != reportedRows || stitcher.isCapped != reportedCap {
                reportedRows = stitcher.rows
                reportedCap = stitcher.isCapped
                progress(stitcher.rows, stitcher.isCapped)
            }
        case .unchanged, .backward, .lost: break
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
