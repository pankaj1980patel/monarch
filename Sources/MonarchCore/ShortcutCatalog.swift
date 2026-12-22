import Foundation

/// The actions the Shortcuts window lists, grouped and named for people. The numbered
/// families (workspace 1–10, send to N, tile N…) are edited as a family in config.jsonc.
public enum ShortcutCatalog {
    public struct Item: Sendable, Equatable { public let action: Action; public let title: String }
    public struct Group: Sendable, Equatable { public let title: String; public let items: [Item] }

    public static let groups: [Group] = [
        group("Place the window", [
            (.snapLeft, "Left half (again: ⅓, ⅔)"), (.snapRight, "Right half (again: ⅓, ⅔)"),
            (.snapTop, "Top half (again: ⅓, ⅔)"), (.snapBottom, "Bottom half (again: ⅓, ⅔)"),
            (.maximize, "Maximize (again: center)"),
            (.topLeft, "Top-left quarter"), (.topRight, "Top-right quarter"),
            (.bottomLeft, "Bottom-left quarter"), (.bottomRight, "Bottom-right quarter"),
            (.center, "Center"), (.centerThird, "Center third"),
            (.leftThird, "Left third"), (.rightThird, "Right third"),
            (.leftTwoThirds, "Left two-thirds"), (.rightTwoThirds, "Right two-thirds"),
            (.fillToggle, "Fill the screen (again: restore)"),
            (.windowGrow, "Grow"), (.windowShrink, "Shrink"),
            (.nudgeLeft, "Nudge left"), (.nudgeRight, "Nudge right"), (.nudgeUp, "Nudge up"), (.nudgeDown, "Nudge down"),
            (.arrangeAll, "Tile all windows on the screen"),
        ]),
        group("Screens, focus and swap", [
            (.moveScreenWest, "Window to the left screen"), (.moveScreenEast, "Window to the right screen"),
            (.moveScreenNextMaximize, "Window to the other screen, maximized"),
            (.focusOtherScreen, "Jump to the other screen"),
            (.focusWest, "Focus window left"), (.focusEast, "Focus window right"),
            (.focusNorth, "Focus window above"), (.focusSouth, "Focus window below"),
            (.swapWest, "Swap with window left"), (.swapEast, "Swap with window right"),
            (.swapNorth, "Swap with window above"), (.swapSouth, "Swap with window below"),
            (.toggleCrossScreenFocus, "Cross-screen focus on/off"), (.toggleSameAppHover, "Same-app hover focus on/off"),
        ]),
        group("Workspaces", [
            (.workspaceBackAndForth, "Back to the last workspace"),
            (.workspaceNext, "Next workspace"), (.workspacePrevious, "Previous workspace"),
            (.toggleOverview, "Overview"),
            (.toggleAppExpose, "App Exposé: windows of the focused app"),
            (.scratchpadToggle, "Scratchpad: show / hide"), (.scratchpadSet, "Make this the scratchpad window"),
            (.autoArrange, "Auto-arrange apps into workspaces"),
            (.pinWorkspace, "Pin window on this workspace"), (.pinGlobal, "Pin window on every workspace"),
            (.restoreAllWindows, "Bring back all hidden windows"), (.restoreAllWindowsAlt, "Bring back all hidden windows (second key)"),
        ]),
        group("Switcher", [
            (.switcherNext, "Next window"), (.switcherPrevious, "Previous window"),
            (.switcherWorkspaceNext, "Next window, this workspace"), (.switcherWorkspacePrevious, "Previous window, this workspace"),
        ]),
        group("Screenshots", [
            (.screenshotRegion, "Capture a region or window (annotate, copy, save)"),
            (.screenshotWindow, "Capture a window"), (.screenshotScreen, "Capture the screen to the clipboard"),
            (.screenshotText, "Copy text from the screen (OCR, QR codes)"),
            (.screenshotScroll, "Scrolling capture"), (.screenshotPin, "Pin a region above every window"),
        ]),
        group("Apps and helpers", [
            (.openTerminal, "Terminal: open or bring forward"), (.newTerminalWindow, "New terminal window"),
            (.showHelp, "Shortcut sheet"), (.reloadConfig, "Reload config.jsonc"), (.gestureStatus, "Gesture status"),
        ]),
    ]

    /// In a numbered family (set in config.jsonc, not listed here).
    public static func isNumbered(_ a: Action) -> Bool {
        a.switchWorkspace != nil || a.moveWorkspace != nil || a.moveFollowWorkspace != nil
            || a.gatherAppWorkspace != nil || a.sendAllWorkspace != nil || (a.arrangeCount ?? 0) > 0
    }

    private static func group(_ title: String, _ items: [(Action, String)]) -> Group {
        Group(title: title, items: items.map { Item(action: $0.0, title: $0.1) })
    }
}
