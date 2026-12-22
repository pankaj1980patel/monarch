import CoreGraphics
import Foundation
import Vision

/// The Vision side of OCR, run only in a child process or the shared worker, never in an app.
enum VisionTextEngine {
    private struct Pass {
        let name: String
        let level: VNRequestTextRecognitionLevel
        let revision: Int?
    }

    /// `.newest`: the newest accurate model (any language). `.older`: revision 2 of the accurate
    /// model only. `.olderOrFast`: revision 2, then the fast model, which reads far worse, as a
    /// last resort. A revision-2 read that fails (it can, right after macOS prepared the model)
    /// fails again at once in the same process, so Monarch retries in a new child rather than
    /// here (the worker exits after a failed read for the same reason). Each failed pass is
    /// noted in the reply for the app's log. The app gives up on a read that takes too long,
    /// so nothing here waits on a deadline.
    static func recognize(_ source: CGImage, model: TextRecognitionChild.Model) -> TextRecognitionChild.Reply {
        let image = upscaledIfSmall(source)
        var reply = TextRecognitionChild.Reply()
        // 2: VNRecognizeTextRequestRevision2 (the constant is deprecated, the model is not).
        let revision2 = Pass(name: "revision 2", level: .accurate, revision: 2)
        let passes: [Pass] = switch model {
        case .newest: [Pass(name: "newest", level: .accurate, revision: nil)]
        case .older: [revision2]
        case .olderOrFast: [revision2, Pass(name: "fast", level: .fast, revision: nil)]
        case .fast: [Pass(name: "fast", level: .fast, revision: nil)]
        }
        for pass in passes {
            let start = Date()
            let result = perform(image, pass)
            let took = String(format: "%.1f s", Date().timeIntervalSince(start))
            switch result {
            case .success(let (items, payloads)):
                reply.items = items; reply.payloads = payloads; reply.model = pass.name; reply.error = nil
                reply.seconds = Date().timeIntervalSince(start)
                return reply
            case .failure(let e):
                reply.error = "\(pass.name): \(e.localizedDescription)"
                reply.notes.append("\(pass.name) failed after \(took): \(e.localizedDescription)")
            }
        }
        return reply
    }

    private static func perform(_ image: CGImage, _ pass: Pass) -> Result<([RecognizedItem], [String]), Error> {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = pass.level
        text.usesLanguageCorrection = true
        if let revision = pass.revision { text.revision = revision }
        else if pass.level == .accurate { text.automaticallyDetectsLanguage = true }
        let codes = VNDetectBarcodesRequest()
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, codes]) }
        catch { return .failure(error) }
        let items = (text.results ?? []).compactMap { o -> RecognizedItem? in
            guard let top = o.topCandidates(1).first else { return nil }
            let b = o.boundingBox
            return RecognizedItem(text: top.string, x: b.minX, y: b.minY, width: b.width, height: b.height, words: words(of: top, in: b))
        }
        var payloads: [String] = []
        for c in codes.results ?? [] {
            if let p = c.payloadStringValue, !p.isEmpty, !payloads.contains(p) { payloads.append(p) }
        }
        return .success((items, payloads))
    }

    /// Each run of non-space characters with its box; a word Vision can't place gets its share
    /// of the line's box.
    private static func words(of c: VNRecognizedText, in line: CGRect) -> [RecognizedWord] {
        let s = c.string
        let total = Double(max(s.count, 1))
        var out: [RecognizedWord] = []
        var i = s.startIndex
        var offset = 0
        while i < s.endIndex {
            guard !s[i].isWhitespace else { i = s.index(after: i); offset += 1; continue }
            var j = i, n = 0
            while j < s.endIndex, !s[j].isWhitespace { j = s.index(after: j); n += 1 }
            let b: CGRect
            if let box = try? c.boundingBox(for: i..<j)?.boundingBox, box.width > 0, box.height > 0 {
                b = box
            } else {
                b = CGRect(x: line.minX + Double(offset) / total * line.width, y: line.minY,
                           width: Double(n) / total * line.width, height: line.height)
            }
            out.append(RecognizedWord(text: String(s[i..<j]), x: b.minX, y: b.minY, width: b.width, height: b.height))
            i = j
            offset += n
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
