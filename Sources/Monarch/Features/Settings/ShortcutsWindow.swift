import AppKit
import MonarchCore
import MonarchKit

/// Pick each action's key: click its key, press the new combination. Esc cancels, ⌫ clears
/// (no key), ↺ goes back to the default. A key another action or app shortcut uses is refused
/// with its owner named, so the file never gets a duplicate. The key grid (right, left, both)
/// sits on top; a key picked here stays as picked whatever the grid says.
///
/// While a key is being recorded, Monarch's own shortcuts are paused: otherwise pressing ⌥ K
/// would snap a window instead of being recorded.
@MainActor
final class ShortcutsWindow: NSObject, NSWindowDelegate {
    private weak var host: SettingsHost?
    private var window: NSWindow?
    private let grid = NSPopUpButton()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private var keyButtons: [Action: NSButton] = [:]
    private var recording: Action?
    private var monitor: Any?
    private var config = AppConfiguration()

    init(host: SettingsHost) {
        self.host = host
        super.init()
    }

    func show() {
        let w = window ?? build()
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    // MARK: Build

    private func build() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Monarch Shortcuts"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.minSize = NSSize(width: 520, height: 360)

        grid.addItems(withTitles: ["Right hand: I O P / K L ; / , . /", "Left hand: Q W E / A S D / Z X C", "Both"])
        grid.target = self; grid.action = #selector(gridChanged)
        let gridRow = NSStackView(views: [NSTextField(labelWithString: "Key grid"), grid]); gridRow.spacing = 8
        let hint = NSTextField(wrappingLabelWithString:
            "Click a key, then press the new one. Esc cancels, ⌫ removes the key, ↺ restores the default. "
            + "Keys you pick stay as picked whatever the grid says, so you can mix both hands. "
            + "Numbered keys (workspace 1–10, send to N, tile N) are set in config.jsonc.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        notice.font = .systemFont(ofSize: 11); notice.textColor = .systemRed
        notice.isHidden = true

        let list = NSStackView()
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 4
        for g in ShortcutCatalog.groups {
            let h = NSTextField(labelWithString: g.title)
            h.font = .systemFont(ofSize: 11, weight: .semibold); h.textColor = .secondaryLabelColor
            list.addArrangedSubview(h)
            list.setCustomSpacing(6, after: h)
            for item in g.items { list.addArrangedSubview(row(item)) }
            if let last = list.arrangedSubviews.last { list.setCustomSpacing(14, after: last) }
        }
        list.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 2),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        let stack = NSStackView(views: [gridRow, hint, notice, scroll])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor), notice.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        w.contentView = content
        w.center()
        window = w
        return w
    }

    private func row(_ item: ShortcutCatalog.Item) -> NSView {
        let label = NSTextField(labelWithString: item.title)
        label.lineBreakMode = .byTruncatingTail
        label.widthAnchor.constraint(equalToConstant: 270).isActive = true
        let key = NSButton(title: "", target: self, action: #selector(keyClicked(_:)))
        key.identifier = NSUserInterfaceItemIdentifier(item.action.rawValue)
        key.widthAnchor.constraint(equalToConstant: 130).isActive = true
        keyButtons[item.action] = key
        let reset = NSButton(title: "↺", target: self, action: #selector(resetClicked(_:)))
        reset.identifier = NSUserInterfaceItemIdentifier(item.action.rawValue)
        reset.bezelStyle = .inline
        reset.toolTip = "Restore the default key"
        let r = NSStackView(views: [label, key, reset]); r.spacing = 8
        return r
    }

    // MARK: Reading

    private func refresh() {
        let (c, err) = ConfigurationStore.load()
        config = c
        grid.selectItem(at: [KeyGrid.right, .left, .both].firstIndex(of: c.keyGrid) ?? 0)
        let bound = Dictionary(c.resolvedBindings().bindings.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        let extras = Dictionary(c.gridExtras().map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        for (a, b) in keyButtons where a != recording {
            var title = bound[a]?.description ?? "—"
            if let e = extras[a] { title += "  ·  " + e.description }
            b.title = title
        }
        for b in keyButtons.values { b.isEnabled = err == nil }
        grid.isEnabled = err == nil
        show(notice: err)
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
        host?.settingsPauseShortcuts(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.recorded(e) ?? false } ? nil : e
        }
    }

    /// True when the event was used (and must not reach the window).
    private func recorded(_ e: NSEvent) -> Bool {
        guard let a = recording else { return false }
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if f.contains(.control) { mods |= Shortcut.control }
        if f.contains(.option) { mods |= Shortcut.option }
        if f.contains(.shift) { mods |= Shortcut.shift }
        if f.contains(.command) { mods |= Shortcut.cmd }
        let code = UInt32(e.keyCode)
        if mods == 0 && code == 53 { stopRecording(); return true }                        // Esc: cancel
        if mods == 0 && (code == 51 || code == 117) { save(a, ""); return true }          // ⌫: no key
        guard let s = Shortcut(keyCode: code, modifiers: mods) else {
            show(notice: "Monarch can't use that key. Try a letter, number, arrow or F-key."); return true
        }
        guard mods != 0 else {
            show(notice: "Add at least one of ⌃ ⌥ ⇧ ⌘: a key on its own would stop working for typing."); return true
        }
        if let owner = config.owner(of: s, except: a) {
            show(notice: "\(s.description) is already used by \(title(of: owner)). Pick another key, or change that one first.")
            return true
        }
        save(a, s.configText)
        return true
    }

    private func save(_ a: Action, _ text: String) {
        stopRecording()
        let problem = host?.settingsApply(["bindings": [a.rawValue: text]])
        refresh()
        if let problem { show(notice: problem) }
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard recording != nil else { return }
        recording = nil
        host?.settingsPauseShortcuts(false)
        refresh()
    }

    @objc private func resetClicked(_ sender: NSButton) {
        guard let a = sender.identifier.flatMap({ Action(rawValue: $0.rawValue) }) else { return }
        stopRecording()
        if let d = Shortcut(config.defaultShortcut(for: a)), let owner = config.owner(of: d, except: a) {
            show(notice: "The default \(d.description) is used by \(title(of: owner)). Change that one first.")
            return
        }
        // Out of the file, so the action follows the defaults (and the key grid) again.
        let problem = host?.settingsApply(["bindings": [a.rawValue: NSNull()]])
        refresh()
        if let problem { show(notice: problem) }
    }

    @objc private func gridChanged() {
        stopRecording()
        let g = [KeyGrid.right, .left, .both][max(0, grid.indexOfSelectedItem)]
        let problem = host?.settingsApply(["keyGrid": g.rawValue])
        refresh()
        if let problem { show(notice: problem) }
    }

    private func title(of owner: String) -> String {
        guard let a = Action(rawValue: owner) else { return owner }
        let t = ShortcutCatalog.groups.flatMap(\.items).first { $0.action == a }?.title ?? owner
        return "“\(t)”"
    }

    func windowWillClose(_ notification: Notification) { stopRecording() }
    func windowDidResignKey(_ notification: Notification) { stopRecording() }
}

/// Top-down document view, so the list starts at the top of the scroll view.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
