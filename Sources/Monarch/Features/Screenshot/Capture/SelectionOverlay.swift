import AppKit
import MonarchCore

/// What an overlay reports to the controller.
enum OverlayCommit {
    case action(ScreenshotAction)
    /// Window mode: this window was clicked.
    case window(CaptureWindow)
    /// Text picked on the shot (or a code's payload) to copy.
    case copyText(String, code: Bool)
}

/// A borderless panel over one display. Non-activating (the app you were in keeps focus) but it
/// can be key, so Esc, Return and the tool keys reach the overlay.
@MainActor
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Never nudged below the menu bar: the overlay covers the whole display.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))     // above the menu bar and every floating panel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

/// The selection UI for one display: dim, window highlight, selection with handles, size label,
/// loupe, and the annotation session once a region is chosen. Everything is Core Animation layers
/// moved on mouse events, so dragging costs path updates, not full-screen redraws.
@MainActor
final class SelectionOverlayView: NSView {
    let displayID: CGDirectDisplayID
    /// This display in Cocoa global points.
    let screenFrame: CGRect
    /// Pixels per point of the display.
    let scale: CGFloat

    var onBegin: ((SelectionOverlayView) -> Void)?
    var onCommit: ((SelectionOverlayView, OverlayCommit) -> Void)?
    var onCancel: (() -> Void)?

    /// The display as it was at the key press. Set when ScreenCaptureKit delivers it.
    var frozen: CGImage? {
        didSet {
            frozenLayer.contents = frozen
            if let session, let sel = selection { session.setBackdrop(backdrop(for: sel)) }
            if frozen != nil { syncToMouse() } else { loupeHost.isHidden = true }
        }
    }
    /// Windows on screen, front to back (Cocoa global points).
    var windows: [CaptureWindow] = [] { didSet { syncToMouse() } }

    private(set) var selection: CGRect?                     // view points
    private var mode: CaptureMode = .region
    private var copyOnSelect = false
    private var annotations: AnnotationSessionMaking?
    private var session: AnnotationSession?
    /// The shot's text, selectable in place (⌘⇧T), and what the label above the selection says meanwhile.
    private var liveText: LiveTextView?
    private var liveTextPlain = ""
    private var liveStatus: String?
    private var windowOnly = false
    private var hovered: CaptureWindow?
    private var pickedWindow: CaptureWindow?
    private var mouse: CGPoint?

    private enum Drag {
        case none
        case selecting(anchor: CGPoint, started: Bool)
        case moving(start: CGPoint, original: CGRect)
        case resizing(SelectionHandle, original: CGRect)
    }
    private var drag = Drag.none

    // Layers.
    private let frozenLayer = CALayer()      // the picture, in its own layer: AppKit may reset the view layer's contents
    private let dim = CAShapeLayer()
    private let hoverOutline = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let sizeLabel = CATextLayer()
    private let loupeHost = CALayer()
    private let loupeImage = CALayer()
    private let loupeGrid = CAShapeLayer()
    private let loupeHex = CATextLayer()
    private var loupeContext: CGContext?

    private static let loupeRadius = 8                        // 17 x 17 pixels
    private static let loupeCell: CGFloat = 8
    private static let loupeSide = CGFloat(loupeRadius * 2 + 1) * loupeCell

    init(frame: CGRect, displayID: CGDirectDisplayID, scale: CGFloat) {
        self.displayID = displayID
        self.screenFrame = frame
        self.scale = scale
        super.init(frame: CGRect(origin: .zero, size: frame.size))
        wantsLayer = true
        buildLayers()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }

    // MARK: Lifecycle

    /// Called by the controller each time the overlay is about to be shown.
    func prepare(mode: CaptureMode, settings: ScreenshotSettings, annotations: AnnotationSessionMaking) {
        reset()
        self.mode = mode
        self.copyOnSelect = settings.copyOnSelect
        self.annotations = annotations
        windowOnly = mode == .window
        refresh()
    }

    /// Drops everything heavy: the frozen image, the session and the loupe buffer.
    func reset() {
        dropSession()
        frozen = nil
        frozenLayer.contents = nil
        windows = []
        selection = nil
        hovered = nil
        pickedWindow = nil
        mouse = nil
        drag = .none
        loupeContext = nil
        loupeImage.contents = nil
        annotations = nil
        loupeHost.isHidden = true
        refresh()
    }

