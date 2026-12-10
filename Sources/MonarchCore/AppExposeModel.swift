import CoreGraphics
import Foundation

/// Monarch's own App Exposé: every window of one app, as a grid of cards on the mouse's
/// display. Kept pure so order, layout and keyboard moves can be checked.
public enum AppExposeModel {
    /// The app's windows in the order the cards show them: most recently used first, then the
    /// rest (by id, so the order is stable), and minimized windows last.
    public static func order(windows: [UInt32], mru: [UInt32], minimized: Set<UInt32>) -> [UInt32] {
        let mine = Set(windows)
        var seen = Set<UInt32>()
        var out: [UInt32] = []
        for id in mru where mine.contains(id) && seen.insert(id).inserted { out.append(id) }
        for id in windows.sorted() where seen.insert(id).inserted { out.append(id) }
        return out.filter { !minimized.contains($0) } + out.filter { minimized.contains($0) }
    }

    /// Where a card sorts: its display (0 = the one App Exposé is on, then the others in order)
    /// and its workspace there. Workspace numbers are per display, so the display comes first.
    public struct Place: Sendable, Equatable {
        public var display: Int
        public var workspace: Int
        public init(display: Int, workspace: Int) { self.display = display; self.workspace = workspace }
    }

    /// Card order: by display, then workspace (1, 2, …), keeping `recent`'s order (most recent
    /// first) within one; windows with no place (scratchpad, off screen) after them; minimized
    /// windows last, by where they were minimized from.
    public static func byWorkspace(_ recent: [UInt32], place: (UInt32) -> Place?, minimized: Set<UInt32>) -> [UInt32] {
        func key(_ id: UInt32) -> (Int, Int) { place(id).map { ($0.display, $0.workspace) } ?? (Int.max, Int.max) }
        func sorted(_ ids: [UInt32]) -> [UInt32] {
            ids.enumerated().sorted { a, b in
                let (x, y) = (key(a.element), key(b.element))
                return x != y ? x < y : a.offset < b.offset
            }.map(\.element)
        }
        return sorted(recent.filter { !minimized.contains($0) }) + sorted(recent.filter { minimized.contains($0) })
    }

    /// The card App Exposé starts on, like ⌘Tab: the window used before the focused one, when
    /// the focused one is the app's most recent and the one before it isn't minimized; else the
    /// most recent. `recent`: the cards' windows, most recent first.
    public static func start(recent: [UInt32], focused: UInt32?, minimized: Set<UInt32>) -> UInt32? {
        if recent.count > 1, recent[0] == focused, !minimized.contains(recent[1]) { return recent[1] }
        return recent.first
    }

