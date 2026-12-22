import Foundation

/// Contents of ~/Library/Application Support/Monarch/config.jsonc.
/// Unknown or missing keys fall back to defaults, so old files keep working.
public struct AppConfiguration: Codable, Sendable, Equatable {
    /// Master switch for all window shortcuts.
    public var snappingEnabled: Bool = true
    /// Action raw value -> shortcut string ("alt+a"). Empty string disables an action.
    public var bindings: [String: String] = Self.defaultBindings
    /// Seconds an Accessibility call may wait for an app before giving up.
    public var axTimeout: Double = 0.25
    /// Moving the mouse to another screen focuses the window last used there (⌃⌥ M).
    public var crossScreenFocus: Bool = true
    /// Hovering moves focus between windows of the focused app on one screen (⌃⌥ H).
    public var sameAppHover: Bool = false
    /// Trackpad gestures. Nil until first set (then written with the defaults).
    public var gestures: GestureConfig?
    /// Bundle id of the app ⌥⇧ ↩ opens (and ⌃⌥⌘⇧ T opens a new window of).
    public var terminalApp: String = Self.defaultTerminalApp
    public static let defaultTerminalApp = "com.googlecode.iterm2"
    /// ⌥⇧ N also switches to workspace N with the window (the moveFollow actions always do).
    public var followOnSend: Bool = false
    /// Workspace number ("1"…"10") -> short label shown in the menu bar, HUD and overview.
    public var workspaceNames: [String: String] = [:]
    /// Where new windows of an app go, or that Monarch leaves them alone (see `AppRules`).
    public var appRules: [AppRule] = []
    /// Shortcut ("alt+cmd+c") -> bundle id of the app it opens or brings forward
    /// ("com.apple.calculator"). Kept apart from `bindings`, whose keys are action names.
    public var appShortcuts: [String: String] = [:]
    /// Bundle id of the app the scratchpad toggle uses while no window is marked ("" = none).
    public var scratchpadApp: String = ""
    /// Space around snapped and tiled windows, 0…100 pt each.
    public var gaps = Gaps()
    /// Drag a window to a screen edge or corner to snap it.
    public var dragToSnap: Bool = false
    /// App Exposé shows live window previews (needs Screen Recording); off: title cards only.
    public var appExposePreviews: Bool = true
    /// Where a minimized window opens when picked in the overview's bottom panel (click or ↩).
    public var minimizedOpen: MinimizedOpen = .current
    /// What macOS full screen (green button, ⌃⌘ F, a video's full-screen button) does.
    public var fullScreen: FullScreenMode = .native
    /// Which hand's letter grid places, moves, focuses and swaps windows (see `KeyGrid`).
    public var keyGrid: KeyGrid = .right
    /// Where ⌘S saves screenshots ("" = ~/Pictures/Screenshots). "~" is expanded.
    public var screenshotFolder: String = ""
    /// File type of saved screenshots.
    public var screenshotFormat: ScreenshotFileFormat = .png
    /// A small preview in the corner after a capture.
    public var screenshotThumbnail: Bool = true
    /// Region capture: letting go of the mouse copies at once, without the annotation toolbar.
    public var screenshotCopyOnSelect: Bool = false
    /// A ☀ button in the Touch Bar's Control Strip opens brightness sliders (Macs with a Touch Bar).
    public var touchBarBrightness: Bool = true

    public init() {}

    /// `screenshotFolder` as a path: "" means ~/Pictures/Screenshots, "~" is the home folder.
    public var screenshotFolderPath: String {
        let t = screenshotFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? NSHomeDirectory() + "/Pictures/Screenshots" : (t as NSString).expandingTildeInPath
    }

    public static var defaultBindings: [String: String] {
        Dictionary(uniqueKeysWithValues: Action.allCases.map { ($0.rawValue, $0.defaultShortcut) })
    }

