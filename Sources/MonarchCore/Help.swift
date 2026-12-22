/// The shortcut sheet (⌥ ?): sections of "keys  description" lines in two balanced columns.
public enum HelpSheet {
    public struct Row: Sendable, Equatable {
        public let keys: String; public let text: String
        public init(keys: String, text: String) { self.keys = keys; self.text = text }
    }
    public struct Section: Sendable, Equatable {
        public let title: String; public let rows: [Row]
        public init(title: String, rows: [Row]) { self.title = title; self.rows = rows }
    }

    /// Toggle states shown as [ON] / [OFF].
    public struct States: Sendable { public var cross: Bool; public var hover: Bool
        public init(cross: Bool, hover: Bool) { self.cross = cross; self.hover = hover } }

    /// Builds the sections from the live bindings (a rebound or disabled key shows as it is).
    /// `dockAppExpose`: the three-finger ↓ opens macOS's App Exposé (`gestures.appExpose: "dock"`).
    public static func sections(bindings: [Action: Shortcut], states: States, gestures: Bool,
                                dockAppExpose: Bool = false, alsoLeftGrid: Bool = false) -> [Section] {
        func k(_ a: Action) -> String? { bindings[a]?.description }
        func row(_ a: Action, _ text: String) -> Row? { k(a).map { Row(keys: $0, text: text) } }
        /// "⌥ 1" … "⌥ 9" as one row "⌥ 1…9", when all nine follow the pattern; "⌥ 1…9, 0" when
        /// the tenth workspace is on the same modifiers' 0 key.
        func family(_ first: Action, _ last: Action, _ tenth: Action? = nil, _ text: String) -> Row? {
            guard let a = k(first), let b = k(last), a.hasSuffix("1"), b.hasSuffix("9"),
                  a.dropLast() == b.dropLast() else { return nil }
            let zero = tenth.flatMap(k).map { $0.hasSuffix("0") && $0.dropLast() == a.dropLast() } ?? false
            return Row(keys: a + "…9" + (zero ? ", 0" : ""), text: text)
        }
        let on = { (b: Bool) in b ? "  [ON]" : "  [OFF]" }
        var out: [Section] = []
        func add(_ title: String, _ rows: [Row?]) {
            let r = rows.compactMap { $0 }
            if !r.isEmpty { out.append(Section(title: title, rows: r)) }
        }
        // The rule behind the default keys, for whichever grid is in use; left out once the
        // user has moved the grid keys.
        let right = bindings[.snapLeft] == Shortcut("alt+k"), left = bindings[.snapLeft] == Shortcut("alt+a")
        if right || left {
            let grid = right ? ["I O P", "K L ;", ", . /"] : ["Q W E", "A S D", "Z X C"]
            let rows = alsoLeftGrid && right ? zip(grid, ["Q W E", "A S D", "Z X C"]).map { "\($0)  ·  \($1)" } : grid
            let mid = right ? "L" : "S", edges = right ? "O K ; ." : "W A D X"
            add("How the keys work (thumb on ⌥)", [
                Row(keys: "⌥", text: "Place the window · go to a workspace"),
                Row(keys: "⌥⇧", text: "Other screen · send the window to a workspace"),
                Row(keys: "⌃⌥  ⌃⌥⇧", text: "Focus the window that way · swap with it"),
                Row(keys: "⌥⌘", text: "Step through workspaces · overview"),
                Row(keys: rows[0], text: "The keys are the screen:  ↖ ↑ ↗"),
                Row(keys: rows[1], text: "← ▣ →   (\(mid): maximize, again: center · repeat \(edges): ½ → ⅓ → ⅔)"),
                Row(keys: rows[2], text: "↙ ↓ ↘")])
        }
        add("Auto focus (mouse)", [
            row(.toggleCrossScreenFocus, "Cross-screen focus on/off" + on(states.cross)),
            row(.toggleSameAppHover, "Same-app hover focus on/off" + on(states.hover))])
        add("Snap", [
            row(.snapLeft, "Left ½ → ⅓ → ⅔ (repeat)"), row(.snapRight, "Right ½ → ⅓ → ⅔ (repeat)"),
            row(.snapTop, "Top ½ → ⅓ → ⅔ (repeat)"), row(.snapBottom, "Bottom ½ → ⅓ → ⅔ (repeat)"), row(.maximize, "Maximize (again: center)"),
            row(.center, "Center (70%)"), row(.topLeft, "Top-left ¼"), row(.topRight, "Top-right ¼"),
            row(.bottomLeft, "Bottom-left ¼"), row(.bottomRight, "Bottom-right ¼"),
            row(.leftThird, "Left ⅓"), row(.centerThird, "Center ⅓"), row(.rightThird, "Right ⅓"),
            row(.leftTwoThirds, "Left ⅔"), row(.rightTwoThirds, "Right ⅔"),
            k(.arrangeAll).map { Row(keys: String($0.dropLast()) + "1…9", text: "Tile top N windows (0 = all)") }])
        add("Two screens", [
            row(.moveScreenWest, "Window → left screen"), row(.moveScreenEast, "Window → right screen"),
            row(.moveScreenNextMaximize, "Other screen + maximize"), row(.focusOtherScreen, "Jump to other screen"),
            row(.focusWest, "Focus window left"), row(.focusEast, "Focus window right"),
            row(.focusNorth, "Focus window above"), row(.focusSouth, "Focus window below"),
            row(.fillToggle, "Full window (keeps other screen usable)")])
        add("Resize and swap", [
            row(.windowGrow, "Grow window"), row(.windowShrink, "Shrink window"),
            row(.nudgeLeft, "Nudge window left"), row(.nudgeRight, "Nudge window right"),
            row(.nudgeUp, "Nudge window up"), row(.nudgeDown, "Nudge window down"),
            row(.swapWest, "Swap with window left"), row(.swapEast, "Swap with window right"),
            row(.swapNorth, "Swap with window above"), row(.swapSouth, "Swap with window below")])
        add("Workspaces (per screen)", [
            family(.workspace1, .workspace9, .workspace10, "Show workspace N on screen under mouse (0 = 10)"),
            family(.moveToWorkspace1, .moveToWorkspace9, .moveToWorkspace10, "Send focused window to workspace N"),
            family(.sendAllToWorkspace1, .sendAllToWorkspace9, .sendAllToWorkspace10, "Send all windows on screen to workspace N"),
            family(.gatherApp1, .gatherApp9, .gatherApp10, "All windows of the focused app to workspace N"),
            row(.autoArrange, "Auto-arrange this screen's apps into workspaces (app rules, then by kind)"),
            row(.pinWorkspace, "Pin the focused window above the others on this workspace (again to unpin)"),
            row(.pinGlobal, "Pin the focused window above the others on every workspace (again to unpin)"),
            row(.workspaceBackAndForth, "Back to the previous workspace (again to return)"),
            row(.workspaceNext, "Next workspace"), row(.workspacePrevious, "Previous workspace"),
            family(.moveFollow1, .moveFollow9, .moveFollow10, "Send focused window to workspace N and go there"),
            gestures ? Row(keys: "4 fingers", text: "Swipe ← next / → previous workspace") : nil,
            row(.toggleOverview, "Overview" + (gestures ? " (also 3-finger swipe ↑)" : "")),
            row(.toggleAppExpose, "App Exposé: every window of the focused app" + (gestures && !dockAppExpose ? " (also 3-finger swipe ↓)" : "")),
            gestures && (dockAppExpose || k(.toggleAppExpose) == nil)
                ? Row(keys: "3 fingers", text: "Swipe ↓ " + (dockAppExpose ? "macOS's App Exposé" : "App Exposé") + " (again to close)") : nil,
            row(.scratchpadToggle, "Scratchpad window: show here / hide / focus"),
            row(.scratchpadSet, "Make the focused window the scratchpad window (again to clear)"),
            row(.restoreAllWindows, "Bring back all hidden windows"),
            k(.restoreAllWindows) == nil ? row(.restoreAllWindowsAlt, "Bring back all hidden windows") : nil])
        add("Switch (raises only one window)", [
            row(.switcherNext, "Last / next window (all workspaces)"),
            row(.switcherPrevious, "Previous window (all workspaces)"),
            row(.switcherWorkspaceNext, "Next window (this workspace)"),
            row(.switcherWorkspacePrevious, "Previous window (this workspace)"),
            k(.switcherNext) == nil ? nil : Row(keys: "⌘ W / ⌘ Q", text: "In the switcher: close the window / quit its app")])
        add("Screenshots", [
            row(.screenshotRegion, "Region or window: annotate, then ↩ copy, ⌘S save, ⌘P pin"),
            row(.screenshotWindow, "A window on its own"),
            row(.screenshotScreen, "The screen under the mouse, to the clipboard"),
            row(.screenshotText, "Copy the text (or QR code) in a region"),
            row(.screenshotScroll, "Scrolling capture: select, then scroll"),
            row(.screenshotPin, "Pin a region above every window")])
        add("Terminal", [
            row(.openTerminal, "Open the terminal, or bring it forward"),
            row(.newTerminalWindow, "New terminal window")])
        add("Helpers", [
            row(.showHelp, "This sheet"), row(.reloadConfig, "Reload config.jsonc"),
            row(.gestureStatus, "Gesture status and recent swipes")])
        return out
    }

    /// Sections split into two columns of near-equal height (whole sections only).
    public static func columns(_ sections: [Section]) -> (left: [Section], right: [Section]) {
        guard sections.count > 1 else { return (sections, []) }
        let heights = sections.map { $0.rows.count + 2 }
        let total = heights.reduce(0, +)
        var best = 1, bestH = Int.max, run = 0
        for k in 0..<sections.count - 1 {
            run += heights[k]
            let h = max(run, total - run)
            if h < bestH { best = k + 1; bestH = h }
        }
        return (Array(sections[..<best]), Array(sections[best...]))
    }
}
