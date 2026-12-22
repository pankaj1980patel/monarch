import CoreGraphics
import Foundation
import MonarchCore

/// A thumb resting on the trackpad must not change what a swipe is.
struct ThumbRejectionTests {
    typealias Frame = [(Int32, Float, Float)]
    let thumb: (Int32, Float, Float) = (9, 0.15, 0.08)                // low on the trackpad, not moving

    /// Swipe frames: `fingers` fingers moving by (dx, dy) in `steps` steps, plus the resting thumb.
    func swipe(_ fingers: Int, dx: Float, dy: Float, steps: Int = 8, withThumb: Bool = true, thumbMoves: Bool = false) -> [Frame] {
        (0...steps).map { k in
            let t = Float(k) / Float(steps)
            var f: Frame = (0..<fingers).map { (Int32($0 + 1), 0.35 + Float($0) * 0.1 + dx * t, 0.45 + dy * t) }
            if withThumb { f.append((thumb.0, thumb.1 + (thumbMoves ? dx * t : 0), thumb.2 + (thumbMoves ? dy * t : 0))) }
            return f
        } + [[]]                                                        // lift
    }

    func run(_ frames: [Frame], config: GestureConfig = GestureConfig()) -> [GestureOutput] {
        var r = GestureRecognizer(config: config)
        var out: [GestureOutput] = []
        for (i, f) in frames.enumerated() {
            let pts = f.map { TouchPoint(id: $0.0, x: $0.1, y: $0.2) }
            let o = pts.withUnsafeBufferPointer { r.process($0, time: Double(i) * 0.01) }
            if !o.isEmpty { out.append(o) }
        }
        return out
    }

    func testThumbPlusTwoFingersIsAScroll() {
        // Two-finger scroll with a resting thumb: three touches, but no three-finger gesture.
        let o = run(swipe(2, dx: 0, dy: 0.2))
        expect(o.allSatisfy { $0.locked == nil && $0.crossed == nil && $0.ended == nil })
    }

    func testThumbPlusThreeFingersIsAThreeFingerSwipe() {
        // Four touches; the resting one is the thumb: a three-finger swipe up (overview), not four.
        let o = run(swipe(3, dx: 0, dy: 0.2))
        let locked = o.compactMap(\.locked).first
        expect(locked?.fingers == 3 && locked?.axis == .vertical && locked!.displacement > 0)
        expect(o.compactMap(\.ended).first?.fingers == 3)
    }

    func testThumbPlusThreeFingersHorizontal() {
        let o = run(swipe(3, dx: -0.2, dy: 0))
        expect(o.compactMap(\.locked).first.map { $0.fingers == 3 && $0.axis == .horizontal } == true)
    }

    func testFourMovingFingersStayFour() {
        // No false rejection: a real four-finger swipe (all moving) is still four fingers.
        let o = run(swipe(4, dx: 0.2, dy: 0, withThumb: false))
        expect(o.compactMap(\.locked).first?.fingers == 4)
    }

    func testAThumbThatSwipesCounts() {
        // Thumb used as one of the swiping fingers: it moves with them, so it counts.
        let o = run(swipe(2, dx: 0, dy: 0.2, thumbMoves: true))
        expect(o.compactMap(\.locked).first?.fingers == 3)
    }

    func testTurnedOffCountsTheThumb() {
        var c = GestureConfig(); c.thumbRejection = false
        let o = run(swipe(3, dx: 0, dy: 0.2), config: c)
        expect(o.compactMap(\.locked).first?.fingers == 4)              // the old behaviour
    }

