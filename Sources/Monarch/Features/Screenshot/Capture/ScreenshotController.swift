import AppKit
import MonarchCore

/// Screenshot capture, start to finish: overlay, frozen capture, selection, copy / save, thumbnail.
///
/// Speed rests on three things: one overlay panel per display exists from the start (a hotkey only
/// orders them in), the overlay shows the live screen under a dim at once while ScreenCaptureKit
/// grabs the frozen picture in parallel, and the clipboard gets a lazily encoded picture (nothing
/// is encoded until an app pastes). Nothing runs while the overlay is closed.
@MainActor
final class ScreenshotController {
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
    private var shotID = 0
    private var shutter: NSSound?

    /// The clipboard's lazy picture, kept alive until the pasteboard moves on.
    private var provider: LazyImageProvider?
    private var providerChangeCount = 0

    var isOpen: Bool { open }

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

    func update(settings: ScreenshotSettings) { self.settings = settings }

    /// Displays plugged, unplugged or rearranged: new panels, fresh content cache.
    func displaysChanged() {
        if open { close() }
        buildDisplays()
        service.refresh()
    }

    func cancel() { if open { close() } }

    /// The menu's "Close All Pinned Shots".
    func closeAllPins() { pinner.closeAll() }

    /// App quitting: encode the clipboard picture now, or it would vanish with us.
    func flushClipboard() {
        let pb = NSPasteboard.general
        guard let provider, let image = provider.pending, pb.changeCount == providerChangeCount else { return }
        let scale = provider.scale
        pb.clearContents()
        if let png = ScreenshotOutput.encode(image, type: .png, scale: scale) { pb.setData(png, forType: .png) }
        if let tiff = ScreenshotOutput.encode(image, type: .tiff, scale: scale) { pb.setData(tiff, forType: .tiff) }
        self.provider = nil
    }

    // MARK: Starting

