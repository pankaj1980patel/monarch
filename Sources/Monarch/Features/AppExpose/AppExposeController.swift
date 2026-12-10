import AppKit
import MonarchCore

/// Monarch's App Exposé: every window of one app on the mouse's display, laid out in rows like
/// macOS's, each a live picture of the window (or a card with its icon when it can't be
/// captured: no Screen Recording permission, minimized, its app hidden).
///
/// Unlike macOS's App Exposé it lists the app's windows on every workspace and every display,
/// minimized ones and those of a hidden app too, and picking one goes there (switching its
/// workspace, un-minimizing it) the way the overview does.
///
/// - Opens for the focused window's app (⌥⇧⌘ Space, or the three-finger swipe ↓ when
///   `gestures.appExpose` is "monarch"). The same key or swipe closes it.
/// - ← → ↑ ↓ select, hover selects; ↩ / Space / click opens; 1–9 open that card;
///   ⇥ / ⇧⇥ the next / previous app; ⌘W / ⌘M close / minimize the selected window (it stays
///   open); ⎋, right-click or a click outside the cards closes.
///
/// Pictures (`WindowPreviews`) need Screen Recording permission; with `appExposePreviews` off,
/// or without the permission, nothing is captured. They're taken when it opens and dropped
/// when it closes.
@MainActor
final class AppExposeController {
    private let engine: WindowEngine
    private let displays: DisplayManager
    private let workspaces: WorkspaceManager
    private let autoFocus: AutoFocusManager
    private let perf: PerformanceMonitor
    private lazy var panel = AppExposePanel(controller: self)

    private(set) var isOpen = false
    private var pid: pid_t = 0
    private var display: Display?
    fileprivate private(set) var items: [AppExposeItem] = []
    fileprivate private(set) var layout = AppExposeModel.Layout.empty
    fileprivate private(set) var selected = 0
    private var openedAt: Double = 0
    private var gestureActive = false
    private var guardUntil: Double = 0
    private var refreshWork: DispatchWorkItem?
    /// The latest picture of each window, by id. Kept between opens (in memory only) so App
    /// Exposé opens at once with the last pictures, then swaps in fresh ones as they arrive.
    /// A window's picture goes when the window does.
    fileprivate private(set) var pictures: [CGWindowID: CGImage] = [:]
    /// Bumped on every open / close: pictures captured for an earlier open are dropped.
    private var generation = 0
    /// `appExposePreviews` in config.jsonc.
    var previews = true { didSet { if !previews { dropPictures() } } }
    /// Windows whose capture came back empty this open (not asked for again until the next open).
    private var failed = Set<CGWindowID>()
    /// When each saved picture was last shown, to drop the oldest past `pictureBudget`.
    private var shownAt: [CGWindowID: Double] = [:]
    /// Most memory the saved pictures may use; the least recently shown go first.
    private static let pictureBudget = 150 * 1024 * 1024
    /// What a refresh would change (ids, minimized / hidden, rounded sizes). A title alone
    /// changing only redraws, later and coalesced, so a busy terminal doesn't rebuild it.
    private var shape: [String] = []
    /// What's typed: only windows whose title or place match show.
    private var query = ""
    /// ⌘A selected all of it: typing replaces it, ⌫ clears it.
    private var querySelected = false

    /// A short on-screen notice ("Finder has no windows").
    var onNotice: ((String) -> Void)?
    /// Opening it closes the overview (one overlay at a time).
    var willOpen: (() -> Void)?

    init(engine: WindowEngine, displays: DisplayManager, workspaces: WorkspaceManager,
         autoFocus: AutoFocusManager, perf: PerformanceMonitor) {
        self.engine = engine
        self.displays = displays
        self.workspaces = workspaces
        self.autoFocus = autoFocus
        self.perf = perf
        // While open, the app's windows changing (closed, minimized, renamed, a new one) shows.
        engine.onUpdate { [unowned self] w in
            guard isOpen, w.pid == pid else { return }
            scheduleRefresh(soon: currentShape() != shape)
        }
        engine.onRemove { [unowned self] id in
            pictures[id] = nil
            shownAt[id] = nil
            if isOpen, items.contains(where: { $0.id == id }) { scheduleRefresh() }
        }
    }

    // MARK: Open / close

    func toggle(eventTime: Double) { isOpen ? close() : open(eventTime: eventTime) }

