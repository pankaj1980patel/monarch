import AppKit
import MonarchKit

extension NSScreen {
    /// The screen of the display with this CoreGraphics id (Cocoa coordinates, bottom-left origin).
    static func screen(for displayID: UInt32?) -> NSScreen? {
        guard let displayID else { return nil }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }
}
