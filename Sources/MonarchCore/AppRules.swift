import CoreGraphics
import Foundation

/// One entry of config.jsonc's "appRules": where the new windows of an app go, or that
/// Monarch leaves them alone. Decoding is lenient (a wrong type counts as "not given") so one
/// bad entry is reported by `validate()` instead of costing the whole file.
public struct AppRule: Codable, Sendable, Equatable {
    /// Bundle id of the app (case-insensitive).
    public var app: String
    /// Workspace 1–10 for its new windows. Nil: the workspace showing on the target display.
    public var workspace: Int?
    /// Which display: see `AppRules.display(for:in:)`. Nil: wherever the window opens.
    public var display: String?
    /// Never moved by Monarch (see `AppRules`). Wins over `workspace` and `display`.
    public var ignore: Bool?

    public init(app: String, workspace: Int? = nil, display: String? = nil, ignore: Bool? = nil) {
        self.app = app; self.workspace = workspace; self.display = display; self.ignore = ignore
    }

    private enum CodingKeys: String, CodingKey { case app, workspace, display, ignore }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = (try? c.decodeIfPresent(String.self, forKey: .app)) ?? ""
        workspace = try? c.decodeIfPresent(Int.self, forKey: .workspace)
        display = try? c.decodeIfPresent(String.self, forKey: .display)
        ignore = try? c.decodeIfPresent(Bool.self, forKey: .ignore)
    }

    public var isIgnore: Bool { ignore == true }
    public var normalizedApp: String { app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// What is wrong with this entry, or nil.
    public var problem: String? {
        if normalizedApp.isEmpty { return "app is empty" }
        if let w = workspace, !(1...WorkspaceState.count).contains(w) { return "workspace \(w) is outside 1…\(WorkspaceState.count)" }
        if let d = display, d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "display is empty" }
        if !isIgnore && workspace == nil && display == nil { return "has no workspace, display or ignore, so it does nothing" }
        return nil
    }
}

/// App rules: matching, display selectors and where a new window goes.
///
/// - **Assign** (`workspace` / `display`): when a NEW window of the app appears (not the
///   windows already open at launch), it is moved to that display and workspace without
///   switching what the user sees.
/// - **Ignore**: Monarch never moves the app's windows. They aren't parked when a workspace
///   is left (they stay on screen on every workspace), and aren't sent by send-all, gather,
///   ⌥⇧ N or the overview, or tiled by arrange. Snapping the focused window by hand still
///   works, and the switcher and overview still list them.
public enum AppRules {
    /// The first usable rule for a bundle id.
    public static func match(_ rules: [AppRule], bundleID: String) -> AppRule? {
        let id = bundleID.lowercased()
        return rules.first { $0.problem == nil && $0.normalizedApp == id }
    }

    /// Lowercased bundle ids Monarch must leave alone.
    public static func ignoredBundles(_ rules: [AppRule]) -> Set<String> {
        Set(rules.filter { $0.problem == nil && $0.isIgnore }.map(\.normalizedApp))
    }

    /// Entries that are usable (the rest are dropped at launch).
    public static func usable(_ rules: [AppRule]) -> [AppRule] { rules.filter { $0.problem == nil } }

    /// Messages for `validate()`, one per bad entry, plus a repeated app (the first one wins).
    public static func problems(_ rules: [AppRule]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for (i, r) in rules.enumerated() {
            if let p = r.problem { out.append("appRules[\(i)]: \(p)"); continue }
            if !seen.insert(r.normalizedApp).inserted { out.append("appRules[\(i)]: \(r.app) is listed twice (the first rule is used)") }
        }
        return out
    }