    /// Opens for the focused window's app (or the frontmost app, or the most recent one).
    func open(eventTime: Double) {
        guard !isOpen else { return }
        guard let app = initialApp() else { NSSound.beep(); return }
        let screens = displays.displays
        let mouse = AutoFocusManager.cursor()
        guard let d = screens.first(where: { $0.frame.contains(mouse) }) ?? screens.first else { return }
        let ids = windows(of: app)
        guard !ids.isEmpty else { onNotice?("\(appName(app)) has no windows"); return }
        // Checked before `willOpen` closes the overview or the switcher: giving up after that
        // would leave nothing on screen.
        guard fits(ids, on: d, screens: screens) else { onNotice?(Self.tooMany(appName(app))); return }
        willOpen?()
        isOpen = true
        query = ""
        openedAt = PerformanceMonitor.now()
        pid = app
        display = d
        generation += 1
        let gen = generation
        if !previews || !WindowPreviews.allowed { dropPictures() }
        // Cached pictures (or the app's icon) show at once; every picture is then re-taken.
        load(ids, keep: nil, retake: true) { [weak self, perf] in
            if self?.generation == gen { perf.record("17 app exposé: open → pictures in", since: eventTime) }
        }
        guard isOpen else { return }   // too many windows to show
        CATransaction.begin()
        CATransaction.setCompletionBlock { [perf] in perf.record("16 app exposé: open → first frame", since: eventTime) }
        panel.show(on: d)
        CATransaction.commit()
        Motion.announce("App Exposé: \(appName(app)), \(ids.count) window\(ids.count == 1 ? "" : "s")")
        DispatchQueue.main.async { [weak self] in self?.engine.pruneDeadWindows() }   // ghosts gone next refresh
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        refreshWork?.cancel()
        refreshWork = nil
        items = []
        generation += 1
        panel.hide()
    }

    /// A display was plugged in or out: the open panel is on a display that may be gone.
    func displaysChanged() { close() }

    /// The gesture recognizer: fingers down / all lifted. With tap-to-click on, lifting three
    /// fingers after the swipe that opened it registers as a click.
    func gesture(active: Bool, guardSeconds: Double = 0.35) {
        gestureActive = active
        if !active { guardUntil = PerformanceMonitor.now() + guardSeconds }
    }

    // MARK: Content

    private func initialApp() -> pid_t? {
        if let f = engine.focusedID, let w = engine.windows[f] { return w.pid }
        if let p = NSWorkspace.shared.frontmostApplication?.processIdentifier, engine.windows.values.contains(where: { $0.pid == p }) {
            return p
        }
        return appOrder().first
    }

    /// The app's windows in card order: by workspace, most recent first within one.
    private func windows(of app: pid_t) -> [CGWindowID] {
        let minimized = Set(engine.windows.values.filter { $0.pid == app && $0.isMinimized }.map(\.id))
        let screens = displays.displays
        let here = display?.uuid ?? screens.first { $0.frame.contains(AutoFocusManager.cursor()) }?.uuid   // before open sets it
        // This display first, then the others in their usual order.
        let order = screens.filter { $0.uuid == here } + screens.filter { $0.uuid != here }
        return AppExposeModel.byWorkspace(recentWindows(of: app), place: { [self] in place(of: $0, displayOrder: order) },
                                          minimized: minimized)
    }

    /// The app's windows, most recently used first (minimized last).
    private func recentWindows(of app: pid_t) -> [CGWindowID] {
        let mine = engine.windows.values.filter { $0.pid == app }
        return AppExposeModel.order(windows: mine.map(\.id), mru: autoFocus.mru,
                                    minimized: Set(mine.filter(\.isMinimized).map(\.id)))
    }

    /// The display and workspace a window is on (or, minimized, was minimized from); nil for the
    /// scratchpad and a window stranded off screen (they sort after the others).
    private func place(of id: CGWindowID, displayOrder: [Display]) -> AppExposeModel.Place? {
        let state = workspaces.state
        guard let w = engine.windows[id] else { return nil }
        func at(_ uuid: String, _ ws: Int) -> AppExposeModel.Place? {
            guard ws != ParkedWindow.scratchpadWorkspace, let i = displayOrder.firstIndex(where: { $0.uuid == uuid }) else { return nil }
            return AppExposeModel.Place(display: i, workspace: ws)
        }
        if w.isMinimized { return state.minimizedOrigin(id).flatMap { at($0.scr, $0.ws) } }
        if let p = state.parked(id) { return at(p.scr, p.ws) }
        guard !workspaces.isStranded(id), let d = Geometry.display(for: w.frame, in: displayOrder) else { return nil }
        return at(d.uuid, state.workspace(of: id, displayUUID: d.uuid).number)
    }

    /// Apps with windows, most recently used first (for ⇥).
    private func appOrder() -> [pid_t] {
        AppExposeModel.apps(mru: autoFocus.mru, appOf: { [engine] in engine.windows[$0]?.pid },
                            others: Array(Set(engine.windows.values.map(\.pid))))
    }

