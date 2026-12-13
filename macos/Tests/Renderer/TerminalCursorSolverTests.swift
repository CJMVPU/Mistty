import XCTest
@testable import Ghostty

private typealias Solver = TerminalCursorSolver
private typealias Point = Solver.Point
private typealias Shape = Solver.Shape
private typealias Mode = Solver.Mode
private typealias Sample = Solver.Sample
private nonisolated struct Geometry {
    let size: Point
    let shape: Shape
}

private nonisolated extension TerminalCursorSolver {
    mutating func update(_ target: Point, _ size: Point, _ width: Float, _ time: Double, _ shape: Shape) -> Sample {
        update(target: target, size: size, timingWidth: width, now: time, shape: shape)
    }

    mutating func record(_ time: Double, _ pose: Sample) { recordFrame(time, center: pose.center) }
}

private nonisolated func assertEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, file: file, line: line)
}

private nonisolated func assertEqual(_ a: Sample, _ b: Sample, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.center, b.center, file: file, line: line)
    XCTAssertEqual(a.size, b.size, file: file, line: line)
    XCTAssertEqual(a.roundness, b.roundness, file: file, line: line)
    XCTAssertEqual(a.blockMix, b.blockMix, file: file, line: line)
    XCTAssertEqual(a.trail.count, b.trail.count, file: file, line: line)
    for i in 0..<min(a.trail.count, b.trail.count) {
        XCTAssertEqual(a.trail[i], b.trail[i], file: file, line: line)
    }
}

private nonisolated func approx<T: FloatingPoint>(_ a: T, _ b: T, _ tolerance: T, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a, b, accuracy: tolerance, file: file, line: line)
}

private nonisolated func expectUniform(_ pose: Sample, _ native: Point, file: StaticString = #filePath, line: UInt = #line) {
    let scale = pose.size / native
    XCTAssertTrue(scale.x >= 1 && scale.x <= 1.120001, file: file, line: line)
    approx(scale.x, scale.y, 0.000001, file: file, line: line)
    for i in 0..<pose.trail.count {
        XCTAssertTrue(pose.trail[i].x.isFinite && pose.trail[i].y.isFinite, file: file, line: line)
    }
    XCTAssertTrue((0...1).contains(pose.roundness), file: file, line: line)
    XCTAssertTrue(pose.center.x.isFinite && pose.center.y.isFinite, file: file, line: line)
}

