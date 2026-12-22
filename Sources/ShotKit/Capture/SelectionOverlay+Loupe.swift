import AppKit
import MonarchCore
import MonarchKit

/// The colour loupe: 17 x 17 frozen pixels around the pointer, magnified, with the pixel's hex value.
extension SelectionOverlayView {
    static let loupeRadius = 8                        // 17 x 17 pixels
    static let loupeCell: CGFloat = 8
    static let loupeSide = CGFloat(loupeRadius * 2 + 1) * loupeCell

    /// Layers of the magnifier, hung under `loupeHost` (added to the root by buildLayers).
    func buildLoupeLayers() {
        let side = Self.loupeSide
        loupeHost.bounds = CGRect(x: 0, y: 0, width: side, height: side + 22)
        loupeHost.anchorPoint = .zero
        loupeHost.isHidden = true
        loupeImage.frame = CGRect(x: 0, y: 22, width: side, height: side)
        loupeImage.magnificationFilter = .nearest
        loupeImage.minificationFilter = .nearest
        loupeImage.cornerRadius = 10
        loupeImage.masksToBounds = true
        loupeImage.borderWidth = 2
        loupeImage.borderColor = NSColor.white.cgColor
        loupeImage.contentsScale = 1
        loupeGrid.frame = loupeImage.frame
        loupeGrid.strokeColor = NSColor.white.withAlphaComponent(0.22).cgColor
        loupeGrid.lineWidth = 0.5
        let grid = CGMutablePath()
        let cells = Self.loupeRadius * 2 + 1
        for i in 1..<cells {
            let v = CGFloat(i) * Self.loupeCell
            grid.move(to: CGPoint(x: v, y: 0)); grid.addLine(to: CGPoint(x: v, y: side))
            grid.move(to: CGPoint(x: 0, y: v)); grid.addLine(to: CGPoint(x: side, y: v))
        }
        let mid = CGFloat(Self.loupeRadius) * Self.loupeCell
        grid.addRect(CGRect(x: mid, y: mid, width: Self.loupeCell, height: Self.loupeCell))
        loupeGrid.path = grid
        loupeHex.fontSize = 11
        loupeHex.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        loupeHex.foregroundColor = NSColor.white.cgColor
        loupeHex.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        loupeHex.cornerRadius = 4
        loupeHex.alignmentMode = .center
        loupeHex.contentsScale = scale
        loupeHex.frame = CGRect(x: 0, y: 0, width: side, height: 18)
        loupeHost.addSublayer(loupeImage)
        loupeHost.addSublayer(loupeGrid)
        loupeHost.addSublayer(loupeHex)
    }

    /// The loupe shows while choosing (nothing selected yet, or a drag in progress).
    var loupeWanted: Bool {
        guard frozen != nil, mouse != nil else { return false }
        switch drag {
        case .selecting: return true
        case .none: return selection == nil
        case .moving, .resizing: return false
        }
    }

    func updateLoupe() {
        guard loupeWanted, let image = frozen, let p = mouse else { loupeHost.isHidden = true; return }
        let r = Self.loupeRadius
        let cx = min(max(Int((p.x * CGFloat(image.width) / bounds.width).rounded(.down)), 0), image.width - 1)
        let cy = min(max(Int(((bounds.height - p.y) * CGFloat(image.height) / bounds.height).rounded(.down)), 0), image.height - 1)
        let src = CaptureGeometry.loupeRect(centerX: cx, y: cy, radius: r, imageWidth: image.width, imageHeight: image.height)
        guard !src.isEmpty, let crop = image.cropping(to: src) else { loupeHost.isHidden = true; return }

        let cells = r * 2 + 1
        if loupeContext == nil {
            loupeContext = CGContext(data: nil, width: cells, height: cells, bitsPerComponent: 8, bytesPerRow: cells * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let ctx = loupeContext, let data = ctx.data else { return }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: cells, height: cells))
        ctx.interpolationQuality = .none
        // Cell (r, r) from the top-left is the pixel under the cursor.
        let col = Int(src.minX) - (cx - r), rowFromTop = Int(src.minY) - (cy - r)
        ctx.draw(crop, in: CGRect(x: col, y: cells - rowFromTop - crop.height, width: crop.width, height: crop.height))
        let px = data.assumingMemoryBound(to: UInt8.self) + r * ctx.bytesPerRow + r * 4
        let hex = CaptureGeometry.hex(r: px[0], g: px[1], b: px[2])

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupeImage.contents = ctx.makeImage()
        loupeHex.string = hex
        var origin = CGPoint(x: p.x + 22, y: p.y - 22 - loupeHost.bounds.height)
        if origin.x + loupeHost.bounds.width > bounds.maxX { origin.x = p.x - 22 - loupeHost.bounds.width }
        if origin.y < bounds.minY { origin.y = p.y + 22 }
        loupeHost.position = origin
        loupeHost.isHidden = false
        CATransaction.commit()
    }
}