    func testSettingDecodesAndDefaultsOn() throws {
        expect(GestureConfig().thumbRejection)
        let off = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbRejection": false}"#.utf8))
        expect(!off.thumbRejection)
        let old = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"threeFinger": 0.07}"#.utf8))
        expect(old.thumbRejection)                                     // configs from before: on
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ThumbRejectionTests: Suite {
    static var tests: [Test<ThumbRejectionTests>] { [
        ("testThumbPlusTwoFingersIsAScroll", ThumbRejectionTests.testThumbPlusTwoFingersIsAScroll),
        ("testThumbPlusThreeFingersIsAThreeFingerSwipe", ThumbRejectionTests.testThumbPlusThreeFingersIsAThreeFingerSwipe),
        ("testThumbPlusThreeFingersHorizontal", ThumbRejectionTests.testThumbPlusThreeFingersHorizontal),
        ("testFourMovingFingersStayFour", ThumbRejectionTests.testFourMovingFingersStayFour),
        ("testAThumbThatSwipesCounts", ThumbRejectionTests.testAThumbThatSwipesCounts),
        ("testTurnedOffCountsTheThumb", ThumbRejectionTests.testTurnedOffCountsTheThumb),
        ("testSettingDecodesAndDefaultsOn", ThumbRejectionTests.testSettingDecodesAndDefaultsOn),
    ] }
}

/// Which side of the trackpad a resting thumb is looked for on (right- or left-handed).
struct ThumbAreaTests {
    typealias C = MotionConsensusTests.Contact
    let t = MotionConsensusTests()

    func config(_ area: GestureConfig.ThumbArea, width: Double = 1.0 / 3) -> GestureConfig {
        var c = GestureConfig(); c.thumbArea = area; c.thumbAreaWidth = width
        return c
    }

    func testDefaultIsLeftThird() {
        let c = GestureConfig()
        expect(c.thumbArea == .left && close(c.thumbAreaWidth, 1.0 / 3))
        expect(c.inThumbArea(0.2) && !c.inThumbArea(0.5) && !c.inThumbArea(0.9))
    }

