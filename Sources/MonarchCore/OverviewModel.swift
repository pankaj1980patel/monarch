import CoreGraphics

/// The overview's content and geometry, kept pure so it can be checked.
public enum OverviewModel {
    public struct Card: Sendable, Equatable {
        /// Workspace number; for the "+" card, the free workspace a drop creates.
        public let workspace: Int
        public let isPlus: Bool
        public let isActive: Bool
        /// Windows, top-most first.
        public let windows: [UInt32]

        public init(workspace: Int, isPlus: Bool, isActive: Bool, windows: [UInt32]) {
            self.workspace = workspace; self.isPlus = isPlus; self.isActive = isActive; self.windows = windows
        }

        /// The same card with only the windows `keep` returns true for (search).
        public func keeping(_ keep: (UInt32) -> Bool) -> Card {
            Card(workspace: workspace, isPlus: isPlus, isActive: isActive, windows: windows.filter(keep))
        }
    }

    /// Cards for one display: every workspace that has windows (plus the active one), in number
    /// order, then a "+" card for the first empty workspace.
    /// `visible` = windows showing now (top-most first); `parked` = (id, workspace, z);
    /// `fullScreen` = windows in macOS full screen with the workspace that owns them (listed
    /// after that workspace's other windows, in id order).
    public static func cards(active: Int, visible: [UInt32], parked: [(id: UInt32, ws: Int, z: Int)],
                             fullScreen: [(id: UInt32, ws: Int)] = []) -> [Card] {
        var by: [Int: [(UInt32, Int)]] = [active: visible.enumerated().map { ($0.element, $0.offset) }]
        for p in parked where p.ws != active && p.ws >= 1 { by[p.ws, default: []].append((p.id, p.z)) }
        var full: [Int: [UInt32]] = [:]
        for f in fullScreen.sorted(by: { $0.id < $1.id }) where f.ws >= 1 {
            full[f.ws, default: []].append(f.id)
            if by[f.ws] == nil { by[f.ws] = [] }
        }
        var out = by.keys.sorted().map { n -> Card in
            let wins = (n == active ? visible : by[n]!.sorted { $0.1 < $1.1 }.map(\.0)) + (full[n] ?? [])
            return Card(workspace: n, isPlus: false, isActive: n == active, windows: wins)
        }
        if let free = (1...WorkspaceState.count).first(where: { by[$0] == nil }) {
            out.append(Card(workspace: free, isPlus: true, isActive: false, windows: []))
        }
        return out
    }


    /// What a digit key does in the overview: with a window selected and ⇧ (or Space) held,
    /// send that window to workspace N of its display; otherwise show workspace N.
    public enum DigitAction: Equatable, Sendable { case show(Int), send(Int) }
    public static func digitAction(keyCode: Int, shift: Bool, carrying: Bool, windowSelected: Bool) -> DigitAction? {
        guard let n = KeyCodes.workspace(forKeyCode: keyCode) else { return nil }
        return (shift || carrying) && windowSelected ? .send(n) : .show(n)
    }

    public struct Layout: Sendable, Equatable {
        public let cols: Int
        public let cardFrames: [CGRect]     // in the display's own coordinates (top-left origin)
        public let rowHeight: CGFloat
        public let rowsTop: CGFloat         // first row's offset inside a card
        public let maxRows: Int             // window rows that fit in a card

        public init(cols: Int, cardFrames: [CGRect], rowHeight: CGFloat, rowsTop: CGFloat, maxRows: Int) {
            self.cols = cols; self.cardFrames = cardFrames; self.rowHeight = rowHeight; self.rowsTop = rowsTop; self.maxRows = maxRows
        }
    }

    /// Grid of cards (sized to fit the screen): 4 columns on wide
    /// displays, 3 otherwise; cards at most 460 pt tall; centred.
    public static func layout(cardCount n: Int, size: CGSize) -> Layout {
        let m: CGFloat = 44, gap: CGFloat = 22, top: CGFloat = 92, rowH: CGFloat = 40
        let cols = max(1, min(n, size.width >= 1700 ? 4 : 3))
        let rowsN = max(1, Int((Double(n) / Double(cols)).rounded(.up)))
        // Never negative: a tiny display gets empty cards, not inverted ones.
        let cw = max(0, (size.width - 2 * m - CGFloat(cols - 1) * gap) / CGFloat(cols))
        let ch = max(0, min(460, (size.height - top - m - CGFloat(rowsN - 1) * gap) / CGFloat(rowsN)))
        let gridW = CGFloat(cols) * cw + CGFloat(cols - 1) * gap
        let x0 = (size.width - gridW) / 2
        let frames = (0..<n).map { i in
            CGRect(x: x0 + CGFloat(i % cols) * (cw + gap), y: top + CGFloat(i / cols) * (ch + gap), width: cw, height: ch)
        }
        return Layout(cols: cols, cardFrames: frames, rowHeight: rowH, rowsTop: 56, maxRows: max(0, Int((ch - 64) / rowH)))
    }

