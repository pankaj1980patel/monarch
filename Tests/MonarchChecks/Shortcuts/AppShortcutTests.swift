import CoreGraphics
import Foundation
import MonarchCore

struct AppShortcutTests {
    private func config(_ json: String) throws -> AppConfiguration {
        try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8))
    }

    func testDecodeAndResolve() throws {
        let empty = try config("{}")
        expect(empty.appShortcuts.isEmpty)                             // old files: none
        let c = try config(#"{"appShortcuts": {"alt+cmd+c": "com.apple.calculator"}}"#)
        let r = c.resolvedAppShortcuts()
        expect(r.count == 1)
        expect(r.first?.app == "com.apple.calculator")
        expect(r.first?.shortcut == Shortcut("alt+cmd+c"))
        expect(c.validate().isEmpty)
    }

    func testBadEntriesReportedAndDropped() throws {
        let c = try config(#"""
        {"appShortcuts": {"alt+cmd+c": "com.apple.calculator", "nonsense+q": "x", "alt+cmd+e": " ",
                          "alt+k": "com.apple.Notes"}}
        """#)
        let p = c.validate()
        expect(p.contains { $0.contains("nonsense+q") && $0.contains("not a shortcut") })
        expect(p.contains { $0.contains("alt+cmd+e") && $0.contains("names no app") })
        expect(p.contains { $0.contains("alt+k") && $0.contains("already bound") })   // snap.left
        expect(c.resolvedAppShortcuts().map(\.key) == ["alt+cmd+c"])
        expect(c.withDefaultsForOutOfRange().appShortcuts == ["alt+cmd+c": "com.apple.calculator"])
    }

    func testSameKeyWrittenTwoWays() throws {
        let c = try config(#"{"appShortcuts": {"alt+cmd+c": "com.apple.calculator", "cmd+alt+c": "com.apple.Notes"}}"#)
        expect(c.resolvedAppShortcuts().count == 1)
        expect(c.validate().contains { $0.contains("repeats") })
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension AppShortcutTests: Suite {
    static var tests: [Test<AppShortcutTests>] { [
        ("testDecodeAndResolve", AppShortcutTests.testDecodeAndResolve),
        ("testBadEntriesReportedAndDropped", AppShortcutTests.testBadEntriesReportedAndDropped),
        ("testSameKeyWrittenTwoWays", AppShortcutTests.testSameKeyWrittenTwoWays),
    ] }
}