    func perform(_ mode: CaptureMode) {
        if open { cancel(); return }
        if scroll.isRunning { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            notice("Allow Monarch in System Settings > Privacy & Security > Screen Recording, then try again")
            Log.notice(.app, "screenshot: Screen Recording not allowed")
            return
        }
        releaseStaleClipboardProvider()
        service.refreshIfStale()
        if mode == .screen { captureScreen(startedAt: t0); return }

        if !displaysMatchScreens { buildDisplays() }
        guard !displays.isEmpty else { return }
        open = true
        generation += 1
        startedAt = t0
        frozenLanded = 0
        pending = nil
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
                    self.notice("Couldn't capture the screen")
                    self.close()
                    return
                }
                view.frozen = image
                self.frozenLanded += 1
                if self.frozenLanded == self.displays.count {
                    self.record("screenshot: key -> frozen", self.elapsedMs(since: t0))
                }
                if let p = self.pending, p.view === view {
                    self.pending = nil
                    self.handle(p.commit, from: view)
                }
            }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        Task { @MainActor [weak self] in
            let list = await Task.detached(priority: .userInitiated) { CaptureService.windowList(primaryHeight: primaryHeight) }.value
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
        for d in displays {
            d.panel.orderOut(nil)
            d.view.reset()                                  // frees the frozen image
        }
    }

    // MARK: Committing

    private func handle(_ commit: OverlayCommit, from view: SelectionOverlayView) {
        guard open else { return }
        let started = DispatchTime.now().uptimeNanoseconds
        switch commit {
        case .window(let w):
            finishWindow(w, from: view, startedAt: started)
        case .copyText(let string, let code):
            close()
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(string, forType: .string)
            if code { notice("Copied QR code") }
            else {
                let lines = string.split(separator: "\n", omittingEmptySubsequences: false).count
                notice(lines > 1 ? "Copied \(lines) lines of text" : "Copied \(string.count) characters")
            }
            Log.info(.app, "Screenshot text: copied text picked in place")
        case .action(let action):
            switch action {
            case .cancel:
                close()
            case .scrollCapture:
                guard let rect = view.selectionGlobal else { return }
                let id = view.displayID, frame = view.screenFrame
                close()
                scroll.start(rect: rect, displayID: id) { [weak self] image, scale in
                    // Hop to the main thread whatever thread the scroller calls from.
                    let box = image.map(ImageBox.init)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, let image = box?.image else { return }
                            self.putOnClipboard(image, scale: scale)
                            self.afterShot(image, scale: scale, displayFrame: frame, savedURL: nil)
                            if !self.settings.showThumbnail { self.notice("Copied to clipboard") }
                        }
                    }
                }
            case .copy, .save, .pin, .recognizeText, .showTranscript:
                guard view.frozen != nil else { pending = (view, commit); return }   // runs when the picture lands
                finishRegion(action, from: view, startedAt: started)
            }
        }
    }

    private func finishRegion(_ action: ScreenshotAction, from view: SelectionOverlayView, startedAt started: UInt64) {
        guard let rect = view.selectionGlobal, let base = view.cropSelection() else { close(); return }
        let scale = view.imageScale, frame = view.screenFrame
        switch action {
        case .recognizeText:
            close()
            text.recognizeAndCopy(base, notice: notice)
        case .showTranscript:
            if view.isReadingInPlace { view.endLiveText(); return }       // the button again: back to the picture
            view.beginLiveText()
            let gen = generation
            text.readInPlace(base) { [weak self, weak view] result in
                guard let self, let view, self.open, self.generation == gen else { return }
                view.showLiveText(result)
            }
        case .pin:
            let image = view.render(base)
            close()
            pinner.pin(image, scale: scale, frame: rect)
        case .save:
            let image = view.render(base)
            close()
            save(image, scale: scale, displayFrame: frame)
        default:
            let image = view.render(base)
            close()
            putOnClipboard(image, scale: scale)
            record("screenshot: confirm -> on clipboard", elapsedMs(since: started))
            afterShot(image, scale: scale, displayFrame: frame, savedURL: nil)
            if !settings.showThumbnail { notice("Copied to clipboard") }
        }
    }

    /// Window mode: that window alone, shadow-free; the frozen display is the fallback.
    private func finishWindow(_ w: CaptureWindow, from view: SelectionOverlayView, startedAt started: UInt64) {
        let frozen = view.frozen
        let frame = view.screenFrame, scale = view.imageScale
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
            self.putOnClipboard(image, scale: scale)
            self.record("screenshot: confirm -> on clipboard", self.elapsedMs(since: started))
            self.afterShot(image, scale: scale, displayFrame: frame, savedURL: nil)
            if !self.settings.showThumbnail { self.notice("Copied to clipboard") }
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
            self.putOnClipboard(image, scale: scale)
            self.record("screenshot: confirm -> on clipboard", self.elapsedMs(since: t0))
            self.afterShot(image, scale: scale, displayFrame: frame, savedURL: nil)
            if !self.settings.showThumbnail { self.notice("Copied to clipboard") }
        }
    }

    // MARK: Output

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

    /// Lets go of the clipboard picture once something else was copied.
    private func releaseStaleClipboardProvider() {
        if provider != nil, NSPasteboard.general.changeCount != providerChangeCount { provider = nil }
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
                self?.notice("Couldn't save the screenshot")
            }
        }
    }

    /// Sound and the corner thumbnail. The thumbnail keeps only a small copy of the picture; its
    /// file (the saved one, or a temp one written in the background) serves click and drag.
    private func afterShot(_ image: CGImage, scale: CGFloat, displayFrame: CGRect, savedURL: URL?) {
        if settings.sound { playShutter() }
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
            self.thumbnail.show(thumb: thumb.image, scale: scale, fileURL: savedURL, on: displayFrame)
            guard savedURL == nil else { return }
            let url = await Task.detached(priority: .utility) {
                ScreenshotOutput.cleanTemp()
                return try? ScreenshotOutput.write(box.image, scale: scale, folder: ScreenshotOutput.tempFolder, format: .png)
            }.value
            if let url, self.shotID == id { self.thumbnail.setFile(url) }
        }
    }

    private func playShutter() {
        if shutter == nil {
            let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
            shutter = NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Grab")
        }
        shutter?.stop()
        shutter?.play()
    }

    private func elapsedMs(since t: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- t) / 1_000_000
    }
}