    /// Builds the cards for `ids`, keeping `keep` selected if it's still there.
    /// `retake`: capture every window again, not only those without a picture yet.
    private func load(_ ids: [CGWindowID], keep: CGWindowID?, retake: Bool = false, done: (@MainActor () -> Void)? = nil) {
        guard let d = display else { return }
        let screens = displays.displays
        items = ids.map { item(for: $0, screens: screens) }
        if !query.isEmpty {
            items = items.filter { AppExposeModel.matches(query, [$0.heading, $0.detail ?? "", $0.place]) }
        }
        layout = AppExposeModel.layout(aspects: items.map { AppExposeModel.aspect($0.rect?.size) }, size: d.frame.size)
        shape = currentShape()
        if retake { failed = [] }
        // So many windows that no card would be big enough to see.
        if layout.tiles.count != items.count {
            let name = appName(pid)
            close()
            onNotice?(Self.tooMany(name))
            return
        }
        let now = PerformanceMonitor.now()
        for id in ids where pictures[id] != nil { shownAt[id] = now }
        // Like ⌘Tab: start on the window used before the focused one (the cards go by workspace,
        // so it can be anywhere), else on the most recent.
        let start: CGWindowID? = {
            guard keep == nil, query.isEmpty else { return keep }
            let recent = recentWindows(of: pid).filter { id in items.contains { $0.id == id } }
            return AppExposeModel.start(recent: recent, focused: engine.focusedID,
                                        minimized: Set(items.filter(\.minimized).map(\.id)))
        }()
        selected = start.flatMap { k in items.firstIndex { $0.id == k } } ?? 0
        panel.load(header: header(), items: items, layout: layout, selected: selected, display: d,
                   pictures: pictures.filter { k, _ in ids.contains(k) })
        capturePictures(all: retake, done: done)
    }

    /// Captures the windows that have no picture yet, each at the size it's drawn.
    private func capturePictures(all: Bool, done: (@MainActor () -> Void)?) {
        guard previews, WindowPreviews.allowed else { return }
        let scale = SwitcherController.cocoaScreen(for: display?.id)?.backingScaleFactor ?? 2
        var sides: [CGWindowID: CGFloat] = [:]
        for (i, item) in items.enumerated() where (all || (pictures[item.id] == nil && !failed.contains(item.id))) && item.capturable && i < layout.previews.count {
            let r = layout.previews[i]
            sides[item.id] = max(r.width, r.height) * scale
        }
        guard !sides.isEmpty else { return }
        let gen = generation
        let wanted = sides
        failed.formUnion(wanted.keys)   // cleared one by one as pictures arrive
        WindowPreviews.capture(Array(wanted.keys), longestSide: { wanted[$0] ?? 800 }, each: { [weak self] id, picture in
            guard let self, self.isOpen, self.generation == gen else { return }
            // It could be captured, even if a search hid it meanwhile (kept for when it's back).
            self.failed.remove(id)
            self.pictures[id] = picture.image
            guard self.items.contains(where: { $0.id == id }) else { return }
            self.shownAt[id] = PerformanceMonitor.now()
            self.panel.picture(for: id, image: picture.image)
        }, done: { [weak self] in
            self?.trimPictures()
            done?()
        })
    }

