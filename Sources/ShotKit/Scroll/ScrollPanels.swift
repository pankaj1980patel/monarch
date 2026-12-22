import AppKit
import MonarchCore
import MonarchKit

/// A thin frame just outside the captured region. Click-through, so the app underneath keeps
/// getting the mouse and scrolls; the region itself is left clear. Static: no drawing after
/// it is first shown (a layer border, nothing redrawn).
@MainActor
final class ScrollBorder {
    static let thickness: CGFloat = 3
    static let gap: CGFloat = 1
    private let window: NSWindow

    init(region: CGRect) {
        let grow = Self.thickness + Self.gap
        window = NSWindow(contentRect: region.insetBy(dx: -grow, dy: -grow), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        view.wantsLayer = true
        let ring = CALayer()
        ring.frame = view.bounds.insetBy(dx: Self.gap / 2, dy: Self.gap / 2)
        ring.borderWidth = Self.thickness
        ring.borderColor = NSColor.systemBlue.cgColor
        ring.cornerRadius = 3
        view.layer?.addSublayer(ring)
        window.contentView = view
    }

    func show() { window.orderFrontRegardless() }
    func close() { window.orderOut(nil); window.contentView = nil; window.close() }
}

/// The small control panel beside the region: height so far and the three buttons.
/// It never takes focus (a non-activating panel that can't become key), so the app under the
/// region keeps receiving the scrolls.
@MainActor
final class ScrollHUD {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private static let lostHint = "Scroll slower, or back up a little"
    private let autoButton: NSButton
    private let targets: [ButtonTarget]

    /// A button's action as a closure.
    private final class ButtonTarget: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    init(onAuto: @escaping () -> Void, onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        func button(_ title: String, _ run: @escaping () -> Void) -> (NSButton, ButtonTarget) {
            let t = ButtonTarget(run)
            let b = NSButton(title: title, target: t, action: #selector(ButtonTarget.fire))
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.refusesFirstResponder = true
            return (b, t)
        }
        let (auto, autoTarget) = button("Auto-scroll", onAuto)
        let (done, doneTarget) = button("Done", onDone)
        let (cancel, cancelTarget) = button("Cancel", onCancel)
        autoButton = auto
        targets = [autoTarget, doneTarget, cancelTarget]
        done.keyEquivalent = ""
        done.toolTip = "⌘Return"
        cancel.toolTip = "⌘."

        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 76).isActive = true

        // The hint's room is kept even while it's empty, so the panel doesn't change size.
        hint.font = .systemFont(ofSize: 10, weight: .medium)
        hint.textColor = .systemOrange
        hint.alignment = .center
        hint.maximumNumberOfLines = 0
        hint.lineBreakMode = .byWordWrapping
        hint.preferredMaxLayoutWidth = 96
        hint.stringValue = Self.lostHint
        hint.widthAnchor.constraint(equalToConstant: 96).isActive = true
        hint.heightAnchor.constraint(equalToConstant: ceil(hint.intrinsicContentSize.height)).isActive = true

        let stack = NSStackView(views: [label, hint, auto, done, cancel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        // Buttons stacked: the panel is narrow, so it fits beside a region and not over it.
        for b in [auto, done, cancel] { b.widthAnchor.constraint(equalToConstant: 96).isActive = true }
        stack.widthAnchor.constraint(equalToConstant: 120).isActive = true

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 10
        glass.layer?.masksToBounds = true
        glass.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glass.leadingAnchor), stack.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.topAnchor), stack.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        let size = stack.fittingSize
        hint.stringValue = ""

        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = glass
        setRows(0)
    }

    var size: CGSize { panel.frame.size }

    func show(at frame: CGRect) {
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
    }

    func close() { panel.orderOut(nil); panel.contentView = nil; panel.close() }

    func setRows(_ rows: Int) {
        label.stringValue = rows > 0 ? "\(rows.formatted()) px" : "Scroll…"
    }

    /// Frames can't be matched: the page moved too far between two of them.
    func setLost(_ lost: Bool) {
        hint.stringValue = lost ? Self.lostHint : ""
    }

    func setAutoScrolling(_ on: Bool) {
        autoButton.title = on ? "Stop" : "Auto-scroll"
    }
}