    /// The defaults for a key grid: with "left", the grid actions sit on Q W E / A S D / Z X C.
    /// Keys written in `bindings` override these as written, so a key the user picked never moves.
    public static func defaultBindings(for grid: KeyGrid) -> [String: String] {
        guard grid == .left else { return defaultBindings }
        return Dictionary(uniqueKeysWithValues: Action.allCases.map { a in
            let d = a.defaultShortcut
            return (a.rawValue, Shortcut(d).flatMap { GridKeys.leftTwin(of: $0, for: a) }?.configText ?? d)
        })
    }

    /// This action's default under the current `keyGrid`.
    public func defaultShortcut(for a: Action) -> String { Self.defaultBindings(for: keyGrid)[a.rawValue] ?? a.defaultShortcut }

    /// `bindings` without the entries that only repeat the default: what's worth writing to the
    /// file, so a later change of defaults or of `keyGrid` still reaches every other action.
    public var customBindings: [String: String] {
        let norm = { (t: String) in Shortcut(t)?.configText ?? t.trimmingCharacters(in: .whitespaces) }
        return bindings.filter { k, v in
            guard let a = Action(rawValue: k) else { return true }
            return norm(v) != norm(defaultShortcut(for: a))
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snappingEnabled = try c.decodeIfPresent(Bool.self, forKey: .snappingEnabled) ?? true
        axTimeout = try c.decodeIfPresent(Double.self, forKey: .axTimeout) ?? 0.25
        crossScreenFocus = try c.decodeIfPresent(Bool.self, forKey: .crossScreenFocus) ?? true
        sameAppHover = try c.decodeIfPresent(Bool.self, forKey: .sameAppHover) ?? false
        gestures = try c.decodeIfPresent(GestureConfig.self, forKey: .gestures)
        followOnSend = try c.decodeIfPresent(Bool.self, forKey: .followOnSend) ?? false
        workspaceNames = try c.decodeIfPresent([String: String].self, forKey: .workspaceNames) ?? [:]
        gaps = try c.decodeIfPresent(Gaps.self, forKey: .gaps) ?? Gaps()
        dragToSnap = try c.decodeIfPresent(Bool.self, forKey: .dragToSnap) ?? false
        appExposePreviews = try c.decodeIfPresent(Bool.self, forKey: .appExposePreviews) ?? true
        // An unknown value falls back to the default instead of rejecting the whole file.
        minimizedOpen = MinimizedOpen(rawValue: (try? c.decodeIfPresent(String.self, forKey: .minimizedOpen)) ?? "") ?? .current
        fullScreen = FullScreenMode(rawValue: (try? c.decodeIfPresent(String.self, forKey: .fullScreen)) ?? "") ?? .native
        screenshotFolder = try c.decodeIfPresent(String.self, forKey: .screenshotFolder) ?? ""
        screenshotFormat = ScreenshotFileFormat(rawValue: (try? c.decodeIfPresent(String.self, forKey: .screenshotFormat)) ?? "") ?? .png
        screenshotThumbnail = try c.decodeIfPresent(Bool.self, forKey: .screenshotThumbnail) ?? true
        screenshotCopyOnSelect = try c.decodeIfPresent(Bool.self, forKey: .screenshotCopyOnSelect) ?? false
        touchBarBrightness = try c.decodeIfPresent(Bool.self, forKey: .touchBarBrightness) ?? true
        appRules = try c.decodeIfPresent([AppRule].self, forKey: .appRules) ?? []
        appShortcuts = try c.decodeIfPresent([String: String].self, forKey: .appShortcuts) ?? [:]
        scratchpadApp = (try c.decodeIfPresent(String.self, forKey: .scratchpadApp) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let term = try c.decodeIfPresent(String.self, forKey: .terminalApp) ?? ""
        terminalApp = term.isEmpty ? Self.defaultTerminalApp : term
        // Start from defaults (for the key grid) so a file that lists only some actions keeps the rest.
        keyGrid = KeyGrid(rawValue: (try? c.decodeIfPresent(String.self, forKey: .keyGrid)) ?? "") ?? .right
        var b = Self.defaultBindings(for: keyGrid)
        let file = try c.decodeIfPresent([String: String].self, forKey: .bindings) ?? [:]
        for (k, v) in file { b[k] = v }
        bindings = b
    }

    /// Who already uses this key, other than `action`: an action's raw value, or "app shortcut
    /// for <bundle id>". Nil when it's free. Left-grid extras don't count: they give way.
    public func owner(of shortcut: Shortcut, except action: Action? = nil) -> String? {
        if let (a, _) = resolvedBindings().bindings.first(where: { $0.1 == shortcut && $0.0 != action }) { return a.rawValue }
        if let app = resolvedAppShortcuts().first(where: { $0.shortcut == shortcut }) { return "app shortcut for \(app.app)" }
        return nil
    }

    /// keyGrid "both": the left-hand grid keys, as extra keys for the same grid actions. A key
    /// that an action or app shortcut already uses is left out (the user's own binding wins).
    public func gridExtras() -> [(Action, Shortcut)] {
        guard keyGrid == .both else { return [] }
        let bound = resolvedBindings().bindings
        var taken = Set(bound.map(\.1)).union(resolvedAppShortcuts().map(\.shortcut))
        var out: [(Action, Shortcut)] = []
        for (a, s) in bound where s == Shortcut(defaultShortcut(for: a)) {   // a key the user picked has no twin
            guard let t = GridKeys.leftTwin(of: s, for: a), !taken.contains(t) else { continue }
            taken.insert(t)
            out.append((a, t))
        }
        return out
    }

    /// The usable labels by workspace number: trimmed, key 1–10, 1–12 characters. Others are
    /// left out (validate() reports them).
    public var workspaceLabels: [Int: String] {
        var out: [Int: String] = [:]
        for (k, v) in workspaceNames {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if let n = Int(k), (1...WorkspaceState.count).contains(n), !t.isEmpty, t.count <= WorkspaceState.maxNameLength { out[n] = t }
        }
        return out
    }

    /// Resolved bindings plus any entries that failed to parse.
    public func resolvedBindings() -> (bindings: [(Action, Shortcut)], errors: [String]) {
        var out: [(Action, Shortcut)] = []
        var errors: [String] = []
        for action in Action.allCases {
            let text = bindings[action.rawValue] ?? defaultShortcut(for: action)
            if text.isEmpty { continue }
            guard let s = Shortcut(text) else { errors.append("\(action.rawValue): \"\(text)\""); continue }
            out.append((action, s))
        }
        let known = Set(Action.allCases.map(\.rawValue))
        for k in bindings.keys.sorted() where !known.contains(k) { errors.append("unknown action \"\(k)\"") }
        return (out, errors)
    }

    /// App shortcuts that can be registered: they parse, name an app, and don't collide with
    /// an action's key or each other (the first in key order wins). Sorted by key text.
    public func resolvedAppShortcuts() -> [(key: String, shortcut: Shortcut, app: String)] {
        let taken = Set(resolvedBindings().bindings.map(\.1))
        var used = Set<Shortcut>()
        var out: [(key: String, shortcut: Shortcut, app: String)] = []
        for (k, v) in appShortcuts.sorted(by: { $0.key < $1.key }) {
            let app = v.trimmingCharacters(in: .whitespaces)
            guard let s = Shortcut(k), !app.isEmpty, !taken.contains(s), used.insert(s).inserted else { continue }
            out.append((k, s, app))
        }
        return out
    }

    /// Everything wrong with this configuration, for checking an edited file before it's
    /// applied. Empty when it's safe to use.
    public func validate() -> [String] {
        let (resolved, errors) = resolvedBindings()
        var problems = errors
        // One key combination bound to two actions: only one of them could ever fire.
        var byKey: [Shortcut: [String]] = [:]
        for (a, s) in resolved { byKey[s, default: []].append(a.rawValue) }
        for (s, actions) in byKey where actions.count > 1 {
            problems.append("\(s.description.trimmingCharacters(in: .whitespaces)) is bound to \(actions.sorted().joined(separator: " and "))")
        }
        if !(0.05...5).contains(axTimeout) { problems.append("axTimeout \(axTimeout) is outside 0.05…5 seconds") }
        // App shortcuts: each must parse, name an app, and not take a key an action already has.
        let actionKeys = Set(resolved.map(\.1))
        var seenApp: [Shortcut: String] = [:]
        for (k, v) in appShortcuts.sorted(by: { $0.key < $1.key }) {
            guard let s = Shortcut(k) else { problems.append("appShortcuts: \"\(k)\" is not a shortcut"); continue }
            if v.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("appShortcuts \"\(k)\" names no app") }
            if actionKeys.contains(s) { problems.append("appShortcuts \"\(k)\" is already bound to an action") }
            if let other = seenApp[s] { problems.append("appShortcuts \"\(k)\" repeats \"\(other)\"") }
            seenApp[s] = k
        }
        for (k, v) in workspaceNames.sorted(by: { $0.key < $1.key }) {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if Int(k).map({ (1...WorkspaceState.count).contains($0) }) != true {
                problems.append("workspaceNames key \"\(k)\" is not a workspace number 1…\(WorkspaceState.count)")
            } else if t.isEmpty { problems.append("workspaceNames \"\(k)\" is empty")
            } else if t.count > WorkspaceState.maxNameLength {
                problems.append("workspaceNames \"\(k)\" is longer than \(WorkspaceState.maxNameLength) characters")
            }
        }
        problems += AppRules.problems(appRules)
        if !Gaps.range.contains(gaps.outer) { problems.append("gaps.outer \(gaps.outer) is outside 0…100 points") }
        if !Gaps.range.contains(gaps.inner) { problems.append("gaps.inner \(gaps.inner) is outside 0…100 points") }
        if let g = gestures {
            func check(_ name: String, _ v: Double, _ r: ClosedRange<Double>) {
                if !r.contains(v) { problems.append("gestures.\(name) \(v) is outside \(r.lowerBound)…\(r.upperBound)") }
            }
            check("threeFinger", g.threeFinger, 0.005...0.5)
            check("fourFinger", g.fourFinger, 0.005...0.5)
            check("ratio", g.ratio, 1...5)
            check("clickGuard", g.clickGuard, 0...2)
            check("lockDistance", g.lockDistance, 0.001...0.2)
            check("overviewTravel", g.overviewTravel, 0.02...1)
            check("thumbAreaWidth", g.thumbAreaWidth, 0.1...0.5)
            check("thumbCorner", g.thumbCorner, 0...0.3)
        }
        return problems.sorted()
    }

    /// This configuration with every value `validate` finds out of range put back to its
    /// default. At launch there are no previous settings to keep (as ⌃⌥⇧ R does), and an
    /// out-of-range value must not be applied silently.
    public func withDefaultsForOutOfRange() -> AppConfiguration {
        var c = self
        if !(0.05...5).contains(c.axTimeout) { c.axTimeout = AppConfiguration().axTimeout }
        // Bad labels are dropped (the workspace just shows its number).
        let labels = c.workspaceLabels
        c.workspaceNames = Dictionary(uniqueKeysWithValues: labels.map { (String($0.key), $0.value) })
        c.appRules = AppRules.usable(c.appRules)
        let usableApps = Set(c.resolvedAppShortcuts().map(\.key))
        c.appShortcuts = c.appShortcuts.filter { usableApps.contains($0.key) }
        if !Gaps.range.contains(c.gaps.outer) { c.gaps.outer = 0 }
        if !Gaps.range.contains(c.gaps.inner) { c.gaps.inner = 0 }
        if var g = c.gestures {
            let d = GestureConfig()
            if !(0.005...0.5).contains(g.threeFinger) { g.threeFinger = d.threeFinger }
            if !(0.005...0.5).contains(g.fourFinger) { g.fourFinger = d.fourFinger }
            if !(1...5).contains(g.ratio) { g.ratio = d.ratio }
            if !(0...2).contains(g.clickGuard) { g.clickGuard = d.clickGuard }
            if !(0.001...0.2).contains(g.lockDistance) { g.lockDistance = d.lockDistance }
            if !(0.02...1).contains(g.overviewTravel) { g.overviewTravel = d.overviewTravel }
            if !(0.1...0.5).contains(g.thumbAreaWidth) { g.thumbAreaWidth = d.thumbAreaWidth }
            if !(0...0.3).contains(g.thumbCorner) { g.thumbCorner = d.thumbCorner }
            c.gestures = g
        }
        return c
    }
}

/// What happens when a window enters macOS full screen.
public enum FullScreenMode: String, Codable, Sendable, CaseIterable {
    /// macOS full screen as usual: the window gets its own Space, outside Monarch's workspaces.
    case native
    /// Monarch takes it out of full screen and fills its display instead (like ⌥ F), so it
    /// stays on its workspace and the other display stays usable. ⌥ F gives the old size back.
    case fill
}

/// File type of saved screenshots.
public enum ScreenshotFileFormat: String, Codable, Sendable, CaseIterable {
    case png, jpeg, heic
}

/// Where a minimized window opens when it's picked in the overview's bottom panel.
public enum MinimizedOpen: String, Codable, Sendable, CaseIterable {
    /// On the workspace it was minimized from (that workspace is shown).
    case origin
    /// On the workspace showing now, on the display under the mouse (the default).
    case current
}

public enum ConfigFile {
    /// What reading config.jsonc found, and what may be done about it. A file that exists but
    /// can't be read or parsed must never be replaced with defaults: it's the user's hand edit
    /// (one trailing comma used to cost them the whole file at the next launch).
    public enum Outcome {
        /// No file: first run. Defaults are used and written.
        case missing
        case loaded(AppConfiguration)
        /// The file exists but couldn't be read (permissions, I/O): defaults in memory only.
        case unreadable(String)
        /// The file was read but isn't a valid config: defaults in memory only.
        case invalid(String)
    }