    func testRightAreaForLeftHanded() {
        let c = config(.right)
        expect(c.inThumbArea(0.9) && !c.inThumbArea(0.1))
        // Left-handed: the thumb rests on the right, the fingers swipe to its left.
        let thumbRight = t.fingers(3, dy: 0.01, x: 0.3) + [C(id: 9, x: 0.92, y: 0.1)]
        expect(t.lockedFingers(t.run(thumbRight, config: c)) == 3)
        // A thumb on the left (not in a corner) now counts as a finger.
        let thumbLeft = t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.08, y: 0.5)]
        expect(t.lockedFingers(t.run(thumbLeft, frames: 24, config: c)) == 4)
    }

    func testBothSides() {
        let c = config(.both, width: 0.25)
        expect(c.inThumbArea(0.1) && c.inThumbArea(0.9) && !c.inThumbArea(0.5) && !c.inThumbArea(0.3))
        for x: Float in [0.08, 0.92] {
            expect(t.lockedFingers(t.run(t.fingers(3, dy: 0.01, x: 0.4) + [C(id: 9, x: x, y: 0.1)], config: c)) == 3)
        }
    }

    func testAnywhere() {
        let c = config(.anywhere)
        expect(t.lockedFingers(t.run(t.fingers(3, dy: 0.01, x: 0.2) + [C(id: 9, x: 0.6, y: 0.9)], config: c)) == 3)
    }

    func testWidth() {
        let narrow = config(.left, width: 0.15)
        expect(narrow.inThumbArea(0.1) && !narrow.inThumbArea(0.2))
    }

    func testDecodingAndValidation() throws {
        let g = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbArea": "right", "thumbAreaWidth": 0.25}"#.utf8))
        expect(g.thumbArea == .right && g.thumbAreaWidth == 0.25)
        let old = try JSONDecoder().decode(GestureConfig.self, from: Data("{}".utf8))
        expect(old.thumbArea == .left)                          // configs from before: left third
        var c = AppConfiguration(); var bad = GestureConfig(); bad.thumbAreaWidth = 0.05; c.gestures = bad
        expect(c.validate().contains { $0.contains("thumbAreaWidth") })
        // A typo falls back to the default word, keeping the other settings (and the rest of the file).
        let typo = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbArea": "middle", "appExpose": "Monarch", "trigger": "lift", "thumbCorners": ["topLeft", "top"]}"#.utf8))
        expect(typo.thumbArea == .left && typo.appExpose == .monarch && typo.trigger == .lift && typo.thumbCorners == [.topLeft])
        let allTypos = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorners": ["top", "bottom"]}"#.utf8))
        expect(allTypos.thumbCorners == nil)                                 // falls back to thumbArea
        let empty = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorners": []}"#.utf8))
        expect(empty.thumbCorners == [])                                     // written empty: stays empty
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ThumbAreaTests: Suite {
    static var tests: [Test<ThumbAreaTests>] { [
        ("testDefaultIsLeftThird", ThumbAreaTests.testDefaultIsLeftThird),
        ("testRightAreaForLeftHanded", ThumbAreaTests.testRightAreaForLeftHanded),
        ("testBothSides", ThumbAreaTests.testBothSides),
        ("testAnywhere", ThumbAreaTests.testAnywhere),
        ("testWidth", ThumbAreaTests.testWidth),
        ("testDecodingAndValidation", ThumbAreaTests.testDecodingAndValidation),
    ] }
}

/// A contact in a corner of the thumb area is a resting thumb, however it moves.
struct ThumbCornerTests {
    typealias C = MotionConsensusTests.Contact
    let t = MotionConsensusTests()

    func testCornerThumbMovingWithTheFingersIsLeftOut() {
        // Top-left and bottom-left; the thumb drags along with the hand (same direction and
        // distance), which motion alone would take for a fourth finger.
        for y: Float in [0.95, 0.05] {
            let o = t.run(t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.05, y: y, dy: 0.01)])
            expect(t.lockedFingers(o) == 3)
        }
    }

    func testCornerThumbPlusTwoFingersIsAScroll() {
        // All three move together, but one is the corner thumb: two fingers, no gesture.
        let o = t.run([C(id: 1, x: 0.5, y: 0.5, dy: 0.01), C(id: 2, x: 0.6, y: 0.5, dy: 0.01),
                       C(id: 9, x: 0.05, y: 0.95, dy: 0.01)], frames: 24)
        expect(o.allSatisfy { $0.locked == nil })
    }

    func testCornerFollowsTheThumbArea() {
        var c = GestureConfig()
        expect(c.inThumbCorner(0.05, 0.95) && c.inThumbCorner(0.1, 0.05))
        expect(c.inThumbCorner(0.95, 0.05))                                  // bottom-right too
        expect(!c.inThumbCorner(0.95, 0.95) && !c.inThumbCorner(0.05, 0.5) && !c.inThumbCorner(0.2, 0.95))
        expect(c.effectiveThumbCorners == [.topLeft, .bottomLeft, .bottomRight])
        c.thumbArea = .right
        expect(c.inThumbCorner(0.95, 0.95) && c.inThumbCorner(0.05, 0.05) && !c.inThumbCorner(0.05, 0.95))
        c.thumbArea = .both
        expect(c.inThumbCorner(0.95, 0.05) && c.inThumbCorner(0.05, 0.05))
        c.thumbCorner = 0
        expect(!c.inThumbCorner(0.01, 0.01))
    }

    func testBottomRightContactIsLeftOut() {
        // Right-handed default: something resting bottom-right (palm, other hand) moving along.
        let o = t.run(t.fingers(3, dy: 0.01, x: 0.4) + [C(id: 9, x: 0.95, y: 0.05, dy: 0.01)])
        expect(t.lockedFingers(o) == 3)
    }

    func testChosenCorners() throws {
        let g = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorners": ["topLeft", "bottomRight"]}"#.utf8))
        expect(g.effectiveThumbCorners == [.topLeft, .bottomRight])
        expect(g.inThumbCorner(0.05, 0.95) && g.inThumbCorner(0.95, 0.05) && !g.inThumbCorner(0.05, 0.05))
        var none = GestureConfig(); none.thumbCorners = []
        expect(!none.inThumbCorner(0.05, 0.95))
        expect(GestureConfig().thumbCorners == nil)                         // default: from thumbArea
    }

    func testCornersOffCountsAMovingCornerContact() {
        var c = GestureConfig(); c.thumbCorner = 0
        let o = t.run(t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.05, y: 0.95, dy: 0.01)], config: c)
        expect(t.lockedFingers(o) == 4)
    }

    func testOffWithThumbRejectionOff() {
        var c = GestureConfig(); c.thumbRejection = false
        let o = t.run(t.fingers(3, dy: 0.01, x: 0.45) + [C(id: 9, x: 0.05, y: 0.95, dy: 0.01)], config: c)
        expect(t.lockedFingers(o) == 4)
    }

    func testDecodingAndValidation() throws {
        expect(close(GestureConfig().thumbCorner, 0.15))
        let g = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"thumbCorner": 0.2}"#.utf8))
        expect(close(g.thumbCorner, 0.2))
        var c = AppConfiguration(); var bad = GestureConfig(); bad.thumbCorner = 0.6; c.gestures = bad
        expect(c.validate().contains { $0.contains("thumbCorner") })
        expect(c.withDefaultsForOutOfRange().gestures?.thumbCorner == GestureConfig().thumbCorner)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ThumbCornerTests: Suite {
    static var tests: [Test<ThumbCornerTests>] { [
        ("testCornerThumbMovingWithTheFingersIsLeftOut", ThumbCornerTests.testCornerThumbMovingWithTheFingersIsLeftOut),
        ("testCornerThumbPlusTwoFingersIsAScroll", ThumbCornerTests.testCornerThumbPlusTwoFingersIsAScroll),
        ("testCornerFollowsTheThumbArea", ThumbCornerTests.testCornerFollowsTheThumbArea),
        ("testBottomRightContactIsLeftOut", ThumbCornerTests.testBottomRightContactIsLeftOut),
        ("testChosenCorners", ThumbCornerTests.testChosenCorners),
        ("testCornersOffCountsAMovingCornerContact", ThumbCornerTests.testCornersOffCountsAMovingCornerContact),
        ("testOffWithThumbRejectionOff", ThumbCornerTests.testOffWithThumbRejectionOff),
        ("testDecodingAndValidation", ThumbCornerTests.testDecodingAndValidation),
    ] }
}