nonisolated final class TerminalCursorSolverTests: XCTestCase {
    func testDistanceTimingAndMonotoneCenterResponse() {

        approx(Float(0.024), Solver.timing(Point(10, 0), 10), 0.000001)
        approx(Float(0.160), Solver.timing(Point(80, 0), 10), 0.000001)
        approx(Float(0.064), Solver.timing(Point(10, 0), 10) + TerminalCursorTrail.duration, 0.000001)
        approx(Float(0.200), Solver.timing(Point(80, 0), 10) + TerminalCursorTrail.duration, 0.000001)
        assertEqual(Solver.timing(Point(30, 40), 10), Solver.timing(Point(0, 50), 10))
        var previous: Float = 0
        for i in 0..<1001 {
            let p = Solver.progress(Float(i) / 1000)
            XCTAssertTrue(p >= previous && p <= 1)
            previous = p
        }
    }

    func testEveryFramePreservesAspectRatioAndTwelvePercentBoundsInEightDirections() {
        for step in [Point(10, 0), Point(-10, 0), Point(0, 20), Point(0, -20), Point(10, 20), Point(-10, 20), Point(-10, -20), Point(10, -20)] {
            for cursor in [
                Geometry(size: Point(10, 20), shape: .block),
                Geometry(size: Point(3, 20), shape: .bar),
                Geometry(size: Point(10, 2), shape: .underline),
            ] {
                var s = Solver()
                _ = s.update(Point(0, 0), cursor.size, 10, 0, cursor.shape)
                _ = s.update(step, cursor.size, 10, 1, cursor.shape)
                for ms in 0..<301 {
                    let now = 1 + Double(ms) / 1000
                    let p = s.sample(now)
                    expectUniform(p, cursor.size)
                    for axis in 0..<2 { XCTAssertTrue(p.center[axis] >= min(0, step[axis]) && p.center[axis] <= max(0, step[axis])) }
                    if ms >= 24 && ms <= 119 { approx(Float(1.12), p.size[0] / cursor.size[0], 0.000001) }
                }
                let final = s.update(step, cursor.size, 10, 2, cursor.shape)
                assertEqual(Sample(center: step, size: cursor.size, blockMix: cursor.shape == .block ? 1 : 0), final)
                XCTAssertTrue(!s.running && s.effect(2) == 0)
            }
        }
    }

    func testSustainedOneCellInputKeepsScaleAcrossSlowRepeatGapsAndReversals() {
        for interval in [0.008, 0.016, 0.033, 0.060, 0.100] {
            for step in [Point(10, 0), Point(-10, 0), Point(0, 20), Point(0, -20), Point(10, 20)] {
                var s = Solver()
                _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
                for i in 1..<201 {
                    let now = Double(i) * interval
                    let before = s.sample(now)
                    // Reverse repeatedly, including before the previous move ends.
                    let target = step * Float(min(i % 40, 40 - i % 40))
                    let after = s.update(target, s.size, 10, now, .block)
                    assertEqual(before, after)
                    for frame in 0..<100 {
                        let pose = s.sample(now + interval * Double(frame) / 100)
                        expectUniform(pose, s.size)
                        if i > 10 { approx(Float(1.12), pose.size[0] / s.size[0], 0.000001) }
                    }
                }
                _ = s.update(s.target, s.size, 10, s.began + 1, .block)
                XCTAssertTrue(!s.running)
            }
        }
    }

    func testReleaseAndInterruptedReleaseAreContinuousAndSettleExactly() {
        var s = Solver()
        _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
        _ = s.update(Point(10, 0), s.size, 10, 1, .block)
        var previous: Float = 1.12
        for ms in 0..<101 {
            let now = s.holdUntil + Double(ms) / 1000
            let pose = s.sample(now)
            expectUniform(pose, s.size)
            let scale = pose.size[0] / s.size[0]
            XCTAssertTrue(scale <= previous + 0.000001)
            previous = scale
        }
        let before = s.sample(1.16)
        let after = s.update(Point(-10, 20), s.size, 10, 1.16, .block)
        assertEqual(before, after)
        for ms in 0..<241 { expectUniform(s.sample(1.16 + Double(ms) / 1000), s.size) }
        assertEqual(Sample(center: s.target, size: s.size), s.update(s.target, s.size, 10, 2, .block))
    }

    func testVimRedrawsAndGeometryChangesPreserveMotion() {
        let matches = [Point(30, 40), Point(400, 40), Point(150, 240), Point(600, 100), Point(10, 360)]
        var s = Solver()
        _ = s.update(matches[0], Point(10, 20), 10, 0, .block)
        for i in 1..<201 {
            let now = Double(i) * 0.016
            s.hide()
            assertEqual(Float(0), s.effect(now))
            let before = s.sample(now)
            assertEqual(before, s.update(matches[i % matches.count], s.size, 10, now, .block))
            XCTAssertTrue(s.running && s.effect(now) > 0)
            expectUniform(s.sample(now + 0.008), s.size)
        }
        let beforeBar = s.sample(4)
        let bar = s.update(s.target, Point(3, 20), 10, 4, .bar)
        assertEqual(beforeBar, bar)
        XCTAssertTrue(s.running)
        _ = s.update(s.target, s.size, 10, 4.5, .bar)
        assertEqual(Point(3, 20), s.sample(4.5).size)
        _ = s.update(s.target + Point(10, 0), s.size, 10, 5, .bar)
        approx(Float(3.36), s.sample(5.03).size[0], 0.000001)
        let beforeResize = s.sample(5.04)
        let resized = s.update(s.target, Point(3, 30), 15, 5.04, .bar)
        assertEqual(beforeResize, resized)
        XCTAssertTrue(s.running)
        assertEqual(Point(3, 30), s.update(s.target, s.size, 15, 5.5, .bar).size)
        s.reset()
        XCTAssertTrue(!s.initialized)
    }

    func testLongOnsetAcceleratesWhileOneCellInputStaysFast() {

        var short = Solver()
        _ = short.update(Point(0, 0), Point(19, 42), 19, 0, .block)
        _ = short.update(Point(19, 0), short.size, 19, 1, .block)
        approx(19 * Solver.progress((1.0 / 60.0) / Solver.minimumDuration), short.sample(1 + 1.0 / 60.0).center[0], 0.0001)
        for step in [Point(1000, 0), Point(0, 1000), Point(600, 800)] {
            var s = Solver()
            _ = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
            _ = s.update(step, s.size, 19, 1, .block)
            XCTAssertTrue(Solver.length(s.sample(1 + 1.0 / 60.0).center) < 31)
            XCTAssertTrue(Solver.length(s.sample(1 + 1.0 / 120.0).center) < 8)
            assertEqual(step, s.sample(1.201).center)
        }
    }

    func testConsecutiveSubmittedFramesOverlapInEightDirectionsAtMultipleRefreshRates() {

        for hz in [30.0, 60, 120, 240] {
            for step in [Point(1000, 0), Point(-1000, 0), Point(0, 1000), Point(0, -1000), Point(600, 800), Point(-600, 800), Point(600, -800), Point(-600, -800)] {
                for cursor in [
                    Geometry(size: Point(19, 42), shape: .block),
                    Geometry(size: Point(3, 42), shape: .bar),
                    Geometry(size: Point(19, 3), shape: .underline),
                ] {
                    var s = Solver()
                    var previous = s.update(Point(0, 0), cursor.size, 19, 0, cursor.shape)
                    s.record(0, previous)
                    previous = s.update(step, cursor.size, 19, 1, cursor.shape)
                    s.record(1, previous)
                    for i in 1..<Int(hz / 2) {
                        let now = 1 + Double(i) / hz
                        let pose = s.update(step, cursor.size, 19, now, cursor.shape)
                        expectUniform(pose, cursor.size)
                        if Solver.length(pose.center - previous.center) > 0.001 {
                            XCTAssertTrue(pose.trail.count > 0)
                            // The first segment ends INSIDE the previous body,
                            // not merely near its predicted current position.
                            XCTAssertTrue(Solver.length(pose.center + pose.trail[0].lowHalf - previous.center) < 0.001)
                        }
                        s.record(now, pose)
                        previous = pose
                        if now >= 1.3 { assertEqual(Int(0), pose.trail.count) }
                    }
                    XCTAssertTrue(!s.running)
                }
            }
        }
    }

    func testHistoryRetainsSubmittedTurnsAndIgnoresSpeculativeOrAbortedFrames() {

        var s = Solver()
        let initial = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
        s.record(0, initial)
        s.record(1, s.update(Point(1000, 0), s.size, 19, 1, .block))
        let first = s.update(s.target, s.size, 19, 1.016, .block)
        s.record(1.016, first)
        let submittedCount = s.history.count
        // An attempted draw computes a different position but is not submitted.
        _ = s.update(s.target, s.size, 19, 1.024, .block)
        assertEqual(submittedCount, s.history.count)
        let changed = s.update(Point(1000, 1000), s.size, 19, 1.032, .block)
        XCTAssertTrue(Solver.length(changed.center + changed.trail[0].lowHalf - first.center) < 0.001)
        s.record(1.032, changed)
        let turned = s.update(s.target, s.size, 19, 1.048, .block)
        XCTAssertTrue(turned.trail.count >= 2)
        XCTAssertTrue(Solver.length(turned.center + turned.trail[0].lowHalf - changed.center) < 0.001)
        // Straight older samples may collapse, but the previous-frame endpoint
        // above must survive, along with the earlier end of the path.
        XCTAssertTrue(Solver.length(turned.trail[turned.trail.count - 1].lowHalf) > Solver.length(turned.trail[0].lowHalf))
        // A shape transition retains the path already submitted to the display.
        let beforeBar = s.sample(1.049)
        let bar = s.update(s.target, Point(3, 42), 19, 1.049, .bar)
        assertEqual(beforeBar, bar)
        XCTAssertTrue(bar.trail.count > 0)
        XCTAssertTrue(s.history.count > 0)
    }

    func testWideCellsAndAllNativeShapesRetargetContinuouslyAtMultipleRefreshRates() {

        let cursors = [
            Geometry(size: Point(10, 20), shape: .block),
            Geometry(size: Point(20, 20), shape: .block),
            Geometry(size: Point(2, 20), shape: .bar),
            Geometry(size: Point(10, 2), shape: .underline),
            Geometry(size: Point(20, 2), shape: .underline),
            Geometry(size: Point(30, 30), shape: .block),
        ]
        for hz in [30.0, 60, 120, 240] {
            var s = Solver()
            s.record(0, s.update(Point(0, 0), cursors[0].size, 10, 0, .block))
            for i in 1..<121 {
                let now = Double(i) / hz
                let cursor = cursors[i % cursors.count]
                let before = s.sample(now)
                let pose = s.update(Point(Float((i % 3) * 300), Float((i % 5) * 100)), cursor.size, 10, now, cursor.shape)
                assertEqual(before, pose)
                XCTAssertTrue(s.running && s.effect(now) == 1)
                for axis in 0..<2 {
                    XCTAssertTrue(pose.center[axis].isFinite)
                    XCTAssertTrue(pose.size[axis] >= 2 && pose.size[axis] <= 30 * 1.120001)
                }
                XCTAssertTrue(pose.blockMix >= 0 && pose.blockMix <= 1)
                s.record(now, pose)
            }
            // Record settling frames so the submitted trail can drain normally.
            let start = 120 / hz
            for i in 1..<121 {
                let now = start + Double(i) / hz
                s.record(now, s.update(s.target, s.size, 10, now, s.shape))
            }
            XCTAssertTrue(!s.running)
            let final = s.sample(start + 10)
            assertEqual(s.target, final.center)
            assertEqual(s.size, final.size)
            assertEqual(Int(0), final.trail.count)
        }
    }

    func testStationaryGeometryTransitionsFinishAndSameTargetChangesKeepTravelDeadline() {

        var s = Solver()
        _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
        // Same timestamp and no position change: no zero-duration division/NaN.
        let initial = s.sample(0)
        assertEqual(initial, s.update(s.target, Point(2, 20), 10, 0, .bar))
        let middle = s.update(s.target, s.size, 10, 0.05, .bar)
        assertEqual(s.target, middle.center)
        XCTAssertTrue(middle.size[0] > 2 && middle.size[0] < 10)
        approx(Float(0.5), middle.blockMix, 0.000001)
        _ = s.update(s.target, s.size, 10, 0.5, .bar)
        XCTAssertTrue(!s.running && s.effect(0.5) == 0)
        assertEqual(Point(2, 20), s.sample(0.5).size)

        _ = s.update(Point(1000, 500), s.size, 10, 1, .bar)
        let deadline = s.began + Double(s.duration)
        let before = s.sample(1.04)
        assertEqual(before, s.update(s.target, Point(20, 30), 15, 1.04, .block))
        assertEqual(deadline, s.began + Double(s.duration))
        assertEqual(s.target, s.sample(deadline + 0.001).center)
        let releasePose = s.sample(s.holdUntil + 0.04)
        assertEqual(releasePose, s.update(s.target, Point(20, 2), 15, s.holdUntil + 0.04, .underline))
    }

    func testStalledRenderingBridgesTheLastSubmittedBodyThenDrains() {

        var s = Solver()
        s.record(0, s.update(Point(0, 0), Point(19, 42), 19, 0, .block))
        s.record(1, s.update(Point(1000, 0), s.size, 19, 1, .block))
        let late = s.update(s.target, s.size, 19, 1.5, .block)
        assertEqual(Point(1000, 0), late.center)
        assertEqual(Point(-1000, 0), late.trail[0].lowHalf)
        assertEqual(Float(1), s.effect(1.5))
        s.record(1.5, late)
        for i in 1..<101 {
            let now = 1.5 + Double(i) / 1000
            let pose = s.update(s.target, s.size, 19, now, .block)
            s.record(now, pose)
            if i > 61 { assertEqual(Int(0), pose.trail.count) }
        }
        _ = s.update(s.target, s.size, 19, 2, .block)
        XCTAssertTrue(!s.running)
    }

    func testRapidRepeatedJumpsRetainPreviousSubmittedPositionsWithBoundedHistoryStorage() {

        for interval in [0.001, 0.008, 0.016, 0.033, 0.100] {
            var s = Solver()
            var previous = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
            s.record(0, previous)
            let targets = [Point(1800, 0), Point(1800, 900), Point(0, 900), Point(0, 0)]
            for i in 1..<501 {
                let now = Double(i) * interval
                let pose = s.update(targets[i % targets.count], s.size, 19, now, .block)
                expectUniform(pose, s.size)
                if Solver.length(pose.center - previous.center) > 0.001 {
                    XCTAssertTrue(pose.trail.count > 0)
                    XCTAssertTrue(Solver.length(pose.center + pose.trail[0].lowHalf - previous.center) < 0.001)
                }
                XCTAssertTrue(s.history.count <= 32)
                s.record(now, pose)
                previous = pose
            }
            var now = s.began
            for _ in 0..<100 {
                now += 0.01
                let pose = s.update(s.target, s.size, 19, now, .block)
                s.record(now, pose)
            }
            XCTAssertTrue(!s.running)
            assertEqual(Int(0), s.sample(now).trail.count)
        }
    }

    func testSameDirectionRetargetPreservesVelocityAndArrivesWithoutOvershoot() {

        var s = Solver()
        _ = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
        _ = s.update(Point(1000, 0), s.size, 19, 1, .block)
        let before = s.sample(1.05)
        let speed = s.velocity(1.05)
        let after = s.update(Point(1500, 0), s.size, 19, 1.05, .block)
        assertEqual(before.center, after.center)
        approx(speed[0], s.velocity(1.05)[0], 0.001)
        var previous = after.center[0]
        for ms in 1..<201 {
            let pose = s.sample(1.05 + Double(ms) / 1000)
            XCTAssertTrue(pose.center[0] >= previous && pose.center[0] <= 1500)
            previous = pose.center[0]
        }
        assertEqual(Point(1500, 0), s.sample(1.251).center)
        assertEqual(Point.zero, s.velocity(1.251))
    }

    func testNearbySearchMatchDoesNotCompressAnUnfinishedLongJump() {

        for direction in [Point(1, 0), Point(-1, 0), Point(0, 1), Point(0, -1), Point(0.6, 0.8), Point(-0.6, 0.8), Point(0.6, -0.8), Point(-0.6, -0.8)] {
            var s = Solver()
            _ = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
            _ = s.update(direction * Float(1000), s.size, 19, 1, .block)
            let before = s.sample(1.033)
            let speed = s.velocity(1.033)
            let target = direction * Float(1019)
            assertEqual(before, s.update(target, s.size, 19, 1.033, .block))
            XCTAssertTrue(Solver.length(s.velocity(1.033) - speed) < 0.001)
            // A nearby logical match must not compress remaining travel into
            // a 24ms sprint: retain less than 8% per 120Hz frame.
            XCTAssertTrue(Solver.length(s.sample(1.033 + 1.0 / 120.0).center - before.center) < 0.08 * Solver.length(target - before.center))
            XCTAssertTrue(s.duration <= 0.160)
            var previous: Float = (before.center * direction).sum()
            for ms in 1..<202 {
                let pose = s.sample(1.033 + Double(ms) / 1000)
                let along = (pose.center * direction).sum()
                XCTAssertTrue(along >= previous - 0.001 && along <= 1019.001)
                previous = along
            }
            assertEqual(target, s.sample(1.234).center)
        }
    }

    func testRepeatedNearbyMatchesSettleAndOrdinaryCellInputStaysFast() {

        for interval in [0.008, 0.016, 0.033, 0.060, 0.100] {
            var s = Solver()
            _ = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
            _ = s.update(Point(1000, 0), s.size, 19, 1, .block)
            for i in 1..<101 {
                let now = 1 + Double(i) * interval
                let before = s.sample(now)
                let target: Point = Point(1000 + 19 * Float(i), 0)
                assertEqual(before, s.update(target, s.size, 19, now, .block))
                XCTAssertTrue(s.duration <= 0.160)
                XCTAssertTrue(s.velocity(now)[0] >= 0)
            }
            assertEqual(s.target, s.sample(s.began + 0.201).center)
            _ = s.update(s.target, s.size, 19, s.began + 1, .block)
            XCTAssertTrue(!s.running)
        }
        var short = Solver()
        _ = short.update(Point(0, 0), Point(19, 42), 19, 0, .block)
        for i in 1..<101 {
            let now = Double(i) * 0.033
            _ = short.update(Point(19 * Float(i), 0), short.size, 19, now, .block)
            approx(Float(0.024), short.duration, 0.000001)
        }
    }

    func testNearbySearchRetargetPreservesEnglishChineseAndLineGeometryTransitions() {

        let geometries = [
            Geometry(size: Point(19, 42), shape: .block),
            Geometry(size: Point(38, 42), shape: .block),
            Geometry(size: Point(3, 42), shape: .bar),
            Geometry(size: Point(38, 3), shape: .underline),
        ]
        for from in geometries {
            for to in geometries {
                var s = Solver()
                _ = s.update(Point(0, 0), from.size, 19, 0, from.shape)
                _ = s.update(Point(1000, 0), from.size, 19, 1, from.shape)
                let before = s.sample(1.033)
                assertEqual(before, s.update(Point(1019, 0), to.size, 19, 1.033, to.shape))
                XCTAssertTrue(s.sample(1.033 + 1.0 / 120.0).center[0] - before.center[0] < 0.08 * (1019 - before.center[0]))
                // Geometry still takes 100ms independently of the travel budget.
                let middle = s.sample(1.083)
                let expected = (from.size + to.size) * Float(0.5 * 1.12)
                for axis in 0..<2 { approx(expected[axis], middle.size[axis], 0.0001) }
                let geometryDone = s.sample(1.134)
                for axis in 0..<2 { approx(to.size[axis] * 1.12, geometryDone.size[axis], 0.0001) }
                XCTAssertTrue(geometryDone.center[0] < 1019)
                assertEqual(Point(1019, 0), s.sample(1.234).center)
                let settled = s.update(s.target, to.size, 19, 1.5, to.shape)
                assertEqual(to.size, settled.size)
                XCTAssertTrue(!s.running)
            }
        }
    }

    func testTurnsBoundLateralDriftAndStrongReversalDiscardsWrongWayInertia() {

        for delta in [Point(0, 1000), Point(-1000, 0), Point(-600, 800)] {
            var s = Solver()
            _ = s.update(Point(0, 0), Point(19, 42), 19, 0, .block)
            _ = s.update(Point(1000, 0), s.size, 19, 1, .block)
            let origin = s.sample(1.05).center
            _ = s.update(origin + delta, s.size, 19, 1.05, .block)
            let direction = delta / Float(Solver.length(delta))
            var previous: Float = 0
            for ms in 0..<201 {
                let offset = s.sample(1.05 + Double(ms) / 1000).center - origin
                let along = (offset * direction).sum()
                XCTAssertTrue(along >= previous - 0.001 && along <= Solver.length(delta) + 0.001)
                XCTAssertTrue(Solver.length(offset - direction * Float(along)) <= 19 * 0.25 + 0.001)
                previous = along
            }
            if delta[0] < 0 { assertEqual(Point.zero, s.velocityFrom) }
        }
    }

    func testResponsivePresetKeepsShortInputFastAndSettlesLongMovesSooner() {

        var s = Solver(mode: .responsive)
        _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
        _ = s.update(Point(10, 0), s.size, 10, 1, .block)
        approx(Float(0.024), s.duration, 0.000001)
        _ = s.update(Point(1000, 0), s.size, 10, 2, .block)
        approx(Float(0.160), s.duration, 0.000001)
        XCTAssertTrue(s.sample(2.08).center[0] > 10 && s.sample(2.08).center[0] < 1000)
        assertEqual(s.target, s.sample(2.161).center)
        approx(Double(2.200), s.holdUntil, 0.000001)
        let recovering = s.sample(2.24)
        XCTAssertTrue(recovering.size[0] > 10 && recovering.size[0] < 11.2)
        _ = s.update(s.target, s.size, 10, 2.281, .block)
        assertEqual(s.size, s.sample(2.281).size)
        XCTAssertTrue(!s.running)
        s.reset()
        assertEqual(Mode.responsive, s.mode)
    }

    func testInstantBodyFollowsRapidAlternatingLongAndShortLinesAtEveryFrameRate() {

        for interval in [1.0 / 60.0, 1.0 / 120.0, 1.0 / 240.0] {
            for shape in [Shape.block, .bar, .underline] {
                var s = Solver(mode: .instant)
                s.record(0, s.update(Point(600, 0), Point(10, 20), 10, 0, shape))
                for i in 1..<101 {
                    let now = Double(i) * interval
                    let target: Point = Point(i % 2 == 0 ? 600 : 80, Float(i) * 20)
                    let pose = s.update(target, s.size, 10, now, shape)
                    assertEqual(target, pose.center)
                    assertEqual(target, s.sample(now + interval / 2).center)
                    XCTAssertTrue(pose.trail.count > 0 && pose.trail.count <= 32)
                    XCTAssertTrue(pose.size[0] >= 10 && pose.size[0] <= 11.20001)
                    s.record(now, pose)
                }
                let stop = s.began
                assertEqual(Int(0), s.sample(stop + 0.041).trail.count)
                _ = s.update(s.target, s.size, 10, stop + 0.201, shape)
                XCTAssertTrue(!s.running)
                assertEqual(s.size, s.sample(stop + 0.201).size)
            }
        }
    }

    func testInstantTrailSpansLongJumpsRetainsReversalsAndFadesIndependentlyOfBody() {

        var s = Solver(mode: .instant)
        s.record(0, s.update(Point(0, 0), Point(10, 20), 10, 0, .block))
        let jump = s.update(Point(2000, 0), s.size, 10, 1, .block)
        assertEqual(Point(2000, 0), jump.center)
        assertEqual(Int(1), jump.trail.count)
        assertEqual(Point(-2000, 0), jump.trail[0].lowHalf)
        approx(Float(0.35), jump.trail[0].w, 0.000001)
        s.record(1, jump)
        let reversed = s.update(Point(100, 20), s.size, 10, 1.01, .block)
        assertEqual(Int(2), reversed.trail.count)
        assertEqual(Point(2000, 0), reversed.center + reversed.trail[0].lowHalf)
        assertEqual(Point(0, 0), reversed.center + reversed.trail[1].lowHalf)
        XCTAssertTrue(reversed.trail[1].w < reversed.trail[0].w)
        s.record(1.01, reversed)
        let fading = s.sample(1.03)
        XCTAssertTrue(fading.trail[0].w < reversed.trail[0].w)
        XCTAssertTrue(fading.size[0] > s.size[0])
        s.record(1.03, fading)
        // Stationary submissions must not refresh the lifetime of old edges.
        let drained = s.sample(1.051)
        assertEqual(Int(0), drained.trail.count)
        XCTAssertTrue(drained.size[0] > s.size[0])
    }

    func testInstantAbortedFramesDoNotInventTrailPointsAndHidePreservesMode() {

        var s = Solver(mode: .instant)
        s.record(0, s.update(Point(0, 0), Point(10, 20), 10, 0, .block))
        _ = s.update(Point(1000, 0), s.size, 10, 1, .block)
        s.hide()
        let resumed = s.update(Point(1000, 1000), Point(2, 20), 10, 1.01, .bar)
        assertEqual(s.target, resumed.center)
        assertEqual(Int(1), resumed.trail.count)
        assertEqual(Point(0, 0), resumed.center + resumed.trail[0].lowHalf)
        s.reset()
        assertEqual(Mode.instant, s.mode)
        assertEqual(Int(0), s.history.count)
    }

    func testRepeatAccelerationFollowsElapsedInputTimeAndKeepsThePresetTail() {

        for mode in [Mode.responsive] {
            // Repeat intervals and rendering frequencies must not determine the
            // final multiplier: 300ms of sustained updates reaches the same cap.
            for interval in [0.008, 0.016, 0.033, 0.060, 0.100] {
                var s = Solver(mode: mode)
                _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
                _ = s.update(Point(1000, 0), s.size, 10, 1, .block)
                assertEqual(Float(1), s.speedMultiplier)
                approx(Solver.maximumDuration, s.duration, 0.000001)
                var priorMultiplier: Float = 1
                for i in 1..<101 {
                    let now = 1 + Double(i) * interval
                    let before = s.sample(now)
                    let target: Point = Point(1000 + 100 * Float(i), 0)
                    let after = s.update(target, s.size, 10, now, .block)
                    assertEqual(before.center, after.center)
                    XCTAssertTrue(s.speedMultiplier >= priorMultiplier && s.speedMultiplier <= 2.5)
                    if i == 1 { XCTAssertTrue(s.speedMultiplier < 1.4) }
                    XCTAssertTrue(s.duration >= 0.024 && s.duration <= Solver.maximumDuration)
                    approx(Float(0.040), TerminalCursorTrail.duration, 0.000001)
                    if now >= 1.301 { approx(Float(2.5), s.speedMultiplier, 0.000001) }
                    priorMultiplier = s.speedMultiplier
                }
                approx(Solver.maximumDuration / 2.5, s.duration, 0.000001)
            }
        }
    }

    func testReversingOneAxisKeepsUsefulSpeedOnTheOtherWithoutOvershoot() {

        for mode in [Mode.responsive] {
            for reversedAxis in 0..<2 {
                var s = Solver(mode: mode)
                _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
                _ = s.update(Point(1000, 1000), s.size, 10, 1, .block)
                let origin = s.sample(1.05).center
                let incoming = s.velocity(1.05)
                var delta: Point = Point(1000, 1000)
                delta[reversedAxis] = -1000
                let target = origin + delta
                assertEqual(origin, s.update(target, s.size, 10, 1.05, .block).center)
                let continuingAxis = 1 - reversedAxis
                assertEqual(Float(0), s.velocity(1.05)[reversedAxis])
                approx(incoming[continuingAxis], s.velocity(1.05)[continuingAxis], 0.001)
                var previous = origin
                for ms in 1..<202 {
                    let pose = s.sample(1.05 + Double(ms) / 1000)
                    for axis in 0..<2 {
                        let sign = (delta[axis] < 0 ? Float(-1) : 1)
                        XCTAssertTrue((pose.center[axis] - previous[axis]) * sign >= -0.001)
                        XCTAssertTrue((target[axis] - pose.center[axis]) * sign >= -0.001)
                    }
                    previous = pose.center
                }
                assertEqual(target, previous)
            }
        }
    }

    func testAlternatingVimLineLengthsRetainDownwardSpeedDuringRepeatedTurns() {

        for mode in [Mode.responsive] {
            var s = Solver(mode: mode)
            _ = s.update(Point(600, 0), Point(10, 20), 10, 0, .block)
            _ = s.update(Point(80, 20), s.size, 10, 1, .block)
            for i in 1..<31 {
                let now = 1 + Double(i) * 0.033
                let before = s.sample(now)
                let speed = s.velocity(now)
                let target: Point = Point(i % 2 == 0 ? 80 : 600, 20 * Float(i + 1))
                let after = s.update(target, s.size, 10, now, .block)
                assertEqual(before.center, after.center)
                XCTAssertTrue(speed[1] > 0)
                approx(speed[1], s.velocity(now)[1], 0.001)
                if speed[0] * (target[0] - before.center[0]) < 0 {
                    assertEqual(Float(0), s.velocity(now)[0])
                }
                let next = s.sample(now + 0.008)
                XCTAssertTrue(next.center[1] > before.center[1] && next.center[1] <= target[1])
            }
            approx(Float(2.5), s.speedMultiplier, 0.000001)
            // After warming up, the body stays within two rows of the new target,
            // even while the requested column swings between 8 and 60 every 33ms.
            XCTAssertTrue(s.target[1] - s.sample(s.began).center[1] < 40)
        }
    }

    func testStopRetainsAcceleratedFinalDeadlineThenResetsForAnIsolatedJump() {

        for mode in [Mode.responsive] {
            var s = Solver(mode: mode)
            _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
            for i in 0..<12 {
                _ = s.update(Point(Float(i + 1) * 1000, 0), s.size, 10, 1 + Double(i) * 0.033, .block)
            }
            let start = s.began
            let duration = s.duration
            let deadline = start + Double(duration)
            let multiplier = s.speedMultiplier
            assertEqual(Float(2.5), multiplier)
            for i in 1..<10 {
                let now = start + Double(i) * Double(duration) / 10
                let expected = s.sample(now)
                // No more new positions, just normal render callbacks.
                assertEqual(expected, s.update(s.target, s.size, 10, now, .block))
                assertEqual(start, s.began)
                assertEqual(duration, s.duration)
                assertEqual(multiplier, s.speedMultiplier)
            }
            assertEqual(s.target, s.sample(deadline + 0.001).center)
            assertEqual(Point.zero, s.velocity(deadline + 0.001))
            _ = s.update(s.target, s.size, 10, start + 1, .block)
            XCTAssertTrue(!s.running)
            assertEqual(Float(1), s.speedMultiplier)
            _ = s.update(s.target + Point(1000, 0), s.size, 10, start + 2, .block)
            assertEqual(Float(1), s.speedMultiplier)
            assertEqual(Solver.maximumDuration, s.duration)
        }
    }

    func testRedrawFrequencyDoesNotAccelerateAndSparseTargetsStartFresh() {

        var s = Solver()
        _ = s.update(Point(0, 0), Point(10, 20), 10, 0, .block)
        _ = s.update(Point(1000, 0), s.size, 10, 1, .block)
        for i in 1..<101 {
            _ = s.update(s.target, s.size, 10, 1 + Double(i) * 0.001, .block)
        }
        assertEqual(Float(1), s.speedMultiplier)
        _ = s.update(Point(2000, 0), s.size, 10, 1.100, .block)
        XCTAssertTrue(s.speedMultiplier > 1)
        _ = s.update(Point(3000, 0), s.size, 10, 1.221, .block)
        assertEqual(Float(1), s.speedMultiplier)
        s.reset()
        XCTAssertTrue(s.lastTargetAt == nil)
    }
}
