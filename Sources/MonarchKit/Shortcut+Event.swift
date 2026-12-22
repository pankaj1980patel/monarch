import AppKit
import MonarchCore

extension Shortcut {
    /// A key event's ⌃ ⌥ ⇧ ⌘ as Carbon modifier masks, for the shortcut recorders.
    public static func modifiers(of event: NSEvent) -> UInt32 {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if f.contains(.control) { mods |= control }
        if f.contains(.option) { mods |= option }
        if f.contains(.shift) { mods |= shift }
        if f.contains(.command) { mods |= cmd }
        return mods
    }
}
