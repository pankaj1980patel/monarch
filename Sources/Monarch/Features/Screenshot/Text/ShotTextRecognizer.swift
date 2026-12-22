import AppKit
import MonarchCore
import Synchronization

/// OCR for a screenshot: text and barcodes are read in one Vision pass off the main thread, then
/// the text (or a QR code's payload) goes to the clipboard. A new request cancels the one before.
@MainActor
final class ShotTextRecognizer: TextRecognizing {
    private var current: Job?

    init() {}

    func recognizeAndCopy(_ image: CGImage, notice: @escaping (String) -> Void) {
        recognize(image) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .code(let payload):
                copy(payload)
                let shown = payload.count > 60 ? String(payload.prefix(60)) + "…" : payload
                notice("Copied QR code: \(shown)")
                Log.info(.app, "Screenshot text: copied a code")
            case .text(let text, let lines, _):
                copy(text)
                notice(lines == 1 ? "Copied 1 line of text" : "Copied \(lines) lines of text")
                Log.info(.app, "Screenshot text: copied \(lines) lines")
            case .failed: notice("Couldn't read the text in this shot")
            case .empty:
                notice("No text found")
                Log.info(.app, "Screenshot text: nothing found")
            }
        }
    }

    func readInPlace(_ image: CGImage, done: @escaping @MainActor (ShotText) -> Void) {
        recognize(image) { outcome in
            switch outcome {
            case .code(let payload): done(.code(payload))
            case .text(let text, let lines, let pieces):
                Log.info(.app, "Screenshot text: \(lines) lines to select in place")
                done(.text(pieces: pieces, plain: text))
            case .failed: done(.failed)
            case .empty: done(.empty)
            }
        }
    }

    /// One recognition at a time: a new one cancels the one before. `done` runs on the main
    /// actor, and not at all when cancelled.
    private func recognize(_ image: CGImage, done: @escaping @MainActor (Outcome) -> Void) {
        current?.cancel()
        let job = Job()
        current = job
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { job.run(image) }.value
            guard let self, self.current === job else { return }      // superseded
            self.current = nil
            if let outcome { done(outcome) }
        }
    }

    private func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    enum Outcome: Sendable {
        case code(String)
        case text(String, lines: Int, pieces: [[RecognizedWord]])
        case empty
        case failed
    }

    /// One recognition, done by a child process (see `TextHelper`), so Vision's models never
    /// stay in Monarch's memory. `cancel` ends the child.
    final class Job: @unchecked Sendable {        // `child` and `cancelled` are guarded by `lock`
        private let lock = NSLock()
        private var child: Process?
        private var cancelled = false

        /// The newest accurate model failed or stalled in a child: later children use the older one. Kept
        /// across restarts for this macOS build (each try costs 1.5 s); a macOS update tries again.
        static let accurateUnusable = Atomic<Bool>(UserDefaults.standard.string(forKey: unusableKey) == osBuild)
        private static let unusableKey = "screenshot.ocr.accurateUnusableOn"
        private static var osBuild: String { ProcessInfo.processInfo.operatingSystemVersionString }
        /// A child that hasn't answered by then is ended (Vision normally takes well under 2 s).
        static let childTimeout: Double = 20

        func cancel() {
            lock.withLock { cancelled = true; child?.terminate() }
        }

        private var isCancelled: Bool { lock.withLock { cancelled } }

        /// Nil when cancelled.
        func run(_ image: CGImage) -> Outcome? {
            guard let exe = Bundle.main.executableURL else { return .failed }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("monarch-ocr-\(UUID().uuidString).pixels")
            defer { try? FileManager.default.removeItem(at: file) }        // screen content: never left behind
            guard TextHelper.writePixels(image, to: file) else { return .failed }

            let p = Process()
            p.executableURL = exe
            p.arguments = [TextHelper.flag, file.path] + (Self.accurateUnusable.load(ordering: .relaxed) ? [TextHelper.olderModelFlag] : [])
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            let started = lock.withLock { () -> Bool in
                guard !cancelled else { return false }
                do { try p.run() } catch { return false }
                child = p
                return true
            }
            guard started else { return isCancelled ? nil : .failed }
            let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.childTimeout, execute: watchdog)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            watchdog.cancel()
            lock.withLock { child = nil }
            if isCancelled { return nil }

            guard let reply = try? JSONDecoder().decode(TextHelper.Reply.self, from: data) else {
                Log.error(.app, "Screenshot text: the OCR helper gave no answer (exit \(p.terminationStatus))")
                return .failed
            }
            if reply.accurateUnusable, !Self.accurateUnusable.exchange(true, ordering: .relaxed) {
                UserDefaults.standard.set(Self.osBuild, forKey: Self.unusableKey)
                Log.error(.app, "Screenshot text: the newest accurate model doesn't work on this Mac: using the older one from now on")
            }
            if let e = reply.error {
                Log.error(.app, "Screenshot text: recognition failed: \(e)")
                return .failed
            }
            let items = reply.items.map { RecognizedItem(text: $0.t, x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
            let letters = items.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
            if TextLayout.shouldUsePayload(textCharacters: letters, payloads: reply.payloads.count) {
                return .code(reply.payloads.joined(separator: "\n"))
            }
            let laid = TextLayout.layout(items)
            let pieces = reply.items.map { i in
                (i.wd ?? []).isEmpty ? [RecognizedWord(text: i.t, x: i.x, y: i.y, width: i.w, height: i.h)]
                                     : (i.wd ?? []).map { RecognizedWord(text: $0.t, x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
            }
            return laid.lineCount == 0 ? .empty : .text(laid.text, lines: laid.lineCount, pieces: pieces)
        }
    }
}
