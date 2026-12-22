import CoreGraphics
import Foundation
import MonarchCore

/// The log kept for diagnostics reports.
struct LogTests {
    func testBufferKeepsTheNewestLinesInOrder() {
        var b = LogBuffer(capacity: 3)
        for i in 1...2 { b.append("\(i)") }
        expect(b.all == ["1", "2"])
        for i in 3...7 { b.append("\(i)") }
        expect(b.all == ["5", "6", "7"] && b.count == 3)
    }

    func testLineFormatIsOneLine() {
        let l = LogFormat.line(time: "2026-11-26 08:00:00.000", level: "error", category: "workspaces", "a\nb")
        expect(l == "2026-11-26 08:00:00.000 error [workspaces] a ⏎ b")
        expect(LogFormat.line(time: "t", level: "info", category: "app", "x") == "t info  [app] x")
    }

    func testRotation() {
        expect(!LogFormat.shouldRotate(size: 1000, limit: 1 << 20))
        expect(LogFormat.shouldRotate(size: 1 << 20, limit: 1 << 20))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension LogTests: Suite {
    static var tests: [Test<LogTests>] { [
        ("testBufferKeepsTheNewestLinesInOrder", LogTests.testBufferKeepsTheNewestLinesInOrder),
        ("testLineFormatIsOneLine", LogTests.testLineFormatIsOneLine),
        ("testRotation", LogTests.testRotation),
    ] }
}
