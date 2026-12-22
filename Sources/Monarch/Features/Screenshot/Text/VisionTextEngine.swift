import CoreGraphics
import Foundation
import MonarchCore
import Vision

/// The Vision side of OCR, run only in the child process (see `TextRecognitionChild`).
enum VisionTextEngine {
    /// `.newest`: the newest accurate model (any language). `.older`: revision 2 of the accurate
    /// model, then the fast one if that fails. The parent kills a child that takes too long, so
    /// nothing here waits on a deadline.
    static func recognize(_ source: CGImage, model: TextRecognitionChild.Model) -> TextRecognitionChild.Reply {
        let image = upscaledIfSmall(source)
        var reply = TextRecognitionChild.Reply()
        let passes: [(String, VNRequestTextRecognitionLevel, Int?)] = model == .newest
            ? [("newest", .accurate, nil)]
            : [("revision 2", .accurate, 2), ("fast", .fast, nil)]      // 2: VNRecognizeTextRequestRevision2 (the constant is deprecated, the model is not)
        for (name, level, revision) in passes {
            switch perform(image, level: level, revision: revision) {
            case .success(let (items, payloads)):
                reply.items = items; reply.payloads = payloads; reply.model = name; reply.error = nil
                return reply
            case .failure(let e):
                reply.error = "\(name): \(e.localizedDescription)"
            }
        }
        return reply
    }

    private static func perform(_ image: CGImage, level: VNRequestTextRecognitionLevel, revision: Int?) -> Result<([RecognizedItem], [String]), Error> {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = level
        text.usesLanguageCorrection = true
        if let revision { text.revision = revision }
        else if level == .accurate { text.automaticallyDetectsLanguage = true }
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
