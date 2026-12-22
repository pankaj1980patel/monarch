import AppKit
import MonarchCore
import MonarchKit

/// The custom Mission Control: every display shows its own workspaces as cards listing their
/// windows, plus a "+" card for the next empty workspace.
///
/// - Click a window: go to its workspace and focus it. Click a card: switch to it.
///   Click empty space or right-click: close. Drag a window onto a card (any display): move it.
/// - ⇧ + digit (or Space + digit) sends the selected window to that workspace, shown or not.
/// - ← → ↑ ↓ select; ⇧ ← / → moves the selected window one card; hold Space + arrows carries
///   it (release Space to drop); ↩ goes; Space on a card switches; 1–9 switch; Esc closes
///   (drops a carried window first).
/// - × on a row or panel tile closes that window; ⌘W / ⌘M / ⌘Q close, minimize or quit the
///   app of the selected window. The overview stays open.
/// - Windows on no card (minimized, app hidden, another Space, off screen) are in a panel along
///   the bottom of the mouse's display; ↓ from the bottom row selects into it.
///
/// Input is native: the panels take the keyboard without activating Monarch (non-activating,
/// key-capable panels) and clicks land on the panels themselves, so nothing underneath is
/// clicked and no event tap is needed. Metadata only: no screenshots, no Screen Recording.
///
/// Scroll, selection and strip paging live in `OverviewState` (MonarchCore); this class reads
/// the window server, owns the panels and turns keys and mouse into state changes.
@MainActor
final class OverviewController {
    private let engine: WindowEngine
    private let displays: DisplayManager
    private let workspaces: WorkspaceManager
    private let perf: PerformanceMonitor

    private struct Screen {
        let display: Display
        let layout: OverviewModel.Layout
        let panel: OverviewPanel
    }
    /// What `rebuild` read from the window server, before the search filters it, so typing
    /// re-filters this instead of asking the window server again.
    private struct Snapshot {
        let displays: [Display]
        let cards: [[OverviewModel.Card]]
        let others: [(id: CGWindowID, reason: String)]
        let othersScreen: Int
        let othersSize: CGSize
    }
    private enum SelectionPolicy { case initial, keep, search }

    private var screens: [Screen] = []
    private var state = OverviewState()
    private var snapshot: Snapshot?
    /// What each screen's cards draw, built when the cards change (rebuild, scroll); a selection
    /// change reuses it.
    private var cardCache: [[OverviewContent.CardContent]] = []
    private var wheelRemainder: CGFloat = 0
    /// What's typed: only windows whose app, title or workspace match stay on the cards and
    /// in the bottom panel. Cleared when the overview closes.
    private var field = SearchField()
    private var panels: [UInt32: OverviewPanel] = [:]     // reused per display id
    private(set) var isOpen = false

    private var grabbed: CGWindowID?
    private var dropTarget: (screen: Int, card: Int)?
    private var keepWindow: CGWindowID?
    /// Windows on no card, with why (see `otherWindows`), and the display whose strip shows them.
    private var others: [(id: CGWindowID, reason: String)] = []
    private var othersScreen = 0
    private var othersSize = CGSize.zero   // size of the display it's on
    private var clickGuard = ClickGuard()
    private var refreshWork: DispatchWorkItem?
    /// Bundle ids by process (a row's label needs one), looked up once per app while open.
    private var bundleIDs: [pid_t: String] = [:]
    /// Bumped whenever the cards themselves change (rebuild); selection-only updates keep it,
    /// so panels redraw just the selection instead of the whole screen.
    private var contentVersion = 0
    /// A three-finger swipe is driving the overview (nil otherwise). `opening`: it started closed.
    private var interaction: (opening: Bool, progress: Double)?
    var isInteracting: Bool { interaction != nil }

    init(engine: WindowEngine, displays: DisplayManager, workspaces: WorkspaceManager,
         perf: PerformanceMonitor) {
        self.engine = engine
        self.displays = displays
        self.workspaces = workspaces
        self.perf = perf
        // Window frames settle a moment after moves: refresh (coalesced) while open.
        // Open: every change shows. Closed: nothing is prepared; the cards are built when it opens.
        engine.onUpdate { [unowned self] _ in if isOpen { stateChanged() } }
        engine.onRemove { [unowned self] _ in stateChanged() }
    }

    // MARK: Open / close

    func toggle(eventTime: Double) { isOpen ? close() : open(eventTime: eventTime) }

    func open(eventTime: Double) {
        if interaction != nil { endInteractive(open: true, velocity: 0); return }
        guard !isOpen else { return }
        startSession()
        rebuild(initialSelection: true)
        Motion.announce("Overview")
        DispatchQueue.main.async { [weak self] in self?.engine.pruneDeadWindows() }   // ghosts gone next refresh
        // Timed when Core Animation has committed the first frame, not right after orderFront.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [perf] in perf.record("14 overview: open → first frame", since: eventTime) }
        for s in screens { s.panel.show(animated: true) }
        CATransaction.commit()
        keyPanelOnMouseDisplay()
    }

