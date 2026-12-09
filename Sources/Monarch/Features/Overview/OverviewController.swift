import AppKit
import MonarchCore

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
@MainActor
final class OverviewController {
    private let engine: WindowEngine
    private let displays: DisplayManager
    private let workspaces: WorkspaceManager
    private let perf: PerformanceMonitor

    fileprivate struct Screen {
        let display: Display
        let cards: [OverviewModel.Card]
        let layout: OverviewModel.Layout
        let panel: OverviewPanel
        /// Rows actually drawn per card (fewer than windows when a "+N more" line is needed).
        let shownRows: [Int]
    }
    private var screens: [Screen] = []
    /// How far each card's window list is scrolled (wheel, or ↓ past its last row), by display
    /// and workspace, while the overview is open. 0 = from its first window.
    private var scroll: [String: Int] = [:]
    private var wheelRemainder: CGFloat = 0
    /// What's typed: only windows whose app, title or workspace match stay on the cards and
    /// in the bottom panel. Cleared when the overview closes.
    private var query = ""
    /// ⌘A selected all of it: typing replaces it, ⌫ clears it.
    private var querySelected = false
    private var panels: [UInt32: OverviewPanel] = [:]     // reused per display id
    private(set) var isOpen = false

    fileprivate var selection = OverviewModel.Selection(screen: 0, card: 0, row: 0)
    fileprivate var grabbed: CGWindowID?
    fileprivate var dropTarget: (screen: Int, card: Int)?
    private var keepWindow: CGWindowID?
    /// Windows on no card, with why (see `otherWindows`), and the display whose strip shows them.
    private var others: [(id: CGWindowID, reason: String)] = []
    private var othersScreen = 0
    private var othersPage = 0             // which page of the strip shows (it pages when full)
    private var othersSize = CGSize.zero   // size of the display it's on
    /// The keyboard selection inside the bottom panel (index into `others`); nil: on the cards.
    private var stripSel: Int?
    private var openedAt: Double = 0
    private var gestureActive = false
    private var guardUntil: Double = 0
    private var refreshWork: DispatchWorkItem?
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
        // Open: every change shows. Closed: only layout changes are worth preparing cards for;
        // title-only changes are picked up when it opens (images are cached per content).
        engine.onUpdate { [unowned self] _ in if isOpen { stateChanged() } }
        engine.onRemove { [unowned self] _ in stateChanged() }
    }

    // MARK: Open / close

    func toggle(eventTime: Double) { isOpen ? close() : open(eventTime: eventTime) }

    func open(eventTime: Double) {
        if interaction != nil { endInteractive(open: true, velocity: 0); return }
        guard !isOpen else { return }
        isOpen = true
        openedAt = PerformanceMonitor.now()
        grabbed = nil
        dropTarget = nil
        keepWindow = nil                          // a selection kept from the last open isn't this one's
        query = ""
        othersPage = 0
        stripSel = nil
        rebuild(initialSelection: true)
        Motion.announce("Overview")
        DispatchQueue.main.async { [weak self] in self?.engine.pruneDeadWindows() }   // ghosts gone next refresh
        // Timed when Core Animation has committed the first frame, not right after orderFront.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [perf] in perf.record("14 overview: open → first frame", since: eventTime) }
        for s in screens { s.panel.show(animated: true) }
        CATransaction.commit()
        // Keyboard goes to the panel on the mouse's display.
        let mouse = AutoFocusManager.cursor()
        (screens.first { $0.display.frame.contains(mouse) } ?? screens.first)?.panel.makeKey()
    }

    func close() {
        if interaction != nil { endInteractive(open: false, velocity: 0); return }
        guard isOpen else { return }
        isOpen = false
        grabbed = nil
        scroll = [:]
        wheelRemainder = 0
        query = ""
        refreshWork?.cancel()
        for s in screens { s.panel.hide() }
    }

    // MARK: Interactive (three-finger swipe)

    /// A swipe starts driving the overview: opening if it's closed, closing if it's open.
    /// Returns whether it is opening.
    @discardableResult
    func beginInteractive() -> Bool {
        if let i = interaction { return i.opening }
        let opening = !isOpen
        if opening {
            isOpen = true
            openedAt = PerformanceMonitor.now()
            grabbed = nil
            dropTarget = nil
            keepWindow = nil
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
            let mouse = AutoFocusManager.cursor()
            (screens.first { $0.display.frame.contains(mouse) } ?? screens.first)?.panel.makeKey()
            if i.opening {
                openedAt = PerformanceMonitor.now()
            }
        } else {
            isOpen = false
            grabbed = nil
            refreshWork?.cancel()
        }
    }

    /// Workspace state changed (a move finished, a window closed, a display changed).
    func refreshIfOpen() { stateChanged() }

    /// A display was plugged in or out: an open overview would act on displays that are gone.
    func displaysChanged() {
        if isOpen { close() }
        refreshIfOpen()
    }

    /// Windows or workspaces changed. Open: refresh soon. Closed: prepare the cards in the
    /// background (batched, at most once a second), so opening only swaps in images that are
    /// already rendered.
    /// While closed nothing is pre-rendered: the cards' bitmaps would be held for the whole time
    /// the overview is closed. `open` and `beginInteractive` build them.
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
    }
    /// After the launch prewarm, panels created for new displays are prewarmed too.
    private var didPrewarm = false

    /// The gesture recognizer: fingers down / all lifted. With tap-to-click on, lifting
    /// three fingers after the swipe that opened the overview registers as a click.
    func gesture(active: Bool, guardSeconds: Double = 0.35) {
        gestureActive = active
        if !active { guardUntil = PerformanceMonitor.now() + guardSeconds }
    }

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isOpen else { return }
            self.rebuild(initialSelection: false)
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    // MARK: Model

    private func rebuild(initialSelection: Bool) {
        let state = workspaces.state
        let list = displays.displays.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        let onScreen = WindowList.onScreen()
        let live = WorkspaceManager.Live(onScreen)   // one window-list fetch for all displays
        // A display showing a full-screen Space: its desktop's windows aren't "on screen" then,
        // but they're still that workspace's (full-screen windows go on their own workspace's card).
        lazy var everySpace = WorkspaceManager.Live(WindowList.everySpace())
        var built: [Screen] = []
        let unfiltered = list.map { d -> [OverviewModel.Card] in
            // Minimized windows are in the bottom panel (with the workspace they're from), not on cards.
            let parked = state.hidden.compactMap { k, e -> (id: UInt32, ws: Int, z: Int)? in
                guard e.scr == d.uuid, let id = UInt32(k), let w = engine.windows[id], !w.isMinimized else { return nil }
                return (id, e.ws, e.z)
            }
            let full = (state.fullScreen ?? [:]).compactMap { k, e -> (id: UInt32, ws: Int)? in
                guard e.scr == d.uuid, let id = UInt32(k), engine.windows[id]?.isFullScreen == true else { return nil }
                return (id, e.ws)
            }
            let here = engine.fullScreenShowing(on: d, onScreen: onScreen) != nil ? everySpace : live
            return OverviewModel.cards(active: state.activeWorkspace(d.uuid),
                                       visible: workspaces.shownWindows(on: d, live: here), parked: parked, fullScreen: full)
        }
        // Every other window goes in the strip along the bottom of the mouse's display, so no
        // window is missing from the overview.
        // (From every card's windows, before the search, so a window that doesn't match isn't
        // moved to the strip instead.)
        let onCards = Set(unfiltered.joined().flatMap(\.windows))
        let mouse = AutoFocusManager.cursor()
        othersScreen = list.firstIndex { $0.frame.contains(mouse) } ?? 0
        othersSize = list.indices.contains(othersScreen) ? list[othersScreen].frame.size : .zero
        others = otherWindows(excluding: onCards, live: live, connected: Set(list.map(\.uuid)))
        let allCards = query.isEmpty ? unfiltered : unfiltered.map { cards in
            cards.map { card in card.keeping { self.matches($0, workspace: card.workspace) } }
        }
        if !query.isEmpty { others = others.filter { matches($0.id, workspace: nil, extra: $0.reason) } }
        if let i = stripSel { stripSel = others.isEmpty ? nil : min(i, others.count - 1) }
        for (di, d) in list.enumerated() {
            let cards = allCards[di]
            var size = d.frame.size
            if di == othersScreen, let l = othersLayout() { size.height -= l.reserve }
            let layout = OverviewModel.layout(cardCount: cards.count, size: size)
            let shown = cards.map { $0.windows.count <= layout.maxRows ? $0.windows.count : max(0, layout.maxRows - 1) }
            let isNew = panels[d.id] == nil
            let panel = panels[d.id] ?? OverviewPanel(controller: self)
            panels[d.id] = panel
            // A display plugged in later gets the same head start as the ones at launch.
            if isNew, !isOpen, didPrewarm { DispatchQueue.main.async { [weak panel] in panel?.prewarm() } }
            built.append(Screen(display: d, cards: cards, layout: layout, panel: panel, shownRows: shown))
        }
        // Panels of displays that went away.
        let ids = Set(list.map(\.id))
        for (id, p) in panels where !ids.contains(id) { p.hide(); panels.removeValue(forKey: id) }
        screens = built
        contentVersion &+= 1

        if let keep = keepWindow, let sel = find(keep) { selection = sel; keepWindow = nil }
        else if initialSelection || !isValid(selection) { selection = defaultSelection() }

        for (i, s) in screens.enumerated() {
            s.panel.load(display: s.display, content: content(for: i))
        }
    }

    /// Every tracked window that no card shows: minimized, its app hidden, on another Space or
    /// in full screen, off every screen, or parked on a display that isn't connected. By app,
    /// then title.
    private func otherWindows(excluding onCards: Set<CGWindowID>, live: WorkspaceManager.Live,
                              connected: Set<String>) -> [(id: CGWindowID, reason: String)] {
        let own = ProcessInfo.processInfo.processIdentifier
        let state = workspaces.state
        let name = { (w: ManagedWindow) in self.engine.apps[w.pid]?.name ?? "" }
        return engine.windows.values
            .filter { $0.pid != own && !onCards.contains($0.id) }
            .sorted { (name($0).lowercased(), $0.title, $0.id) < (name($1).lowercased(), $1.title, $1.id) }
            .map { w in
                let reason: String
                if w.isMinimized { reason = workspaces.minimizedLabel(w.id).map { "minimized · from " + $0 } ?? "minimized" }
                else if engine.hiddenPIDs.contains(w.pid) { reason = "app hidden" }
                else if let e = state.parked(w.id), !connected.contains(e.scr) { reason = "display disconnected" }
                else if live.frames[w.id] == nil { reason = "another Space or full screen" }
                else { reason = "off screen" }
                return (w.id, reason)
            }
    }

    fileprivate func content(for i: Int) -> OverviewContent {
        let s = screens[i]
        let cards = s.cards.enumerated().map { ci, card -> OverviewContent.CardContent in
            let rows = visibleWindows(i, ci).map(row)
            return .init(frame: s.layout.cardFrames[ci], card: card, rows: rows,
                         more: card.windows.count - s.shownRows[ci], above: offset(i, ci),
                         isDropTarget: dropTarget.map { $0.screen == i && $0.card == ci } ?? false,
                         label: card.isPlus ? "" : workspaces.names[card.workspace] ?? "")
        }
        var sel: OverviewContent.SelectionMark?
        if stripSel == nil, selection.screen == i, selection.card < s.cards.count {
            let carrying = grabbed != nil && selection.row > 0
            sel = .init(card: selection.card, row: selection.row, carrying: carrying)
        }
        var content = OverviewContent(name: s.display.name, query: query, querySelected: querySelected, cards: cards, layout: s.layout, selection: sel, version: contentVersion)
        if i == othersScreen, let l = othersLayout() {
            content.othersLayout = l
            content.othersTotal = others.count
            if let k = stripSel.map({ $0 - l.first }), k >= 0, k < l.tiles.count { content.othersSelected = k }
            content.others = others[l.first..<(l.first + l.tiles.count)].map { o in
                .init(row: row(o.id), reason: o.reason)
            }
        }
        return content
    }

    /// The strip's layout on its display, for the current page (nil when it has no windows).
    private func othersLayout() -> OverviewModel.OthersLayout? {
        OverviewModel.othersLayout(count: others.count, size: othersSize, page: othersPage)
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
        let bundle = w.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        let l = WindowLabel.label(appName: name, bundleID: bundle, title: w?.title ?? "")
        return .init(id: id, appName: l.bold, title: l.rest, icon: icon(w?.pid))
    }

    /// Shared cache of small bitmaps at the row icon size (dropped when the app quits).
    private func icon(_ pid: pid_t?) -> NSImage? { pid.flatMap { AppIcons.icon($0, points: 28) } }

    private func isValid(_ s: OverviewModel.Selection) -> Bool {
        s.screen < screens.count && s.card < screens[s.screen].cards.count && s.row <= screens[s.screen].shownRows[s.card]
    }

    /// The focused window if it's on the mouse's display, else that display's active card.
    private func defaultSelection() -> OverviewModel.Selection {
        let mouse = AutoFocusManager.cursor()
        let si = screens.firstIndex { $0.display.frame.contains(mouse) } ?? 0
        guard si < screens.count else { return .init(screen: 0, card: 0, row: 0) }
        if let f = engine.focusedID, let sel = find(f), sel.screen == si { return sel }
        let ci = screens[si].cards.firstIndex { $0.isActive } ?? 0
        return .init(screen: si, card: ci, row: 0)
    }

    private func find(_ id: CGWindowID) -> OverviewModel.Selection? {
        for (si, s) in screens.enumerated() {
            for (ci, c) in s.cards.enumerated() {
                guard let at = c.windows.firstIndex(of: id) else { continue }
                // Scrolled out of sight (or past the rows that fit): scroll its card to it.
                let shown = s.shownRows[ci]
                guard shown > 0 else { continue }
                var o = offset(si, ci)
                if at < o { o = at } else if at >= o + shown { o = at - shown + 1 }
                setOffset(si, ci, o)
                return .init(screen: si, card: ci, row: at - o + 1)
            }
        }
        return nil
    }

    private func selectedWindow() -> CGWindowID? {
        guard isValid(selection), selection.row > 0 else { return nil }
        return visibleWindows(selection.screen, selection.card)[safe: selection.row - 1]
    }

    // MARK: Scrolling a card's list

    private func scrollKey(_ si: Int, _ ci: Int) -> String {
        "\(screens[si].display.uuid)#\(screens[si].cards[ci].workspace)"
    }

    /// How far card `ci` of screen `si` is scrolled, kept within its windows.
    private func offset(_ si: Int, _ ci: Int) -> Int {
        let s = screens[si]
        let most = max(0, s.cards[ci].windows.count - s.shownRows[ci])
        return min(max(scroll[scrollKey(si, ci)] ?? 0, 0), most)
    }

    private func setOffset(_ si: Int, _ ci: Int, _ o: Int) { scroll[scrollKey(si, ci)] = o }

    /// The windows card `ci` draws, top row first.
    /// Indexed from 0 (the top row), not from the scroll offset.
    private func visibleWindows(_ si: Int, _ ci: Int) -> [CGWindowID] {
        let s = screens[si], o = offset(si, ci)
        let all = s.cards[ci].windows
        return Array(all[o..<min(all.count, o + s.shownRows[ci])])
    }

    /// Scrolls card `ci` by `rows` (positive = later windows). The selection stays on its window
    /// while it's in sight. Returns whether it moved.
    @discardableResult
    /// `keepWindow`: the selection stays on the window it's on (the wheel); false, it stays on
    /// its row, so it lands on the window scrolled into sight there (↑ / ↓ at a card's edge).
    private func scrollCard(_ si: Int, _ ci: Int, by rows: Int, keepWindow: Bool = true) -> Bool {
        let before = offset(si, ci)
        setOffset(si, ci, before + rows)
        let moved = offset(si, ci) - before
        guard moved != 0 else { setOffset(si, ci, before); return false }
        if keepWindow, stripSel == nil, selection.screen == si, selection.card == ci, selection.row > 0 {
            selection.row = min(max(selection.row - moved, 1), screens[si].shownRows[ci])
        }
        redrawSelection()
        return true
    }

    /// The wheel or a two-finger scroll over a card scrolls its list (one row per row height).
    fileprivate func scrollWheel(_ e: NSEvent, at p: CGPoint) {
        guard isOpen, interaction == nil, let hit = hitTest(p), let ci = hit.card else { return }
        if e.phase == .began || e.momentumPhase == .began { wheelRemainder = 0 }
        let step = e.hasPreciseScrollingDeltas ? screens[hit.screen].layout.rowHeight : 1
        wheelRemainder += -e.scrollingDeltaY / step
        let rows = Int(wheelRemainder.rounded(.towardZero))
        guard rows != 0 else { return }
        wheelRemainder -= CGFloat(rows)
        if !scrollCard(hit.screen, ci, by: rows) { wheelRemainder = 0 }
    }

    private func redrawSelection() {
        for (i, s) in screens.enumerated() { s.panel.update(content: content(for: i)) }
    }

    // MARK: Keyboard

    /// Returns true if handled.
    /// Any key but ⌘A ends a select-all of the search.
    fileprivate func key(_ e: NSEvent, down: Bool) -> Bool {
        guard down else { return handleKey(e, down: false, selected: false) }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods == [.command], e.keyCode == 0 {                                               // ⌘A: select the search
            if !query.isEmpty, !querySelected { querySelected = true; redrawSelection() }
            return true
        }
        let wasSelected = querySelected, before = query
        querySelected = false
        let handled = handleKey(e, down: true, selected: wasSelected)
        if wasSelected, isOpen, query == before { redrawSelection() }                         // just unselect
        return handled
    }

    private func handleKey(_ e: NSEvent, down: Bool, selected allSelected: Bool) -> Bool {
        let code = Int(e.keyCode)
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if !down {
            if code == 49, grabbed != nil { grabbed = nil; redrawSelection(); return true }   // Space up: drop
            return false
        }
        if code == 53 {                                                                       // Esc
            if grabbed != nil { grabbed = nil; redrawSelection() }
            else if !query.isEmpty { search("") }                                            // clear the search first
            else { close() }
            return true
        }
        if mods.isEmpty || mods == [.command] || mods == [.option],
           let q = AppExposeModel.editSearch(query, selected: allSelected, keyCode: code, command: mods == [.command], option: mods == [.option]) {
            search(q); return true                                                                // ⌫, ⌥⌫ word, ⌘⌫ all
        }
        if mods == [.command], !e.modifierFlags.contains(.shift), [13, 46, 12].contains(code) {   // ⌘W ⌘M ⌘Q
            guard let id = keyboardWindow() else { NSSound.beep(); return true }
            switch code {
            case 13: WindowActions.close(id, engine: engine)
            case 46: WindowActions.minimize(id, engine: engine)
            default: WindowActions.quitApp(of: id, engine: engine)
            }
            return true
        }
        guard mods.isEmpty else { return false }
        if searchKey(e, selected: allSelected) { return true }
        if stripSel != nil { stripKey(e); return true }
        let shift = e.modifierFlags.contains(.shift)
        let held = grabbed != nil
        switch code {
        case 123: held || shift ? shiftWindow(dx: -1, dy: 0) : moveSelection(dx: -1, dy: 0)
        case 124: held || shift ? shiftWindow(dx: 1, dy: 0) : moveSelection(dx: 1, dy: 0)
        case 126:
            if held { shiftWindow(dx: 0, dy: -1); break }
            // On a card's top row with windows above it: scroll them into sight.
            if isValid(selection), selection.row == 1, scrollCard(selection.screen, selection.card, by: -1, keepWindow: false) { break }
            moveSelection(dx: 0, dy: -1)
        case 125:
            if held { shiftWindow(dx: 0, dy: 1); break }
            // On a card's last row with windows below it: scroll them into sight.
            if isValid(selection), selection.row > 0, selection.row == screens[selection.screen].shownRows[selection.card],
               scrollCard(selection.screen, selection.card, by: 1, keepWindow: false) { break }
            let before = selection
            moveSelection(dx: 0, dy: 1)
            // Already on the bottom row: ↓ goes into the bottom panel, at its current page.
            if selection == before, let l = othersLayout() { selectStrip(l.first) }
        case 49:                                                                              // Space: hold to carry
            if e.isARepeat || held { return true }
            if let id = selectedWindow() { grabbed = id; redrawSelection() }
            else if isValid(selection) { goCard(selection.screen, selection.card) }
        case 36, 76:                                                                          // ↩ / keypad enter
            if let id = selectedWindow() { goWindow(id) }
            else if isValid(selection) { goCard(selection.screen, selection.card) }
        default:
            // 1–9, and 0 for workspace 10: show it; ⇧ / Space + digit sends the selected window there.
            guard let action = OverviewModel.digitAction(keyCode: code, shift: shift, carrying: held,
                                                         windowSelected: selectedWindow() != nil) else { return false }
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
    private func searchKey(_ e: NSEvent, selected allSelected: Bool) -> Bool {
        let code = Int(e.keyCode)
        if code == 49 {                                                                       // Space
            guard !query.isEmpty, grabbed == nil else { return false }
            if !e.isARepeat { search(AppExposeModel.typeInSearch(query, selected: allSelected, " ")) }
            return true
        }
        guard grabbed == nil,
              OverviewModel.workspace(forKeyCode: code) == nil
                || AppExposeModel.digitTypes(query: query, shift: e.modifierFlags.contains(.shift)),
              let typed = e.characters, !typed.isEmpty,
              typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 && $0 != " " })
        else { return false }
        search(AppExposeModel.typeInSearch(query, selected: allSelected, typed))
        return true
    }

    /// Shows only the matching windows and selects the first one (on a card, else in the panel).
    private func search(_ q: String) {
        guard q != query else { return }
        query = q
        stripSel = nil
        othersPage = 0
        scroll = [:]
        rebuild(initialSelection: false)
        if let first = firstMatch() { selection = first }
        else if !others.isEmpty { selectStrip(0); return }
        else if !isValid(selection) { selection = defaultSelection() }
        redrawSelection()
    }

    /// The first window on a card: the mouse's display first, then the others.
    private func firstMatch() -> OverviewModel.Selection? {
        let mouse = AutoFocusManager.cursor()
        let order = screens.indices.sorted { a, b in
            screens[a].display.frame.contains(mouse) && !screens[b].display.frame.contains(mouse)
        }
        for si in order {
            if let ci = screens[si].cards.indices.first(where: { !screens[si].cards[$0].windows.isEmpty && screens[si].shownRows[$0] > 0 }) {
                return .init(screen: si, card: ci, row: 1)
            }
        }
        return nil
    }

    /// Whether window `id` matches the search: its app, title, its workspace's number and name,
    /// and `extra` (why it's in the bottom panel).
    private func matches(_ id: CGWindowID, workspace n: Int?, extra: String = "") -> Bool {
        guard let w = engine.windows[id] else { return false }
        var fields = [engine.apps[w.pid]?.name ?? "", w.title, extra]
        if let n { fields += ["workspace \(n)", workspaces.names[n] ?? ""] }
        return AppExposeModel.matches(query, fields)
    }

    /// The window the keyboard selection is on: a row of a card, or a tile of the bottom panel.
    private func keyboardWindow() -> CGWindowID? {
        if let i = stripSel { return others.indices.contains(i) ? others[i].id : nil }
        return selectedWindow()
    }

    /// The × under `p` (a card row's or a panel tile's): the window it closes.
    private func closeHit(_ p: CGPoint) -> CGWindowID? {
        for (si, s) in screens.enumerated() where s.display.frame.contains(p) {
            let local = CGPoint(x: p.x - s.display.frame.minX, y: p.y - s.display.frame.minY)
            for (ci, f) in s.layout.cardFrames.enumerated() where f.contains(local) {
                let rows = visibleWindows(si, ci)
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
        guard let i = stripSel, others.indices.contains(i) else { return }
        let code = Int(e.keyCode), id = others[i].id
        let held = grabbed != nil
        switch code {
        case 123: if !held { selectStrip(max(0, i - 1)) }
        case 124: if !held { selectStrip(min(others.count - 1, i + 1)) }
        case 126:
            if held { carryOutOfStrip(id) } else { stripSel = nil; redrawSelection() }
        case 49:                                                        // Space: hold to carry
            if !e.isARepeat, !held { grabbed = id; redrawSelection() }
        case 36, 76: goOther(id)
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
        guard othersScreen < screens.count, let l = othersLayout(), let i = stripSel else { return }
        let s = screens[othersScreen]
        let tile = l.tiles[max(0, min(i - l.first, l.tiles.count - 1))]
        let frames = s.layout.cardFrames
        guard !frames.isEmpty else { return }
        let above = frames.indices.filter { frames[$0].minX <= tile.midX && tile.midX <= frames[$0].maxX }
        let c = above.max { frames[$0].minY < frames[$1].minY }
            ?? frames.indices.min { abs(frames[$0].midX - tile.midX) < abs(frames[$1].midX - tile.midX) }!
        placeFromStrip(id, on: s.display, workspace: s.cards[c].workspace)
    }

    /// Moves a panel window onto workspace `n` of `display` (brought back first if it's
    /// minimized or its app hidden); the selection follows it onto its card.
    private func placeFromStrip(_ id: CGWindowID, on display: Display, workspace n: Int) {
        keepWindow = id
        stripSel = nil
        workspaces.placeFromPanel(id, on: display, workspace: n)
        rebuild(initialSelection: false)
    }

    /// Selects window `i` of the panel, turning to the page it's on.
    private func selectStrip(_ i: Int) {
        guard others.indices.contains(i), let perPage = OverviewModel.othersLayout(count: others.count, size: othersSize)?.tiles.count,
              perPage > 0 else { return }
        stripSel = i
        othersPage = i / perPage
        redrawSelection()
    }

    private func moveSelection(dx: Int, dy: Int) {
        if !isValid(selection) { selection = defaultSelection() }
        selection = OverviewModel.move(selection, dx: dx, dy: dy, cards: screens.map(\.cards.count),
                                       rows: screens.map(\.shownRows), cols: screens.map(\.layout.cols))
        redrawSelection()
    }

    /// Moves the selected window to the neighbouring card (← →, crossing displays) or the card
    /// above / below; the selection follows the window.
    /// Sends the selected window to workspace `n` of the display it's listed on (any number,
    /// not only the cards shown); the overview stays open with it selected on its new card.
    private func sendSelected(to n: Int) {
        guard let id = selectedWindow() else { return }
        let screen = screens[selection.screen]
        guard screen.cards[selection.card].workspace != n else { return }
        keepWindow = id
        workspaces.place(id, on: screen.display, workspace: n)
        rebuild(initialSelection: false)
    }

    private func shiftWindow(dx: Int, dy: Int) {
        guard let id = selectedWindow() else { return }
        let from = selection
        var to = selection
        if dy != 0 {
            let c2 = from.card + dy * screens[from.screen].layout.cols
            guard c2 >= 0, c2 < screens[from.screen].cards.count else { return }
            to = .init(screen: from.screen, card: c2, row: 0)
        } else {
            to = OverviewModel.move(.init(screen: from.screen, card: from.card, row: 0), dx: dx, dy: 0,
                                    cards: screens.map(\.cards.count), rows: screens.map(\.shownRows),
                                    cols: screens.map(\.layout.cols))
        }
        guard (to.screen, to.card) != (from.screen, from.card) else { return }
        let target = screens[to.screen]
        keepWindow = id
        workspaces.place(id, on: target.display, workspace: target.cards[to.card].workspace)
        rebuild(initialSelection: false)                 // state changed synchronously; frames follow
    }

    // MARK: Mouse

    private var down: (point: CGPoint, screen: Int, card: Int?, window: CGWindowID?)?

    /// `p` is in AX (global, top-left) coordinates.
    fileprivate func mouseDown(at p: CGPoint, right: Bool) {
        if clickGuarded() { down = nil; return }
        if right { close(); return }
        let hit = hitTest(p)
        down = (p, hit?.screen ?? 0, hit?.card, hit?.window)
    }

    fileprivate func mouseDragged(to p: CGPoint) {
        guard let d = down, d.window != nil else { return }
        let hit = hitTest(p)
        let target = hit.flatMap { h in h.card.map { (h.screen, $0) } }
        if target?.0 != dropTarget?.screen || target?.1 != dropTarget?.card {
            dropTarget = target
            redrawSelection()
        }
    }

    fileprivate func mouseUp(at p: CGPoint) {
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
            let s = screens[h.screen]
            keepWindow = id
            workspaces.place(id, on: s.display, workspace: s.cards[c].workspace)
            rebuild(initialSelection: false)
            return
        }
        if hadDrop { redrawSelection() }
        if let s = stripHit(p) {                                                           // bottom strip
            guard !moved else { return }
            switch s {
            case .window(let id): goOther(id)
            case .nextPage: othersPage += 1; redrawSelection()
            case .nothing: break
            }
            return
        }
        guard let h = hit, let c = h.card else { close(); return }                       // empty space
        if let id = h.window { goWindow(id) } else { goCard(h.screen, c) }
    }

    private func clickGuarded() -> Bool {
        let now = PerformanceMonitor.now()
        return gestureActive || now - openedAt < 0.4 || now < guardUntil
    }

    private func hitTest(_ p: CGPoint) -> (screen: Int, card: Int?, window: CGWindowID?)? {
        for (si, s) in screens.enumerated() where s.display.frame.contains(p) {
            let local = CGPoint(x: p.x - s.display.frame.minX, y: p.y - s.display.frame.minY)
            for (ci, f) in s.layout.cardFrames.enumerated() where f.contains(local) {
                let r = Int((local.y - f.minY - s.layout.rowsTop) / s.layout.rowHeight)
                let rowY = local.y - f.minY - s.layout.rowsTop
                if rowY >= 0, let id = visibleWindows(si, ci)[safe: r] { return (si, ci, id) }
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
        close()
        workspaces.switchTo(s.cards[card].workspace, on: s.display, eventTime: PerformanceMonitor.now(), via: "overview card")
    }
}

// MARK: - Panel and view

/// What one display's overview draws.
struct OverviewContent {
    struct Row { let id: CGWindowID; let appName: String; let title: String; let icon: NSImage? }
    struct CardContent { let frame: CGRect; let card: OverviewModel.Card; let rows: [Row]; let more: Int
        /// Of the `more` windows not drawn, how many are above the rows (the list is scrolled).
        var above = 0
        let isDropTarget: Bool
        /// The workspace's name from config.jsonc ("" = none).
        var label = "" }
    struct SelectionMark: Equatable { let card: Int; let row: Int; let carrying: Bool }
    /// A window in the bottom strip and why it's on no card ("minimized", "app hidden", ...).
    struct Other { let row: Row; let reason: String }
    let name: String
    /// The search typed so far ("" = none).
    var query = ""
    var querySelected = false
    let cards: [CardContent]
    let layout: OverviewModel.Layout
    let selection: SelectionMark?
    /// Same version = same cards; only the selection or drop target can differ.
    let version: Int
    /// The bottom strip (only on one display): the windows that fit, how many there are in all.
    var others: [Other] = []
    var othersTotal = 0
    var othersLayout: OverviewModel.OthersLayout?
    /// The keyboard-selected tile on the strip's current page.
    var othersSelected: Int?
}

/// Borderless panels can't normally become key; this one can, without activating Monarch.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class OverviewPanel {
    private let panel: KeyPanel
    private let view: OverviewView

    init(controller: OverviewController) {
        // defer: false, so the window exists now (prewarm) instead of at the first open.
        panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true

        let blur = NSVisualEffectView()
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        // Layer-backed from the start: switching it on during the first show (the interactive
        // zoom needs the layer) made the very first open after launch come up blank.
        blur.wantsLayer = true
        view = OverviewView(controller: controller)
        view.autoresizingMask = [.width, .height]
        blur.addSubview(view)
        panel.contentView = blur
    }

    func load(display: Display, content: OverviewContent) {
        let screen = SwitcherController.cocoaScreen(for: display.id)
        let frame = screen?.frame ?? .zero
        if panel.frame != frame {                          // refreshes while open: usually unchanged
            panel.setFrame(frame, display: false)
            view.frame = panel.contentView?.bounds ?? .zero
        }
        view.apply(content, scale: screen?.backingScaleFactor ?? 2)
    }

    /// Selection and drop-target changes: the ring moves, a border changes; nothing is redrawn.
    func update(content: OverviewContent) { view.apply(content, scale: panel.backingScaleFactor) }

    /// Shows the window once, invisibly, so WindowServer creates it and the blur now rather
    /// than on the first real open.
    ///
    /// The panel stays up (at alpha 0) until Core Animation has committed its first frame:
    /// hidden in the same pass, WindowServer may never draw it and the blur isn't warmed up.
    func prewarm() {
        guard !panel.isVisible else { return }
        let gen = generation
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // One more frame for WindowServer to composite it, then hide (unless it was opened).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                    self.view.purge()             // the window and blur stay warm; the cards don't
                }
            }
        }
        CATransaction.commit()
        CATransaction.flush()
    }

    /// Bumped by every show / hide / finish so an old animation's completion can't hide a
    /// panel that was opened again meanwhile.
    private var generation = 0

    func show(animated: Bool) {
        generation += 1
        resetTransform()
        let animated = animated && !Motion.reduced
        panel.alphaValue = animated ? 0 : 1
        panel.orderFrontRegardless()
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.06            // opening costs almost nothing now: keep the fade short
                panel.animator().alphaValue = 1
            }
        }
    }

    func makeKey() { panel.makeKey(); panel.makeFirstResponder(view) }
    /// True if `window` is this display's panel (the one a key event came from).
    func owns(_ window: NSWindow?) -> Bool { window === panel }
    func hide() { generation += 1; resetTransform(); panel.orderOut(nil); view.purge() }

    // Interactive: window alpha plus a slight zoom of the content (1.04 → 1 as it opens).

    func prepareInteractive(visibility: Double) {
        generation += 1
        if let l = layer { l.removeAllAnimations() }
        setVisibility(visibility)
        panel.orderFrontRegardless()
    }

    func setVisibility(_ v: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.alphaValue = CGFloat(v)
        layer?.sublayerTransform = zoom(v)
        CATransaction.commit()
    }

    func finish(visible: Bool, from v: Double, velocity: Double) {
        generation += 1
        let gen = generation
        let target = visible ? 1.0 : 0.0
        let remaining = abs(target - v)
        guard remaining > 0.001 else {
            setVisibility(target)
            if !visible { hide() }
            return
        }
        // Critically damped spring, started at the fingers' speed (in units of the remaining distance).
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        spring.mass = 1; spring.stiffness = 300; spring.damping = 2 * (300.0).squareRoot()
        spring.initialVelocity = CGFloat(max(0, min(abs(velocity) / remaining, 20)))
        spring.fromValue = NSValue(caTransform3D: zoom(v))
        spring.toValue = NSValue(caTransform3D: zoom(target))
        let duration = min(spring.settlingDuration, 0.35)
        spring.duration = duration
        layer?.sublayerTransform = zoom(target)
        layer?.add(spring, forKey: "zoom")
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration * 0.8
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1)
            panel.animator().alphaValue = CGFloat(target)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, !visible else { return }
                self.hide()
            }
        })
    }

    private var layer: CALayer? {
        guard let v = panel.contentView else { return nil }
        if !v.wantsLayer { v.wantsLayer = true }
        return v.layer
    }

    private func zoom(_ v: Double) -> CATransform3D {
        guard let b = panel.contentView?.bounds, b.width > 0 else { return CATransform3DIdentity }
        let s = CGFloat(1.04 - 0.04 * v)
        // Layer-backed views anchor at (0, 0): scale around the centre.
        var t = CATransform3DMakeTranslation(b.midX, b.midY, 0)
        t = CATransform3DScale(t, s, s, 1)
        return CATransform3DTranslate(t, -b.midX, -b.midY, 0)
    }

    private func resetTransform() {
        layer?.removeAllAnimations()
        layer?.sublayerTransform = CATransform3DIdentity
    }
}

