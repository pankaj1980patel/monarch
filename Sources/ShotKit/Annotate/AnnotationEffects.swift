import AppKit
import CoreImage
import MonarchCore
import MonarchKit

/// The frozen picture under the selection (pixels at `scale` per point). The CoreImage view of
/// it is made once and shared by every blur cut from this picture.
final class EffectSource {
    let image: CGImage
    let scale: CGFloat
    private(set) lazy var ci = CIImage(cgImage: image)

    init(_ image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }
}

/// A blurred / pixelated piece of the frozen picture, with where it goes (points, top-left origin).
struct EffectPatch {
    var image: CGImage
    var rect: CGRect
}

/// Makes the pixelated and blurred pieces.
enum AnnotationEffects {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// Pixels of `rect` (points, top-left origin) in an image of `width`×`height` pixels,
    /// clipped to the image. Nil when nothing is left.
    static func pixelRect(for rect: CGRect, scale: CGFloat, width: Int, height: Int) -> CGRect? {
        let px = CGRect(x: (rect.minX * scale).rounded(.down), y: (rect.minY * scale).rounded(.down),
                        width: (rect.width * scale).rounded(.up), height: (rect.height * scale).rounded(.up))
        let clipped = px.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return clipped.isNull || clipped.width < 1 || clipped.height < 1 ? nil : clipped
    }

    static func patch(_ kind: AnnotationKind, rect: CGRect, source: EffectSource) -> EffectPatch? {
        let scale = source.scale
        guard let px = pixelRect(for: rect, scale: scale, width: source.image.width, height: source.image.height) else { return nil }
        let out: CGImage?
        switch kind {
        case .pixelate: out = pixelate(source.image, px, block: max(6, 9 * scale))
        case .blur: out = blur(source.ci, px, radius: 9 * scale)
        default: out = nil
        }
        guard let out else { return nil }
        return EffectPatch(image: out, rect: CGRect(x: px.minX / scale, y: px.minY / scale, width: px.width / scale, height: px.height / scale))
    }

    /// Average each block (a downscale), then show it back at full size without smoothing.
    private static func pixelate(_ source: CGImage, _ px: CGRect, block: CGFloat) -> CGImage? {
        guard let crop = source.cropping(to: px) else { return nil }
        let w = max(1, Int((px.width / block).rounded(.up))), h = max(1, Int((px.height / block).rounded(.up)))
        guard let small = bitmap(w, h) else { return nil }
        small.interpolationQuality = .medium
        small.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let smallImage = small.makeImage(), let big = bitmap(Int(px.width), Int(px.height)) else { return nil }
        big.interpolationQuality = .none
        big.draw(smallImage, in: CGRect(x: 0, y: 0, width: px.width, height: px.height))
        return big.makeImage()
    }

    /// Only the region and the pixels the blur reaches into are filtered, not the whole picture.
    private static func blur(_ ci: CIImage, _ px: CGRect, radius: CGFloat) -> CGImage? {
        // CoreImage's origin is bottom-left, a CGImage crop's is top-left.
        let region = CGRect(x: px.minX, y: ci.extent.height - px.maxY, width: px.width, height: px.height)
        let reach = (3 * radius).rounded(.up)               // a Gaussian is ~0 beyond three sigma
        let input = ci.cropped(to: region.insetBy(dx: -reach, dy: -reach)).clampedToExtent()
        return ciContext.createCGImage(input.applyingGaussianBlur(sigma: radius), from: region)
    }

    private static func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
