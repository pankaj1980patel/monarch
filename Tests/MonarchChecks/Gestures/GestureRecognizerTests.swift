import CoreGraphics
import Foundation
import MonarchCore

struct GestureTests {
    typealias Frame = [(Int32, Float, Float)]
    /// Feeds frames 10 ms apart; returns every non-empty output.
    func run(_ r: inout GestureRecognizer, _ frames: [Frame], start: Double = 0, step: Double = 0.01) -> [GestureOutput] {
        var out: [GestureOutput] = []
        for (i, f) in frames.enumerated() {
            let pts = f.map { TouchPoint(id: $0.0, x: $0.1, y: $0.2) }
            let o = pts.withUnsafeBufferPointer { r.process($0, time: start + Double(i) * step) }
            if !o.isEmpty { out.append(o) }
        }
        return out
    }
    func three(_ dx: Float, _ dy: Float, ids: [Int32] = [1, 2, 3]) -> Frame {
        ids.enumerated().map { ($0.element, 0.3 + Float($0.offset) * 0.1 + dx, 0.5 + dy) }
    }
    func four(_ dx: Float, _ dy: Float = 0) -> Frame { (1...4).map { (Int32($0), 0.2 + Float($0) * 0.1 + dx, 0.5 + dy) } }
    func count(_ o: [GestureOutput], _ k: KeyPath<GestureOutput, SwipeSample?>) -> Int { o.filter { $0[keyPath: k] != nil }.count }

    func testSwipeUpLocksCrossesEndsOnce() {
        var r = GestureRecognizer(config: GestureConfig())                  // 3f threshold 0.07
        let o = run(&r, [three(0, 0), three(0, 0.03), three(0, 0.08), three(0, 0.2), three(0, 0.25), []])
        expect(o.filter(\.began).count == 1 && o.filter(\.lifted).count == 1)
        expect(count(o, \.locked) == 1 && count(o, \.crossed) == 1 && count(o, \.ended) == 1)
        let e = o.compactMap(\.ended).first
        expect(e?.fingers == 3 && e?.direction == .up && (e?.distance ?? 0) >= 0.2)
        expect((e?.velocity ?? 0) > 1)                                        // moving fast at release
        expect(o.last?.lifted == true && o.last?.ended != nil)                // ended and lifted together
    }

    func testDirectionLockSurvivesWobbleAndReversal() {
        var r = GestureRecognizer(config: GestureConfig())
        // Locks vertical, then drifts sideways a lot: still a vertical gesture.
        let o = run(&r, [three(0, 0), three(0, 0.03), three(0.15, 0.04), three(0.3, 0.05), []])
        expect(o.compactMap(\.locked).first?.axis == .vertical)
        expect(o.compactMap(\.ended).first?.axis == .vertical)
        // Reversing after the lock keeps the axis; displacement can go negative.
        var r2 = GestureRecognizer(config: GestureConfig())
        let o2 = run(&r2, [three(0, 0), three(0, 0.03), three(0, -0.1), []])
        expect(o2.compactMap(\.ended).first?.direction == .down)
    }

