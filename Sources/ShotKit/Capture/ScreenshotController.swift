import AppKit
import MonarchCore
import MonarchKit

/// Screenshot capture, start to finish: overlay, frozen capture, selection, copy / save, thumbnail.
///
/// Speed rests on three things: one overlay panel per display exists from the start (a hotkey only
/// orders them in), the overlay shows the live screen under a dim at once while ScreenCaptureKit
/// grabs the frozen picture in parallel, and the clipboard gets a lazily encoded picture (nothing
/// is encoded until an app pastes). Nothing runs while the overlay is closed.
@MainActor
public final class ScreenshotController {
    private struct Display {
        let panel: OverlayPanel
        let view: SelectionOverlayView
        let frame: CGRect
    }

    private var settings: ScreenshotSettings
    private let annotations: AnnotationSessionMaking
    private let pinner: ImagePinning
    private let text: TextRecognizing
    private let scroll: ScrollCapturing
    private let notice: (String) -> Void
    private let record: (String, Double) -> Void

    private let service = CaptureService()
    private let thumbnail = ScreenshotThumbnail()
    private var displays: [Display] = []
    private var open = false
    /// Bumped whenever an overlay opens or closes, so late results of an old one are ignored.
    private var generation = 0
    private var startedAt: UInt64 = 0
    private var frozenLanded = 0
    private var pending: (view: SelectionOverlayView, commit: OverlayCommit)?
    /// Displays whose frozen capture failed while others worked.
    private var failedDisplays = Set<ObjectIdentifier>()
    private var shotID = 0

    /// The clipboard's lazy picture, kept alive until the pasteboard moves on.
    private var provider: LazyImageProvider?
    private var providerChangeCount = 0

    public var isOpen: Bool { open }

    /// The controller with Shot's own parts: the annotation tools, pins, OCR and scrolling
    /// capture. `notice` shows a short message (copied, saved, couldn't read); `record` gets
    /// timings for the app's performance stats, if it keeps them.
    public static func standard(settings: ScreenshotSettings, notice: @escaping (String) -> Void,
                                record: @escaping (String, Double) -> Void = { _, _ in }) -> ScreenshotController {
        ScreenshotController(settings: settings, annotations: Annotator(), pinner: ShotPinner(notice: notice),
                             text: ShotTextRecognizer(), scroll: ScrollCapture(notice: notice),
                             notice: notice, record: record)
    }

    init(settings: ScreenshotSettings, annotations: AnnotationSessionMaking, pinner: ImagePinning,
         text: TextRecognizing, scroll: ScrollCapturing, notice: @escaping (String) -> Void,
         record: @escaping (String, Double) -> Void) {
        self.settings = settings
        self.annotations = annotations
        self.pinner = pinner
        self.text = text
        self.scroll = scroll
        self.notice = notice
        self.record = record
        buildDisplays()
        service.refresh()
        Task.detached(priority: .utility) { ScreenshotOutput.cleanTemp() }
    }

    public func update(settings: ScreenshotSettings) { self.settings = settings }

    /// Displays plugged, unplugged or rearranged: new panels, fresh content cache.
    public func displaysChanged() {
        if open { close() }
        buildDisplays()
        service.refresh()
    }

    public func cancel() { if open { close() } }

    /// The menu's "Close All Pinned Shots".
    public func closeAllPins() { pinner.closeAll() }

    /// App quitting: encode the clipboard picture now, or it would vanish with us.
    public func flushClipboard() {
        let pb = NSPasteboard.general
        guard let provider, let image = provider.pending, pb.changeCount == providerChangeCount else { return }
        let scale = provider.scale
        pb.clearContents()
        if let png = ScreenshotOutput.encode(image, type: .png, scale: scale) { pb.setData(png, forType: .png) }
        if let tiff = ScreenshotOutput.encode(image, type: .tiff, scale: scale) { pb.setData(tiff, forType: .tiff) }
        self.provider = nil
    }

    // MARK: Starting

