import CoreGraphics
import Foundation
import Synchronization
import Vision

/// OCR in a short-lived child process: `Monarch --recognize-text <pixels file> [--older-model]`.
///
/// Vision keeps its text models loaded in the process that used them: one recognition left
/// Monarch 60–80 MB bigger for good. Run in a child, that memory goes back to macOS the moment
/// the child exits, and Monarch itself never loads Vision at all.
///
/// The picture is handed over as raw pixels in a private temporary file (no PNG encoding):
/// a 16-byte header (width, height, bytes per row, "MOCR"), then 32-bit BGRA rows. The child
/// prints one JSON `Reply` and exits.
enum TextHelper {
    struct Word: Codable, Sendable { var t: String; var x, y, w, h: Double }
    /// One observation (usually a line), with its words' boxes for selecting text in place.
    struct Item: Codable, Sendable { var t: String; var x, y, w, h: Double; var wd: [Word]? }
    struct Reply: Codable, Sendable {
        var items: [Item] = []
        var payloads: [String] = []
        /// The newest accurate model failed or stalled here: the next runs should pass --older-model.
        var accurateUnusable = false
        var error: String?
    }

    static let flag = "--recognize-text"
    static let olderModelFlag = "--older-model"
    private static let magic: UInt32 = 0x4D4F_4352      // "MOCR"

    /// In the child: does the work and exits. Returns at once in a normal launch.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return }
        var reply = Reply()
        if let image = readPixels(URL(fileURLWithPath: args[i + 1])) {
            reply = Engine.recognize(image, skipNewest: args.contains(olderModelFlag))
        } else {
            reply.error = "couldn't read the picture"
        }
        if let data = try? JSONEncoder().encode(reply) { FileHandle.standardOutput.write(data) }
        exit(0)        // also ends an accurate pass still running past its deadline
    }

    // MARK: Pixels file

    /// Writes `image` as raw BGRA, readable only by this user.
    static func writePixels(_ image: CGImage, to url: URL) -> Bool {
        let w = image.width, h = image.height, row = w * 4
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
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
        guard ok else { return false }
        return FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    static func readPixels(_ url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 16 else { return nil }
        let (w, h, row, m) = data.withUnsafeBytes { r in
            (Int(r.load(fromByteOffset: 0, as: UInt32.self)), Int(r.load(fromByteOffset: 4, as: UInt32.self)),
             Int(r.load(fromByteOffset: 8, as: UInt32.self)), r.load(fromByteOffset: 12, as: UInt32.self))
        }
        guard m == magic, w > 0, h > 0, row >= w * 4, data.count >= 16 + row * h,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: data.subdata(in: 16..<(16 + row * h)) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Recognition (child only)

    enum Engine {
        /// Where the newest accurate model works it answers in well under this. On some Macs (an
        /// M2 on macOS 27.2) it recompiles for a minute or more and then fails with an e5rt error
        /// on every later run (Live Text too). Revision 2 of the accurate model still works there,
        /// just as fast and nearly as good; the fast model is the last resort.
        static let accurateDeadline: Double = 1.5

        static func recognize(_ source: CGImage, skipNewest: Bool) -> Reply {
            let image = upscaledIfSmall(source)
            var reply = Reply()
            var passes: [(VNRequestTextRecognitionLevel, Int?, Double?)] = [(.accurate, VNRecognizeTextRequestRevision2, 8), (.fast, nil, nil)]
            if !skipNewest { passes.insert((.accurate, nil, accurateDeadline), at: 0) }
            for (i, (level, revision, deadline)) in passes.enumerated() {
                switch perform(image, level: level, revision: revision, deadline: deadline) {
                case .done(let items, let payloads):
                    reply.items = items; reply.payloads = payloads; reply.error = nil
                    return reply
                case .unusable(let why):
                    if revision == nil, level == .accurate { reply.accurateUnusable = true }
                    if i == passes.count - 1 { reply.error = why }
                }
            }
            return reply
        }

        private enum Pass { case done([Item], [String]), unusable(String) }

        /// The requests and the result, across the worker thread.
        private final class Box: @unchecked Sendable {
            let text = VNRecognizeTextRequest()
            let codes = VNDetectBarcodesRequest()
            var error: Error?
            init(_ level: VNRequestTextRecognitionLevel, revision: Int?) {
                text.recognitionLevel = level
                text.usesLanguageCorrection = true
                if let revision { text.revision = revision }
                else if level == .accurate { text.automaticallyDetectsLanguage = true }
            }
        }

        private static func perform(_ image: CGImage, level: VNRequestTextRecognitionLevel, revision: Int?, deadline: Double?) -> Pass {
            let box = Box(level, revision: revision)
            let work = { @Sendable in
                do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([box.text, box.codes]) }
                catch { box.error = error }
            }
            if let deadline {
                let finished = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .userInitiated).async { work(); finished.signal() }
                if finished.wait(timeout: .now() + deadline) == .timedOut {
                    box.text.cancel(); box.codes.cancel()
                    return .unusable("took over \(deadline) s")
                }
            } else {
                work()
            }
            if let e = box.error { return .unusable(e.localizedDescription) }
            guard let results = box.text.results else { return .unusable("returned nothing") }
            let items = results.compactMap { o -> Item? in
                guard let top = o.topCandidates(1).first else { return nil }
                let b = o.boundingBox
                return Item(t: top.string, x: b.minX, y: b.minY, w: b.width, h: b.height, wd: words(of: top, in: b))
            }
            var payloads: [String] = []
            for c in box.codes.results ?? [] {
                if let p = c.payloadStringValue, !p.isEmpty, !payloads.contains(p) { payloads.append(p) }
            }
            return .done(items, payloads)
        }

        /// Each run of non-space characters with its box; a word Vision can't place gets its share
        /// of the line's box.
        private static func words(of c: VNRecognizedText, in line: CGRect) -> [Word] {
            let s = c.string
            let total = max(s.count, 1)
            var out: [Word] = []
            var i = s.startIndex
            while i < s.endIndex {
                guard !s[i].isWhitespace else { i = s.index(after: i); continue }
                var j = i
                while j < s.endIndex, !s[j].isWhitespace { j = s.index(after: j) }
                let b: CGRect
                if let box = try? c.boundingBox(for: i..<j)?.boundingBox, box.width > 0, box.height > 0 {
                    b = box
                } else {
                    let a = Double(s.distance(from: s.startIndex, to: i)) / Double(total)
                    let n = Double(s.distance(from: i, to: j)) / Double(total)
                    b = CGRect(x: line.minX + a * line.width, y: line.minY, width: n * line.width, height: line.height)
                }
                out.append(Word(t: String(s[i..<j]), x: b.minX, y: b.minY, w: b.width, h: b.height))
                i = j
            }
            return out
        }

        /// Small captures read far better at twice the size.
        private static func upscaledIfSmall(_ image: CGImage) -> CGImage {
            guard image.height < 600, image.width > 0, image.width < 4000,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: image.width * 2, height: image.height * 2,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return image }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width * 2, height: image.height * 2))
            return ctx.makeImage() ?? image
        }
    }
}
