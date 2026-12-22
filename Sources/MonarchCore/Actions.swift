/// Every action Monarch can bind to a shortcut. Raw values are the keys used in config.jsonc.
public enum Action: String, CaseIterable, Sendable, Codable {
    // Snapping (⌃⌥)
    case snapLeft = "snap.left"            // ½ → ⅓ → ⅔ on repeat
    case snapRight = "snap.right"
    case snapTop = "snap.top"
    case snapBottom = "snap.bottom"
    case maximize = "snap.maximize"
    case center = "snap.center"
    case topLeft = "snap.topLeft"
    case topRight = "snap.topRight"
    case bottomLeft = "snap.bottomLeft"
    case bottomRight = "snap.bottomRight"
    case leftThird = "snap.leftThird"
    case centerThird = "snap.centerThird"
    case rightThird = "snap.rightThird"
    case leftTwoThirds = "snap.leftTwoThirds"
    case rightTwoThirds = "snap.rightTwoThirds"
    // Screens
    case moveScreenWest = "screen.moveWest"
    case moveScreenEast = "screen.moveEast"
    case moveScreenNextMaximize = "screen.moveNextMaximize"
    case fillToggle = "window.fillToggle"
    // Auto focus
    case toggleCrossScreenFocus = "focus.toggleCrossScreen"
    case toggleSameAppHover = "focus.toggleSameAppHover"
    case focusOtherScreen = "focus.otherScreen"
    case focusWest = "focus.west"
    case focusEast = "focus.east"
    case focusNorth = "focus.north"
    case focusSouth = "focus.south"

    // Resize, move and swap the focused window
    case windowGrow = "window.grow", windowShrink = "window.shrink"
    case nudgeLeft = "window.nudge.left", nudgeRight = "window.nudge.right"
    case nudgeUp = "window.nudge.up", nudgeDown = "window.nudge.down"
    case swapWest = "window.swap.west", swapEast = "window.swap.east"
    case swapNorth = "window.swap.north", swapSouth = "window.swap.south"

    public var isSwapAction: Bool { rawValue.hasPrefix("window.swap.") }
    /// Nudge in units of `WindowResize.nudgeStep`: (dx, dy), nil for other actions.
    public var nudgeDirection: (dx: Int, dy: Int)? {
        switch self {
        case .nudgeLeft: (-1, 0)
        case .nudgeRight: (1, 0)
        case .nudgeUp: (0, -1)
        case .nudgeDown: (0, 1)
        default: nil
        }
    }
    public var swapDirection: FocusLogic.Direction? {
        switch self {
        case .swapWest: .west
        case .swapEast: .east
        case .swapNorth: .north
        case .swapSouth: .south
        default: nil
        }
    }

    // Arrange the top N windows of the screen under the mouse (0 = all)
    case arrangeAll = "arrange.all"
    case arrange1 = "arrange.1", arrange2 = "arrange.2", arrange3 = "arrange.3"
    case arrange4 = "arrange.4", arrange5 = "arrange.5", arrange6 = "arrange.6"
    case arrange7 = "arrange.7", arrange8 = "arrange.8", arrange9 = "arrange.9"

    // ⌘Tab switcher
    case switcherNext = "switcher.next"
    case switcherPrevious = "switcher.previous"
    case switcherWorkspaceNext = "switcher.workspaceNext"
    case switcherWorkspacePrevious = "switcher.workspacePrevious"

    public var isSwitcherAction: Bool { rawValue.hasPrefix("switcher.") }

    /// Holding the key repeats it: stepping through the switcher, nudging, growing / shrinking
    /// and moving focus. Everything else runs once per press (holding ⌥ Tab used to flip
    /// between two workspaces many times a second).
    public var repeatsWhenHeld: Bool {
        isSwitcherAction || nudgeDirection != nil || self == .windowGrow || self == .windowShrink
            || [.focusWest, .focusEast, .focusNorth, .focusSouth].contains(self)
    }