    func testFourFingerHorizontalAndDiagonalRejected() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = run(&r, [four(0), four(-0.05), four(-0.11), []])
        let c = o.compactMap(\.crossed).first
        expect(c?.fingers == 4 && c?.direction == .left)
        // 45° diagonal: never locks, even with ratio 1 in the config.
        var cfg = GestureConfig(); cfg.ratio = 1
        var r2 = GestureRecognizer(config: cfg)
        let o2 = run(&r2, [three(0, 0), three(0.1, 0.1), three(0.2, 0.2), []])
        expect(count(o2, \.locked) == 0 && o2.count == 2)                    // began, lifted
    }

    func testPartialLiftsAndFingerChanges() {
        var r = GestureRecognizer(config: GestureConfig())
        // Two-finger scroll: nothing at all.
        expect(run(&r, [[(1, 0.4, 0.5), (2, 0.5, 0.5)], [(1, 0.4, 0.9), (2, 0.5, 0.9)], []]).isEmpty)
        // A third finger landing late restarts measuring from where it landed.
        let o = run(&r, [[(1, 0.4, 0.5), (2, 0.5, 0.5)], three(0, 0.05), three(0, 0.09), three(0, 0.2), []])
        expect((o.compactMap(\.ended).first?.distance ?? 0) < 0.16)
        // After the lock, one finger lifting early doesn't change the gesture or end it.
        var r2 = GestureRecognizer(config: GestureConfig())
        let o2 = run(&r2, [three(0, 0), three(0, 0.03), three(0, 0.1), [(1, 0.3, 0.6), (2, 0.4, 0.6)], [(1, 0.3, 0.65)], []])
        expect(count(o2, \.ended) == 1 && o2.compactMap(\.ended).first?.fingers == 3)
        // Before the lock, a 4th finger turns a 3-finger start into a 4-finger gesture.
        var r3 = GestureRecognizer(config: GestureConfig())
        let o3 = run(&r3, [three(0, 0), four(0), four(-0.05), four(-0.12), []])
        expect(o3.compactMap(\.locked).first?.fingers == 4)
    }

    func testFiveFingersCancelAndResetRecovers() {
        var r = GestureRecognizer(config: GestureConfig())
        let five: Frame = (1...5).map { (Int32($0), 0.1 + Float($0) * 0.1, 0.5) }
        let o = run(&r, [five, five.map { ($0.0, $0.1, $0.2 + 0.2) }, []])
        expect(count(o, \.locked) == 0 && o.filter(\.lifted).count == 1)
        // reset() mid-gesture reports lifted once, then the next gesture works normally.
        var r2 = GestureRecognizer(config: GestureConfig())
        _ = run(&r2, [three(0, 0), three(0, 0.05)])
        expect(r2.reset().lifted)
        expect(!r2.reset().lifted)
        let o2 = run(&r2, [three(0, 0), three(0, 0.03), three(0, 0.1), []], start: 5)
        expect(count(o2, \.ended) == 1)
    }

    func testRepeatedGesturesEachActOnce() {
        var r = GestureRecognizer(config: GestureConfig())
        var crossed = 0, ended = 0
        for k in 0..<5 {
            let o = run(&r, [four(0), four(-0.05), four(-0.12), four(-0.2), []], start: Double(k))
            crossed += count(o, \.crossed); ended += count(o, \.ended)
        }
        expect(crossed == 5 && ended == 5)
    }

    func testSlowSwipeHasLowVelocity() {
        var r = GestureRecognizer(config: GestureConfig())
        let frames = (0...40).map { three(0, Float($0) * 0.004) } + [three(0, 0.16), three(0, 0.16), three(0, 0.16), three(0, 0.16), three(0, 0.16), three(0, 0.16), three(0, 0.16), three(0, 0.16), three(0, 0.16), []]
        let e = run(&r, frames).compactMap(\.ended).first
        expect(e != nil && abs(e!.velocity) < 0.2)                           // held still before lifting
    }

    func testInteractiveDecision() {
        expect(InteractiveDecision.complete(progress: 0.6, velocity: 0))
        expect(!InteractiveDecision.complete(progress: 0.4, velocity: 0))
        expect(InteractiveDecision.complete(progress: 0.2, velocity: 3))      // flick
        expect(!InteractiveDecision.complete(progress: 0.8, velocity: -3))    // flick back
    }

    func testConfigDecoding() throws {
        let g = GestureConfig()
        expect(g.trigger == .swipe && g.threeFinger == 0.07 && g.fourFinger == 0.10 && g.clickGuard == 0.35)
        // A config without the new keys keeps its values and gets defaults for the rest.
        let old = try JSONDecoder().decode(GestureConfig.self, from: Data(#"{"threeFinger":0.02,"trigger":"lift"}"#.utf8))
        expect(old.threeFinger == 0.02 && old.trigger == .lift && old.lockDistance == 0.012 && old.overviewTravel == 0.18)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension GestureTests: Suite {
    static var tests: [Test<GestureTests>] { [
        ("testSwipeUpLocksCrossesEndsOnce", GestureTests.testSwipeUpLocksCrossesEndsOnce),
        ("testDirectionLockSurvivesWobbleAndReversal", GestureTests.testDirectionLockSurvivesWobbleAndReversal),
        ("testFourFingerHorizontalAndDiagonalRejected", GestureTests.testFourFingerHorizontalAndDiagonalRejected),
        ("testPartialLiftsAndFingerChanges", GestureTests.testPartialLiftsAndFingerChanges),
        ("testFiveFingersCancelAndResetRecovers", GestureTests.testFiveFingersCancelAndResetRecovers),
        ("testRepeatedGesturesEachActOnce", GestureTests.testRepeatedGesturesEachActOnce),
        ("testSlowSwipeHasLowVelocity", GestureTests.testSlowSwipeHasLowVelocity),
        ("testInteractiveDecision", GestureTests.testInteractiveDecision),
        ("testConfigDecoding", GestureTests.testConfigDecoding),
    ] }
}

struct GestureRegressionTests {
    typealias Frame = [(Int32, Float, Float)]
    func feed(_ r: inout GestureRecognizer, _ frames: [Frame], start: Double = 0, step: Double = 0.01) -> [GestureOutput] {
        var out: [GestureOutput] = []
        for (i, f) in frames.enumerated() {
            let pts = f.map { TouchPoint(id: $0.0, x: $0.1, y: $0.2) }
            let o = pts.withUnsafeBufferPointer { r.process($0, time: start + Double(i) * step) }
            if !o.isEmpty { out.append(o) }
        }
        return out
    }
    func fingers(_ n: Int, _ dx: Float, _ dy: Float, ids: [Int32]? = nil) -> Frame {
        (0..<n).map { (ids?[$0] ?? Int32($0 + 1), 0.2 + Float($0) * 0.1 + dx, 0.5 + dy) }
    }
    func n(_ o: [GestureOutput], _ k: KeyPath<GestureOutput, SwipeSample?>) -> Int { o.filter { $0[keyPath: k] != nil }.count }

    func testMinimumLockRatioFloor() {
        expect(GestureRecognizer.minimumLockRatio == 1.2)
        var cfg = GestureConfig(); cfg.ratio = 1
        // dx 0.02 / dy 0.018: only 1.11x, below the 1.2 floor even though config says 1.
        var r = GestureRecognizer(config: cfg)
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0.02, 0.018)])
        expect(n(o, \.locked) == 0)
        expect(r.current == nil)
        // dx 0.03 / dy 0.018: 1.67x, locks horizontal.
        var r2 = GestureRecognizer(config: cfg)
        let o2 = feed(&r2, [fingers(3, 0, 0), fingers(3, 0.03, 0.018)])
        expect(o2.compactMap(\.locked).first?.axis == .horizontal)
        // A ratio above the floor is honoured: 1.67x does not satisfy ratio 2.
        var cfg2 = GestureConfig(); cfg2.ratio = 2
        var r3 = GestureRecognizer(config: cfg2)
        expect(n(feed(&r3, [fingers(3, 0, 0), fingers(3, 0.03, 0.018)]), \.locked) == 0)
        // Exact diagonal never locks, whatever the ratio.
        cfg.ratio = 0.5
        var r4 = GestureRecognizer(config: cfg)
        expect(n(feed(&r4, [fingers(3, 0, 0), fingers(3, 0.05, 0.05)]), \.locked) == 0)
    }

    func testLockDistanceThreshold() {
        var r = GestureRecognizer(config: GestureConfig())          // lockDistance 0.012
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0.011, 0)])
        expect(n(o, \.locked) == 0 && r.current == nil)
        // (Frames keep coming every few ms while fingers are down; a longer gap restarts.)
        let o2 = feed(&r, [fingers(3, 0.013, 0)], start: 0.02)
        expect(n(o2, \.locked) == 1 && r.current?.axis == .horizontal)
        var cfg = GestureConfig(); cfg.lockDistance = 0.05
        var r2 = GestureRecognizer(config: cfg)
        expect(n(feed(&r2, [fingers(3, 0, 0), fingers(3, 0.04, 0)]), \.locked) == 0)
        expect(n(feed(&r2, [fingers(3, 0.06, 0)], start: 0.02), \.locked) == 1)
    }

    func testFirstFrameOnlyBaselinesAndBegins() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(3, 0, 0)])
        expect(o.count == 1 && o[0].began && o[0].locked == nil && !o[0].lifted)
        // Two fingers never begin.
        var r2 = GestureRecognizer(config: GestureConfig())
        expect(feed(&r2, [fingers(2, 0, 0), fingers(2, 0.2, 0)]).isEmpty)
        expect(feed(&r2, [[]], start: 1).isEmpty)                   // lifting 2 fingers: nothing
    }

    func testCrossedOnceAndAtLockWhenJumpIsBig() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0.2, 0), fingers(3, 0.3, 0), fingers(3, 0.4, 0), []])
        expect(n(o, \.locked) == 1 && n(o, \.crossed) == 1 && n(o, \.ended) == 1)
        // The jump already exceeds the threshold, so lock and crossed arrive in the same frame.
        expect(o[1].locked != nil && o[1].crossed != nil)
        // Slow approach: crossed arrives later, in a later frame than locked.
        var r2 = GestureRecognizer(config: GestureConfig())
        let o2 = feed(&r2, [fingers(3, 0, 0), fingers(3, 0.02, 0), fingers(3, 0.05, 0), fingers(3, 0.08, 0), fingers(3, 0.2, 0), []])
        let li = o2.firstIndex { $0.locked != nil }, ci = o2.firstIndex { $0.crossed != nil }
        expect(li != nil && ci != nil && li! < ci!)
        expect(n(o2, \.crossed) == 1)
        // Threshold: 0.06 does not cross for three fingers, 0.08 does.
        var r3 = GestureRecognizer(config: GestureConfig())
        expect(n(feed(&r3, [fingers(3, 0, 0), fingers(3, 0.06, 0)]), \.crossed) == 0)
        expect(n(feed(&r3, [fingers(3, 0.08, 0)], start: 1), \.crossed) == 1)
        // Four fingers need 0.10.
        var r4 = GestureRecognizer(config: GestureConfig())
        expect(n(feed(&r4, [fingers(4, 0, 0), fingers(4, 0.08, 0)]), \.crossed) == 0)
        expect(n(feed(&r4, [fingers(4, 0.11, 0)], start: 1), \.crossed) == 1)
    }

    func testEndedAndLiftedTogetherAndOnlyOnce() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0, 0.1), []])
        let last = o.last
        expect(last?.ended != nil && last?.lifted == true && last?.began == false)
        // More empty frames afterwards produce nothing.
        expect(feed(&r, [[], [], []], start: 1).isEmpty)
        // Lift without a lock: lifted only.
        var r2 = GestureRecognizer(config: GestureConfig())
        let o2 = feed(&r2, [fingers(3, 0, 0), fingers(3, 0.001, 0), []])
        expect(o2.last?.lifted == true && o2.last?.ended == nil)
    }

    func testFiveFingersCancelBeforeLock() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(5, 0, 0), fingers(5, 0, 0.3), fingers(3, 0, 0.3), fingers(3, 0, 0.6), []])
        expect(n(o, \.locked) == 0 && n(o, \.crossed) == 0 && n(o, \.ended) == 0)
        expect(o.filter(\.began).count == 1 && o.filter(\.lifted).count == 1)
        // After lifting, a fresh gesture works again.
        let o2 = feed(&r, [fingers(3, 0, 0), fingers(3, 0, 0.1), []], start: 2)
        expect(n(o2, \.locked) == 1 && n(o2, \.ended) == 1)
    }

    func testFiveFingersAfterLockDoNotCancel() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0, 0.03), fingers(5, 0, 0.1, ids: [1, 2, 3, 4, 5]), []])
        expect(n(o, \.locked) == 1 && n(o, \.ended) == 1)
        expect(o.compactMap(\.ended).first?.direction == .up)
    }

    func testPartialLiftsAfterLockKeepGesture() {
        var r = GestureRecognizer(config: GestureConfig())
        let f2: Frame = [(1, 0.2, 0.5 + 0.12), (2, 0.3, 0.5 + 0.12)]
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0, 0.03), f2, [(1, 0.2, 0.5 + 0.2)], []])
        expect(n(o, \.locked) == 1 && n(o, \.crossed) == 1 && n(o, \.ended) == 1)
        let e = o.compactMap(\.ended).first
        expect(e?.fingers == 3 && e?.direction == .up && close(e?.displacement ?? 0, 0.2, 0.005))
        expect(o.filter(\.lifted).count == 1)
    }

    func testPartialLiftBeforeLockWaitsThenResumes() {
        var r = GestureRecognizer(config: GestureConfig())
        let two: Frame = [(1, 0.2, 0.5), (2, 0.3, 0.5)]
        let o = feed(&r, [fingers(3, 0, 0), two, two, fingers(3, 0.1, 0)])
        // Same finger ids come back: still measured from the original landing point.
        expect(o.compactMap(\.locked).first?.axis == .horizontal)
        expect(close(o.compactMap(\.locked).first?.displacement ?? 0, 0.1, 0.005))
    }

    func testFreshFingerSetBeforeLockRestartsMeasurement() {
        // A fourth finger joins: baseline restarts, so the 4-finger swipe is measured from there.
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0.005, 0), fingers(4, 0.5, 0), fingers(4, 0.6, 0)])
        let l = o.compactMap(\.locked).first
        expect(l?.fingers == 4 && close(l?.displacement ?? 0, 0.1, 0.005))
        // Different ids with the same count also restart.
        var r2 = GestureRecognizer(config: GestureConfig())
        let o2 = feed(&r2, [fingers(3, 0, 0), fingers(3, 0.5, 0, ids: [1, 2, 9])])
        expect(n(o2, \.locked) == 0)
        let o3 = feed(&r2, [fingers(3, 0.6, 0, ids: [1, 2, 9])], start: 0.02)
        expect(close(o3.compactMap(\.locked).first?.displacement ?? 0, 0.1, 0.005))
        // A finger joining after the lock does not change the locked finger count.
        var r3 = GestureRecognizer(config: GestureConfig())
        let o4 = feed(&r3, [fingers(3, 0, 0), fingers(3, 0.05, 0), fingers(4, 0.1, 0), []])
        expect(o4.compactMap(\.ended).first?.fingers == 3 && n(o4, \.locked) == 1)
    }

    func testAspectCorrection() {
        // Equal raw movement on both axes: diagonal on a square pad, no lock.
        var r = GestureRecognizer(config: GestureConfig())
        expect(n(feed(&r, [fingers(3, 0, 0), fingers(3, 0.03, 0.03)]), \.locked) == 0)
        // On a pad twice as wide, the same raw movement is horizontal.
        var wide = GestureRecognizer(config: GestureConfig())
        wide.aspect = (2, 1)
        expect(feed(&wide, [fingers(3, 0, 0), fingers(3, 0.03, 0.03)]).compactMap(\.locked).first?.axis == .horizontal)
        // Tall pad: vertical.
        var tall = GestureRecognizer(config: GestureConfig())
        tall.aspect = (1, 2)
        expect(feed(&tall, [fingers(3, 0, 0), fingers(3, 0.03, 0.03)]).compactMap(\.locked).first?.axis == .vertical)
        // Displacement itself stays in raw trackpad fractions.
        var wide2 = GestureRecognizer(config: GestureConfig())
        wide2.aspect = (2, 1)
        expect(close(feed(&wide2, [fingers(3, 0, 0), fingers(3, 0.03, 0.03)]).compactMap(\.locked).first?.displacement ?? 0, 0.03, 0.001))
    }

    func testVelocitySignsAndEdgeCases() {
        // Left swipe: negative velocity, direction left.
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, -0.03, 0), fingers(3, -0.06, 0), fingers(3, -0.09, 0), []])
        let e = o.compactMap(\.ended).first
        expect(e?.direction == .left && (e?.velocity ?? 0) < 0 && close(e?.velocity ?? 0, -3, 0.05))
        // Down swipe.
        var r2 = GestureRecognizer(config: GestureConfig())
        let o2 = feed(&r2, [fingers(3, 0, 0), fingers(3, 0, -0.03), fingers(3, 0, -0.06), []])
        expect(o2.compactMap(\.ended).first?.direction == .down && (o2.compactMap(\.ended).first?.velocity ?? 0) < 0)
        // Right swipe: positive.
        var r3 = GestureRecognizer(config: GestureConfig())
        let o3 = feed(&r3, [fingers(3, 0, 0), fingers(3, 0.03, 0), fingers(3, 0.06, 0), []])
        expect(o3.compactMap(\.ended).first?.direction == .right && (o3.compactMap(\.ended).first?.velocity ?? 0) > 0)
        // A single sample after lock: velocity 0.
        var r4 = GestureRecognizer(config: GestureConfig())
        let o4 = feed(&r4, [fingers(3, 0, 0), fingers(3, 0.1, 0), []])
        expect(o4.compactMap(\.ended).first?.velocity == 0)
        // Samples 2 ms apart (<= 4 ms span): velocity 0.
        var r5 = GestureRecognizer(config: GestureConfig())
        let o5 = feed(&r5, [fingers(3, 0, 0), fingers(3, 0.03, 0), fingers(3, 0.1, 0), []], step: 0.002)
        expect(o5.compactMap(\.ended).first?.velocity == 0)
        // Only the last ~80 ms count: a fast start followed by a slow tail reads slow.
        var r6 = GestureRecognizer(config: GestureConfig())
        let o6 = feed(&r6, [fingers(3, 0, 0), fingers(3, 0.02, 0), fingers(3, 0.3, 0), fingers(3, 0.301, 0), fingers(3, 0.302, 0), []], step: 0.1)
        expect(abs(o6.compactMap(\.ended).first?.velocity ?? 99) < 0.1)
    }

    func testResetSemantics() {
        var r = GestureRecognizer(config: GestureConfig())
        expect(r.reset().isEmpty)                                    // idle reset: nothing
        _ = feed(&r, [fingers(3, 0, 0), fingers(3, 0, 0.05)])
        expect(r.current?.axis == .vertical)
        let out = r.reset()
        expect(out.lifted && out.ended == nil && out.locked == nil)
        expect(r.current == nil)
        expect(r.reset().isEmpty)                                    // second reset: nothing
        // After reset a new gesture begins again and is fully recognised.
        let o = feed(&r, [fingers(3, 0, 0), fingers(3, 0.1, 0), []], start: 3)
        expect(o.filter(\.began).count == 1 && n(o, \.locked) == 1 && n(o, \.ended) == 1)
        // Reset after only fingers down (no lock): lifted too.
        var r2 = GestureRecognizer(config: GestureConfig())
        _ = feed(&r2, [fingers(3, 0, 0)])
        expect(r2.reset().lifted)
        // Reset clears cancellation: a palm gesture, reset, then 3 fingers work.
        var r3 = GestureRecognizer(config: GestureConfig())
        _ = feed(&r3, [fingers(5, 0, 0), fingers(5, 0, 0.2)])
        _ = r3.reset()
        expect(n(feed(&r3, [fingers(3, 0, 0), fingers(3, 0, 0.1)], start: 2), \.locked) == 1)
    }

    func testCurrentOnlyWhileLocked() {
        var r = GestureRecognizer(config: GestureConfig())
        expect(r.current == nil)
        _ = feed(&r, [fingers(3, 0, 0)])
        expect(r.current == nil)
        _ = feed(&r, [fingers(3, 0, 0.05)], start: 0.01)
        expect(r.current?.fingers == 3 && r.current?.direction == .up)
        _ = feed(&r, [fingers(3, 0, 0.09)], start: 0.02)
        expect(close(r.current?.displacement ?? 0, 0.09, 0.005))
        _ = feed(&r, [[]], start: 0.03)
        expect(r.current == nil)
    }

    func testSwipeSampleDirectionAndDistance() {
        var r = GestureRecognizer(config: GestureConfig())
        let e = feed(&r, [fingers(3, 0, 0), fingers(3, 0, -0.25), []]).compactMap(\.ended).first
        expect(e?.direction == .down && e?.distance == abs(e?.displacement ?? 0) && close(e?.distance ?? 0, 0.25, 0.001))
        expect(GestureAxis.horizontal.rawValue == 1 && GestureAxis.vertical.rawValue == 2)
        expect(SwipeDirection.left.rawValue == "left" && SwipeDirection.up.rawValue == "up")
        expect(GestureOutput().isEmpty)
        var o = GestureOutput(); o.lifted = true
        expect(!o.isEmpty)
    }

    func testMoreThanTenTouchesDoNotCrash() {
        var r = GestureRecognizer(config: GestureConfig())
        let big: Frame = (0..<12).map { (Int32($0), 0.1, 0.1) }
        let o = feed(&r, [big, big, []])
        expect(o.filter(\.began).count == 1 && o.filter(\.lifted).count == 1)
    }

    func testFourFingerHorizontalOnly() {
        var r = GestureRecognizer(config: GestureConfig())
        let o = feed(&r, [fingers(4, 0, 0), fingers(4, 0.05, 0.001), fingers(4, 0.12, 0.002), []])
        expect(o.compactMap(\.locked).first?.fingers == 4 && o.compactMap(\.crossed).first?.direction == .right)
        expect(o.compactMap(\.ended).first?.fingers == 4)
    }

    func testConfigDefaultsAndThreshold() {
        let c = GestureConfig()
        expect(c.enabled && c.trigger == .swipe)
        expect(c.threeFinger == 0.07 && c.fourFinger == 0.10 && c.ratio == 1.5)
        expect(c.clickGuard == 0.35 && c.lockDistance == 0.012 && c.overviewTravel == 0.18)
        expect(c.threshold(fingers: 3) == 0.07)
        expect(c.threshold(fingers: 4) == 0.10)
        expect(c.threshold(fingers: 5) == 0.10 && c.threshold(fingers: 2) == 0.10)
        expect(GestureConfig.Trigger.swipe.rawValue == "swipe" && GestureConfig.Trigger.lift.rawValue == "lift")
    }

    func testConfigDecoding() throws {
        let dec = JSONDecoder()
        let empty = try dec.decode(GestureConfig.self, from: Data("{}".utf8))
        expect(empty == GestureConfig())
        let p = try dec.decode(GestureConfig.self, from: Data(#"{"trigger":"lift","fourFinger":0.2,"enabled":false}"#.utf8))
        expect(p.trigger == .lift && p.fourFinger == 0.2 && !p.enabled)
        expect(p.threeFinger == 0.07 && p.ratio == 1.5 && p.lockDistance == 0.012 && p.overviewTravel == 0.18)
        let q = try dec.decode(GestureConfig.self, from: Data(#"{"lockDistance":0.03,"overviewTravel":0.3,"clickGuard":1,"ratio":3,"threeFinger":0.5}"#.utf8))
        expect(q.lockDistance == 0.03 && q.overviewTravel == 0.3 && q.clickGuard == 1 && q.ratio == 3 && q.threeFinger == 0.5)
        // Encode / decode round trip.
        var c = GestureConfig(); c.trigger = .lift; c.ratio = 2.5
        let back = try dec.decode(GestureConfig.self, from: try JSONEncoder().encode(c))
        expect(back == c)
    }

    func testInteractiveDecisionBoundaries() {
        expect(InteractiveDecision.complete(progress: 0.5, velocity: 0))
        expect(!InteractiveDecision.complete(progress: 0.4999, velocity: 0))
        expect(InteractiveDecision.complete(progress: 1, velocity: 0))
        expect(!InteractiveDecision.complete(progress: 0, velocity: 0))
        expect(InteractiveDecision.complete(progress: 0.1, velocity: 1.5001))
        expect(!InteractiveDecision.complete(progress: 0.1, velocity: 1.5))          // not a flick: progress decides
        expect(!InteractiveDecision.complete(progress: 0.9, velocity: -1.5001))
        expect(InteractiveDecision.complete(progress: 0.9, velocity: -1.5))
        expect(InteractiveDecision.complete(progress: 0.5, velocity: 1.4))
        expect(!InteractiveDecision.complete(progress: 0.49, velocity: 1.4))
        expect(InteractiveDecision.complete(progress: 0, velocity: 100))
        expect(!InteractiveDecision.complete(progress: 1, velocity: -100))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension GestureRegressionTests: Suite {
    static var tests: [Test<GestureRegressionTests>] { [
        ("testMinimumLockRatioFloor", GestureRegressionTests.testMinimumLockRatioFloor),
        ("testLockDistanceThreshold", GestureRegressionTests.testLockDistanceThreshold),
        ("testFirstFrameOnlyBaselinesAndBegins", GestureRegressionTests.testFirstFrameOnlyBaselinesAndBegins),
        ("testCrossedOnceAndAtLockWhenJumpIsBig", GestureRegressionTests.testCrossedOnceAndAtLockWhenJumpIsBig),
        ("testEndedAndLiftedTogetherAndOnlyOnce", GestureRegressionTests.testEndedAndLiftedTogetherAndOnlyOnce),
        ("testFiveFingersCancelBeforeLock", GestureRegressionTests.testFiveFingersCancelBeforeLock),
        ("testFiveFingersAfterLockDoNotCancel", GestureRegressionTests.testFiveFingersAfterLockDoNotCancel),
        ("testPartialLiftsAfterLockKeepGesture", GestureRegressionTests.testPartialLiftsAfterLockKeepGesture),
        ("testPartialLiftBeforeLockWaitsThenResumes", GestureRegressionTests.testPartialLiftBeforeLockWaitsThenResumes),
        ("testFreshFingerSetBeforeLockRestartsMeasurement", GestureRegressionTests.testFreshFingerSetBeforeLockRestartsMeasurement),
        ("testAspectCorrection", GestureRegressionTests.testAspectCorrection),
        ("testVelocitySignsAndEdgeCases", GestureRegressionTests.testVelocitySignsAndEdgeCases),
        ("testResetSemantics", GestureRegressionTests.testResetSemantics),
        ("testCurrentOnlyWhileLocked", GestureRegressionTests.testCurrentOnlyWhileLocked),
        ("testSwipeSampleDirectionAndDistance", GestureRegressionTests.testSwipeSampleDirectionAndDistance),
        ("testMoreThanTenTouchesDoNotCrash", GestureRegressionTests.testMoreThanTenTouchesDoNotCrash),
        ("testFourFingerHorizontalOnly", GestureRegressionTests.testFourFingerHorizontalOnly),
        ("testConfigDefaultsAndThreshold", GestureRegressionTests.testConfigDefaultsAndThreshold),
        ("testConfigDecoding", GestureRegressionTests.testConfigDecoding),
        ("testInteractiveDecisionBoundaries", GestureRegressionTests.testInteractiveDecisionBoundaries),
    ] }
}
