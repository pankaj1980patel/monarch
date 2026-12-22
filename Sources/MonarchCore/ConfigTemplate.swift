import Foundation

/// Writes config.jsonc (JSON with // comments) with every setting documented: a setting in use
/// is a normal entry, every other one is there commented out with its default, and the comment
/// above each lists what it accepts. Monarch writes the file through this each time (Settings,
/// Shortcuts, first run), so the documentation stays in it.
///
/// Commas go only between active entries, so editors that check JSONC (VS Code) show no
/// warnings; a commented entry carries its own comma for when it's uncommented.
public enum ConfigTemplate {
    public static let header = """
    // Monarch settings (JSON with comments). Lines starting with // are comments: remove the //
    // in front of a setting to use it (mind the comma before the next entry). After editing,
    // press ⌃⌥⇧ R (or Reload Configuration in the menu). Monarch checks the file first and keeps
    // the current settings if something is wrong, listing the problems in the menu.
    // The Settings and Shortcuts windows and the menu's toggles write this file too, changing only
    // the entries they set: your comments stay. The previous version is kept as config.jsonc.bak.
    """

    // MARK: Layout model

    private indirect enum Value {
        case raw(String)                 // one line of JSON
        case object([Item])              // { … } over several lines
        case objects([[Item]])           // [ { … }, … ] over several lines
    }

    private enum Item {
        case comment(String)
        case blank
        /// A commented entry is always written on one line.
        case field(key: String, value: Value, active: Bool, note: String?)
    }

    private static func lines(_ items: [Item], indent: Int) -> [String] {
        let pad = String(repeating: "  ", count: indent)
        let activeIndex = items.indices.filter { if case let .field(_, _, a, _) = items[$0] { return a }; return false }
        let lastActive = activeIndex.last
        var out: [String] = []
        for (i, item) in items.enumerated() {
            switch item {
            case .blank: out.append("")
            case let .comment(c): out.append(pad + "// " + c)
            case let .field(key, value, active, note):
                let k = json(key) + ": "
                let comma = active ? (i == lastActive ? "" : ",") : ","
                let tail = note.map { "  // " + $0 } ?? ""
                switch value {
                case let .raw(v):
                    let l = pad + (active ? "" : "// ") + k + v + comma
                    out.append(note == nil ? l : l.padding(toLength: max(l.count, 52), withPad: " ", startingAt: 0) + tail)
                case let .object(inner):
                    out.append(pad + k + "{")
                    out += lines(inner, indent: indent + 1)
                    out.append(pad + "}" + comma)
                case let .objects(list):
                    out.append(pad + k + "[")
                    for (n, obj) in list.enumerated() {
                        out.append(pad + "  {")
                        out += lines(obj, indent: indent + 2)
                        out.append(pad + "  }" + (n == list.count - 1 ? "" : ","))
                    }
                    out.append(pad + "]" + comma)
                }
            }
        }
        return out
    }

