import AppKit
import CoreMedia
import MonarchCore
import ScreenCaptureKit

/// Pinned windows stay above the others the one way macOS allows for another app's window
/// (approach from WindowPin, public domain): Monarch shows a live copy of the window in a
/// floating panel of its own, exactly over it. The copy shows while another app is in front;
/// once the pinned window's app is in front, the real window is used and the copy steps aside.
/// Resting the mouse on the copy, or clicking it, brings the real window forward. Keys always
/// stay with the app in front.
///
/// The copy is a ScreenCaptureKit stream (Screen Recording permission): frames come only when
/// the window's content changes, and the stream runs only while the copy shows.
@MainActor
final class PinOverlays {
    private let engine: WindowEngine
    private var overlays: [CGWindowID: PinOverlay] = [:]
    private var timer: Timer?
    private var activation: NSObjectProtocol?
    /// The window, at this frame (AX, top-left), is showing where it belongs: not parked,
    /// minimized, hidden or off screen.
    var isShowing: (CGWindowID, CGRect) -> Bool = { _, _ in false }
    /// The copy was clicked, or the mouse rested on it: bring the real window forward.
    var onClick: ((CGWindowID) -> Void)?
    /// The copy was right-clicked (screen point, Cocoa coordinates): the pin menu.
    var onMenu: ((CGWindowID, NSPoint) -> Void)?

    init(engine: WindowEngine) {
        self.engine = engine
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        engine.onFocus { [unowned self] _ in refresh() }
        engine.onUpdate { [unowned self] w in if overlays[w.id] != nil { refresh() } }
    }

    /// The pinned windows: copies made for new ones, removed for the rest.
    func set(_ ids: [CGWindowID]) {
        for (id, o) in overlays where !ids.contains(id) { o.remove(); overlays[id] = nil }
        for id in ids where overlays[id] == nil {
            guard let w = engine.windows[id] else { continue }
            let o = PinOverlay(target: id, pid: w.pid)
            o.onClick = { [weak self] id in self?.onClick?(id) }
            o.onMenu = { [weak self] id, p in self?.onMenu?(id, p) }
            overlays[id] = o
        }
        if overlays.isEmpty { timer?.invalidate(); timer = nil }
        else if timer == nil {
            // Follows the window as it moves or resizes, and catches what no notification
            // reports (a workspace switch parking it, a restore finishing).
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    /// Shows each copy while its window shows and another app is in front.
    func refresh() {
        guard !overlays.isEmpty else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let allowed = WindowPreviews.allowed
        for (id, o) in overlays {
            if allowed, o.pid != front, !o.isHeld, let f = WindowList.frame(of: id), isShowing(id, f) { o.show(over: f) }
            else { o.hide() }
        }
    }

    /// Only for the copies themselves: is `p` (AX, top-left) on one that's showing?
    func covers(_ p: CGPoint) -> Bool { overlays.values.contains { $0.isVisible && $0.axFrame.contains(p) } }
}

/// One pinned window's copy.
@MainActor
final class PinOverlay: NSPanel {
    let target: CGWindowID
    let pid: pid_t
    var onClick: ((CGWindowID) -> Void)?
    var onMenu: ((CGWindowID, NSPoint) -> Void)?
    private let content = CALayer()
    private var stream: PinStream?
    /// The window's frame (AX, top-left) the copy is over.
    private(set) var axFrame: CGRect = .zero
    /// Keeps the pixel buffer whose surface is on screen, so it isn't reused under the layer.
    private var shownBuffer: CVPixelBuffer?
    /// When the copy last came on screen, and the pending hover focus.
    private var shownAt: TimeInterval = 0
    private var dwell: Timer?
    /// After a click or a rest on the copy: stays hidden while the real window comes to the
    /// front (focusing is asynchronous, and a refresh meanwhile would show it again).
    private var heldUntil: TimeInterval = 0
    var isHeld: Bool { ProcessInfo.processInfo.systemUptime < heldUntil }

    /// Hides the copy and focuses the real window.
    private func handOver() {
        heldUntil = ProcessInfo.processInfo.systemUptime + 1
        hide()
        onClick?(target)
    }
    /// How long the mouse rests on the copy before the real window is focused: passing over it
    /// on the way somewhere else doesn't count.
    private static let hoverDelay: TimeInterval = 0.2

    init(target: CGWindowID, pid: pid_t) {
        self.target = target
        self.pid = pid
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating                   // above every app's windows, below Monarch's overlays
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        content.contentsGravity = .resize
        let view = ClickView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.layer = content
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(over f: CGRect) {
        if f != axFrame {
            axFrame = f
            guard let top = NSScreen.screens.first?.frame.maxY else { return }
            setFrame(NSRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height), display: false)
            stream?.resize(f.size)
        }
        guard !isVisible else { return }
        shownAt = ProcessInfo.processInfo.systemUptime
        orderFrontRegardless()
        let s = PinStream(id: target) { [weak self] frame in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.draw(frame) } }
        }
        stream = s
        s.start(size: f.size)
    }

