import CoreGraphics
import CoreText
import Foundation
import MonarchCore
import Synchronization
import MonarchKit

/// One recognition, run by child processes (see `TextRecognitionChild`), so Vision's models never
/// stay in Monarch's memory. Monarch owns the deadlines: a child that stalls is killed, not left
/// running. The newest model is tried first unless `OCRModelPolicy` says it doesn't work on this
/// Mac; a newest-model child that fails, stalls or crashes is followed by one with the older model.
/// `cancel` ends whichever child is running. Blocking: call `run` off the main thread.
public final class TextRecognitionJob: @unchecked Sendable {        // `child` and `cancelled` are guarded by `lock`
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false

    /// Where the newest model works it answers well inside this, child start-up included, plus
    /// a second per 10 megapixels (a 5K selection hands over 60 MB and takes longer to read): a
    /// slow big read must not count as the model failing.
    static func newestTimeout(pixels: Int) -> Double { 2.5 + Double(pixels) / 10_000_000 }
    /// The older model normally takes well under a second, but macOS compiles it for each new
    /// build of Monarch (and each macOS update) on first use: 30 s on an M2. A 30 s limit killed
    /// that first read every time, so the limit is well past it; closing the overlay still ends
    /// it at once. `warmUp` pays the compile in the background after an update.
    static let olderTimeout: Double = 120

    /// Once per Monarch build and macOS build: one older-model read of a small picture with
    /// text, at background priority, so the first real read after an update isn't the one that
    /// waits for macOS to compile the model.
    public static func warmUp() {
        let key = "screenshot.ocr.warmedFor"
        let stamp = "\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") \(ProcessInfo.processInfo.operatingSystemVersionString)"
        guard UserDefaults.standard.string(forKey: key) != stamp, let image = sampleText() else { return }
        DispatchQueue.global(qos: .utility).async {
            let start = Date()
            let job = TextRecognitionJob()
            guard let pixels = TextRecognitionChild.pixels(of: image) else { return }
            // A failed read is tried once more in a new child, as in `run`.
            var reply = job.runChild(.older, pixels: pixels, timeout: 300)
            if reply?.error != nil || reply == nil { reply = job.runChild(.older, pixels: pixels, timeout: 300) }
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
        lock.withLock { cancelled = true; child?.terminate() }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Nil when cancelled.
    func run(_ image: CGImage) -> ShotText? {
        guard let pixels = TextRecognitionChild.pixels(of: image) else { return .failed }
        let build = ProcessInfo.processInfo.operatingSystemVersionString
        var reply: TextRecognitionChild.Reply?
        if Self.policy.withLock({ $0.usesNewest(on: build) }) {
            reply = runChild(.newest, pixels: pixels, timeout: Self.newestTimeout(pixels: image.width * image.height))
            if isCancelled { return nil }
            let worked = reply?.error == nil && reply != nil
            let gaveUp = Self.policy.withLock { p -> Bool in
                p.record(newestWorked: worked, on: build)
                return !p.usesNewest(on: build)
            }
            Self.savePolicy()
            if gaveUp { Log.error(.app, "Screenshot text: the newest text model doesn't work on this Mac: using the older one from now on") }
            if !worked { reply = nil }
        }
        // A failed revision-2 read is tried once more in a new child (the failed one's Vision
        // state stays broken); only that second child may fall back to the fast model.
        for model in [TextRecognitionChild.Model.older, .olderOrFast] where reply == nil || reply?.error != nil {
            if let r = reply { for note in r.notes { Log.error(.app, "Screenshot text: \(note)") } }
            reply = runChild(model, pixels: pixels, timeout: Self.olderTimeout)
            if isCancelled { return nil }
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

        let letters = reply.items.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
        if TextLayout.shouldUsePayload(textCharacters: letters, payloads: reply.payloads.count) {
            return .code(reply.payloads.joined(separator: "\n"))
        }
        let laid = TextLayout.layout(reply.items)
        return laid.lineCount == 0 ? .empty : .text(pieces: reply.items.map(\.placedWords), plain: laid.text)
    }

    /// One child: pixels in on stdin, a JSON reply out. Nil when it fails to start, is killed
    /// (timeout or cancel), crashes or answers nonsense.
    private func runChild(_ model: TextRecognitionChild.Model, pixels: Data, timeout: Double) -> TextRecognitionChild.Reply? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let p = Process()
        p.executableURL = exe
        p.arguments = TextRecognitionChild.arguments(model)
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        // A child that dies early must not take Monarch down with SIGPIPE on the write.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // One child at a time: two preparing the model at once is what leaves one of them
        // failing. A read made during the warm-up waits for it (and then is quick).
        while Self.oneAtATime.wait(timeout: .now() + 0.1) == .timedOut {
            if isCancelled { return nil }
        }
        let started = lock.withLock { () -> Bool in
            guard !cancelled else { return false }
            do { try p.run() } catch { return false }
            child = p
            return true
        }
        guard started else { Self.oneAtATime.signal(); return nil }
        defer { Self.oneAtATime.signal() }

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
        lock.withLock { child = nil }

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