    /// `soon`: windows came, went, changed state or size. Otherwise only a title changed: that
    /// waits and coalesces.
    private func scheduleRefresh(soon: Bool = true) {
        if !soon, refreshWork != nil { return }      // one already coming
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isOpen else { return }
            self.refreshWork = nil
            let ids = self.windows(of: self.pid)
            guard !ids.isEmpty else { self.close(); return }
            let keep = self.items.indices.contains(self.selected) ? self.items[self.selected].id : nil
            self.load(ids, keep: keep)
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (soon ? 0.05 : 0.5), execute: work)
    }

    /// The app's windows as a refresh sees them, without titles.
    private func currentShape() -> [String] {
        let hidden = engine.hiddenPIDs.contains(pid)
        return windows(of: pid).map { id in
            let w = engine.windows[id]
            let size = w.map { "\(Int($0.frame.width / 16))x\(Int($0.frame.height / 16))" } ?? "-"
            return "\(id) \(w?.isMinimized == true) \(hidden) \(size)"
        }
    }

    /// Drops the least recently shown pictures while they take more than `pictureBudget`
    /// (never one on screen now).
    private func trimPictures() {
        func bytes(_ i: CGImage) -> Int { i.bytesPerRow * i.height }
        var total = pictures.values.reduce(0) { $0 + bytes($1) }
        guard total > Self.pictureBudget else { return }
        let onScreen = isOpen ? Set(items.map(\.id)) : []
        for id in pictures.keys.sorted(by: { (shownAt[$0] ?? 0) < (shownAt[$1] ?? 0) }) where !onScreen.contains(id) {
            guard total > Self.pictureBudget else { break }
            if let i = pictures.removeValue(forKey: id) { total -= bytes(i) }
            shownAt[id] = nil
        }
    }

    private func dropPictures() {
        pictures = [:]
        shownAt = [:]
    }

    private func header() -> AppExposeHeader {
        let n = recentWindows(of: pid).count
        let hidden = engine.hiddenPIDs.contains(pid)
        return AppExposeHeader(name: appName(pid), icon: AppIcons.icon(pid, points: AppExposePanel.headerIcon),
                               cardIcon: AppIcons.icon(pid, points: AppExposePanel.cardIcon),
                               count: (query.isEmpty ? "" : "\(items.count) of ") + (n == 1 ? "1 window" : "\(n) windows")
                                   + (hidden ? "  ·  app hidden" : ""),
                               multipleApps: appOrder().count > 1,
                               needsPermission: previews && !WindowPreviews.allowed, query: query, querySelected: querySelected)
    }

    private static func tooMany(_ app: String) -> String { "\(app) has too many windows for App Exposé" }

    /// Every window of `ids` gets a card big enough to see on `d`.
    private func fits(_ ids: [CGWindowID], on d: Display, screens: [Display]) -> Bool {
        let aspects = ids.map { AppExposeModel.aspect(item(for: $0, screens: screens).rect?.size) }
        return AppExposeModel.layout(aspects: aspects, size: d.frame.size).tiles.count == ids.count
    }

    private func item(for id: CGWindowID, screens: [Display]) -> AppExposeItem {
        let w = engine.windows[id]
        let state = workspaces.state
        let parked = state.parked(id)
        let origin = w?.isMinimized == true ? state.minimizedOrigin(id) : nil
        let home: Display? = {
            if let o = origin, let d = screens.first(where: { $0.uuid == o.scr }) { return d }
            if let p = parked { return screens.first { $0.uuid == p.scr } }
            return w.flatMap { Geometry.display(for: $0.frame, in: screens) }
        }()
        // Where the window sits on its display (relative to the display's frame).
        let rect: CGRect? = {
            guard let d = home else { return nil }
            if let p = parked, !p.isAsleep {
                return CGRect(x: p.x + d.visibleFrame.minX - d.frame.minX, y: p.y + d.visibleFrame.minY - d.frame.minY,
                              width: p.w, height: p.h)
            }
            return w.map { $0.frame.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY) }
        }()
        let many = screens.count > 1
        let on = many ? home.map { "  ·  " + $0.name } ?? "" : ""
        func ws(_ n: Int) -> String { "Workspace \(n)" + (workspaces.names[n].map { " " + $0 } ?? "") }
        var shown = false
        let place: String = {
            guard let w else { return "" }
            if w.isMinimized { return "Minimized" + (workspaces.minimizedLabel(id).map { ", from " + $0 } ?? "") }
            if engine.hiddenPIDs.contains(w.pid) { return "App hidden" + on }
            if let p = parked {
                if p.isScratchpad { return "Scratchpad (hidden)" }
                return ws(p.ws) + " (hidden)" + on
            }
            let (n, isShown) = state.workspace(of: id, displayUUID: home?.uuid ?? "")
            shown = isShown
            if w.isFullScreen { return "Full screen  ·  " + ws(n) + on }
            if workspaces.isStranded(id) { return "Off screen" }
            return ws(n) + on
        }()
        let title = w?.title ?? ""
        let lines = WindowLabel.lines(title, bundleID: NSRunningApplication(processIdentifier: w?.pid ?? 0)?.bundleIdentifier)
        return AppExposeItem(id: id, heading: lines.heading.isEmpty ? (title.isEmpty ? "Untitled window" : title) : lines.heading,
                             detail: lines.detail, place: place, shown: shown, minimized: w?.isMinimized == true,
                             displaySize: home?.frame.size ?? .zero, rect: rect,
                             capturable: w.map { !$0.isMinimized && !engine.hiddenPIDs.contains($0.pid) } ?? false,
                             screenColor: many ? (home?.isBuiltin == true ? .builtin : .monitor) : nil)
    }

    private func appName(_ pid: pid_t) -> String {
        engine.apps[pid]?.name ?? NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App"
    }

    // MARK: Keyboard

    /// Returns true if handled. Any key but ⌘A ends a select-all of the search.
    fileprivate func key(_ e: NSEvent) -> Bool {
        let code = Int(e.keyCode)
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        // ⌘A ⌘W ⌘M ⌘S are without ⇧ only (⇧ is left out of `mods`: it types capitals).
        let plainCommand = mods == [.command] && !e.modifierFlags.contains(.shift)
        if plainCommand, code == 0 {                                                        // ⌘A: select the search
            if !query.isEmpty, !querySelected { querySelected = true; panel.header(header()) }
            return true
        }
        let wasSelected = querySelected, before = query
        querySelected = false
        let handled = handleKey(e, code: code, mods: mods, plainCommand: plainCommand, selected: wasSelected)
        if wasSelected, isOpen, query == before { panel.header(header()) }                  // just unselect
        return handled
    }

    private func handleKey(_ e: NSEvent, code: Int, mods: NSEvent.ModifierFlags, plainCommand: Bool, selected allSelected: Bool) -> Bool {
        if code == 53 { query.isEmpty ? close() : search(""); return true }                // ⎋: clear search, then close
        if plainCommand, [13, 46].contains(code) {                                          // ⌘W ⌘M
            guard items.indices.contains(self.selected) else { NSSound.beep(); return true }
            let id = items[self.selected].id
            if code == 13 { WindowActions.close(id, engine: engine) } else { WindowActions.minimize(id, engine: engine) }
            return true
        }
        if mods.isEmpty || mods == [.command] || mods == [.option],
           let q = AppExposeModel.editSearch(query, selected: allSelected, keyCode: code, command: mods == [.command], option: mods == [.option]) {
            search(q); return true                                                          // ⌫, ⌥⌫ word, ⌘⌫ all
        }
        if plainCommand, code == 1, needsPermission {                                 // ⌘S: Screen Recording settings
            close()
            // Asks macOS first (that's what puts Monarch in the list), then shows the page.
            WindowPreviews.requestOnce()
            WindowPreviews.openSettings()
            return true
        }
        guard mods.isEmpty else { return false }
        switch code {
        case 123: select(AppExposeModel.move(self.selected, dx: -1, dy: 0, in: layout))
        case 124: select(AppExposeModel.move(self.selected, dx: 1, dy: 0, in: layout))
        case 126: select(AppExposeModel.move(self.selected, dx: 0, dy: -1, in: layout))
        case 125: select(AppExposeModel.move(self.selected, dx: 0, dy: 1, in: layout))
        case 36, 76: pick(self.selected)                                                         // ↩ / enter
        case 49 where query.isEmpty: pick(self.selected)                                         // Space (a space while searching)
        case 48: switchApp(step: e.modifierFlags.contains(.shift) ? -1 : 1)                 // ⇥ / ⇧⇥
        default:
            // 1–9: the card with that number.
            if let n = OverviewModel.workspace(forKeyCode: code), n >= 1, n <= 9,
               !AppExposeModel.digitTypes(query: query, shift: false) {     // ⇧ has no meaning of its own here: ⇧3 types #
                if n - 1 < items.count { pick(n - 1) } else { NSSound.beep() }
                return true
            }
            // 0 has no card: nothing to pick, and not the start of a search.
            if OverviewModel.workspace(forKeyCode: code) == 10, query.isEmpty { NSSound.beep(); return true }
            // Anything else typed searches the windows' titles and places.
            guard let typed = e.characters, !typed.isEmpty,
                  typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
            else { return false }
            search(AppExposeModel.typeInSearch(query, selected: allSelected, typed))
        }
        return true
    }

    private var needsPermission: Bool { previews && !WindowPreviews.allowed }

    /// Shows only the windows matching `q`, keeping the selected one if it still matches.
    private func search(_ q: String) {
        guard q != query else { return }
        let keep = items.indices.contains(selected) ? items[selected].id : nil
        query = q
        load(windows(of: pid), keep: keep)
    }

    private func select(_ i: Int) {
        guard i != selected, items.indices.contains(i) else { return }
        selected = i
        panel.select(i)
    }

    private func switchApp(step: Int) {
        guard let next = AppExposeModel.app(after: pid, step: step, in: appOrder()) else { NSSound.beep(); return }
        let ids = windows(of: next)
        guard !ids.isEmpty, let d = display else { return }
        // Too many to show: stay on this app (with the notice) rather than closing.
        guard fits(ids, on: d, screens: displays.displays) else { NSSound.beep(); onNotice?(Self.tooMany(appName(next))); return }
        pid = next
        query = ""
        load(ids, keep: nil, retake: true)   // its saved pictures may be from an earlier open
        Motion.announce("\(appName(next)), \(ids.count) window\(ids.count == 1 ? "" : "s")")
    }

    // MARK: Mouse

    fileprivate func hover(_ i: Int?) { if let i { select(i) } }

    fileprivate func click(_ i: Int?, right: Bool) {
        if clickGuarded() { return }
        guard !right, let i else { close(); return }
        pick(i)
    }

    private func clickGuarded() -> Bool {
        let now = PerformanceMonitor.now()
        return gestureActive || now - openedAt < 0.4 || now < guardUntil
    }

    /// Goes to the window: its workspace shown (or it un-minimized, its app shown) and it focused.
    private func pick(_ i: Int) {
        guard items.indices.contains(i) else { return }
        let id = items[i].id
        close()
        workspaces.bringBack(id)
    }
}