    /// Forgets the selection (another display took over).
    func clearSelection() {
        guard selection != nil else { return }
        dropSession()
        selection = nil
        pickedWindow = nil
        drag = .none
        refresh()
    }

    /// Re-reads the mouse position (the overlay just appeared, or the frozen image just arrived).
    func syncToMouse() {
        guard window != nil, selection == nil, case .none = drag else { return }
        let g = NSEvent.mouseLocation
        guard screenFrame.contains(g) else { mouse = nil; hovered = nil; refresh(); return }
        pointerMoved(to: CGPoint(x: g.x - screenFrame.minX, y: g.y - screenFrame.minY))
    }

    // MARK: Selection geometry for the controller

    /// The selection in Cocoa global points.
    var selectionGlobal: CGRect? { selection.map { $0.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY) } }

    /// Pixels per point of the frozen image (equals `scale` unless the display is in a scaled mode).
    var imageScale: CGFloat {
        guard let f = frozen, screenFrame.width > 0 else { return scale }
        return CGFloat(f.width) / screenFrame.width
    }

    /// A copy of the selected pixels, or nil before the frozen image arrived.
    func cropSelection() -> CGImage? {
        guard let f = frozen, let g = selectionGlobal else { return nil }
        return ScreenshotOutput.copyCrop(f, pixelRect: CaptureGeometry.pixelRect(
            of: g, in: screenFrame, scale: imageScale, imageWidth: f.width, imageHeight: f.height))
    }

    /// `base` with the annotations drawn on it.
    func render(_ base: CGImage) -> CGImage {
        session?.render(base: base, scale: imageScale) ?? base
    }

    private func backdrop(for sel: CGRect) -> CGImage? {
        guard let f = frozen else { return nil }
        let g = sel.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        return f.cropping(to: CaptureGeometry.pixelRect(of: g, in: screenFrame, scale: imageScale,
                                                        imageWidth: f.width, imageHeight: f.height))
    }

    // MARK: Layers

    private func buildLayers() {
        guard let root = layer else { return }
        frozenLayer.contentsGravity = .resize
        frozenLayer.contentsScale = scale
        frozenLayer.magnificationFilter = .nearest
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(0.28).cgColor
        hoverOutline.fillColor = NSColor.white.withAlphaComponent(0.12).cgColor
        hoverOutline.strokeColor = NSColor.controlAccentColor.cgColor
        hoverOutline.lineWidth = 3
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1
        handleLayer.fillColor = NSColor.white.cgColor
        handleLayer.strokeColor = NSColor.black.withAlphaComponent(0.45).cgColor
        handleLayer.lineWidth = 1

        sizeLabel.fontSize = 11
        sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.foregroundColor = NSColor.white.cgColor
        sizeLabel.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        sizeLabel.cornerRadius = 4
        sizeLabel.alignmentMode = .center
        sizeLabel.contentsScale = scale
        sizeLabel.isHidden = true

        let side = Self.loupeSide
        loupeHost.bounds = CGRect(x: 0, y: 0, width: side, height: side + 22)
        loupeHost.anchorPoint = .zero
        loupeHost.isHidden = true
        loupeImage.frame = CGRect(x: 0, y: 22, width: side, height: side)
        loupeImage.magnificationFilter = .nearest
        loupeImage.minificationFilter = .nearest
        loupeImage.cornerRadius = 10
        loupeImage.masksToBounds = true
        loupeImage.borderWidth = 2
        loupeImage.borderColor = NSColor.white.cgColor
        loupeImage.contentsScale = 1
        loupeGrid.frame = loupeImage.frame
        loupeGrid.strokeColor = NSColor.white.withAlphaComponent(0.22).cgColor
        loupeGrid.lineWidth = 0.5
        let grid = CGMutablePath()
        let cells = Self.loupeRadius * 2 + 1
        for i in 1..<cells {
            let v = CGFloat(i) * Self.loupeCell
            grid.move(to: CGPoint(x: v, y: 0)); grid.addLine(to: CGPoint(x: v, y: side))
            grid.move(to: CGPoint(x: 0, y: v)); grid.addLine(to: CGPoint(x: side, y: v))
        }
        let mid = CGFloat(Self.loupeRadius) * Self.loupeCell
        grid.addRect(CGRect(x: mid, y: mid, width: Self.loupeCell, height: Self.loupeCell))
        loupeGrid.path = grid
        loupeHex.fontSize = 11
        loupeHex.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        loupeHex.foregroundColor = NSColor.white.cgColor
        loupeHex.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        loupeHex.cornerRadius = 4
        loupeHex.alignmentMode = .center
        loupeHex.contentsScale = scale
        loupeHex.frame = CGRect(x: 0, y: 0, width: side, height: 18)
        loupeHost.addSublayer(loupeImage)
        loupeHost.addSublayer(loupeGrid)
        loupeHost.addSublayer(loupeHex)

        for l in [frozenLayer, dim, hoverOutline, outline, handleLayer, sizeLabel, loupeHost] as [CALayer] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "hidden": NSNull(), "contents": NSNull()]
            root.addSublayer(l)
        }
        frozenLayer.frame = bounds
        dim.frame = bounds
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frozenLayer.frame = bounds
        dim.frame = bounds
        CATransaction.commit()
        refresh()
    }

    /// Repositions every layer from the current state.
    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let hoverRect: CGRect? = {
            guard selection == nil, let h = hovered else { return nil }
            let local = CaptureGeometry.clamp(h.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY), to: bounds)
            return local.isEmpty ? nil : local
        }()
        let hole = selection ?? hoverRect
        let path = CGMutablePath()
        path.addRect(bounds)
        if let hole { path.addRect(hole) }
        dim.path = path

        if let hoverRect {
            hoverOutline.path = CGPath(rect: hoverRect, transform: nil)
            hoverOutline.isHidden = false
        } else {
            hoverOutline.isHidden = true
        }

        if let sel = selection {
            outline.path = CGPath(rect: sel.insetBy(dx: -0.5, dy: -0.5), transform: nil)
            outline.isHidden = false
            let editable = isEditable
            handleLayer.isHidden = !editable
            if editable {
                let hp = CGMutablePath()
                let s: CGFloat = 7
                for (x, y) in [(sel.minX, sel.minY), (sel.midX, sel.minY), (sel.maxX, sel.minY), (sel.minX, sel.midY),
                               (sel.maxX, sel.midY), (sel.minX, sel.maxY), (sel.midX, sel.maxY), (sel.maxX, sel.maxY)] {
                    hp.addRect(CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s))
                }
                handleLayer.path = hp
            }
        } else {
            outline.isHidden = true
            handleLayer.isHidden = true
        }

        if let target = selection ?? hoverRect {
            showSize(of: target)
        } else {
            sizeLabel.isHidden = true
        }
        updateLoupe()
    }

    /// Handles and moving apply to region selections that will get a toolbar.
    private var isEditable: Bool { mode == .region && session != nil }

    private func showSize(of rect: CGRect) {
        let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
        let text = liveStatus ?? "\(w) × \(h)"
        let textSize = (text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)])
        let size = CGSize(width: ceil(textSize.width) + 12, height: 18)
        var y = rect.maxY + 6
        if y + size.height > bounds.maxY { y = rect.maxY - size.height - 6 }       // no room above: inside
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - size.width)
        sizeLabel.string = text
        sizeLabel.frame = CGRect(x: x, y: max(bounds.minY, y), width: size.width, height: size.height)
        sizeLabel.isHidden = false
    }

    // MARK: Loupe

    /// The loupe shows while choosing (nothing selected yet, or a drag in progress).
    private var loupeWanted: Bool {
        guard frozen != nil, mouse != nil else { return false }
        switch drag {
        case .selecting: return true
        case .none: return selection == nil
        case .moving, .resizing: return false
        }
    }

    private func updateLoupe() {
        guard loupeWanted, let image = frozen, let p = mouse else { loupeHost.isHidden = true; return }
        let r = Self.loupeRadius
        let cx = min(max(Int((p.x * CGFloat(image.width) / bounds.width).rounded(.down)), 0), image.width - 1)
        let cy = min(max(Int(((bounds.height - p.y) * CGFloat(image.height) / bounds.height).rounded(.down)), 0), image.height - 1)
        let src = CaptureGeometry.loupeRect(centerX: cx, y: cy, radius: r, imageWidth: image.width, imageHeight: image.height)
        guard !src.isEmpty, let crop = image.cropping(to: src) else { loupeHost.isHidden = true; return }

        let cells = r * 2 + 1
        if loupeContext == nil {
            loupeContext = CGContext(data: nil, width: cells, height: cells, bitsPerComponent: 8, bytesPerRow: cells * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let ctx = loupeContext, let data = ctx.data else { return }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: cells, height: cells))
        ctx.interpolationQuality = .none
        // Cell (r, r) from the top-left is the pixel under the cursor.
        let col = Int(src.minX) - (cx - r), rowFromTop = Int(src.minY) - (cy - r)
        ctx.draw(crop, in: CGRect(x: col, y: cells - rowFromTop - crop.height, width: crop.width, height: crop.height))
        let px = data.assumingMemoryBound(to: UInt8.self) + r * ctx.bytesPerRow + r * 4
        let hex = CaptureGeometry.hex(r: px[0], g: px[1], b: px[2])

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupeImage.contents = ctx.makeImage()
        loupeHex.string = hex
        var origin = CGPoint(x: p.x + 22, y: p.y - 22 - loupeHost.bounds.height)
        if origin.x + loupeHost.bounds.width > bounds.maxX { origin.x = p.x - 22 - loupeHost.bounds.width }
        if origin.y < bounds.minY { origin.y = p.y + 22 }
        loupeHost.position = origin
        loupeHost.isHidden = false
        CATransaction.commit()
    }

    // MARK: Mouse

    private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func global(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + screenFrame.minX, y: p.y + screenFrame.minY) }

    private func hitWindow(at p: CGPoint) -> CaptureWindow? { CaptureGeometry.window(at: global(p), in: windows) }

    /// The canvas takes the mouse inside the selection while a tool is chosen; the handles on the
    /// edge still belong to the overlay, so the selection can be resized.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let lt = liveText, let hit, hit === lt, let sel = selection {
            return CaptureGeometry.handle(at: convert(point, from: superview), of: sel) != nil ? self : hit
        }
        guard let hit, hit !== self, let s = session, let sel = selection, isEditable,
              hit === s.canvas || hit.isDescendant(of: s.canvas) else { return hit }
        return CaptureGeometry.handle(at: convert(point, from: superview), of: sel) != nil ? self : hit
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        // The pointer crossed to this display: its panel takes the keyboard.
        if window?.isKeyWindow == false { window?.makeKey() }
        window?.makeFirstResponder(self)
        NSCursor.crosshair.set()
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        hovered = nil
        if case .none = drag { refresh() }
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseMoved(with event: NSEvent) { pointerMoved(to: local(event)) }

    private func pointerMoved(to p: CGPoint) {
        mouse = p
        if let lt = liveText, let sel = selection, sel.contains(p), CaptureGeometry.handle(at: p, of: sel) == nil {
            lt.cursor(at: lt.convert(p, from: self)).set()
        } else if let sel = selection, isEditable {
            cursor(for: p, selection: sel).set()
        } else {
            NSCursor.crosshair.set()
        }
        if selection == nil, case .none = drag {
            let h = hitWindow(at: p)
            if h != hovered { hovered = h }
        }
        refresh()
    }

    private func cursor(for p: CGPoint, selection sel: CGRect) -> NSCursor {
        switch CaptureGeometry.handle(at: p, of: sel) {
        case .left?, .right?: return .resizeLeftRight
        case .top?, .bottom?: return .resizeUpDown
        case .topLeft?, .bottomRight?, .topRight?, .bottomLeft?: return .crosshair
        case nil: return sel.contains(p) ? .openHand : .crosshair
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = local(event)
        onBegin?(self)
        mouse = p
        if let sel = selection, isEditable {
            if event.clickCount == 2, sel.contains(p) { commit(.copy); return }
            if let h = CaptureGeometry.handle(at: p, of: sel) { drag = .resizing(h, original: sel); return }
            if sel.contains(p) { drag = .moving(start: p, original: sel); NSCursor.closedHand.set(); return }
            // Outside: start a new selection.
            dropSession()
            selection = nil
            pickedWindow = nil
        }
        hovered = hitWindow(at: p)
        drag = .selecting(anchor: CaptureGeometry.snap(p, scale: scale), started: false)
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = local(event)
        mouse = p
        let flags = event.modifierFlags
        switch drag {
        case .none: return
        case .selecting(let anchor, let started):
            guard !windowOnly else { return }
            if !started && hypot(p.x - anchor.x, p.y - anchor.y) < 3 { return }
            drag = .selecting(anchor: anchor, started: true)
            hovered = nil
            let q = CaptureGeometry.snap(CaptureGeometry.clamp(p, to: bounds), scale: scale)
            selection = CaptureGeometry.dragRect(from: anchor, to: q, square: flags.contains(.shift),
                                                 fromCenter: flags.contains(.option), within: bounds)
        case .moving(let start, let original):
            let d = CGSize(width: p.x - start.x, height: p.y - start.y)
            selection = snapped(CaptureGeometry.moved(original, by: d, within: bounds))
            layoutSession()
        case .resizing(let handle, let original):
            let q = CaptureGeometry.snap(p, scale: scale)
            selection = CaptureGeometry.resized(original, handle: handle, to: q, within: bounds)
            layoutSession()
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        let p = local(event)
        defer { drag = .none; refresh() }
        switch drag {
        case .none: return
        case .moving, .resizing:
            settleSession()
        case .selecting(_, let started):
            if started, let sel = selection, sel.width >= 2, sel.height >= 2 {
                selectionFinished()
            } else {
                selection = nil
                // A click without a drag picks the window under the pointer.
                if let w = hitWindow(at: p) { pick(w) }
            }
        }
    }

    private func pick(_ w: CaptureWindow) {
        if mode == .window { onCommit?(self, .window(w)); return }
        let r = CaptureGeometry.clamp(w.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY), to: bounds)
        guard !r.isEmpty else { return }
        selection = snapped(r)
        pickedWindow = w
        hovered = nil
        selectionFinished()
    }

    private func snapped(_ r: CGRect) -> CGRect {
        let o = CaptureGeometry.snap(r.origin, scale: scale)
        return CGRect(origin: o, size: r.size)
    }

    /// The drag (or window click) is done: act by mode.
    private func selectionFinished() {
        switch mode {
        case .region:
            if copyOnSelect { commit(.copy) } else { beginSession() }
        case .text: commit(.recognizeText)
        case .pin: commit(.pin)
        case .scroll: commit(.scrollCapture)
        case .window, .screen: commit(.copy)
        }
    }

    private func commit(_ action: ScreenshotAction) { onCommit?(self, .action(action)) }

    // MARK: Annotation session

    private func beginSession() {
        guard let sel = selection, let annotations else { return }
        let s = annotations.makeSession(pointSize: sel.size, scale: imageScale)
        s.onAction = { [weak self] action in
            MainActor.assumeIsolated { self?.commit(action) }
        }
        session = s
        addSubview(s.canvas)
        addSubview(s.toolbar)
        layoutSession()
        s.selectionResized(to: sel.size)
        s.setBackdrop(backdrop(for: sel))
        window?.makeFirstResponder(self)
    }

    private func dropSession() {
        endLiveText()
        guard let s = session else { return }
        s.onAction = nil
        s.canvas.removeFromSuperview()
        s.toolbar.removeFromSuperview()
        session = nil
    }

    /// Canvas exactly over the selection, toolbar next to it.
    private func layoutSession() {
        guard let s = session, let sel = selection else { return }
        s.canvas.frame = sel
        var size = s.toolbar.frame.size
        if size.width < 1 || size.height < 1 { size = s.toolbar.fittingSize }
        s.toolbar.frame = CaptureGeometry.toolbarFrame(selection: sel, size: size, bounds: bounds)
    }

    /// After a move or resize: tell the session once, not on every mouse event.
    private func settleSession() {
        endLiveText()                                   // the text no longer matches the selection
        guard let s = session, let sel = selection else { return }
        layoutSession()
        s.selectionResized(to: sel.size)
        s.setBackdrop(backdrop(for: sel))
    }

    // MARK: Text in place

    var isReadingInPlace: Bool { liveText != nil }

    /// Covers the selection with the reading sweep; `showLiveText` fills it in.
    func beginLiveText() {
        guard let sel = selection, liveText == nil else { return }
        let v = LiveTextView(frame: sel)
        if let bar = session?.toolbar, bar.superview === self { addSubview(v, positioned: .below, relativeTo: bar) }
        else { addSubview(v) }
        liveText = v
        liveStatus = "Reading text…"
        refresh()
    }

    func showLiveText(_ result: ShotText) {
        guard let v = liveText, let sel = selection else { return }
        switch result {
        case .text(let pieces, let plain):
            let t = SelectableText(pieces: pieces, size: sel.size)
            guard !t.isEmpty else { return showLiveText(.empty) }
            liveTextPlain = plain
            v.show(t)
            liveStatus = "Drag to select · ⌘C copies (all if none) · Esc"
            if let m = mouse { pointerMoved(to: m) }
        case .code(let payload):
            onCommit?(self, .copyText(payload, code: true))
            return
        case .empty, .failed:
            endLiveText()
            liveStatus = result.isFailure ? "Couldn't read the text" : "No text found"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self, self.liveText == nil else { return }
                self.liveStatus = nil
                self.refresh()
            }
        }
        refresh()
    }

    func endLiveText() {
        guard let v = liveText else { return }
        v.removeFromSuperview()
        liveText = nil
        liveTextPlain = ""
        liveStatus = nil
        refresh()
    }

    /// ⌘C / Return copy the selected text (all of it when nothing is selected), ⌘A selects all,
    /// Esc and ⌘⇧T go back to the picture. Other keys go on to the toolbar's shortcuts.
    private func handleLiveTextKey(_ event: NSEvent) -> Bool {
        guard let v = liveText else { return false }
        let f = event.modifierFlags
        let ch = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 || (f.contains(.command) && f.contains(.shift) && ch == "t") { endLiveText(); return true }
        guard v.hasText else { return f.contains(.command) && ch == "c" }      // still reading: ⌘C waits
        if (f.contains(.command) && ch == "c") || event.keyCode == 36 || event.keyCode == 76 {
            onCommit?(self, .copyText(v.selectedText ?? liveTextPlain, code: false))
            return true
        }
        if f.contains(.command) && ch == "a" { v.selectAll(); return true }
        return false
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { /* swallow: no beep for unused keys */ }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command) ? handleKey(event) : false
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if liveText != nil, handleLiveTextKey(event) { return true }
        if let s = session, s.handleKey(event) { return true }
        let cmd = event.modifierFlags.contains(.command)
        if cmd {
            guard selection != nil else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": commit(.copy)
            case "s": commit(.save)
            case "p": commit(.pin)
            case "t": commit(.recognizeText)
            default: return false
            }
            return true
        }
        switch event.keyCode {
        case 53:                                                    // Esc
            onCancel?()
        case 36, 76:                                                // Return, Enter
            if selection == nil {                                   // nothing chosen: the whole display
                selection = bounds
                pickedWindow = nil
                if mode == .region && !copyOnSelect { commit(.copy) } else { selectionFinished() }
                refresh()
            } else {
                commit(defaultAction)
            }
        case 49:                                                    // Space: windows only
            if selection == nil, case .none = drag, mode != .window {
                windowOnly.toggle()
                if !windowOnly { hovered = nil }
                if let m = mouse { hovered = hitWindow(at: m) }
                refresh()
            }
        case 123, 124, 125, 126:
            guard let sel = selection, isEditable else { return true }
            let dx = event.keyCode == 123 ? -1 : (event.keyCode == 124 ? 1 : 0)
            let dy = event.keyCode == 125 ? -1 : (event.keyCode == 126 ? 1 : 0)
            selection = CaptureGeometry.nudged(sel, dx: dx, dy: dy, large: event.modifierFlags.contains(.shift), within: bounds)
            settleSession()
            refresh()
        default:
            return false
        }
        return true
    }

    /// What Return does with the current selection.
    private var defaultAction: ScreenshotAction {
        switch mode {
        case .text: .recognizeText
        case .pin: .pin
        case .scroll: .scrollCapture
        default: .copy
        }
    }
}
