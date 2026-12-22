import Foundation
import MonarchCore
import MonarchKit

/// Reads and writes ~/Library/Application Support/Monarch/config.jsonc.
enum ConfigurationStore {
    static var folder: URL { AppPaths.supportFolder }
    static var url: URL { folder.appendingPathComponent("config.jsonc") }

    static func read() -> ConfigFile.Outcome {
        let url = self.url
        let o = ConfigFile.interpret(exists: FileManager.default.fileExists(atPath: url.path),
                                     data: try? Data(contentsOf: url))
        switch o {
        case .missing: save(AppConfiguration())
        case .invalid:
            let bad = url.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.copyItem(at: url, to: bad)
        case .loaded, .unreadable: break
        }
        return o
    }

    /// The configuration to use and the problem to report, if any.
    static func load() -> (AppConfiguration, error: String?) { ConfigFile.resolve(read()) }

    /// Sets only these keys in the file on disk (see `ConfigFile.patch`). False, and nothing
    /// written, when the file can't be read or isn't valid JSON.
    @discardableResult
    static func update(_ changes: [String: Any]) -> Bool {
        let url = self.url
        let exists = FileManager.default.fileExists(atPath: url.path)
        guard let data = ConfigFile.patch(exists ? try? Data(contentsOf: url) : nil, exists: exists, values: changes) else { return false }
        return write(data)
    }

    static func save(_ c: AppConfiguration) {
        guard let data = ConfigFile.fileData(c) else { return }
        write(data)
    }

    /// Writes the file. A symlinked config.jsonc (dotfiles) is written where it points, so the
    /// link stays. The previous contents are kept as config.jsonc.bak when they are a hand edit,
    /// i.e. not what Monarch itself last wrote: a few quick Settings changes then don't replace
    /// the hand-edited original with Monarch's own copy.
    nonisolated(unsafe) private static var lastWritten: Data?      // main thread only

    @discardableResult
    private static func write(_ data: Data) -> Bool {
        let target = url.resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let old = try? Data(contentsOf: target) {
            guard old != data else { return true }
            if old != lastWritten { try? old.write(to: target.appendingPathExtension("bak"), options: .atomic) }
        }
        let ok = (try? data.write(to: target, options: .atomic)) != nil
        if ok { lastWritten = data }
        return ok
    }
}
