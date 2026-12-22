import AppKit
import MonarchCore
import MonarchKit

/// Scrolling capture: the user has picked a region; they scroll the app under it (or let
/// Auto-scroll do it) and the pieces are stitched into one tall picture.
///
/// While it runs there is a border around the region, a small panel beside it, one
/// ScreenCaptureKit stream and, only during Auto-scroll, a 60 Hz timer. Nothing runs while
/// idle; everything is taken down the moment the capture ends.
@MainActor
final class ScrollCapture: ScrollCapturing {
    private let notice: (String) -> Void
    private var session: ScrollSession?

    init(notice: @escaping (String) -> Void) { self.notice = notice }

    var isRunning: Bool { session != nil }

    func start(rect: CGRect, displayID: CGDirectDisplayID, done: @escaping @MainActor (CGImage?, CGFloat) -> Void) {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard session == nil else { done(nil, scale); return }
        guard CGPreflightScreenCaptureAccess() else {
            notice("Allow Screen Recording for \(Log.appName) in System Settings → Privacy & Security")
            Log.notice(.displays, "scroll capture: Screen Recording not allowed")
            done(nil, scale)
            return
        }
        guard let screen, rect.intersection(screen.frame).width >= 8, rect.intersection(screen.frame).height >= 8 else {
            done(nil, scale)
            return
        }
        let s = ScrollSession(region: rect.intersection(screen.frame), screen: screen, displayID: displayID, scale: scale, notice: notice) { [weak self] image in
            self?.session = nil
            done(image, scale)
        }
        session = s
        s.begin()
    }
}

/// One capture from start to finish.
@MainActor
private final class ScrollSession {
    private let region: CGRect
    private let screen: NSScreen
    private let scale: CGFloat
    private let notice: (String) -> Void
    private var finished: (@MainActor (CGImage?) -> Void)?

    private let border: ScrollBorder
    private var hud: ScrollHUD?
    private var stream: ScrollStream?
    private var keyMonitors: [Any] = []
    private var mouseMonitor: Any?              // only while Auto-scroll runs
    private var ending = false
    private var rows = 0
    private let pixelHeight: Int

    // Auto-scroll
    private var timer: Timer?
    private var lastTick = Date()
    private var carry = 0.0
    private var lastGrowth = Date()
    private var autoStart = Date()
    private var mouseAtStart = CGPoint.zero
    private let speed: Double

    init(region: CGRect, screen: NSScreen, displayID: CGDirectDisplayID, scale: CGFloat, notice: @escaping (String) -> Void,
         finished: @escaping @MainActor (CGImage?) -> Void) {
        self.region = region
        self.screen = screen
        self.scale = scale
        self.notice = notice
        self.finished = finished
        border = ScrollBorder(region: region)
        speed = ScrollGeometry.autoScrollSpeed(regionHeight: region.height)
        let px = ScrollGeometry.pixelSize(region.size, scale: scale)
        pixelHeight = px.height
        let setup = ScrollStream.Setup(displayID: displayID, sourceRect: ScrollGeometry.sourceRect(region, displayFrame: screen.frame),
                                       pixelWidth: px.width, pixelHeight: px.height)
        stream = ScrollStream(setup: setup,
                              progress: { [weak self] rows, capped, lost in Task { @MainActor in self?.grew(rows, capped: capped, lost: lost) } },
                              failed: { [weak self] message in Task { @MainActor in self?.failed(message) } })
    }

    func begin() {
        // Windows first: the stream leaves Monarch's windows out, so it doesn't matter, but the
        // region should look "armed" the moment the user lets go of the mouse.
        border.show()
        let hud = ScrollHUD(onAuto: { [weak self] in self?.toggleAuto() },
                            onDone: { [weak self] in self?.finish(commit: true) },
                            onCancel: { [weak self] in self?.finish(commit: false) })
        hud.show(at: ScrollGeometry.panelFrame(region: region, display: screen.frame, size: hud.size))
        self.hud = hud
        installMonitors()
        stream?.start()
        Log.info(.displays, "scroll capture: started")
    }

    // MARK: Ending

