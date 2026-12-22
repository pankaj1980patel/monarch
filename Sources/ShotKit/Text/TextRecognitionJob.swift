import CoreGraphics
import CoreText
import Foundation
import MonarchCore
import MonarchKit
import OCRKit
import Synchronization

/// One recognition. Vision never runs in the app: the accurate read goes to the shared worker
/// (`OCRWorker`, Monarch OCR.app), or to a one-shot child process (`TextRecognitionChild`) in a
/// build without one. The app owns the deadlines: a worker or child that stalls is stopped.
/// The newest model is tried first, in a one-shot child, unless `OCRModelPolicy` says it doesn't
/// work on this Mac; a newest-model read that fails or stalls is followed by the older model.
///
/// When the accurate read isn't back within `quickReadAfter` (macOS compiling the model, or the
/// worker busy), a one-shot child reads with the fast model, which answers in a tenth of a
/// second even then, and `preview` gets that quick read; the accurate one replaces it.
/// `cancel` ends the wait (and stops any child). Blocking: call `run` off the main thread.
public final class TextRecognitionJob: @unchecked Sendable {        // `children`, `cancelled` and `finished` are guarded by `lock`
    private let lock = NSLock()
    private var children: [Process] = []
    private var cancelled = false
    private var finished = false

    /// Where the newest model works it answers well inside this, plus a second per 10
    /// megapixels (a 5K selection hands over 60 MB and takes longer to read): a slow big read
    /// must not count as the model failing.
    static func newestTimeout(pixels: Int) -> Double { 2.5 + Double(pixels) / 10_000_000 }
    /// The older model normally takes well under a second, but macOS compiles it on first use
    /// after each macOS update (and when it drops its copy): 30 s or more on a busy Mac. The
    /// limit is well past that; closing the overlay still ends the wait at once. `warmUp` pays
    /// the compile in the background.
    static let olderTimeout: Double = 120
    /// An accurate read with a warm model is back well inside this.
    static let quickReadAfter: Double = 0.8

