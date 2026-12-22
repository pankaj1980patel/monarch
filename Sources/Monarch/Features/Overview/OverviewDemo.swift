import AppKit
import MonarchCore
import MonarchKit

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
    static func demoImage(_ c: OverviewContent, size: CGSize, scale: CGFloat) -> CGImage? {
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
