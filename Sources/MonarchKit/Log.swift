import Foundation
import MonarchCore
import os
import Synchronization

/// The app's log: every line goes to the unified log (subsystem: the app's bundle id, e.g.
/// dev.monarch.Monarch; see it in Console.app or with `log show --predicate 'subsystem ==
/// "dev.monarch.Monarch"'`), to ~/Library/Logs/<app>/<app>.log (Monarch/monarch.log, Monarch
/// Shot/monarch-shot.log; kept across crashes and restarts, rotated at 1 MB to <app>.1.log),
/// and to an in-memory buffer for the diagnostics report.
///
/// Events only, never per frame or per mouse move. No window titles (they can be private):
/// apps by name, windows by id.
public enum Log {
    public enum Category: String, CaseIterable, Sendable { case app, config, hotkeys, workspaces, gestures, focus, switcher, displays }

    public static func info(_ c: Category, _ message: @autoclosure () -> String) { write(.info, c, message()) }
    public static func notice(_ c: Category, _ message: @autoclosure () -> String) { write(.notice, c, message()) }
    public static func error(_ c: Category, _ message: @autoclosure () -> String) { write(.error, c, message()) }

    /// "Monarch", "Monarch Shot", "Monarch Displays" (Monarch outside an app bundle).
    public static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Monarch"
    /// "monarch", "monarch-shot", "monarch-displays".
    private static let fileStem = appName.lowercased().replacingOccurrences(of: " ", with: "-")
    public static var folder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/\(appName)", isDirectory: true)
    }
    public static var fileURL: URL { folder.appendingPathComponent("\(fileStem).log") }

    /// The newest lines (oldest first), for the diagnostics report.
    public static func recent() -> [String] { buffer.withLock { $0.all } }

    // MARK: Internals

    private enum Level: String { case info, notice = "note", error }

    private static let loggers: [Category: Logger] = Dictionary(uniqueKeysWithValues: Category.allCases.map {
        ($0, Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.monarch.Monarch", category: $0.rawValue))
    })
    private static let buffer = Mutex(LogBuffer(capacity: 400))
    private static let queue = DispatchQueue(label: "dev.monarch.log", qos: .utility)
    nonisolated(unsafe) private static var handle: FileHandle?     // queue only
    private static let limit: UInt64 = 1 << 20

    private static func write(_ level: Level, _ c: Category, _ message: String) {
        let logger = loggers[c]!
        switch level {
        case .info: logger.info("\(message, privacy: .public)")
        case .notice: logger.notice("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
        let line = LogFormat.line(time: timestamp(), level: level.rawValue, category: c.rawValue, message)
        buffer.withLock { $0.append(line) }
        queue.async { append(line + "\n") }
    }

    private static func timestamp() -> String {
        var t = timespec(); clock_gettime(CLOCK_REALTIME, &t)
        var tm = tm(); var secs = t.tv_sec; localtime_r(&secs, &tm)
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d.%03d", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
                      tm.tm_hour, tm.tm_min, tm.tm_sec, Int(t.tv_nsec / 1_000_000))
    }

    /// Queue only.
    private static func append(_ text: String) {
        let fm = FileManager.default
        if handle == nil {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: fileURL)
            _ = try? handle?.seekToEnd()
        }
        guard let h = handle else { return }
        if let size = try? h.offset(), LogFormat.shouldRotate(size: size, limit: limit) {
            try? h.close(); handle = nil
            let old = folder.appendingPathComponent("\(fileStem).1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: fileURL, to: old)
            append(text)
            return
        }
        // The throwing write: the old one raises an uncatchable exception on a full disk.
        do { try h.write(contentsOf: Data(text.utf8)) } catch { try? h.close(); handle = nil }
    }

    /// Waits until queued lines are written (quitting).
    public static func flush() { queue.sync { try? handle?.synchronize() } }
}
