import Darwin
import Foundation
import MonarchKit

/// Where the running app listens for the `monarch` command.
enum CommandSocket {
    static var directory: URL { AppPaths.supportFolder }
    static var path: String { directory.appendingPathComponent("monarch.sock").path }

    static func writeAll(_ fd: Int32, _ text: String) {
        var bytes = Array(text.utf8)[...]
        while !bytes.isEmpty {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { return }
            bytes = bytes.dropFirst(n)
        }
    }

    /// Reads until `stopAtNewline` or end of stream (or `limit` bytes).
    static func readAll(_ fd: Int32, stopAtNewline: Bool, limit: Int = 1 << 20) -> String {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if stopAtNewline, data.contains(10) { break }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
