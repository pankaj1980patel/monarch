import Foundation
import MonarchKit

/// How Monarch changes one display's brightness.
public enum BrightnessMethod: String, Codable, Sendable {
    /// macOS's own brightness (built-in screen, Apple displays): DisplayServices.
    case native
    /// The monitor's real backlight, over DDC/CI. Only for monitors that answer a DDC read.
    case ddc
    /// Darkening the picture through the display's gamma table: works on every monitor, but can
    /// only go darker than the monitor's own setting, and blacks are already as dark as they get.
    case software

    public var label: String {
        switch self {
        case .native: "macOS"
        case .ddc: "DDC"
        case .software: "software"
        }
    }
}

/// DDC/CI over I²C (VESA MCCS). Packets as sent with IOAVServiceWriteI2C to address 0x37,
/// data address 0x51; replies read with data address 0. Byte layout matches MonitorControl's
/// Arm64DDC, which is known to work on Apple silicon.
public enum DDC {
    public static let chipAddress: UInt8 = 0x37
    public static let dataAddress: UInt8 = 0x51
    /// VCP code 0x10: luminance (brightness).
    public static let brightness: UInt8 = 0x10

    /// Set VCP `code` to `value`: 0x84 0x03 code hi lo checksum.
    public static func setPacket(code: UInt8, value: UInt16) -> [UInt8] {
        var p: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        p[5] = checksum(seed: (chipAddress << 1) ^ dataAddress, p[0..<5])
        return p
    }

    /// Get VCP `code`: 0x82 0x01 code checksum. The checksum of a get request is seeded with the
    /// destination address only (as MonitorControl does).
    public static func getPacket(code: UInt8) -> [UInt8] {
        var p: [UInt8] = [0x82, 0x01, code, 0]
        p[3] = checksum(seed: chipAddress << 1, p[0..<3])
        return p
    }

    /// The (current, max) values of an 11-byte get-VCP reply, or nil when it's not a valid reply
    /// for `code` (bad checksum, error result, wrong opcode or code, max of 0).
    public static func parseReply(_ r: [UInt8], code: UInt8) -> (current: UInt16, max: UInt16)? {
        guard r.count >= 11, checksum(seed: 0x50, r[0..<10]) == r[10] else { return nil }
        // r[2] = 0x02 (VCP reply), r[3] = result (0 = no error), r[4] = code.
        guard r[2] == 0x02, r[3] == 0x00, r[4] == code else { return nil }
        let max = UInt16(r[6]) << 8 | UInt16(r[7])
        let current = UInt16(r[8]) << 8 | UInt16(r[9])
        guard max > 0 else { return nil }
        return (current, max)
    }

    static func checksum(seed: UInt8, _ bytes: ArraySlice<UInt8>) -> UInt8 {
        bytes.reduce(seed, ^)
    }
}

/// Brightness as Monarch keeps it: a level 0…1 per display (by display UUID) and the auto mode.
///
/// Auto brightness follows the Mac: macOS adjusts the built-in screen (or an Apple display) to the
/// room's light, and every other display follows that "source" level. Each follower keeps its own
/// offset from the source, set by dragging its slider while auto is on, the way macOS learns
/// from a manual change. Saved in UserDefaults as JSON.
public struct BrightnessState: Codable, Sendable, Equatable {
    public var auto: Bool = false
    /// Last level set per display UUID (0…1). Native displays aren't kept: macOS keeps them.
    public var levels: [String: Double] = [:]
    /// Auto mode: follower UUID → offset from the source level (-1…1).
    public var offsets: [String: Double] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? false
        levels = (try c.decodeIfPresent([String: Double].self, forKey: .levels) ?? [:]).mapValues(Brightness.clamp)
        offsets = (try c.decodeIfPresent([String: Double].self, forKey: .offsets) ?? [:]).mapValues { min(max($0, -1), 1) }
    }
}

public enum Brightness {
    public static func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 1 }

    /// A follower's level in auto mode: the source level plus its own offset.
    public static func follow(source: Double, offset: Double) -> Double { clamp(source + offset) }

    /// The offset that keeps a follower at `level` for the current source level. Dragged to an
    /// end (0 or 1), only as far as needed: a follower pinned at 100 % stays there, it doesn't
    /// keep a huge offset that would hold it at 100 % whatever the room.
    public static func offset(level: Double, source: Double) -> Double {
        min(max(clamp(level) - clamp(source), -1), 1)
    }

    /// Software dimming never goes fully black: at level 0 the picture keeps this much, so a
    /// slider dragged to 0 can't leave a screen you can't read to fix it.
    public static let softwareFloor = 0.15

    /// The factor the gamma table is scaled by for a software level.
    public static func gammaScale(_ level: Double) -> Double {
        softwareFloor + (1 - softwareFloor) * clamp(level)
    }

    /// DDC value for a level, for a monitor whose maximum is `max` (usually 100).
    public static func ddcValue(_ level: Double, max: UInt16) -> UInt16 {
        UInt16((clamp(level) * Double(max)).rounded())
    }

    /// Two levels are the same step: changes smaller than this aren't sent (a DDC write costs
    /// ~50 ms on the monitor's bus, and a 1 % change can't be seen).
    public static func sameStep(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.005 }

    /// "46%".
    public static func percent(_ level: Double) -> String { "\(Int((clamp(level) * 100).rounded()))%" }
}
