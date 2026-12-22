import CoreGraphics

extension OverviewModel {
    /// Height of what a card draws (header, rows, "+N more"), at most the card. Card bitmaps
    /// are this tall, not the whole card, so tall cards don't cost tall bitmaps.
    public static func contentHeight(rows: Int, more: Int, cardHeight: CGFloat, layout: Layout) -> CGFloat {
        let h = layout.rowsTop + CGFloat(rows) * layout.rowHeight + (more > 0 ? 40 : 4)
        return min(cardHeight, max(layout.rowsTop, h).rounded(.up))
    }
}
