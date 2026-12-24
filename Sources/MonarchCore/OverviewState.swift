import CoreGraphics

/// The overview's scroll, selection and strip state, without any AppKit: which windows each
/// card shows, where the keyboard selection is, and how the bottom strip pages. Pure, so the
/// clamping and paging rules can be checked.
public struct OverviewState: Sendable {
    /// One display's cards.
    public struct Screen: Sendable, Equatable {
        public let uuid: String
        public let cards: [OverviewModel.Card]
        /// Grid columns on this display.
        public let cols: Int
        /// Rows actually drawn per card (fewer than windows when a "+N more" line is needed).
        public let shownRows: [Int]

        public init(uuid: String, cards: [OverviewModel.Card], layout: OverviewModel.Layout) {
            self.uuid = uuid
            self.cards = cards
            self.cols = layout.cols
            self.shownRows = OverviewState.shownRows(cards, maxRows: layout.maxRows)
        }
    }

    public private(set) var screens: [Screen] = []
    public var selection = OverviewModel.Selection(screen: 0, card: 0, row: 0)
    /// The keyboard selection inside the bottom strip (index into its windows); nil: on the cards.
    public var stripSel: Int?
    /// Which page of the strip shows (it pages when full).
    public var stripPage = 0
    /// How far each card's window list is scrolled, by display and workspace, while the
    /// overview is open. 0 = from its first window.
    private struct ScrollKey: Hashable { let uuid: String; let workspace: Int }
    private var scroll: [ScrollKey: Int] = [:]

    public init() {}

    /// Rows drawn on each card: all its windows, or one fewer than fit when "+N more" needs a line.
    public static func shownRows(_ cards: [OverviewModel.Card], maxRows: Int) -> [Int] {
        cards.map { $0.windows.count <= maxRows ? $0.windows.count : max(0, maxRows - 1) }
    }

    public mutating func load(_ screens: [Screen]) { self.screens = screens }
    public mutating func resetScroll() { scroll = [:] }

    // MARK: Scrolling a card's list

    private func scrollKey(_ si: Int, _ ci: Int) -> ScrollKey { ScrollKey(uuid: screens[si].uuid, workspace: screens[si].cards[ci].workspace) }

    /// How far card `ci` of screen `si` is scrolled, kept within its windows.
    public func offset(_ si: Int, _ ci: Int) -> Int {
        let s = screens[si]
        let most = max(0, s.cards[ci].windows.count - s.shownRows[ci])
        return min(max(scroll[scrollKey(si, ci)] ?? 0, 0), most)
    }

    private mutating func setOffset(_ si: Int, _ ci: Int, _ o: Int) { scroll[scrollKey(si, ci)] = o }

    /// The windows card `ci` draws, top row first (indexed from 0, not from the scroll offset).
    public func visibleWindows(_ si: Int, _ ci: Int) -> [UInt32] {
        let s = screens[si], o = offset(si, ci)
        let all = s.cards[ci].windows
        return Array(all[o..<min(all.count, o + s.shownRows[ci])])
    }

    /// Scrolls card `ci` by `rows` (positive = later windows). `keepWindow`: the selection stays
    /// on the window it's on (the wheel); false, it stays on its row, so it lands on the window
    /// scrolled into sight there (↑ / ↓ at a card's edge). Returns whether it moved.
    public mutating func scrollCard(_ si: Int, _ ci: Int, by rows: Int, keepWindow: Bool = true) -> Bool {
        let before = offset(si, ci)
        setOffset(si, ci, before + rows)
        let moved = offset(si, ci) - before
        guard moved != 0 else { setOffset(si, ci, before); return false }
        if keepWindow, stripSel == nil, selection.screen == si, selection.card == ci, selection.row > 0 {
            selection.row = min(max(selection.row - moved, 1), screens[si].shownRows[ci])
        }
        return true
    }

    // MARK: Selection

    public func isValid(_ s: OverviewModel.Selection) -> Bool {
        s.screen < screens.count && s.card < screens[s.screen].cards.count && s.row <= screens[s.screen].shownRows[s.card]
    }

    /// The window the card selection is on (nil on a card itself, or an invalid selection).
    public func selectedWindow() -> UInt32? {
        guard isValid(selection), selection.row > 0 else { return nil }
        let rows = visibleWindows(selection.screen, selection.card)
        return rows.indices.contains(selection.row - 1) ? rows[selection.row - 1] : nil
    }

    /// Where window `id` is on the cards. Scrolled out of sight (or past the rows that fit): its
    /// card scrolls to it.
    public mutating func find(_ id: UInt32) -> OverviewModel.Selection? {
        for si in screens.indices {
            for ci in screens[si].cards.indices {
                guard let at = screens[si].cards[ci].windows.firstIndex(of: id) else { continue }
                let shown = screens[si].shownRows[ci]
                guard shown > 0 else { continue }
                var o = offset(si, ci)
                if at < o { o = at } else if at >= o + shown { o = at - shown + 1 }
                setOffset(si, ci, o)
                return .init(screen: si, card: ci, row: at - o + 1)
            }
        }
        return nil
    }

    /// The first card with a window: the `preferred` screen first, then the others in order.
    public func firstMatch(preferring preferred: Int?) -> OverviewModel.Selection? {
        let order = screens.indices.sorted { a, b in a == preferred && b != preferred }
        for si in order {
            if let ci = screens[si].cards.indices.first(where: { !screens[si].cards[$0].windows.isEmpty && screens[si].shownRows[$0] > 0 }) {
                return .init(screen: si, card: ci, row: 1)
            }
        }
        return nil
    }

    /// `sel` (default: the current selection) after an arrow key.
    public func moved(from sel: OverviewModel.Selection? = nil, dx: Int, dy: Int) -> OverviewModel.Selection {
        OverviewModel.move(sel ?? selection, dx: dx, dy: dy, cards: screens.map(\.cards.count),
                           rows: screens.map(\.shownRows), cols: screens.map(\.cols))
    }

    // MARK: Bottom strip

    /// The strip index kept inside `count` windows (nil when it has none).
    public static func clampStrip(_ i: Int?, count: Int) -> Int? {
        guard let i else { return nil }
        return count == 0 ? nil : min(i, count - 1)
    }

    /// Selects window `i` of the strip, turning to the page it's on (`perPage` windows a page).
    public mutating func selectStrip(_ i: Int, count: Int, perPage: Int) -> Bool {
        guard i >= 0, i < count, perPage > 0 else { return false }
        stripSel = i
        stripPage = i / perPage
        return true
    }

    /// Space + ↑ on a strip tile: the card whose column contains the tile's centre (the lowest
    /// one when the grid has several rows), else the card nearest across.
    public static func carryTarget(tile: CGRect, cardFrames frames: [CGRect]) -> Int? {
        guard !frames.isEmpty else { return nil }
        let above = frames.indices.filter { frames[$0].minX <= tile.midX && tile.midX <= frames[$0].maxX }
        return above.max { frames[$0].minY < frames[$1].minY }
            ?? frames.indices.min { abs(frames[$0].midX - tile.midX) < abs(frames[$1].midX - tile.midX) }
    }
}