/// Cases from the thumb-detection design review. Frames are 8 ms apart, like a trackpad.
struct MotionConsensusTests {
    /// One contact: where it lands, how far it moves per frame, when it starts moving and
    /// when it lifts (frame numbers; nil = stays down until everything lifts).
    struct Contact {
        var id: Int32, x: Float, y: Float
        var dx: Float = 0, dy: Float = 0
        var moveFrom = 0, liftAt: Int? = nil, landAt = 0
    }

    func run(_ contacts: [Contact], frames: Int = 16, config: GestureConfig = GestureConfig()) -> [GestureOutput] {
        var r = GestureRecognizer(config: config)
        var out: [GestureOutput] = []
        for f in 0...frames {
            let pts: [TouchPoint] = f == frames ? [] : contacts.compactMap { c in
                guard f >= c.landAt, c.liftAt.map({ f < $0 }) ?? true else { return nil }
                let k = Float(max(0, f - c.moveFrom))
                return TouchPoint(id: c.id, x: c.x + c.dx * k, y: c.y + c.dy * k)
            }
            let o = pts.withUnsafeBufferPointer { r.process($0, time: Double(f) * 0.008) }
            if !o.isEmpty { out.append(o) }
        }
        return out
    }
    func fingers(_ n: Int, dx: Float = 0, dy: Float = 0, x: Float = 0.4) -> [Contact] {
        (0..<n).map { Contact(id: Int32($0 + 1), x: x + Float($0) * 0.08, y: 0.5, dx: dx, dy: dy) }
    }
    func lockedFingers(_ o: [GestureOutput]) -> Int? { o.compactMap(\.locked).first?.fingers }

    func testThumbAnywhereInLeftThirdGivesThreeFingers() {
        // Top-left, middle-left, bottom-left, and just inside the left third.
        for (x, y) in [(0.05, 0.95), (0.05, 0.5), (0.05, 0.05), (0.3, 0.1)] as [(Float, Float)] {
            let o = run(fingers(3, dy: 0.01, x: 0.45) + [Contact(id: 9, x: x, y: y)])
            expect(lockedFingers(o) == 3)
        }
    }

    func testRestingContactOutsideLeftThirdIsAFinger() {
        // Thumb detection is only in the left third (and the corners): a still contact elsewhere
        // counts. Top-right isn't a thumb corner for a right-handed setup.
        for (x, y) in [(0.95, 0.95), (0.95, 0.5), (0.5, 0.05), (0.34, 0.5)] as [(Float, Float)] {
            let o = run(fingers(3, dy: 0.01, x: 0.45) + [Contact(id: 9, x: x, y: y)], frames: 24)
            expect(lockedFingers(o) == 4)
        }
    }

