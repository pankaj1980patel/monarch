import AppKit
import MonarchCore

/// The shot's text, selectable where it sits (Live Text style). It lies exactly over the
/// selection: while reading, a light band sweeps down it; then the picture dims except where
/// there is text, and dragging selects characters (double-click a word, triple-click a row,
/// shift-click extends). Keys are the overlay's: it asks `selectedText` and `selectAll`.
@MainActor
final class LiveTextView: NSView {
    private(set) var text: SelectableText?
    private var anchor = 0
    private var caret = 0
    private let sweep = CAGradientLayer()

    var selection: Range<Int> { min(anchor, caret)..<max(anchor, caret) }
    var hasText: Bool { !(text?.isEmpty ?? true) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        sweep.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(0.28).cgColor,
                        NSColor.white.withAlphaComponent(0).cgColor]
        sweep.startPoint = CGPoint(x: 0.5, y: 0)
        sweep.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(sweep)
        startSweep()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if text == nil { startSweep() }
    }

    /// The text has been read: stop sweeping and show it.
    func show(_ t: SelectableText) {
        text = t
        anchor = 0; caret = 0
        sweep.removeAllAnimations()
        sweep.removeFromSuperlayer()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func selectAll() {
        guard let text else { return }
        anchor = 0; caret = text.glyphs.count
        needsDisplay = true
    }

    /// The selected characters, nil when nothing is selected.
    var selectedText: String? {
        guard let text, !selection.isEmpty else { return nil }
        let s = text.text(in: selection).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private func startSweep() {
        guard text == nil else { return }
        let band = max(min(bounds.height * 0.35, 160), 24)
        sweep.frame = CGRect(x: 0, y: -band, width: bounds.width, height: band)
        let move = CABasicAnimation(keyPath: "position.y")
        move.fromValue = -band / 2
        move.toValue = bounds.height + band / 2
        move.duration = max(0.6, Double(bounds.height) / 700)
        move.repeatCount = .infinity
        sweep.removeAllAnimations()
        sweep.add(move, forKey: "sweep")
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let text, !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Dim the shot, then cut the dim away where there is text, so the text stands out.
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.fill(bounds)
        ctx.setBlendMode(.clear)
        for r in text.wordRects {
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: -2, dy: -1.5), cornerWidth: 3, cornerHeight: 3, transform: nil))
        }
        ctx.fillPath()
        ctx.setBlendMode(.normal)
        let picked = text.highlight(selection)
        guard !picked.isEmpty else { return }
        ctx.setFillColor(NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).cgColor)
        for r in picked {
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: -1, dy: -1), cornerWidth: 2, cornerHeight: 2, transform: nil))
        }
        ctx.fillPath()
    }

    override func resetCursorRects() {
        guard let text else { return }
        addCursorRect(bounds, cursor: .arrow)
        for r in text.wordRects { addCursorRect(r.insetBy(dx: -3, dy: -3), cursor: .iBeam) }
    }

    func cursor(at p: CGPoint) -> NSCursor {
        guard let text else { return .arrow }
        return text.isText(at: p) ? .iBeam : .arrow
    }

    // MARK: Mouse

    private var granularity = 1
    /// The word or row a double or triple click picked: dragging extends from it.
    private var firstPick = 0..<0

    override func mouseDown(with event: NSEvent) {
        guard let text else { return }
        let p = convert(event.locationInWindow, from: nil)
        granularity = min(event.clickCount, 3)
        switch granularity {
        case 3, 2:
            firstPick = granularity == 3 ? text.line(at: p) : text.word(at: p)
            anchor = firstPick.lowerBound; caret = firstPick.upperBound
        default:
            if event.modifierFlags.contains(.shift) { caret = text.caret(at: p) }
            else { anchor = text.caret(at: p); caret = anchor }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let text else { return }
        let p = convert(event.locationInWindow, from: nil)
        if granularity >= 2 {
            let r = granularity == 3 ? text.line(at: p) : text.word(at: p)
            if r.lowerBound < firstPick.lowerBound { anchor = firstPick.upperBound; caret = r.lowerBound }
            else { anchor = firstPick.lowerBound; caret = max(r.upperBound, firstPick.upperBound) }
        } else {
            caret = text.caret(at: p)
        }
        needsDisplay = true
    }
}
