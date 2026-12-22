import CoreGraphics
import Foundation
import MonarchCore
import ShotKit

/// When to give up Vision's newest text model.
struct OCRModelPolicyTests {
    func testTwoFailuresInARowOnOneBuild() {
        var p = OCRModelPolicy()
        expect(p.usesNewest(on: "A"))
        p.record(newestWorked: false, on: "A")
        expect(p.usesNewest(on: "A"))                    // one slow run may be a cold start
        p.record(newestWorked: true, on: "A")
        p.record(newestWorked: false, on: "A")
        expect(p.usesNewest(on: "A"))                    // a success in between resets the count
        p.record(newestWorked: false, on: "A")
        expect(!p.usesNewest(on: "A"))
        expect(p.usesNewest(on: "B"))                    // a macOS update tries again
        p.record(newestWorked: false, on: "B")
        expect(p.osBuild == "B" && p.failures == 1)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OCRModelPolicyTests: Suite {
    static var tests: [Test<OCRModelPolicyTests>] { [
        ("testTwoFailuresInARowOnOneBuild", OCRModelPolicyTests.testTwoFailuresInARowOnOneBuild),
    ] }
}