    /// Done (commit) or Cancel. Everything is taken down at once; the picture is built once,
    /// after the stream has stopped and its last frame is stitched.
    /// `quiet`: the caller already told the user why, so no "nothing scrolled" on top of it.
    func finish(commit: Bool, quiet: Bool = false) {
        guard !ending else { return }
        ending = true
        stopAuto()
        for m in keyMonitors { NSEvent.removeMonitor(m) }
        keyMonitors = []
        border.close()
        hud?.close()
        hud = nil
        guard let stream else { complete(nil, commit: commit, quiet: quiet); return }
        // The stream hands the picture over exactly once, even if it never confirms it stopped.
        stream.finish(build: commit) { [weak self] image in
            Task { @MainActor in self?.complete(image, commit: commit, quiet: quiet) }
        }
    }

    private func complete(_ image: CGImage?, commit: Bool, quiet: Bool) {
        guard let done = finished else { return }
        finished = nil
        stream = nil
        // Whether anything scrolled is read off the picture itself, not off progress reports
        // that may still be on their way.
        if commit, !quiet, let image, image.height <= pixelHeight { notice("Nothing scrolled: captured as is") }
        Log.info(.displays, "scroll capture: ended, \(commit ? "\(image?.height ?? 0) px" : "cancelled")")
        done(image)
    }

    private func failed(_ message: String) {
        guard !ending else { return }
        notice(message)
        finish(commit: true, quiet: true)           // keeps what was captured; nil when nothing was
    }

    // MARK: Progress

    private func grew(_ newRows: Int, capped: Bool, lost: Bool) {
        guard !ending else { return }
        if newRows > rows { lastGrowth = Date() }
        rows = newRows
        hud?.setRows(newRows)
        hud?.setLost(lost)
        if capped {
            stopAuto()
            notice("Reached the maximum height")
        }
    }

    // MARK: Keys and mouse

    /// ⌘Return finishes, ⌘. cancels (the Mac way to say "stop"). Plain Return and Esc are not
    /// used: the global monitor hears every app, so they'd end the capture while the user types
    /// elsewhere, and the HUD never becomes key to receive them itself.
    private func installMonitors() {
        func act(_ e: NSEvent) -> Bool {
            guard e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
            switch e.keyCode {
            case 36, 76: finish(commit: true); return true      // Return, keypad Enter
            case 47: finish(commit: false); return true         // period
            default: return false
            }
        }
        // Another app is in front (the usual case): a global monitor sees the keys but can't
        // swallow them. Monarch in front: the local one does.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { _ = self.map { _ in act(e) } }
        }) { keyMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self != nil && act(e) } ? nil : e
        }) { keyMonitors.append(m) }
    }

    private func mouseMoved() {
        guard timer != nil, Date().timeIntervalSince(autoStart) > 0.3 else { return }
        let p = NSEvent.mouseLocation
        if hypot(p.x - mouseAtStart.x, p.y - mouseAtStart.y) > 30 { stopAuto() }
    }

    // MARK: Auto-scroll

    private func toggleAuto() {
        timer == nil ? startAuto() : stopAuto()
    }

    private func startAuto() {
        guard timer == nil, !ending else { return }
        autoStart = Date(); lastGrowth = autoStart; lastTick = autoStart
        carry = 0
        // Wheel events follow the real pointer on some setups, and the pointer is on the panel
        // (the user just clicked Auto-scroll): park it over the region first.
        let primary = NSScreen.screens.first?.frame.height ?? screen.frame.height
        CGWarpMouseCursorPosition(ScrollGeometry.quartzPoint(CGPoint(x: region.midX, y: region.midY), primaryHeight: primary))
        mouseAtStart = NSEvent.mouseLocation
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Moving the mouse ends Auto-scroll: the user wants control back. Watched only now.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        })
        hud?.setAutoScrolling(true)
    }

    private func stopAuto() {
        guard let t = timer else { return }
        t.invalidate()
        timer = nil
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        hud?.setAutoScrolling(false)
    }

    /// One steady step of the wheel at the region's center, or the end of the page.
    private func tick() {
        let now = Date()
        if now.timeIntervalSince(lastGrowth) > 1.0 {
            stopAuto()          // a second without new rows: the page ended
            return
        }
        let step = ScrollGeometry.scrollStep(perSecond: speed, dt: now.timeIntervalSince(lastTick), carry: &carry)
        lastTick = now
        guard step != 0 else { return }
        let primary = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let center = ScrollGeometry.quartzPoint(CGPoint(x: region.midX, y: region.midY), primaryHeight: primary)
        // Pixel units, negative = the page moves up (scrolling down), like a trackpad.
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -step, wheel2: 0, wheel3: 0)
        e?.location = center
        e?.post(tap: .cghidEventTap)
    }
}
