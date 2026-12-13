import Dispatch
import PlatformSupport
import Testing
@testable import Mistty

struct TerminalCursorMotionTests {
    typealias Motion = TerminalCursorMotion
    typealias Target = Motion.Target

    private func target(wide: Bool = false) -> Target {
        .init(center: .zero, size: wide ? [19, 42] : [10, 20], timingWidth: wide ? 19 : 10, shape: .block)
    }

    private func sample(_ motion: Motion, _ target: Target, _ time: Double) -> Motion.Frame {
        motion.sample(enabled: true, target: target, presentation: time)!
    }

    private func submit(_ motion: Motion, _ target: Target, _ time: Double) {
        motion.commit(sample(motion, target, time).token)
    }

    private func expectSamePose(_ left: TerminalCursorSolver.Sample, _ right: TerminalCursorSolver.Sample) {
        #expect(left.center == right.center)
        #expect(left.size == right.size)
        #expect(left.roundness == right.roundness)
        #expect(left.blockMix == right.blockMix)
        #expect(left.trail.count == right.trail.count)
        for index in 0..<min(left.trail.count, right.trail.count) { #expect(left.trail[index] == right.trail[index]) }
    }

    @Test func hidingPreservesMovementAndInvalidationSnapsOnReturn() {
        let motion = Motion()
        var target = target()
        _ = sample(motion, target, 0)
        target.center = [100, 100]
        _ = sample(motion, target, 1)
        let before = motion.solver.sample(1.04)
        #expect(motion.sample(enabled: true, target: nil, presentation: 1.04) == nil)
        #expect(!motion.isActive)
        target.center = [200, 100]
        expectSamePose(before, sample(motion, target, 1.04).pose)
        #expect(motion.isActive)
        motion.invalidate()
        #expect(!motion.isActive)
        #expect(sample(motion, target, 1.05).effect == 0)
        #expect(!motion.isActive)
    }

    @Test func vimShapeChangeContinuesButDisabledOrInvalidGeometryStops() {
        let motion = Motion()
        var target = target()
        _ = sample(motion, target, 0)
        target.center = [100, 0]
        _ = sample(motion, target, 1)
        #expect(motion.isActive)
        target.shape = .bar
        target.size = [2, 20]
        let before = motion.solver.sample(1.01)
        let changed = sample(motion, target, 1.01)
        expectSamePose(before, changed.pose)
        #expect(changed.effect == 1 && motion.isActive)
        target.center = [120, 0]
        _ = sample(motion, target, 1.02)
        #expect(motion.isActive)
        #expect(motion.sample(enabled: false, target: target, presentation: 1.03) == nil)
        #expect(!motion.isActive)
        _ = sample(motion, target, 2)
        target.center = [140, 0]
        _ = sample(motion, target, 3)
        _ = sample(motion, target, 4)
        #expect(!motion.isActive)
        target.size = [0, 20]
        #expect(motion.sample(enabled: true, target: target, presentation: 4.1) == nil)
    }

    @Test func failedFrameClearsHistoryBeforeNewMovement() {
        let motion = Motion()
        var target = target(wide: true)
        submit(motion, target, 0)
        target.center = [1000, 0]
        submit(motion, target, 1)
        let moving = sample(motion, target, 1.016)
        #expect(moving.pose.trail.count > 0)
        motion.commit(moving.token)
        motion.invalidate()
        #expect(!motion.isActive)
        let resumed = sample(motion, target, 1.032)
        #expect(resumed.pose.center == target.center)
        #expect(resumed.pose.trail.count == 0 && resumed.effect == 0)
        motion.commit(resumed.token)
        target.center = [1000, 1000]
        _ = sample(motion, target, 2)
        let next = sample(motion, target, 2.016)
        #expect(next.pose.trail.count == 1)
        #expect(resumed.pose.center == next.pose.center + next.pose.trail[0].lowHalf)
    }

    @Test func longTravelRendersThroughFollowerArrival() {
        for step: SIMD2<Float> in [[1000, 0], [0, 1000], [600, 800]] {
            let motion = Motion()
            var target = target(wide: true)
            _ = sample(motion, target, 0)
            target.center = step
            let start = sample(motion, target, 1)
            #expect(start.pose.center == .zero && start.effect == 1)
            let first = motion.solver.sample(1 + 1.0 / 60.0)
            let travel = (first.center * step).sum() / 1_000_000
            #expect(abs(travel - 0.030292) < 0.00001)
            for ms in 0...200 {
                #expect(sample(motion, target, 1 + Double(ms) / 1000).effect == 1)
                #expect(motion.isActive)
            }
            let arrived = sample(motion, target, 1.201)
            #expect(arrived.pose.center == step && arrived.pose.trail.count == 0)
            _ = sample(motion, target, 1.5)
            #expect(!motion.isActive)
        }
    }

    @Test func presetsSurviveHidingAndResetButSwitchingClearsTheirHistory() {
        let motion = Motion()
        var target = target()
        target.mode = .instant
        submit(motion, target, 0)
        target.center = [1000, 0]
        let instant = sample(motion, target, 1)
        #expect(instant.pose.center == target.center && instant.pose.trail.count > 0)
        motion.commit(instant.token)
        #expect(motion.sample(enabled: true, target: nil, presentation: 1.01) == nil)
        target.center = [80, 20]
        #expect(sample(motion, target, 1.02).pose.center == target.center)
        motion.invalidate()
        #expect(sample(motion, target, 1.03).pose.trail.count == 0)
        #expect(motion.solver.mode == .instant)
        #expect(motion.sample(enabled: false, target: target, presentation: 1.04) == nil)
        #expect(!motion.isActive)
        target.mode = .responsive
        _ = sample(motion, target, 2)
        target.center = [1000, 40]
        _ = sample(motion, target, 3)
        #expect(abs(motion.solver.duration - 0.160) < 0.000001)
        target.mode = .instant
        let changed = sample(motion, target, 3.01)
        #expect(changed.pose.center == target.center && changed.pose.trail.count == 0)
        target.center = [0, 60]
        _ = sample(motion, target, 4)
        #expect(motion.solver.duration == 0)
    }

    @Test func targetAndGeometryUseOnePresentationClock() {
        let motion = Motion()
        var target = target()
        _ = sample(motion, target, 0)
        target.center = [100, 0]
        let frame = sample(motion, target, 1.016)
        #expect(motion.solver.began == 1.016 && frame.time == 1.016 && frame.pose.center.x == 0)
        let next = sample(motion, target, 1.032)
        #expect(next.pose.center.x > 0 && next.pose.center.x < 100)
        #expect(motion.solver.began == 1.016)
    }

    @Test func stalledFrameDrainsSubmittedTrailBeforePausing() {
        let motion = Motion()
        var target = target()
        submit(motion, target, 0)
        target.center = [100, 0]
        submit(motion, target, 1.04)
        let late = sample(motion, target, 1.30)
        #expect(late.pose.trail.count > 0 && motion.isActive)
        motion.commit(late.token)
        let settled = sample(motion, target, 1.45)
        #expect(!motion.solver.running && !motion.isActive)
        #expect(settled.pose.center == target.center && settled.pose.trail.count == 0 && settled.effect == 0)
    }

    @Test func shortMovementHasIntermediatePositionsWithPresentationLead() {
        let motion = Motion()
        var target = target()
        submit(motion, target, 0.0415)
        target.center = [10, 0]
        let first = sample(motion, target, 1.0415)
        #expect(first.pose.center.x < 10)
        motion.commit(first.token)
        let middle = sample(motion, target, 1.049833)
        #expect(middle.pose.center.x > first.pose.center.x && middle.pose.center.x < 10)
        motion.commit(middle.token)
        #expect(sample(motion, target, 1.074833).pose.center == target.center)
    }

    @Test func repeatedMovementAtBothRefreshRatesIsIndependentOfPresentationLead() {
        for hz in [60.0, 120.0] {
            for lead in [0.0, 0.016, 0.0415, 0.083] {
                let immediate = Motion(), delayed = Motion()
                var target = target()
                submit(immediate, target, 0)
                submit(delayed, target, lead)
                var previous: Float = 0
                for index in 0..<36 {
                    let now = 1 + Double(index) / hz
                    if index.isMultiple(of: 2) { target.center.x += 10 }
                    if index == 12 { target.size.x = 20 }
                    let expected = sample(immediate, target, now)
                    let actual = sample(delayed, target, now + lead)
                    #expect(abs(expected.pose.center.x - actual.pose.center.x) < 0.001)
                    #expect(abs(expected.pose.size.x - actual.pose.size.x) < 0.001)
                    #expect(actual.pose.center.x >= previous && actual.pose.center.x <= target.center.x)
                    previous = actual.pose.center.x
                    immediate.commit(expected.token)
                    delayed.commit(actual.token)
                    #expect(sample(delayed, target, now + lead - 0.0065).pose.center == actual.pose.center)
                }
                submit(delayed, target, 3)
                _ = sample(delayed, target, 3.5)
                #expect(!delayed.isActive)
            }
        }
    }

    @Test func instantModeResetsHistoryAndIgnoresPresentationLead() {
        let motion = Motion()
        var target = target()
        submit(motion, target, 0.0415)
        target.center = [10, 0]
        submit(motion, target, 1.0415)
        target.mode = .instant
        target.center = [20, 0]
        let switched = sample(motion, target, 1.049833)
        #expect(switched.pose.center == target.center && switched.pose.trail.count == 0)
        motion.commit(switched.token)
        target.center = [30, 0]
        #expect(sample(motion, target, 1.058166).pose.center == target.center)
    }

    @Test func supersededHiddenAndAlreadyCommittedTokensCannotEnterHistory() {
        let motion = Motion()
        var target = target()
        let old = sample(motion, target, 1)
        target.center.x = 50
        let current = sample(motion, target, 2)
        motion.commit(old.token)
        #expect(motion.solver.lastSubmittedTime == nil)
        motion.commit(current.token)
        motion.commit(current.token)
        #expect(motion.solver.history.count == 1 && motion.solver.lastSubmittedTime == 2)
        let aborted = sample(motion, target, 3)
        _ = motion.sample(enabled: true, target: nil, presentation: 3)
        motion.commit(aborted.token)
        #expect(motion.solver.lastSubmittedTime == 2)
    }

    @Test func concurrentInvalidationRejectsAnInFlightCommitAndDoesNotReactivateIt() {
        let motion = Motion()
        var target = target()
        submit(motion, target, 0)
        target.center.x = 1000
        let pending = sample(motion, target, 1)
        #expect(motion.isActive)
        DispatchQueue.concurrentPerform(iterations: 32) { _ in motion.invalidate() }
        #expect(!motion.isActive)
        motion.commit(pending.token)
        #expect(motion.solver.lastSubmittedTime == 0)
        let fresh = sample(motion, target, 1.01)
        motion.commit(pending.token)
        #expect(motion.solver.lastSubmittedTime == nil && !motion.isActive)
        motion.commit(fresh.token)
        #expect(motion.solver.lastSubmittedTime == 1.01)
    }

    @Test func presentationUpdatesOnlyCursorUniformsAndKeepsPanesIndependent() {
        let firstOwner = TerminalCursorMotion(), secondOwner = TerminalCursorMotion()
        defer { withExtendedLifetime((firstOwner, secondOwner)) {} }
        let first = Unmanaged.passUnretained(firstOwner).toOpaque(), second = Unmanaged.passUnretained(secondOwner).toOpaque()
        var uniforms = ShaderMetalUniforms()
        uniforms.scroll_mode = 23
        var glyph = CursorMotionTarget(cell_width: 10, cell_height: 20, padding_left: 4, padding_top: 3,
                                       width: 10, height: 20, grid_x: 1, grid_y: 2, bearing_x: -1, bearing_y: 19,
                                       color: .init(x: 4, y: 8, z: 12, w: 255), style: UInt8(TerminalLimits.renderCursorBlock), mode: 0)
        let start = presentCursorMotion(first, true, &glyph, 0, &uniforms)
        #expect(start != 0)
        #expect(uniforms.smooth_center.x == 18 && uniforms.smooth_center.y == 54)
        #expect(uniforms.smooth_bounds_min.x == 12 && uniforms.smooth_bounds_max.x == 24)
        #expect(uniforms.smooth_bounds_min.y == 43 && uniforms.smooth_bounds_max.y == 65)
        #expect(uniforms.smooth_half_size.x == 5 && uniforms.smooth_native_half_size.y == 10)
        #expect(uniforms.smooth_color.z == 12 && uniforms.scroll_mode == 23)
        commitCursorMotion(first, start)
        glyph.grid_x = 31
        let moving = presentCursorMotion(first, true, &glyph, 1, &uniforms)
        commitCursorMotion(first, moving)
        #expect(cursorMotionIsActive(first))
        #expect(!cursorMotionIsActive(second))
        let visible = presentCursorMotion(first, true, &glyph, 1.016, &uniforms)
        #expect(visible != 0 && uniforms.smooth_trail_count > 0)
        #expect(uniforms.smooth_trail.0.x < 0 && uniforms.smooth_effect == 1)
        let independent = presentCursorMotion(second, true, &glyph, 1.016, &uniforms)
        #expect(independent != 0 && uniforms.smooth_effect == 0 && uniforms.smooth_trail_count == 0)
        invalidateCursorMotion(first)
        #expect(!cursorMotionIsActive(first))
        glyph.color.w = 128
        #expect(presentCursorMotion(first, true, &glyph, 1.1, &uniforms) == 0)
        #expect(uniforms.smooth_effect == 0 && uniforms.scroll_mode == 23)
        glyph.color.w = 255
        glyph.style = UInt8(TerminalLimits.renderCursorHollow)
        #expect(presentCursorMotion(first, true, &glyph, 1.2, &uniforms) == 0)
    }

}