    public func perform(_ mode: CaptureMode) {
        if open { cancel(); return }
        if scroll.isRunning { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            notice("Allow \(Log.appName) in System Settings > Privacy & Security > Screen Recording, then try again")
            Log.notice(.app, "screenshot: Screen Recording not allowed")
            return
        }
        service.refreshIfStale()
        if mode == .screen { captureScreen(startedAt: t0); return }

        if !displaysMatchScreens { buildDisplays() }
        guard !displays.isEmpty else { return }
        open = true
        generation += 1
        startedAt = t0
        frozenLanded = 0
        pending = nil
        failedDisplays = []
        let gen = generation

        let mouse = NSEvent.mouseLocation
        let keyIndex = displays.firstIndex { $0.frame.contains(mouse) } ?? 0
        for (i, d) in displays.enumerated() {
            d.view.prepare(mode: mode, settings: settings, annotations: annotations)
            if i == keyIndex { d.panel.makeKeyAndOrderFront(nil) } else { d.panel.orderFrontRegardless() }
        }
        let key = displays[keyIndex]
        key.panel.makeFirstResponder(key.view)
        for d in displays { d.view.syncToMouse() }
        record("screenshot: key -> overlay", elapsedMs(since: t0))

        for d in displays {
            let pixels = CGSize(width: (d.frame.width * d.view.scale).rounded(), height: (d.frame.height * d.view.scale).rounded())
            let id = d.view.displayID
            let view = d.view
            Task { @MainActor [weak self] in
                guard let self else { return }
                let image = await self.service.captureDisplay(id, pixelSize: pixels)
                guard self.open, self.generation == gen else { return }      // closed meanwhile: drop it
                guard let image else {
                    Log.error(.displays, "screenshot: capture failed")
                    self.failedDisplays.insert(ObjectIdentifier(view))
                    // One dead display needn't spoil the others: close only when nothing works, or
                    // when this one already has a selection or a commit waiting for its picture.
                    if self.failedDisplays.count == self.displays.count || view.selection != nil || self.pending?.view === view {
                        self.notice("Couldn't capture the screen")
                        self.close()
                    }
                    return
                }
                view.frozen = image
                self.frozenLanded += 1
                if self.frozenLanded == self.displays.count {
                    self.record("screenshot: key -> frozen", self.elapsedMs(since: t0))
                }
                if let p = self.pending, p.view === view {
                    self.pending = nil
                    view.commitPending = false
                    self.handle(p.commit, from: view)
                }
            }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frames = displays.map(\.frame)
        Task { @MainActor [weak self] in
            let list = await Task.detached(priority: .userInitiated) {
                CaptureService.windowList(primaryHeight: primaryHeight, displayFrames: frames)
            }.value
            guard let self, self.open, self.generation == gen else { return }
            for d in self.displays { d.view.windows = list }
        }
    }

    private var displaysMatchScreens: Bool {
        let frames = NSScreen.screens.map(\.frame)
        return frames.count == displays.count && zip(frames, displays).allSatisfy { $0 == $1.frame }
    }

    private func buildDisplays() {
        for d in displays { d.panel.orderOut(nil); d.panel.contentView = nil }
        displays = NSScreen.screens.compactMap { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let view = SelectionOverlayView(frame: screen.frame, displayID: CGDirectDisplayID(n.uint32Value),
                                            scale: screen.backingScaleFactor)
            let panel = OverlayPanel(frame: screen.frame)
            panel.contentView = view
            view.onBegin = { [weak self] v in self?.selectionBegan(on: v) }
            view.onCommit = { [weak self] v, c in self?.handle(c, from: v) }
            view.onCancel = { [weak self] in self?.cancel() }
            return Display(panel: panel, view: view, frame: screen.frame)
        }
    }

    /// A drag started on one display: any selection on another one goes away.
    private func selectionBegan(on view: SelectionOverlayView) {
        for d in displays where d.view !== view { d.view.clearSelection() }
    }

    private func close() {
        open = false
        generation += 1
        pending = nil
        failedDisplays = []
        text.cancelReading()                                // an in-place read nobody will see
        for d in displays {
            d.panel.orderOut(nil)
            d.view.reset()                                  // frees the frozen image, drops the selection
        }
    }

    // MARK: Committing

    private func handle(_ commit: OverlayCommit, from view: SelectionOverlayView) {
        guard open else { return }
        let started = DispatchTime.now().uptimeNanoseconds
        switch commit {
        case .window(let w):
            finishWindow(w, from: view, startedAt: started)
        case .copyRecognized(let string):
            close()
            copyString(string)
            let lines = string.split(separator: "\n", omittingEmptySubsequences: false).count
            notice(lines > 1 ? "Copied \(lines) lines of text" : "Copied \(string.count) characters")
            Log.info(.app, "Screenshot text: copied text picked in place")
        case .copyCode(let payload):
            close()
            copyString(payload)
            notice("Copied QR code")
        case .action(let action):
            switch action {
            case .cancel:
                close()
            case .scrollCapture:
                guard let rect = view.selectionGlobal else { return }
                let id = view.displayID, frame = view.screenFrame
                close()
                scroll.start(rect: rect, displayID: id) { [weak self] image, scale in
                    guard let self, let image else { return }
                    self.deliver(image, scale: scale, displayFrame: frame, startedAt: DispatchTime.now().uptimeNanoseconds)
                }
            case .selectText where view.isSelectingText:
                view.endLiveText()                          // the button again: back to the picture
            case .copy, .save, .pin, .copyAllText, .selectText:
                guard view.frozen != nil else {
                    if failedDisplays.contains(ObjectIdentifier(view)) {     // its picture never comes
                        notice("Couldn't capture the screen")
                        close()
                    } else {
                        pending = (view, commit)                             // runs when the picture lands
                        view.commitPending = true
                    }
                    return
                }
                finishRegion(action, from: view, startedAt: started)
            }
        }
    }

    private func copyString(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    private func finishRegion(_ action: ScreenshotAction, from view: SelectionOverlayView, startedAt started: UInt64) {
        guard let rect = view.selectionGlobal, let base = view.cropSelection() else { close(); return }
        let scale = view.scale, frame = view.screenFrame
        switch action {
        case .copyAllText:
            close()
            text.recognizeAndCopy(base, notice: notice)
        case .selectText:
            view.beginLiveText()
            let gen = generation
            text.readInPlace(base) { [weak self, weak view] result, isFinal in
                guard let self, let view, self.open, self.generation == gen else { return }
                view.showLiveText(result, isFinal: isFinal)
            }
        case .pin:
            let image = view.render(base)
            close()
            pinner.pin(image, scale: scale, frame: rect)
        case .save:
            let image = view.render(base)
            close()
            save(image, scale: scale, displayFrame: frame)
        case .copy:
            let image = view.render(base)
            close()
            deliver(image, scale: scale, displayFrame: frame, startedAt: started)
        case .scrollCapture, .cancel:
            break                                           // handled before a region is cropped
        }
    }

    /// Window mode: that window alone, shadow-free; the frozen display is the fallback.
    private func finishWindow(_ w: CaptureWindow, from view: SelectionOverlayView, startedAt started: UInt64) {
        let frozen = view.frozen
        let frame = view.screenFrame, scale = view.scale
        close()
        Task { @MainActor [weak self] in
            guard let self else { return }
            var image = await self.service.captureWindow(id: w.id, scale: scale)
            if image == nil, let frozen {
                let r = CaptureGeometry.clamp(w.frame, to: frame)
                if !r.isEmpty {
                    image = ScreenshotOutput.copyCrop(frozen, pixelRect: CaptureGeometry.pixelRect(
                        of: r, in: frame, scale: scale, imageWidth: frozen.width, imageHeight: frozen.height))
                }
            }
            guard let image else { self.notice("Couldn't capture that window"); return }
            self.deliver(image, scale: scale, displayFrame: frame, startedAt: started)
        }
    }

    /// Screen mode: the display under the mouse, no overlay.
    private func captureScreen(startedAt t0: UInt64) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main,
              let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        let id = CGDirectDisplayID(n.uint32Value), frame = screen.frame, scale = screen.backingScaleFactor
        let pixels = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.service.captureDisplay(id, pixelSize: pixels) else {
                Log.error(.displays, "screenshot: screen capture failed")
                self.notice("Couldn't capture the screen")
                return
            }
            self.deliver(image, scale: scale, displayFrame: frame, startedAt: t0)
        }
    }

