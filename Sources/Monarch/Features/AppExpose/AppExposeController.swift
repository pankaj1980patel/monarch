import AppKit
import MonarchCore
import MonarchKit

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
    private(set) var items: [AppExposeItem] = []
    private(set) var layout = AppExposeModel.Layout.empty
    private(set) var selected = 0
    private var clickGuard = ClickGuard()
    private var refreshWork: DispatchWorkItem?
    /// The pending refresh is a quick one (see `scheduleRefresh`).
    private var refreshIsSoon = false
    /// The latest picture of each window, by id. Kept between opens (in memory only) so App
    /// Exposé opens at once with the last pictures, then swaps in fresh ones as they arrive.
    /// A window's picture goes when the window does.
    private(set) var pictures: [CGWindowID: CGImage] = [:]
    /// Bumped on every open / close: pictures captured for an earlier open are dropped.
    private var generation = 0
    /// The running capture, cancelled when it's closed or another app's windows replace these.
    private var captureTask: Task<Void, Never>?
    /// `appExposePreviews` in config.jsonc.
    var previews = true { didSet { if !previews { dropPictures() } } }
    /// Windows whose capture came back empty this open (not asked for again until the next open).
    private var failed = Set<CGWindowID>()
    /// When each saved picture was last shown, to drop the oldest past the budget.
    private var shownAt: [CGWindowID: Double] = [:]
    /// Most memory the saved pictures may use while it's open, and while it's closed; the
    /// least recently shown go first.
    private static let openBudget = 150 * 1024 * 1024
    private static let closedBudget = 32 * 1024 * 1024
    /// What a refresh would change (ids, minimized / hidden, rounded sizes). A title alone
    /// changing only redraws, later and coalesced, so a busy terminal doesn't rebuild it.
    private struct Shape: Equatable { let id: CGWindowID; let minimized, hidden: Bool; let w, h: Int }
    private var shape: [Shape] = []
    /// What's typed: only windows whose title or place match show.
    private var field = SearchField()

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
            scheduleRefresh(soon: currentShape(windows(of: pid)) != shape)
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
        _ = field.set("")
        clickGuard.opened(at: PerformanceMonitor.now())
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
        captureTask?.cancel()
        captureTask = nil
        items = []
        generation += 1
        panel.hide()
        // Only a few recent pictures stay for the next open; the rest is memory held for nothing.
        trimPictures(to: Self.closedBudget)
    }

    /// A display was plugged in or out: the open panel is on a display that may be gone.
    func displaysChanged() { close() }

    /// The panel lost the keyboard (the key moved to another app: Spotlight, …). It can also be
    /// moving to another window of ours, so the check waits a moment.
    func keyPanelResigned() {
        guard isOpen, PerformanceMonitor.now() - clickGuard.openedAt > 0.3 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen, OverlayKeyPanel.keyLeftMonarch else { return }
            self.close()
        }
    }

    /// The gesture recognizer: fingers down / all lifted. With tap-to-click on, lifting three
    /// fingers after the swipe that opened it registers as a click.
    func gesture(active: Bool, guardSeconds: Double = 0.35) {
        clickGuard.gesture(active: active, now: PerformanceMonitor.now(), seconds: guardSeconds)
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
        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier      // one app: looked up once
        items = ids.map { item(for: $0, bundleID: bundleID, screens: screens) }
        if !field.isEmpty {
            let query = field.query
            items = items.filter { AppExposeModel.matches(query, [$0.heading, $0.detail ?? "", $0.place]) }
        }
        layout = AppExposeModel.layout(aspects: items.map { AppExposeModel.aspect($0.rect?.size) }, size: d.frame.size)
        shape = currentShape(ids)
        if retake {
            failed = []
            captureTask?.cancel()          // the pictures about to be taken replace whatever is still in flight
        }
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
            guard keep == nil, field.isEmpty else { return keep }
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
        let scale = NSScreen.screen(for: display?.id)?.backingScaleFactor ?? 2
        var sides: [CGWindowID: CGFloat] = [:]
        for (i, item) in items.enumerated() where (all || (pictures[item.id] == nil && !failed.contains(item.id))) && item.capturable && i < layout.previews.count {
            let r = layout.previews[i]
            sides[item.id] = max(r.width, r.height) * scale
        }
        guard !sides.isEmpty else { return }
        let gen = generation
        let wanted = sides
        failed.formUnion(wanted.keys)   // cleared one by one as pictures arrive
        captureTask = WindowPreviews.capture(Array(wanted.keys), longestSide: { wanted[$0] ?? 800 }, each: { [weak self] id, picture in
            guard let self, self.isOpen, self.generation == gen else { return }
            // A window that closed while its picture was on the way must not get one back.
            guard self.engine.windows[id] != nil else { return }
            // It could be captured, even if a search hid it meanwhile (kept for when it's back).
            self.failed.remove(id)
            self.pictures[id] = picture.image
            guard self.items.contains(where: { $0.id == id }) else { return }
            self.shownAt[id] = PerformanceMonitor.now()
            self.panel.picture(for: id, image: picture.image)
        }, done: { [weak self] in
            self?.trimPictures(to: Self.openBudget)
            done?()
        })
    }

    /// `soon`: windows came, went, changed state or size. Otherwise only a title changed: that
    /// waits and coalesces. One refresh at a time: a pending one takes further changes, so a
    /// steady stream (a terminal printing) can't keep postponing it; a quick request only
    /// replaces a pending slow one.
    private func scheduleRefresh(soon: Bool = true) {
        if refreshWork != nil, refreshIsSoon || !soon { return }
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshWork = nil
            guard self.isOpen else { return }
            let ids = self.windows(of: self.pid)
            guard !ids.isEmpty else { self.close(); return }
            let keep = self.items.indices.contains(self.selected) ? self.items[self.selected].id : nil
            self.load(ids, keep: keep)
        }
        refreshWork = work
        refreshIsSoon = soon
        DispatchQueue.main.asyncAfter(deadline: .now() + (soon ? 0.05 : 0.5), execute: work)
    }

    /// The app's windows as a refresh sees them, without titles.
    private func currentShape(_ ids: [CGWindowID]) -> [Shape] {
        let hidden = engine.hiddenPIDs.contains(pid)
        return ids.map { id in
            let w = engine.windows[id]
            return Shape(id: id, minimized: w?.isMinimized == true, hidden: hidden,
                         w: w.map { Int($0.frame.width / 16) } ?? -1, h: w.map { Int($0.frame.height / 16) } ?? -1)
        }
    }

    /// Drops the least recently shown pictures while they take more than `budget`
    /// (never one on screen now).
    private func trimPictures(to budget: Int) {
        func bytes(_ i: CGImage) -> Int { i.bytesPerRow * i.height }
        var total = pictures.values.reduce(0) { $0 + bytes($1) }
        guard total > budget else { return }
        let onScreen = isOpen ? Set(items.map(\.id)) : []
        for id in pictures.keys.sorted(by: { (shownAt[$0] ?? 0) < (shownAt[$1] ?? 0) }) where !onScreen.contains(id) {
            guard total > budget else { break }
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
                               count: (field.isEmpty ? "" : "\(items.count) of ") + (n == 1 ? "1 window" : "\(n) windows")
                                   + (hidden ? "  ·  app hidden" : ""),
                               multipleApps: appOrder().count > 1,
                               needsPermission: needsPermission, query: field.query, querySelected: field.selected)
    }

    private static func tooMany(_ app: String) -> String { "\(app) has too many windows for App Exposé" }

    /// Every window of `ids` gets a card big enough to see on `d`.
    private func fits(_ ids: [CGWindowID], on d: Display, screens: [Display]) -> Bool {
        let aspects = ids.map { AppExposeModel.aspect(spot(of: $0, screens: screens).rect?.size) }
        return AppExposeModel.layout(aspects: aspects, size: d.frame.size).tiles.count == ids.count
    }

    /// The window's home display, and where it sits on it (relative to the display's frame).
    private func spot(of id: CGWindowID, screens: [Display]) -> (home: Display?, rect: CGRect?) {
        let w = engine.windows[id]
        let state = workspaces.state
        let parked = state.parked(id)
        let origin = w?.isMinimized == true ? state.minimizedOrigin(id) : nil
        let home = WindowHome.display(origin: origin, parked: parked, frame: w?.frame, in: screens)
        guard let d = home else { return (nil, nil) }
        if let p = parked, !p.isAsleep {
            return (d, CGRect(x: p.x + d.visibleFrame.minX - d.frame.minX, y: p.y + d.visibleFrame.minY - d.frame.minY,
                              width: p.w, height: p.h))
        }
        return (d, w.map { $0.frame.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY) })
    }

    private func item(for id: CGWindowID, bundleID: String?, screens: [Display]) -> AppExposeItem {
        let w = engine.windows[id]
        let state = workspaces.state
        let parked = state.parked(id)
        let (home, rect) = spot(of: id, screens: screens)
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
        let lines = WindowLabel.lines(title, bundleID: bundleID)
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

    /// Returns true if handled. Any key that isn't for the search ends a select-all of it.
    func key(_ e: NSEvent) -> Bool {
        let code = Int(e.keyCode)
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        // ⌘A ⌘W ⌘M ⌘S are without ⇧ only (⇧ is left out of `mods`: it types capitals).
        let plainCommand = mods == [.command] && !e.modifierFlags.contains(.shift)
        if plainCommand, code == KeyCodes.a {                                               // ⌘A: select the search
            applySearch(field.handle(.selectAll))
            return true
        }
        let handled = handleKey(e, code: code, mods: mods, plainCommand: plainCommand)
        if isOpen, field.endSelection() == .selection { panel.header(header()) }            // just unselect
        return handled
    }

    private func handleKey(_ e: NSEvent, code: Int, mods: NSEvent.ModifierFlags, plainCommand: Bool) -> Bool {
        if code == KeyCodes.escape { field.isEmpty ? close() : search(""); return true }   // ⎋: clear search, then close
        if plainCommand, [KeyCodes.w, KeyCodes.m].contains(code) {
            guard items.indices.contains(selected) else { NSSound.beep(); return true }
            let id = items[selected].id
            if code == KeyCodes.w { WindowActions.close(id, engine: engine) } else { WindowActions.minimize(id, engine: engine) }
            return true
        }
        if code == KeyCodes.delete, mods.isEmpty || mods == [.command] || mods == [.option] {
            applySearch(field.handle(.backspace(command: mods == [.command], option: mods == [.option])))   // ⌫, ⌥⌫ word, ⌘⌫ all
            return true
        }
        if plainCommand, code == KeyCodes.s, needsPermission {                              // ⌘S: Screen Recording settings
            close()
            // Asks macOS first (that's what puts Monarch in the list), then shows the page.
            WindowPreviews.requestOnce()
            WindowPreviews.openSettings()
            return true
        }
        guard mods.isEmpty else { return false }
        switch code {
        case KeyCodes.left: select(AppExposeModel.move(selected, dx: -1, dy: 0, in: layout))
        case KeyCodes.right: select(AppExposeModel.move(selected, dx: 1, dy: 0, in: layout))
        case KeyCodes.up: select(AppExposeModel.move(selected, dx: 0, dy: -1, in: layout))
        case KeyCodes.down: select(AppExposeModel.move(selected, dx: 0, dy: 1, in: layout))
        case KeyCodes.returnKey, KeyCodes.keypadEnter: pick(selected)
        case KeyCodes.space where field.isEmpty: pick(selected)                              // Space (a space while searching)
        case KeyCodes.tab: switchApp(step: e.modifierFlags.contains(.shift) ? -1 : 1)        // ⇥ / ⇧⇥
        default:
            // 1–9: the card with that number.
            if let n = KeyCodes.workspace(forKeyCode: code), n >= 1, n <= 9,
               !AppExposeModel.digitTypes(query: field.query, shift: false) {     // ⇧ has no meaning of its own here: ⇧3 types #
                if n - 1 < items.count { pick(n - 1) } else { NSSound.beep() }
                return true
            }
            // 0 has no card: nothing to pick, and not the start of a search.
            if KeyCodes.workspace(forKeyCode: code) == 10, field.isEmpty { NSSound.beep(); return true }
            // Anything else typed searches the windows' titles and places.
            guard let typed = e.characters, !typed.isEmpty,
                  typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
            else { return false }
            applySearch(field.handle(.type(typed)))
        }
        return true
    }

    private var needsPermission: Bool { previews && !WindowPreviews.allowed }

    private func applySearch(_ change: SearchField.Change) {
        switch change {
        case .none: break
        case .selection: panel.header(header())
        case .text: queryChanged()
        }
    }

    private func search(_ q: String) {
        if field.set(q) { queryChanged() }
    }

    /// Shows only the windows matching the search, keeping the selected one if it still matches.
    private func queryChanged() {
        let keep = items.indices.contains(selected) ? items[selected].id : nil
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
        _ = field.set("")
        load(ids, keep: nil, retake: true)   // its saved pictures may be from an earlier open (also cancels the old app's capture)
        Motion.announce("\(appName(next)), \(ids.count) window\(ids.count == 1 ? "" : "s")")
    }

    // MARK: Mouse

    func hover(_ i: Int?) { if let i { select(i) } }

    func click(_ i: Int?, right: Bool) {
        if clickGuard.isGuarded(now: PerformanceMonitor.now()) { return }
        guard !right, let i else { close(); return }
        pick(i)
    }

    /// Goes to the window: its workspace shown (or it un-minimized, its app shown) and it focused.
    private func pick(_ i: Int) {
        guard items.indices.contains(i) else { return }
        let id = items[i].id
        close()
        workspaces.bringBack(id)
    }
}
