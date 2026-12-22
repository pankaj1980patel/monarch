import AppKit
import MonarchCore
import MonarchKit

/// Floats screenshots above other windows. Each pin is a borderless, non-activating panel that
/// holds only the CGImage; closing a pin drops the image and every callback, so nothing lingers.
@MainActor
final class ShotPinner: ImagePinning {
    private let notice: (String) -> Void
    private var panels: [ObjectIdentifier: ShotPinPanel] = [:]
    private static let manyPins = 20

    init(notice: @escaping (String) -> Void) { self.notice = notice }

    func pin(_ image: CGImage, scale: CGFloat, frame: CGRect) {
        let panel = ShotPinPanel(image: image, scale: scale, frame: frame)
        let id = ObjectIdentifier(panel)
        panel.onClose = { [weak self] in self?.panels[id] = nil }
        panel.onCloseAll = { [weak self] in self?.closeAll() }
        panels[id] = panel
        panel.orderFrontRegardless()
        Log.info(.app, "Pinned a shot (\(panels.count) open)")
        if panels.count > Self.manyPins {
            notice("\(panels.count) pinned shots are open. Right-click one and choose Close All Pins to clear them.")
        }
    }

    func closeAll() {
        let all = Array(panels.values)
        panels.removeAll()
        for p in all { p.dismiss() }
    }
}

/// The window of one pin.
@MainActor
private final class ShotPinPanel: NSPanel {
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?
    private var shotView: ShotPinView?

    init(image: CGImage, scale: CGFloat, frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        let view = ShotPinView(image: image, baseSize: frame.size)
        view.onClose = { [weak self] in self?.dismiss() }
        view.onCloseAll = { [weak self] in self?.onCloseAll?() }
        shotView = view
        contentView = view
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Closes the window and lets go of the picture.
    func dismiss() {
        guard shotView != nil else { return }
        let done = onClose
        onClose = nil
        onCloseAll = nil
        shotView?.release()
        shotView = nil
        contentView = nil
        orderOut(nil)
        close()
        done?()
    }
}

/// The picture, its mouse and key handling, and the right-click menu.
@MainActor
private final class ShotPinView: NSView {
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?

    private var image: CGImage?
    private let baseSize: CGSize
    private var zoom: CGFloat = 1
    private var label: NSTextField?
    private var hideLabel: DispatchWorkItem?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    init(image: CGImage, baseSize: CGSize) {
        self.image = image
        self.baseSize = baseSize
        super.init(frame: CGRect(origin: .zero, size: baseSize))
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .linear
        layer?.minificationFilter = .trilinear
        layer?.contents = Self.displayable(image)
    }

    /// Core Animation can't hold a texture taller than this; a scrolling capture can be taller.
    /// The layer gets a smaller copy (same aspect); copy and save still use the full picture.
    private static let maxTextureSide = 16_000

    private static func displayable(_ image: CGImage) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxTextureSide else { return image }
        let k = Double(maxTextureSide) / Double(longest)
        let w = max(1, Int((Double(image.width) * k).rounded())), h = max(1, Int((Double(image.height) * k).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Drops the picture and the pending label hide.
    func release() {
        hideLabel?.cancel(); hideLabel = nil
        layer?.contents = nil
        image = nil
        onClose = nil; onCloseAll = nil
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 { onClose?(); return }
        window?.makeKey()
        if let w = window { dragStart = (NSEvent.mouseLocation, w.frame.origin) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let w = window, let s = dragStart else { return }
        let m = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: s.origin.x + m.x - s.mouse.x, y: s.origin.y + m.y - s.mouse.y))
    }

    override func mouseUp(with event: NSEvent) { dragStart = nil }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta != 0 else { return }
        if event.modifierFlags.contains(.option) {
            setOpacity(PinZoom.opacity(window?.alphaValue ?? 1, scrollDelta: delta, precise: event.hasPreciseScrollingDeltas))
        } else {
            zoomBy(PinZoom.factor(scrollDelta: delta, precise: event.hasPreciseScrollingDeltas))
        }
    }

    override func magnify(with event: NSEvent) { zoomBy(max(1 + event.magnification, 0.1)) }

    private func zoomBy(_ factor: CGFloat) {
        guard let w = window else { return }
        let r = PinZoom.zoom(frame: w.frame, base: baseSize, currentZoom: zoom,
                             factor: factor, around: NSEvent.mouseLocation)
        zoom = r.zoom
        w.setFrame(r.frame, display: true)
        show("\(Int((zoom * 100).rounded()))%  \(Int(r.frame.width.rounded())) × \(Int(r.frame.height.rounded()))")
    }

    private func setOpacity(_ o: CGFloat) {
        window?.alphaValue = o
        show("Opacity \(Int((o * 100).rounded()))%")
    }

    /// A small label that fades out by itself a moment after the last change.
    private func show(_ text: String) {
        let l: NSTextField
        if let existing = label { l = existing } else {
            l = NSTextField(labelWithString: "")
            l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            l.textColor = .white
            l.alignment = .center
            l.wantsLayer = true
            l.layer?.backgroundColor = NSColor(white: 0, alpha: 0.65).cgColor
            l.layer?.cornerRadius = 4
            addSubview(l)
            label = l
        }
        l.stringValue = text
        l.sizeToFit()
        l.setFrameSize(NSSize(width: l.frame.width + 12, height: l.frame.height + 2))
        l.setFrameOrigin(NSPoint(x: (bounds.width - l.frame.width) / 2, y: 8))
        l.isHidden = bounds.width < l.frame.width + 8
        hideLabel?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.label?.isHidden = true }
        hideLabel = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "c" { copyImage(); return true }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector, to menu: NSMenu = m) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            menu.addItem(i)
        }
        add("Copy", #selector(copyImage))
        add("Save As…", #selector(saveAs))
        add("Reset Size", #selector(resetSize))
        let opacity = NSMenu()
        for p in [100, 80, 60, 40, 20] {
            let i = NSMenuItem(title: "\(p)%", action: #selector(pickOpacity(_:)), keyEquivalent: "")
            i.target = self; i.tag = p
            opacity.addItem(i)
        }
        let sub = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        sub.submenu = opacity
        m.addItem(sub)
        m.addItem(.separator())
        add("Close", #selector(closePin))
        add("Close All Pins", #selector(closeAllPins))
        return m
    }

    @objc private func copyImage() {
        guard let image else { return }
        // Encoding a large shot takes a while; keep it off the main thread.
        Task {
            let data = await Task.detached(priority: .userInitiated) { ShotImageFile.pngData(image) }.value
            guard let data else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: .png)
        }
    }

    @objc private func saveAs() {
        guard let image else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Pinned shot.png"
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                if let data = ShotImageFile.pngData(image) { try? data.write(to: url, options: .atomic) }
            }
        }
    }

    @objc private func resetSize() {
        guard let w = window else { return }
        let c = NSPoint(x: w.frame.midX, y: w.frame.midY)
        zoom = 1
        w.setFrame(NSRect(x: c.x - baseSize.width / 2, y: c.y - baseSize.height / 2,
                          width: baseSize.width, height: baseSize.height), display: true)
        show("100%")
    }

    @objc private func pickOpacity(_ sender: NSMenuItem) { setOpacity(CGFloat(sender.tag) / 100) }
    @objc private func closePin() { onClose?() }
    @objc private func closeAllPins() { onCloseAll?() }
}
