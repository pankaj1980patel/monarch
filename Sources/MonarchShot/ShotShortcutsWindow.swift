import AppKit
import MonarchCore
import MonarchKit

/// Monarch Shot's keys, one per capture mode: click a key, press the new combination. Esc
/// cancels, ⌫ removes the key, ↺ goes back to the default. A key another mode already uses is
/// refused with that mode named; one another app holds is kept but flagged, as it won't work
/// until that app lets go.
///
/// While a key is being recorded Monarch Shot's own keys are paused: otherwise pressing ⌘⇧ X
/// would start a capture instead of being recorded.
@MainActor
final class ShotShortcutsWindow: NSObject, NSWindowDelegate {
    /// What the window needs from the app.
    struct Host {
        /// The capture modes, in menu order, with their titles.
        let modes: [(Action, String)]
        /// The key each mode has now (its own or the default); nil for none.
        let key: (Action) -> Shortcut?
        /// Whether the key each mode has now is its default.
        let isDefault: (Action) -> Bool
        /// Saves a mode's key: a shortcut's text, "" for no key, nil for the default. Answers
        /// why it doesn't work, or nil.
        let save: (Action, String?) -> String?
        /// Lets go of the keys while recording (true) and takes them back (false).
        let pause: (Bool) -> Void
    }

    private let host: Host
    private var window: NSWindow?
    private let notice = NSTextField(wrappingLabelWithString: "")
    private var keyButtons: [Action: NSButton] = [:]
    private var resetButtons: [Action: NSButton] = [:]
    private var recording: Action?
    private var monitor: Any?

    init(host: Host) {
        self.host = host
        super.init()
    }

    func show() {
        let w = window ?? build()
        refresh()
        show(notice: nil)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    // MARK: Build

    private func build() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Monarch Shot Shortcuts"
        w.isReleasedWhenClosed = false
        w.delegate = self

        let hint = NSTextField(wrappingLabelWithString:
            "Click a key, then press the new one. Esc cancels, ⌫ removes the key, ↺ restores the default.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        notice.font = .systemFont(ofSize: 11); notice.textColor = .systemRed
        notice.isHidden = true

        let rows = NSStackView(views: host.modes.map { row($0.0, $0.1) })
        rows.orientation = .vertical; rows.alignment = .leading; rows.spacing = 6

        let stack = NSStackView(views: [hint, rows, notice])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor),
            notice.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        w.contentView = content
        w.center()
        window = w
        return w
    }

    private func row(_ action: Action, _ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let key = NSButton(title: "", target: self, action: #selector(keyClicked(_:)))
        key.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
        key.widthAnchor.constraint(equalToConstant: 130).isActive = true
        keyButtons[action] = key
        let reset = NSButton(title: "↺", target: self, action: #selector(resetClicked(_:)))
        reset.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
        reset.bezelStyle = .inline
        reset.toolTip = "Restore the default key"
        resetButtons[action] = reset
        let r = NSStackView(views: [label, key, reset]); r.spacing = 8
        return r
    }

    private func refresh() {
        for (a, b) in keyButtons where a != recording {
            b.title = host.key(a)?.description ?? "—"
        }
        for (a, b) in resetButtons { b.isEnabled = !host.isDefault(a) }
    }

    private func show(notice text: String?) {
        notice.stringValue = text ?? ""
        notice.isHidden = text == nil
    }

    // MARK: Recording

    @objc private func keyClicked(_ sender: NSButton) {
        guard let a = sender.identifier.flatMap({ Action(rawValue: $0.rawValue) }) else { return }
        if recording == a { stopRecording(); return }
        stopRecording()
        recording = a
        sender.title = "Press keys…"
        show(notice: nil)
        host.pause(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.recorded(e) ?? false } ? nil : e
        }
    }

    /// True when the event was used (and must not reach the window).
    private func recorded(_ e: NSEvent) -> Bool {
        guard let a = recording else { return false }
        let mods = Shortcut.modifiers(of: e)
        let code = UInt32(e.keyCode)
        if mods == 0 && code == 53 { stopRecording(); return true }                        // Esc: cancel
        if mods == 0 && (code == 51 || code == 117) { save(a, ""); return true }          // ⌫: no key
        guard let s = Shortcut(keyCode: code, modifiers: mods) else {
            show(notice: "That key can't be used. Try a letter, number, arrow or F-key."); return true
        }
        guard mods != 0 else {
            show(notice: "Add at least one of ⌃ ⌥ ⇧ ⌘: a key on its own would stop working for typing."); return true
        }
        if let owner = host.modes.first(where: { $0.0 != a && host.key($0.0) == s }) {
            show(notice: "\(s.description) is already used by “\(owner.1)”. Pick another key, or change that one first.")
            return true
        }
        save(a, s.configText)
        return true
    }

    private func save(_ a: Action, _ text: String?) {
        stopRecording(resume: false)
        let problem = host.save(a, text)          // takes the keys back, with the new one
        refresh()
        show(notice: problem)
    }

    private func stopRecording(resume: Bool = true) {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard recording != nil else { return }
        recording = nil
        if resume { host.pause(false) }
        refresh()
    }

    @objc private func resetClicked(_ sender: NSButton) {
        guard let a = sender.identifier.flatMap({ Action(rawValue: $0.rawValue) }) else { return }
        stopRecording()
        if let d = Shortcut(a.defaultShortcut),
           let owner = host.modes.first(where: { $0.0 != a && host.key($0.0) == d }) {
            show(notice: "The default \(d.description) is used by “\(owner.1)”. Change that one first.")
            return
        }
        save(a, nil)
    }

    func windowWillClose(_ notification: Notification) { stopRecording() }
    func windowDidResignKey(_ notification: Notification) { stopRecording() }
}
