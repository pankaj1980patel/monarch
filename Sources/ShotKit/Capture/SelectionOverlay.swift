import AppKit
import MonarchCore
import MonarchKit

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
    private(set) var session: AnnotationSession?
    /// The shot's text, selectable in place (T), and what the label above the selection says
    /// meanwhile. Driven from SelectionOverlay+Text.swift.
    var liveText: LiveTextView?
    var liveTextPlain = ""
    var liveStatus: String?
    private var windowOnly = false
    private var hovered: CaptureWindow?
    /// A commit waits for the frozen picture: the mouse is ignored meanwhile, so a new selection
    /// can't be what the late commit acts on. Set and cleared by the controller.
    var commitPending = false
    private(set) var mouse: CGPoint?

    enum Drag {
        case none
        case selecting(anchor: CGPoint, started: Bool)
        case moving(start: CGPoint, original: CGRect)
        case resizing(SelectionHandle, original: CGRect)
    }
    var drag = Drag.none

    // Layers.
    private let frozenLayer = CALayer()      // the picture, in its own layer: AppKit may reset the view layer's contents
    private let dim = CAShapeLayer()
    private let hoverOutline = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let sizeLabel = CATextLayer()
    let loupeHost = CALayer()
    let loupeImage = CALayer()
    let loupeGrid = CAShapeLayer()
    let loupeHex = CATextLayer()
    var loupeContext: CGContext?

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

    /// Called by the controller each time the overlay is about to be shown. The state is clean:
    /// `reset` ran when it was last closed.
    func prepare(mode: CaptureMode, settings: ScreenshotSettings, annotations: AnnotationSessionMaking) {
        self.mode = mode
        self.copyOnSelect = settings.copyOnSelect
        self.annotations = annotations
        windowOnly = mode == .window
        refresh()
    }

    /// Drops everything heavy: the frozen image and the session. The loupe's small buffer stays
    /// for the next open (it goes with the view when displays change).
    func reset() {
        dropSession()
        frozen = nil
        frozenLayer.contents = nil
        windows = []
        selection = nil
        hovered = nil
        mouse = nil
        drag = .none
        commitPending = false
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
        drag = .none
        commitPending = false
        refresh()
    }

    /// Re-reads the mouse position (the overlay just appeared, or the frozen image just arrived).
    /// Does nothing while the panel is hidden: a closing overlay must not set the cursor.
    func syncToMouse() {
        guard window?.isVisible == true, selection == nil, case .none = drag else { return }
        let g = NSEvent.mouseLocation
        guard screenFrame.contains(g) else { mouse = nil; hovered = nil; refresh(); return }
        pointerMoved(to: CGPoint(x: g.x - screenFrame.minX, y: g.y - screenFrame.minY))
    }

    // MARK: Selection geometry for the controller

    /// The selection in Cocoa global points.
    var selectionGlobal: CGRect? { selection.map { $0.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY) } }

    /// A copy of the selected pixels, or nil before the frozen image arrived.
    func cropSelection() -> CGImage? {
        guard let f = frozen, let g = selectionGlobal else { return nil }
        return ScreenshotOutput.copyCrop(f, pixelRect: CaptureGeometry.pixelRect(
            of: g, in: screenFrame, scale: scale, imageWidth: f.width, imageHeight: f.height))
    }

    /// `base` with the annotations drawn on it.
    func render(_ base: CGImage) -> CGImage {
        session?.render(base: base, scale: scale) ?? base
    }

    private func backdrop(for sel: CGRect) -> CGImage? {
        guard let f = frozen else { return nil }
        let g = sel.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        return f.cropping(to: CaptureGeometry.pixelRect(of: g, in: screenFrame, scale: scale,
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

        buildLoupeLayers()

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
    func refresh() {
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

    func pointerMoved(to p: CGPoint) {
        guard window?.isVisible == true else { return }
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
        guard !commitPending else { return }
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
        }
        hovered = hitWindow(at: p)
        drag = .selecting(anchor: CaptureGeometry.snap(p, scale: scale), started: false)
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !commitPending else { return }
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
        case .text: commit(.copyAllText)
        case .pin: commit(.pin)
        case .scroll: commit(.scrollCapture)
        case .window: commit(.copy)           // Return with nothing chosen (a click is `pick`'s .window commit)
        case .screen: break                    // never gets an overlay
        }
    }

    private func commit(_ action: ScreenshotAction) { onCommit?(self, .action(action)) }

    // MARK: Annotation session

    private func beginSession() {
        guard let sel = selection, let annotations else { return }
        let s = annotations.makeSession(pointSize: sel.size, scale: scale)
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

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { /* swallow: no beep for unused keys */ }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        // Typing in a text box: the text view gets ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z, not the overlay's shortcuts.
        if session?.isEditing == true { return super.performKeyEquivalent(with: event) || editingKey(event) }
        return handleKey(event)
    }

    /// There is no main menu with an Edit menu (a menu-bar app), so nothing routes these to the text
    /// view by itself: send them down the responder chain from here.
    private func editingKey(_ event: NSEvent) -> Bool {
        let shift = event.modifierFlags.contains(.shift)
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        case "z":
            guard let manager = window?.firstResponder?.undoManager else { return true }
            if shift { manager.redo() } else { manager.undo() }
            return true
        default: return false
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if liveText != nil, handleLiveTextKey(event) { return true }
        if let s = session, s.handleKey(event) { return true }
        if session?.isEditing == true { return false }                // the text box owns the rest
        let cmd = event.modifierFlags.contains(.command)
        if cmd {
            guard selection != nil else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": commit(.copy)
            case "s": commit(.save)
            case "p": commit(.pin)
            case "t": commit(.copyAllText)
            default: return false
            }
            return true
        }
        // The same single keys as the toolbar's, for a selection that has no toolbar.
        if selection != nil, event.modifierFlags.intersection([.option, .control]).isEmpty {
            let single: [String: ScreenshotAction] = ["t": .selectText, "o": .copyAllText, "c": .copy, "s": .save, "p": .pin, "j": .scrollCapture]
            if let key = event.charactersIgnoringModifiers?.lowercased(), let action = single[key] {
                commit(action)
                return true
            }
        }
        switch event.keyCode {
        case 53:                                                    // Esc
            onCancel?()
        case 36, 76:                                                // Return, Enter
            if selection == nil {                                   // nothing chosen: the whole display
                selection = bounds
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
        case .text: .copyAllText
        case .pin: .pin
        case .scroll: .scrollCapture
        default: .copy
        }
    }
}