    /// Once per app build and macOS build: one older-model read of a small picture with text, at
    /// background priority, so the first real read after an update isn't the one that waits for
    /// macOS to compile the model. It also starts the worker.
    public static func warmUp() {
        let key = "screenshot.ocr.warmedFor"
        let stamp = "\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") \(ProcessInfo.processInfo.operatingSystemVersionString)"
        guard UserDefaults.standard.string(forKey: key) != stamp, let image = sampleText() else { return }
        DispatchQueue.global(qos: .utility).async {
            let start = Date()
            let job = TextRecognitionJob()
            guard let pixels = TextRecognitionChild.pixels(of: image) else { return }
            // A failed read is tried once more by a new worker or child, as in `run`.
            var reply = job.readAccurate(.older, pixels: pixels, timeout: 300)
            if reply?.error != nil || reply == nil { reply = job.readAccurate(.older, pixels: pixels, timeout: 300) }
            guard let reply, reply.error == nil else {
                Log.error(.app, "Screenshot text: couldn't prepare the text model: \(reply?.notes.joined(separator: "; ") ?? "no answer")")
                return
            }
            UserDefaults.standard.set(stamp, forKey: key)
            Log.info(.app, "Screenshot text: model ready (\(Int(Date().timeIntervalSince(start) * 1000)) ms)")
        }
    }

    /// A line of black text on white, enough for Vision to load and run every stage.
    private static func sampleText() -> CGImage? {
        let w = 480, h = 64
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
        let text = NSAttributedString(string: "Monarch reads text 123", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        ctx.textPosition = CGPoint(x: 12, y: 20)
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        return ctx.makeImage()
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            for c in children where c.isRunning { c.terminate() }
        }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// The final reading; nil when cancelled. `preview` (any thread) gets the quick read when
    /// the accurate one is slow, and never after `run` has returned.
    func run(_ image: CGImage, preview: (@Sendable (ShotText) -> Void)? = nil) -> ShotText? {
        guard let pixels = TextRecognitionChild.pixels(of: image) else { return .failed }
        let quick = Mutex<ShotText?>(nil)
        if let preview {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.quickReadAfter) { [self] in
                guard !lock.withLock({ finished || cancelled }),
                      let r = runChild(.fast, pixels: pixels, timeout: 15, oneAtATime: false), r.error == nil else { return }
                let outcome = Self.outcome(of: r)
                guard case .text = outcome else { return }             // a code or nothing: wait for the real answer
                lock.withLock {
                    guard !finished, !cancelled else { return }
                    quick.withLock { $0 = outcome }
                    preview(outcome)                                  // under the lock: never after the final answer
                }
            }
        }
        let final = readAll(pixels, pixels: image.width * image.height)
        return lock.withLock { () -> ShotText? in
            finished = true
            if cancelled { return nil }
            // The accurate read failed outright: the quick read is better than nothing.
            if case .failed = final, let q = quick.withLock({ $0 }) { return q }
            return final
        }
    }

    private func readAll(_ pixels: Data, pixels count: Int) -> ShotText {
        let build = ProcessInfo.processInfo.operatingSystemVersionString
        var reply: TextRecognitionChild.Reply?
        if Self.policy.withLock({ $0.usesNewest(on: build) }) {
            // A one-shot child, not the shared worker: this try has a short limit, and running
            // out of it stops the process, which must not be the worker another read waits on.
            reply = runChild(.newest, pixels: pixels, timeout: Self.newestTimeout(pixels: count), oneAtATime: true)
            if isCancelled { return .failed }
            let worked = reply?.error == nil && reply != nil
            let gaveUp = Self.policy.withLock { p -> Bool in
                p.record(newestWorked: worked, on: build)
                return !p.usesNewest(on: build)
            }
            Self.savePolicy()
            if gaveUp { Log.error(.app, "Screenshot text: the newest text model doesn't work on this Mac: using the older one from now on") }
            if !worked { reply = nil }
        }
        // A failed revision-2 read is tried once more by a new worker or child (Vision stays
        // broken in the process that failed); only that second try may fall back to the fast model.
        for model in [TextRecognitionChild.Model.older, .olderOrFast] where reply == nil || reply?.error != nil {
            if let r = reply { for note in r.notes { Log.error(.app, "Screenshot text: \(note)") } }
            reply = readAccurate(model, pixels: pixels, timeout: Self.olderTimeout)
            if isCancelled { return .failed }
        }
        guard let reply else { return .failed }
        for note in reply.notes { Log.error(.app, "Screenshot text: \(note)") }
        if let e = reply.error {
            Log.error(.app, "Screenshot text: recognition failed: \(e)")
            return .failed
        }
        if reply.model == "fast" || reply.seconds > 3 {
            Log.info(.app, "Screenshot text: read with \(reply.model) in \(String(format: "%.1f", reply.seconds)) s")
        }
        return Self.outcome(of: reply)
    }

    private static func outcome(of reply: TextRecognitionChild.Reply) -> ShotText {
        let letters = reply.items.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
        if TextLayout.shouldUsePayload(textCharacters: letters, payloads: reply.payloads.count) {
            return .code(reply.payloads.joined(separator: "\n"))
        }
        let laid = TextLayout.layout(reply.items)
        return laid.lineCount == 0 ? .empty : .text(pieces: reply.items.map(\.placedWords), plain: laid.text)
    }

    /// The shared worker when the app has one, else a one-shot child. Nil when cancelled or no
    /// answer came.
    private func readAccurate(_ model: TextRecognitionChild.Model, pixels: Data, timeout: Double) -> TextRecognitionChild.Reply? {
        switch OCRWorker.read(pixels, model: model, timeout: timeout, isCancelled: { [self] in isCancelled }) {
        case .answer(let reply): return reply
        case .cancelled: return nil
        case .failed(let why):
            Log.error(.app, "Screenshot text: the text reader (\(model.rawValue) model): \(why)")
            return nil
        case .unavailable(let why):
            if !Self.saidNoWorker.exchange(true, ordering: .relaxed) {
                Log.info(.app, "Screenshot text: no shared text reader (\(why)): reading in a helper process per shot")
            }
            return runChild(model, pixels: pixels, timeout: timeout, oneAtATime: true)
        }
    }

    private static let saidNoWorker = Atomic<Bool>(false)

    /// One child: pixels in on stdin, a JSON reply out. Nil when it fails to start, is killed
    /// (timeout or cancel), crashes or answers nonsense. `oneAtATime`: wait for any other
    /// accurate child first (two compiling the model at once is what leaves one failing); the
    /// fast model compiles nothing and runs beside them.
    private func runChild(_ model: TextRecognitionChild.Model, pixels: Data, timeout: Double, oneAtATime serial: Bool) -> TextRecognitionChild.Reply? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let p = Process()
        p.executableURL = exe
        p.arguments = TextRecognitionChild.arguments(model)
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        // A child that dies early must not take the app down with SIGPIPE on the write.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if serial {
            while Self.oneAtATime.wait(timeout: .now() + 0.1) == .timedOut {
                if isCancelled { return nil }
            }
        }
        defer { if serial { Self.oneAtATime.signal() } }
        let started = lock.withLock { () -> Bool in
            guard !cancelled else { return false }
            do { try p.run() } catch { return false }
            children.append(p)
            return true
        }
        guard started else { return nil }

        // Write and read at once: the pipe holds only kilobytes and the picture is megabytes.
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: pixels)
            try? writer.close()
        }
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        watchdog.cancel()
        lock.withLock { children.removeAll { $0 === p } }

        guard p.terminationReason == .exit, p.terminationStatus == 0,
              let reply = try? JSONDecoder().decode(TextRecognitionChild.Reply.self, from: data) else {
            if !isCancelled {
                Log.error(.app, "Screenshot text: the \(model.rawValue)-model helper gave no answer (\(p.terminationReason == .uncaughtSignal ? "killed or crashed" : "exit \(p.terminationStatus)"))")
            }
            return nil
        }
        return reply
    }

    // MARK: Model policy

    private static let oneAtATime = DispatchSemaphore(value: 1)

    private static let policyKey = "screenshot.ocr.newestModel"
    private static let policy = Mutex<OCRModelPolicy>(loadPolicy())

    private static func loadPolicy() -> OCRModelPolicy {
        let d = UserDefaults.standard
        if let data = d.data(forKey: policyKey), let p = try? JSONDecoder().decode(OCRModelPolicy.self, from: data) { return p }
        // Before 0.2: one key naming the macOS build where the newest model failed.
        if let old = d.string(forKey: "screenshot.ocr.accurateUnusableOn") {
            d.removeObject(forKey: "screenshot.ocr.accurateUnusableOn")
            return OCRModelPolicy(osBuild: old, failures: OCRModelPolicy.limit)
        }
        return OCRModelPolicy()
    }

    private static func savePolicy() {
        if let data = try? JSONEncoder().encode(policy.withLock { $0 }) { UserDefaults.standard.set(data, forKey: policyKey) }
    }
}