    func testTwoFingersPlusContactOnTheRightIsThreeFingers() {
        // Without a contact in the left third, nothing is left out (as with thumbRejection off).
        let o = run([Contact(id: 1, x: 0.5, y: 0.5, dy: 0.01), Contact(id: 2, x: 0.6, y: 0.5, dy: 0.01),
                     Contact(id: 9, x: 0.9, y: 0.5)], frames: 24)
        expect(lockedFingers(o) == 3)
    }

    func testFourFingersPlusContactOnTheRightCancels() {
        let o = run(fingers(4, dx: -0.01, x: 0.4) + [Contact(id: 9, x: 0.95, y: 0.5)])
        expect(o.allSatisfy { $0.locked == nil })
    }

    func testFourFingersPlusThumbIsFour() {
        let o = run(fingers(4, dx: -0.01, x: 0.3) + [Contact(id: 9, x: 0.1, y: 0.1)])
        expect(lockedFingers(o) == 4 && o.compactMap(\.locked).first?.axis == .horizontal)
    }

    func testFiveMovingFingersCancel() {
        let o = run(fingers(5, dy: 0.01, x: 0.2))
        expect(o.allSatisfy { $0.locked == nil })
    }

    func testAllStillDoesNothing() {
        let o = run(fingers(3) + [Contact(id: 9, x: 0.1, y: 0.1)])
        expect(o.allSatisfy { $0.locked == nil && $0.ended == nil })
    }

    func testPinchIsNotASwipe() {
        // Fingers moving toward each other: no group moves together.
        let o = run([Contact(id: 1, x: 0.3, y: 0.5, dx: 0.01), Contact(id: 2, x: 0.7, y: 0.5, dx: -0.01),
                     Contact(id: 3, x: 0.5, y: 0.3, dy: 0.01), Contact(id: 4, x: 0.5, y: 0.7, dy: -0.01)])
        expect(o.allSatisfy { $0.locked == nil })
    }

    func testThumbDriftingWithTheHandIsLeftOut() {
        // The thumb moves a little (13% of the fingers) in the same direction.
        let o = run(fingers(3, dy: 0.01) + [Contact(id: 9, x: 0.1, y: 0.1, dy: 0.0013)])
        expect(lockedFingers(o) == 3)
    }

    func testThumbDraggingSidewaysIsLeftOut() {
        let o = run(fingers(3, dy: 0.01) + [Contact(id: 9, x: 0.1, y: 0.1, dx: 0.008)])
        expect(lockedFingers(o) == 3 && o.compactMap(\.locked).first?.axis == .vertical)
    }

    func testLateStartingFourthFingerStillCounts() {
        // A real four-finger swipe whose last finger starts moving two frames (16 ms) late.
        var c = fingers(4, dx: 0.01, x: 0.3)
        c[3].moveFrom = 2
        expect(lockedFingers(run(c)) == 4)
    }

    func testSlowSwipeStillLocks() {
        // Slow is fine: what matters is moving together, not speed.
        let o = run(fingers(3, dy: 0.0025) + [Contact(id: 9, x: 0.1, y: 0.9)], frames: 40)
        expect(lockedFingers(o) == 3)
    }

    func testThumbLiftingMidGestureCausesNoJump() {
        let o = run(fingers(3, dy: 0.01) + [Contact(id: 9, x: 0.1, y: 0.1, liftAt: 8)])
        let crossings = o.compactMap { $0.crossed ?? $0.ended }
        expect(lockedFingers(o) == 3)
        expect(crossings.allSatisfy { $0.displacement > 0 })
        // The final displacement is the fingers' own travel (15 frames × 0.01).
        expect(close(o.compactMap(\.ended).first?.displacement ?? 0, 0.15, 0.002))
    }

