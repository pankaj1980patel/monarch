import AppKit
import MonarchCore

/// A round-cornered HUD strip: tools, colours, sizes, then actions. Laid out by hand (about
/// 36 pt tall) so its size is known without a layout pass. Its controls never take keyboard
/// focus, so the overlay keeps getting the keys.
@MainActor
final class AnnotationToolbar: NSVisualEffectView {
    var onTool: ((AnnotationKind) -> Void)?
    var onColor: ((Int) -> Void)?
    var onSize: ((Int) -> Void)?
    var onUndo: (() -> Void)?
    var onAction: ((ScreenshotAction) -> Void)?

    private var toolButtons: [AnnotationKind: ChromeButton] = [:]
    private var swatches: [SwatchView] = []
    private var sizeDots: [DotView] = []
    private let undoButton = ChromeButton()
    /// Hover tips, drawn inside the overlay: AppKit's own tooltips only show in the active app
    /// and below the overlay's window level, so they never appear here.
    private let tip = HoverTip()

    static let height: CGFloat = 36

    private static let symbols: [AnnotationKind: (String, String)] = [
        .arrow: ("arrow.up.right", "Arrow"), .rectangle: ("rectangle", "Rectangle"),
        .highlight: ("highlighter", "Highlight"), .ellipse: ("circle", "Ellipse"),
        .line: ("line.diagonal", "Line"), .pen: ("pencil.tip", "Pen"),
        .text: ("textformat", "Text"), .step: ("1.circle", "Numbered step"),
        .pixelate: ("squareshape.split.3x3", "Pixelate"), .blur: ("drop", "Blur"),
    ]

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

        var x: CGFloat = 8
        func place(_ v: NSView, width: CGFloat, height: CGFloat) {
            v.frame = CGRect(x: x, y: (Self.height - height) / 2, width: width, height: height)
            addSubview(v)
            x += width + 2
        }
        func separator() {
            x += 4
            let s = NSView(frame: CGRect(x: x, y: 9, width: 1, height: Self.height - 18))
            s.wantsLayer = true; s.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
            addSubview(s)
            x += 7
        }

        for kind in AnnotationKind.allCases {
            let (symbol, name) = Self.symbols[kind]!
            let b = ChromeButton()
            b.configure(symbol: symbol, tip: "\(name) (\(kind.key.uppercased()))")
            b.onHover = { [weak self] v, on in self?.hover(v, "\(name) (\(kind.key.uppercased()))", on) }
            b.onClick = { [weak self] in self?.onTool?(kind) }
            toolButtons[kind] = b
            place(b, width: 26, height: 26)
        }
        separator()
        for (i, c) in AnnotationStyle.colors.enumerated() {
            let s = SwatchView(color: NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1))
            let name = i < Self.colorNames.count ? Self.colorNames[i] : "Color"
            s.onHover = { [weak self] v, on in self?.hover(v, name, on) }
            s.onClick = { [weak self] in self?.onColor?(i) }
            swatches.append(s)
            place(s, width: 20, height: 20)
        }
        separator()
        for (i, w) in AnnotationStyle.widths.enumerated() {
            let d = DotView(diameter: 3 + w * 0.9)
            let name = ["Thin line", "Medium line", "Thick line"][min(i, 2)]
            d.onHover = { [weak self] v, on in self?.hover(v, name, on) }
            d.onClick = { [weak self] in self?.onSize?(i) }
            sizeDots.append(d)
            place(d, width: 22, height: 22)
        }
        separator()

        undoButton.configure(symbol: "arrow.uturn.backward", tip: "Undo (⌘Z)")
        undoButton.onHover = { [weak self] v, on in self?.hover(v, "Undo (⌘Z)", on) }
        undoButton.onClick = { [weak self] in self?.onUndo?() }
        place(undoButton, width: 26, height: 26)
        let actions: [(String, String, ScreenshotAction)] = [
            ("text.viewfinder", "Copy all its text (⌘T)", .recognizeText),
            ("text.magnifyingglass", "Select its text right on the shot (⌘⇧T)", .showTranscript),
            ("pin", "Pin above windows (⌘P)", .pin),
            ("arrow.up.and.down.text.horizontal", "Scrolling capture", .scrollCapture),
            ("square.and.arrow.down", "Save (⌘S)", .save),
            ("doc.on.doc", "Copy (⌘C or Return)", .copy),
            ("xmark", "Close (Esc)", .cancel),
        ]
        for (symbol, tip, action) in actions {
            let b = ChromeButton()
            b.configure(symbol: symbol, tip: tip)
            b.onHover = { [weak self] v, on in self?.hover(v, tip, on) }
            b.onClick = { [weak self] in self?.onAction?(action) }
            place(b, width: 26, height: 26)
        }
        setFrameSize(CGSize(width: x + 6, height: Self.height))
        setCanUndo(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Names for `AnnotationStyle.colors`, in order.
    private static let colorNames = ["Red", "Orange", "Yellow", "Green", "Blue", "White"]

    private func hover(_ control: NSView, _ text: String, _ on: Bool) {
        if on { tip.show(text, over: control, toolbar: self) } else { tip.hide(ifFor: control) }
    }

    /// The toolbar leaves with its selection: so does its tip.
    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { tip.hide(ifFor: nil) }
        super.viewWillMove(toSuperview: newSuperview)
    }

    func setTool(_ tool: AnnotationKind?) { for (k, b) in toolButtons { b.isOn = (k == tool) } }
    func setStyle(_ style: AnnotationStyle) {
        let s = style.clamped()
        for (i, v) in swatches.enumerated() { v.isOn = i == s.colorIndex }
        for (i, v) in sizeDots.enumerated() { v.isOn = i == s.sizeIndex }
    }
    func setCanUndo(_ can: Bool) { undoButton.isEnabledLook = can }
}