    /// Search: whether a window whose labels are `fields` matches `query`. Every word of the
    /// query must appear somewhere in them, ignoring case and accents. An empty query matches.
    public static func matches(_ query: String, _ fields: [String]) -> Bool {
        let text = fields.joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// The search after ⌥⌫: the last word gone, with the spaces after it.
    public static func deletingWord(_ query: String) -> String {
        var s = Substring(query)
        while s.last?.isWhitespace == true { s.removeLast() }
        while let c = s.last, !c.isWhitespace { s.removeLast() }
        return String(s)
    }

    /// ⌫ on the search: one character, ⌥⌫ the last word, ⌘⌫ all of it; with the text all
    /// selected (⌘A), any of them clears it. Nil for any other key.
    public static func editSearch(_ query: String, selected: Bool = false, keyCode: Int, command: Bool, option: Bool) -> String? {
        guard keyCode == 51 else { return nil }
        if command || selected { return "" }
        if option { return deletingWord(query) }
        return String(query.dropLast())
    }

    /// A digit key types into the search (to find "workspace 2") once something has been typed
    /// there and ⇧ isn't held; otherwise it keeps its own meaning (overview: show a workspace,
    /// ⇧ sends the selected window there; App Exposé: pick that card, with or without ⇧ —
    /// there ⇧ means nothing of its own, so App Exposé passes `shift: false` and ⇧3 types #).
    public static func digitTypes(query: String, shift: Bool) -> Bool { !query.isEmpty && !shift }

    /// Text typed into the search: added to it, or in place of it when it's all selected (⌘A).
    public static func typeInSearch(_ query: String, selected: Bool, _ typed: String) -> String {
        selected ? typed : query + typed
    }

    /// Apps for ⇥ / ⇧⇥ (next / previous app): the apps of `mru` in that order, then any other
    /// app that has windows (by pid). `appOf` gives a window's app; nil = not tracked.
    public static func apps(mru: [UInt32], appOf: (UInt32) -> Int32?, others: [Int32]) -> [Int32] {
        var seen = Set<Int32>()
        var out: [Int32] = []
        for id in mru { if let p = appOf(id), seen.insert(p).inserted { out.append(p) } }
        for p in others.sorted() where seen.insert(p).inserted { out.append(p) }
        return out
    }

    /// The app `step` places from `current` in `apps`, wrapping around. Nil when there's no other app.
    public static func app(after current: Int32, step: Int, in apps: [Int32]) -> Int32? {
        guard apps.count > 1 else { return nil }
        guard let i = apps.firstIndex(of: current) else { return apps.first }
        let n = apps.count
        return apps[(((i + step) % n) + n) % n]
    }

    public struct Layout: Sendable, Equatable {
        /// One per window: the whole tile (the window and its label below), in the display's
        /// own coordinates (top-left origin).
        public let tiles: [CGRect]
        /// The window itself inside each tile (its proportions kept).
        public let previews: [CGRect]
        /// Which windows each row holds, top row first.
        public let rows: [Range<Int>]
        public init(tiles: [CGRect], previews: [CGRect], rows: [Range<Int>]) {
            self.tiles = tiles; self.previews = previews; self.rows = rows
        }
        public static let empty = Layout(tiles: [], previews: [], rows: [])
    }

    /// Margins and proportions.
    public static let margin: CGFloat = 60, top: CGFloat = 120, gapX: CGFloat = 36, gapY: CGFloat = 28
    /// Room under each window for its title and where it is.
    public static let label: CGFloat = 40
    /// A row is at most this share of the free height (one window doesn't fill the screen).
    public static let maxRowShare: CGFloat = 0.72

    /// A window's proportions (width / height) for the layout, kept within sensible bounds;
    /// a window of unknown size gets a typical one.
    public static func aspect(_ size: CGSize?) -> CGFloat {
        guard let s = size, s.width > 1, s.height > 1 else { return 1.6 }
        return min(max(s.width / s.height, 0.45), 3.2)
    }

    /// The windows in rows, like macOS's App Exposé: every window keeps its proportions, all
    /// windows of a row are the same height, and the row count is the one that makes the
    /// windows largest. Rows are centred, and the whole block sits in the middle of the space
    /// below the header. `aspects` = width / height of each window, in card order.
    public static func layout(aspects: [CGFloat], size: CGSize) -> Layout {
        let n = aspects.count
        guard n > 0 else { return .empty }
        let availW = max(1, size.width - 2 * margin)
        let availH = max(1, size.height - top - margin)
        var best: (rows: [Range<Int>], h: CGFloat)?
        for r in 1...n {
            let rows = partition(aspects, rows: r)
            let byH = (availH - CGFloat(r) * label - CGFloat(r - 1) * gapY) / CGFloat(r)
            let byW = rows.map { row in
                (availW - CGFloat(row.count - 1) * gapX) / row.reduce(0) { $0 + aspects[$1] }
            }.min() ?? byH
            let h = min(byH, byW, availH * maxRowShare)
            if h > (best?.h ?? 0) + 0.5 { best = (rows, h) }
        }
        guard let b = best, b.h > 0 else { return .empty }
        let h = b.h.rounded(.down)
        let blockH = CGFloat(b.rows.count) * (h + label) + CGFloat(b.rows.count - 1) * gapY
        var y = top + max(0, (availH - blockH) / 2)
        var tiles = Array(repeating: CGRect.zero, count: n), previews = tiles
        for row in b.rows {
            let widths = row.map { (aspects[$0] * h).rounded(.down) }
            var x = (size.width - widths.reduce(0, +) - CGFloat(row.count - 1) * gapX) / 2
            for (k, i) in row.enumerated() {
                previews[i] = CGRect(x: x.rounded(), y: y.rounded(), width: widths[k], height: h)
                tiles[i] = CGRect(x: x.rounded(), y: y.rounded(), width: widths[k], height: h + label)
                x += widths[k] + gapX
            }
            y += h + label + gapY
        }
        return Layout(tiles: tiles, previews: previews, rows: b.rows)
    }

    /// Splits the windows, in order, into `rows` rows of about the same total width
    /// (sum of proportions). Every row gets at least one window.
    static func partition(_ aspects: [CGFloat], rows r: Int) -> [Range<Int>] {
        let n = aspects.count
        guard r > 1, n > 1 else { return [0..<n] }
        let total = aspects.reduce(0, +)
        var out: [Range<Int>] = []
        var start = 0, sum: CGFloat = 0
        for i in 0..<n {
            sum += aspects[i]
            let rowsLeft = r - out.count            // including the one being filled
            let itemsLeft = n - i - 1
            guard rowsLeft > 1 else { continue }
            let target = total * CGFloat(out.count + 1) / CGFloat(r)
            // Close the row here when the next window would overshoot the target by more than
            // this one falls short of it, or when the rest is only enough for one per row.
            let next = i + 1 < n ? aspects[i + 1] : 0
            if itemsLeft == rowsLeft - 1 || (sum >= target - next / 2) {
                out.append(start..<(i + 1))
                start = i + 1
            }
        }
        out.append(start..<n)
        return out.filter { !$0.isEmpty }
    }

    /// Arrow keys: ← / → step through the windows in reading order (stopping at the ends),
    /// ↑ / ↓ go to the window in the row above / below nearest across.
    public static func move(_ index: Int, dx: Int, dy: Int, in layout: Layout) -> Int {
        let count = layout.tiles.count
        guard count > 0 else { return 0 }
        let i = min(max(index, 0), count - 1)
        if dx != 0 { return min(max(i + dx, 0), count - 1) }
        guard dy != 0, let r = layout.rows.firstIndex(where: { $0.contains(i) }) else { return i }
        let to = r + dy
        guard layout.rows.indices.contains(to) else { return i }
        let x = layout.tiles[i].midX
        return layout.rows[to].min { abs(layout.tiles[$0].midX - x) < abs(layout.tiles[$1].midX - x) } ?? i
    }

    /// The card under `p` (display coordinates), if any.
    public static func tile(at p: CGPoint, in layout: Layout) -> Int? {
        layout.tiles.firstIndex { $0.contains(p) }
    }

    /// The window's place on its display, scaled into `box` keeping the display's proportions:
    /// (the display's outline, the window's rect). `window` is relative to the display's frame.
    public static func miniMap(display: CGSize, window: CGRect, in box: CGRect) -> (screen: CGRect, window: CGRect) {
        guard display.width > 0, display.height > 0 else { return (box, .zero) }
        let s = min(box.width / display.width, box.height / display.height)
        let screen = CGRect(x: box.midX - display.width * s / 2, y: box.midY - display.height * s / 2,
                            width: display.width * s, height: display.height * s)
        let clipped = window.intersection(CGRect(origin: .zero, size: display))
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return (screen, .zero) }
        let win = CGRect(x: screen.minX + clipped.minX * s, y: screen.minY + clipped.minY * s,
                         width: max(2, clipped.width * s), height: max(2, clipped.height * s))
        return (screen, win)
    }
}
