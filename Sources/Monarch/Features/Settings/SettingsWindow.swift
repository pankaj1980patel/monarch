import AppKit
import MonarchCore
import MonarchKit

/// What the settings window needs from the app (implemented by AppDelegate).
@MainActor
protocol SettingsHost: AnyObject {
    /// Writes only these top-level keys to config.jsonc and applies the file. Nil when done,
    /// else a notice for the window (the file couldn't be read, or isn't valid).
    func settingsApply(_ changes: [String: Any]) -> String?
    func settingsReload() -> String?
    var settingsLoginEnabled: Bool { get }
    func settingsToggleLogin()
    func settingsOpenConfig()
    /// While the shortcut recorder listens: true lets go of Monarch's keys, false takes them back.
    func settingsPauseShortcuts(_ paused: Bool)
    func settingsOpenShortcuts()
}

/// A small native window for the common settings. It reads config.jsonc each time it is shown
/// (so edits made in an editor appear), and every change goes through `ConfigFile.patch`, which
/// refuses a file that can't be parsed: the window then shows a notice instead of writing.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private weak var host: SettingsHost?
    private var window: NSWindow?

    private let cross = NSButton(checkboxWithTitle: "Cross-screen auto focus", target: nil, action: nil)
    private let hover = NSButton(checkboxWithTitle: "Same-app hover focus", target: nil, action: nil)
    private let follow = NSButton(checkboxWithTitle: "Follow a window when sending it to a workspace (⌥⇧ N)", target: nil, action: nil)
    private let drag = NSButton(checkboxWithTitle: "Drag a window to a screen edge to snap it", target: nil, action: nil)
    // One of two: radio buttons in the same stack with the same action act as a group.
    private let openCurrent = NSButton(radioButtonWithTitle: "Open it on the current workspace", target: nil, action: nil)
    private let openOrigin = NSButton(radioButtonWithTitle: "Open it on the workspace it was minimized from", target: nil, action: nil)
    private let login = NSButton(checkboxWithTitle: "Launch at login", target: nil, action: nil)
    private let outer = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let inner = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let outerLabel = NSTextField(labelWithString: "0 pt")
    private let innerLabel = NSTextField(labelWithString: "0 pt")
    private let terminal = NSTextField()
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private var controls: [NSControl] = []
    /// What the terminal field last held in the file, so Return followed by leaving the field saves once.
    private var savedTerminal = ""

    init(host: SettingsHost) {
        self.host = host
        super.init()
    }

    /// Shows (or brings forward) the window with the settings as they are in the file now.
    func show() {
        let w = window ?? build()
        refresh()
        // An accessory app has no active window of its own: activate it so the window gets key focus.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    // MARK: Build

    private func build() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width + 2 * Self.margin, height: 480),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Monarch Settings"
        w.isReleasedWhenClosed = false                // closing hides it; the app keeps running
        w.delegate = self

        for (b, key) in [(cross, "crossScreenFocus"), (hover, "sameAppHover"), (follow, "followOnSend"), (drag, "dragToSnap")] {
            b.identifier = NSUserInterfaceItemIdentifier(key)
            b.target = self; b.action = #selector(toggled(_:))
        }
        login.target = self; login.action = #selector(loginToggled)
        for (b, value) in [(openCurrent, MinimizedOpen.current), (openOrigin, .origin)] {
            b.identifier = NSUserInterfaceItemIdentifier(value.rawValue)
            b.target = self; b.action = #selector(minimizedOpenChanged(_:))
        }
        for (s, key) in [(outer, "outer"), (inner, "inner")] {
            s.identifier = NSUserInterfaceItemIdentifier(key)
            s.isContinuous = false                    // one write when the slider is let go
            s.numberOfTickMarks = 0
            s.target = self; s.action = #selector(gapChanged(_:))
        }
        for l in [outerLabel, innerLabel] {
            l.alignment = .right; l.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            l.widthAnchor.constraint(equalToConstant: 48).isActive = true
        }
        terminal.placeholderString = AppConfiguration.defaultTerminalApp
        terminal.delegate = self
        terminal.target = self; terminal.action = #selector(terminalChanged)
        for t in [summary, notice] {
            t.font = .systemFont(ofSize: 11); t.preferredMaxLayoutWidth = Self.width
        }
        summary.textColor = .secondaryLabelColor
        notice.textColor = .systemRed
        notice.isHidden = true
        controls = [cross, hover, follow, drag, openCurrent, openOrigin, outer, inner, terminal]

        let minLabel = NSTextField(labelWithString: "Picking a minimized window in the overview (click or ↩):")
        let minGroup = NSStackView(views: [openCurrent, openOrigin])
        minGroup.orientation = .vertical; minGroup.alignment = .leading; minGroup.spacing = 4
        minGroup.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        let minimized = NSStackView(views: [minLabel, minGroup])
        minimized.orientation = .vertical; minimized.alignment = .leading; minimized.spacing = 6

        let gaps = grid([[label("Outer gap"), outer, outerLabel], [label("Inner gap"), inner, innerLabel]])
        let terminalRow = grid([[label("Terminal app"), terminal]])

        let keys = NSButton(title: "Edit Shortcuts…", target: self, action: #selector(editShortcuts))
        let edit = NSButton(title: "Edit config.jsonc…", target: self, action: #selector(editConfig))
        let reload = NSButton(title: "Reload", target: self, action: #selector(reloadConfig))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [keys, edit, spacer, reload]); buttons.spacing = 8

        let stack = NSStackView(views: [
            section("Focus", [cross, hover]),
            section("Workspaces", [follow, minimized]),
            section("Windows", [drag, gaps]),
            section("General", [login, terminalRow]),
            summary, notice, buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(18, after: stack.arrangedSubviews[3])
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.margin),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.margin),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        // Every block, the notes and the button row take the full width, so the boxes line up.
        for v in stack.arrangedSubviews { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        w.contentView = content
        w.setContentSize(content.fittingSize)
        w.center()
        window = w
        return w
    }

    private static let width: CGFloat = 440
    private static let margin: CGFloat = 20
    /// The label column of the rows inside a block, so the gap sliders and the terminal field line up.
    private static let labelWidth: CGFloat = 92

    /// A titled block: a small heading over a rounded box holding the rows.
    private func section(_ title: String, _ rows: [NSView]) -> NSView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 11, weight: .semibold); heading.textColor = .secondaryLabelColor

        let inside = NSStackView(views: rows)
        inside.orientation = .vertical; inside.alignment = .leading; inside.spacing = 10
        inside.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        for r in rows where r is NSGridView {
            r.widthAnchor.constraint(equalTo: inside.widthAnchor, constant: -28).isActive = true
        }
        let box = SettingsCard()
        inside.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inside)
        NSLayoutConstraint.activate([
            inside.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            inside.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            inside.topAnchor.constraint(equalTo: box.topAnchor),
            inside.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])

        let s = NSStackView(views: [heading, box])
        s.orientation = .vertical; s.alignment = .leading; s.spacing = 6
        heading.leadingAnchor.constraint(equalTo: s.leadingAnchor, constant: 4).isActive = true
        box.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        return s
    }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .left
        return l
    }

    /// Label/control rows: the first column is fixed, the second stretches.
    private func grid(_ rows: [[NSView]]) -> NSGridView {
        let g = NSGridView(views: rows)
        g.rowSpacing = 8; g.columnSpacing = 10
        g.rowAlignment = .firstBaseline
        g.column(at: 0).width = Self.labelWidth
        g.column(at: 0).xPlacement = .leading
        g.column(at: 1).xPlacement = .fill
        if g.numberOfColumns > 2 { g.column(at: 2).xPlacement = .trailing }
        return g
    }

    // MARK: Reading

    /// Puts the file's current values into the controls.
    private func refresh() {
        guard window != nil else { return }
        let (c, err) = ConfigurationStore.load()
        // A file that couldn't be used: the values shown would be defaults, not the user's. Disable.
        for ctl in controls { ctl.isEnabled = err == nil }
        cross.state = c.crossScreenFocus ? .on : .off
        hover.state = c.sameAppHover ? .on : .off
        follow.state = c.followOnSend ? .on : .off
        drag.state = c.dragToSnap ? .on : .off
        showMinimizedOpen(c.minimizedOpen)
        outer.doubleValue = c.gaps.clamped.outer; inner.doubleValue = c.gaps.clamped.inner
        outerLabel.stringValue = "\(Int(c.gaps.clamped.outer)) pt"; innerLabel.stringValue = "\(Int(c.gaps.clamped.inner)) pt"
        terminal.stringValue = c.terminalApp == AppConfiguration.defaultTerminalApp ? "" : c.terminalApp
        savedTerminal = terminal.stringValue
        login.state = host?.settingsLoginEnabled == true ? .on : .off
        let rules = c.appRules.count, names = c.workspaceLabels.count
        summary.stringValue = "App rules: \(rules) · workspace names: \(names). These and the rest are edited in config.jsonc; keys in Edit Shortcuts."
        if let err { show(notice: err) } else { show(notice: nil) }
    }

    private func show(notice text: String?) {
        notice.stringValue = text ?? ""
        notice.isHidden = text == nil
        window?.layoutIfNeeded()
        if let w = window, let content = w.contentView { w.setContentSize(content.fittingSize) }
    }

    // MARK: Writing

    private func apply(_ changes: [String: Any]) {
        let problem = host?.settingsApply(changes)
        show(notice: problem)
        if problem != nil { resyncControls() }
    }

    /// Back to what the file really says after a failed write (so a checkbox doesn't lie).
    private func resyncControls() {
        let (c, err) = ConfigurationStore.load()
        guard err == nil else { return }
        cross.state = c.crossScreenFocus ? .on : .off; hover.state = c.sameAppHover ? .on : .off
        follow.state = c.followOnSend ? .on : .off; drag.state = c.dragToSnap ? .on : .off
        showMinimizedOpen(c.minimizedOpen)
    }

    private func showMinimizedOpen(_ v: MinimizedOpen) {
        openCurrent.state = v == .current ? .on : .off
        openOrigin.state = v == .origin ? .on : .off
    }

    @objc private func minimizedOpenChanged(_ sender: NSButton) {
        guard let v = sender.identifier.flatMap({ MinimizedOpen(rawValue: $0.rawValue) }) else { return }
        showMinimizedOpen(v)
        apply(["minimizedOpen": v.rawValue])
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        apply([key: sender.state == .on])
    }

    @objc private func gapChanged(_ sender: NSSlider) {
        let v = Int(sender.doubleValue.rounded())
        (sender === outer ? outerLabel : innerLabel).stringValue = "\(v) pt"
        apply(["gaps": [sender.identifier?.rawValue ?? "outer": v]])
    }

    /// Tabbing away or closing the window also saves what was typed.
    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === terminal { terminalChanged() }
    }

    func windowWillClose(_ notification: Notification) { window?.makeFirstResponder(nil) }

    @objc private func terminalChanged() {
        let t = terminal.stringValue.trimmingCharacters(in: .whitespaces)
        guard t != savedTerminal else { return }
        savedTerminal = t
        apply(["terminalApp": t.isEmpty ? AppConfiguration.defaultTerminalApp : t])
    }

    @objc private func loginToggled() {
        host?.settingsToggleLogin()
        login.state = host?.settingsLoginEnabled == true ? .on : .off
    }

    @objc private func editConfig() { host?.settingsOpenConfig() }
    @objc private func editShortcuts() { host?.settingsOpenShortcuts() }

    @objc private func reloadConfig() {
        let problem = host?.settingsReload()
        refresh()
        if let problem { show(notice: problem) }
    }
}

/// The rounded, lightly filled box behind each block of settings; redrawn when light/dark changes.
private final class SettingsCard: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}
