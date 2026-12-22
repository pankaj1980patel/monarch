import AppKit
import MonarchKit

/// The brightness part of a menu bar menu: a slider per display, then Auto Brightness. Monarch
/// and Monarch Displays both build their menus with it.
@MainActor
public final class BrightnessMenu: NSObject {
    private let brightness: BrightnessController
    /// The open menu's sliders, by display UUID (rebuilt with the menu).
    private var rows: [String: BrightnessRow] = [:]

    public init(brightness: BrightnessController) {
        self.brightness = brightness
    }

    /// Adds the sliders and Auto Brightness to `menu` (being built for opening).
    public func add(to menu: NSMenu) {
        brightness.refreshNativeLevels()
        rows = [:]
        let source = brightness.autoSource
        for s in brightness.screens {
            var note = s.probing ? "checking DDC…" : s.method == .software ? "software dimming" : s.method == .ddc ? "DDC" : ""
            if brightness.isAuto, let source, s.uuid != source.uuid { note += note.isEmpty ? "follows \(source.name)" : ", auto" }
            let row = BrightnessRow(uuid: s.uuid, name: s.name, note: note, level: s.level) { [unowned self] uuid, v in
                brightness.setLevel(v, for: uuid)
            }
            rows[s.uuid] = row
            let item = NSMenuItem()
            item.view = row
            menu.addItem(item)
        }
        let auto = NSMenuItem(title: "Auto Brightness (follow the Mac)", action: #selector(toggleAuto), keyEquivalent: "")
        auto.target = self
        auto.state = brightness.isAuto ? .on : .off
        auto.toolTip = "macOS adjusts the built-in screen to the room's light; the other displays follow it. Drag a display's slider to set how much brighter or darker it stays."
        menu.addItem(auto)
        if source == nil {
            auto.isEnabled = false
            menu.addItem(Self.info("    Needs the built-in screen (lid open) or an Apple display"))
        }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "app.monitorcontrol.MonitorControl").isEmpty {
            menu.addItem(Self.info("    ⚠︎ MonitorControl is running: it dims the same screens (quit it)"))
        }
    }

    /// Moves the open menu's sliders to the current levels (call from `onChange`).
    public func update() {
        for s in brightness.screens { rows[s.uuid]?.update(s.level) }
    }

    @objc private func toggleAuto() { brightness.setAuto(!brightness.isAuto) }

    private static func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }
}
