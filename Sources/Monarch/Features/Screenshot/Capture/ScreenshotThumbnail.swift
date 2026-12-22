import AppKit

/// The small preview in the bottom-right corner after a copy or save. Click opens the file, drag
/// drops it into another app, the x closes it; it hides itself after a few seconds (hovering
/// keeps it). Holds only a downscaled copy of the shot. One panel, reused.
@MainActor
final class ScreenshotThumbnail {
    private var panel: NSPanel?
    private var view: ThumbnailView?
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    /// Shows `thumb` (already small) on `displayFrame`'s screen. `fileURL` may follow later with `setFile`.
    func show(thumb: CGImage, scale: CGFloat, fileURL: URL?, on displayFrame: CGRect) {
        let screen = NSScreen.screens.first { $0.frame == displayFrame } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        generation += 1

        // Fit into 240 x 160 points, keeping the shape.
        let natural = CGSize(width: CGFloat(thumb.width) / scale, height: CGFloat(thumb.height) / scale)
        let k = min(240 / natural.width, 160 / natural.height, 1)
        let size = CGSize(width: max(60, (natural.width * k).rounded()), height: max(40, (natural.height * k).rounded()))
        let origin = CGPoint(x: visible.maxX - size.width - 20, y: visible.minY + 20)

        let panel = self.panel ?? makePanel()
        let view = self.view ?? ThumbnailView(frame: CGRect(origin: .zero, size: size))
        if self.view == nil {
            self.view = view
            panel.contentView = view
            view.onClose = { [weak self] in self?.dismiss() }
            view.onHover = { [weak self] inside in inside ? self?.cancelHide() : self?.scheduleHide(after: 2) }
            view.onDragEnd = { [weak self] in self?.dismiss() }
        }
        view.frame = CGRect(origin: .zero, size: size)
        view.set(image: thumb, fileURL: fileURL)
        panel.setFrame(CGRect(origin: origin, size: size), display: false)

        let fade = Motion.fade(0.18)
        panel.alphaValue = fade == 0 ? 1 : 0
        panel.orderFrontRegardless()
        if fade > 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fade
                panel.animator().alphaValue = 1
            }
        }
        scheduleHide(after: 5)
    }

    /// The shot's file is ready: click and drag work from now on.
    func setFile(_ url: URL) { view?.fileURL = url }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    func dismiss() {
        cancelHide()
        guard let panel, panel.isVisible else { return }
        generation += 1
        let gen = generation
        let fade = Motion.fade(0.18)
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.generation == gen else { return }
            self.panel?.orderOut(nil)
            self.view?.clear()                       // the picture is not kept while hidden
        }
        if fade == 0 { finish(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = fade
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { finish() } })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel = p
        return p
    }
}

@MainActor
private final class ThumbnailView: NSView, NSDraggingSource {
    var fileURL: URL?
    var onClose: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onDragEnd: (() -> Void)?
    private var image: CGImage?
    private var downAt: CGPoint?
    private let closeButton = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        layer?.contentsGravity = .resizeAspectFill
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.contentTintColor = .white
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.frame = CGRect(x: 4, y: frame.height - 24, width: 20, height: 20)
        closeButton.autoresizingMask = [.maxXMargin, .minYMargin]
        closeButton.isHidden = true
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(image: CGImage, fileURL: URL?) {
        self.image = image
        self.fileURL = fileURL
        layer?.contents = image
        closeButton.isHidden = true
    }

    func clear() {
        image = nil
        fileURL = nil
        layer?.contents = nil
    }

    @objc private func closeTapped() { onClose?() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false; onHover?(true) }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true; onHover?(false) }

    override func mouseDown(with event: NSEvent) { downAt = convert(event.locationInWindow, from: nil) }

    override func mouseUp(with event: NSEvent) {
        guard downAt != nil else { return }
        downAt = nil
        if let url = fileURL {
            NSWorkspace.shared.open(url)
            onClose?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, let url = fileURL, let image else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        downAt = nil
        onHover?(true)                                   // no auto-hide while dragging
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = NSImage(cgImage: image, size: bounds.size)
        item.setDraggingFrame(bounds, contents: preview)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated { onDragEnd?() }
    }
}