    public static func interpret(exists: Bool, data: Data?) -> Outcome {
        guard exists else { return .missing }
        guard let data else { return .unreadable("config.jsonc couldn't be read") }
        do {
            let o = try object(from: data)
            // JSON5 reads NaN and Infinity, which JSON can't hold: re-encoding them would raise an
            // exception Swift can't catch (a crash at every launch).
            guard JSONSerialization.isValidJSONObject(o) else { throw ConfigError("NaN and Infinity aren't allowed as values") }
            return .loaded(try JSONDecoder().decode(AppConfiguration.self, from: JSONSerialization.data(withJSONObject: o)))
        } catch let e as ConfigError {
            return .invalid("config.jsonc has an error, not applied (fix it and press ⌃⌥⇧ R): \(e)")
        } catch {
            return .invalid("config.jsonc has an error, not applied (fix it and press ⌃⌥⇧ R): \(error.localizedDescription)")
        }
    }

    /// The file's values as plain objects. config.jsonc is read as JSON5, so // and /* */
    /// comments, trailing commas, unquoted keys and single quotes all work.
    public static func object(from data: Data) throws -> [String: Any] {
        guard let text = String(data: data, encoding: .utf8) else { throw ConfigError("not UTF-8 text") }
        guard firstSignificant(text) == "{" else { throw ConfigError("the file must be one { … } object") }
        do {
            guard let o = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any] else {
                throw ConfigError("the file must be one { … } object")
            }
            return o
        } catch let e as ConfigError { throw e }
        catch {
            // Foundation's message says where: "… around line 12, column 5."
            let ns = error as NSError
            throw ConfigError((ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ns.localizedDescription)
        }
    }

