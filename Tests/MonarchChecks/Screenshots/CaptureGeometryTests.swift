import CoreGraphics
import Foundation
import MonarchCore
import ShotKit

/// The screenshot overlay's maths: drag rects, display coordinates, pixel crops, placement, names.
struct CaptureGeometryTests {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    func testDragRectModes() {
        let a = CGPoint(x: 100, y: 100)
        expect(CaptureGeometry.dragRect(from: a, to: CGPoint(x: 50, y: 160)) == CGRect(x: 50, y: 100, width: 50, height: 60))
        // Shift: the longer side wins, direction kept.
        expect(CaptureGeometry.dragRect(from: a, to: CGPoint(x: 50, y: 160), square: true) == CGRect(x: 40, y: 100, width: 60, height: 60))
        // Option: anchor is the center.
        expect(CaptureGeometry.dragRect(from: a, to: CGPoint(x: 130, y: 110), fromCenter: true) == CGRect(x: 70, y: 90, width: 60, height: 20))
        // Both.
        expect(CaptureGeometry.dragRect(from: a, to: CGPoint(x: 130, y: 110), square: true, fromCenter: true) == CGRect(x: 70, y: 70, width: 60, height: 60))
    }

    func testSquareStaysSquareInsideBounds() {
        // Dragging far to the right with little vertical room: the square shrinks, it isn't cut flat.
        let r = CaptureGeometry.dragRect(from: CGPoint(x: 100, y: 780), to: CGPoint(x: 600, y: 790), square: true, within: screen)
        expect(r.width == r.height && r.height == 20)
        let c = CaptureGeometry.dragRect(from: CGPoint(x: 10, y: 400), to: CGPoint(x: 300, y: 450), square: true, fromCenter: true, within: screen)
        expect(c.width == 20 && c.height == 20 && c.midX == 10)
    }

    func testClampAndSnap() {
        expect(CaptureGeometry.clamp(CGRect(x: -20, y: 700, width: 100, height: 200), to: screen) == CGRect(x: 0, y: 700, width: 80, height: 100))
        expect(CaptureGeometry.clamp(CGRect(x: 2000, y: 0, width: 5, height: 5), to: screen) == .zero)
        expect(CaptureGeometry.clamp(CGPoint(x: -5, y: 900), to: screen) == CGPoint(x: 0, y: 800))
        expect(CaptureGeometry.snap(CGPoint(x: 10.3, y: 10.8), scale: 2) == CGPoint(x: 10.5, y: 11))
        expect(CaptureGeometry.snap(CGPoint(x: 10.3, y: 10.8), scale: 1) == CGPoint(x: 10, y: 11))
    }

    func testFlipIsItsOwnInverse() {
        let cocoa = CGRect(x: 100, y: 50, width: 200, height: 100)         // primary is 800 high
        let cg = CaptureGeometry.flipped(cocoa, primaryHeight: 800)
        expect(cg == CGRect(x: 100, y: 650, width: 200, height: 100))
        expect(CaptureGeometry.flipped(cg, primaryHeight: 800) == cocoa)
        // A display above the primary has negative CG y.
        let above = CaptureGeometry.flipped(CGRect(x: 0, y: 800, width: 100, height: 600), primaryHeight: 800)
        expect(above.minY == -600)
    }

    func testPixelRectRetinaAndOtherDisplays() {
        // Whole display.
        expect(CaptureGeometry.pixelRect(of: screen, in: screen, scale: 2) == CGRect(x: 0, y: 0, width: 2000, height: 1600))
        // Top-left 100x50 pt: y counts from the top.
        let top = CGRect(x: 0, y: 750, width: 100, height: 50)
        expect(CaptureGeometry.pixelRect(of: top, in: screen, scale: 2) == CGRect(x: 0, y: 0, width: 200, height: 100))
        // A secondary display to the right and above the origin.
        let second = CGRect(x: 1000, y: 200, width: 500, height: 400)
        let r = CGRect(x: 1100, y: 300, width: 50, height: 25)
        expect(CaptureGeometry.pixelRect(of: r, in: second, scale: 1) == CGRect(x: 100, y: 275, width: 50, height: 25))
        // Odd edges round, not truncate; neighbours tile.
        let left = CaptureGeometry.pixelRect(of: CGRect(x: 0, y: 0, width: 10.3, height: 10), in: screen, scale: 2)
        let right = CaptureGeometry.pixelRect(of: CGRect(x: 10.3, y: 0, width: 10, height: 10), in: screen, scale: 2)
        expect(left.maxX == right.minX)
    }

