/// Trackpad gesture settings (config.jsonc "gestures").
public struct GestureConfig: Codable, Sendable, Equatable {
    public enum Trigger: String, Codable, Sendable { case swipe, lift }
    public var enabled = true
    /// Four-finger workspace switch: `swipe` acts as soon as the distance is reached,
    /// `lift` when the fingers come up. (Three-finger gestures always decide on lift.)
    public var trigger: Trigger = .swipe
    /// What the three-finger swipe ↓ opens: `monarch` = Monarch's own App Exposé (every window
    /// of the focused app, on every workspace), `dock` = macOS's App Exposé.
    public enum AppExpose: String, Codable, Sendable, CaseIterable { case monarch, dock }
    public var appExpose: AppExpose = .monarch
    /// Distance (fraction of the trackpad) a three / four finger swipe must travel to count.
    public var threeFinger = 0.07
    public var fourFinger = 0.10
    /// The main axis must be this many times the other axis (real trackpad proportions).
    public var ratio = 1.5
    /// Seconds after the fingers lift during which overview clicks are ignored.
    public var clickGuard = 0.35
    /// Movement (fraction of the trackpad) after which finger count and direction are locked.
    public var lockDistance = 0.012
    /// Three-finger travel (fraction of the trackpad) that fully opens / closes the overview.
    public var overviewTravel = 0.18
    /// Leave out resting contacts (a thumb in `thumbArea`): the gesture's fingers are the ones
    /// that move together. Without it a resting thumb turns a two-finger scroll into a
    /// three-finger swipe, and a three-finger swipe into a four-finger one.
    public var thumbRejection = true
    /// Where on the trackpad a resting thumb is looked for: `left` (right-handed: the thumb
    /// rests left of the fingers), `right` (left-handed), `both` (a strip at each side, for
    /// either hand) or `anywhere`. A contact outside it always counts as a finger.
    public enum ThumbArea: String, Codable, Sendable, CaseIterable { case left, right, both, anywhere }
    public var thumbArea: ThumbArea = .left
    /// Width of the thumb area at a side, as a fraction of the trackpad's width (0.1…0.5).
    public var thumbAreaWidth = 1.0 / 3
    /// A contact that lands in one of `thumbCorners` (this fraction of the width from the side
    /// and of the height from the edge) is always a resting thumb or palm, even if it moves;
    /// 0 turns corners off (0…0.3).
    public var thumbCorner = 0.15
    public enum Corner: String, Codable, Sendable, CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }
    /// Which corners. Nil: from `thumbArea`. Left (right-handed): both left corners and the
    /// bottom-right one (where the palm or a finger of the other hand rests); right: mirrored;
    /// both / anywhere: all four.
    public var thumbCorners: [Corner]?

    public var effectiveThumbCorners: Set<Corner> { Set(Corner.allCases.filter { cornerMask & Self.bit($0) != 0 }) }

    private static func bit(_ c: Corner) -> UInt8 {
        switch c { case .topLeft: 1; case .topRight: 2; case .bottomLeft: 4; case .bottomRight: 8 }
    }
    /// The corners as bits (no allocation: checked on the touch thread every frame).
    private var cornerMask: UInt8 {
        if let list = thumbCorners { return list.reduce(0) { $0 | Self.bit($1) } }
        switch thumbArea {
        case .left: return 1 | 4 | 8
        case .right: return 2 | 4 | 8
        case .both, .anywhere: return 15
        }
    }

    /// True if a contact that landed at (`x`, `y`) is in one of the thumb corners. Trackpad
    /// coordinates: x 0 = left edge, y 0 = bottom edge (a swipe up is positive y).
    public func inThumbCorner(_ x: Float, _ y: Float) -> Bool {
        guard thumbCorner > 0 else { return false }
        let c = Float(thumbCorner)
        let corner: Corner
        switch (x < c, x > 1 - c, y < c, y > 1 - c) {
        case (true, _, _, true): corner = .topLeft
        case (true, _, true, _): corner = .bottomLeft
        case (_, true, _, true): corner = .topRight
        case (_, true, true, _): corner = .bottomRight
        default: return false
        }
        return cornerMask & Self.bit(corner) != 0
    }
    /// Drop scroll events while a three- or four-finger swipe is under way (see `ScrollGuard`):
    /// fingers lifting one by one would otherwise scroll the window under the mouse.
    public var blockScroll = true

    /// True if a contact that landed at `x` (0 = left edge, 1 = right edge) may be a thumb.
    public func inThumbArea(_ x: Float) -> Bool {
        let w = Float(thumbAreaWidth)
        switch thumbArea {
        case .left: return x < w
        case .right: return x > 1 - w
        case .both: return x < w || x > 1 - w
        case .anywhere: return true
        }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GestureConfig()
        // Words from a fixed set: an unknown one (a typo) falls back to the default, like the
        // config's other such settings, instead of failing the whole "gestures" block.
        func word<T: RawRepresentable>(_ key: CodingKeys) -> T? where T.RawValue == String {
            ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil).flatMap(T.init(rawValue:))
        }
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        trigger = word(.trigger) ?? d.trigger
        appExpose = word(.appExpose) ?? d.appExpose
        threeFinger = try c.decodeIfPresent(Double.self, forKey: .threeFinger) ?? d.threeFinger
        fourFinger = try c.decodeIfPresent(Double.self, forKey: .fourFinger) ?? d.fourFinger
        ratio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? d.ratio
        clickGuard = try c.decodeIfPresent(Double.self, forKey: .clickGuard) ?? d.clickGuard
        lockDistance = try c.decodeIfPresent(Double.self, forKey: .lockDistance) ?? d.lockDistance
        overviewTravel = try c.decodeIfPresent(Double.self, forKey: .overviewTravel) ?? d.overviewTravel
        thumbRejection = try c.decodeIfPresent(Bool.self, forKey: .thumbRejection) ?? d.thumbRejection
        thumbArea = word(.thumbArea) ?? d.thumbArea
        thumbAreaWidth = try c.decodeIfPresent(Double.self, forKey: .thumbAreaWidth) ?? d.thumbAreaWidth
        blockScroll = try c.decodeIfPresent(Bool.self, forKey: .blockScroll) ?? d.blockScroll
        thumbCorner = try c.decodeIfPresent(Double.self, forKey: .thumbCorner) ?? d.thumbCorner
        // Misspelled corners are dropped; if every one was misspelled, thumbArea decides (left
        // empty, thumb rejection would be off). An empty list written as such stays empty.
        let corners = (try? c.decodeIfPresent([String].self, forKey: .thumbCorners)) ?? nil
        let known = corners?.compactMap(Corner.init(rawValue:))
        thumbCorners = known?.isEmpty == true && corners?.isEmpty == false ? nil : known
    }

    public func threshold(fingers: Int) -> Double { fingers == 3 ? threeFinger : fourFinger }
}
