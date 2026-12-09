import Foundation

/// The kind of app, for auto-arrange (⌥⇧ [): apps of one kind share a workspace.
public enum AppGroup: String, CaseIterable, Sendable {
    case browser, code, chat, docs, media, other

    /// What the log and HUD call it.
    public var label: String {
        switch self {
        case .browser: "browsers"
        case .code: "code"
        case .chat: "chat"
        case .docs: "docs"
        case .media: "media"
        case .other: "other"
        }
    }
}

/// Which `AppGroup` an app is in: a table of well-known bundle ids first (browsers and most
/// chat apps declare no category), then the app's own `LSApplicationCategoryType`.
public enum AppCategory {
    static let table: [String: AppGroup] = {
        var t: [String: AppGroup] = [:]
        func add(_ g: AppGroup, _ ids: [String]) { for id in ids { t[id] = g } }
        add(.browser, ["com.google.chrome", "com.google.chrome.canary", "com.google.chrome.beta", "com.apple.safari",
                       "com.apple.safaritechnologypreview", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
                       "company.thebrowser.browser", "company.thebrowser.dia", "com.microsoft.edgemac", "com.brave.browser",
                       "com.operasoftware.opera", "com.vivaldi.vivaldi", "com.kagi.kagimacos", "app.zen-browser.zen",
                       "org.chromium.chromium"])
        add(.code, ["com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92",
                    "com.exafunction.windsurf", "com.apple.dt.xcode", "dev.zed.zed", "com.sublimetext.4",
                    "com.sublimetext.3", "com.panic.nova", "com.apple.terminal", "com.googlecode.iterm2",
                    "com.mitchellh.ghostty", "dev.warp.warp-stable", "com.github.wez.wezterm", "net.kovidgoyal.kitty",
                    "org.alacritty", "com.docker.docker", "com.postmanlabs.mac", "com.fournova.tower3",
                    "com.davidwilson.fork", "com.github.githubclient", "com.google.android.studio",
                    "com.anthropic.claudefordesktop"])
        add(.chat, ["com.tinyspeck.slackmacgap", "com.hnc.discord", "com.microsoft.teams", "com.microsoft.teams2",
                    "us.zoom.xos", "com.apple.mobilesms", "net.whatsapp.whatsapp", "desktop.whatsapp",
                    "ru.keepcoder.telegram", "org.telegram.desktop", "org.whispersystems.signal-desktop",
                    "com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-mac", "com.apple.facetime"])
        add(.docs, ["com.apple.notes", "notion.id", "md.obsidian", "com.microsoft.word", "com.microsoft.excel",
                    "com.microsoft.powerpoint", "com.apple.iwork.pages", "com.apple.iwork.numbers",
                    "com.apple.iwork.keynote", "com.apple.preview", "com.apple.ical", "com.apple.reminders",
                    "com.culturedcode.thingsmac", "com.linear"])
        add(.media, ["com.apple.music", "com.spotify.client", "com.apple.photos", "com.figma.desktop",
                     "com.bohemiancoding.sketch3", "com.adobe.photoshop", "com.apple.finalcut", "com.apple.quicktimeplayerx",
                     "org.videolan.vlc", "com.apple.tv", "com.apple.podcasts"])
        return t
    }()

    static let prefixes: [(String, AppGroup)] = [("com.jetbrains.", .code), ("com.adobe.", .media)]

    static let categories: [String: AppGroup] = [
        "public.app-category.developer-tools": .code,
        "public.app-category.social-networking": .chat,
        "public.app-category.productivity": .docs, "public.app-category.business": .docs,
        "public.app-category.education": .docs, "public.app-category.reference": .docs,
        "public.app-category.music": .media, "public.app-category.video": .media,
        "public.app-category.photography": .media, "public.app-category.graphics-design": .media,
        "public.app-category.entertainment": .media,
    ]

