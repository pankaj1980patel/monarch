import AppKit
import MonarchCore
import MonarchKit

/// The text box used while typing an annotation. Esc and ⌘↩ finish the edit.
@MainActor
final class AnnotationTextView: NSTextView {
    var onFinish: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onFinish?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.contains(.command) { onFinish?(); return }
        super.keyDown(with: event)
    }
}

/// The drawing surface laid exactly over the selection. Flipped, so it shares the model's
/// top-left origin. Only the dirty rects are redrawn while the mouse moves; blur and pixelate
/// pieces are cut from the frozen picture once and reused until the region changes. While one
/// is being drawn or moved (or the picture is out of date after a resize) a hatch stands in for
/// it, and the real piece is cut when the mouse is released.
@MainActor
final class AnnotationCanvas: NSView, NSTextViewDelegate {
    private(set) var doc = AnnotationDocument()
    var style = AnnotationStyle()
    var tool: AnnotationKind? {
        didSet {
            guard tool != oldValue else { return }
            endEditing()
            select(nil)
            window?.invalidateCursorRects(for: self)
        }
    }
    /// The frozen pixels under the selection, `scale` per point. A new one replaces the pieces.
    var backdrop: CGImage? {
        didSet {
            source = backdrop.map { EffectSource($0, scale: scale) }
            backdropStale = false
            effects.removeAll()
            needsDisplay = true
        }
    }
    /// Something changed that the toolbar shows (undo availability, has-annotations).
    var onChange: (() -> Void)?

    private let scale: CGFloat
    private var source: EffectSource?
    /// The selection changed size since `backdrop` was cut: its pixels no longer line up.
    private var backdropStale = false
    private var draft: Annotation?
    private(set) var selectedID: Int?
    private var dragLast: CGPoint?
    private var dragRecorded = false
    /// The effect annotation being dragged: it shows the hatch until the mouse is released.
    private var movingID: Int?
    private var editor: AnnotationTextView?
    private var editingBase: Annotation?
    private weak var responderBeforeEdit: NSResponder?
    private var effects: [Int: CachedPatch] = [:]       // annotation id → piece

    private struct CachedPatch {
        var rect: CGRect
        var kind: AnnotationKind
        var patch: EffectPatch
    }

    init(frame: CGRect, scale: CGFloat) {
        self.scale = scale
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isEditing: Bool { editor != nil }
    var hasAnnotations: Bool { !doc.isEmpty || !(editor?.string.isEmpty ?? true) }
    var canUndo: Bool { doc.canUndo }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        // The picture is replaced by the overlay once the resize ends; until then keep the
        // pieces but don't cut new ones from pixels that no longer match.
        if changed { if backdrop != nil { backdropStale = true }; needsDisplay = true }
    }

    // MARK: Hit testing