    // Workspaces: ⌥ N switches the screen under the mouse, ⌥⇧ N sends the focused window
    case workspace1 = "workspace.1", workspace2 = "workspace.2", workspace3 = "workspace.3"
    case workspace4 = "workspace.4", workspace5 = "workspace.5", workspace6 = "workspace.6"
    case workspace7 = "workspace.7", workspace8 = "workspace.8", workspace9 = "workspace.9"
    case workspace10 = "workspace.10"                          // the 0 key
    case moveToWorkspace1 = "workspace.move.1", moveToWorkspace2 = "workspace.move.2", moveToWorkspace3 = "workspace.move.3"
    case moveToWorkspace4 = "workspace.move.4", moveToWorkspace5 = "workspace.move.5", moveToWorkspace6 = "workspace.move.6"
    case moveToWorkspace7 = "workspace.move.7", moveToWorkspace8 = "workspace.move.8", moveToWorkspace9 = "workspace.move.9"
    case moveToWorkspace10 = "workspace.move.10"
    // ⌃⌥⇧ N: sends every window showing on the screen under the mouse to workspace N
    case sendAllToWorkspace1 = "workspace.sendAll.1", sendAllToWorkspace2 = "workspace.sendAll.2", sendAllToWorkspace3 = "workspace.sendAll.3"
    case sendAllToWorkspace4 = "workspace.sendAll.4", sendAllToWorkspace5 = "workspace.sendAll.5", sendAllToWorkspace6 = "workspace.sendAll.6"
    case sendAllToWorkspace7 = "workspace.sendAll.7", sendAllToWorkspace8 = "workspace.sendAll.8", sendAllToWorkspace9 = "workspace.sendAll.9"
    /// No default key: ⌃⌥⇧ 0 brings back all windows.
    case sendAllToWorkspace10 = "workspace.sendAll.10"
    // ⌃⇧ N: every window of the focused app to workspace N (0 = 10)
    case gatherApp1 = "workspace.gatherApp.1", gatherApp2 = "workspace.gatherApp.2", gatherApp3 = "workspace.gatherApp.3"
    case gatherApp4 = "workspace.gatherApp.4", gatherApp5 = "workspace.gatherApp.5", gatherApp6 = "workspace.gatherApp.6"
    case gatherApp7 = "workspace.gatherApp.7", gatherApp8 = "workspace.gatherApp.8", gatherApp9 = "workspace.gatherApp.9"
    case gatherApp10 = "workspace.gatherApp.10"
    // ⌥⇧ N that always follows the window (no default key; "followOnSend" makes ⌥⇧ N do it too)
    case moveFollow1 = "workspace.moveFollow.1", moveFollow2 = "workspace.moveFollow.2", moveFollow3 = "workspace.moveFollow.3"
    case moveFollow4 = "workspace.moveFollow.4", moveFollow5 = "workspace.moveFollow.5", moveFollow6 = "workspace.moveFollow.6"
    case moveFollow7 = "workspace.moveFollow.7", moveFollow8 = "workspace.moveFollow.8", moveFollow9 = "workspace.moveFollow.9"
    case moveFollow10 = "workspace.moveFollow.10"
    /// ⌥ Tab: the workspace this screen showed before the current one.
    case workspaceBackAndForth = "workspace.backAndForth"
    /// ⌃⌥ ] and ⌃⌥ [: next / previous workspace, like the four-finger swipe (stops at the ends).
    case workspaceNext = "workspace.next"
    case workspacePrevious = "workspace.previous"
    case restoreAllWindows = "workspace.restoreAll"
    /// ⌥⇧ [: every app on the screen under the mouse onto a workspace of its kind (see `AutoArrange`).
    case autoArrange = "workspace.autoArrange"
    /// ⌃⌥ P: keeps the focused window above the others on its workspace (again to unpin).
    case pinWorkspace = "workspace.pin"
    /// ⌥⌘ P: keeps the focused window above the others, on every workspace of its screen.
    case pinGlobal = "workspace.pinGlobal"
    /// A second key for the same thing (⌃⌥⌘ A).
    case restoreAllWindowsAlt = "workspace.restoreAll.alt"

    public var isWorkspaceAction: Bool { rawValue.hasPrefix("workspace.") }
    /// ⌃⌥⇧ 0 or ⌃⌥⌘ A: every hidden window back.
    public var isRestoreAll: Bool { self == .restoreAllWindows || self == .restoreAllWindowsAlt }

    // Overview (custom Mission Control)
    case toggleOverview = "overview.toggle"
    /// Monarch's App Exposé: every window of the focused app (also the three-finger swipe ↓).
    case toggleAppExpose = "appExpose.toggle"

    // Terminal (the app in config.jsonc's "terminalApp", iTerm by default)
    case openTerminal = "app.terminal"                      // open it, or bring it forward
    case newTerminalWindow = "app.terminal.newWindow"       // a new window

    public var isTerminalAction: Bool { rawValue.hasPrefix("app.terminal") }

    // Scratchpad: one marked window, hidden and shown on demand
    case scratchpadToggle = "scratchpad.toggle"
    case scratchpadSet = "scratchpad.set"
    public var isScratchpadAction: Bool { rawValue.hasPrefix("scratchpad.") }

