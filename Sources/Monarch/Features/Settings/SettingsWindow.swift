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
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Monarch Settings"
        w.isReleasedWhenClosed = false                // closing hides it; the app keeps running
        w.delegate = self
        w.center()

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
            s.widthAnchor.constraint(equalToConstant: 200).isActive = true
        }
        terminal.placeholderString = AppConfiguration.defaultTerminalApp
        terminal.delegate = self
        terminal.target = self; terminal.action = #selector(terminalChanged)
        terminal.widthAnchor.constraint(equalToConstant: 240).isActive = true
        summary.font = .systemFont(ofSize: 11); summary.textColor = .secondaryLabelColor
        notice.font = .systemFont(ofSize: 11); notice.textColor = .systemRed
        notice.isHidden = true
        controls = [cross, hover, follow, drag, openCurrent, openOrigin, outer, inner, terminal]

        func row(_ label: String, _ slider: NSSlider, _ value: NSTextField) -> NSStackView {
            let l = NSTextField(labelWithString: label); l.widthAnchor.constraint(equalToConstant: 130).isActive = true
            value.widthAnchor.constraint(equalToConstant: 50).isActive = true
            let s = NSStackView(views: [l, slider, value]); s.spacing = 8
            return s
        }
        let termRow = NSStackView(views: [NSTextField(labelWithString: "Terminal app (bundle id)"), terminal]); termRow.spacing = 8
        let minLabel = NSTextField(labelWithString: "A minimized window picked in the overview (click or ↩):")
        let minGroup = NSStackView(views: [openCurrent, openOrigin])
        minGroup.orientation = .vertical; minGroup.alignment = .leading; minGroup.spacing = 4
        minGroup.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        let keys = NSButton(title: "Edit Shortcuts…", target: self, action: #selector(editShortcuts))
        let edit = NSButton(title: "Edit config.jsonc…", target: self, action: #selector(editConfig))
        let reload = NSButton(title: "Reload", target: self, action: #selector(reloadConfig))
        let buttons = NSStackView(views: [keys, edit, reload]); buttons.spacing = 8

        let stack = NSStackView(views: [
            heading("Focus"), cross, hover,
            heading("Workspaces"), follow, minLabel, minGroup,
            heading("Windows"), drag, row("Outer gap", outer, outerLabel), row("Inner gap", inner, innerLabel),
            heading("General"), login, termRow,
            summary, notice, buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: hover); stack.setCustomSpacing(16, after: minGroup)
        stack.setCustomSpacing(16, after: innerLabel.superview ?? inner); stack.setCustomSpacing(14, after: termRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            summary.widthAnchor.constraint(lessThanOrEqualToConstant: 410), notice.widthAnchor.constraint(lessThanOrEqualToConstant: 410),
        ])
        w.contentView = content
        w.setContentSize(content.fittingSize)
        window = w
        return w
    }

    private func heading(_ text: String) -> NSTextField {
        let t = NSTextField(labelWithString: text)
        t.font = .systemFont(ofSize: 11, weight: .semibold); t.textColor = .secondaryLabelColor
        return t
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