/// A flat icon button that lights up when on.
@MainActor
final class ChromeButton: NSView {
    var onClick: (() -> Void)?
    var onHover: ((NSView, Bool) -> Void)?
    var isOn = false { didSet { needsDisplay = true } }
    var isEnabledLook = true { didSet { needsDisplay = true; alphaValue = isEnabledLook ? 1 : 0.4 } }
    /// The SF Symbol, white through its palette: drawn as vector at whatever scale the screen
    /// has. (Tinting it into a bitmap first made it blurry or blocky, cached at the wrong scale.)
    private var image: NSImage?
    private var hovering = false { didSet { needsDisplay = true } }

    func configure(symbol: String, tip: String) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular, scale: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(cfg)
        setAccessibilityLabel(tip)
        setAccessibilityRole(.button)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        if isOn || hovering {
            NSColor.white.withAlphaComponent(isOn ? 0.28 : 0.12).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        guard let image else { return }
        // On whole device pixels, so the strokes don't straddle two pixel rows.
        let r = backingAlignedRect(CGRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
                                          width: image.size.width, height: image.size.height), options: .alignAllEdgesNearest)
        image.draw(in: r)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; onHover?(self, true) }
    override func mouseExited(with event: NSEvent) { hovering = false; onHover?(self, false) }
    override func mouseDown(with event: NSEvent) {
        onHover?(self, false)
        if isEnabledLook { onClick?() }
    }
}

@MainActor
final class SwatchView: NSView {
    var onClick: (() -> Void)?
    var isOn = false { didSet { needsDisplay = true } }
    private let color: NSColor
    init(color: NSColor) { self.color = color; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let dot = CGRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
        color.setFill(); NSBezierPath(ovalIn: dot).fill()
        NSColor.black.withAlphaComponent(0.35).setStroke()
        let edge = NSBezierPath(ovalIn: dot.insetBy(dx: 0.25, dy: 0.25)); edge.lineWidth = 0.5; edge.stroke()
        if isOn {
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3)); ring.lineWidth = 1.5; ring.stroke()
        }
    }
    var onHover: ((NSView, Bool) -> Void)?
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(self, true) }
    override func mouseExited(with event: NSEvent) { onHover?(self, false) }
    override func mouseDown(with event: NSEvent) { onHover?(self, false); onClick?() }
}

@MainActor
final class DotView: NSView {
    var onClick: (() -> Void)?
    var isOn = false { didSet { needsDisplay = true } }
    private let diameter: CGFloat
    init(diameter: CGFloat) { self.diameter = diameter; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        if isOn {
            NSColor.white.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        NSColor.white.setFill()
        NSBezierPath(ovalIn: CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter)).fill()
    }
    var onHover: ((NSView, Bool) -> Void)?
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(self, true) }
    override func mouseExited(with event: NSEvent) { onHover?(self, false) }
    override func mouseDown(with event: NSEvent) { onHover?(self, false); onClick?() }
}

/// A small dark label above (or below) a toolbar control, inside the overlay. Shows after a
/// short pause; moving straight to the next control shows its tip at once, as macOS does.
@MainActor
final class HoverTip {
    private let box = NSView()
    private let label = NSTextField(labelWithString: "")
    private weak var owner: NSView?
    private var pending: DispatchWorkItem?
    private var lastHidden = Date.distantPast

    init() {
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
        box.layer?.cornerRadius = 5
        box.layer?.borderWidth = 0.5
        box.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        box.addSubview(label)
    }

    func show(_ text: String, over control: NSView, toolbar: NSView) {
        pending?.cancel()
        owner = control
        let item = DispatchWorkItem { [weak self, weak control, weak toolbar] in
            guard let self, let control, let toolbar, control === self.owner else { return }
            self.place(text, control: control, toolbar: toolbar)
        }
        pending = item
        // Already showing, or just shown for a neighbour: no wait.
        let quick = box.superview != nil || Date().timeIntervalSince(lastHidden) < 0.3
        DispatchQueue.main.asyncAfter(deadline: .now() + (quick ? 0 : 0.35), execute: item)
    }

    /// Hides the tip if it's `control`'s (nil: whichever it is).
    func hide(ifFor control: NSView?) {
        guard control == nil || control === owner else { return }
        pending?.cancel()
        pending = nil
        owner = nil
        if box.superview != nil { lastHidden = Date() }
        box.removeFromSuperview()
    }

    private func place(_ text: String, control: NSView, toolbar: NSView) {
        guard let host = toolbar.superview else { return }
        label.stringValue = text
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 14, height: label.frame.height + 6)
        label.frame.origin = CGPoint(x: 7, y: 3)
        let c = control.convert(control.bounds, to: host)
        let t = toolbar.frame
        var f = CGRect(x: c.midX - size.width / 2, y: t.maxY + 6, width: size.width, height: size.height)
        if f.maxY > host.bounds.maxY - 2 { f.origin.y = t.minY - 6 - size.height }       // no room above
        f.origin.x = min(max(f.origin.x, host.bounds.minX + 4), host.bounds.maxX - size.width - 4)
        box.frame = f.integral
        if box.superview !== host { host.addSubview(box) }
    }
}