    // Screenshots
    case screenshotRegion = "screenshot.region"     // select (or click a window), annotate, copy / save
    case screenshotWindow = "screenshot.window"     // click a window: just that window
    case screenshotScreen = "screenshot.screen"     // the screen under the mouse, straight to the clipboard
    case screenshotText = "screenshot.text"         // select: its text (or QR code) to the clipboard
    case screenshotScroll = "screenshot.scroll"     // select, then scroll: one tall picture
    case screenshotPin = "screenshot.pin"           // select: it floats above every window
    public var isScreenshotAction: Bool { rawValue.hasPrefix("screenshot.") }

    // Helpers
    case showHelp = "help.show"                  // the shortcut sheet
    case reloadConfig = "config.reload"
    case gestureStatus = "gestures.status"       // gesture settings, Dock state and recent swipes
    /// ⌥ N: the workspace to switch to.
    public var switchWorkspace: Int? {
        rawValue.hasPrefix("workspace.") ? Int(rawValue.dropFirst(10)) : nil
    }
    /// ⌥⇧ N: the workspace to send the focused window to.
    public var moveWorkspace: Int? { rawValue.hasPrefix("workspace.move.") ? Int(rawValue.dropFirst(15)) : nil }
    /// Send the focused window to workspace N and switch there with it.
    public var moveFollowWorkspace: Int? { rawValue.hasPrefix("workspace.moveFollow.") ? Int(rawValue.dropFirst(21)) : nil }
    /// ⌃⇧ N: the workspace to gather every window of the focused app on.
    public var gatherAppWorkspace: Int? { rawValue.hasPrefix("workspace.gatherApp.") ? Int(rawValue.dropFirst(20)) : nil }
    /// ⌃⌥⇧ N: the workspace to send every window on the screen under the mouse to.
    public var sendAllWorkspace: Int? { rawValue.hasPrefix("workspace.sendAll.") ? Int(rawValue.dropFirst(18)) : nil }

    /// For arrange actions: how many windows (0 = all). Nil for every other action.
    public var arrangeCount: Int? {
        guard rawValue.hasPrefix("arrange.") else { return nil }
        return self == .arrangeAll ? 0 : Int(rawValue.dropFirst("arrange.".count))
    }

    /// Handled by the auto-focus feature rather than snapping.
    public var isFocusAction: Bool { rawValue.hasPrefix("focus.") }

    /// The default shortcuts.
    public var defaultShortcut: String {
        switch self {
        case .snapLeft: "alt+k"
        case .snapRight: "alt+;"
        case .snapTop: "alt+o"
        case .snapBottom: "alt+."
        case .maximize: "alt+l"
        case .center: ""
        case .topLeft: "alt+i"
        case .topRight: "alt+p"
        case .bottomLeft: "alt+,"
        case .bottomRight: "alt+/"
        case .leftThird: ""
        case .centerThird: "ctrl+alt+f"
        case .rightThird: ""
        case .leftTwoThirds: ""
        case .rightTwoThirds: ""
        case .moveScreenWest: "alt+shift+k"
        case .moveScreenEast: "alt+shift+;"
        case .moveScreenNextMaximize: "alt+shift+l"
        case .fillToggle: "alt+f"
        case .toggleCrossScreenFocus: "ctrl+alt+m"
        case .toggleSameAppHover: "ctrl+alt+h"
        case .focusOtherScreen: "alt+g"
        case .focusWest: "ctrl+alt+k"
        case .focusEast: "ctrl+alt+;"
        case .focusNorth: "ctrl+alt+o"
        case .focusSouth: "ctrl+alt+."
        case .workspace1, .workspace2, .workspace3, .workspace4, .workspace5,
             .workspace6, .workspace7, .workspace8, .workspace9:
            "alt+" + rawValue.dropFirst(10)
        case .workspace10: "alt+0"
        case .moveToWorkspace10: "alt+shift+0"
        case .sendAllToWorkspace10: "ctrl+alt+shift+0"
        case .moveFollow1, .moveFollow2, .moveFollow3, .moveFollow4, .moveFollow5,
             .moveFollow6, .moveFollow7, .moveFollow8, .moveFollow9, .moveFollow10: ""
        case .workspaceBackAndForth: "alt+tab"
        case .workspaceNext: "alt+cmd+tab"
        case .workspacePrevious: "alt+cmd+shift+tab"
        case .moveToWorkspace1, .moveToWorkspace2, .moveToWorkspace3, .moveToWorkspace4, .moveToWorkspace5,
             .moveToWorkspace6, .moveToWorkspace7, .moveToWorkspace8, .moveToWorkspace9:
            "alt+shift+" + rawValue.dropFirst(15)
        case .sendAllToWorkspace1, .sendAllToWorkspace2, .sendAllToWorkspace3, .sendAllToWorkspace4, .sendAllToWorkspace5,
             .sendAllToWorkspace6, .sendAllToWorkspace7, .sendAllToWorkspace8, .sendAllToWorkspace9:
            "ctrl+alt+shift+" + rawValue.dropFirst(18)
        case .gatherApp1, .gatherApp2, .gatherApp3, .gatherApp4, .gatherApp5,
             .gatherApp6, .gatherApp7, .gatherApp8, .gatherApp9:
            "ctrl+shift+" + rawValue.dropFirst(20)
        case .gatherApp10: "ctrl+shift+0"
        case .restoreAllWindows: "alt+shift+r"
        case .restoreAllWindowsAlt: ""
        case .autoArrange: "alt+shift+["
        case .pinWorkspace: "ctrl+alt+p"
        case .pinGlobal: "alt+cmd+p"
        case .toggleOverview: "alt+cmd+space"
        case .toggleAppExpose: "alt+cmd+shift+space"
        case .openTerminal: ""
        case .newTerminalWindow: ""
        case .windowGrow: "ctrl+alt+="
        case .windowShrink: "ctrl+alt+-"
        case .nudgeLeft, .nudgeRight, .nudgeUp, .nudgeDown: ""
        case .swapWest: "ctrl+alt+shift+k"
        case .swapEast: "ctrl+alt+shift+;"
        case .swapNorth: "ctrl+alt+shift+o"
        case .swapSouth: "ctrl+alt+shift+."
        case .scratchpadToggle: "alt+`"
        case .scratchpadSet: "alt+shift+`"
        // ⌘⇧ 3 / 4 / 5 stay macOS's own. ⌘⇧ X is the key macshot uses; ⌘⇧ 1 is free.
        case .screenshotRegion: "cmd+shift+x"
        case .screenshotText: "cmd+shift+1"
        case .screenshotWindow, .screenshotScreen, .screenshotScroll, .screenshotPin: ""
        case .showHelp: "alt+shift+/"
        case .reloadConfig: "ctrl+alt+shift+r"
        case .gestureStatus: "ctrl+alt+shift+g"
        case .switcherNext: "cmd+tab"
        case .switcherPrevious: "cmd+shift+tab"
        // Unbound: ⌘` stays macOS's own (next window of the same app).
        case .switcherWorkspaceNext: ""
        case .switcherWorkspacePrevious: ""
        case .arrangeAll: "ctrl+alt+cmd+0"
        case .arrange1, .arrange2, .arrange3, .arrange4, .arrange5,
             .arrange6, .arrange7, .arrange8, .arrange9:
            "ctrl+alt+cmd+" + rawValue.dropFirst("arrange.".count)
        }
    }
}