    /// Keyboard selection: screen index, card index, row (0 = the whole card).
    public struct Selection: Sendable, Equatable {
        public var screen: Int, card: Int, row: Int
        public init(screen: Int, card: Int, row: Int) { self.screen = screen; self.card = card; self.row = row }
    }

    /// Moves the selection. ← / → go card to card and continue onto the next screen's cards;
    /// ↑ / ↓ go through a card's windows (row 0 = the card), then to the card above / below.
    /// `cards[s]` = number of cards on screen s; `rows[s][c]` = window rows on that card;
    /// `cols[s]` = grid columns on screen s.
    public static func move(_ sel: Selection, dx: Int, dy: Int, cards: [Int], rows: [[Int]], cols: [Int]) -> Selection {
        var s = sel.screen, c = sel.card, r = sel.row
        guard s < cards.count, c < cards[s] else { return sel }
        if dx != 0 {
            let nc = c + dx
            if nc >= 0 && nc < cards[s] { c = nc }
            else if s + dx >= 0 && s + dx < cards.count && cards[s + dx] > 0 {
                s += dx
                c = dx > 0 ? 0 : cards[s] - 1
            }
            r = min(r, rows[s][c])
        } else if dy != 0 {
            let nr = r + dy
            if nr >= 0 && nr <= rows[s][c] { r = nr }
            else if dy > 0 && c + cols[s] < cards[s] { c += cols[s]; r = 0 }
            else if dy < 0 && c - cols[s] >= 0 { c -= cols[s]; r = rows[s][c] }
        }
        return Selection(screen: s, card: c, row: r)
    }
}

// MARK: Windows on no workspace card

extension OverviewModel {
    public struct OthersLayout: Sendable, Equatable {
        public let strip: CGRect        // the strip's background (display coordinates, top-left origin)
        public let tiles: [CGRect]      // one per window on this page, left to right, top to bottom
        public let more: CGRect?        // the "More" slot (next page), when not every window fits
        public let first: Int           // index of the first window on this page
        public let page: Int, pages: Int
        public let reserve: CGFloat     // height taken from the card grid: the strip and the gap above it
    }

    /// Lays out `count` windows in a strip along the bottom of a display of `size`: a label on
    /// the left, then tiles in one row, or two when one isn't enough. When even two rows can't
    /// hold them all, the last slot pages through the rest, so every window can be reached.
    /// Nil when there's nothing to show (the grid then keeps the whole height).
    public static func othersLayout(count: Int, size: CGSize, page: Int = 0) -> OthersLayout? {
        guard count > 0 else { return nil }
        let m: CGFloat = 44, label: CGFloat = 170, tileW: CGFloat = 220, tileH: CGFloat = 58, gap: CGFloat = 8, pad: CGFloat = 12
        let width = max(0, size.width - 2 * m)
        let perRow = max(1, Int((width - label - pad + gap) / (tileW + gap)))
        let rows = count <= perRow ? 1 : 2
        let slots = perRow * rows
        let h = pad * 2 + CGFloat(rows) * tileH + CGFloat(rows - 1) * gap
        let strip = CGRect(x: m, y: size.height - m - h, width: width, height: h)
        let paged = count > slots && slots > 1
        let perPage = paged ? slots - 1 : slots
        let pages = paged ? (count + perPage - 1) / perPage : 1
        let p = ((page % pages) + pages) % pages
        let first = p * perPage
        let shown = min(perPage, count - first)
        func slot(_ i: Int) -> CGRect {
            CGRect(x: strip.minX + label + CGFloat(i % perRow) * (tileW + gap),
                   y: strip.minY + pad + CGFloat(i / perRow) * (tileH + gap), width: tileW, height: tileH)
        }
        return OthersLayout(strip: strip, tiles: (0..<shown).map(slot), more: paged ? slot(slots - 1) : nil,
                            first: first, page: p, pages: pages, reserve: h + 22)
    }
}

// MARK: Close buttons (×)

extension OverviewModel {
    /// The × on window row `row` (0-based) of a card at `card` (same coordinates as `card`):
    /// at the row's right end, vertically centred.
    public static func closeButton(row: Int, card: CGRect, layout: Layout) -> CGRect {
        let rowY = card.minY + layout.rowsTop + CGFloat(row) * layout.rowHeight
        let side: CGFloat = 22
        return CGRect(x: card.maxX - 10 - 8 - side, y: rowY + (layout.rowHeight - 4 - side) / 2, width: side, height: side)
    }

    /// The × on a tile of the bottom panel: its top-right corner.
    public static func closeButton(tile: CGRect) -> CGRect {
        let side: CGFloat = 20
        return CGRect(x: tile.maxX - side - 5, y: tile.minY + 5, width: side, height: side)
    }
}