    /// A problem reading the file, worded for the menu.
    public struct ConfigError: Error, CustomStringConvertible {
        public let description: String
        public init(_ d: String) { description = d }
    }

    /// The first character that isn't whitespace or inside a // or /* */ comment.
    static func firstSignificant(_ text: String) -> Character? {
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c.isWhitespace { i = text.index(after: i); continue }
            let rest = text[i...]
            if rest.hasPrefix("//") { i = rest.firstIndex(of: "\n") ?? text.endIndex; continue }
            if rest.hasPrefix("/*") { i = rest.range(of: "*/").map(\.upperBound) ?? text.endIndex; continue }
            return c
        }
        return nil
    }

    /// The documented config.jsonc for these values.
    static func render(_ o: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(o) else { return nil }
        return Data(ConfigTemplate.render(o).utf8)
    }

    /// The configuration to run with and the error to show, if any.
    public static func resolve(_ o: Outcome) -> (AppConfiguration, error: String?) {
        switch o {
        case .missing: return (AppConfiguration(), nil)
        case let .loaded(c): return (c, nil)
        case let .unreadable(e), let .invalid(e): return (AppConfiguration(), e)
        }
    }

    /// Whether Monarch may write the file now: on a first run (no file) or to fill in
    /// first-run settings of a file it read successfully. Never over a file it couldn't use.
    public static func mayWrite(after o: Outcome) -> Bool {
        switch o {
        case .missing, .loaded: return true
        case .unreadable, .invalid: return false
        }
    }