    func hide() {
        dwell?.invalidate(); dwell = nil
        guard isVisible else { return }
        orderOut(nil)                       // the last frame stays on the layer for next time
        stream?.stop()
        stream = nil
    }

    func remove() {
        hide()
        content.contents = nil
        shownBuffer = nil
    }

    private func draw(_ f: PinStream.Frame) {
        guard isVisible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shownBuffer = f.buffer
        content.contents = f.surface
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) { handOver() }

    override func rightMouseDown(with event: NSEvent) { onMenu?(target, NSEvent.mouseLocation) }

    /// The mouse came onto the copy: once it rests there, the real window is focused.
    /// Not when the copy itself appeared under a still mouse (e.g. ⌘Tab to another app while
    /// the mouse sat there), and not while a button is held (dragging something across it).
    override func mouseEntered(with event: NSEvent) {
        dwell?.invalidate()
        guard ProcessInfo.processInfo.systemUptime - shownAt > 0.3, NSEvent.pressedMouseButtons == 0 else { return }
        dwell = Timer.scheduledTimer(withTimeInterval: Self.hoverDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, NSEvent.pressedMouseButtons == 0,
                      self.frame.contains(NSEvent.mouseLocation) else { return }
                self.dwell = nil
                self.handOver()
            }
        }
    }

    override func mouseExited(with event: NSEvent) { dwell?.invalidate(); dwell = nil }
}

/// Takes the first click even though Monarch isn't the active app.
private final class ClickView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The capture stream behind one copy, off the main thread.
final class PinStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Frame: @unchecked Sendable { let buffer: CVPixelBuffer; let surface: IOSurfaceRef }

    private let id: CGWindowID
    private let deliver: @Sendable (Frame) -> Void
    private let queue = DispatchQueue(label: "dev.monarch.pin", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped = false
    private var scale: CGFloat = 2
    /// The latest size asked for, and the one the stream was last configured with. Updates
    /// run one at a time until they match, so neither a resize while the stream is starting
    /// nor two quick resizes can leave the copy at an older size.
    private var size: CGSize = .zero
    private var applied: CGSize = .zero
    private var updating = false

    init(id: CGWindowID, deliver: @escaping @Sendable (Frame) -> Void) {
        self.id = id
        self.deliver = deliver
    }

    func start(size: CGSize) {
        lock.withLock { self.size = size }
        Task.detached(priority: .userInitiated) { [self] in
            guard let all = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                  let window = all.windows.first(where: { $0.windowID == self.id }) else {
                Log.info(.workspaces, "pin \(self.id): ScreenCaptureKit doesn't know the window")
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale) >= 1 ? CGFloat(filter.pointPixelScale) : 2
            let s = SCStream(filter: filter, configuration: Self.configuration(size, scale), delegate: self)
            do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue) }
            catch { Log.error(.workspaces, "pin \(self.id): \(error)"); return }
            let go = self.lock.withLock { () -> Bool in
                guard !self.stopped else { return false }
                self.stream = s
                self.scale = scale
                self.applied = size
                self.updating = true
                return true
            }
            guard go else { return }
            await self.applySize()
            do { try await s.startCapture() } catch { Log.error(.workspaces, "pin \(self.id): capture didn't start: \(error)") }
        }
    }

    func resize(_ size: CGSize) {
        let go = lock.withLock { () -> Bool in
            self.size = size
            guard stream != nil, !updating else { return false }    // the running update picks it up
            updating = true
            return true
        }
        if go { Task.detached(priority: .userInitiated) { [self] in await self.applySize() } }
    }

    /// Brings the stream to the latest size, one update at a time. Called with `updating` set.
    private func applySize() async {
        while true {
            let next = lock.withLock { () -> (SCStream, CGSize, CGFloat)? in
                guard let s = stream, !stopped, size != applied else { updating = false; return nil }
                applied = size
                return (s, size, scale)
            }
            guard let (s, size, scale) = next else { return }
            try? await s.updateConfiguration(Self.configuration(size, scale))
        }
    }

    func stop() {
        let s = lock.withLock { () -> SCStream? in
            stopped = true
            defer { stream = nil }
            return stream
        }
        s?.stopCapture { _ in }
    }

    private static func configuration(_ size: CGSize, _ scale: CGFloat) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = max(1, Int(size.width * scale))
        c.height = max(1, Int(size.height * scale))
        c.captureResolution = .best
        c.scalesToFit = true
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.capturesAudio = false
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.queueDepth = 5
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        return c
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = CMSampleBufferGetImageBuffer(sb),
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        deliver(Frame(buffer: buffer, surface: surface))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.info(.workspaces, "pin \(id): capture stopped: \(error.localizedDescription)")
    }
}
