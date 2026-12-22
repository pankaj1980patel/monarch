import CoreGraphics
import Foundation
import MonarchCore

struct WindowAnnouncementTests {
    /// First read timed out: tracked, not announced. The next successful read must announce it.
    func testFailedFirstReadIsAnnouncedLater() {
        var a = WindowAnnouncements()
        expect(a.needsAnnouncing(7))                               // tracked, first read failed
        a.announced(7)                                             // e.g. the focus handler read it
        expect(!a.needsAnnouncing(7))
    }

    /// Focus arrived before the 0.15 s retry: the focus handler announces it, and the retry,
    /// seeing it already known, must not be what decides (it used to skip it for good).
    func testFocusBeforeRetryStillAnnouncesOnce() {
        var a = WindowAnnouncements()
        var events: [String] = []
        // Focus handler: adopts and announces before reporting focus.
        if a.needsAnnouncing(9) { a.announced(9); events.append("upsert 9") }
        events.append("focused 9")
        // Retry 0.15 s later: already announced, nothing more.
        if a.needsAnnouncing(9) { events.append("upsert 9 again") }
        expect(events == ["upsert 9", "focused 9"])
    }

    func testRemovalOnlyForAnnouncedWindows() {
        var a = WindowAnnouncements()
        expect(!a.destroyed(3))                                    // never announced: no removal event
        a.announced(4)
        expect(a.destroyed(4) && !a.destroyed(4))                  // once
        expect(a.needsAnnouncing(4))                               // a reused id starts over
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WindowAnnouncementTests: Suite {
    static var tests: [Test<WindowAnnouncementTests>] { [
        ("testFailedFirstReadIsAnnouncedLater", WindowAnnouncementTests.testFailedFirstReadIsAnnouncedLater),
        ("testFocusBeforeRetryStillAnnouncesOnce", WindowAnnouncementTests.testFocusBeforeRetryStillAnnouncesOnce),
        ("testRemovalOnlyForAnnouncedWindows", WindowAnnouncementTests.testRemovalOnlyForAnnouncedWindows),
    ] }
}

struct DiscoveryRetryTests {
    func testBackoffThenGiveUp() {
        expect((0..<DiscoveryRetry.maxAttempts).map { DiscoveryRetry.delay(after: $0) } == [0.25, 0.5, 1, 2])
        expect(DiscoveryRetry.delay(after: DiscoveryRetry.maxAttempts) == nil)
    }

    func testResubscribeAtMostEveryTenSeconds() {
        var l = DiscoveryRetry.Limiter()
        expect(l.allow(now: 100))
        expect(!l.allow(now: 101) && !l.allow(now: 109.9))         // activations in between: skipped
        expect(l.allow(now: 110))
        expect(!l.allow(now: 115))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension DiscoveryRetryTests: Suite {
    static var tests: [Test<DiscoveryRetryTests>] { [
        ("testBackoffThenGiveUp", DiscoveryRetryTests.testBackoffThenGiveUp),
        ("testResubscribeAtMostEveryTenSeconds", DiscoveryRetryTests.testResubscribeAtMostEveryTenSeconds),
    ] }
}

struct AppLaunchWindowTests {
    func testDiscoveredWindowsAreNewOnlyForLaunchedApps() {
        expect(!AppLaunchWindows.discoveredAreNew(launchedAt: nil, now: 100))          // running before Monarch
        expect(AppLaunchWindows.discoveredAreNew(launchedAt: 100, now: 100.4))         // first discovery right after launch
        expect(AppLaunchWindows.discoveredAreNew(launchedAt: 100, now: 104))           // after the retries
        expect(!AppLaunchWindows.discoveredAreNew(launchedAt: 100, now: 200))          // far too late: existing windows
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension AppLaunchWindowTests: Suite {
    static var tests: [Test<AppLaunchWindowTests>] { [
        ("testDiscoveredWindowsAreNewOnlyForLaunchedApps", AppLaunchWindowTests.testDiscoveredWindowsAreNewOnlyForLaunchedApps),
    ] }
}