// MARK: - Panel and view

struct AppExposeItem {
    enum ScreenColor { case builtin, monitor }
    let id: CGWindowID
    let heading: String
    let detail: String?
    /// "Workspace 3 (hidden)  ·  LG", "Minimized, from workspace 2", …
    let place: String
    /// On the workspace showing now.
    let shown: Bool
    let minimized: Bool
    let displaySize: CGSize
    /// The window's frame relative to its display (nil: unknown).
    let rect: CGRect?
    /// Not minimized and its app not hidden: ScreenCaptureKit can take its picture.
    let capturable: Bool
    /// The display's dot colour (nil with one display).
    let screenColor: ScreenColor?
}

struct AppExposeHeader {
    let name: String
    let icon: NSImage?
    /// The icon on a window that has no picture.
    let cardIcon: NSImage?
    let count: String
    let multipleApps: Bool
    /// Previews are on but Screen Recording isn't allowed: the header says how to allow it.
    let needsPermission: Bool
    /// The search typed so far ("" = none).
    let query: String
    /// ⌘A: the search text is all selected.
    var querySelected = false
}

/// Borderless panels can't normally become key; this one can, without activating Monarch.
private final class AppExposeKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class AppExposePanel {
    static let headerIcon: CGFloat = 44
    static let cardIcon: CGFloat = 72
    private let panel: AppExposeKeyPanel
    private let blur = NSVisualEffectView()
    private let view: AppExposeView