    func testThumbLandingAfterLockIsIgnored() {
        let o = run(fingers(3, dy: 0.01) + [Contact(id: 9, x: 0.1, y: 0.1, landAt: 9)])
        expect(lockedFingers(o) == 3 && o.compactMap(\.ended).first?.fingers == 3)
    }

    func testGestureEndsWhenItsFingersLiftEvenWithThumbDown() {
        // Fingers lift at frame 10; the thumb stays until the end. The gesture must end then,
        // not when the thumb finally lifts (it held the overview open before).
        var c = fingers(3, dy: 0.01)
        for i in c.indices { c[i].liftAt = 10 }
        c.append(Contact(id: 9, x: 0.1, y: 0.1))
        var r = GestureRecognizer(config: GestureConfig())
        var endedAt: Int?, liftedAt: Int?
        for f in 0...16 {
            let pts: [TouchPoint] = f == 16 ? [] : c.compactMap { k in
                guard k.liftAt.map({ f < $0 }) ?? true else { return nil }
                return TouchPoint(id: k.id, x: k.x + k.dx * Float(f), y: k.y + k.dy * Float(f))
            }
            let o = pts.withUnsafeBufferPointer { r.process($0, time: Double(f) * 0.008) }
            if o.ended != nil { endedAt = f }
            if o.lifted { liftedAt = liftedAt ?? f }
        }
        expect(endedAt == 10 && liftedAt == 10)
    }

    func testDroppedFramesRestartTheMeasurement() {
        var r = GestureRecognizer(config: GestureConfig())
        let a = fingers(3).map { TouchPoint(id: $0.id, x: $0.x, y: $0.y) }
        let b = fingers(3).map { TouchPoint(id: $0.id, x: $0.x, y: $0.y + 0.05) }
        _ = a.withUnsafeBufferPointer { r.process($0, time: 0) }
        // 0.3 s later (frames were dropped): the jump isn't taken as movement.
        let o = b.withUnsafeBufferPointer { r.process($0, time: 0.3) }
        expect(o.locked == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension MotionConsensusTests: Suite {
    static var tests: [Test<MotionConsensusTests>] { [
        ("testThumbAnywhereInLeftThirdGivesThreeFingers", MotionConsensusTests.testThumbAnywhereInLeftThirdGivesThreeFingers),
        ("testRestingContactOutsideLeftThirdIsAFinger", MotionConsensusTests.testRestingContactOutsideLeftThirdIsAFinger),
        ("testTwoFingersPlusContactOnTheRightIsThreeFingers", MotionConsensusTests.testTwoFingersPlusContactOnTheRightIsThreeFingers),
        ("testFourFingersPlusContactOnTheRightCancels", MotionConsensusTests.testFourFingersPlusContactOnTheRightCancels),
        ("testFourFingersPlusThumbIsFour", MotionConsensusTests.testFourFingersPlusThumbIsFour),
        ("testFiveMovingFingersCancel", MotionConsensusTests.testFiveMovingFingersCancel),
        ("testAllStillDoesNothing", MotionConsensusTests.testAllStillDoesNothing),
        ("testPinchIsNotASwipe", MotionConsensusTests.testPinchIsNotASwipe),
        ("testThumbDriftingWithTheHandIsLeftOut", MotionConsensusTests.testThumbDriftingWithTheHandIsLeftOut),
        ("testThumbDraggingSidewaysIsLeftOut", MotionConsensusTests.testThumbDraggingSidewaysIsLeftOut),
        ("testLateStartingFourthFingerStillCounts", MotionConsensusTests.testLateStartingFourthFingerStillCounts),
        ("testSlowSwipeStillLocks", MotionConsensusTests.testSlowSwipeStillLocks),
        ("testThumbLiftingMidGestureCausesNoJump", MotionConsensusTests.testThumbLiftingMidGestureCausesNoJump),
        ("testThumbLandingAfterLockIsIgnored", MotionConsensusTests.testThumbLandingAfterLockIsIgnored),
        ("testGestureEndsWhenItsFingersLiftEvenWithThumbDown", MotionConsensusTests.testGestureEndsWhenItsFingersLiftEvenWithThumbDown),
        ("testDroppedFramesRestartTheMeasurement", MotionConsensusTests.testDroppedFramesRestartTheMeasurement),
    ] }
}