    /// The display a selector names, case-insensitive. Displays are ordered left to right:
    /// - `main` / `primary`: the display with the menu bar (origin 0,0)
    /// - `builtin`: the laptop's own screen; `external`: the first other one
    /// - `left` / `right`: the leftmost / rightmost (the only display is both)
    /// - `1`, `2`, …: position from the left
    /// - anything else: part of the display's name
    /// Nil when nothing matches (the window then stays on its own display).
    public static func display(for selector: String, in displays: [Display]) -> Display? {
        let s = selector.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = displays.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        guard !s.isEmpty, !list.isEmpty else { return nil }
        switch s {
        case "main", "primary": return list.first { $0.frame.origin == .zero } ?? list.first
        case "builtin", "built-in", "internal": return list.first(where: \.isBuiltin)
        case "external": return list.first { !$0.isBuiltin }
        case "left": return list.first
        case "right": return list.last
        default: break
        }
        if let n = Int(s) { return (1...list.count).contains(n) ? list[n - 1] : nil }
        return list.first { $0.name.lowercased().contains(s) }
    }

    /// Where a new window goes: nil when the rule leaves it where it is (no rule target, or it
    /// is already on that display and that workspace is showing there).
    public static func placement(for rule: AppRule, windowDisplay: Display?, displays: [Display],
                                 active: (String) -> Int) -> (display: Display, workspace: Int)? {
        guard !rule.isIgnore else { return nil }
        let target = rule.display.flatMap { display(for: $0, in: displays) } ?? windowDisplay
        guard let target else { return nil }
        let ws = rule.workspace ?? active(target.uuid)
        if target.uuid == windowDisplay?.uuid && ws == active(target.uuid) { return nil }
        return (target, ws)
    }
}

/// Which windows count as "new" for app rules when an app's first discovery reports them.
public enum AppLaunchWindows {
    /// How long after launch the first discovery still reports new windows (apps that refuse
    /// Accessibility for a moment are retried for a few seconds).
    public static let window = 30.0

    /// An app Monarch saw launch (not one already running when tracking began) whose first
    /// discovery arrives within `window` seconds: its windows are new. `launchedAt` nil =
    /// the app was already running, so its windows are never moved.
    public static func discoveredAreNew(launchedAt: Double?, now: Double) -> Bool {
        guard let t = launchedAt else { return false }
        return now - t <= window
    }
}

/// The scratchpad: one marked window that is hidden on demand and brought to the current
/// workspace on demand. Hidden, it is parked with workspace 0 (`ParkedWindow.scratchpadWorkspace`),
/// which no workspace switch ever restores and the menu bar and overview don't show.
public enum Scratchpad {
    public enum Toggle: Equatable, Sendable {
        /// Hidden, or on another display: bring it to the mouse's display, centered, and focus it.
        case bring
        /// Showing and focused: hide it.
        case hide
        /// Showing there but behind or unfocused: focus it.
        case focus
    }

    public static func toggle(parked: Bool, onMouseDisplay: Bool, focused: Bool) -> Toggle {
        if parked || !onMouseDisplay { return .bring }
        return focused ? .hide : .focus
    }

    /// `size` centered in `visible`, shrunk to fit if it is bigger.
    public static func frame(size: CGSize, in visible: CGRect) -> CGRect {
        let w = min(size.width, visible.width), h = min(size.height, visible.height)
        return CGRect(x: (visible.midX - w / 2).rounded(), y: (visible.midY - h / 2).rounded(), width: w, height: h)
    }
}

extension WorkspaceState {
    /// Marks `id` as the scratchpad window, or clears the mark if it already is. Returns
    /// whether `id` is the scratchpad window now.
    @discardableResult
    public mutating func toggleScratchpadMark(_ id: UInt32) -> Bool {
        if scratchpad == id { scratchpad = nil; return false }
        scratchpad = id
        return true
    }

    /// A window closed: it can't be the scratchpad any more. True if it was.
    @discardableResult
    public mutating func windowClosed(_ id: UInt32) -> Bool {
        guard scratchpad == id else { return false }
        scratchpad = nil
        return true
    }

    /// The scratchpad window is hidden.
    public var scratchpadIsHidden: Bool { scratchpad.map { parked($0)?.isScratchpad == true } ?? false }
}