/// One display's overview, built from layers so the GPU does the work:
/// - the tint is the view layer's background colour (no full-screen CPU drawing, no
///   full-screen backing image);
/// - each card is a layer with a corner radius, a border and a shadow from a `shadowPath`
///   (GPU shadow), holding one image of its text and icons — rendered once per card content
///   and cached, so an unchanged card is never redrawn;
/// - the selection ring is its own layer that moves.
/// Layer coordinates are bottom-left; the model's frames are top-left, so y is flipped here.
@MainActor
private final class OverviewView: NSView {
    unowned let controller: OverviewController
    private(set) var content: OverviewContent?

    private let header = CALayer()
    private var headerKey: String?
    private var cardLayers: [CALayer] = []          // card (background, border, shadow)
    private var imageLayers: [CALayer] = []         // its text + icons
    private let ring = CAShapeLayer()
    /// The bottom strip of windows on no card: one layer, its whole content in one image.
    private let strip = CALayer()
    private var stripKey: String?
    /// Rendered card images by content (pruned to the cards currently shown).
    private var images: [CardKey: CGImage] = [:]
    private var imageKeys: [CardKey?] = []

    fileprivate static let tint = CGColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 0.55)
    fileprivate static let activeFill = CGColor(red: 0.10, green: 0.16, blue: 0.28, alpha: 0.92)
    fileprivate static let fill = CGColor(red: 0.11, green: 0.115, blue: 0.14, alpha: 0.92)
    fileprivate static let green = CGColor(red: 0.36, green: 0.86, blue: 0.52, alpha: 1)
    fileprivate static let blue = CGColor(red: 0.35, green: 0.6, blue: 1, alpha: 0.95)
    fileprivate static let faint = CGColor(gray: 1, alpha: 0.12)

    init(controller: OverviewController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Monarch overview: workspace cards. Arrows move, Return goes, Escape closes.")
        header.anchorPoint = .zero
        ring.fillColor = nil
        ring.lineWidth = 2.5
        ring.anchorPoint = .zero
        ring.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Self.tint }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) { if !controller.key(event, down: true) { super.keyDown(with: event) } }
    override func keyUp(with event: NSEvent) { if !controller.key(event, down: false) { super.keyUp(with: event) } }
    override func mouseDown(with event: NSEvent) { controller.mouseDown(at: Self.axMouse(), right: false) }
    override func rightMouseDown(with event: NSEvent) { controller.mouseDown(at: Self.axMouse(), right: true) }
    override func mouseDragged(with event: NSEvent) { controller.mouseDragged(to: Self.axMouse()) }
    override func mouseUp(with event: NSEvent) { controller.mouseUp(at: Self.axMouse()) }
    override func scrollWheel(with event: NSEvent) { controller.scrollWheel(event, at: Self.axMouse()) }

    /// Cursor in AX coordinates, valid across displays even mid-drag.
    static func axMouse() -> CGPoint { AutoFocusManager.cursor() }

    // MARK: Layers

    /// Drops every card layer, the rendered card images and the header: the overview is closed
    /// far more than it's open, so its bitmaps aren't kept. The next `apply` builds them again.
    func purge() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in cardLayers { l.removeFromSuperlayer() }
        cardLayers = []
        imageLayers = []
        imageKeys = []
        images = [:]
        header.contents = nil
        headerKey = nil
        strip.contents = nil
        strip.isHidden = true
        stripKey = nil
        ring.isHidden = true
        CATransaction.commit()
    }

    func apply(_ c: OverviewContent, scale: CGFloat) {
        content = c
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.backgroundColor = Self.tint
        let H = bounds.height
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }

        // Header: display name + hint, rendered when the name or width changes.
        let hRect = CGRect(x: 44, y: 34, width: max(0, bounds.width - 88), height: 34)
        let hKey = "\(c.name)|\(c.query)|\(c.querySelected)|\(Int(hRect.width))|\(scale)"
        if header.superlayer == nil { root.addSublayer(header) }
        if hKey != headerKey, let img = Self.renderHeader(c.name, query: c.query, selected: c.querySelected, size: hRect.size, scale: scale) {
            header.contents = img
            header.contentsScale = scale
            headerKey = hKey
        }
        header.frame = flip(hRect)

        // Cards.
        while cardLayers.count < c.cards.count {
            let card = CALayer()
            card.cornerRadius = 16
            card.shadowColor = .black
            card.shadowOpacity = 0.45
            card.shadowRadius = 8
            card.shadowOffset = CGSize(width: 0, height: -3)
            let img = CALayer()
            img.anchorPoint = .zero
            card.addSublayer(img)
            root.insertSublayer(card, below: ring)
            cardLayers.append(card)
            imageLayers.append(img)
            imageKeys.append(nil)
        }
        if ring.superlayer == nil { root.addSublayer(ring) }
        for i in c.cards.count..<cardLayers.count { cardLayers[i].isHidden = true }

        var used = Set<CardKey>()
        for (i, card) in c.cards.enumerated() {
            let l = cardLayers[i]
            l.isHidden = false
            let f = flip(card.frame)
            if l.frame != f {
                l.frame = f
                l.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerWidth: 16, cornerHeight: 16, transform: nil)
            }
            l.backgroundColor = card.card.isActive ? Self.activeFill : Self.fill
            if card.isDropTarget { l.borderColor = Self.green; l.borderWidth = 2.5 }
            else if card.card.isActive { l.borderColor = Self.blue; l.borderWidth = 2 }
            else { l.borderColor = Self.faint; l.borderWidth = 1 }

            let key = CardKey(card, layout: c.layout, scale: scale)
            used.insert(key)
            if imageKeys[i] != key {
                let img = images[key] ?? Self.renderCard(card, layout: c.layout, scale: scale)
                images[key] = img
                imageLayers[i].contents = img
                imageLayers[i].contentsScale = scale
                imageKeys[i] = key
            }
            // The image covers only the header and rows (top-aligned); the rest of the card is
            // plain fill from the layer itself, so tall cards don't cost tall bitmaps.
            let ih = Self.contentHeight(card, layout: c.layout)
            imageLayers[i].frame = CGRect(x: 0, y: f.height - ih, width: f.width, height: ih)
        }
        images = images.filter { used.contains($0.key) }

        // Bottom strip: windows on no card.
        if let l = c.othersLayout {
            if strip.superlayer == nil {
                strip.anchorPoint = .zero
                strip.cornerRadius = 16
                strip.borderWidth = 1
                strip.borderColor = Self.faint
                strip.backgroundColor = Self.fill
                root.insertSublayer(strip, below: ring)
            }
            strip.isHidden = false
            strip.frame = flip(l.strip)
            let key = "\(Int(l.strip.width))|\(Int(l.strip.height))|\(scale)|\(c.othersTotal)|\(l.page)|" + c.others.map { "\($0.row.id)\u{1}\($0.row.appName)\u{1}\($0.row.title)\u{1}\($0.reason)" }.joined(separator: "\u{2}")
            if key != stripKey {
                strip.contents = Self.renderStrip(c.others, total: c.othersTotal, layout: l, scale: scale)
                strip.contentsScale = scale
                stripKey = key
            }
        } else {
            strip.isHidden = true
            strip.contents = nil
            stripKey = nil
        }

        // Selection ring.
        if let s = c.selection, let r = Self.selectionRect(s, in: c) {
            let f = flip(r)
            ring.isHidden = false
            ring.strokeColor = s.carrying ? Self.green : CGColor(gray: 1, alpha: 0.95)
            if ring.frame.size != f.size {
                ring.path = CGPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerWidth: 11, cornerHeight: 11, transform: nil)
            }
            ring.frame = f
        } else if let k = c.othersSelected, let l = c.othersLayout, k < l.tiles.count {
            let f = flip(l.tiles[k].insetBy(dx: -3, dy: -3))
            ring.isHidden = false
            ring.strokeColor = CGColor(gray: 1, alpha: 0.95)
            if ring.frame.size != f.size {
                ring.path = CGPath(roundedRect: CGRect(origin: .zero, size: f.size), cornerWidth: 12, cornerHeight: 12, transform: nil)
            }
            ring.frame = f
        } else {
            ring.isHidden = true
        }
        CATransaction.commit()
    }

    /// The selection ring: a row, or the whole card when row is 0 (top-left coordinates).
    static func selectionRect(_ s: OverviewContent.SelectionMark, in c: OverviewContent) -> CGRect? {
        guard s.card < c.cards.count else { return nil }
        let f = c.cards[s.card].frame
        return s.row > 0
            ? CGRect(x: f.minX + 7, y: f.minY + c.layout.rowsTop + CGFloat(s.row - 1) * c.layout.rowHeight - 3,
                     width: f.width - 14, height: c.layout.rowHeight + 2)
            : f.insetBy(dx: 3, dy: 3)
    }

    // MARK: Rendering (into bitmaps of each card's drawn area)

    /// Height of what a card draws: header, rows and the "+N more" line (at most the card).
    static func contentHeight(_ card: OverviewContent.CardContent, layout: OverviewModel.Layout) -> CGFloat {
        OverviewModel.contentHeight(rows: card.rows.count, more: card.more, cardHeight: card.frame.height, layout: layout)
    }

    /// What a card image depends on.
    struct CardKey: Hashable {
        let w: Int, h: Int, scale: Int
        let workspace: Int, isPlus: Bool, isActive: Bool, count: Int, more: Int, above: Int
        let rows: [String]
        let label: String
        let rowsTop: Int, rowHeight: Int
        init(_ c: OverviewContent.CardContent, layout: OverviewModel.Layout, scale: CGFloat) {
            w = Int(c.frame.width); h = Int(c.frame.height); self.scale = Int(scale * 100)
            workspace = c.card.workspace; isPlus = c.card.isPlus; isActive = c.card.isActive
            count = c.card.windows.count; more = c.more; above = c.above; label = c.label
            rows = c.rows.map { "\($0.id)\u{1}\($0.appName)\u{1}\($0.title)" }
            rowsTop = Int(layout.rowsTop); rowHeight = Int(layout.rowHeight)
        }
    }

    /// Draws with a flipped (top-left) graphics context into a bitmap of `size` points.
    fileprivate static func render(size: CGSize, scale: CGFloat, _ draw: () -> Void) -> CGImage? {
        let pw = Int((size.width * scale).rounded()), ph = Int((size.height * scale).rounded())
        guard pw > 0, ph > 0,
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    fileprivate static func renderHeader(_ name: String, query: String = "", selected: Bool = false, size: CGSize, scale: CGFloat) -> CGImage? {
        render(size: size, scale: scale) {
            let header = NSMutableAttributedString(string: name + "   ", attributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: NSColor.white])
            if query.isEmpty {
                header.append(NSAttributedString(string: "type to search · click / ↩ go · drag, hold Space + arrows, or ⇧ 1…0, to move · ⌘W close · ⌘M minimize · ⌘Q quit app · Esc close", attributes: [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
            } else {
                let blue = NSColor(red: 0.40, green: 0.64, blue: 1.00, alpha: 1)
                let font = NSFont.systemFont(ofSize: 17, weight: .semibold)
                header.append(NSAttributedString(string: "⌕ ", attributes: [.font: font, .foregroundColor: blue]))
                // ⌘A: shown selected, like a text field's selection.
                header.append(NSAttributedString(string: query, attributes: selected
                    ? [.font: font, .foregroundColor: NSColor.white, .backgroundColor: blue.withAlphaComponent(0.55)]
                    : [.font: font, .foregroundColor: blue]))
                if !selected { header.append(NSAttributedString(string: "▏", attributes: [.font: font, .foregroundColor: blue])) }
                header.append(NSAttributedString(string: "    ↩ go · ⌫ edit · Esc clear search", attributes: [
                    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
            }
            header.draw(with: NSRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// The bottom strip: a label on the left, a tile per window (icon, app, title, why it's on
    /// no card), and "+N more" when they don't all fit. Drawn in the strip's own coordinates.
    fileprivate static func renderStrip(_ others: [OverviewContent.Other], total: Int,
                                        layout l: OverviewModel.OthersLayout, scale: CGFloat) -> CGImage? {
        render(size: l.strip.size, scale: scale) {
            let o = l.strip.origin
            let label = NSMutableAttributedString(string: "Not on a workspace\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white])
            let pageNote = l.pages > 1 ? " · page \(l.page + 1)/\(l.pages)" : ""
            label.append(NSAttributedString(string: "\(total) window\(total == 1 ? "" : "s") · click to show" + pageNote, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor(white: 1, alpha: 0.55)]))
            let labelW = (l.tiles.first ?? l.more ?? l.strip).minX - o.x - 24
            label.draw(with: NSRect(x: 18, y: (l.strip.height - 36) / 2, width: max(0, labelW), height: 40),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            for (other, f) in zip(others, l.tiles) {
                let r = f.offsetBy(dx: -o.x, dy: -o.y)
                NSColor(white: 1, alpha: 0.06).setFill()
                NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                other.row.icon?.draw(in: NSRect(x: r.minX + 10, y: r.midY - 14, width: 28, height: 28), from: .zero,
                                     operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let tx = r.minX + 46, tw = r.width - 54 - 22
                drawClose(OverviewModel.closeButton(tile: r))
                (other.row.appName as NSString).draw(with: NSRect(x: tx, y: r.minY + 6, width: tw, height: 16),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .bold), .foregroundColor: NSColor.white])
                let title = other.row.title.isEmpty || other.row.title == other.row.appName ? "(no title)" : other.row.title
                (title as NSString).draw(with: NSRect(x: tx, y: r.minY + 22, width: tw, height: 15),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor(white: 1, alpha: 0.65)])
                (other.reason as NSString).draw(with: NSRect(x: tx, y: r.minY + 38, width: tw, height: 14),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor(red: 1, green: 0.78, blue: 0.4, alpha: 0.9)])
            }
            if let m = l.more {
                let r = m.offsetBy(dx: -o.x, dy: -o.y)
                ("More ›  \(total - l.first - others.count > 0 ? "\(total - l.first - others.count) after these" : "back to first")" as NSString).draw(with: NSRect(x: r.minX + 12, y: r.midY - 9, width: r.width - 24, height: 18),
                    options: [.usesLineFragmentOrigin], attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor(white: 1, alpha: 0.6)])
            }
        }
    }

    /// A small round × (the window's close button in the overview).
    fileprivate static func drawClose(_ r: CGRect) {
        NSColor(white: 1, alpha: 0.10).setFill()
        NSBezierPath(ovalIn: r).fill()
        let x = NSBezierPath()
        let i = r.insetBy(dx: r.width * 0.32, dy: r.height * 0.32)
        x.move(to: NSPoint(x: i.minX, y: i.minY)); x.line(to: NSPoint(x: i.maxX, y: i.maxY))
        x.move(to: NSPoint(x: i.maxX, y: i.minY)); x.line(to: NSPoint(x: i.minX, y: i.maxY))
        x.lineWidth = 1.6; x.lineCapStyle = .round
        NSColor(white: 1, alpha: 0.75).setStroke(); x.stroke()
    }

    fileprivate static func renderCard(_ card: OverviewContent.CardContent, layout: OverviewModel.Layout, scale: CGFloat) -> CGImage? {
        let size = CGSize(width: card.frame.width, height: contentHeight(card, layout: layout))
        return render(size: size, scale: scale) {
            let w = size.width
            let n = card.card.windows.count
            let head = NSMutableAttributedString(string: (card.card.isPlus ? "+" : "\(card.card.workspace)" + (card.label.isEmpty ? "" : " " + card.label)) + "   ", attributes: [
                .font: NSFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: NSColor.white])
            let sub = card.card.isPlus ? "drop here → workspace \(card.card.workspace)"
                : "\(n) window\(n == 1 ? "" : "s")" + (card.card.isActive ? "  ·  active" : "")
            head.append(NSAttributedString(string: sub, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 1, alpha: 0.6)]))
            head.draw(with: NSRect(x: 18, y: 12, width: w - 36, height: 34), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            var ry = layout.rowsTop
            for row in card.rows {
                let rr = NSRect(x: 10, y: ry, width: w - 20, height: layout.rowHeight - 4)
                NSColor(white: 1, alpha: 0.05).setFill()
                NSBezierPath(roundedRect: rr, xRadius: 9, yRadius: 9).fill()
                row.icon?.draw(in: NSRect(x: 16, y: ry + 4, width: 28, height: 28), from: .zero,
                               operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let t = NSMutableAttributedString(string: row.appName + "  ", attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white])
                if row.title != row.appName {
                    t.append(NSAttributedString(string: row.title, attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 1, alpha: 0.6)]))
                }
                t.draw(with: NSRect(x: 52, y: ry + 9, width: w - 100, height: 20), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                let r = card.rows.firstIndex { $0.id == row.id } ?? 0
                drawClose(OverviewModel.closeButton(row: r, card: CGRect(origin: .zero, size: card.frame.size), layout: layout))
                ry += layout.rowHeight
            }
            if card.more > 0 {
                let below = card.more - card.above
                let line = [card.above > 0 ? "↑ \(card.above) above" : nil, below > 0 ? "+\(below) more" : nil]
                    .compactMap { $0 }.joined(separator: "   ·   ")
                (line as NSString).draw(in: NSRect(x: 18, y: ry + 10, width: w - 36, height: 20), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 1, alpha: 0.5)])
            }
        }
    }
}

// MARK: - Demo render (README screenshot)

/// `Monarch --render-overview-demo <file.png>`: draws one display's overview with sample
/// windows from built-in macOS apps, using the same card rendering as the real overview, over
/// a plain gradient that stands in for the blurred desktop. Nothing from the user's own
/// windows appears, so the image can be published.
enum OverviewDemo {
    @MainActor
    static func render(to url: URL) -> Bool {
        // The main display's real size (as the overview would use it), so text and cards have
        // the same proportions as on screen.
        let size = NSScreen.main?.frame.size ?? CGSize(width: 1280, height: 800)
        let apps: [(path: String, name: String, title: String)] = [
            ("/Applications/Safari.app", "Safari", "Release notes · monarch"),
            ("/System/Applications/Utilities/Terminal.app", "Terminal", "~/monarch — zsh"),
            ("/System/Applications/Notes.app", "Notes", "Ideas"),
            ("/System/Applications/Music.app", "Music", "Up Next"),
            ("/System/Applications/Mail.app", "Mail", "Inbox"),
            ("/System/Applications/Calendar.app", "Calendar", "This Week"),
            ("/System/Applications/Maps.app", "Maps", "Directions"),
            ("/System/Applications/Preview.app", "Preview", "blueprint.pdf"),
            ("/System/Applications/TextEdit.app", "TextEdit", "Shortcuts.txt"),
        ]
        // Workspace 1 (active): six windows; workspace 2: three; then the "+" card.
        let cards = OverviewModel.cards(active: 1, visible: [1, 2, 3, 4, 8, 9],
                                        parked: [(5, 2, 1), (6, 2, 2), (7, 2, 3)])
        let layout = OverviewModel.layout(cardCount: cards.count, size: size)
        let rows = layout.maxRows
        let content = OverviewContent(
            name: "Built-in Retina Display",
            cards: cards.enumerated().map { ci, card in
                let shown = card.windows.prefix(rows).map { id -> OverviewContent.Row in
                    let a = apps[Int(id) - 1]
                    let icon = NSWorkspace.shared.icon(forFile: a.path)
                    return .init(id: id, appName: a.name, title: a.title, icon: icon)
                }
                return .init(frame: layout.cardFrames[ci], card: card, rows: Array(shown),
                             more: card.windows.count - shown.count, isDropTarget: false)
            },
            layout: layout,
            selection: .init(card: 0, row: 1, carrying: false),
            version: 0)
        guard let image = OverviewView.demoImage(content, size: size, scale: 2) else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}

extension OverviewView {
    /// The whole overview as one image: gradient background, tint, header, cards with their
    /// shadows and borders, card images, selection ring.
    fileprivate static func demoImage(_ c: OverviewContent, size: CGSize, scale: CGFloat) -> CGImage? {
        let pw = Int(size.width * scale), ph = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        // Stand-in for the blurred desktop under the dark blur material (near black).
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [CGColor(red: 0.12, green: 0.125, blue: 0.15, alpha: 1),
                                       CGColor(red: 0.10, green: 0.10, blue: 0.13, alpha: 1)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])
        ctx.setFillColor(tint)
        ctx.fill(CGRect(origin: .zero, size: size))
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }

        let hRect = CGRect(x: 44, y: 34, width: size.width - 88, height: 34)
        if let h = renderHeader(c.name, size: hRect.size, scale: scale) { ctx.draw(h, in: flip(hRect)) }

        for card in c.cards {
            let f = flip(card.frame)
            let path = CGPath(roundedRect: f, cornerWidth: 16, cornerHeight: 16, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 16, color: CGColor(gray: 0, alpha: 0.45))
            ctx.addPath(path)
            ctx.setFillColor(card.card.isActive ? activeFill : fill)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(card.card.isActive ? blue : faint)
            ctx.setLineWidth(card.card.isActive ? 2 : 1)
            ctx.strokePath()
            if let img = renderCard(card, layout: c.layout, scale: scale) {
                let top = CGRect(x: card.frame.minX, y: card.frame.minY, width: card.frame.width,
                                 height: OverviewView.contentHeight(card, layout: c.layout))
                ctx.draw(img, in: flip(top))
            }
        }
        if let s = c.selection, let r = selectionRect(s, in: c) {
            ctx.addPath(CGPath(roundedRect: flip(r), cornerWidth: 11, cornerHeight: 11, transform: nil))
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
            ctx.setLineWidth(2.5)
            ctx.strokePath()
        }
        return ctx.makeImage()
    }
}

private extension Collection {
    /// The element at `i`, or nil when `i` is out of range.
    subscript(safe i: Index) -> Element? { indices.contains(i) ? self[i] : nil }
}
