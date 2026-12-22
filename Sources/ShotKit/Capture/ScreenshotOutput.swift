import AppKit
import ImageIO
import MonarchCore
import UniformTypeIdentifiers
import MonarchKit

/// Pixels in, files and clipboard out. Everything here is cheap to call or runs off the main thread.
enum ScreenshotOutput {

    /// A real copy of `rect` (pixels, top-left origin) from `image`. `cropping(to:)` alone would keep
    /// the whole frozen display alive for as long as the copy lives (the clipboard holds it a while).
    /// Opaque, in the source's color space, so no color conversion happens.
    static func copyCrop(_ image: CGImage, pixelRect rect: CGRect) -> CGImage? {
        guard let cropped = image.cropping(to: rect) else { return nil }
        let w = cropped.width, h = cropped.height
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return cropped }
        ctx.interpolationQuality = .none
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? cropped
    }

    /// `image` scaled down to fit `maxPixels` on its longer side (never up).
    static func downscaled(_ image: CGImage, maxPixels: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxPixels else { return image }
        let k = CGFloat(maxPixels) / CGFloat(longest)
        let w = max(1, Int(CGFloat(image.width) * k)), h = max(1, Int(CGFloat(image.height) * k))
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// Encoded bytes of `image`. `scale` becomes the DPI, so Preview shows it at point size.
    static func encode(_ image: CGImage, type: UTType, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, properties(for: type, scale: scale))
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func properties(for type: UTType, scale: CGFloat) -> CFDictionary {
        var p: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if type == .jpeg || type == .heic { p[kCGImageDestinationLossyCompressionQuality] = 0.9 }
        if type == .tiff { p[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] }   // LZW
        return p as CFDictionary
    }

    static func type(for format: ScreenshotFileFormat) -> UTType {
        switch format {
        case .png: .png
        case .jpeg: .jpeg
        case .heic:
            // Falls back to PNG where the Mac can't encode HEIC.
            (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(UTType.heic.identifier) == true ? .heic : .png
        }
    }

    /// Writes `image` into `folder` (created if missing) under a fresh "Screenshot ... .png" name.
    static func write(_ image: CGImage, scale: CGFloat, folder: URL, format: ScreenshotFileFormat) throws -> URL {
        let type = type(for: format)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = CaptureGeometry.uniqueName(
            CaptureGeometry.screenshotFileName(date: Date(), ext: type.preferredFilenameExtension ?? "png"),
            exists: { fm.fileExists(atPath: folder.appendingPathComponent($0).path) })
        let url = folder.appendingPathComponent(name)
        // JPEG has no alpha: transparent pixels would turn black.
        let source = type == .jpeg && hasAlpha(image) ? flattenedOnWhite(image) : image
        guard let data = encode(source, type: type, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    private static func flattenedOnWhite(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// Where unsaved shots go when the thumbnail needs a file to open or drag.
    static var tempFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(Log.appName) Screenshots", isDirectory: true)
    }

    /// Removes temp shots older than an hour (called once at startup, never on a timer or per shot).
    static func cleanTemp() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: tempFolder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for f in files {
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < cutoff { try? fm.removeItem(at: f) }
        }
    }
}

/// The clipboard side of a copy: the picture is encoded only when an app actually pastes it (PNG
/// and TIFF are both offered), so the confirm key never waits for an encoder.
final class LazyImageProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var image: CGImage?
    let scale: CGFloat

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }

    /// The picture, until the pasteboard lets go of us.
    var pending: CGImage? { lock.withLock { image } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard let image = pending else { return }
        let ut: UTType = type == .tiff ? .tiff : .png
        if let data = ScreenshotOutput.encode(image, type: ut, scale: scale) { item.setData(data, forType: type) }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        lock.withLock { image = nil }
    }
}