    /// With no tool the canvas only takes the mouse over an annotation, so the overlay can
    /// still move and resize the selection everywhere else.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let sv = superview else { return nil }
        let p = convert(point, from: sv)
        guard bounds.contains(p) else { return nil }
        if let editor, editor.frame.contains(p) { return super.hitTest(point) }
        if tool != nil || editor != nil { return self }
        return doc.hit(at: p, tolerance: 5) != nil ? self : nil
    }

    override func resetCursorRects() {
        if tool != nil { addCursorRect(bounds, cursor: .crosshair) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clip(to: dirtyRect)
        for a in doc.items where a.redrawBounds.intersects(dirtyRect) && a.id != editingBase?.id {
            AnnotationPainter.draw(a, in: ctx, effect: patch(for: a), hatchWhenMissing: true)
        }
        if let d = draft, d.redrawBounds.intersects(dirtyRect) {
            AnnotationPainter.draw(d, in: ctx, effect: nil, hatchWhenMissing: true)
        }
        if let id = selectedID, let a = doc.item(id), a.id != editingBase?.id { AnnotationPainter.drawSelection(of: a, in: ctx) }
    }

    /// The blurred / pixelated piece for `a`, cut on first use. Nil (the hatch) while it is
    /// being moved or the picture is stale.
    private func patch(for a: Annotation) -> EffectPatch? {
        guard a.kind.isEffect, let source, !backdropStale, movingID != a.id else { return nil }
        if let c = effects[a.id], c.rect == a.rect, c.kind == a.kind { return c.patch }
        guard let p = AnnotationEffects.patch(a.kind, rect: a.rect, source: source) else { effects[a.id] = nil; return nil }
        effects[a.id] = CachedPatch(rect: a.rect, kind: a.kind, patch: p)
        return p
    }

    /// Drops pieces of annotations that are gone (deleted, or undone).
    private func pruneEffects() {
        guard !effects.isEmpty else { return }
        let live = Set(doc.items.map(\.id))
        effects = effects.filter { live.contains($0.key) }
    }

    private func invalidate(_ rects: CGRect...) {
        for r in rects where !r.isNull && !r.isEmpty { setNeedsDisplay(r) }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if editor != nil { endEditing() }

        guard let tool else {
            if let id = doc.hit(at: p, tolerance: 5) {
                select(id)
                if event.clickCount == 2, let a = doc.item(id), a.kind == .text { beginEditing(existing: a) }
                else { dragLast = p; dragRecorded = false }
            } else {
                select(nil)
            }
            return
        }
        select(nil)
        let a = Annotation(kind: tool, points: [p], color: style.color, width: style.width)
        switch tool {
        case .text:
            if let id = doc.hit(at: p, tolerance: 3), let t = doc.item(id), t.kind == .text { beginEditing(existing: t) }
            else { beginEditing(existing: nil, at: p) }
        case .step:
            let id = doc.add(a)
            if let added = doc.item(id) { invalidate(added.redrawBounds) }
            onChange?()
        case .pen:
            draft = a
            invalidate(a.redrawBounds)
        default:
            var d = a; d.points = [p, p]
            draft = d
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let last = dragLast, let id = selectedID, let before = doc.item(id) {
            if !dragRecorded { doc.checkpoint(); dragRecorded = true; if before.kind.isEffect { movingID = id } }
            doc.translate(id, by: CGSize(width: p.x - last.x, height: p.y - last.y), record: false)
            dragLast = p
            if let after = doc.item(id) { invalidate(before.redrawBounds, after.redrawBounds) }
            return
        }
        if draft?.kind == .pen {                                    // in place: a copy per point is O(n²)
            guard Freehand.accepts(p, after: draft?.points.last) else { return }
            draft?.points.append(p)
            if let r = draft?.tailRedrawBounds(4) { invalidate(r) }  // only the newest segment changes
            return
        }
        guard var d = draft else { return }
        let old = d.redrawBounds
        if let start = d.points.first {
            d.points = [start, event.modifierFlags.contains(.shift) ? AnnotationMath.constrain(d.kind, start: start, end: p) : p]
        }
        draft = d
        invalidate(old, d.redrawBounds)
    }

    override func mouseUp(with event: NSEvent) {
        if dragLast != nil {
            dragLast = nil
            if let id = movingID, let a = doc.item(id) { invalidate(a.redrawBounds) }   // cut the real piece now
            movingID = nil
            onChange?()
            return
        }
        guard var d = draft else { return }
        draft = nil
        let box = d.bounds
        if d.kind == .pen {
            d.points = Freehand.simplify(d.points, tolerance: 0.6)
        } else if hypot(box.width, box.height) < 4 {
            invalidate(d.redrawBounds); return                  // a click, not a drag
        }
        let id = doc.add(d)
        if let added = doc.item(id) { invalidate(added.redrawBounds) }
        onChange?()
    }

    // MARK: Selection and edits

    func select(_ id: Int?) {
        guard id != selectedID else { return }
        let old = selectedID.flatMap { doc.item($0) }, new = id.flatMap { doc.item($0) }
        selectedID = id
        invalidate(old?.redrawBounds ?? .null, new?.redrawBounds ?? .null)
    }

    @discardableResult
    func deleteSelected() -> Bool {
        guard let id = selectedID, doc.item(id) != nil else { return false }
        doc.remove(id)
        selectedID = nil
        pruneEffects()
        needsDisplay = true                                       // later steps renumber
        onChange?()
        return true
    }

    func undo() { endEditing(); step { $0.undo() } }
    func redo() { endEditing(); step { $0.redo() } }
    private func step(_ f: (inout AnnotationDocument) -> Bool) {
        if f(&doc) {
            if let id = selectedID, doc.item(id) == nil { selectedID = nil }
            pruneEffects()
            needsDisplay = true
            onChange?()
        }
    }

    /// The toolbar's colour or size changed: it also restyles the selected annotation.
    func restyleSelected() {
        guard let id = selectedID, var a = doc.item(id) else { return }
        let before = a
        if a.kind != .pixelate && a.kind != .blur { a.color = style.color }
        if a.kind != .text { a.width = style.width } else { a.width = style.width; a.size = AnnotationPainter.measure(a.text, for: a) }
        guard a != before else { return }
        doc.replace(a)
        invalidate(before.redrawBounds, a.redrawBounds)
        onChange?()
    }

    // MARK: Text

    private func beginEditing(existing: Annotation?, at p: CGPoint = .zero) {
        let base = existing ?? Annotation(kind: .text, points: [p], color: style.color, width: style.width)
        editingBase = base
        select(nil)
        let tv = AnnotationTextView(frame: CGRect(origin: base.points[0], size: AnnotationPainter.measure(base.text, for: base)))
        tv.delegate = self
        tv.isRichText = false
        tv.drawsBackground = false
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = true
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = CGSize(width: 10_000, height: 10_000)
        tv.font = NSFont.systemFont(ofSize: base.fontSize, weight: .semibold)
        tv.textColor = NSColor(srgbRed: base.color.r, green: base.color.g, blue: base.color.b, alpha: base.color.a)
        tv.insertionPointColor = tv.textColor
        tv.allowsUndo = true
        tv.string = base.text
        tv.onFinish = { [weak self] in self?.endEditing() }
        editor = tv
        addSubview(tv)
        fitEditor()
        if let r = window?.firstResponder, r !== window { responderBeforeEdit = r }
        window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        if let existing { invalidate(existing.redrawBounds) }
    }

    private func fitEditor() {
        guard let tv = editor, let base = editingBase else { return }
        let s = AnnotationPainter.measure(tv.string, for: base)
        tv.setFrameSize(CGSize(width: s.width + 8, height: s.height))
    }

    func textDidChange(_ notification: Notification) { fitEditor() }
    func textDidEndEditing(_ notification: Notification) { endEditing() }

    /// Ends typing: keeps the text, or drops the annotation if it ended up empty.
    func endEditing() {
        guard let tv = editor, let base = editingBase else { return }
        editor = nil; editingBase = nil                          // first: removing the view re-enters here
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        tv.removeFromSuperview()
        // Removing the text view leaves the window as first responder; give the keys back to
        // whoever had them (the overlay) so tool letters and Esc keep working.
        if let w = window, w.firstResponder === w || w.firstResponder === tv {
            w.makeFirstResponder(responderBeforeEdit)
        }
        responderBeforeEdit = nil
        var a = base
        a.text = text
        a.size = AnnotationPainter.measure(text, for: a)
        if base.id != 0, doc.item(base.id) != nil {
            if text.isEmpty { doc.remove(base.id) } else if a != base { doc.replace(a) }
            invalidate(base.redrawBounds, a.redrawBounds)
            needsDisplay = true
        } else if !text.isEmpty {
            doc.add(a)
            invalidate(a.redrawBounds)
        }
        onChange?()
    }

    // MARK: Output

    /// Draws everything onto `base`, at pixel size, in sRGB. `base` comes back untouched when
    /// nothing is drawn.
    func render(base: CGImage, scale: CGFloat) -> CGImage {
        endEditing()
        guard !doc.isEmpty else { return base }
        let w = base.width, h = base.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: scale, y: -scale)       // points, top-left origin
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true); ctx.setAllowsFontSmoothing(true)
        // One CoreImage view of `base` for every blur; each cuts only its own region from it.
        let effectSource = doc.items.contains { $0.kind.isEffect } ? EffectSource(base, scale: scale) : nil
        for a in doc.items {
            let piece = effectSource.flatMap { a.kind.isEffect ? AnnotationEffects.patch(a.kind, rect: a.rect, source: $0) : nil }
            AnnotationPainter.draw(a, in: ctx, effect: piece, hatchWhenMissing: false)
        }
        return ctx.makeImage() ?? base
    }

    /// Lets go of the undo history and cut pieces (the picture itself stays).
    func trim() { doc.forgetHistory(); effects.removeAll() }
}
