import Foundation
import MonarchKit

/// ~/Library/Application Support/Monarch: config.jsonc, the command socket, the log. The build
/// script and the Homebrew cask's zap use the same folder.
enum AppPaths {
    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Monarch", isDirectory: true)
    }
}