/// What a snapping action does to the focused window.
public enum SnapPlan: Sendable, Equatable {
    case unit(UnitRect)
    case cycle(key: String, [UnitRect])
}

public enum SnapLayouts {
    public static func plan(for action: Action) -> SnapPlan? {
        switch action {
        case .snapLeft: .cycle(key: "left", [UnitRect(0, 0, 0.5, 1), UnitRect(0, 0, 1.0 / 3, 1), UnitRect(0, 0, 2.0 / 3, 1)])
        case .snapRight: .cycle(key: "right", [UnitRect(0.5, 0, 0.5, 1), UnitRect(2.0 / 3, 0, 1.0 / 3, 1), UnitRect(1.0 / 3, 0, 2.0 / 3, 1)])
        case .snapTop: .cycle(key: "top", [UnitRect(0, 0, 1, 0.5), UnitRect(0, 0, 1, 1.0 / 3), UnitRect(0, 0, 1, 2.0 / 3)])
        case .snapBottom: .cycle(key: "bottom", [UnitRect(0, 0.5, 1, 0.5), UnitRect(0, 2.0 / 3, 1, 1.0 / 3), UnitRect(0, 1.0 / 3, 1, 2.0 / 3)])
        case .maximize: .unit(UnitRect(0, 0, 1, 1))
        case .center: .unit(UnitRect(0.15, 0.15, 0.7, 0.7))
        case .topLeft: .unit(UnitRect(0, 0, 0.5, 0.5))
        case .topRight: .unit(UnitRect(0.5, 0, 0.5, 0.5))
        case .bottomLeft: .unit(UnitRect(0, 0.5, 0.5, 0.5))
        case .bottomRight: .unit(UnitRect(0.5, 0.5, 0.5, 0.5))
        case .leftThird: .unit(UnitRect(0, 0, 1.0 / 3, 1))
        case .centerThird: .unit(UnitRect(1.0 / 3, 0, 1.0 / 3, 1))
        case .rightThird: .unit(UnitRect(2.0 / 3, 0, 1.0 / 3, 1))
        case .leftTwoThirds: .unit(UnitRect(0, 0, 2.0 / 3, 1))
        case .rightTwoThirds: .unit(UnitRect(1.0 / 3, 0, 2.0 / 3, 1))
        default: nil
        }
    }
}
