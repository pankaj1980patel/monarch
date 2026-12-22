import AppKit
import MonarchCore
import MonarchKit

/// OCR for a screenshot: text and barcodes are read in one Vision pass outside the app (see
/// `TextRecognitionJob`), then copied or laid over the shot. Copying and reading in place each
/// have one job at a time: a new one replaces the one before of its kind, and closing the
/// overlay (which ends an in-place reading) never stops a copy still under way.
///
/// When the accurate read is slow, the quick read comes first: it is copied (and shown in
/// place) at once, and the accurate text replaces it when it arrives, on the clipboard only if
/// nothing else was copied in between.
@MainActor
final class ShotTextRecognizer: TextRecognizing {
    private enum Kind { case copy, inPlace }
    private var jobs: [Kind: TextRecognitionJob] = [:]

    func recognizeAndCopy(_ image: CGImage, notice: @escaping (String) -> Void) {
        // The clipboard's change count right after the quick read was copied.
        var quickCopy: Int?
        var quickText = ""
        let job = recognize(image, kind: .copy) { outcome, isFinal in
            switch outcome {
            case .code(let payload):
                guard quickCopy == nil || NSPasteboard.general.changeCount == quickCopy else { return }
                Self.copy(payload)
                let shown = payload.count > 60 ? String(payload.prefix(60)) + "…" : payload
                notice("Copied QR code: \(shown)")
                Log.info(.app, "Screenshot text: copied a code")
            case .text(_, let plain):
                let lines = plain.split(separator: "\n").count
                let copied = lines == 1 ? "Copied 1 line of text" : "Copied \(lines) lines of text"
                if !isFinal {
                    Self.copy(plain)
                    quickCopy = NSPasteboard.general.changeCount
                    quickText = plain
                    notice("\(copied) (quick read: checking it…)")
                    return
                }
                if let quickCopy {
                    // Something else was copied since, or the accurate read says the same: leave it.
                    guard NSPasteboard.general.changeCount == quickCopy, plain != quickText else {
                        if plain == quickText { notice(copied) }
                        return
                    }
                    Self.copy(plain)
                    notice("\(copied) (checked)")
                    Log.info(.app, "Screenshot text: copied \(lines) lines (quick read replaced)")
                    return
                }
                Self.copy(plain)
                notice(copied)
                Log.info(.app, "Screenshot text: copied \(lines) lines")
            case .failed:
                if quickCopy == nil { notice("Couldn't read the text in this shot") }
            case .empty:
                guard quickCopy == nil else { return }
                notice("No text found")
                Log.info(.app, "Screenshot text: nothing found")
            }
        }
        // A slow read (macOS preparing its text model) shouldn't look like nothing happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.jobs[.copy] === job, quickCopy == nil else { return }
                notice("Still reading the text: macOS is preparing its text model (up to 30 s, once)")
            }
        }
    }

    func readInPlace(_ image: CGImage, done: @escaping @MainActor (ShotText, Bool) -> Void) {
        recognize(image, kind: .inPlace, done: done)
    }

    func cancelReading() {
        jobs[.inPlace]?.cancel()
        jobs[.inPlace] = nil
    }

    /// `done` runs on the main actor (quick read, then final), and not at all when cancelled or
    /// superseded.
    @discardableResult
    private func recognize(_ image: CGImage, kind: Kind, done: @escaping @MainActor (ShotText, Bool) -> Void) -> TextRecognitionJob {
        jobs[kind]?.cancel()
        let job = TextRecognitionJob()
        jobs[kind] = job
        let box = ImageBox(image: image)
        let deliver = { @Sendable [weak self] (outcome: ShotText, isFinal: Bool) in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.jobs[kind] === job else { return }      // cancelled or superseded
                    if isFinal { self.jobs[kind] = nil }
                    done(outcome, isFinal)
                }
            }
        }
        // The job blocks for up to seconds: a dispatch thread waits for it, not a thread of the
        // Swift concurrency pool.
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = job.run(box.image, preview: { deliver($0, false) })
            if let outcome { deliver(outcome, true) }
        }
        return job
    }

    private static func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }
}