    init(controller: AppExposeController) {
        panel = AppExposeKeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        view = AppExposeView(controller: controller)
        view.autoresizingMask = [.width, .height]
        blur.addSubview(view)
        panel.contentView = blur
    }

    func load(header: AppExposeHeader, items: [AppExposeItem], layout: AppExposeModel.Layout, selected: Int, display: Display,
              pictures: [CGWindowID: CGImage]) {
        let frame = SwitcherController.cocoaScreen(for: display.id)?.frame ?? .zero
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        blur.frame = NSRect(origin: .zero, size: frame.size)
        view.frame = blur.bounds
        view.configure(header: header, items: items, layout: layout, selected: selected, pictures: pictures)
    }

    func select(_ i: Int) { view.select(i) }
    func header(_ h: AppExposeHeader) { view.setHeader(h) }
    func picture(for id: CGWindowID, image: CGImage) { view.picture(for: id, image: image) }

    func show(on display: Display) {
        let animated = !Motion.reduced
        panel.alphaValue = animated ? 0 : 1
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(view)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                panel.animator().alphaValue = 1
            }
        }
    }

    /// Hides it and lets go of the drawn cards: a full-screen bitmap isn't kept while closed.
    func hide() {
        panel.orderOut(nil)
        view.clear()
        let tiny = NSRect(x: 0, y: 0, width: 1, height: 1)
        panel.setFrame(tiny, display: false)
        blur.frame = tiny
        view.frame = tiny
    }
}

/// Draws the header and the cards. Flipped, so y grows downwards (the model's coordinates).
@MainActor
private final class AppExposeView: NSView {
    unowned let controller: AppExposeController
    private var header: AppExposeHeader?
    private var items: [AppExposeItem] = []
    private var grid = AppExposeModel.Layout.empty
    private var selected = 0
    private var tracking: NSTrackingArea?
    /// Live pictures by window id; a window without one is drawn as a card with the app's icon.
    private var pictures: [CGWindowID: NSImage] = [:]
    /// How far a window's shadow and selection ring reach outside its rect (for redraws).
    private static let reach: CGFloat = 28

