import CoreGraphics
import Foundation
import MonarchCore
import MonarchKit

/// OCR in a short-lived child process: `Monarch --recognize-text --model newest|older|olderOrFast`.
///
/// Vision keeps its text models loaded in the process that used them: one recognition left
/// Monarch 60–80 MB bigger for good. Run in a child, that memory goes back to macOS the moment
/// the child exits; Monarch itself links Vision but never loads its models.
///
/// The picture goes in on stdin as raw pixels (no encoding, and nothing on disk to leave behind):
/// a 16-byte header (width, height, bytes per row, "MOCR"), then 32-bit BGRA rows. The child
/// prints one JSON `Reply` on stdout and exits.
public enum TextRecognitionChild {
    struct Reply: Codable, Sendable {
        var items: [RecognizedItem] = []
        var payloads: [String] = []
        /// The model that read it, for the log ("newest", "revision 2", "fast").
        var model = ""
        var error: String?
        /// Passes that failed before the one that answered, for the log.
        var notes: [String] = []
        /// How long the pass that answered took.
        var seconds: Double = 0
    }

    enum Model: String, Sendable { case newest, older, olderOrFast }

    static let flag = "--recognize-text"
    private static let modelFlag = "--model"
    private static let magic: UInt32 = 0x4D4F_4352      // "MOCR"
    /// Bigger than any display: a header asking for more is not ours.
    private static let maxSide = 32_768

    static func arguments(_ model: Model) -> [String] { [flag, modelFlag, model.rawValue] }

    /// In the child: does the work and exits. Returns at once in a normal launch.
    public static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.contains(flag) else { return }
        let model = args.firstIndex(of: modelFlag).flatMap { i in i + 1 < args.count ? Model(rawValue: args[i + 1]) : nil } ?? .older
        var reply = Reply()
        if let image = readPixels(from: .standardInput) {
            reply = VisionTextEngine.recognize(image, model: model)
        } else {
            reply.error = "couldn't read the picture"
        }
        if let data = try? JSONEncoder().encode(reply) { FileHandle.standardOutput.write(data) }
        exit(0)
    }

    // MARK: Pixels

    /// `image` as the raw pixels the child reads.
    static func pixels(of image: CGImage) -> Data? {
        let w = image.width, h = image.height, row = w * 4
        guard w > 0, h > 0, w <= maxSide, h <= maxSide, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = Data(count: 16 + row * h)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            let header = base.assumingMemoryBound(to: UInt32.self)
            header[0] = UInt32(w); header[1] = UInt32(h); header[2] = UInt32(row); header[3] = magic
            guard let ctx = CGContext(data: base + 16, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }

    static func readPixels(from handle: FileHandle) -> CGImage? {
        guard let head = read(handle, count: 16) else { return nil }
        let (w, h, row, m) = head.withUnsafeBytes { r in
            (Int(r.load(fromByteOffset: 0, as: UInt32.self)), Int(r.load(fromByteOffset: 4, as: UInt32.self)),
             Int(r.load(fromByteOffset: 8, as: UInt32.self)), r.load(fromByteOffset: 12, as: UInt32.self))
        }
        guard m == magic, w > 0, h > 0, w <= maxSide, h <= maxSide, row >= w * 4, row <= w * 4 + 64,
              let body = read(handle, count: row * h),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: body as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Exactly `count` bytes, or nil at an early end.
    private static func read(_ handle: FileHandle, count: Int) -> Data? {
        var out = Data(capacity: count)
        while out.count < count {
            guard let chunk = try? handle.read(upToCount: count - out.count), !chunk.isEmpty else { return nil }
            out.append(chunk)
        }
        return out
    }
}