    /// A whole configuration as written to the file: `bindings` holds only the keys that differ
    /// from the defaults (see `customBindings`).
    public static func fileData(_ c: AppConfiguration) -> Data? {
        fileObject(c).flatMap(render)
    }

    /// The values `fileData` writes. Settings still at their default are left out, so the file
    /// shows them commented with the default (and a later change of default reaches them).
    public static func fileObject(_ c: AppConfiguration) -> [String: Any]? {
        guard let d = try? JSONEncoder().encode(c), var o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let dd = try? JSONEncoder().encode(AppConfiguration()),
              let defaults = try? JSONSerialization.jsonObject(with: dd) as? [String: Any] else { return nil }
        o["bindings"] = c.customBindings
        for (k, v) in defaults where !["bindings", "gestures"].contains(k) {
            if let mine = o[k], (mine as AnyObject).isEqual(v) { o[k] = nil }
        }
        if (o["appRules"] as? [Any])?.isEmpty == true { o["appRules"] = nil }
        return o
    }

    /// config.jsonc with only `values` (top-level keys) set, everything else as it is on disk:
    /// for Settings, the menu and the ⌃⌥ M / ⌃⌥ H toggles. Writing Monarch's whole copy instead
    /// replaced edits not yet reloaded, and a file Monarch couldn't read. Nil when the file isn't
    /// a JSON object (unreadable or broken): then nothing may be written. No file: the default
    /// config. Values can be numbers, strings or nested tables such as `gaps`; a nested table is
    /// merged into the one on disk, so keys Monarch doesn't know inside it survive. Values the
    /// file can't hold make it return nil, and nothing is written.
    public static func patch(_ data: Data?, exists: Bool, values: [String: Any]) -> Data? {
        var object: [String: Any]
        if !exists {
            guard let o = fileObject(AppConfiguration()) else { return nil }
            object = o
        } else {
            // Not a file Monarch can use (broken, or NaN / Infinity): never written.
            guard let data, let o = try? ConfigFile.object(from: data), JSONSerialization.isValidJSONObject(o) else { return nil }
            object = o
        }
        let before = object
        for (k, v) in values {
            if let new = v as? [String: Any] {
                // NSNull removes a key (a binding reset to its default leaves the file).
                var old = object[k] as? [String: Any] ?? [:]
                for (nk, nv) in new { old[nk] = nv is NSNull ? nil : nv }
                object[k] = old
            } else { object[k] = v is NSNull ? nil : v }
        }
        // An existing file is edited as text: only the changed entries move, so the user's
        // comments and anything Monarch doesn't understand stay. Kept only if it reads back as
        // exactly the intended values; otherwise the whole file is written from the template.
        if exists, let data, var text = String(data: data, encoding: .utf8) {
            var ok = true
            for k in values.keys.sorted() where ok {
                let v = values[k]!
                if let new = v as? [String: Any], before[k] is [String: Any] {
                    for nk in new.keys.sorted() where ok {
                        let nv = new[nk]!
                        if let t = JSONCEdit.set([k, nk], to: nv is NSNull ? nil : nv, in: text) { text = t } else { ok = false }
                    }
                } else if let t = JSONCEdit.set([k], to: object[k], in: text) { text = t } else { ok = false }
            }
            if ok, let o = try? ConfigFile.object(from: Data(text.utf8)), NSDictionary(dictionary: o).isEqual(to: object) {
                return Data(text.utf8)
            }
        }
        return render(object)
    }
}