    // MARK: Output

    /// A finished shot that goes to the clipboard: copy, time it, thumbnail (or a plain notice).
    private func deliver(_ image: CGImage, scale: CGFloat, displayFrame: CGRect, startedAt started: UInt64) {
        putOnClipboard(image, scale: scale)
        record("screenshot: confirm -> on clipboard", elapsedMs(since: started))
        afterShot(image, scale: scale, displayFrame: displayFrame, savedURL: nil)
        if !settings.showThumbnail { notice("Copied to clipboard") }
    }

    private func putOnClipboard(_ image: CGImage, scale: CGFloat) {
        let pb = NSPasteboard.general
        let provider = LazyImageProvider(image: image, scale: scale)
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.png, .tiff])
        pb.clearContents()
        pb.writeObjects([item])
        self.provider = provider
        providerChangeCount = pb.changeCount
    }

    private func save(_ image: CGImage, scale: CGFloat, displayFrame: CGRect) {
        let box = ImageBox(image: image)
        let folder = settings.folder, format = settings.format
        Task { @MainActor [weak self] in
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try ScreenshotOutput.write(box.image, scale: scale, folder: folder, format: format)
                }.value
                guard let self else { return }
                self.notice("Saved to \(folder.lastPathComponent)")
                self.afterShot(box.image, scale: scale, displayFrame: displayFrame, savedURL: url)
            } catch {
                Log.error(.app, "screenshot: save failed: \(error.localizedDescription)")
                // Don't lose the shot: the clipboard gets it instead.
                self?.putOnClipboard(box.image, scale: scale)
                self?.notice("Couldn't save: copied to the clipboard instead")
            }
        }
    }

    /// The corner thumbnail. It keeps a small copy for the preview and the full picture for its
    /// click and drag, which write a temp file only then (a saved shot already has its file).
    private func afterShot(_ image: CGImage, scale: CGFloat, displayFrame: CGRect, savedURL: URL?) {
        guard settings.showThumbnail else { return }
        shotID += 1
        let id = shotID
        let box = ImageBox(image: image)
        let maxPixels = Int(240 * scale)
        Task { @MainActor [weak self] in
            let thumb = await Task.detached(priority: .userInitiated) {
                ImageBox(image: ScreenshotOutput.downscaled(box.image, maxPixels: maxPixels))
            }.value
            guard let self, self.shotID == id else { return }
            self.thumbnail.show(thumb: thumb.image, full: box.image, scale: scale, fileURL: savedURL, on: displayFrame)
        }
    }

    private func elapsedMs(since t: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- t) / 1_000_000
    }
}
