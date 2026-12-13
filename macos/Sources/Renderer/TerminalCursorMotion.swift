import Synchronization

/// Sampling and committing run under the pane's draw mutex. GPU completion
/// and visibility callbacks can invalidate or read activity from another thread.
nonisolated final class TerminalCursorMotion: @unchecked Sendable {
    struct Target {
        var center: SIMD2<Float>
        var size: SIMD2<Float>
        var timingWidth: Float
        var shape: TerminalCursorSolver.Shape
        var mode: TerminalCursorSolver.Mode = .responsive
    }

    struct Frame {
        let pose: TerminalCursorSolver.Sample
        let effect: Float
        let time: Double
        let token: UInt64
    }

    private struct Submission {
        var center: SIMD2<Float>
        var time: Double
        var token: UInt64
    }

    // The low bit schedules another frame. Invalidating advances the epoch
    // and clears that bit together, even if a draw is publishing its result.
    private let status = Atomic<UInt64>(0)
    private var epoch: UInt64 = 0
    private var serial: UInt64 = 0
    private var pending: Submission?
    private(set) var solver = TerminalCursorSolver()

    var isActive: Bool { status.load(ordering: .acquiring) & 1 != 0 }

    func invalidate() {
        var observed = status.load(ordering: .relaxed)
        while true {
            let next = (observed & ~1) &+ 2
            let result = status.compareExchange(expected: observed, desired: next, ordering: .acquiringAndReleasing)
            if result.exchanged { return }
            observed = result.original
        }
    }

    @inline(__always)
    func sample(enabled: Bool, target: Target?, presentation: Double) -> Frame? {
        let observed = status.load(ordering: .acquiring)
        let generation = observed & ~1
        pending = nil
        if epoch != generation {
            solver.reset()
            epoch = generation
        }
        var active = false
        defer {
            let next = generation | (active ? 1 : 0)
            if next != observed {
                _ = status.compareExchange(expected: observed, desired: next, ordering: .acquiringAndReleasing)
            }
        }
        guard enabled else { solver.reset(); return nil }
        guard let target else { solver.hide(); return nil }
        guard target.size.x > 0, target.size.y > 0 else { solver.reset(); return nil }
        if solver.mode != target.mode { solver = TerminalCursorSolver(mode: target.mode) }
        let time = solver.lastSubmittedTime.map { max(presentation, $0) } ?? presentation
        let pose = solver.update(target: target.center, size: target.size, timingWidth: target.timingWidth, now: time, shape: target.shape)
        active = solver.running && (time < solver.holdUntil + Double(TerminalCursorSolver.recoveryDuration) || pose.trail.count != 0)
        serial &+= 1
        if serial == 0 { serial = 1 }
        pending = Submission(center: pose.center, time: time, token: serial)
        return Frame(pose: pose, effect: solver.effect(time), time: time, token: serial)
    }

    func commit(_ token: UInt64) {
        guard let submission = pending, submission.token == token else { return }
        pending = nil
        guard status.load(ordering: .acquiring) & ~1 == epoch else { return }
        solver.recordFrame(submission.time, center: submission.center)
    }
}