    func testPixelRectNeverEmptyOrOutside() {
        let sliver = CaptureGeometry.pixelRect(of: CGRect(x: 10, y: 10, width: 0.1, height: 0.1), in: screen, scale: 1)
        expect(sliver.width == 1 && sliver.height == 1)
        let edge = CaptureGeometry.pixelRect(of: CGRect(x: 1000, y: 0, width: 0, height: 5), in: screen, scale: 1)
        expect(edge.maxX <= 1000 && edge.width == 1)
        let over = CaptureGeometry.pixelRect(of: CGRect(x: -50, y: -50, width: 2000, height: 2000), in: screen, scale: 2)
        expect(over == CGRect(x: 0, y: 0, width: 2000, height: 1600))
        // The real image size wins when it differs a little from frame * scale.
        let odd = CaptureGeometry.pixelRect(of: screen, in: screen, scale: 2, imageWidth: 1999, imageHeight: 1600)
        expect(odd.width == 1999)
    }

    func testNudgeStaysInside() {
        let r = CGRect(x: 100, y: 100, width: 50, height: 50)
        expect(CaptureGeometry.nudged(r, dx: 1, dy: 0, large: false, within: screen).minX == 101)
        expect(CaptureGeometry.nudged(r, dx: 0, dy: 1, large: true, within: screen).minY == 110)     // up = +y
        let corner = CGRect(x: 0, y: 0, width: 50, height: 50)
        expect(CaptureGeometry.nudged(corner, dx: -1, dy: -1, large: true, within: screen) == corner)
        let far = CGRect(x: 945, y: 745, width: 50, height: 50)
        let f = CaptureGeometry.nudged(far, dx: 1, dy: 1, large: true, within: screen)
        expect(f.maxX == 1000 && f.maxY == 800)
    }

    func testHandlesAndResize() {
        let r = CGRect(x: 100, y: 100, width: 200, height: 100)
        expect(CaptureGeometry.handle(at: CGPoint(x: 101, y: 199), of: r) == .topLeft)
        expect(CaptureGeometry.handle(at: CGPoint(x: 300, y: 100), of: r) == .bottomRight)
        expect(CaptureGeometry.handle(at: CGPoint(x: 200, y: 201), of: r) == .top)
        expect(CaptureGeometry.handle(at: CGPoint(x: 99, y: 150), of: r) == .left)
        expect(CaptureGeometry.handle(at: CGPoint(x: 200, y: 150), of: r) == nil)       // inside
        expect(CaptureGeometry.handle(at: CGPoint(x: 400, y: 150), of: r) == nil)
        expect(CaptureGeometry.resized(r, handle: .right, to: CGPoint(x: 350, y: 999), within: screen) == CGRect(x: 100, y: 100, width: 250, height: 100))
        expect(CaptureGeometry.resized(r, handle: .topLeft, to: CGPoint(x: 50, y: 250), within: screen) == CGRect(x: 50, y: 100, width: 250, height: 150))
        // Past the opposite edge it flips.
        expect(CaptureGeometry.resized(r, handle: .left, to: CGPoint(x: 400, y: 0), within: screen) == CGRect(x: 300, y: 100, width: 100, height: 100))
        // And never leaves the display.
        expect(CaptureGeometry.resized(r, handle: .bottomRight, to: CGPoint(x: 5000, y: -5000), within: screen) == CGRect(x: 100, y: 0, width: 900, height: 200))
    }

