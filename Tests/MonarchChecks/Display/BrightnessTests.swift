import CoreGraphics
import Foundation
import MonarchCore
import DisplaysKit

/// Display brightness: DDC packets, auto mode's follow rule, software dimming and saved state.
struct BrightnessTests {
    func testDDCPackets() {
        // Same bytes as MonitorControl's Arm64DDC (and the VESA DDC/CI checksum).
        let set = DDC.setPacket(code: 0x10, value: 70)
        expect(set == [0x84, 0x03, 0x10, 0x00, 70, 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 70])
        let get = DDC.getPacket(code: 0x10)
        expect(get == [0x82, 0x01, 0x10, 0x6E ^ 0x82 ^ 0x01 ^ 0x10])
    }

    func testDDCReplies() throws {
        var r: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 100, 0x00, 46, 0]
        r[10] = r[0..<10].reduce(0x50, ^)
        let v = try require(DDC.parseReply(r, code: 0x10))
        expect(v.current == 46 && v.max == 100)
        var bad = r; bad[10] ^= 1
        expect(DDC.parseReply(bad, code: 0x10) == nil)                    // checksum
        expect(DDC.parseReply(r, code: 0x12) == nil)                      // another VCP code
        var unsupported = r; unsupported[3] = 0x01; unsupported[10] = unsupported[0..<10].reduce(0x50, ^)
        expect(DDC.parseReply(unsupported, code: 0x10) == nil)            // "unsupported VCP code"
        expect(DDC.parseReply([UInt8](repeating: 0, count: 11), code: 0x10) == nil)   // a silent bus reads zeros
        expect(DDC.parseReply([0x6E], code: 0x10) == nil)
    }

    func testAutoFollowsWithOffset() {
        // The LG was at 60 % while the built-in screen was at 45 %: it stays 15 points brighter.
        let off = Brightness.offset(level: 0.60, source: 0.45)
        expect(abs(off - 0.15) < 1e-9)
        expect(abs(Brightness.follow(source: 0.30, offset: off) - 0.45) < 1e-9)
        expect(Brightness.follow(source: 0.95, offset: off) == 1)          // clamped, not past 100 %
        expect(Brightness.follow(source: 0.05, offset: -0.2) == 0)
        expect(Brightness.offset(level: 1.4, source: 0.5) == 0.5)           // out-of-range input clamped first
    }

    func testSoftwareDimmingNeverGoesBlack() {
        expect(Brightness.gammaScale(1) == 1)
        expect(Brightness.gammaScale(0) == Brightness.softwareFloor && Brightness.softwareFloor > 0)
        expect(Brightness.gammaScale(.nan) == 1)                            // a broken value means "not dimmed"
        expect(Brightness.gammaScale(0.5) > Brightness.gammaScale(0.4))
    }

    func testDDCValuesAndSteps() {
        expect(Brightness.ddcValue(0.46, max: 100) == 46)
        expect(Brightness.ddcValue(1, max: 255) == 255)
        expect(Brightness.ddcValue(-1, max: 100) == 0)
        expect(Brightness.sameStep(0.461, 0.464) && !Brightness.sameStep(0.46, 0.47))
        expect(Brightness.percent(0.456) == "46%")
    }

    func testSavedStateRoundTripsAndOldFilesLoad() throws {
        var s = BrightnessState()
        s.auto = true; s.levels["A"] = 0.4; s.offsets["A"] = -0.1
        let back = try JSONDecoder().decode(BrightnessState.self, from: try JSONEncoder().encode(s))
        expect(back == s)
        let partial = try JSONDecoder().decode(BrightnessState.self, from: Data(#"{"levels":{"A":7,"B":-2}}"#.utf8))
        expect(!partial.auto && partial.levels == ["A": 1, "B": 0] && partial.offsets.isEmpty)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension BrightnessTests: Suite {
    static var tests: [Test<BrightnessTests>] { [
        ("testDDCPackets", BrightnessTests.testDDCPackets),
        ("testDDCReplies", BrightnessTests.testDDCReplies),
        ("testAutoFollowsWithOffset", BrightnessTests.testAutoFollowsWithOffset),
        ("testSoftwareDimmingNeverGoesBlack", BrightnessTests.testSoftwareDimmingNeverGoesBlack),
        ("testDDCValuesAndSteps", BrightnessTests.testDDCValuesAndSteps),
        ("testSavedStateRoundTripsAndOldFilesLoad", BrightnessTests.testSavedStateRoundTripsAndOldFilesLoad),
    ] }
}