    private static let tint = NSColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 0.5)
    private static let card = NSColor(red: 0.12, green: 0.125, blue: 0.15, alpha: 0.94)
    private static let amber = NSColor(red: 1.0, green: 0.78, blue: 0.35, alpha: 1)
    private static let blue = NSColor(red: 0.40, green: 0.64, blue: 1.00, alpha: 1)

    init(controller: AppExposeController) {
        self.controller = controller
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Monarch App Exposé: the app's windows. Arrows move, Return opens, Tab next app, Escape closes.")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(header: AppExposeHeader, items: [AppExposeItem], layout: AppExposeModel.Layout, selected: Int,
                   pictures cached: [CGWindowID: CGImage]) {
        var next: [CGWindowID: NSImage] = [:]
        for (i, item) in items.enumerated() where i < layout.previews.count {
            if let image = cached[item.id] { next[item.id] = NSImage(cgImage: image, size: layout.previews[i].size) }
        }
        pictures = next
        self.header = header
        self.items = items
        self.grid = layout
        self.selected = selected
        needsDisplay = true
        updateTrackingAreas()
    }

    func clear() {
        header = nil
        items = []
        grid = AppExposeModel.Layout.empty
        pictures = [:]
        layer?.contents = nil
    }

    /// Repaints only the old and new card.
    func select(_ i: Int) {
        guard i != selected else { return }
        let old = selected
        selected = i
        for k in [old, i] where grid.tiles.indices.contains(k) { setNeedsDisplay(grid.tiles[k].insetBy(dx: -Self.reach, dy: -Self.reach)) }
    }

    func setHeader(_ h: AppExposeHeader) {
        header = h
        setNeedsDisplay(NSRect(x: 0, y: 0, width: bounds.width, height: AppExposeModel.top))
    }

    /// A window's picture arrived: draw it in place of its card.
    func picture(for id: CGWindowID, image: CGImage) {
        guard let i = items.firstIndex(where: { $0.id == id }), i < grid.tiles.count else { return }
        pictures[id] = NSImage(cgImage: image, size: grid.previews[i].size)
        setNeedsDisplay(grid.tiles[i].insetBy(dx: -Self.reach, dy: -Self.reach))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private func tile(_ e: NSEvent) -> Int? { AppExposeModel.tile(at: convert(e.locationInWindow, from: nil), in: grid) }

    override func keyDown(with event: NSEvent) { if !controller.key(event) { super.keyDown(with: event) } }
    override func mouseMoved(with event: NSEvent) { controller.hover(tile(event)) }
    override func mouseDown(with event: NSEvent) { controller.click(tile(event), right: false) }
    override func rightMouseDown(with event: NSEvent) { controller.click(nil, right: true) }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        Self.tint.setFill()
        dirty.fill()
        guard let header else { return }
        drawHeader(header, dirty: dirty)
        if items.isEmpty, !header.query.isEmpty {
            text("No windows match “\(header.query)”", at: NSRect(x: 0, y: bounds.midY - 14, width: bounds.width, height: 28),
                 size: 20, weight: .medium, alpha: 0.55, align: .center)
        }
        for (i, item) in items.enumerated() where i < grid.tiles.count {
            guard grid.tiles[i].insetBy(dx: -Self.reach, dy: -Self.reach).intersects(dirty) else { continue }
            drawWindow(item, number: i < 9 ? i + 1 : nil, preview: grid.previews[i], tile: grid.tiles[i], icon: header.cardIcon, selected: i == selected)
        }
    }

    private func drawHeader(_ h: AppExposeHeader, dirty: NSRect) {
        let m = AppExposeModel.margin, s = AppExposePanel.headerIcon
        let area = NSRect(x: m, y: 36, width: bounds.width - 2 * m, height: AppExposeModel.top - 36)
        guard area.intersects(dirty) else { return }
        h.icon?.draw(in: NSRect(x: m, y: 36, width: s, height: s), from: .zero, operation: .sourceOver,
                     fraction: 1, respectFlipped: true, hints: nil)
        let x = m + s + 14, w = area.width - s - 14
        // The search field, top right: what's typed, or how to start.
        let fieldW = min(340, w * 0.4)
        let field = NSRect(x: bounds.width - m - fieldW, y: 38, width: fieldW, height: 30)
        let box = NSBezierPath(roundedRect: field, xRadius: 8, yRadius: 8)
        NSColor(white: 1, alpha: h.query.isEmpty ? 0.07 : 0.14).setFill(); box.fill()
        (h.query.isEmpty ? NSColor(white: 1, alpha: 0.12) : Self.blue).setStroke(); box.lineWidth = 1; box.stroke()
        let inner = NSRect(x: field.minX + 12, y: field.minY + 6, width: field.width - 24, height: 18)
        if h.query.isEmpty {
            text("⌕  Type to search titles", at: inner, size: 13, weight: .regular, alpha: 0.4)
        } else {
            let line = NSMutableAttributedString(string: "⌕  ", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.95)])
            var q: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                    .foregroundColor: NSColor(white: 1, alpha: 0.95)]
            if h.querySelected { q[.backgroundColor] = Self.blue.withAlphaComponent(0.55) }
            line.append(NSAttributedString(string: h.query, attributes: q))
            if !h.querySelected { line.append(NSAttributedString(string: "▏", attributes: q)) }
            line.draw(with: inner, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        text(h.name, at: NSRect(x: x, y: 36, width: w - fieldW - 20, height: 26), size: 21, weight: .bold, alpha: 0.98)
        let keys = "←→↑↓ select   ↩ open   1–9 open that one" + (h.multipleApps ? "   ⇥ next app" : "")
            + "   ⌘W close   ⌘M minimize   " + (h.query.isEmpty ? "⎋ done" : "⌫ edit   ⎋ clear search")
        text(h.count + "      " + keys, at: NSRect(x: x, y: 64, width: w - fieldW - 20, height: 18), size: 12, weight: .regular, alpha: 0.5)
        if h.needsPermission {
            text("Window previews need Screen Recording permission: press ⌘S to open System Settings, allow Monarch, then quit and reopen Monarch.",
                 at: NSRect(x: x, y: 84, width: w, height: 18), size: 12, weight: .medium, color: Self.amber)
        }
    }

    /// One window: its live picture (or a card with the app's icon), the selection ring, and
    /// its title and where it is underneath, like macOS's App Exposé.
    private func drawWindow(_ item: AppExposeItem, number: Int?, preview p: NSRect, tile: NSRect, icon: NSImage?, selected: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if item.minimized && !selected { ctx.setAlpha(0.6) }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer(); ctx.restoreGState() }

        let radius: CGFloat = 10
        let shape = NSBezierPath(roundedRect: p, xRadius: radius, yRadius: radius)
        // Shadow under the window.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.55)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.set()
        Self.card.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        if let picture = pictures[item.id] {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            picture.draw(in: p, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 1, alpha: 0.12).setStroke(); shape.lineWidth = 1; shape.stroke()
        } else {
            drawCard(item, in: p, icon: icon)
        }

        if selected {
            let ring = NSBezierPath(roundedRect: p.insetBy(dx: -5, dy: -5), xRadius: radius + 4, yRadius: radius + 4)
            Self.blue.setStroke(); ring.lineWidth = 4; ring.stroke()
        }

        // Title, and where it is, centred under the window.
        // As wide as the window plus half the gap each side, so neighbours' titles don't overlap.
        let lw = tile.width + AppExposeModel.gapX
        let lx = tile.midX - lw / 2
        let title = item.detail.map { item.heading + " — " + $0 } ?? item.heading
        text(title, at: NSRect(x: lx, y: p.maxY + 8, width: lw, height: 17), size: 13, weight: .semibold,
             alpha: selected ? 1 : 0.78, align: .center)
        // Where it is, then the digit that opens it: "Workspace 2 – (3)".
        // The number is in amber, so it stands out from the place.
        // Cut from the middle when it's too long, so the number at the end stays.
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let line = NSMutableAttributedString(string: item.place, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: item.shown ? .semibold : .regular),
            .foregroundColor: item.shown ? Self.blue : NSColor(white: 1, alpha: selected ? 0.7 : 0.45),
            .paragraphStyle: style,
        ])
        if let number {
            line.append(NSAttributedString(string: (item.place.isEmpty ? "" : " – ") + "(\(number))", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
                .foregroundColor: Self.amber.withAlphaComponent(selected ? 1 : 0.85),
                .paragraphStyle: style,
            ]))
        }
        line.draw(with: NSRect(x: lx, y: p.maxY + 25, width: lw, height: 15), options: [.usesLineFragmentOrigin])
    }

    /// A window with no picture (no permission, minimized, its app hidden): the app's icon in
    /// the middle, "Minimized" / "App hidden" under it, and a small map of where it sits.
    private func drawCard(_ item: AppExposeItem, in p: NSRect, icon: NSImage?) {
        let side = min(AppExposePanel.cardIcon, p.height * 0.45, p.width * 0.45)
        let iconRect = NSRect(x: p.midX - side / 2, y: p.midY - side / 2 - (p.height > 140 ? 10 : 0), width: side, height: side)
        icon?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
        let state = item.minimized ? "Minimized" : (item.capturable ? nil : "App hidden")
        if let state, p.height > 90 {
            text(state, at: NSRect(x: p.minX + 8, y: iconRect.maxY + 6, width: p.width - 16, height: 15), size: 11, weight: .medium,
                 alpha: 0.6, align: .center)
        }
        // Map in the bottom-right corner, when there's room.
        guard p.height > 130, p.width > 160, item.displaySize.width > 0, let r = item.rect else { return }
        let box = NSRect(x: p.maxX - 10 - 56, y: p.maxY - 10 - 36, width: 56, height: 36)
        let map = AppExposeModel.miniMap(display: item.displaySize, window: r, in: box)
        let screen = NSBezierPath(roundedRect: map.screen, xRadius: 3, yRadius: 3)
        NSColor(white: 1, alpha: 0.05).setFill(); screen.fill()
        NSColor(white: 1, alpha: 0.2).setStroke(); screen.lineWidth = 1; screen.stroke()
        if map.window.width > 0 {
            NSColor(white: 1, alpha: 0.35).setFill()
            NSBezierPath(roundedRect: map.window, xRadius: 2, yRadius: 2).fill()
        }
    }

    /// Truncating paragraph styles, built once per alignment.
    private static let paragraphs: [NSTextAlignment: NSParagraphStyle] = {
        var out: [NSTextAlignment: NSParagraphStyle] = [:]
        for a in [NSTextAlignment.left, .center] {
            let p = NSMutableParagraphStyle()
            p.alignment = a
            p.lineBreakMode = .byTruncatingTail
            out[a] = p
        }
        return out
    }()

    private func text(_ s: String, at r: NSRect, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat = 1,
                      color: NSColor? = nil, align: NSTextAlignment = .left) {
        (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color ?? NSColor(white: 1, alpha: alpha),
            .paragraphStyle: Self.paragraphs[align] ?? Self.paragraphs[.left]!,
        ])
    }
}
