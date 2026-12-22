import AppKit
import MonarchCore
import MonarchKit

/// OCR for a screenshot: text and barcodes are read in one Vision pass in a child process (see
/// `TextRecognitionJob`), then copied or laid over the shot. Copying and reading in place each
/// have one job at a time: a new one replaces the one before of its kind, and closing the
/// overlay (which ends an in-place reading) never stops a copy still under way.
@MainActor
final class ShotTextRecognizer: TextRecognizing {
    private enum Kind { case copy, inPlace }
    private var jobs: [Kind: TextRecognitionJob] = [:]

    func recognizeAndCopy(_ image: CGImage, notice: @escaping (String) -> Void) {
        let job = recognize(image, kind: .copy) { outcome in
            switch outcome {
            case .code(let payload):
                Self.copy(payload)
                let shown = payload.count > 60 ? String(payload.prefix(60)) + "…" : payload
                notice("Copied QR code: \(shown)")
                Log.info(.app, "Screenshot text: copied a code")
            case .text(_, let plain):
                Self.copy(plain)
                let lines = plain.split(separator: "\n").count
                notice(lines == 1 ? "Copied 1 line of text" : "Copied \(lines) lines of text")
                Log.info(.app, "Screenshot text: copied \(lines) lines")
            case .failed: notice("Couldn't read the text in this shot")
            case .empty:
                notice("No text found")
                Log.info(.app, "Screenshot text: nothing found")
            }
        }
        // A slow read (macOS preparing its text model) shouldn't look like nothing happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.jobs[.copy] === job else { return }
                notice("Still reading the text: macOS is preparing its text model (up to 30 s, once)")
            }
        }
    }

    func readInPlace(_ image: CGImage, done: @escaping @MainActor (ShotText) -> Void) {
        recognize(image, kind: .inPlace, done: done)
    }

    func cancelReading() {
        jobs[.inPlace]?.cancel()
        jobs[.inPlace] = nil
    }

    /// `done` runs on the main actor, and not at all when cancelled or superseded.
    @discardableResult
    private func recognize(_ image: CGImage, kind: Kind, done: @escaping @MainActor (ShotText) -> Void) -> TextRecognitionJob {
        jobs[kind]?.cancel()
        let job = TextRecognitionJob()
        jobs[kind] = job
        let box = ImageBox(image: image)
        // The job blocks on the child for up to seconds: a dispatch thread waits for it, not a
        // thread of the Swift concurrency pool.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = job.run(box.image)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.jobs[kind] === job else { return }      // cancelled or superseded
                    self.jobs[kind] = nil
                    if let outcome { done(outcome) }
                }
            }
        }
        return job
    }

    private static func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }
}
