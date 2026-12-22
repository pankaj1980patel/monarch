import AppKit
import MonarchCore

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

    func start(rect: CGRect, displayID: CGDirectDisplayID, done: @escaping (CGImage?, CGFloat) -> Void) {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard session == nil else { done(nil, scale); return }
        guard CGPreflightScreenCaptureAccess() else {
            notice("Allow Screen Recording for Monarch in System Settings → Privacy & Security")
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
    private var finished: ((CGImage?) -> Void)?

    private let border: ScrollBorder
    private var hud: ScrollHUD?
    private var stream: ScrollStream?
    private var monitors: [Any] = []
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
         finished: @escaping (CGImage?) -> Void) {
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
                              progress: { [weak self] rows, capped in Task { @MainActor in self?.grew(rows, capped: capped) } },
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
    func finish(commit: Bool) {
        guard !ending else { return }
        ending = true
        stopAuto()
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        border.close()
        hud?.close()
        hud = nil
        let rows = self.rows
        let flat = rows <= pixelHeight
        stream?.finish(build: commit) { [weak self] image in
            Task { @MainActor in
                guard let self else { return }
                self.stream = nil
                if commit, flat, image != nil { self.notice("Nothing scrolled: captured as is") }
                Log.info(.displays, "scroll capture: ended, \(commit ? "\(rows) px" : "cancelled")")
                let done = self.finished
                self.finished = nil
                done?(image)
            }
        }
    }

    private func failed(_ message: String) {
        guard !ending else { return }
        notice(message)
        finish(commit: rows > pixelHeight)
    }

    // MARK: Progress

    private func grew(_ newRows: Int, capped: Bool) {
        guard !ending else { return }
        if newRows > rows { lastGrowth = Date() }
        rows = newRows
        hud?.setRows(newRows)
        if capped {
            stopAuto()
            notice("Reached the maximum height")
        }
    }

    // MARK: Keys and mouse

    private func installMonitors() {
        func act(_ e: NSEvent) -> Bool {
            switch e.keyCode {
            case 36, 76: finish(commit: true); return true      // Return, keypad Enter
            case 53: finish(commit: false); return true         // Esc
            default: return false
            }
        }
        // Another app is in front (the usual case): a global monitor sees the keys but can't
        // swallow them. Monarch in front: the local one does.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { _ = self.map { _ in act(e) } }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self != nil && act(e) } ? nil : e
        }) { monitors.append(m) }
        // Moving the mouse ends Auto-scroll: the user wants control back.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }) { monitors.append(m) }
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
        hud?.setAutoScrolling(true)
    }

    private func stopAuto() {
        guard let t = timer else { return }
        t.invalidate()
        timer = nil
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
