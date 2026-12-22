import Foundation
import MonarchKit

/// The math of a pinned shot: zoom around the cursor, clamped, and opacity.
public enum PinZoom {
    public static let minZoom: CGFloat = 0.25
    public static let maxZoom: CGFloat = 4
    public static let minOpacity: CGFloat = 0.2

    public static func clampZoom(_ z: CGFloat) -> CGFloat { min(max(z, minZoom), maxZoom) }
    public static func clampOpacity(_ o: CGFloat) -> CGFloat { min(max(o, minOpacity), 1) }

    /// Multiplier for one scroll event: wheels give coarse steps, trackpads fine ones.
    public static func factor(scrollDelta: CGFloat, precise: Bool) -> CGFloat {
        min(max(exp(scrollDelta * (precise ? 0.01 : 0.05)), 0.5), 2)
    }

    /// New opacity after one scroll event (up = more opaque).
    public static func opacity(_ current: CGFloat, scrollDelta: CGFloat, precise: Bool) -> CGFloat {
        clampOpacity(current + scrollDelta * (precise ? 0.01 : 0.03))
    }

    public struct Result: Equatable, Sendable {
        public var frame: CGRect
        public var zoom: CGFloat
    }

    /// `frame` grown or shrunk by `factor` (zoom stays within the limits) so the point `anchor`
    /// stays at the same spot of the picture, and so under the cursor. `base` is the size at 100%.
    public static func zoom(frame: CGRect, base: CGSize, currentZoom: CGFloat,
                            factor: CGFloat, around anchor: CGPoint) -> Result {
        let z = clampZoom(currentZoom * factor)
        guard frame.width > 0, frame.height > 0 else { return Result(frame: frame, zoom: z) }
        let fx = min(max((anchor.x - frame.minX) / frame.width, 0), 1)
        let fy = min(max((anchor.y - frame.minY) / frame.height, 0), 1)
        let size = CGSize(width: base.width * z, height: base.height * z)
        let origin = CGPoint(x: anchor.x - fx * size.width, y: anchor.y - fy * size.height)
        return Result(frame: CGRect(origin: origin, size: size), zoom: z)
    }
}