    public static func group(bundleID: String?, lsCategory: String?) -> AppGroup {
        if let id = bundleID?.lowercased() {
            if let g = table[id] { return g }
            if let g = prefixes.first(where: { id.hasPrefix($0.0) })?.1 { return g }
        }
        return lsCategory.flatMap { categories[$0.lowercased()] } ?? .other
    }
}

/// ⌥⇧ [: every app on one display onto a workspace of its own kind.
///
/// 1. An app rule with a `workspace` (for this display, or for any display) puts the app there.
/// 2. Every other app goes with its `AppGroup`. A group joins the workspace of a rule for an app
///    of the same group (Terminal goes with a VS Code rule), else takes the next workspace no
///    rule claims, in a fixed order (browsers, code, chat, docs, media, other), so pressing the
///    key again changes nothing. Past the last free workspace, groups share it.
public enum AutoArrange {
    public struct App: Sendable, Equatable {
        public var pid: Int32
        public var bundleID: String?
        public var lsCategory: String?
        public init(pid: Int32, bundleID: String?, lsCategory: String? = nil) {
            self.pid = pid; self.bundleID = bundleID; self.lsCategory = lsCategory
        }
        public var group: AppGroup { AppCategory.group(bundleID: bundleID, lsCategory: lsCategory) }
    }

    /// Why an app went where it did (for the log).
    public enum Reason: Sendable, Equatable {
        case rule
        case group(AppGroup)
    }

    /// The rules that place apps on `display`: usable, not ignore, with a workspace, and either
    /// for any display or for this one.
    static func rules(_ rules: [AppRule], for display: Display, in displays: [Display]) -> [AppRule] {
        rules.filter { r in
            guard r.problem == nil, !r.isIgnore, r.workspace != nil else { return false }
            guard let sel = r.display else { return true }
            return AppRules.display(for: sel, in: displays)?.uuid == display.uuid
        }
    }

    /// The workspace for each app (by pid). Apps with an "ignore" rule, or a rule for another
    /// display, aren't in the result: they stay where they are.
    public static func assign(apps: [App], rules all: [AppRule], display: Display, displays: [Display])
        -> [Int32: (workspace: Int, reason: Reason)] {
        let mine = rules(all, for: display, in: displays)
        var out: [Int32: (workspace: Int, reason: Reason)] = [:]
        var rest: [App] = []
        for a in apps {
            if let id = a.bundleID, let r = AppRules.match(all, bundleID: id) {
                if r.isIgnore { continue }
                if let ws = r.workspace, mine.contains(where: { $0.normalizedApp == r.normalizedApp }) {
                    out[a.pid] = (ws, .rule); continue
                }
                if r.workspace != nil, r.display != nil { continue }      // a rule for another display
            }
            rest.append(a)
        }
        // A group goes with the first rule for an app of its kind ("other" never does).
        let lsByBundle = Dictionary(apps.compactMap { a in a.bundleID.map { ($0.lowercased(), a.lsCategory) } },
                                    uniquingKeysWith: { a, _ in a })
        var groupWorkspace: [AppGroup: Int] = [:]
        for r in mine {
            let g = AppCategory.group(bundleID: r.normalizedApp, lsCategory: lsByBundle[r.normalizedApp] ?? nil)
            if g != .other, groupWorkspace[g] == nil, let ws = r.workspace { groupWorkspace[g] = ws }
        }
        let claimed = Set(mine.compactMap(\.workspace))
        var free = (1...WorkspaceState.count).filter { !claimed.contains($0) }
        let present = Set(rest.map(\.group))
        for g in AppGroup.allCases where present.contains(g) && groupWorkspace[g] == nil {
            groupWorkspace[g] = free.count > 1 ? free.removeFirst() : (free.first ?? WorkspaceState.count)
        }
        for a in rest { out[a.pid] = (groupWorkspace[a.group]!, .group(a.group)) }
        return out
    }
}