    func testToolbarPlacement() {
        let size = CGSize(width: 300, height: 40)
        let sel = CGRect(x: 400, y: 400, width: 100, height: 100)
        expect(CaptureGeometry.toolbarFrame(selection: sel, size: size, bounds: screen) == CGRect(x: 300, y: 352, width: 300, height: 40))
        // No room below: above.
        let low = CGRect(x: 400, y: 20, width: 100, height: 100)
        expect(CaptureGeometry.toolbarFrame(selection: low, size: size, bounds: screen).minY == 128)
        // Full-display selection: inside, bottom.
        let all = CaptureGeometry.toolbarFrame(selection: screen, size: size, bounds: screen)
        expect(all.minY == 8 && screen.contains(all))
        // Near the right edge: pulled back in.
        let edge = CaptureGeometry.toolbarFrame(selection: CGRect(x: 950, y: 400, width: 50, height: 50), size: size, bounds: screen)
        expect(edge.maxX == 1000)
        let narrow = CaptureGeometry.toolbarFrame(selection: CGRect(x: 0, y: 400, width: 10, height: 50), size: size, bounds: screen)
        expect(narrow.minX == 0)
    }

    func testWindowPickingIsFrontmost() {
        let front = CaptureWindow(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let back = CaptureWindow(id: 2, frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        expect(CaptureGeometry.window(at: CGPoint(x: 50, y: 50), in: [front, back])?.id == 1)
        expect(CaptureGeometry.window(at: CGPoint(x: 300, y: 300), in: [front, back])?.id == 2)
        expect(CaptureGeometry.window(at: CGPoint(x: 900, y: 900), in: [front, back]) == nil)
    }

    func testLoupeRectClipsToImage() {
        expect(CaptureGeometry.loupeRect(centerX: 50, y: 50, radius: 8, imageWidth: 100, imageHeight: 100) == CGRect(x: 42, y: 42, width: 17, height: 17))
        expect(CaptureGeometry.loupeRect(centerX: 2, y: 99, radius: 8, imageWidth: 100, imageHeight: 100) == CGRect(x: 0, y: 91, width: 11, height: 9))
        expect(CaptureGeometry.loupeRect(centerX: 500, y: 5, radius: 8, imageWidth: 100, imageHeight: 100) == .zero)
    }

    func testFileNames() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_797_872_645)       // 2026-12-21 17:04:05 UTC
        let name = CaptureGeometry.screenshotFileName(date: date, ext: "png", calendar: cal)
        expect(name == "Screenshot 2026-12-21 at 17.04.05.png")
        expect(CaptureGeometry.uniqueName(name, exists: { _ in false }) == name)
        let taken: Set = [name, "Screenshot 2026-12-21 at 17.04.05 2.png"]
        expect(CaptureGeometry.uniqueName(name, exists: { taken.contains($0) }) == "Screenshot 2026-12-21 at 17.04.05 3.png")
        expect(CaptureGeometry.uniqueName("a", exists: { $0 == "a" }) == "a 2")
        expect(CaptureGeometry.hex(r: 255, g: 0, b: 10) == "#FF000A")
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension CaptureGeometryTests: Suite {
    static var tests: [Test<CaptureGeometryTests>] { [
        ("testDragRectModes", CaptureGeometryTests.testDragRectModes),
        ("testSquareStaysSquareInsideBounds", CaptureGeometryTests.testSquareStaysSquareInsideBounds),
        ("testClampAndSnap", CaptureGeometryTests.testClampAndSnap),
        ("testFlipIsItsOwnInverse", CaptureGeometryTests.testFlipIsItsOwnInverse),
        ("testPixelRectRetinaAndOtherDisplays", CaptureGeometryTests.testPixelRectRetinaAndOtherDisplays),
        ("testPixelRectNeverEmptyOrOutside", CaptureGeometryTests.testPixelRectNeverEmptyOrOutside),
        ("testNudgeStaysInside", CaptureGeometryTests.testNudgeStaysInside),
        ("testHandlesAndResize", CaptureGeometryTests.testHandlesAndResize),
        ("testToolbarPlacement", CaptureGeometryTests.testToolbarPlacement),
        ("testWindowPickingIsFrontmost", CaptureGeometryTests.testWindowPickingIsFrontmost),
        ("testLoupeRectClipsToImage", CaptureGeometryTests.testLoupeRectClipsToImage),
        ("testFileNames", CaptureGeometryTests.testFileNames),
    ] }
}