    /// One line of JSON for a value. Numbers in their shortest form (0.15, not the
    /// 0.14999999999999999 Foundation writes), arrays and objects spaced for reading.
    static func json(_ v: Any) -> String {
        if let s = v as? String {
            guard let d = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
                  let t = String(data: d, encoding: .utf8) else { return "\"\"" }
            return t
        }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if CFNumberIsFloatType(n) { let d = n.doubleValue; return d.isFinite ? "\(d)" : "0" }
            return "\(n.int64Value)"
        }
        if let a = v as? [Any] { return "[" + a.map(json).joined(separator: ", ") + "]" }
        if let o = v as? [String: Any] {
            return o.isEmpty ? "{}" : "{ " + o.keys.sorted().map { json($0) + ": " + json(o[$0]!) }.joined(separator: ", ") + " }"
        }
        return "null"
    }

    private static func raw(_ v: Any) -> Value { .raw(json(v)) }

    // MARK: Content

    private struct Setting { let key: String; let doc: [String] }

    private static let settings: [Setting] = [
        .init(key: "snappingEnabled", doc: ["Master switch for all of Monarch's shortcuts. true | false"]),
        .init(key: "keyGrid", doc: ["Which letter grid places windows (⌥), uses the other screen (⌥⇧), focuses (⌃⌥) and swaps (⌃⌥⇧):",
                                     "\"right\" = I O P / K L ; / , . /   \"left\" = Q W E / A S D / Z X C   \"both\" = both grids.",
                                     "Keys set in \"bindings\" stay as set, so you can mix hands."]),
        .init(key: "crossScreenFocus", doc: ["Moving the mouse to another screen focuses the window last used there (⌃⌥ M toggles it). true | false"]),
        .init(key: "sameAppHover", doc: ["Hovering moves focus between windows of the focused app (⌃⌥ H toggles it). true | false"]),
        .init(key: "followOnSend", doc: ["⌥⇧ N also switches to workspace N, with the window. true | false"]),
        .init(key: "dragToSnap", doc: ["Drag a window to a screen edge or corner to snap it. true | false"]),
        .init(key: "appExposePreviews", doc: ["App Exposé (⌥⇧⌘ Space) shows live window previews, like macOS's. Needs Screen Recording",
                                               "permission; without it, or set to false, each window is a card with its title. true | false"]),
        .init(key: "fullScreen", doc: ["What macOS full screen (green button, ⌃⌘ F, a video's full-screen button) does:",
                                        "\"native\" = macOS full screen, in its own Space   \"fill\" = Monarch fills the screen instead,",
                                        "so the window stays on its workspace (⌥ F gives the old size back)."]),
        .init(key: "minimizedOpen", doc: ["Where a minimized window picked in the overview opens:",
                                           "\"current\" = the workspace showing now   \"origin\" = the workspace it was minimized from"]),
        .init(key: "screenshotFolder", doc: ["Folder screenshots are saved to (⌘S after a capture). \"\" = ~/Pictures/Screenshots; ~ is your home folder."]),
        .init(key: "screenshotFormat", doc: ["File type of saved screenshots: \"png\" | \"jpeg\" | \"heic\""]),
        .init(key: "screenshotThumbnail", doc: ["After a capture, a small preview in the corner: click to open it, drag it into an app. true | false"]),
        .init(key: "screenshotCopyOnSelect", doc: ["Region capture (⌘⇧ X): letting go of the mouse copies at once, without the annotation toolbar. true | false"]),
        .init(key: "touchBarBrightness", doc: ["Touch Bar: a ☀ button at its right end opens a brightness slider per display and Auto. true | false"]),
        .init(key: "terminalApp", doc: ["Bundle id of the app the app.terminal action opens, e.g. \"com.apple.Terminal\"."]),
        .init(key: "scratchpadApp", doc: ["Bundle id the scratchpad (⌥ `) uses while no window is marked. \"\" = none."]),
        .init(key: "axTimeout", doc: ["Seconds an Accessibility call may wait for a slow app. 0.05 … 5"]),
    ]

    private static let gestureDocs: [(String, String)] = [
        ("enabled", "Trackpad gestures on. true | false"),
        ("trigger", "Four-finger workspace switch: \"swipe\" = as soon as the distance is reached, \"lift\" = when the fingers come up"),
        ("appExpose", "Three fingers ↓: \"monarch\" = Monarch's App Exposé (every window of the app, all workspaces) | \"dock\" = macOS's"),
        ("threeFinger", "Distance (fraction of the trackpad) a three-finger swipe must travel. 0.005 … 0.5"),
        ("fourFinger", "Same for four fingers. 0.005 … 0.5"),
        ("ratio", "The main direction must be this many times the other one. 1 … 5"),
        ("clickGuard", "Seconds after the fingers lift during which overview clicks are ignored. 0 … 2"),
        ("lockDistance", "Movement (fraction of the trackpad) after which finger count and direction are fixed. 0.001 … 0.2"),
        ("overviewTravel", "Three-finger travel that fully opens or closes the overview. 0.02 … 1"),
        ("thumbRejection", "Ignore a resting thumb, so it doesn't turn a scroll into a swipe. true | false"),
        ("thumbArea", "Where a resting thumb is looked for: \"left\" (right-handed) | \"right\" (left-handed) | \"both\" | \"anywhere\""),
        ("thumbAreaWidth", "Width of that area, as a fraction of the trackpad. 0.1 … 0.5"),
        ("thumbCorner", "Size of the corners where a contact always counts as a resting thumb or palm. 0 (off) … 0.3"),
        ("thumbCorners", "Which corners: any of \"topLeft\", \"topRight\", \"bottomLeft\", \"bottomRight\" (unset = from thumbArea)"),
        ("blockScroll", "Drop scrolling while a three- or four-finger swipe is under way. true | false"),
    ]

    /// The whole file for these values (the shape `ConfigFile.object(from:)` returns).
    public static func render(_ object: [String: Any]) -> String {
        let defaults = defaultObject()
        var items: [Item] = []
        func docs(_ lines: [String]) { if !items.isEmpty { items.append(.blank) }; items += lines.map { .comment($0) } }

        for s in settings {
            docs(s.doc)
            if let v = object[s.key] { items.append(.field(key: s.key, value: raw(v), active: true, note: nil)) }
            else if let d = defaults[s.key] { items.append(.field(key: s.key, value: raw(d), active: false, note: nil)) }
        }

        // "gaps"
        docs(["Space around snapped and tiled windows, in points (0 … 100):",
              "outer = at the screen edge (below the menu bar, beside the Dock), inner = between two windows."])
        let gapDefaults = defaults["gaps"] ?? ["outer": 0, "inner": 0]
        if let g = object["gaps"] { items.append(.field(key: "gaps", value: raw(g), active: true, note: nil)) }
        else { items.append(.field(key: "gaps", value: raw(gapDefaults), active: false, note: nil)) }

        // "workspaceNames"
        docs(["Short labels (1–12 characters) for workspaces 1–10, shown in the menu bar, HUD and overview."])
        let names = object["workspaceNames"] as? [String: Any] ?? [:]
        var nameItems: [Item] = names.isEmpty ? [.field(key: "1", value: raw("Mail"), active: false, note: nil),
                                                 .field(key: "2", value: raw("Code"), active: false, note: nil)] : []
        for k in names.keys.sorted(by: { (Int($0) ?? 99, $0) < (Int($1) ?? 99, $1) }) {
            nameItems.append(.field(key: k, value: raw(names[k]!), active: true, note: nil))
        }
        items.append(.field(key: "workspaceNames", value: .object(nameItems), active: true, note: nil))

        // "appShortcuts"
        docs(["A key that opens an app, or brings it forward:  \"key\": \"bundle id\".",
              "Modifiers: ctrl alt shift cmd, hyper (all four), meh (ctrl alt shift). Keys as in \"bindings\"."])
        let apps = object["appShortcuts"] as? [String: Any] ?? [:]
        var appItems: [Item] = apps.isEmpty ? [.field(key: "hyper+s", value: raw("com.apple.Safari"), active: false, note: nil)] : []
        for k in apps.keys.sorted() { appItems.append(.field(key: k, value: raw(apps[k]!), active: true, note: nil)) }
        items.append(.field(key: "appShortcuts", value: .object(appItems), active: true, note: nil))

        // "bindings"
        docs(["Your key for each action. Remove the // to change one; a commented line shows the default.",
              "\"\" turns an action off. Format: modifiers and a key joined by +, e.g. \"ctrl+alt+shift+k\".",
              "Modifiers: ctrl alt shift cmd, hyper (all four), meh (ctrl alt shift).",
              "Keys: a … z, 0 … 9, - = [ ] ; ' , . / ` \\ left right up down return tab space delete escape",
              "      forwarddelete home end pageup pagedown f1 … f12",
              "The Shortcuts window (menu bar) records keys for you."])
        items.append(.field(key: "bindings", value: .object(bindingItems(object)), active: true, note: nil))

        // "gestures"
        docs(["Trackpad gestures: 4 fingers ← → switch workspace, 3 fingers ↑ overview, ↓ App Exposé (⌥⇧⌘ Space opens it too)."])
        let gestureDefaults = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(GestureConfig()))) as? [String: Any] ?? [:]
        let g = object["gestures"] as? [String: Any]
        var gItems: [Item] = []
        for (k, doc) in gestureDocs {
            gItems.append(.comment(doc))
            if let v = g?[k] { gItems.append(.field(key: k, value: raw(v), active: true, note: nil)) }
            else if let d = gestureDefaults[k] { gItems.append(.field(key: k, value: raw(d), active: false, note: nil)) }
            else if k == "thumbCorners" { gItems.append(.field(key: k, value: raw(["topLeft", "bottomLeft", "bottomRight"]), active: false, note: nil)) }
        }
        for k in (g ?? [:]).keys.sorted() where !gestureDocs.contains(where: { $0.0 == k }) {
            gItems.append(.field(key: k, value: raw(g![k]!), active: true, note: nil))
        }
        if g != nil { items.append(.field(key: "gestures", value: .object(gItems), active: true, note: nil)) }
        else { items.append(.field(key: "gestures", value: raw(gestureDefaults), active: false, note: nil)) }

        // "appRules"
        docs(["Where new windows of an app go, or that Monarch leaves it alone. One { } per app.",
              "Auto-arrange (workspace.autoArrange) puts the app on its \"workspace\" too, and the rest by kind.",
              "\"app\": bundle id   \"workspace\": 1 … 10   \"ignore\": true (never moved, on every workspace)",
              "\"display\": \"main\" | \"builtin\" | \"external\" | \"left\" | \"right\" | a number | a display's name"])
        let rules = object["appRules"] as? [[String: Any]] ?? []
        if rules.isEmpty {
            items.append(.field(key: "appRules", value: raw([["app": "com.tinyspeck.slackmacgap", "workspace": 3, "display": "external"]]),
                                active: false, note: nil))
        } else {
            let order = ["app", "workspace", "display", "ignore"]
            items.append(.field(key: "appRules", value: .objects(rules.map { r in
                (order.filter { r[$0] != nil } + r.keys.filter { !order.contains($0) }.sorted())
                    .map { .field(key: $0, value: raw(r[$0]!), active: true, note: nil) }
            }), active: true, note: nil))
        }

        // Settings Monarch doesn't know (a typo?) are kept.
        let known = Set(settings.map(\.key) + ["gaps", "workspaceNames", "appShortcuts",
                                                "bindings", "gestures", "appRules"])
        let unknown = object.keys.filter { !known.contains($0) }.sorted()
        if !unknown.isEmpty {
            docs(["Not Monarch settings (check the names):"])
            for k in unknown { items.append(.field(key: k, value: raw(object[k]!), active: true, note: nil)) }
        }

        return header + "\n{\n" + lines(items, indent: 1).joined(separator: "\n") + "\n}\n"
    }

    /// "bindings": every action, by group, commented with its default unless the file sets it.
    private static func bindingItems(_ object: [String: Any]) -> [Item] {
        let b = object["bindings"] as? [String: Any] ?? [:]
        let grid = (object["keyGrid"] as? String).flatMap(KeyGrid.init(rawValue:)) ?? .right
        let defaults = AppConfiguration.defaultBindings(for: grid)
        var items: [Item] = []
        func entry(_ a: Action, _ note: String) {
            if let v = b[a.rawValue] { items.append(.field(key: a.rawValue, value: raw(v), active: true, note: note)) }
            else { items.append(.field(key: a.rawValue, value: raw(defaults[a.rawValue] ?? a.defaultShortcut), active: false, note: note)) }
        }
        for (n, g) in ShortcutCatalog.groups.enumerated() {
            if n > 0 { items.append(.blank) }
            items.append(.comment(g.title))
            for item in g.items { entry(item.action, item.title) }
        }
        let families: [(String, (Action) -> Int?, String)] = [
            ("Show workspace N", { $0.switchWorkspace }, "workspace"),
            ("Send the window to workspace N", { $0.moveWorkspace }, "send to"),
            ("Send the window to workspace N and go there", { $0.moveFollowWorkspace }, "send and follow to"),
            ("Send every window on the screen to workspace N", { $0.sendAllWorkspace }, "send all to"),
            ("Every window of the focused app to workspace N", { $0.gatherAppWorkspace }, "gather app to"),
            ("Tile the top N windows", { ($0.arrangeCount ?? 0) > 0 ? $0.arrangeCount : nil }, "tile"),
        ]
        for (title, n, short) in families {
            items.append(.blank)
            items.append(.comment(title))
            for a in Action.allCases { if let k = n(a) { entry(a, "\(short) \(k)") } }
        }
        let unknown = b.keys.filter { Action(rawValue: $0) == nil }.sorted()
        if !unknown.isEmpty {
            items.append(.blank)
            items.append(.comment("Not Monarch actions (check the names):"))
            for k in unknown { items.append(.field(key: k, value: raw(b[k]!), active: true, note: nil)) }
        }
        return items
    }

    private static func defaultObject() -> [String: Any] {
        guard let d = try? JSONEncoder().encode(AppConfiguration()) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }
}