    func close() {
        if interaction != nil { endInteractive(open: false, velocity: 0); return }
        guard isOpen else { return }
        endSession()
        for s in screens { s.panel.hide() }
    }

    /// A new overview starts: nothing is left over from the last one (selection kept for a
    /// moved window, search, scroll, a carried window, the strip's page).
    private func startSession() {
        resetSession()
        isOpen = true
        clickGuard.opened(at: PerformanceMonitor.now())
    }

    private func endSession() {
        isOpen = false
        resetSession()
        snapshot = nil
        cardCache = []
    }

    /// Everything a session builds up, for open, close and both ends of a swipe.
    private func resetSession() {
        grabbed = nil
        dropTarget = nil
        keepWindow = nil
        down = nil
        _ = field.set("")
        state.stripSel = nil
        state.stripPage = 0
        state.resetScroll()
        wheelRemainder = 0
        bundleIDs = [:]
        refreshWork?.cancel()
        refreshWork = nil
    }

    /// Keyboard goes to the panel on the mouse's display.
    private func keyPanelOnMouseDisplay() {
        let mouse = AutoFocusManager.cursor()
        (screens.first { $0.display.frame.contains(mouse) } ?? screens.first)?.panel.makeKey()
    }

    /// One of the panels lost the keyboard (the key moved to another app: Spotlight, a click
    /// elsewhere, …): the overview isn't the thing being used any more. It can also be moving
    /// to another of our panels (the other display's, a sheet), so the check waits a moment.
    func keyPanelResigned() {
        guard isOpen, interaction == nil, PerformanceMonitor.now() - clickGuard.openedAt > 0.3 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen, self.interaction == nil, OverlayKeyPanel.keyLeftMonarch else { return }
            self.close()
        }
    }

    // MARK: Interactive (three-finger swipe)

    /// A swipe starts driving the overview: opening if it's closed, closing if it's open.
    /// Returns whether it is opening.
    @discardableResult
    func beginInteractive() -> Bool {
        if let i = interaction { return i.opening }
        let opening = !isOpen
        if opening {
            startSession()
            rebuild(initialSelection: true)
            for s in screens { s.panel.prepareInteractive(visibility: 0) }
        } else {
            for s in screens { s.panel.prepareInteractive(visibility: 1) }
        }
        interaction = (opening, opening ? 0 : 1)
        return opening
    }

    /// `visibility` 0 (closed) … 1 (open), straight from the fingers (display link, main thread).
    func setInteractive(visibility v: Double) {
        guard interaction != nil else { return }
        let c = min(max(v, 0), 1)
        interaction?.progress = c
        for s in screens { s.panel.setVisibility(c) }
    }

    /// The fingers lifted: finish to open or closed with a spring that starts at the fingers' speed.
    /// `velocity` is in visibility per second (toward open positive).
    func endInteractive(open target: Bool, velocity: Double) {
        guard let i = interaction else { return }
        interaction = nil
        for s in screens { s.panel.finish(visible: target, from: i.progress, velocity: velocity) }
        if target {
            keyPanelOnMouseDisplay()
            if i.opening { clickGuard.opened(at: PerformanceMonitor.now()) }
        } else {
            endSession()
        }
    }

    /// Workspace state changed (a move finished, a window closed, a display changed).
    func refreshIfOpen() { stateChanged() }

    /// A display was plugged in or out: an open overview would act on displays that are gone.
    func displaysChanged() {
        if isOpen { close() }
        // Panels of displays that are gone, also while closed (each holds a window).
        let ids = Set(displays.displays.map(\.id))
        for (id, p) in panels where !ids.contains(id) { p.hide(); panels.removeValue(forKey: id) }
        refreshIfOpen()
    }

    /// Windows or workspaces changed. Open: refresh soon. Closed: nothing, because the cards'
    /// bitmaps would be held for the whole time the overview is closed; `open` and
    /// `beginInteractive` build them.
    private func stateChanged() {
        if isOpen { scheduleRefresh() }
    }

    /// Shortly after launch: build the panels, and have WindowServer create
    /// the windows and blur (the cards are dropped again once that frame is up), so the first open costs what every open costs.
    func prewarm() {
        guard !isOpen, workspaces.isActive else { return }
        didPrewarm = true
        rebuild(initialSelection: true)
        for s in screens { s.panel.prewarm() }
        snapshot = nil
        cardCache = []
    }
    /// After the launch prewarm, panels created for new displays are prewarmed too.
    private var didPrewarm = false

    /// The gesture recognizer: fingers down / all lifted. With tap-to-click on, lifting
    /// three fingers after the swipe that opened the overview registers as a click.
    func gesture(active: Bool, guardSeconds: Double = 0.35) {
        clickGuard.gesture(active: active, now: PerformanceMonitor.now(), seconds: guardSeconds)
    }

    /// Refreshes soon. One refresh at a time: while it's pending further changes join it, so a
    /// steady stream of window updates can't keep postponing it.
    private func scheduleRefresh() {
        guard refreshWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshWork = nil
            guard self.isOpen else { return }
            self.rebuild(initialSelection: false)
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    // MARK: Model

    /// Reads the window server, then filters, lays out and loads every panel.
    private func rebuild(initialSelection: Bool) {
        takeSnapshot()
        applyFilter(initialSelection ? .initial : .keep)
    }

    private func takeSnapshot() {
        let wsState = workspaces.state
        let list = displays.displays.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        let onScreen = WindowList.onScreen()
        let live = WorkspaceManager.Live(onScreen)   // one window-list fetch for all displays
        // A display showing a full-screen Space: its desktop's windows aren't "on screen" then,
        // but they're still that workspace's (full-screen windows go on their own workspace's card).
        lazy var everySpace = WorkspaceManager.Live(WindowList.everySpace())
        let cards = list.map { d -> [OverviewModel.Card] in
            // Minimized windows are in the bottom panel (with the workspace they're from), not on cards.
            let parked = wsState.hidden.compactMap { id, e -> (id: UInt32, ws: Int, z: Int)? in
                guard e.scr == d.uuid, let w = engine.windows[id], !w.isMinimized else { return nil }
                return (id, e.ws, e.z)
            }
            let full = (wsState.fullScreen ?? [:]).compactMap { k, e -> (id: UInt32, ws: Int)? in
                guard e.scr == d.uuid, let id = UInt32(k), engine.windows[id]?.isFullScreen == true else { return nil }
                return (id, e.ws)
            }
            let here = engine.fullScreenShowing(on: d, onScreen: onScreen) != nil ? everySpace : live
            return OverviewModel.cards(active: wsState.activeWorkspace(d.uuid),
                                       visible: workspaces.shownWindows(on: d, live: here), parked: parked, fullScreen: full)
        }
        // Every other window goes in the strip along the bottom of the mouse's display, so no
        // window is missing from the overview.
        // (From every card's windows, before the search, so a window that doesn't match isn't
        // moved to the strip instead.)
        let onCards = Set(cards.joined().flatMap(\.windows))
        let mouse = AutoFocusManager.cursor()
        let scr = list.firstIndex { $0.frame.contains(mouse) } ?? 0
        snapshot = Snapshot(displays: list, cards: cards,
                            others: otherWindows(excluding: onCards, live: live, connected: Set(list.map(\.uuid))),
                            othersScreen: scr, othersSize: list.indices.contains(scr) ? list[scr].frame.size : .zero)
    }

    /// Applies the search to the last snapshot, lays out the displays, picks the selection and
    /// loads every panel once.
    private func applyFilter(_ policy: SelectionPolicy) {
        guard let snap = snapshot else { return }
        let list = snap.displays
        othersScreen = snap.othersScreen
        othersSize = snap.othersSize
        let allCards = field.isEmpty ? snap.cards : snap.cards.map { cards in
            cards.map { card in card.keeping { self.matches($0, workspace: card.workspace) } }
        }
        others = field.isEmpty ? snap.others : snap.others.filter { matches($0.id, workspace: nil, extra: $0.reason) }
        state.stripSel = OverviewState.clampStrip(state.stripSel, count: others.count)

        var built: [Screen] = []
        var model: [OverviewState.Screen] = []
        for (di, d) in list.enumerated() {
            let cards = allCards[di]
            var size = d.frame.size
            if di == othersScreen, let l = othersLayout() { size.height -= l.reserve }
            let layout = OverviewModel.layout(cardCount: cards.count, size: size)
            let isNew = panels[d.id] == nil
            let panel = panels[d.id] ?? OverviewPanel(controller: self)
            panels[d.id] = panel
            // A display plugged in later gets the same head start as the ones at launch.
            if isNew, !isOpen, didPrewarm { DispatchQueue.main.async { [weak panel] in panel?.prewarm() } }
            built.append(Screen(display: d, layout: layout, panel: panel))
            model.append(.init(uuid: d.uuid, cards: cards, layout: layout))
        }
        // Panels of displays that went away.
        let ids = Set(list.map(\.id))
        for (id, p) in panels where !ids.contains(id) { p.hide(); panels.removeValue(forKey: id) }
        screens = built
        state.load(model)
        contentVersion &+= 1

        if let keep = keepWindow, let sel = state.find(keep) { state.selection = sel; keepWindow = nil }
        else if policy == .initial || !state.isValid(state.selection) { state.selection = defaultSelection() }
        if policy == .search { selectFirstMatch() }

        cardCache = screens.indices.map(buildCards)
        for (i, s) in screens.enumerated() { s.panel.load(display: s.display, content: content(for: i)) }
    }

    /// After typing: the first window on a card (the mouse's display first), else the first in
    /// the bottom panel.
    private func selectFirstMatch() {
        let mouse = AutoFocusManager.cursor()
        if let first = state.firstMatch(preferring: screens.firstIndex { $0.display.frame.contains(mouse) }) {
            state.selection = first
        } else if !others.isEmpty {
            _ = state.selectStrip(0, count: others.count, perPage: stripPerPage())
        } else if !state.isValid(state.selection) {
            state.selection = defaultSelection()
        }
    }

    /// Every tracked window that no card shows: minimized, its app hidden, on another Space or
    /// in full screen, off every screen, or parked on a display that isn't connected. By app,
    /// then title.
    private func otherWindows(excluding onCards: Set<CGWindowID>, live: WorkspaceManager.Live,
                              connected: Set<String>) -> [(id: CGWindowID, reason: String)] {
        let own = ProcessInfo.processInfo.processIdentifier
        let wsState = workspaces.state
        let name = { (w: ManagedWindow) in self.engine.apps[w.pid]?.name ?? "" }
        return engine.windows.values
            .filter { $0.pid != own && !onCards.contains($0.id) }
            .sorted { (name($0).lowercased(), $0.title, $0.id) < (name($1).lowercased(), $1.title, $1.id) }
            .map { w in
                let reason: String
                if w.isMinimized { reason = workspaces.minimizedLabel(w.id).map { "minimized · from " + $0 } ?? "minimized" }
                else if engine.hiddenPIDs.contains(w.pid) { reason = "app hidden" }
                else if let e = wsState.parked(w.id), !connected.contains(e.scr) { reason = "display disconnected" }
                else if live.frames[w.id] == nil { reason = "another Space or full screen" }
                else { reason = "off screen" }
                return (w.id, reason)
            }
    }

    /// What screen `i`'s cards draw (rows, icons, labels): rebuilt when the cards change or
    /// scroll, not on every selection move.
    private func buildCards(_ i: Int) -> [OverviewContent.CardContent] {
        let s = screens[i], m = state.screens[i]
        return m.cards.enumerated().map { ci, card in
            .init(frame: s.layout.cardFrames[ci], card: card, rows: state.visibleWindows(i, ci).map(row),
                  more: card.windows.count - m.shownRows[ci], above: state.offset(i, ci), isDropTarget: false,
                  label: card.isPlus ? "" : workspaces.names[card.workspace] ?? "")
        }
    }

    private func content(for i: Int) -> OverviewContent {
        let s = screens[i], m = state.screens[i]
        var cards = cardCache[i]
        if let t = dropTarget, t.screen == i, cards.indices.contains(t.card) { cards[t.card].isDropTarget = true }
        var sel: OverviewContent.SelectionMark?
        if state.stripSel == nil, state.selection.screen == i, state.selection.card < m.cards.count {
            let carrying = grabbed != nil && state.selection.row > 0
            sel = .init(card: state.selection.card, row: state.selection.row, carrying: carrying)
        }
        var content = OverviewContent(name: s.display.name, query: field.query, querySelected: field.selected, cards: cards,
                                      layout: s.layout, selection: sel, version: contentVersion)
        if i == othersScreen, let l = othersLayout() {
            content.othersLayout = l
            content.othersTotal = others.count
            if let k = state.stripSel.map({ $0 - l.first }), k >= 0, k < l.tiles.count { content.othersSelected = k }
            content.others = others[l.first..<(l.first + l.tiles.count)].map { o in
                .init(row: row(o.id), reason: o.reason)
            }
        }
        return content
    }

    /// The strip's layout on its display, for the current page (nil when it has no windows).
    private func othersLayout() -> OverviewModel.OthersLayout? {
        OverviewModel.othersLayout(count: others.count, size: othersSize, page: state.stripPage)
    }

    /// Windows on one page of the strip (the first page's tile count).
    private func stripPerPage() -> Int {
        OverviewModel.othersLayout(count: others.count, size: othersSize)?.tiles.count ?? 0
    }

    private enum StripHit { case window(CGWindowID), nextPage, nothing }

    /// What's under `p` in the bottom strip; nil when `p` is outside it.
    private func stripHit(_ p: CGPoint) -> StripHit? {
        guard othersScreen < screens.count, let l = othersLayout() else { return nil }
        let d = screens[othersScreen].display.frame
        let local = CGPoint(x: p.x - d.minX, y: p.y - d.minY)
        guard l.strip.contains(local) else { return nil }
        if let i = l.tiles.firstIndex(where: { $0.contains(local) }) { return .window(others[l.first + i].id) }
        if l.more?.contains(local) == true { return .nextPage }
        return .nothing
    }

    /// A window's row: bold label (its app, or for VS Code its folder; see `WindowLabel`), the
    /// rest of its title, and its app's icon.
    private func row(_ id: CGWindowID) -> OverviewContent.Row {
        let w = engine.windows[id]
        let name = w.flatMap { engine.apps[$0.pid]?.name } ?? "?"          // stored when the app was tracked
        let l = WindowLabel.label(appName: name, bundleID: w.flatMap { bundleID($0.pid) }, title: w?.title ?? "")
        return .init(id: id, appName: l.bold, title: l.rest, icon: icon(w?.pid))
    }

    private func bundleID(_ pid: pid_t) -> String? {
        if let b = bundleIDs[pid] { return b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        if let b { bundleIDs[pid] = b }
        return b
    }

    /// Shared cache of small bitmaps at the row icon size (dropped when the app quits).
    private func icon(_ pid: pid_t?) -> NSImage? { pid.flatMap { AppIcons.icon($0, points: 28) } }

    /// The focused window if it's on the mouse's display, else that display's active card.
    private func defaultSelection() -> OverviewModel.Selection {
        let mouse = AutoFocusManager.cursor()
        let si = screens.firstIndex { $0.display.frame.contains(mouse) } ?? 0
        guard si < screens.count else { return .init(screen: 0, card: 0, row: 0) }
        if let f = engine.focusedID, let sel = state.find(f), sel.screen == si { return sel }
        let ci = state.screens[si].cards.firstIndex { $0.isActive } ?? 0
        return .init(screen: si, card: ci, row: 0)
    }

    // MARK: Scrolling a card's list

    /// Scrolls card `ci` of screen `si` (see `OverviewState.scrollCard`) and redraws it.
    @discardableResult
    private func scrollCard(_ si: Int, _ ci: Int, by rows: Int, keepWindow: Bool = true) -> Bool {
        guard state.scrollCard(si, ci, by: rows, keepWindow: keepWindow) else { return false }
        cardCache[si] = buildCards(si)
        redrawSelection()
        return true
    }

    /// The wheel or a two-finger scroll over a card scrolls its list (one row per row height).
    func scrollWheel(_ e: NSEvent, at p: CGPoint) {
        guard isOpen, interaction == nil, let hit = hitTest(p), let ci = hit.card else { return }
        if e.phase == .began || e.momentumPhase == .began { wheelRemainder = 0 }
        let step = e.hasPreciseScrollingDeltas ? screens[hit.screen].layout.rowHeight : 1
        wheelRemainder += -e.scrollingDeltaY / step
        let rows = Int(wheelRemainder.rounded(.towardZero))
        guard rows != 0 else { return }
        wheelRemainder -= CGFloat(rows)
        if !scrollCard(hit.screen, ci, by: rows) { wheelRemainder = 0 }
    }

    /// Selection and drop-target changes: the panels get the cached cards with new marks.
    private func redrawSelection() {
        // After a session ends (a swipe-close still fading out) the cards are gone: a late
        // click or drag has nothing to redraw.
        guard cardCache.count == screens.count else { return }
        for (i, s) in screens.enumerated() { s.panel.update(content: content(for: i)) }
    }

    // MARK: Keyboard

    /// Returns true if handled. Any key that isn't for the search ends a select-all of it.
    func key(_ e: NSEvent, down: Bool) -> Bool {
        guard down else { return handleKey(e, down: false) }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods == [.command], Int(e.keyCode) == KeyCodes.a {                                 // ⌘A: select the search
            applySearch(field.handle(.selectAll))
            return true
        }
        let handled = handleKey(e, down: true)
        if isOpen, field.endSelection() == .selection { redrawSelection() }                  // just unselect
        return handled
    }

    private func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        let code = Int(e.keyCode)
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if !down {
            if code == KeyCodes.space, grabbed != nil { grabbed = nil; redrawSelection(); return true }   // Space up: drop
            return false
        }
        if code == KeyCodes.escape {
            if grabbed != nil { grabbed = nil; redrawSelection() }
            else if !field.isEmpty { search("") }                                            // clear the search first
            else { close() }
            return true
        }
        if code == KeyCodes.delete, mods.isEmpty || mods == [.command] || mods == [.option] {
            applySearch(field.handle(.backspace(command: mods == [.command], option: mods == [.option])))   // ⌫, ⌥⌫ word, ⌘⌫ all
            return true
        }
        if mods == [.command], !e.modifierFlags.contains(.shift), [KeyCodes.w, KeyCodes.m, KeyCodes.q].contains(code) {
            guard let id = keyboardWindow() else { NSSound.beep(); return true }
            switch code {
            case KeyCodes.w: WindowActions.close(id, engine: engine)
            case KeyCodes.m: WindowActions.minimize(id, engine: engine)
            default: WindowActions.quitApp(of: id, engine: engine)
            }
            return true
        }
        guard mods.isEmpty else { return false }
        if searchKey(e) { return true }
        if state.stripSel != nil { stripKey(e); return true }
        let shift = e.modifierFlags.contains(.shift)
        let held = grabbed != nil
        switch code {
        case KeyCodes.left: held || shift ? shiftWindow(dx: -1, dy: 0) : moveSelection(dx: -1, dy: 0)
        case KeyCodes.right: held || shift ? shiftWindow(dx: 1, dy: 0) : moveSelection(dx: 1, dy: 0)
        case KeyCodes.up:
            if held { shiftWindow(dx: 0, dy: -1); break }
            // On a card's top row with windows above it: scroll them into sight.
            let sel = state.selection
            if state.isValid(sel), sel.row == 1, scrollCard(sel.screen, sel.card, by: -1, keepWindow: false) { break }
            moveSelection(dx: 0, dy: -1)
        case KeyCodes.down:
            if held { shiftWindow(dx: 0, dy: 1); break }
            // On a card's last row with windows below it: scroll them into sight.
            let sel = state.selection
            if state.isValid(sel), sel.row > 0, sel.row == state.screens[sel.screen].shownRows[sel.card],
               scrollCard(sel.screen, sel.card, by: 1, keepWindow: false) { break }
            moveSelection(dx: 0, dy: 1)
            // Already on the bottom row: ↓ goes into the bottom panel, at its current page.
            if state.selection == sel, let l = othersLayout() { selectStrip(l.first) }
        case KeyCodes.space:                                                                  // Space: hold to carry
            if e.isARepeat || held { return true }
            if let id = state.selectedWindow() { grabbed = id; redrawSelection() }
            else if state.isValid(state.selection) { goCard(state.selection.screen, state.selection.card) }
        case KeyCodes.returnKey, KeyCodes.keypadEnter:
            if let id = state.selectedWindow() { goWindow(id) }
            else if state.isValid(state.selection) { goCard(state.selection.screen, state.selection.card) }
        default:
            // 1–9, and 0 for workspace 10: show it; ⇧ / Space + digit sends the selected window there.
            guard let action = OverviewModel.digitAction(keyCode: code, shift: shift, carrying: held,
                                                         windowSelected: state.selectedWindow() != nil) else { return false }
            switch action {
            case let .send(n):
                sendSelected(to: n)
            case let .show(n):
                // The display whose panel has the keyboard (the mouse may be on another one by now).
                let mouse = AutoFocusManager.cursor()
                let keyed = screens.first { $0.panel.owns(e.window) }?.display
                if let d = keyed ?? displays.displays.first(where: { $0.frame.contains(mouse) }) {
                    close()
                    workspaces.switchTo(n, on: d, eventTime: PerformanceMonitor.now(), via: "overview, key \(n)")
                }
            }
            return true
        }
        return true
    }

    /// Typing searches: letters and symbols add to the search, ⌫ removes one, and while
    /// searching Space types a space. Digits keep switching / sending. True if it was search.
    private func searchKey(_ e: NSEvent) -> Bool {
        let code = Int(e.keyCode)
        if code == KeyCodes.space {
            guard !field.isEmpty, grabbed == nil else { return false }
            if !e.isARepeat { applySearch(field.handle(.type(" "))) }
            return true
        }
        guard grabbed == nil,
              KeyCodes.workspace(forKeyCode: code) == nil
                || AppExposeModel.digitTypes(query: field.query, shift: e.modifierFlags.contains(.shift)),
              let typed = e.characters, !typed.isEmpty,
              typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 && $0 != " " })
        else { return false }
        applySearch(field.handle(.type(typed)))
        return true
    }

    private func applySearch(_ change: SearchField.Change) {
        switch change {
        case .none: break
        case .selection: redrawSelection()
        case .text: queryChanged()
        }
    }

    private func search(_ q: String) {
        if field.set(q) { queryChanged() }
    }

    /// Shows only the matching windows and selects the first one (on a card, else in the panel).
    /// Filters the last snapshot: no window server call, and the panels load once.
    private func queryChanged() {
        state.stripSel = nil
        state.stripPage = 0
        state.resetScroll()
        applyFilter(.search)
    }

    /// Whether window `id` matches the search: its app, title, its workspace's number and name,
    /// and `extra` (why it's in the bottom panel).
    private func matches(_ id: CGWindowID, workspace n: Int?, extra: String = "") -> Bool {
        guard let w = engine.windows[id] else { return false }
        var fields = [engine.apps[w.pid]?.name ?? "", w.title, extra]
        if let n { fields += ["workspace \(n)", workspaces.names[n] ?? ""] }
        return AppExposeModel.matches(field.query, fields)
    }

    /// The window the keyboard selection is on: a row of a card, or a tile of the bottom panel.
    private func keyboardWindow() -> CGWindowID? {
        if let i = state.stripSel { return others.indices.contains(i) ? others[i].id : nil }
        return state.selectedWindow()
    }

    /// The × under `p` (a card row's or a panel tile's): the window it closes.
    private func closeHit(_ p: CGPoint) -> CGWindowID? {
        for (si, s) in screens.enumerated() where s.display.frame.contains(p) {
            let local = CGPoint(x: p.x - s.display.frame.minX, y: p.y - s.display.frame.minY)
            for (ci, f) in s.layout.cardFrames.enumerated() where f.contains(local) {
                let rows = state.visibleWindows(si, ci)
                for r in rows.indices where OverviewModel.closeButton(row: r, card: f, layout: s.layout).contains(local) {
                    return rows[r]
                }
            }
            if si == othersScreen, let l = othersLayout() {
                for (i, t) in l.tiles.enumerated() where OverviewModel.closeButton(tile: t).contains(local) {
                    return others[l.first + i].id
                }
            }
        }
        return nil
    }

    /// Keys while the selection is in the bottom panel: ← → move along it (turning pages),
    /// ↑ goes back to the cards, ↩ opens the window. Other keys do nothing there.
    ///
    /// Carrying works there too: hold Space, then ↑ carries the window onto the card above it
    /// (brought back first if minimized; from there the arrows carry it on as usual), and
    /// ⇧ / Space + digit sends it to that workspace. A digit alone switches, as on the cards.
    private func stripKey(_ e: NSEvent) {
        guard let i = state.stripSel, others.indices.contains(i) else { return }
        let code = Int(e.keyCode), id = others[i].id
        let held = grabbed != nil
        switch code {
        case KeyCodes.left: if !held { selectStrip(max(0, i - 1)) }
        case KeyCodes.right: if !held { selectStrip(min(others.count - 1, i + 1)) }
        case KeyCodes.up:
            if held { carryOutOfStrip(id) } else { state.stripSel = nil; redrawSelection() }
        case KeyCodes.space:                                            // Space: hold to carry
            if !e.isARepeat, !held { grabbed = id; redrawSelection() }
        case KeyCodes.returnKey, KeyCodes.keypadEnter: goOther(id)
        default:
            guard let action = OverviewModel.digitAction(keyCode: code, shift: e.modifierFlags.contains(.shift),
                                                         carrying: held, windowSelected: true),
                  othersScreen < screens.count else { return }
            let s = screens[othersScreen]
            switch action {
            case let .send(n): placeFromStrip(id, on: s.display, workspace: n)
            case let .show(n):
                close()
                workspaces.switchTo(n, on: s.display, eventTime: PerformanceMonitor.now(), via: "overview, key \(n)")
            }
        }
    }

    /// Space + ↑ on a panel tile: onto the bottom card in the tile's column (the nearest one
    /// when no card is right above it).
    private func carryOutOfStrip(_ id: CGWindowID) {
        guard othersScreen < screens.count, let l = othersLayout(), let i = state.stripSel else { return }
        let s = screens[othersScreen]
        let tile = l.tiles[max(0, min(i - l.first, l.tiles.count - 1))]
        guard let c = OverviewState.carryTarget(tile: tile, cardFrames: s.layout.cardFrames) else { return }
        placeFromStrip(id, on: s.display, workspace: state.screens[othersScreen].cards[c].workspace)
    }

    /// Moves a panel window onto workspace `n` of `display` (brought back first if it's
    /// minimized or its app hidden); the selection follows it onto its card.
    private func placeFromStrip(_ id: CGWindowID, on display: Display, workspace n: Int) {
        keepWindow = id
        state.stripSel = nil
        workspaces.placeFromPanel(id, on: display, workspace: n)
        rebuild(initialSelection: false)
    }

    /// Selects window `i` of the panel, turning to the page it's on.
    private func selectStrip(_ i: Int) {
        guard state.selectStrip(i, count: others.count, perPage: stripPerPage()) else { return }
        redrawSelection()
    }

    private func moveSelection(dx: Int, dy: Int) {
        if !state.isValid(state.selection) { state.selection = defaultSelection() }
        state.selection = state.moved(dx: dx, dy: dy)
        redrawSelection()
    }

    /// Sends the selected window to workspace `n` of the display it's listed on (any number,
    /// not only the cards shown); the overview stays open with it selected on its new card.
    private func sendSelected(to n: Int) {
        guard let id = state.selectedWindow() else { return }
        let sel = state.selection
        guard state.screens[sel.screen].cards[sel.card].workspace != n else { return }
        keepWindow = id
        workspaces.place(id, on: screens[sel.screen].display, workspace: n)
        rebuild(initialSelection: false)
    }

    /// Moves the selected window to the neighbouring card (← →, crossing displays) or the card
    /// above / below; the selection follows the window.
    private func shiftWindow(dx: Int, dy: Int) {
        guard let id = state.selectedWindow() else { return }
        let from = state.selection
        var to = from
        if dy != 0 {
            let c2 = from.card + dy * state.screens[from.screen].cols
            guard c2 >= 0, c2 < state.screens[from.screen].cards.count else { return }
            to = .init(screen: from.screen, card: c2, row: 0)
        } else {
            to = state.moved(from: .init(screen: from.screen, card: from.card, row: 0), dx: dx, dy: 0)
        }
        guard (to.screen, to.card) != (from.screen, from.card) else { return }
        keepWindow = id
        workspaces.place(id, on: screens[to.screen].display, workspace: state.screens[to.screen].cards[to.card].workspace)
        rebuild(initialSelection: false)                 // state changed synchronously; frames follow
    }

    // MARK: Mouse

    private var down: (point: CGPoint, screen: Int, card: Int?, window: CGWindowID?)?

    /// `p` is in AX (global, top-left) coordinates.
    func mouseDown(at p: CGPoint, right: Bool) {
        if clickGuard.isGuarded(now: PerformanceMonitor.now()) { down = nil; return }
        if right { close(); return }
        let hit = hitTest(p)
        down = (p, hit?.screen ?? 0, hit?.card, hit?.window)
    }

    func mouseDragged(to p: CGPoint) {
        guard let d = down, d.window != nil else { return }
        let hit = hitTest(p)
        let target = hit.flatMap { h in h.card.map { (h.screen, $0) } }
        if target?.0 != dropTarget?.screen || target?.1 != dropTarget?.card {
            dropTarget = target
            redrawSelection()
        }
    }

    func mouseUp(at p: CGPoint) {
        guard let d = down else { return }
        down = nil
        let hadDrop = dropTarget != nil
        dropTarget = nil
        let moved = abs(p.x - d.point.x) + abs(p.y - d.point.y) > 8
        // × on a row or tile: close that window; the overview stays open and refreshes when it's gone.
        if !moved, let id = closeHit(p), closeHit(d.point) == id {
            if hadDrop { redrawSelection() }
            WindowActions.close(id, engine: engine)
            return
        }
        let hit = hitTest(p)
        if let id = d.window, moved, let h = hit, let c = h.card {                        // drag & drop
            keepWindow = id
            workspaces.place(id, on: screens[h.screen].display, workspace: state.screens[h.screen].cards[c].workspace)
            rebuild(initialSelection: false)
            return
        }
        if hadDrop { redrawSelection() }
        if let s = stripHit(p) {                                                           // bottom strip
            guard !moved else { return }
            switch s {
            case .window(let id): goOther(id)
            case .nextPage: state.stripPage += 1; redrawSelection()
            case .nothing: break
            }
            return
        }
        guard let h = hit, let c = h.card else { close(); return }                       // empty space
        if let id = h.window { goWindow(id) } else { goCard(h.screen, c) }
    }

    private func hitTest(_ p: CGPoint) -> (screen: Int, card: Int?, window: CGWindowID?)? {
        for (si, s) in screens.enumerated() where s.display.frame.contains(p) {
            let local = CGPoint(x: p.x - s.display.frame.minX, y: p.y - s.display.frame.minY)
            for (ci, f) in s.layout.cardFrames.enumerated() where f.contains(local) {
                let rowY = local.y - f.minY - s.layout.rowsTop
                let rows = state.visibleWindows(si, ci)
                let r = Int(rowY / s.layout.rowHeight)
                if rowY >= 0, rows.indices.contains(r) { return (si, ci, rows[r]) }
                return (si, ci, nil)
            }
            return (si, nil, nil)
        }
        return nil
    }

    // MARK: Actions

    private func goWindow(_ id: CGWindowID) {
        close()
        workspaces.reveal(id, via: "picked in the overview")              // switches workspace if parked, then focuses only that window
    }

    /// A window from the bottom strip: shown wherever it is (un-minimized, its app unhidden, its
    /// Space switched to, or brought onto this display) and focused.
    private func goOther(_ id: CGWindowID) {
        close()
        workspaces.bringBack(id)
    }

    private func goCard(_ screen: Int, _ card: Int) {
        let s = screens[screen]
        let workspace = state.screens[screen].cards[card].workspace
        close()
        workspaces.switchTo(workspace, on: s.display, eventTime: PerformanceMonitor.now(), via: "overview card")
    }
}
